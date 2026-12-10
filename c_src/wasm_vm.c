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

/* A timeslice: the engine counts work at back-edges and calls, and every
 * STEPS units looks at the clock; past SLICE_US it gives the scheduler back. */
#define STEPS 4096
#define SLICE_US 250
#define CALL_WEIGHT 8

typedef struct {
    uint32_t kind, nparams, nresults, nlocals, frame, off, len;
} vfunc_t;

typedef struct {
    uint32_t nfuncs, nglobals;
    uint32_t ncode;
    vfunc_t *funcs;
    uint32_t *code;
} code_t;

typedef struct {
    uint32_t func, ret_pc;
    size_t fp;
} frame_t;

/* Waiting for Erlang: what the next `vm_resume' delivers, and where to. */
enum { W_NONE = 0, W_CALL, W_GLOBAL_GET, W_GLOBAL_SET };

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
    uint32_t func, pc;
    size_t fp;
    uint32_t depth, max_depth;
    int64_t fuel;
    int fuel_on;
    int wait;                   /* W_* */
    uint32_t wait_reg;          /* CALL: argument base; GLOBAL_GET: dst */
    int busy;                   /* atomic: a NIF is running this continuation */
    int yielded;                /* the last run rescheduled itself */
    int released;
} cont_t;

static ErlNifResourceType *VM_CODE, *VM_CONT;

static ERL_NIF_TERM A_OK, A_ERROR, A_DONE, A_TRAP, A_CALL, A_GLOBAL_GET,
    A_GLOBAL_SET, A_INFINITY, A_CELL, A_BADARG, A_BUSY, A_RELEASED,
    A_ENOMEM, A_BAD_BYTECODE, A_NOT_NATIVE, A_OOB, A_DIV0, A_OVERFLOW,
    A_UNREACHABLE, A_STACK, A_FUEL;

/* --------------------------------------------------------------- resources */

static void code_dtor(ErlNifEnv *env, void *obj)
{
    code_t *c = obj;
    (void)env;
    free(c->funcs);
    free(c->code);
}

/* What `vm_release' gives back early, and the destructor gives back if
 * nothing did: the stacks, and the pins on the memory and the code. */
static void cont_free(cont_t *c)
{
    if (c->released) return;
    c->released = 1;
    free(c->vs);
    free(c->fs);
    free(c->globals);
    free(c->gcell);
    free(c->gdirty);
    c->vs = NULL; c->fs = NULL; c->globals = NULL;
    c->gcell = NULL; c->gdirty = NULL;
    if (c->mem) enif_release_resource(c->mem);
    if (c->code) enif_release_resource(c->code);
    c->mem = NULL;
    c->code = NULL;
}

static void cont_dtor(ErlNifEnv *env, void *obj)
{
    (void)env;
    cont_free(obj);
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
        || op == OP_UNREACHABLE;
}

/* Everything about one function that, unchecked, could send the interpreter
 * outside its code, its frame or the module: each instruction whole inside the
 * function, every register below the frame size, every branch onto the first
 * word of an instruction of the same function, every call and global inside
 * the module, a call's arguments and results inside the caller's frame, and a
 * last instruction that never falls off the end. `starts' is scratch the size
 * of the function. */
static const char *verify_func(const code_t *m, const vfunc_t *f,
                               uint8_t *starts, uint32_t *at)
{
    const uint32_t *w = m->code + f->off;
    uint32_t pc = 0, last = UINT32_MAX;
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
            case 'I': break;
            case 'T':
                if (v >= f->len) return "target";
                /* Only a back-edge may go backward, and a back-edge is what
                 * charges fuel and counts toward the timeslice: so no loop
                 * the loader accepts can run without yielding. */
                if (op == OP_BR_BACK || op == OP_BR_IF_BACK) {
                    if (v > ipc) return "back-edge forward";
                } else if (v <= ipc) {
                    return "forward branch backward";
                }
                break;
            case 'W': if (v == 0) return "weight"; break;
            case 'F': if (v >= m->nfuncs) return "function"; break;
            case 'G': if (v >= m->nglobals) return "global"; break;
            default: return "kind";
            }
        }
        if (op == OP_CALL) {
            const vfunc_t *g = &m->funcs[w[pc - 2]];
            uint32_t base = w[pc - 1];
            if (base + (uint64_t)g->nparams > f->frame
                || base + (uint64_t)g->nresults > f->frame)
                return "call frame";
        }
    }
    *at = 0;
    if (last == UINT32_MAX || !is_terminator(last)) return "falls off the end";
    /* Every target the first pass accepted, checked against where the
     * instructions really start. */
    pc = 0;
    while (pc < f->len) {
        uint32_t op = w[pc];
        const char *k = OP_KINDS[op];
        *at = pc;
        pc++;
        for (; *k; k++, pc++)
            if (*k == 'T' && !starts[w[pc]]) return "target not an instruction";
    }
    return NULL;
}

/* vm_load(Binary) -> {ok, Code} | {error, {bad_bytecode, Func, Word, Why}}
 *                   | {error, enomem}
 *
 * The binary: magic, ABI, function count, global count, code word count;
 * then seven words per function (kind, parameters, results, locals with the
 * parameters, frame size, first word, length); then the code. All words are
 * little-endian, as the host is (the memory library checks that at load). */
ERL_NIF_TERM wasm_vm_load(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
    ErlNifBinary b;
    const uint32_t *w;
    size_t nw;
    code_t *m;
    uint8_t *starts = NULL;
    uint32_t maxlen = 0;
    ERL_NIF_TERM r;
    (void)argc;
    if (!enif_inspect_binary(env, argv[0], &b) || b.size % 4 != 0
        || b.size < 20)
        return bad(env, 0, 0, "header");
    w = (const uint32_t *)b.data;
    nw = b.size / 4;
    if (w[0] != WASM_VM_MAGIC || w[1] != WASM_VM_ABI)
        return bad(env, 0, 0, "magic");
    if (w[2] > VM_MAX_FUNCS || w[3] > VM_MAX_GLOBALS || w[4] > VM_MAX_CODE)
        return bad(env, 0, 0, "size");
    if (nw != 5 + (size_t)w[2] * 7 + w[4]) return bad(env, 0, 0, "length");
    m = enif_alloc_resource(VM_CODE, sizeof *m);
    if (!m) return enif_make_tuple2(env, A_ERROR, A_ENOMEM);
    memset(m, 0, sizeof *m);
    m->nfuncs = w[2];
    m->nglobals = w[3];
    m->ncode = w[4];
    m->funcs = calloc(m->nfuncs ? m->nfuncs : 1, sizeof *m->funcs);
    m->code = malloc((m->ncode ? m->ncode : 1) * sizeof *m->code);
    if (!m->funcs || !m->code) {
        enif_release_resource(m);
        return enif_make_tuple2(env, A_ERROR, A_ENOMEM);
    }
    memcpy(m->code, w + 5 + (size_t)m->nfuncs * 7,
           (size_t)m->ncode * sizeof *m->code);
    for (uint32_t i = 0; i < m->nfuncs; i++) {
        const uint32_t *h = w + 5 + (size_t)i * 7;
        vfunc_t *f = &m->funcs[i];
        f->kind = h[0]; f->nparams = h[1]; f->nresults = h[2];
        f->nlocals = h[3]; f->frame = h[4]; f->off = h[5]; f->len = h[6];
        if (f->kind != VM_FN_NATIVE && f->kind != VM_FN_EXTERNAL) {
            enif_release_resource(m);
            return bad(env, i, 0, "kind");
        }
        if (f->nparams > VM_MAX_FRAME || f->nresults > VM_MAX_FRAME) {
            enif_release_resource(m);
            return bad(env, i, 0, "arity");
        }
        if (f->kind == VM_FN_NATIVE
            && (f->frame > VM_MAX_FRAME || f->nparams > f->nlocals
                || f->nlocals > f->frame || f->nresults > f->frame
                || f->len == 0 || (uint64_t)f->off + f->len > m->ncode)) {
            enif_release_resource(m);
            return bad(env, i, 0, "header");
        }
        if (f->kind == VM_FN_NATIVE && f->len > maxlen) maxlen = f->len;
    }
    starts = malloc(maxlen ? maxlen : 1);
    if (!starts) {
        enif_release_resource(m);
        return enif_make_tuple2(env, A_ERROR, A_ENOMEM);
    }
    for (uint32_t i = 0; i < m->nfuncs; i++) {
        uint32_t at = 0;
        const char *why;
        if (m->funcs[i].kind != VM_FN_NATIVE) continue;
        why = verify_func(m, &m->funcs[i], starts, &at);
        if (why) {
            free(starts);
            enif_release_resource(m);
            return bad(env, i, at, why);
        }
    }
    free(starts);
    r = enif_make_tuple2(env, A_OK, enif_make_resource(env, m));
    enif_release_resource(m);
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
 * marked written after. */
static ERL_NIF_TERM dirty_term(ErlNifEnv *env, cont_t *c)
{
    ERL_NIF_TERM l = enif_make_list(env, 0);
    for (uint32_t i = c->code->nglobals; i-- > 0;)
        if (c->gdirty[i]) {
            c->gdirty[i] = 0;
            l = enif_make_list_cell(
                env,
                enif_make_tuple2(env, enif_make_uint(env, i),
                                 enif_make_uint64(env, c->globals[i])),
                l);
        }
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
        c->gdirty[i] = 0;
    }
    return enif_is_empty_list(env, l);
}

/* Registers for `need' more values above `fp', growing the stack if it must.
 * New registers are zeroed. 0 when the stack would pass VM_MAX_VALUES. */
static int reserve(cont_t *c, size_t need)
{
    size_t want = c->fp + need, cap = c->vcap;
    uint64_t *v;
    if (want <= cap) return 1;
    if (want > VM_MAX_VALUES) return 0;
    while (cap < want) cap = cap ? cap * 2 : 1024;
    if (cap > VM_MAX_VALUES) cap = VM_MAX_VALUES;
    v = realloc(c->vs, cap * sizeof *v);
    if (!v) return 0;
    memset(v + c->vcap, 0, (cap - c->vcap) * sizeof *v);
    c->vs = v;
    c->vcap = cap;
    return 1;
}

static int push_frame(cont_t *c, uint32_t ret_pc)
{
    if (c->nframes == c->fcap) {
        uint32_t cap = c->fcap ? c->fcap * 2 : 64;
        frame_t *f = realloc(c->fs, cap * sizeof *f);
        if (!f) return 0;
        c->fs = f;
        c->fcap = cap;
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

/* ---------------------------------------------------------- bit counting */

#if defined(__GNUC__) || defined(__clang__)
static inline uint32_t clz32(uint32_t x) { return x ? (uint32_t)__builtin_clz(x) : 32u; }
static inline uint32_t ctz32(uint32_t x) { return x ? (uint32_t)__builtin_ctz(x) : 32u; }
static inline uint32_t pop32(uint32_t x) { return (uint32_t)__builtin_popcount(x); }
static inline uint64_t clz64(uint64_t x) { return x ? (uint64_t)__builtin_clzll(x) : 64u; }
static inline uint64_t ctz64(uint64_t x) { return x ? (uint64_t)__builtin_ctzll(x) : 64u; }
static inline uint64_t pop64(uint64_t x) { return (uint64_t)__builtin_popcountll(x); }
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

/* ------------------------------------------------------------- the loop */

static ERL_NIF_TERM vm_run(ErlNifEnv *env, int argc,
                           const ERL_NIF_TERM argv[]);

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
    uint64_t ea = 0;
    unsigned nb = 0;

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
            if (now_ - start >= SLICE_US) { SAVE(); goto yield; }            \
            steps = STEPS;                                                   \
        }                                                                    \
    } while (0)
#define U32(x) ((uint32_t)(x))
#define S32(x) ((int32_t)(uint32_t)(x))
#define S64(x) ((int64_t)(x))
#define A1 w[pc + 1]
#define A2 w[pc + 2]
#define A3 w[pc + 3]
#define A4 w[pc + 4]

#if VM_GOTO
#define VM_LABEL(name, kinds) &&L_##name,
    static const void *const table[OP_COUNT] = { VM_OPS(VM_LABEL) };
#undef VM_LABEL
#define DISPATCH() goto *table[w[pc]]
#define CASE(name) L_##name:
#define NEXT(n) do { pc += (n); DISPATCH(); } while (0)
    DISPATCH();
#else
#define CASE(name) case OP_##name:
#define NEXT(n) do { pc += (n); goto top; } while (0)
top:
    switch (w[pc]) {
#endif

    CASE(UNREACHABLE) { SAVE(); return trap(env, c, A_UNREACHABLE, A_OK); }
    CASE(CONST32) { r[A1] = A2; NEXT(3); }
    CASE(CONST64) { r[A1] = (uint64_t)A2 | ((uint64_t)A3 << 32); NEXT(4); }
    CASE(MOV) { r[A1] = r[A2]; NEXT(3); }

#define BIN32(name, expr)                                                    \
    CASE(name) {                                                             \
        uint32_t a = U32(r[A2]), b = U32(r[A3]);                             \
        (void)a; (void)b;                                                    \
        r[A1] = (uint32_t)(expr);                                            \
        NEXT(4);                                                             \
    }
#define BIN64(name, expr)                                                    \
    CASE(name) {                                                             \
        uint64_t a = r[A2], b = r[A3];                                       \
        (void)a; (void)b;                                                    \
        r[A1] = (uint64_t)(expr);                                            \
        NEXT(4);                                                             \
    }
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
    BIN32(I32_SHR_S, (uint32_t)(S32(a) >> (b & 31)))
    BIN32(I32_SHR_U, a >> (b & 31))
    BIN32(I32_ROTL, (a << (b & 31)) | (a >> ((32 - (b & 31)) & 31)))
    BIN32(I32_ROTR, (a >> (b & 31)) | (a << ((32 - (b & 31)) & 31)))
    BIN32(I32_EQ, a == b)
    BIN32(I32_NE, a != b)
    BIN32(I32_LT_S, S32(a) < S32(b))
    BIN32(I32_LT_U, a < b)
    BIN32(I32_GT_S, S32(a) > S32(b))
    BIN32(I32_GT_U, a > b)
    BIN32(I32_LE_S, S32(a) <= S32(b))
    BIN32(I32_LE_U, a <= b)
    BIN32(I32_GE_S, S32(a) >= S32(b))
    BIN32(I32_GE_U, a >= b)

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
    BIN64(I64_SHR_S, (uint64_t)(S64(a) >> (b & 63)))
    BIN64(I64_SHR_U, a >> (b & 63))
    BIN64(I64_ROTL, (a << (b & 63)) | (a >> ((64 - (b & 63)) & 63)))
    BIN64(I64_ROTR, (a >> (b & 63)) | (a << ((64 - (b & 63)) & 63)))
    BIN64(I64_EQ, a == b)
    BIN64(I64_NE, a != b)
    BIN64(I64_LT_S, S64(a) < S64(b))
    BIN64(I64_LT_U, a < b)
    BIN64(I64_GT_S, S64(a) > S64(b))
    BIN64(I64_GT_U, a > b)
    BIN64(I64_LE_S, S64(a) <= S64(b))
    BIN64(I64_LE_U, a <= b)
    BIN64(I64_GE_S, S64(a) >= S64(b))
    BIN64(I64_GE_U, a >= b)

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
    UN(I32_EXTEND8_S, (uint32_t)(int32_t)(int8_t)(uint8_t)a)
    UN(I32_EXTEND16_S, (uint32_t)(int32_t)(int16_t)(uint16_t)a)
    UN(I64_EXTEND8_S, (uint64_t)(int64_t)(int8_t)(uint8_t)a)
    UN(I64_EXTEND16_S, (uint64_t)(int64_t)(int16_t)(uint16_t)a)
    UN(I64_EXTEND32_S, (uint64_t)(int64_t)(int32_t)(uint32_t)a)

    CASE(SELECT) { r[A1] = U32(r[A2]) ? r[A3] : r[A4]; NEXT(5); }

    CASE(GLOBAL_GET) {
        if (c->gcell[A2]) {
            c->wait = W_GLOBAL_GET;
            c->wait_reg = A1;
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
            c->wait = W_GLOBAL_SET;
            pc += 3;
            SAVE();
            return enif_make_tuple6(env, A_GLOBAL_SET, self, g, v,
                                    fuel_term(env, c), dirty_term(env, c));
        }
        c->globals[A1] = r[A2];
        c->gdirty[A1] = 1;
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
    LOAD(I32_LOAD8_S, 1, (uint32_t)(int32_t)(int8_t)(uint8_t)v)
    LOAD(I32_LOAD8_U, 1, (uint8_t)v)
    LOAD(I32_LOAD16_S, 2, (uint32_t)(int32_t)(int16_t)(uint16_t)v)
    LOAD(I32_LOAD16_U, 2, (uint16_t)v)
    LOAD(I64_LOAD8_S, 1, (uint64_t)(int64_t)(int8_t)(uint8_t)v)
    LOAD(I64_LOAD8_U, 1, (uint8_t)v)
    LOAD(I64_LOAD16_S, 2, (uint64_t)(int64_t)(int16_t)(uint16_t)v)
    LOAD(I64_LOAD16_U, 2, (uint16_t)v)
    LOAD(I64_LOAD32_S, 4, (uint64_t)(int64_t)(int32_t)(uint32_t)v)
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

    CASE(CALL) {
        uint32_t callee = A1, base = A2;
        const vfunc_t *g = &m->funcs[callee];
        CHARGE(10);
        TICK(CALL_WEIGHT);
        if (g->kind != VM_FN_NATIVE) {
            /* Erlang makes the call: a host function, another instance, or a
             * function the engine cannot run. It returns its results with the
             * next `vm_resume', into the arguments' registers. */
            ERL_NIF_TERM args = enif_make_list(env, 0);
            for (uint32_t i = g->nparams; i-- > 0;)
                args = enif_make_list_cell(
                    env, enif_make_uint64(env, r[base + i]), args);
            c->wait = W_CALL;
            c->wait_reg = base;
            pc += 3;
            SAVE();
            {
                ERL_NIF_TERM e[7] = {
                    A_CALL, self, enif_make_uint(env, callee), args,
                    enif_make_uint(env, c->depth), fuel_term(env, c),
                    dirty_term(env, c)};
                return enif_make_tuple_from_array(env, e, 7);
            }
        }
        /* As `wasm_exec:enter/5' checks it: before the frame, at the
         * caller's depth. */
        if (c->depth >= c->max_depth) { SAVE(); goto stack; }
        if (!push_frame(c, pc + 3)) { SAVE(); goto stack; }
        c->fp += base;
        if (!reserve(c, g->frame)) {
            c->fp -= base;
            c->nframes--;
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
        pc = 0;
        NEXT(0);
    }

    CASE(RETURN) {
        /* The results are in the callee's first registers, which are where
         * the caller put the arguments: nothing moves. */
        if (c->nframes == 0) {
            ERL_NIF_TERM res = enif_make_list(env, 0);
            SAVE();
            for (uint32_t i = fn->nresults; i-- > 0;)
                res = enif_make_list_cell(env, enif_make_uint64(env, r[i]),
                                          res);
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
    }

#if !VM_GOTO
    default:
        SAVE();
        return trap(env, c, A_UNREACHABLE, A_OK);
    }
#endif

oob:
    return trap(env, c, A_OOB,
                enif_make_tuple2(env, enif_make_uint64(env, ea),
                                 enif_make_uint(env, nb)));
stack:
    return trap(env, c, A_STACK, enif_make_uint(env, c->depth));
out_of_fuel:
    return trap(env, c, A_FUEL, A_OK);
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
        return enif_schedule_nif(env, "wasm_vm_run", 0, vm_run, 1, &self);
    }
#undef SAVE
#undef CHARGE
#undef TICK
}

/* Each entry point marks the continuation busy for as long as it runs it, a
 * yield included, and refuses one already busy or released: the term can be
 * copied to another process, and two runs at once would corrupt it. */
static int take(cont_t *c)
{
    int expect = 0;
    if (c->released) return 0;
    return __atomic_compare_exchange_n(&c->busy, &expect, 1, 0,
                                       __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
}

static void give(cont_t *c)
{
    __atomic_store_n(&c->busy, 0, __ATOMIC_RELEASE);
}

/* After a run returns anything but a yield, the continuation is free again;
 * after a yield the rescheduled run still holds it. */
static ERL_NIF_TERM finish(cont_t *c, ERL_NIF_TERM t)
{
    if (c->yielded) {
        c->yielded = 0;
        return t;
    }
    give(c);
    return t;
}

static ERL_NIF_TERM vm_run(ErlNifEnv *env, int argc,
                           const ERL_NIF_TERM argv[])
{
    cont_t *c;
    (void)argc;
    if (!enif_get_resource(env, argv[0], VM_CONT, (void **)&c) || c->released)
        return enif_make_tuple2(env, A_ERROR, A_RELEASED);
    return finish(c, run(env, c, argv[0]));
}

/* vm_start(Code, Mem | none, Func, ArgBits, Globals, Fuel, Depth, MaxDepth)
 *
 * Runs `Func' from `Depth', the depth already reached, as `enter_top/3' does:
 * refused at `MaxDepth' or past it, and the function runs one deeper. */
ERL_NIF_TERM wasm_vm_start(ErlNifEnv *env, int argc,
                           const ERL_NIF_TERM argv[])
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
    c->globals = calloc(m->nglobals ? m->nglobals : 1, sizeof *c->globals);
    c->gcell = calloc(m->nglobals ? m->nglobals : 1, 1);
    c->gdirty = calloc(m->nglobals ? m->nglobals : 1, 1);
    enif_keep_resource(m);
    c->code = m;
    if (mem) {
        enif_keep_resource(mem);
        c->mem = mem;
    }
    self = enif_make_resource(env, c);
    enif_release_resource(c);
    if (!c->globals || !c->gcell || !c->gdirty) {
        cont_free(c);
        return enif_make_tuple2(env, A_ERROR, A_ENOMEM);
    }
    if (!load_globals(env, argv[4], c) || !get_fuel(env, argv[5], c)) {
        cont_free(c);
        return enif_make_tuple2(env, A_ERROR, A_BADARG);
    }
    c->busy = 1;
    c->func = func;
    c->max_depth = max_depth;
    c->depth = depth;
    if (depth >= max_depth) {
        ERL_NIF_TERM t = trap(env, c, A_STACK, enif_make_uint(env, depth));
        give(c);
        return t;
    }
    c->depth = depth + 1;
    c->fp = 0;
    if (!reserve(c, f->frame)) {
        ERL_NIF_TERM t = trap(env, c, A_STACK, enif_make_uint(env, depth));
        give(c);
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
        cont_free(c);
        give(c);
        return enif_make_tuple2(env, A_ERROR, A_BADARG);
    }
    c->pc = 0;
    return finish(c, run(env, c, self));
}

/* vm_resume(Cont, Reply, Globals, Fuel): carry on after Erlang answered what
 * the last exit asked. `Reply' is the call's results, the cell global's
 * value, or [] after a cell global was written. */
ERL_NIF_TERM wasm_vm_resume(ErlNifEnv *env, int argc,
                            const ERL_NIF_TERM argv[])
{
    cont_t *c;
    ERL_NIF_TERM l = argv[1], h;
    (void)argc;
    if (!enif_get_resource(env, argv[0], VM_CONT, (void **)&c))
        return enif_make_tuple2(env, A_ERROR, A_BADARG);
    if (!take(c)) return enif_make_tuple2(env, A_ERROR, c->released
                                                         ? A_RELEASED : A_BUSY);
    if (!load_globals(env, argv[2], c) || !get_fuel(env, argv[3], c)) {
        give(c);
        return enif_make_tuple2(env, A_ERROR, A_BADARG);
    }
    switch (c->wait) {
    case W_CALL: {
        /* The call was the instruction before `pc', so the callee is known
         * from it: exactly its result count is taken. */
        const vfunc_t *fn = &c->code->funcs[c->func];
        const uint32_t *w = c->code->code + fn->off;
        const vfunc_t *g = &c->code->funcs[w[c->pc - 2]];
        uint64_t *r = c->vs + c->fp;
        for (uint32_t i = 0; i < g->nresults; i++)
            if (!enif_get_list_cell(env, l, &h, &l)
                || !get_bits(env, h, &r[c->wait_reg + i])) {
                give(c);
                return enif_make_tuple2(env, A_ERROR, A_BADARG);
            }
        break;
    }
    case W_GLOBAL_GET:
        if (!enif_get_list_cell(env, l, &h, &l)
            || !get_bits(env, h, &c->vs[c->fp + c->wait_reg])) {
            give(c);
            return enif_make_tuple2(env, A_ERROR, A_BADARG);
        }
        break;
    case W_GLOBAL_SET:
        break;
    default:
        give(c);
        return enif_make_tuple2(env, A_ERROR, A_BADARG);
    }
    if (!enif_is_empty_list(env, l)) {
        give(c);
        return enif_make_tuple2(env, A_ERROR, A_BADARG);
    }
    c->wait = W_NONE;
    return finish(c, run(env, c, argv[0]));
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
    if (c->released) return A_OK;
    if (!take(c)) return enif_make_tuple2(env, A_ERROR, A_BUSY);
    cont_free(c);
    give(c);
    return A_OK;
}
