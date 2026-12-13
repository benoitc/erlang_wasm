/* The engine: a portable interpreter of the bytecode `wasm_vm_lower' writes.
 *
 * It runs only for an instance made with `execution => native', and only on
 * functions the lowering could express; every other call is handed back to
 * Erlang. Three things it never does: generate machine code, install a signal
 * handler, or switch stacks. Every check a fault would otherwise make is made
 * explicitly, and a call's whole state lives in a continuation resource, so the
 * engine can stop at any call or back-edge and carry on later.
 *
 *  - Loading (`vm_load') checks the whole bytecode buffer before anything runs:
 *    a lowering bug is an error value, never an access outside a frame.
 *  - Running (`vm_start', `vm_resume') returns only when the call is done,
 *    traps, or needs Erlang. A timeslice used up reschedules the same work with
 *    `enif_schedule_nif' on the normal scheduler, so a process killed while it
 *    runs dies at the next yield, a fraction of a millisecond away.
 *  - A memory is read through its published size on every access, as the
 *    memory library does: a memory retired while a call is suspended answers
 *    out of bounds, and its pages stay mapped, so nothing here can fault.
 *
 * Fuel is charged where and as much as `wasm_exec' charges it: 10 for a call,
 * 1 for a branch back to a loop, a charge succeeding only while the fuel left
 * is greater than it. */
#include <erl_nif.h>
#include <stdint.h>
#include <stdlib.h>
#include <math.h>
#include <string.h>
#include "wasm_mem.h"
#include "wasm_vm.h"

/* Computed goto where the compiler has it, a C11 switch everywhere else.
 * Define WASM_VM_SWITCH to build the switch where it would not be used, which
 * is how the portable path is tested. */
#if (defined(__GNUC__) || defined(__clang__)) && !defined(WASM_VM_SWITCH)
#define VM_GOTO 1
#else
#define VM_GOTO 0
#endif

/* A timeslice: the engine counts work, in words run, at its checkpoints
 * (back-edges, calls, returns, a POLL, a bulk fill or copy), and every STEPS
 * units looks at the clock; past SLICE_US it gives the scheduler back. A
 * POLL always looks, and the loader holds every path between checkpoints to
 * VM_POLL_WORDS words, so no code runs long without a look. */
#define STEPS 4096
#define SLICE_US 250
#define CALL_WEIGHT 8
/* Globals read into the continuation on a normal scheduler at an entry; a
 * module with more has them read on a dirty one, which then hands the run
 * back to a normal scheduler. */
#define GLOBALS_INLINE 4096
/* A stack grown to more than this many bytes in one step is grown on a dirty
 * scheduler: copying and zeroing it there, the run resumes where it was. */
#define GROW_INLINE ((size_t)4 << 20)

typedef struct {
    uint32_t kind, nparams, nresults, nlocals, frame, off, len;
    uint32_t canon;             /* the function's type, as a type's `canon' */
    /* Set by the loader, not read from the bytecode: the registers an entry
     * zeroes, a quarter of a step each, which a call into it is counted as
     * on top of its own tick. */
    uint32_t weight;
} vfunc_t;

/* A type an indirect call names: its arity, and a number equal to a
 * function's `canon' exactly when the two types are the same canonical type. */
typedef struct {
    uint32_t nparams, nresults, canon;
} vtype_t;

/* A table whose contents the module alone decides: `len' slots from `off' in
 * the slot array, each a function index or VM_NULL_SLOT. */
typedef struct {
    uint32_t off, len;
} vview_t;

typedef struct {
    uint32_t nfuncs, nglobals, ntypes, nviews, nslots, ncode;
    vfunc_t *funcs;
    vtype_t *types;
    vview_t *views;
    uint32_t *slots;
    uint32_t *code;
} code_t;

typedef struct {
    uint32_t func, ret_pc;
    size_t fp;
} frame_t;

/* Waiting for Erlang: what the next `vm_resume' delivers. W_RESULTS is a
 * list of `wait_nres' values for the registers from `wait_reg'; W_INDIRECT
 * is that, or `{enter, F}' for a function of this module the engine runs. */
enum { W_NONE = 0, W_RESULTS, W_INDIRECT };

/* What the next run does before its first instruction, after a resume. */
enum { P_NONE = 0, P_RETURN, P_CALL, P_TAIL };

typedef struct {
    code_t *code;               /* pinned with enif_keep_resource */
    mem_t *mem;                 /* pinned, or NULL for a module without one */
    uint64_t *vs;               /* registers of every frame */
    size_t vcap;
    frame_t *fs;                /* callers of the running function */
    uint32_t fcap, nframes;
    uint64_t *globals;
    uint8_t *gcell;             /* 1: a shared cell, reached through Erlang */
    uint8_t *gdirty;            /* written since the last exit */
    uint32_t *gwritten;         /* those, in the order first written */
    uint32_t nwritten;
    uint32_t func, pc;
    size_t fp;
    uint32_t depth, max_depth;
    int64_t fuel;
    int fuel_on;
    int wait;                   /* W_* */
    uint32_t wait_reg, wait_nres, wait_type;
    int wait_tail;              /* a tail call: return what comes back */
    int pending;                /* P_* */
    uint32_t pend_func, pend_base;
    int state;                  /* atomic: S_IDLE, S_BUSY or S_RELEASED */
    int yielded;                /* the last run rescheduled itself */
    ErlNifTime ran;             /* microseconds to its last look at the clock */
    size_t grow_values;         /* the registers a dirty growth is for */
    uint32_t grow_frames;       /* and the frames */
} cont_t;

/* A continuation is idle, run by one NIF call, or released for good. Every
 * change is one compare-and-swap from what the caller saw, so a release and
 * a resume racing on the same term cannot both win. */
enum { S_IDLE = 0, S_BUSY, S_RELEASED };

static ErlNifResourceType *VM_CODE, *VM_CONT;

static ERL_NIF_TERM A_OK, A_ERROR, A_DONE, A_TRAP, A_CALL, A_GLOBAL_GET,
    A_GLOBAL_SET, A_INFINITY, A_CELL, A_BADARG, A_BUSY, A_RELEASED,
    A_ENOMEM, A_BAD_BYTECODE, A_NOT_NATIVE, A_OOB, A_DIV0, A_OVERFLOW,
    A_UNREACHABLE, A_STACK, A_FUEL, A_CALL_INDIRECT, A_TAIL_CALL,
    A_TAIL_CALL_INDIRECT, A_MEMORY_GROW, A_MEMORY_FILL, A_MEMORY_COPY,
    A_ENTER, A_INVALID_CONV;

/* --------------------------------------------------------------- resources */

static void code_free(code_t *c)
{
    free(c->funcs);
    free(c->types);
    free(c->views);
    free(c->slots);
    free(c->code);
}

static void code_dtor(ErlNifEnv *env, void *obj)
{
    (void)env;
    code_free(obj);
}

/* What `vm_release' gives back early, and the destructor gives back if
 * nothing did: the stacks, and the pins on the memory and the code. Run by
 * whoever holds the continuation, or by the destructor when nothing can, and
 * safe to run twice. */
static void cont_free(cont_t *c)
{
    free(c->vs);
    free(c->fs);
    free(c->globals);
    free(c->gcell);
    free(c->gdirty);
    free(c->gwritten);
    c->vs = NULL; c->fs = NULL; c->globals = NULL;
    c->gcell = NULL; c->gdirty = NULL; c->gwritten = NULL;
    if (c->mem) enif_release_resource(c->mem);
    if (c->code) enif_release_resource(c->code);
    c->mem = NULL;
    c->code = NULL;
}

/* ERTS runs this once the last reference is gone, ordered after every NIF
 * call that used the continuation by its own reference count, in atomics
 * ThreadSanitizer cannot see. Each of those calls left through a release
 * store to `state' (`give', `release_held'), so loading it with acquire
 * here makes the same order visible to the sanitizer. */
static void cont_dtor(ErlNifEnv *env, void *obj)
{
    cont_t *c = obj;
    (void)env;
    (void)__atomic_load_n(&c->state, __ATOMIC_ACQUIRE);
    cont_free(c);
}

int wasm_vm_on_load(ErlNifEnv *env)
{
    A_OK = enif_make_atom(env, "ok");
    A_ERROR = enif_make_atom(env, "error");
    A_DONE = enif_make_atom(env, "done");
    A_TRAP = enif_make_atom(env, "trap");
    A_CALL = enif_make_atom(env, "call");
    A_GLOBAL_GET = enif_make_atom(env, "global_get");
    A_GLOBAL_SET = enif_make_atom(env, "global_set");
    A_INFINITY = enif_make_atom(env, "infinity");
    A_CELL = enif_make_atom(env, "cell");
    A_BADARG = enif_make_atom(env, "badarg");
    A_BUSY = enif_make_atom(env, "busy");
    A_RELEASED = enif_make_atom(env, "released");
    A_ENOMEM = enif_make_atom(env, "enomem");
    A_BAD_BYTECODE = enif_make_atom(env, "bad_bytecode");
    A_NOT_NATIVE = enif_make_atom(env, "not_native");
    A_OOB = enif_make_atom(env, "out_of_bounds_memory_access");
    A_DIV0 = enif_make_atom(env, "integer_divide_by_zero");
    A_OVERFLOW = enif_make_atom(env, "integer_overflow");
    A_UNREACHABLE = enif_make_atom(env, "unreachable");
    A_STACK = enif_make_atom(env, "call_stack_exhausted");
    A_FUEL = enif_make_atom(env, "out_of_fuel");
    A_CALL_INDIRECT = enif_make_atom(env, "call_indirect");
    A_TAIL_CALL = enif_make_atom(env, "tail_call");
    A_TAIL_CALL_INDIRECT = enif_make_atom(env, "tail_call_indirect");
    A_MEMORY_GROW = enif_make_atom(env, "memory_grow");
    A_MEMORY_FILL = enif_make_atom(env, "memory_fill");
    A_MEMORY_COPY = enif_make_atom(env, "memory_copy");
    A_ENTER = enif_make_atom(env, "enter");
    A_INVALID_CONV = enif_make_atom(env, "invalid_conversion_to_integer");
    VM_CODE = enif_open_resource_type(env, NULL, "wasm_vm_code", code_dtor,
                                      ERL_NIF_RT_CREATE, NULL);
    VM_CONT = enif_open_resource_type(env, NULL, "wasm_vm_cont", cont_dtor,
                                      ERL_NIF_RT_CREATE, NULL);
    return VM_CODE && VM_CONT ? 0 : -1;
}

/* ------------------------------------------------------------- the opcodes */

#define VM_KINDS(name, kinds) kinds,
static const char *const OP_KINDS[OP_COUNT] = { VM_OPS(VM_KINDS) };
#undef VM_KINDS
#define VM_NAMES(name, kinds) #name,
static const char *const OP_NAMES[OP_COUNT] = { VM_OPS(VM_NAMES) };
#undef VM_NAMES

ERL_NIF_TERM wasm_vm_abi(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
    (void)argc; (void)argv;
    return enif_make_uint(env, WASM_VM_ABI);
}

/* vm_ops() -> [{Opcode, Name, Kinds}], for the lowering's test that its table
 * is this one. Names and kinds are strings, so no atom is made per call. */
ERL_NIF_TERM wasm_vm_ops(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
    ERL_NIF_TERM l = enif_make_list(env, 0);
    (void)argc; (void)argv;
    for (int i = OP_COUNT - 1; i >= 0; i--)
        l = enif_make_list_cell(
            env,
            enif_make_tuple3(env, enif_make_int(env, i),
                             enif_make_string(env, OP_NAMES[i], ERL_NIF_LATIN1),
                             enif_make_string(env, OP_KINDS[i],
                                              ERL_NIF_LATIN1)),
            l);
    return l;
}

/* ------------------------------------------------------------- the loader */

static ERL_NIF_TERM bad(ErlNifEnv *env, uint32_t f, uint32_t at,
                        const char *why)
{
    return enif_make_tuple2(
        env, A_ERROR,
        enif_make_tuple4(env, A_BAD_BYTECODE, enif_make_uint(env, f),
                         enif_make_uint(env, at),
                         enif_make_string(env, why, ERL_NIF_LATIN1)));
}

static int is_terminator(uint32_t op)
{
    return op == OP_RETURN || op == OP_BR || op == OP_BR_BACK
        || op == OP_UNREACHABLE || op == OP_BR_TABLE
        || op == OP_RETURN_CALL || op == OP_RETURN_CALL_INDIRECT;
}

/* A branch target: inside the function, and ahead of the branch unless the
 * branch is a back-edge. Only a back-edge may go backward, and a back-edge is
 * what charges fuel and counts toward the timeslice: so no loop the loader
 * accepts can run without yielding. */
static int is_back_edge(uint32_t op)
{
    return strchr(OP_KINDS[op], 'W') != NULL;
}

static const char *target(uint32_t op, uint32_t ipc, uint32_t v, uint32_t len)
{
    if (v >= len) return "target";
    if (is_back_edge(op)) {
        if (v > ipc) return "back-edge forward";
    } else if (v <= ipc) {
        return "forward branch backward";
    }
    return NULL;
}

/* An instruction after which the engine has counted its work: the run
 * after it starts afresh. A return and a back-edge do too, but nothing falls
 * through them. */
static int is_checkpoint(uint32_t op)
{
    return op == OP_POLL || op == OP_CALL || op == OP_CALL_INDIRECT;
}

/* An instruction's length in words, its operands included. */
static uint32_t instr_len(const uint32_t *w, uint32_t pc)
{
    uint32_t op = w[pc], len = 1 + (uint32_t)strlen(OP_KINDS[op]);
    if (op == OP_BR_TABLE) len += w[pc + 2] + 1;
    return len;
}

/* A call's arguments and results inside the caller's frame, and a tail call's
 * results the caller's own, since the caller's caller takes them. */
static const char *call_frame(const vfunc_t *f, uint32_t base, uint32_t np,
                              uint32_t nr, int tail)
{
    if (base + (uint64_t)np > f->frame || base + (uint64_t)nr > f->frame)
        return "call frame";
    if (tail && nr != f->nresults) return "tail results";
    return NULL;
}

/* Everything about one function that, unchecked, could send the interpreter
 * outside its code, its frame or the module: each instruction whole inside the
 * function, every register below the frame size, every branch onto the first
 * word of an instruction of the same function, every call, type, view and
 * global inside the module, a call's arguments and results inside the
 * caller's frame, and a last instruction that never falls off the end.
 * `starts' is scratch the size of the function. */
static const char *verify_func(const code_t *m, const vfunc_t *f,
                               uint8_t *starts, uint32_t *dist, uint32_t *at)
{
    const uint32_t *w = m->code + f->off;
    uint32_t pc = 0, last = UINT32_MAX;
    const char *why;
    memset(starts, 0, f->len);
    while (pc < f->len) {
        uint32_t op = w[pc], ipc = pc;
        const char *k;
        *at = pc;
        if (op >= OP_COUNT) return "opcode";
        starts[pc] = 1;
        last = op;
        k = OP_KINDS[op];
        pc++;
        for (; *k; k++, pc++) {
            uint32_t v;
            if (pc >= f->len) return "truncated";
            v = w[pc];
            switch (*k) {
            case 'R': if (v >= f->frame) return "register"; break;
            case 'Q':
                if ((uint64_t)v + 1 >= f->frame) return "register pair";
                break;
            case 'B': if (v > f->frame) return "call base"; break;
            case 'I': break;
            case 'T':
                if ((why = target(op, ipc, v, f->len))) return why;
                break;
            case 'L':
                /* The count, then that many targets and the default. */
                if ((uint64_t)pc + 1 + v >= f->len) return "truncated";
                for (uint32_t i = 0; i <= v; i++)
                    if ((why = target(op, ipc, w[pc + 1 + i], f->len)))
                        return why;
                pc += v + 1;
                break;
            case 'W': if (v == 0) return "weight"; break;
            case 'F': if (v >= m->nfuncs) return "function"; break;
            case 'G': if (v >= m->nglobals) return "global"; break;
            case 'Y': if (v >= m->ntypes) return "type"; break;
            case 'V':
                if (v != VM_NO_VIEW && v >= m->nviews) return "view";
                break;
            default: return "kind";
            }
        }
        if (op == OP_CALL || op == OP_RETURN_CALL) {
            const vfunc_t *g = &m->funcs[w[pc - 2]];
            if ((why = call_frame(f, w[pc - 1], g->nparams, g->nresults,
                                  op == OP_RETURN_CALL)))
                return why;
        } else if (op == OP_CALL_INDIRECT || op == OP_RETURN_CALL_INDIRECT) {
            const vtype_t *t = &m->types[w[pc - 4]];
            if ((why = call_frame(f, w[pc - 1], t->nparams, t->nresults,
                                  op == OP_RETURN_CALL_INDIRECT)))
                return why;
        }
    }
    *at = 0;
    if (last == UINT32_MAX || !is_terminator(last)) return "falls off the end";
    /* Every target the first pass accepted, checked against where the
     * instructions really start. */
    pc = 0;
    while (pc < f->len) {
        const char *k = OP_KINDS[w[pc]];
        *at = pc;
        pc++;
        for (; *k; k++, pc++) {
            if (*k == 'T' && !starts[w[pc]]) return "target not an instruction";
            if (*k == 'L') {
                for (uint32_t i = 0; i <= w[pc]; i++)
                    if (!starts[w[pc + 1 + i]])
                        return "target not an instruction";
                pc += w[pc] + 1;
            }
        }
    }
    /* No path may run more than VM_POLL_WORDS words between checkpoints, so
     * a call reads its clock however its code is shaped. Every branch but a
     * back-edge goes forward, so these paths cannot loop, and one pass in
     * order finds the longest: dist[pc] is the most words any path runs
     * before reaching pc since its last checkpoint. A forward branch can
     * skip a POLL, which is why it is paths and not code order. */
    memset(dist, 0, (size_t)f->len * sizeof *dist);
    pc = 0;
    while (pc < f->len) {
        uint32_t op = w[pc], ipc = pc, len = instr_len(w, pc), out;
        const char *k = OP_KINDS[op];
        *at = ipc;
        out = dist[ipc] + len;
        if (out > VM_POLL_WORDS) return "too far between checkpoints";
        pc++;
        for (; *k; k++, pc++) {
            if (*k == 'T' && !is_back_edge(op) && dist[w[pc]] < out)
                dist[w[pc]] = out;
            if (*k == 'L') {
                for (uint32_t i = 0; i <= w[pc]; i++)
                    if (dist[w[pc + 1 + i]] < out) dist[w[pc + 1 + i]] = out;
                pc += w[pc] + 1;
            }
        }
        if (pc < f->len && !is_terminator(op) && !is_checkpoint(op)
            && dist[pc] < out)
            dist[pc] = out;
    }
    return NULL;
}

#define HEAD_WORDS 8
#define FUNC_WORDS 8
#define TYPE_WORDS 3
#define VIEW_WORDS 2

/* The module is built and checked in plain memory, and becomes a resource
 * only once it loads: a refusal frees what it allocated and releases nothing,
 * so no resource is made only to be destroyed in the same call. */
static ERL_NIF_TERM refuse(ErlNifEnv *env, code_t *m, uint32_t f,
                           uint32_t at, const char *why)
{
    code_free(m);
    return bad(env, f, at, why);
}

static ERL_NIF_TERM no_memory(ErlNifEnv *env, code_t *m)
{
    code_free(m);
    return enif_make_tuple2(env, A_ERROR, A_ENOMEM);
}

/* vm_load(Binary) -> {ok, Code} | {error, {bad_bytecode, Func, Word, Why}}
 *                   | {error, enomem}
 *
 * The binary, all words little-endian as the host is (the memory library
 * checks that at load):
 *
 *   magic, ABI, functions, globals, types, views, slots, code words
 *   per function: kind, parameters, results, locals with the parameters,
 *                 frame size, first word, length, canonical type
 *   per type:     parameters, results, canonical type
 *   per view:     first slot, length
 *   the slots, then the code */
/* The bytecode's k-th word, little-endian as `wasm_vm_lower' writes it. */
static uint32_t word_at(const unsigned char *d, size_t k)
{
    uint32_t v;
    memcpy(&v, d + 4 * k, sizeof v);
    return v;
}

/* Runs on a dirty scheduler: verifying a large module takes milliseconds. */
ERL_NIF_TERM wasm_vm_load(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
    ErlNifBinary b;
    const unsigned char *d;
    uint32_t w[HEAD_WORDS];
    size_t nw, p;
    code_t mod, *m = &mod, *res;
    uint8_t *starts = NULL;
    uint32_t *dist = NULL;
    uint32_t maxlen = 0;
    uint64_t next = 0;
    ERL_NIF_TERM r;
    (void)argc;
    if (!enif_inspect_binary(env, argv[0], &b) || b.size % 4 != 0
        || b.size < HEAD_WORDS * 4)
        return bad(env, 0, 0, "header");
    /* Read a word at a time with memcpy: a sub-binary's bytes need not be
     * aligned for a uint32_t. */
    d = b.data;
    nw = b.size / 4;
    for (size_t k = 0; k < HEAD_WORDS; k++) w[k] = word_at(d, k);
    if (w[0] != WASM_VM_MAGIC || w[1] != WASM_VM_ABI)
        return bad(env, 0, 0, "magic");
    if (w[2] > VM_MAX_FUNCS || w[3] > VM_MAX_GLOBALS || w[4] > VM_MAX_TYPES
        || w[5] > VM_MAX_VIEWS || w[6] > VM_MAX_SLOTS || w[7] > VM_MAX_CODE)
        return bad(env, 0, 0, "size");
    if (nw != HEAD_WORDS + (size_t)w[2] * FUNC_WORDS
              + (size_t)w[4] * TYPE_WORDS + (size_t)w[5] * VIEW_WORDS
              + w[6] + w[7])
        return bad(env, 0, 0, "length");
    memset(m, 0, sizeof *m);
    m->nfuncs = w[2];
    m->nglobals = w[3];
    m->ntypes = w[4];
    m->nviews = w[5];
    m->nslots = w[6];
    m->ncode = w[7];
    m->funcs = calloc(m->nfuncs ? m->nfuncs : 1, sizeof *m->funcs);
    m->types = calloc(m->ntypes ? m->ntypes : 1, sizeof *m->types);
    m->views = calloc(m->nviews ? m->nviews : 1, sizeof *m->views);
    m->slots = malloc((m->nslots ? m->nslots : 1) * sizeof *m->slots);
    m->code = malloc((m->ncode ? m->ncode : 1) * sizeof *m->code);
    if (!m->funcs || !m->types || !m->views || !m->slots || !m->code)
        return no_memory(env, m);
    p = HEAD_WORDS;
    for (uint32_t i = 0; i < m->nfuncs; i++, p += FUNC_WORDS) {
        vfunc_t *f = &m->funcs[i];
        f->kind = word_at(d, p); f->nparams = word_at(d, p + 1);
        f->nresults = word_at(d, p + 2); f->nlocals = word_at(d, p + 3);
        f->frame = word_at(d, p + 4); f->off = word_at(d, p + 5);
        f->len = word_at(d, p + 6); f->canon = word_at(d, p + 7);
        if (f->kind != VM_FN_NATIVE && f->kind != VM_FN_EXTERNAL)
            return refuse(env, m, i, 0, "kind");
        if (f->nparams > VM_MAX_FRAME || f->nresults > VM_MAX_FRAME)
            return refuse(env, m, i, 0, "arity");
        if (f->kind == VM_FN_NATIVE
            && (f->frame > VM_MAX_FRAME || f->nparams > f->nlocals
                || f->nlocals > f->frame || f->nresults > f->frame
                || f->len == 0 || (uint64_t)f->off + f->len > m->ncode))
            return refuse(env, m, i, 0, "header");
        /* Each function's code after the last one's, none shared: the
         * verifier then reads each word once, whatever the headers say. */
        if (f->kind == VM_FN_NATIVE) {
            if (f->off < next) return refuse(env, m, i, 0, "span");
            next = (uint64_t)f->off + f->len;
            if (f->len > maxlen) maxlen = f->len;
        }
    }
    for (uint32_t i = 0; i < m->ntypes; i++, p += TYPE_WORDS) {
        vtype_t *t = &m->types[i];
        t->nparams = word_at(d, p); t->nresults = word_at(d, p + 1);
        t->canon = word_at(d, p + 2);
        if (t->nparams > VM_MAX_FRAME || t->nresults > VM_MAX_FRAME)
            return refuse(env, m, 0, i, "type");
    }
    for (uint32_t i = 0; i < m->nviews; i++, p += VIEW_WORDS) {
        vview_t *v = &m->views[i];
        v->off = word_at(d, p); v->len = word_at(d, p + 1);
        if ((uint64_t)v->off + v->len > m->nslots)
            return refuse(env, m, 0, i, "view");
    }
    memcpy(m->slots, d + 4 * p, (size_t)m->nslots * sizeof *m->slots);
    for (uint32_t i = 0; i < m->nslots; i++)
        if (m->slots[i] != VM_NULL_SLOT && m->slots[i] >= m->nfuncs)
            return refuse(env, m, 0, i, "slot");
    p += m->nslots;
    memcpy(m->code, d + 4 * p, (size_t)m->ncode * sizeof *m->code);
    starts = malloc(maxlen ? maxlen : 1);
    dist = malloc((maxlen ? maxlen : 1) * sizeof *dist);
    if (!starts || !dist) {
        free(starts);
        free(dist);
        return no_memory(env, m);
    }
    for (uint32_t i = 0; i < m->nfuncs; i++) {
        uint32_t at = 0;
        const char *why;
        vfunc_t *f = &m->funcs[i];
        if (f->kind != VM_FN_NATIVE) continue;
        why = verify_func(m, f, starts, dist, &at);
        f->weight = (f->nlocals - f->nparams) / 4;
        if (why) {
            free(starts);
            free(dist);
            return refuse(env, m, i, at, why);
        }
    }
    free(starts);
    free(dist);
    res = enif_alloc_resource(VM_CODE, sizeof *res);
    if (!res) return no_memory(env, m);
    *res = *m;
    r = enif_make_tuple2(env, A_OK, enif_make_resource(env, res));
    enif_release_resource(res);
    return r;
}

/* ------------------------------------------------------- terms and values */

static int get_bits(ErlNifEnv *env, ERL_NIF_TERM t, uint64_t *v)
{
    ErlNifUInt64 u;
    if (!enif_get_uint64(env, t, &u)) return 0;
    *v = u;
    return 1;
}

static int get_fuel(ErlNifEnv *env, ERL_NIF_TERM t, cont_t *c)
{
    ErlNifSInt64 f;
    if (enif_is_identical(t, A_INFINITY)) {
        c->fuel_on = 0;
        c->fuel = 0;
        return 1;
    }
    if (!enif_get_int64(env, t, &f)) return 0;
    c->fuel_on = 1;
    c->fuel = f;
    return 1;
}

static ERL_NIF_TERM fuel_term(ErlNifEnv *env, const cont_t *c)
{
    return c->fuel_on ? enif_make_int64(env, c->fuel) : A_INFINITY;
}

/* Every global written since the last exit, as [{Index, Bits}], and none
 * marked written after. Only those written are visited: a scan of all of
 * them, a million at most, at every exit was work on a normal scheduler that
 * no clock counted. */
static ERL_NIF_TERM dirty_term(ErlNifEnv *env, cont_t *c)
{
    ERL_NIF_TERM l = enif_make_list(env, 0);
    for (uint32_t k = c->nwritten; k-- > 0;) {
        uint32_t i = c->gwritten[k];
        c->gdirty[i] = 0;
        l = enif_make_list_cell(
            env,
            enif_make_tuple2(env, enif_make_uint(env, i),
                             enif_make_uint64(env, c->globals[i])),
            l);
    }
    c->nwritten = 0;
    return l;
}

/* The globals as Erlang has them now: Bits, or `cell' for one held in a
 * shared cell. Read at the start and after every return from Erlang, since
 * Erlang may have written them in between. */
static int load_globals(ErlNifEnv *env, ERL_NIF_TERM l, cont_t *c)
{
    ERL_NIF_TERM h;
    for (uint32_t i = 0; i < c->code->nglobals; i++) {
        if (!enif_get_list_cell(env, l, &h, &l)) return 0;
        if (enif_is_identical(h, A_CELL)) {
            c->gcell[i] = 1;
            c->globals[i] = 0;
        } else {
            c->gcell[i] = 0;
            if (!get_bits(env, h, &c->globals[i])) return 0;
        }
    }
    return enif_is_empty_list(env, l);
}

/* Registers for `need' more values above `fp', growing the stack if it must.
 * New registers are zeroed. 0 when the stack would pass VM_MAX_VALUES. The
 * stack exists after the first call even for a frame of no registers, so a
 * frame's pointer is never null, and a copy of no values never reads one. */
static size_t values_cap(const cont_t *c, size_t want)
{
    size_t cap = c->vcap ? c->vcap : 1024;
    while (cap < want) cap *= 2;
    return cap > VM_MAX_VALUES ? VM_MAX_VALUES : cap;
}

/* Room for `want' registers, whatever it costs: 1, or 0 when out of memory. */
static int grow_values(cont_t *c, size_t want)
{
    size_t cap;
    uint64_t *v;
    if (c->vs && want <= c->vcap) return 1;
    cap = values_cap(c, want);
    v = realloc(c->vs, cap * sizeof *v);
    if (!v) return 0;
    memset(v + c->vcap, 0, (cap - c->vcap) * sizeof *v);
    c->vs = v;
    c->vcap = cap;
    return 1;
}

static int grow_frames(cont_t *c, uint32_t want)
{
    size_t cap = c->fcap ? c->fcap : 64;
    frame_t *f;
    if (want <= c->fcap) return 1;
    while (cap < want) cap *= 2;
    if (cap > VM_MAX_FRAMES) cap = VM_MAX_FRAMES;
    f = realloc(c->fs, cap * sizeof *f);
    if (!f) return 0;
    c->fs = f;
    c->fcap = (uint32_t)cap;
    return 1;
}

/* Answers 1 when the stack has the room, 0 when it never can (past
 * VM_MAX_VALUES, or out of memory), and 2 when it needs a growth too large to
 * make on a normal scheduler, which `grow_values' then makes on a dirty one. */
static int reserve(cont_t *c, size_t need)
{
    size_t want = c->fp + need;
    if (c->vs && want <= c->vcap) return 1;
    if (want > VM_MAX_VALUES) return 0;
    if (values_cap(c, want) * sizeof *c->vs > GROW_INLINE) {
        c->grow_values = want;
        return 2;
    }
    return grow_values(c, want);
}

/* The same answers, for one more frame. */
static int push_frame(cont_t *c, uint32_t ret_pc)
{
    if (c->nframes == c->fcap) {
        size_t cap = c->fcap ? (size_t)c->fcap * 2 : 64;
        if (c->nframes >= VM_MAX_FRAMES) return 0;
        if (cap * sizeof *c->fs > GROW_INLINE) {
            c->grow_frames = c->nframes + 1;
            return 2;
        }
        if (!grow_frames(c, c->nframes + 1)) return 0;
    }
    c->fs[c->nframes].func = c->func;
    c->fs[c->nframes].ret_pc = ret_pc;
    c->fs[c->nframes].fp = c->fp;
    c->nframes++;
    return 1;
}

static ERL_NIF_TERM trap(ErlNifEnv *env, cont_t *c, ERL_NIF_TERM kind,
                         ERL_NIF_TERM info)
{
    return enif_make_tuple5(env, A_TRAP, kind, info, fuel_term(env, c),
                            dirty_term(env, c));
}

/* ----------------------------------------------------------------- v128 */

/* A v128 is two registers, bytes 0-7 then bytes 8-15, each little-endian as
 * memory holds them. Lanes are taken by shifts, so nothing here depends on
 * the host's byte order beyond what `load_n' already does. */
typedef struct { uint64_t lo, hi; } v128_t;

static inline v128_t vget(const uint64_t *r, uint32_t i)
{
    v128_t v;
    v.lo = r[i];
    v.hi = r[i + 1];
    return v;
}

static inline void vput(uint64_t *r, uint32_t i, v128_t v)
{
    r[i] = v.lo;
    r[i + 1] = v.hi;
}

static inline uint64_t vhalf(v128_t v, unsigned byte)
{
    return byte < 8 ? v.lo : v.hi;
}

static inline uint32_t lane8(v128_t v, unsigned i)
{
    return (uint8_t)(vhalf(v, i) >> (8 * (i & 7)));
}

static inline uint32_t lane16(v128_t v, unsigned i)
{
    return (uint16_t)(vhalf(v, 2 * i) >> (16 * (i & 3)));
}

static inline uint32_t lane32(v128_t v, unsigned i)
{
    return (uint32_t)(vhalf(v, 4 * i) >> (32 * (i & 1)));
}

static inline v128_t of32(uint32_t a, uint32_t b, uint32_t c, uint32_t d)
{
    v128_t v;
    v.lo = (uint64_t)a | ((uint64_t)b << 32);
    v.hi = (uint64_t)c | ((uint64_t)d << 32);
    return v;
}

/* ---------------------------------------------------------- bit counting */

#if defined(__GNUC__) || defined(__clang__)
static inline uint32_t clz32(uint32_t x)
{
    return x ? (uint32_t)__builtin_clz(x) : 32u;
}
static inline uint32_t ctz32(uint32_t x)
{
    return x ? (uint32_t)__builtin_ctz(x) : 32u;
}
static inline uint32_t pop32(uint32_t x)
{
    return (uint32_t)__builtin_popcount(x);
}
static inline uint64_t clz64(uint64_t x)
{
    return x ? (uint64_t)__builtin_clzll(x) : 64u;
}
static inline uint64_t ctz64(uint64_t x)
{
    return x ? (uint64_t)__builtin_ctzll(x) : 64u;
}
static inline uint64_t pop64(uint64_t x)
{
    return (uint64_t)__builtin_popcountll(x);
}
#else
static inline uint32_t clz32(uint32_t x)
{
    uint32_t n = 0;
    if (!x) return 32;
    while (!(x & 0x80000000u)) { x <<= 1; n++; }
    return n;
}
static inline uint32_t ctz32(uint32_t x)
{
    uint32_t n = 0;
    if (!x) return 32;
    while (!(x & 1u)) { x >>= 1; n++; }
    return n;
}
static inline uint32_t pop32(uint32_t x)
{
    uint32_t n = 0;
    for (; x; x &= x - 1) n++;
    return n;
}
static inline uint64_t clz64(uint64_t x)
{
    uint64_t n = 0;
    if (!x) return 64;
    while (!(x & 0x8000000000000000ull)) { x <<= 1; n++; }
    return n;
}
static inline uint64_t ctz64(uint64_t x)
{
    uint64_t n = 0;
    if (!x) return 64;
    while (!(x & 1u)) { x >>= 1; n++; }
    return n;
}
static inline uint64_t pop64(uint64_t x)
{
    uint64_t n = 0;
    for (; x; x &= x - 1) n++;
    return n;
}
#endif

/* `n' registers as a list of their bits. */
static ERL_NIF_TERM bits_list(ErlNifEnv *env, const uint64_t *r, uint32_t n)
{
    ERL_NIF_TERM l = enif_make_list(env, 0);
    for (uint32_t i = n; i-- > 0;)
        l = enif_make_list_cell(env, enif_make_uint64(env, r[i]), l);
    return l;
}

/* ---------------------------------------------------------------- floats */

/* Every float result is the interpreter's, bit for bit, and its rules are
 * stricter than what any one processor does with a NaN, so a NaN is never
 * left to the hardware (`wasm_num_float' has the rules):
 *
 *  - an operation that makes a NaN from operands that are not NaN answers
 *    the canonical one, positive;
 *  - one given a NaN answers the first NaN operand, made quiet; an f64 one
 *    whose payload fits in 23 bits has it moved up 29 bits first, as
 *    `propagate_nan/2' does;
 *  - abs, neg and copysign are bit operations, and the rounding operations
 *    give a NaN back unchanged.
 *
 * f32 arithmetic in C is IEEE single precision, which is what computing in
 * double and rounding once gives for add, sub, mul, div and sqrt. Nothing
 * here may contract a multiply and an add. */
#if defined(__clang__)
#pragma STDC FP_CONTRACT OFF
#endif

#define F32_SIGN 0x80000000u
#define F32_QUIET 0x00400000u
#define F32_CANON 0x7FC00000u
#define F64_SIGN 0x8000000000000000ull
#define F64_QUIET 0x0008000000000000ull
#define F64_CANON 0x7FF8000000000000ull
#define F64_MANT 0x000FFFFFFFFFFFFFull

static inline float f32_of(uint64_t r)
{
    uint32_t u = (uint32_t)r;
    float f;
    memcpy(&f, &u, sizeof f);
    return f;
}

static inline uint64_t of_f32(float f)
{
    uint32_t u;
    memcpy(&u, &f, sizeof u);
    return u;
}

static inline double f64_of(uint64_t r)
{
    double d;
    memcpy(&d, &r, sizeof d);
    return d;
}

static inline uint64_t of_f64(double d)
{
    uint64_t u;
    memcpy(&u, &d, sizeof u);
    return u;
}

static inline int nan32(uint64_t r)
{
    return ((uint32_t)r & 0x7FFFFFFFu) > 0x7F800000u;
}

static inline int nan64(uint64_t r)
{
    return (r & ~F64_SIGN) > 0x7FF0000000000000ull;
}

static inline uint64_t quiet32(uint64_t r) { return (uint32_t)r | F32_QUIET; }

static inline uint64_t quiet64(uint64_t r)
{
    uint64_t p = r & F64_MANT;
    if (p < 0x800000u) p <<= 29;
    return (r & ~F64_MANT) | p | F64_QUIET;
}

/* A result computed by the hardware from operands that were not NaN. */
static inline uint64_t made32(float f)
{
    return f != f ? F32_CANON : of_f32(f);
}

static inline uint64_t made64(double d)
{
    return d != d ? F64_CANON : of_f64(d);
}

static inline uint64_t fmin32(uint64_t a, uint64_t b)
{
    float x = f32_of(a), y = f32_of(b);
    if (x < y) return (uint32_t)a;
    if (y < x) return (uint32_t)b;
    return ((uint32_t)a & F32_SIGN) ? (uint32_t)a : (uint32_t)b;
}

static inline uint64_t fmax32(uint64_t a, uint64_t b)
{
    float x = f32_of(a), y = f32_of(b);
    if (x > y) return (uint32_t)a;
    if (y > x) return (uint32_t)b;
    return ((uint32_t)a & F32_SIGN) ? (uint32_t)b : (uint32_t)a;
}

static inline uint64_t fmin64(uint64_t a, uint64_t b)
{
    double x = f64_of(a), y = f64_of(b);
    if (x < y) return a;
    if (y < x) return b;
    return (a & F64_SIGN) ? a : b;
}

static inline uint64_t fmax64(uint64_t a, uint64_t b)
{
    double x = f64_of(a), y = f64_of(b);
    if (x > y) return a;
    if (y > x) return b;
    return (a & F64_SIGN) ? b : a;
}

/* A float to an integer that traps: 0 when `*t' is the truncated value in
 * [lo, hi), 1 for NaN, 2 for an infinity, 3 for a finite value outside. */
static inline int trunc_in(double d, double lo, double hi, double *t)
{
    if (d != d) return 1;
    if (d == (double)INFINITY || d == -(double)INFINITY) return 2;
    *t = trunc(d);
    return *t >= lo && *t < hi ? 0 : 3;
}

#define P31 2147483648.0
#define P32 4294967296.0
#define P63 9223372036854775808.0
#define P64 18446744073709551616.0

static inline uint64_t sat_i32(double d)
{
    if (d != d) return 0;
    d = trunc(d);
    if (d < -P31) return 0x80000000u;
    if (d >= P31) return 0x7FFFFFFFu;
    return (uint32_t)(int32_t)d;
}

static inline uint64_t sat_u32(double d)
{
    if (d != d) return 0;
    d = trunc(d);
    if (d < 0) return 0;
    if (d >= P32) return 0xFFFFFFFFu;
    return (uint32_t)d;
}

static inline uint64_t sat_i64(double d)
{
    if (d != d) return 0;
    d = trunc(d);
    if (d < -P63) return F64_SIGN;
    if (d >= P63) return 0x7FFFFFFFFFFFFFFFull;
    return (uint64_t)(int64_t)d;
}

static inline uint64_t sat_u64(double d)
{
    if (d != d) return 0;
    d = trunc(d);
    if (d < 0) return 0;
    if (d >= P64) return UINT64_MAX;
    return (uint64_t)d;
}

/* ------------------------------------------------------------- the loop */

static ERL_NIF_TERM vm_run(ErlNifEnv *env, int argc,
                           const ERL_NIF_TERM argv[]);
static ERL_NIF_TERM vm_grow(ErlNifEnv *env, int argc,
                            const ERL_NIF_TERM argv[]);

/* Hands the held continuation to the next call of this run, which ERTS may
 * start on another thread, a dirty one or back, ordered by atomics
 * ThreadSanitizer cannot see. The release here, which that call's `state'
 * and the destructor load with acquire, makes the order visible to it. */
static void hand_off(cont_t *c)
{
    __atomic_store_n(&c->state, S_BUSY, __ATOMIC_RELEASE);
}

/* Run from the continuation's state until the call is done, traps, needs
 * Erlang, or uses its timeslice. Everything the loop keeps in locals is
 * written back before any of those. */
static ERL_NIF_TERM run(ErlNifEnv *env, cont_t *c, ERL_NIF_TERM self)
{
    const code_t *m = c->code;
    const uint32_t *code = m->code;
    const vfunc_t *fn = &m->funcs[c->func];
    const uint32_t *w = code + fn->off;
    uint64_t *r = c->vs + c->fp;
    uint32_t pc = c->pc;
    int64_t steps = STEPS;
    ErlNifTime start = enif_monotonic_time(ERL_NIF_USEC);
    mem_t *mem = c->mem;
    c->ran = 0;
    uint64_t ea = 0;
    unsigned nb = 0;
    uint32_t callee = 0, base = 0;
    int tail = 0;

#define SAVE() do { c->pc = pc; } while (0)
#define CHARGE(n)                                                            \
    do {                                                                     \
        if (c->fuel_on) {                                                    \
            if (!(c->fuel > (n))) { SAVE(); goto out_of_fuel; }              \
            c->fuel -= (n);                                                  \
        }                                                                    \
    } while (0)
/* Look at the clock after enough work; past the slice, give it back. */
#define TICK(n)                                                              \
    do {                                                                     \
        steps -= (n);                                                        \
        if (steps <= 0) {                                                    \
            ErlNifTime now_ = enif_monotonic_time(ERL_NIF_USEC);             \
            c->ran = now_ - start;                                           \
            if (c->ran >= SLICE_US) { SAVE(); goto yield; }                  \
            steps = STEPS;                                                   \
        }                                                                    \
    } while (0)
#define U32(x) ((uint32_t)(x))
#define S32(x) s32((uint32_t)(x))
#define S64(x) s64((uint64_t)(x))
#define A1 w[pc + 1]
#define A2 w[pc + 2]
#define A3 w[pc + 3]
#define A4 w[pc + 4]
#define A5 w[pc + 5]

#define WAIT(kind, reg, nres, t)                                             \
    do {                                                                     \
        c->wait = (kind);                                                    \
        c->wait_reg = (reg);                                                 \
        c->wait_nres = (nres);                                               \
        c->wait_tail = (t);                                                  \
    } while (0)

#if VM_GOTO
#define VM_LABEL(name, kinds) &&L_##name,
    static const void *const table[OP_COUNT] = { VM_OPS(VM_LABEL) };
#undef VM_LABEL
#define DISPATCH() goto *table[w[pc]]
#define CASE(name) L_##name:
#define NEXT(n) do { pc += (n); DISPATCH(); } while (0)
#else
#define CASE(name) case OP_##name:
#define NEXT(n) do { pc += (n); goto top; } while (0)
#endif

    /* What the resume that started this run left to do first. */
    switch (c->pending) {
    case P_RETURN:
        c->pending = P_NONE;
        goto do_return;
    case P_CALL:
    case P_TAIL:
        callee = c->pend_func;
        base = c->pend_base;
        tail = c->pending == P_TAIL;
        c->pending = P_NONE;
        if (tail) goto do_tail;
        goto do_call;
    default:
        break;
    }

#if VM_GOTO
    DISPATCH();
#else
top:
    switch (w[pc]) {
#endif

    CASE(UNREACHABLE) { SAVE(); return trap(env, c, A_UNREACHABLE, A_OK); }
    CASE(CONST32) { r[A1] = A2; NEXT(3); }
    CASE(CONST64) { r[A1] = (uint64_t)A2 | ((uint64_t)A3 << 32); NEXT(4); }
    CASE(MOV) { r[A1] = r[A2]; NEXT(3); }

/* Each of these also has its `_I' form, the second operand the immediate
 * word: as is for i32, sign-extended for i64. */
#define BIN32(name, expr)                                                    \
    CASE(name) {                                                             \
        uint32_t a = U32(r[A2]), b = U32(r[A3]);                             \
        r[A1] = (uint32_t)(expr);                                            \
        NEXT(4);                                                             \
    }                                                                        \
    CASE(name##_I) {                                                         \
        uint32_t a = U32(r[A2]), b = A3;                                     \
        r[A1] = (uint32_t)(expr);                                            \
        NEXT(4);                                                             \
    }
#define BIN64(name, expr)                                                    \
    CASE(name) {                                                             \
        uint64_t a = r[A2], b = r[A3];                                       \
        r[A1] = (uint64_t)(expr);                                            \
        NEXT(4);                                                             \
    }                                                                        \
    CASE(name##_I) {                                                         \
        uint64_t a = r[A2], b = (uint64_t)(int64_t)S32(A3);                  \
        r[A1] = (uint64_t)(expr);                                            \
        NEXT(4);                                                             \
    }
/* A comparison, then the branch on it: forward or back, on two registers or
 * on a register and an immediate. A back-edge is charged and counted as
 * BR_IF_BACK is. */
#define BRC(t, cmp, ty, imm, expr)                                           \
    CASE(BR_##t##_##cmp) {                                                   \
        ty a = (ty)r[A1], b = (ty)r[A2];                                     \
        if (expr) { pc = A3; NEXT(0); }                                      \
        NEXT(4);                                                             \
    }                                                                        \
    CASE(BR_##t##_##cmp##_I) {                                               \
        ty a = (ty)r[A1], b = (ty)(imm);                                     \
        if (expr) { pc = A3; NEXT(0); }                                      \
        NEXT(4);                                                             \
    }                                                                        \
    CASE(BR_##t##_##cmp##_BACK) {                                            \
        ty a = (ty)r[A1], b = (ty)r[A2];                                     \
        if (expr) {                                                          \
            uint32_t t_ = A3, wt_ = A4;                                      \
            CHARGE(1);                                                       \
            pc = t_;                                                         \
            TICK(wt_);                                                       \
            NEXT(0);                                                         \
        }                                                                    \
        NEXT(5);                                                             \
    }                                                                        \
    CASE(BR_##t##_##cmp##_I_BACK) {                                          \
        ty a = (ty)r[A1], b = (ty)(imm);                                     \
        if (expr) {                                                          \
            uint32_t t_ = A3, wt_ = A4;                                      \
            CHARGE(1);                                                       \
            pc = t_;                                                         \
            TICK(wt_);                                                       \
            NEXT(0);                                                         \
        }                                                                    \
        NEXT(5);                                                             \
    }
#define CMP32(cmp, expr)                                                     \
    BIN32(I32_##cmp, expr) BRC(I32, cmp, uint32_t, A2, expr)
#define CMP64(cmp, expr)                                                     \
    BIN64(I64_##cmp, expr)                                                   \
    BRC(I64, cmp, uint64_t, (uint64_t)(int64_t)S32(A2), expr)
    BIN32(I32_ADD, a + b)
    BIN32(I32_SUB, a - b)
    BIN32(I32_MUL, a * b)
    CASE(I32_DIV_S) {
        uint32_t a = U32(r[A2]), b = U32(r[A3]);
        if (b == 0) { SAVE(); return trap(env, c, A_DIV0, A_OK); }
        if (a == 0x80000000u && b == 0xFFFFFFFFu) {
            SAVE(); return trap(env, c, A_OVERFLOW, A_OK);
        }
        r[A1] = (uint32_t)(S32(a) / S32(b));
        NEXT(4);
    }
    CASE(I32_DIV_U) {
        uint32_t a = U32(r[A2]), b = U32(r[A3]);
        if (b == 0) { SAVE(); return trap(env, c, A_DIV0, A_OK); }
        r[A1] = a / b;
        NEXT(4);
    }
    CASE(I32_REM_S) {
        uint32_t a = U32(r[A2]), b = U32(r[A3]);
        if (b == 0) { SAVE(); return trap(env, c, A_DIV0, A_OK); }
        r[A1] = (a == 0x80000000u && b == 0xFFFFFFFFu)
                    ? 0 : (uint32_t)(S32(a) % S32(b));
        NEXT(4);
    }
    CASE(I32_REM_U) {
        uint32_t a = U32(r[A2]), b = U32(r[A3]);
        if (b == 0) { SAVE(); return trap(env, c, A_DIV0, A_OK); }
        r[A1] = a % b;
        NEXT(4);
    }
    BIN32(I32_AND, a & b)
    BIN32(I32_OR, a | b)
    BIN32(I32_XOR, a ^ b)
    BIN32(I32_SHL, a << (b & 31))
    BIN32(I32_SHR_S, sar32(a, b & 31))
    BIN32(I32_SHR_U, a >> (b & 31))
    BIN32(I32_ROTL, (a << (b & 31)) | (a >> ((32 - (b & 31)) & 31)))
    BIN32(I32_ROTR, (a >> (b & 31)) | (a << ((32 - (b & 31)) & 31)))
    CMP32(EQ, a == b)
    CMP32(NE, a != b)
    CMP32(LT_S, S32(a) < S32(b))
    CMP32(LT_U, a < b)
    CMP32(GT_S, S32(a) > S32(b))
    CMP32(GT_U, a > b)
    CMP32(LE_S, S32(a) <= S32(b))
    CMP32(LE_U, a <= b)
    CMP32(GE_S, S32(a) >= S32(b))
    CMP32(GE_U, a >= b)

    BIN64(I64_ADD, a + b)
    BIN64(I64_SUB, a - b)
    BIN64(I64_MUL, a * b)
    CASE(I64_DIV_S) {
        uint64_t a = r[A2], b = r[A3];
        if (b == 0) { SAVE(); return trap(env, c, A_DIV0, A_OK); }
        if (a == 0x8000000000000000ull && b == UINT64_MAX) {
            SAVE(); return trap(env, c, A_OVERFLOW, A_OK);
        }
        r[A1] = (uint64_t)(S64(a) / S64(b));
        NEXT(4);
    }
    CASE(I64_DIV_U) {
        uint64_t a = r[A2], b = r[A3];
        if (b == 0) { SAVE(); return trap(env, c, A_DIV0, A_OK); }
        r[A1] = a / b;
        NEXT(4);
    }
    CASE(I64_REM_S) {
        uint64_t a = r[A2], b = r[A3];
        if (b == 0) { SAVE(); return trap(env, c, A_DIV0, A_OK); }
        r[A1] = (a == 0x8000000000000000ull && b == UINT64_MAX)
                    ? 0 : (uint64_t)(S64(a) % S64(b));
        NEXT(4);
    }
    CASE(I64_REM_U) {
        uint64_t a = r[A2], b = r[A3];
        if (b == 0) { SAVE(); return trap(env, c, A_DIV0, A_OK); }
        r[A1] = a % b;
        NEXT(4);
    }
    BIN64(I64_AND, a & b)
    BIN64(I64_OR, a | b)
    BIN64(I64_XOR, a ^ b)
    BIN64(I64_SHL, a << (b & 63))
    BIN64(I64_SHR_S, sar64(a, (unsigned)(b & 63)))
    BIN64(I64_SHR_U, a >> (b & 63))
    BIN64(I64_ROTL, (a << (b & 63)) | (a >> ((64 - (b & 63)) & 63)))
    BIN64(I64_ROTR, (a >> (b & 63)) | (a << ((64 - (b & 63)) & 63)))
    CMP64(EQ, a == b)
    CMP64(NE, a != b)
    CMP64(LT_S, S64(a) < S64(b))
    CMP64(LT_U, a < b)
    CMP64(GT_S, S64(a) > S64(b))
    CMP64(GT_U, a > b)
    CMP64(LE_S, S64(a) <= S64(b))
    CMP64(LE_U, a <= b)
    CMP64(GE_S, S64(a) >= S64(b))
    CMP64(GE_U, a >= b)

#define UN(name, expr)                                                       \
    CASE(name) { uint64_t a = r[A2]; r[A1] = (uint64_t)(expr); NEXT(3); }
    UN(I32_EQZ, U32(a) == 0)
    UN(I32_CLZ, clz32(U32(a)))
    UN(I32_CTZ, ctz32(U32(a)))
    UN(I32_POPCNT, pop32(U32(a)))
    UN(I64_EQZ, a == 0)
    UN(I64_CLZ, clz64(a))
    UN(I64_CTZ, ctz64(a))
    UN(I64_POPCNT, pop64(a))
    UN(I32_WRAP_I64, U32(a))
    UN(I64_EXTEND_I32_S, (uint64_t)(int64_t)S32(a))
    UN(I64_EXTEND_I32_U, (uint64_t)U32(a))
    UN(I32_EXTEND8_S, sext32(a, 8))
    UN(I32_EXTEND16_S, sext32(a, 16))
    UN(I64_EXTEND8_S, sext(a, 8))
    UN(I64_EXTEND16_S, sext(a, 16))
    UN(I64_EXTEND32_S, sext(a, 32))

    CASE(SELECT) { r[A1] = U32(r[A2]) ? r[A3] : r[A4]; NEXT(5); }

    CASE(GLOBAL_GET) {
        if (c->gcell[A2]) {
            WAIT(W_RESULTS, A1, 1, 0);
            pc += 3;
            SAVE();
            return enif_make_tuple5(env, A_GLOBAL_GET, self,
                                    enif_make_uint(env, w[pc - 1]),
                                    fuel_term(env, c), dirty_term(env, c));
        }
        r[A1] = c->globals[A2];
        NEXT(3);
    }
    CASE(GLOBAL_SET) {
        if (c->gcell[A1]) {
            ERL_NIF_TERM g = enif_make_uint(env, A1),
                         v = enif_make_uint64(env, r[A2]);
            WAIT(W_RESULTS, 0, 0, 0);
            pc += 3;
            SAVE();
            return enif_make_tuple6(env, A_GLOBAL_SET, self, g, v,
                                    fuel_term(env, c), dirty_term(env, c));
        }
        c->globals[A1] = r[A2];
        if (!c->gdirty[A1]) {
            c->gdirty[A1] = 1;
            c->gwritten[c->nwritten++] = A1;
        }
        NEXT(3);
    }

/* The effective address: the i32 address unsigned plus the offset, in 64
 * bits so it never wraps, checked against the size published now. */
#define ADDR(n)                                                              \
    do {                                                                     \
        ea = (uint64_t)U32(r[A2]) + (uint64_t)A3;                            \
        nb = (n);                                                            \
        if (!mem || !inb(mem, ea, nb)) { SAVE(); goto oob; }                 \
    } while (0)
#define LOAD(name, n, conv)                                                  \
    CASE(name) {                                                             \
        uint64_t v;                                                          \
        ADDR(n);                                                             \
        v = load_n(mem->base + ea, n);                                       \
        r[A1] = (uint64_t)(conv);                                            \
        NEXT(4);                                                             \
    }
    LOAD(I32_LOAD, 4, U32(v))
    LOAD(I64_LOAD, 8, v)
    LOAD(I32_LOAD8_S, 1, sext32((uint32_t)v, 8))
    LOAD(I32_LOAD8_U, 1, (uint8_t)v)
    LOAD(I32_LOAD16_S, 2, sext32((uint32_t)v, 16))
    LOAD(I32_LOAD16_U, 2, (uint16_t)v)
    LOAD(I64_LOAD8_S, 1, sext(v, 8))
    LOAD(I64_LOAD8_U, 1, (uint8_t)v)
    LOAD(I64_LOAD16_S, 2, sext(v, 16))
    LOAD(I64_LOAD16_U, 2, (uint16_t)v)
    LOAD(I64_LOAD32_S, 4, sext(v, 32))
    LOAD(I64_LOAD32_U, 4, (uint32_t)v)
/* A store names the address in its first register and the value in its
 * second, so the address register is A1 here. */
#define STORE(name, n)                                                       \
    CASE(name) {                                                             \
        ea = (uint64_t)U32(r[A1]) + (uint64_t)A3;                            \
        nb = (n);                                                            \
        if (!mem || !inb(mem, ea, nb)) { SAVE(); goto oob; }                 \
        store_n(mem->base + ea, n, r[A2]);                                   \
        NEXT(4);                                                             \
    }
    STORE(I32_STORE, 4)
    STORE(I64_STORE, 8)
    STORE(I32_STORE8, 1)
    STORE(I32_STORE16, 2)
    STORE(I64_STORE8, 1)
    STORE(I64_STORE16, 2)
    STORE(I64_STORE32, 4)
    CASE(MEMORY_SIZE) {
        r[A1] = mem ? (uint32_t)(msize(mem) / 65536) : 0;
        NEXT(2);
    }

/* SIMD: the integer subset in `VM_SIMD'. Every operand is read before the
 * result is written, so a result may land on an operand. A lane index comes
 * from the code, so it is masked to the lanes there are. */
#define VADDR(n)                                                             \
    do {                                                                     \
        ea = (uint64_t)U32(r[A2]) + (uint64_t)A3;                            \
        nb = (n);                                                            \
        if (!mem || !inb(mem, ea, nb)) { SAVE(); goto oob; }                 \
    } while (0)
    CASE(V128_CONST) {
        r[A1] = (uint64_t)A2 | ((uint64_t)A3 << 32);
        r[A1 + 1] = (uint64_t)A4 | ((uint64_t)A5 << 32);
        NEXT(6);
    }
    CASE(V128_LOAD) {
        v128_t v;
        VADDR(16);
        v.lo = load_n(mem->base + ea, 8);
        v.hi = load_n(mem->base + ea + 8, 8);
        vput(r, A1, v);
        NEXT(4);
    }
    CASE(V128_STORE) {
        v128_t v = vget(r, A2);
        ea = (uint64_t)U32(r[A1]) + (uint64_t)A3;
        nb = 16;
        if (!mem || !inb(mem, ea, nb)) { SAVE(); goto oob; }
        store_n(mem->base + ea, 8, v.lo);
        store_n(mem->base + ea + 8, 8, v.hi);
        NEXT(4);
    }
    CASE(V128_LOAD8X8_U) {
        uint64_t b;
        uint32_t o[4];
        VADDR(8);
        b = load_n(mem->base + ea, 8);
        for (unsigned i = 0; i < 4; i++)
            o[i] = (uint32_t)((b >> (16 * i)) & 0xFF)
                 | (uint32_t)(((b >> (16 * i + 8)) & 0xFF) << 16);
        vput(r, A1, of32(o[0], o[1], o[2], o[3]));
        NEXT(4);
    }
    CASE(V128_LOAD16X4_U) {
        uint64_t b;
        VADDR(8);
        b = load_n(mem->base + ea, 8);
        vput(r, A1, of32((uint16_t)b, (uint16_t)(b >> 16),
                         (uint16_t)(b >> 32), (uint16_t)(b >> 48)));
        NEXT(4);
    }
    CASE(V128_LOAD32_SPLAT) {
        uint32_t x;
        VADDR(4);
        x = (uint32_t)load_n(mem->base + ea, 4);
        vput(r, A1, of32(x, x, x, x));
        NEXT(4);
    }
    CASE(I32X4_SPLAT) {
        uint32_t x = U32(r[A2]);
        vput(r, A1, of32(x, x, x, x));
        NEXT(3);
    }
    CASE(I64X2_SPLAT) {
        v128_t v;
        v.lo = v.hi = r[A2];
        vput(r, A1, v);
        NEXT(3);
    }
    CASE(I16X8_EXTRACT_LANE_U) {
        r[A1] = lane16(vget(r, A2), A3 & 7);
        NEXT(4);
    }
    CASE(I32X4_EXTRACT_LANE) {
        r[A1] = lane32(vget(r, A2), A3 & 3);
        NEXT(4);
    }
    CASE(I64X2_EXTRACT_LANE) {
        v128_t v = vget(r, A2);
        r[A1] = (A3 & 1) ? v.hi : v.lo;
        NEXT(4);
    }
    CASE(I32X4_REPLACE_LANE) {
        v128_t v = vget(r, A2);
        uint32_t o[4], i = A4 & 3;
        for (unsigned k = 0; k < 4; k++) o[k] = lane32(v, k);
        o[i] = U32(r[A3]);
        vput(r, A1, of32(o[0], o[1], o[2], o[3]));
        NEXT(5);
    }
#define V32(name, expr)                                                      \
    CASE(name) {                                                             \
        v128_t x = vget(r, A2), y = vget(r, A3);                             \
        uint32_t o[4];                                                       \
        for (unsigned i = 0; i < 4; i++) {                                   \
            uint32_t a = lane32(x, i), b = lane32(y, i);                     \
            o[i] = (uint32_t)(expr);                                         \
        }                                                                    \
        vput(r, A1, of32(o[0], o[1], o[2], o[3]));                           \
        NEXT(4);                                                             \
    }
#define VTRUE(c) ((c) ? 0xFFFFFFFFu : 0u)
    V32(I32X4_ADD, a + b)
    V32(I32X4_SUB, a - b)
    V32(I32X4_MUL, a * b)
    V32(I32X4_EQ, VTRUE(a == b))
    V32(I32X4_NE, VTRUE(a != b))
    V32(I32X4_LT_S, VTRUE(S32(a) < S32(b)))
    V32(I32X4_LT_U, VTRUE(a < b))
    V32(I32X4_GT_S, VTRUE(S32(a) > S32(b)))
    V32(I32X4_GE_S, VTRUE(S32(a) >= S32(b)))
    V32(I32X4_GE_U, VTRUE(a >= b))
#define VSHIFT32(name, expr)                                                 \
    CASE(name) {                                                             \
        v128_t x = vget(r, A2);                                              \
        uint32_t s = U32(r[A3]) & 31, o[4];                                  \
        for (unsigned i = 0; i < 4; i++) {                                   \
            uint32_t a = lane32(x, i);                                       \
            o[i] = (uint32_t)(expr);                                         \
        }                                                                    \
        vput(r, A1, of32(o[0], o[1], o[2], o[3]));                           \
        NEXT(4);                                                             \
    }
    VSHIFT32(I32X4_SHL, a << s)
    VSHIFT32(I32X4_SHR_S, sar32(a, s))
    VSHIFT32(I32X4_SHR_U, a >> s)
#define V64(name, lo_, hi_)                                                  \
    CASE(name) {                                                             \
        v128_t x = vget(r, A2), y = vget(r, A3), v;                          \
        (void)y;                                                             \
        v.lo = (lo_);                                                        \
        v.hi = (hi_);                                                        \
        vput(r, A1, v);                                                      \
        NEXT(4);                                                             \
    }
    V64(I64X2_ADD, x.lo + y.lo, x.hi + y.hi)
    V64(I64X2_SUB, x.lo - y.lo, x.hi - y.hi)
    V64(I64X2_MUL, x.lo * y.lo, x.hi * y.hi)
    V64(V128_AND, x.lo & y.lo, x.hi & y.hi)
    V64(V128_OR, x.lo | y.lo, x.hi | y.hi)
    CASE(I64X2_SHL) {
        v128_t x = vget(r, A2);
        unsigned s = U32(r[A3]) & 63;
        x.lo <<= s;
        x.hi <<= s;
        vput(r, A1, x);
        NEXT(4);
    }
    CASE(I64X2_SHR_U) {
        v128_t x = vget(r, A2);
        unsigned s = U32(r[A3]) & 63;
        x.lo >>= s;
        x.hi >>= s;
        vput(r, A1, x);
        NEXT(4);
    }
    /* Sixteen lane indices in four words, a byte each; an index of 16 or
     * more picks from the second operand. */
    CASE(I8X16_SHUFFLE) {
        v128_t x = vget(r, A2), y = vget(r, A3), v;
        v.lo = v.hi = 0;
        for (unsigned i = 0; i < 16; i++) {
            unsigned k = (w[pc + 4 + i / 4] >> (8 * (i % 4))) & 31;
            uint64_t b = k < 16 ? lane8(x, k) : lane8(y, k - 16);
            if (i < 8) v.lo |= b << (8 * i);
            else v.hi |= b << (8 * (i - 8));
        }
        vput(r, A1, v);
        NEXT(8);
    }

/* Floats, by the rules above `f32_of'. Operands are read before the result
 * is written, which may be to the same register. */
#define FBIN32(name, expr)                                                   \
    CASE(name) {                                                             \
        uint64_t ua = r[A2], ub = r[A3];                                     \
        if (nan32(ua)) r[A1] = quiet32(ua);                                  \
        else if (nan32(ub)) r[A1] = quiet32(ub);                             \
        else { float a = f32_of(ua), b = f32_of(ub); r[A1] = made32(expr); } \
        NEXT(4);                                                             \
    }
#define FBIN64(name, expr)                                                   \
    CASE(name) {                                                             \
        uint64_t ua = r[A2], ub = r[A3];                                     \
        if (nan64(ua)) r[A1] = quiet64(ua);                                  \
        else if (nan64(ub)) r[A1] = quiet64(ub);                             \
        else { double a = f64_of(ua), b = f64_of(ub); r[A1] = made64(expr); }\
        NEXT(4);                                                             \
    }
/* min and max choose an operand, so nothing is made. */
#define FPICK(name, nan, quiet, pick)                                        \
    CASE(name) {                                                             \
        uint64_t ua = r[A2], ub = r[A3];                                     \
        if (nan(ua)) r[A1] = quiet(ua);                                      \
        else if (nan(ub)) r[A1] = quiet(ub);                                 \
        else r[A1] = pick(ua, ub);                                           \
        NEXT(4);                                                             \
    }
#define FCMP(name, conv, expr)                                               \
    CASE(name) {                                                             \
        uint64_t ua = r[A2], ub = r[A3];                                     \
        r[A1] = (expr) ? 1u : 0u;                                            \
        (void)ua; (void)ub;                                                  \
        NEXT(4);                                                             \
    }
    FBIN32(F32_ADD, a + b)
    /* `sub' is `add' of the negation, so a NaN second operand comes back
     * with its sign flipped (`wasm_num_float:sub/3'). */
    CASE(F32_SUB) {
        uint64_t ua = r[A2], ub = r[A3];
        if (nan32(ua)) r[A1] = quiet32(ua);
        else if (nan32(ub)) r[A1] = quiet32(ub ^ F32_SIGN);
        else r[A1] = made32(f32_of(ua) - f32_of(ub));
        NEXT(4);
    }
    FBIN32(F32_MUL, a * b)
    FBIN32(F32_DIV, a / b)
    FPICK(F32_MIN, nan32, quiet32, fmin32)
    FPICK(F32_MAX, nan32, quiet32, fmax32)
    CASE(F32_COPYSIGN) {
        r[A1] = ((uint32_t)r[A2] & ~F32_SIGN) | ((uint32_t)r[A3] & F32_SIGN);
        NEXT(4);
    }
    FCMP(F32_EQ, f32_of, f32_of(ua) == f32_of(ub))
    FCMP(F32_NE, f32_of, f32_of(ua) != f32_of(ub))
    FCMP(F32_LT, f32_of, f32_of(ua) < f32_of(ub))
    FCMP(F32_GT, f32_of, f32_of(ua) > f32_of(ub))
    FCMP(F32_LE, f32_of, f32_of(ua) <= f32_of(ub))
    FCMP(F32_GE, f32_of, f32_of(ua) >= f32_of(ub))
    FBIN64(F64_ADD, a + b)
    CASE(F64_SUB) {
        uint64_t ua = r[A2], ub = r[A3];
        if (nan64(ua)) r[A1] = quiet64(ua);
        else if (nan64(ub)) r[A1] = quiet64(ub ^ F64_SIGN);
        else r[A1] = made64(f64_of(ua) - f64_of(ub));
        NEXT(4);
    }
    FBIN64(F64_MUL, a * b)
    FBIN64(F64_DIV, a / b)
    FPICK(F64_MIN, nan64, quiet64, fmin64)
    FPICK(F64_MAX, nan64, quiet64, fmax64)
    CASE(F64_COPYSIGN) {
        r[A1] = (r[A2] & ~F64_SIGN) | (r[A3] & F64_SIGN);
        NEXT(4);
    }
    FCMP(F64_EQ, f64_of, f64_of(ua) == f64_of(ub))
    FCMP(F64_NE, f64_of, f64_of(ua) != f64_of(ub))
    FCMP(F64_LT, f64_of, f64_of(ua) < f64_of(ub))
    FCMP(F64_GT, f64_of, f64_of(ua) > f64_of(ub))
    FCMP(F64_LE, f64_of, f64_of(ua) <= f64_of(ub))
    FCMP(F64_GE, f64_of, f64_of(ua) >= f64_of(ub))

    CASE(F32_ABS) { r[A1] = (uint32_t)r[A2] & ~F32_SIGN; NEXT(3); }
    CASE(F32_NEG) { r[A1] = (uint32_t)r[A2] ^ F32_SIGN; NEXT(3); }
#define FROUND(name, nan, of, made, fn)                                      \
    CASE(name) {                                                             \
        uint64_t ua = r[A2];                                                 \
        r[A1] = nan(ua) ? ua : made(fn(of(ua)));                             \
        NEXT(3);                                                             \
    }
    FROUND(F32_CEIL, nan32, f32_of, made32, ceilf)
    FROUND(F32_FLOOR, nan32, f32_of, made32, floorf)
    FROUND(F32_TRUNC, nan32, f32_of, made32, truncf)
    FROUND(F32_NEAREST, nan32, f32_of, made32, nearbyintf)
    CASE(F32_SQRT) {
        uint64_t ua = r[A2];
        r[A1] = nan32(ua) ? quiet32(ua) : made32(sqrtf(f32_of(ua)));
        NEXT(3);
    }
    CASE(F64_ABS) { r[A1] = r[A2] & ~F64_SIGN; NEXT(3); }
    CASE(F64_NEG) { r[A1] = r[A2] ^ F64_SIGN; NEXT(3); }
    FROUND(F64_CEIL, nan64, f64_of, made64, ceil)
    FROUND(F64_FLOOR, nan64, f64_of, made64, floor)
    FROUND(F64_TRUNC, nan64, f64_of, made64, trunc)
    FROUND(F64_NEAREST, nan64, f64_of, made64, nearbyint)
    CASE(F64_SQRT) {
        uint64_t ua = r[A2];
        r[A1] = nan64(ua) ? quiet64(ua) : made64(sqrt(f64_of(ua)));
        NEXT(3);
    }

/* A float to an integer that traps as `wasm_num_trunc' does: NaN and the
 * infinities with no context, a finite value out of range with the value,
 * which crosses as its width and bits. */
#define TRUNC(name, width, get, lo, hi, store)                               \
    CASE(name) {                                                             \
        uint64_t ua = r[A2];                                                 \
        double t = 0;                                                        \
        switch (trunc_in(get(ua), lo, hi, &t)) {                             \
        case 0: break;                                                       \
        case 1: SAVE(); return trap(env, c, A_INVALID_CONV, A_OK);           \
        case 2: SAVE(); return trap(env, c, A_OVERFLOW, A_OK);               \
        default:                                                             \
            SAVE();                                                          \
            return trap(env, c, A_OVERFLOW,                                  \
                        enif_make_tuple2(env, enif_make_uint(env, width),    \
                                         enif_make_uint64(env, ua)));        \
        }                                                                    \
        r[A1] = (store);                                                     \
        NEXT(3);                                                             \
    }
    TRUNC(I32_TRUNC_F32_S, 32, f32_of, -P31, P31, (uint32_t)(int32_t)t)
    TRUNC(I32_TRUNC_F32_U, 32, f32_of, 0.0, P32, (uint32_t)t)
    TRUNC(I32_TRUNC_F64_S, 64, f64_of, -P31, P31, (uint32_t)(int32_t)t)
    TRUNC(I32_TRUNC_F64_U, 64, f64_of, 0.0, P32, (uint32_t)t)
    TRUNC(I64_TRUNC_F32_S, 32, f32_of, -P63, P63, (uint64_t)(int64_t)t)
    TRUNC(I64_TRUNC_F32_U, 32, f32_of, 0.0, P64, (uint64_t)t)
    TRUNC(I64_TRUNC_F64_S, 64, f64_of, -P63, P63, (uint64_t)(int64_t)t)
    TRUNC(I64_TRUNC_F64_U, 64, f64_of, 0.0, P64, (uint64_t)t)
    UN(I32_TRUNC_SAT_F32_S, sat_i32(f32_of(a)))
    UN(I32_TRUNC_SAT_F32_U, sat_u32(f32_of(a)))
    UN(I32_TRUNC_SAT_F64_S, sat_i32(f64_of(a)))
    UN(I32_TRUNC_SAT_F64_U, sat_u32(f64_of(a)))
    UN(I64_TRUNC_SAT_F32_S, sat_i64(f32_of(a)))
    UN(I64_TRUNC_SAT_F32_U, sat_u64(f32_of(a)))
    UN(I64_TRUNC_SAT_F64_S, sat_i64(f64_of(a)))
    UN(I64_TRUNC_SAT_F64_U, sat_u64(f64_of(a)))
    UN(F32_CONVERT_I32_S, of_f32((float)S32(a)))
    UN(F32_CONVERT_I32_U, of_f32((float)U32(a)))
    UN(F32_CONVERT_I64_S, of_f32((float)S64(a)))
    UN(F32_CONVERT_I64_U, of_f32((float)a))
    UN(F64_CONVERT_I32_S, of_f64((double)S32(a)))
    UN(F64_CONVERT_I32_U, of_f64((double)U32(a)))
    UN(F64_CONVERT_I64_S, of_f64((double)S64(a)))
    UN(F64_CONVERT_I64_U, of_f64((double)a))
    /* A NaN keeps its sign: demoted it is canonical, promoted its payload
     * moves to the top of the wider mantissa and it is made quiet. */
    UN(F32_DEMOTE_F64, nan64(a) ? (uint32_t)((a >> 32) & F32_SIGN) | F32_CANON
                                : of_f32((float)f64_of(a)))
    UN(F64_PROMOTE_F32,
       nan32(a) ? ((uint64_t)((uint32_t)a & F32_SIGN) << 32)
                      | 0x7FF0000000000000ull
                      | ((uint64_t)((uint32_t)a & 0x7FFFFFu) << 29) | F64_QUIET
                : of_f64((double)f32_of(a)))

    /* Growing is Erlang's: the memory library maps the pages and keeps the
     * limits, and the size the engine reads on every access follows. */
    CASE(MEMORY_GROW) {
        ERL_NIF_TERM d = enif_make_uint(env, U32(r[A2]));
        WAIT(W_RESULTS, A1, 1, 0);
        pc += 3;
        SAVE();
        return enif_make_tuple5(env, A_MEMORY_GROW, self, d,
                                fuel_term(env, c), dirty_term(env, c));
    }
/* A fill or copy in bounds and no longer than BULK_MAX is done here; any
 * other goes to Erlang, which does the long ones and traps on the rest. */
#define BULK_MAX 65536u
    CASE(MEMORY_FILL) {
        uint64_t d = U32(r[A1]), n = U32(r[A3]);
        /* In bounds before any arithmetic on the base, which is null for
         * a memory of no pages; nothing to write when the length is 0. */
        if (mem && n <= BULK_MAX && inb(mem, d, n)) {
            /* Counted by its length: a run of fills is straight-line code
             * that takes far longer than its words. A yield here runs the
             * fill when it resumes. */
            TICK(1 + (n >> 2));
            if (n) guest_fill(mem->base + d, (uint8_t)(r[A2] & 0xFF), n);
            NEXT(4);
        }
        WAIT(W_RESULTS, 0, 0, 0);
        {
            ERL_NIF_TERM e[7] = {
                A_MEMORY_FILL, self, enif_make_uint64(env, d),
                enif_make_uint(env, U32(r[A2])), enif_make_uint64(env, n),
                fuel_term(env, c), dirty_term(env, c)};
            pc += 4;
            SAVE();
            return enif_make_tuple_from_array(env, e, 7);
        }
    }
    CASE(MEMORY_COPY) {
        uint64_t d = U32(r[A1]), sa = U32(r[A2]), n = U32(r[A3]);
        if (mem && n <= BULK_MAX && inb(mem, d, n) && inb(mem, sa, n)) {
            TICK(1 + (n >> 2));
            if (n) guest_move(mem->base + d, mem->base + sa, n);
            NEXT(4);
        }
        WAIT(W_RESULTS, 0, 0, 0);
        {
            ERL_NIF_TERM e[7] = {
                A_MEMORY_COPY, self, enif_make_uint64(env, d),
                enif_make_uint64(env, sa), enif_make_uint64(env, n),
                fuel_term(env, c), dirty_term(env, c)};
            pc += 4;
            SAVE();
            return enif_make_tuple_from_array(env, e, 7);
        }
    }

    CASE(BR) { pc = A1; NEXT(0); }
    CASE(BR_BACK) {
        uint32_t t = A1, wt = A2;
        CHARGE(1);
        pc = t;
        TICK(wt);
        NEXT(0);
    }
    CASE(BR_IF) {
        if (U32(r[A1])) { pc = A2; NEXT(0); }
        NEXT(3);
    }
    CASE(BR_IF_BACK) {
        if (U32(r[A1])) {
            uint32_t t = A2, wt = A3;
            CHARGE(1);
            pc = t;
            TICK(wt);
            NEXT(0);
        }
        NEXT(4);
    }
    CASE(BR_UNLESS) {
        if (!U32(r[A1])) { pc = A2; NEXT(0); }
        NEXT(3);
    }
    CASE(BR_UNLESS_BACK) {
        if (!U32(r[A1])) {
            uint32_t t = A2, wt = A3;
            CHARGE(1);
            pc = t;
            TICK(wt);
            NEXT(0);
        }
        NEXT(4);
    }
    /* Unsigned, and anything past the count takes the default, the last. */
    CASE(BR_TABLE) {
        uint32_t i = U32(r[A1]), n = A2;
        pc = w[pc + 3 + (i < n ? i : n)];
        NEXT(0);
    }

    /* The clock is read before fuel is charged at every call: a yield there
     * runs the instruction again when it resumes, and must not charge it
     * twice. */
    CASE(CALL) {
        callee = A1;
        base = A2;
        TICK(CALL_WEIGHT);
        CHARGE(10);
        pc += 3;
        if (m->funcs[callee].kind == VM_FN_NATIVE) goto do_call;
        tail = 0;
        goto call_out;
    }
    CASE(RETURN_CALL) {
        callee = A1;
        base = A2;
        TICK(CALL_WEIGHT);
        CHARGE(10);
        pc += 3;
        if (m->funcs[callee].kind == VM_FN_NATIVE) goto do_tail;
        tail = 1;
        goto call_out;
    }
    CASE(CALL_INDIRECT) {
        tail = 0;
        goto indirect;
    }
    CASE(RETURN_CALL_INDIRECT) {
        tail = 1;
        goto indirect;
    }

    /* A checkpoint the lowering writes into straight-line code: the clock is
     * read here, as at a back-edge, and nothing is charged. */
    CASE(POLL) {
        pc += 1;
        TICK(STEPS);
        NEXT(0);
    }
    /* Counted as a call is, so a deep stack unwinding still reads the clock;
     * a yield here runs the return again when it resumes. */
    CASE(RETURN) {
        TICK(CALL_WEIGHT);
        goto do_return;
    }

#if !VM_GOTO
    default:
        SAVE();
        return trap(env, c, A_UNREACHABLE, A_OK);
    }
#endif

/* A call through a table. Run here when the table is one the module alone
 * decides, the slot holds a function the engine runs, and its type is the
 * very type named; everything else, a trap included, is Erlang's, which
 * resolves it as the interpreter does and either makes the call or answers
 * {enter, F}. */
indirect:
    {
        uint32_t i = U32(r[A1]), ty = A2, view = A4;
        const vtype_t *t = &m->types[ty];
        base = A5;
        TICK(CALL_WEIGHT);
        CHARGE(10);
        if (view != VM_NO_VIEW && i < m->views[view].len) {
            uint32_t f = m->slots[m->views[view].off + i];
            if (f != VM_NULL_SLOT && m->funcs[f].kind == VM_FN_NATIVE
                && m->funcs[f].canon == t->canon
                && m->funcs[f].nparams == t->nparams
                && m->funcs[f].nresults == t->nresults) {
                callee = f;
                pc += 6;
                if (tail) goto do_tail;
                goto do_call;
            }
        }
        {
            ERL_NIF_TERM e[9] = {
                tail ? A_TAIL_CALL_INDIRECT : A_CALL_INDIRECT, self,
                enif_make_uint(env, ty), enif_make_uint(env, A3),
                enif_make_uint(env, i), bits_list(env, r + base, t->nparams),
                enif_make_uint(env, c->depth), 0, 0};
            c->wait = W_INDIRECT;
            c->wait_reg = tail ? 0 : base;
            c->wait_nres = t->nresults;
            c->wait_type = ty;
            c->wait_tail = tail;
            pc += 6;
            SAVE();
            e[7] = fuel_term(env, c);
            e[8] = dirty_term(env, c);
            return enif_make_tuple_from_array(env, e, 9);
        }
    }

/* Erlang makes the call: a host function, another instance's, or one the
 * engine cannot run. Its results come back with the next `vm_resume', into
 * the arguments' registers, or for a tail call into the frame's first ones,
 * to be returned. */
call_out:
    {
        const vfunc_t *g = &m->funcs[callee];
        ERL_NIF_TERM e[7] = {
            tail ? A_TAIL_CALL : A_CALL, self, enif_make_uint(env, callee),
            bits_list(env, r + base, g->nparams),
            enif_make_uint(env, c->depth), 0, 0};
        WAIT(W_RESULTS, tail ? 0 : base, g->nresults, tail);
        SAVE();
        e[5] = fuel_term(env, c);
        e[6] = dirty_term(env, c);
        return enif_make_tuple_from_array(env, e, 7);
    }

/* Enter `callee' with its arguments from `base'; `pc' is where to come back
 * to. As `wasm_exec:enter/5' checks it: before the frame, at the caller's
 * depth. */
do_call:
    {
        const vfunc_t *g = &m->funcs[callee];
        int room;
        if (c->depth >= c->max_depth) { SAVE(); goto stack; }
        room = push_frame(c, pc);
        if (room == 2) { tail = 0; goto grow_call; }
        if (!room) { SAVE(); goto stack; }
        c->fp += base;
        room = reserve(c, g->frame);
        if (room != 1) {
            c->fp -= base;
            c->nframes--;
            if (room == 2) { tail = 0; goto grow_call; }
            SAVE();
            goto stack;
        }
        c->func = callee;
        c->depth++;
        fn = g;
        w = code + fn->off;
        r = c->vs + c->fp;
        memset(r + fn->nparams, 0,
               (size_t)(fn->nlocals - fn->nparams) * sizeof *r);
        /* Counted by the registers it zeroed too: the call's own tick is a
         * constant, and a callee that zeroes half a megabyte of registers
         * would otherwise run hundreds of times between two looks at the
         * clock. The next tick looks. */
        steps -= (int64_t)fn->weight;
        pc = 0;
        NEXT(0);
    }

/* Replace the running function with `callee': its arguments move to the
 * frame's start and the depth stays, as `wasm_exec' runs a tail call. */
do_tail:
    {
        const vfunc_t *g = &m->funcs[callee];
        int room;
        memmove(r, r + base, (size_t)g->nparams * sizeof *r);
        room = reserve(c, g->frame);
        if (room == 2) {
            /* The arguments are at the frame's start now. */
            base = 0;
            tail = 1;
            goto grow_call;
        }
        if (!room) { SAVE(); goto stack; }
        c->func = callee;
        fn = g;
        w = code + fn->off;
        r = c->vs + c->fp;
        memset(r + fn->nparams, 0,
               (size_t)(fn->nlocals - fn->nparams) * sizeof *r);
        steps -= (int64_t)fn->weight;
        pc = 0;
        NEXT(0);
    }

/* The results are in the callee's first registers, which are where the
 * caller put the arguments: nothing moves. */
do_return:
    if (c->nframes == 0) {
        ERL_NIF_TERM res = bits_list(env, r, fn->nresults);
        SAVE();
        c->wait = W_NONE;
        return enif_make_tuple4(env, A_DONE, res, fuel_term(env, c),
                                dirty_term(env, c));
    }
    c->nframes--;
    c->func = c->fs[c->nframes].func;
    c->fp = c->fs[c->nframes].fp;
    pc = c->fs[c->nframes].ret_pc;
    c->depth--;
    fn = &m->funcs[c->func];
    w = code + fn->off;
    r = c->vs + c->fp;
    NEXT(0);


oob:
    return trap(env, c, A_OOB,
                enif_make_tuple2(env, enif_make_uint64(env, ea),
                                 enif_make_uint(env, nb)));
stack:
    return trap(env, c, A_STACK, enif_make_uint(env, c->depth));
out_of_fuel:
    return trap(env, c, A_FUEL, A_OK);
/* The call is made again from the top, by the run a dirty scheduler hands
 * back once the stack has grown (`vm_grow'). */
grow_call:
    c->pending = tail ? P_TAIL : P_CALL;
    c->pend_func = callee;
    c->pend_base = base;
    SAVE();
    c->yielded = 1;
    hand_off(c);
    return enif_schedule_nif(env, "wasm_vm_grow", ERL_NIF_DIRTY_JOB_CPU_BOUND,
                             vm_grow, 1, &self);
yield:
    {
        /* A slice is a whole turn. Reporting only the share of a nominal
         * millisecond it used let the scheduler run the engine for most of
         * that millisecond without switching, so a process waiting on the
         * same scheduler, or a kill, waited as long: the longest gap a
         * ticker saw was 1.6 ms against 0.3 to 0.5 ms behind a busy Erlang
         * loop (`wasm_vm_SUITE', preemption case). Ending the turn every
         * slice keeps the engine as polite as Erlang code. */
        (void)enif_consume_timeslice(env, 100);
        c->yielded = 1;
        hand_off(c);
        return enif_schedule_nif(env, "wasm_vm_run", 0, vm_run, 1, &self);
    }
#undef SAVE
#undef CHARGE
#undef TICK
}

/* Each entry point takes the continuation for as long as it runs it, a
 * yield included, and refuses one already taken or released: the term can be
 * copied to another process, and two runs at once would corrupt it. */
static int take(cont_t *c)
{
    int expect = S_IDLE;
    return __atomic_compare_exchange_n(&c->state, &expect, S_BUSY, 0,
                                       __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
}

static int state(cont_t *c)
{
    return __atomic_load_n(&c->state, __ATOMIC_ACQUIRE);
}

static void give(cont_t *c)
{
    __atomic_store_n(&c->state, S_IDLE, __ATOMIC_RELEASE);
}

/* Held by the caller: freed, and never taken again. */
static void release_held(cont_t *c)
{
    cont_free(c);
    __atomic_store_n(&c->state, S_RELEASED, __ATOMIC_RELEASE);
}

/* After a run returns anything but a yield, the continuation is free again:
 * idle while it waits for Erlang's answer, and when it is done or trapped,
 * released if its stacks grew past GROW_INLINE. Nothing can resume it then,
 * and the collector, which sees a resource as its few hundred bytes, had no
 * reason to hurry over up to 64 MiB of registers and frames. Smaller stacks
 * wait for the collector as before: freeing them at every call cost CPython
 * a call's worth of time. After a yield, or a hop to a dirty scheduler and
 * back, the rescheduled run still holds it. */
static ERL_NIF_TERM finish(cont_t *c, ERL_NIF_TERM t)
{
    if (c->yielded) {
        c->yielded = 0;
        return t;
    }
    if (c->wait == W_NONE
        && (c->vcap * sizeof *c->vs > GROW_INLINE
            || (size_t)c->fcap * sizeof *c->fs > GROW_INLINE))
        release_held(c);
    else
        give(c);
    return t;
}

/* A run, and the time it took told to the scheduler when it leaves without
 * yielding: for Erlang's answer, done or trapped. A NIF call is otherwise
 * worth one reduction, so a guest that ran for 200 us between calls out held
 * its scheduler through a hundred of those before the process was due to
 * give it up. The time is the run's to its last look at the clock: reading
 * the clock again at every exit cost CPython 7% of its speed, and what ran
 * after that look is less than one budget of steps. A yield has told the
 * scheduler already. */
static ERL_NIF_TERM run_timed(ErlNifEnv *env, cont_t *c, ERL_NIF_TERM self)
{
    ERL_NIF_TERM t = run(env, c, self);
    if (!c->yielded && c->ran >= 10)
        (void)enif_consume_timeslice(env, c->ran >= 1000 ? 100
                                                         : (int)(c->ran / 10));
    return t;
}

static ERL_NIF_TERM vm_run(ErlNifEnv *env, int argc,
                           const ERL_NIF_TERM argv[])
{
    cont_t *c;
    (void)argc;
    /* Rescheduled by a run that still holds it. */
    if (!enif_get_resource(env, argv[0], VM_CONT, (void **)&c)
        || state(c) != S_BUSY)
        return enif_make_tuple2(env, A_ERROR, A_RELEASED);
    return finish(c, run_timed(env, c, argv[0]));
}

/* On a dirty scheduler, for a run that stopped at a call whose stack needs
 * more than a normal scheduler should copy and zero: grow it, then hand the
 * run back to a normal scheduler, which makes the call again. Refused room is
 * the stack trap the call would have met. */
static ERL_NIF_TERM vm_grow(ErlNifEnv *env, int argc,
                            const ERL_NIF_TERM argv[])
{
    cont_t *c;
    (void)argc;
    if (!enif_get_resource(env, argv[0], VM_CONT, (void **)&c)
        || state(c) != S_BUSY)
        return enif_make_tuple2(env, A_ERROR, A_RELEASED);
    if ((c->grow_values && !grow_values(c, c->grow_values))
        || (c->grow_frames && !grow_frames(c, c->grow_frames))) {
        ERL_NIF_TERM t;
        c->pending = P_NONE;
        c->grow_values = 0;
        c->grow_frames = 0;
        c->yielded = 0;
        t = trap(env, c, A_STACK, enif_make_uint(env, c->depth));
        return finish(c, t);
    }
    c->grow_values = 0;
    c->grow_frames = 0;
    hand_off(c);
    return enif_schedule_nif(env, "wasm_vm_run", 0, vm_run, 1, argv);
}

/* vm_start(Code, Mem | none, Func, ArgBits, Globals, Fuel, Depth, MaxDepth)
 *
 * Runs `Func' from `Depth', the depth already reached, as `enter_top/3' does:
 * refused at `MaxDepth' or past it, and the function runs one deeper. A
 * module of more than GLOBALS_INLINE globals is set up on a dirty scheduler,
 * which reads them, and run on a normal one. */
static ERL_NIF_TERM start(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[],
                          int dirty)
{
    code_t *m;
    mem_t *mem = NULL;
    cont_t *c;
    unsigned func, depth, max_depth;
    const vfunc_t *f;
    ERL_NIF_TERM self, l, h;
    (void)argc;
    if (!enif_get_resource(env, argv[0], VM_CODE, (void **)&m)
        || !enif_get_uint(env, argv[2], &func) || func >= m->nfuncs
        || !enif_get_uint(env, argv[6], &depth)
        || !enif_get_uint(env, argv[7], &max_depth))
        return enif_make_tuple2(env, A_ERROR, A_BADARG);
    if (!enif_get_resource(env, argv[1], wasm_mem_rt, (void **)&mem))
        mem = NULL;
    f = &m->funcs[func];
    if (f->kind != VM_FN_NATIVE)
        return enif_make_tuple2(env, A_ERROR, A_NOT_NATIVE);
    c = enif_alloc_resource(VM_CONT, sizeof *c);
    if (!c) return enif_make_tuple2(env, A_ERROR, A_ENOMEM);
    memset(c, 0, sizeof *c);
    c->state = S_BUSY;
    c->globals = calloc(m->nglobals ? m->nglobals : 1, sizeof *c->globals);
    c->gcell = calloc(m->nglobals ? m->nglobals : 1, 1);
    c->gdirty = calloc(m->nglobals ? m->nglobals : 1, 1);
    c->gwritten = calloc(m->nglobals ? m->nglobals : 1, sizeof *c->gwritten);
    enif_keep_resource(m);
    c->code = m;
    if (mem) {
        enif_keep_resource(mem);
        c->mem = mem;
    }
    self = enif_make_resource(env, c);
    enif_release_resource(c);
    if (!c->globals || !c->gcell || !c->gdirty || !c->gwritten) {
        release_held(c);
        return enif_make_tuple2(env, A_ERROR, A_ENOMEM);
    }
    if (!load_globals(env, argv[4], c) || !get_fuel(env, argv[5], c)) {
        release_held(c);
        return enif_make_tuple2(env, A_ERROR, A_BADARG);
    }
    c->func = func;
    c->max_depth = max_depth;
    c->depth = depth;
    if (depth >= max_depth) {
        ERL_NIF_TERM t = trap(env, c, A_STACK, enif_make_uint(env, depth));
        release_held(c);
        return t;
    }
    c->depth = depth + 1;
    c->fp = 0;
    /* A frame is VM_MAX_FRAME registers at most, 512 KiB: always room to
     * make here, never the dirty growth's. */
    if (reserve(c, f->frame) != 1) {
        ERL_NIF_TERM t = trap(env, c, A_STACK, enif_make_uint(env, depth));
        release_held(c);
        return t;
    }
    l = argv[3];
    {
        uint32_t i = 0;
        for (; i < f->nparams; i++)
            if (!enif_get_list_cell(env, l, &h, &l)
                || !get_bits(env, h, &c->vs[i]))
                break;
        if (i != f->nparams) l = argv[0];   /* not a list: refused below */
    }
    if (!enif_is_empty_list(env, l)) {
        release_held(c);
        return enif_make_tuple2(env, A_ERROR, A_BADARG);
    }
    c->pc = 0;
    if (dirty) {
        hand_off(c);
        return enif_schedule_nif(env, "wasm_vm_run", 0, vm_run, 1, &self);
    }
    return finish(c, run_timed(env, c, self));
}

static ERL_NIF_TERM start_dirty(ErlNifEnv *env, int argc,
                                const ERL_NIF_TERM argv[])
{
    return start(env, argc, argv, 1);
}

ERL_NIF_TERM wasm_vm_start(ErlNifEnv *env, int argc,
                           const ERL_NIF_TERM argv[])
{
    code_t *m;
    if (enif_get_resource(env, argv[0], VM_CODE, (void **)&m)
        && m->nglobals > GLOBALS_INLINE)
        return enif_schedule_nif(env, "wasm_vm_start",
                                 ERL_NIF_DIRTY_JOB_CPU_BOUND, start_dirty,
                                 argc, argv);
    return start(env, argc, argv, 0);
}

/* What a resume reads before the run: the globals as Erlang has them, the
 * fuel, and the reply. 1, or 0 with the continuation given back and `*err'
 * the answer. */
static int resume_read(ErlNifEnv *env, cont_t *c, const ERL_NIF_TERM argv[],
                       ERL_NIF_TERM *err)
{
    ERL_NIF_TERM l = argv[1], h;
    const ERL_NIF_TERM *tup;
    int arity;
    if (c->wait == W_NONE || !load_globals(env, argv[2], c)
        || !get_fuel(env, argv[3], c)) {
        give(c);
        *err = enif_make_tuple2(env, A_ERROR, A_BADARG);
        return 0;
    }
    if (c->wait == W_INDIRECT && enif_get_tuple(env, l, &arity, &tup)) {
        /* Erlang resolved the slot to a function the engine runs. Its type
         * is the one the call named, or the call would have trapped there;
         * the arity is checked again, since the frame was checked for it. */
        const vtype_t *t = &c->code->types[c->wait_type];
        unsigned f;
        if (arity != 2 || !enif_is_identical(tup[0], A_ENTER)
            || !enif_get_uint(env, tup[1], &f) || f >= c->code->nfuncs
            || c->code->funcs[f].kind != VM_FN_NATIVE
            || c->code->funcs[f].nparams != t->nparams
            || c->code->funcs[f].nresults != t->nresults) {
            give(c);
            *err = enif_make_tuple2(env, A_ERROR, A_BADARG);
            return 0;
        }
        c->pending = c->wait_tail ? P_TAIL : P_CALL;
        c->pend_func = f;
        /* A tail call's arguments are still where the instruction named
         * them: read the base back from it, the instruction before `pc'. */
        {
            const vfunc_t *fn = &c->code->funcs[c->func];
            c->pend_base = c->code->code[fn->off + c->pc - 1];
        }
    } else {
        uint64_t *r = c->vs + c->fp;
        for (uint32_t i = 0; i < c->wait_nres; i++)
            if (!enif_get_list_cell(env, l, &h, &l)
                || !get_bits(env, h, &r[c->wait_reg + i])) {
                give(c);
                *err = enif_make_tuple2(env, A_ERROR, A_BADARG);
                return 0;
            }
        if (!enif_is_empty_list(env, l)) {
            give(c);
            *err = enif_make_tuple2(env, A_ERROR, A_BADARG);
            return 0;
        }
        if (c->wait_tail) c->pending = P_RETURN;
    }
    c->wait = W_NONE;
    return 1;
}

/* On a dirty scheduler, for a continuation already taken: read, then run on
 * a normal one. */
static ERL_NIF_TERM resume_dirty(ErlNifEnv *env, int argc,
                                 const ERL_NIF_TERM argv[])
{
    cont_t *c;
    ERL_NIF_TERM err;
    (void)argc;
    if (!enif_get_resource(env, argv[0], VM_CONT, (void **)&c)
        || state(c) != S_BUSY)
        return enif_make_tuple2(env, A_ERROR, A_RELEASED);
    if (!resume_read(env, c, argv, &err)) return err;
    hand_off(c);
    return enif_schedule_nif(env, "wasm_vm_run", 0, vm_run, 1, argv);
}

/* vm_resume(Cont, Reply, Globals, Fuel): carry on after Erlang answered what
 * the last exit asked. `Reply' is a list of the values the exit waits for
 * (a call's results, a cell global's value, memory.grow's old size, or none),
 * or after an indirect call `{enter, F}': run F, a function of this module
 * the engine holds, as the call. A module of more than GLOBALS_INLINE globals
 * has them read on a dirty scheduler, and the run handed back. */
ERL_NIF_TERM wasm_vm_resume(ErlNifEnv *env, int argc,
                            const ERL_NIF_TERM argv[])
{
    cont_t *c;
    ERL_NIF_TERM err;
    if (!enif_get_resource(env, argv[0], VM_CONT, (void **)&c))
        return enif_make_tuple2(env, A_ERROR, A_BADARG);
    if (!take(c))
        return enif_make_tuple2(env, A_ERROR, state(c) == S_RELEASED
                                                  ? A_RELEASED : A_BUSY);
    if (c->code->nglobals > GLOBALS_INLINE)
        return enif_schedule_nif(env, "wasm_vm_resume",
                                 ERL_NIF_DIRTY_JOB_CPU_BOUND, resume_dirty,
                                 argc, argv);
    if (!resume_read(env, c, argv, &err)) return err;
    return finish(c, run_timed(env, c, argv[0]));
}

/* vm_release(Cont) -> ok: the stacks and the pins go now rather than when the
 * term is collected. Refused while it runs. */
ERL_NIF_TERM wasm_vm_release(ErlNifEnv *env, int argc,
                             const ERL_NIF_TERM argv[])
{
    cont_t *c;
    (void)argc;
    if (!enif_get_resource(env, argv[0], VM_CONT, (void **)&c))
        return enif_make_tuple2(env, A_ERROR, A_BADARG);
    if (!take(c))
        return state(c) == S_RELEASED ? A_OK
                                      : enif_make_tuple2(env, A_ERROR, A_BUSY);
    release_held(c);
    return A_OK;
}
