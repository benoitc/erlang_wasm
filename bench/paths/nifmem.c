/* nifmem.c - the floor of a NIF that owns linear memory, for bench/paths/nifmem.erl.
 *
 * Not part of the runtime. It holds the smallest accessors a memory NIF could
 * have, in the variants the arm prices against each other: the size read with
 * acquire or relaxed order, out of bounds raised or answered, a stored value
 * taken unsigned only or in either sign.
 */
#include <erl_nif.h>
#include <stdatomic.h>
#include <stdint.h>
#include <string.h>
#include <sys/mman.h>

#ifndef MAP_ANON
#define MAP_ANON MAP_ANONYMOUS
#endif

typedef struct {
    uint8_t *base;
    uint64_t cap;
    _Atomic uint64_t size;
} mem_t;

static ErlNifResourceType *MEM;
static ERL_NIF_TERM A_OK, A_TRAP, A_OOB;

static void mem_dtor(ErlNifEnv *env, void *obj) {
    mem_t *m = obj;
    (void)env;
    if (m->base) munmap(m->base, m->cap);
}

static inline int in_acquire(mem_t *m, uint64_t ea, uint64_t n) {
    uint64_t size = atomic_load_explicit(&m->size, memory_order_acquire);
    return ea <= size && n <= size - ea;
}

static inline int in_relaxed(mem_t *m, uint64_t ea, uint64_t n) {
    uint64_t size = atomic_load_explicit(&m->size, memory_order_relaxed);
    return ea <= size && n <= size - ea;
}

/* A value in either sign, as the generator holds an i64. */
static inline int get_word(ErlNifEnv *env, ERL_NIF_TERM t, uint64_t *v) {
    ErlNifUInt64 u;
    ErlNifSInt64 s;
    if (enif_get_uint64(env, t, &u)) { *v = u; return 1; }
    if (enif_get_int64(env, t, &s)) { *v = (uint64_t)s; return 1; }
    return 0;
}

static ERL_NIF_TERM n_new(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) {
    ErlNifUInt64 bytes;
    (void)argc;
    if (!enif_get_uint64(env, argv[0], &bytes) || bytes == 0) return enif_make_badarg(env);
    void *p = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (p == MAP_FAILED) return enif_make_badarg(env);
    mem_t *m = enif_alloc_resource(MEM, sizeof *m);
    if (!m) { munmap(p, bytes); return enif_make_badarg(env); }
    m->base = p;
    m->cap = bytes;
    atomic_init(&m->size, bytes);
    ERL_NIF_TERM ref = enif_make_resource(env, m);
    enif_release_resource(m);
    return ref;
}

/* The price of the call alone. */
static ERL_NIF_TERM n_nop(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) {
    (void)env; (void)argc; (void)argv;
    return A_OK;
}

#define LD(NAME, T, IN, FAIL) \
static ERL_NIF_TERM NAME(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) { \
    mem_t *m; ErlNifUInt64 ea; T v; (void)argc; \
    if (!enif_get_resource(env, argv[0], MEM, (void **)&m)) return A_OOB; \
    if (!enif_get_uint64(env, argv[1], &ea)) return enif_make_badarg(env); \
    if (!IN(m, ea, sizeof(T))) FAIL; \
    memcpy(&v, m->base + ea, sizeof v); \
    return enif_make_uint64(env, v); }

#define ST(NAME, T, IN, GET, FAIL) \
static ERL_NIF_TERM NAME(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) { \
    mem_t *m; ErlNifUInt64 ea; uint64_t v; T w; (void)argc; \
    if (!enif_get_resource(env, argv[0], MEM, (void **)&m)) return A_OOB; \
    if (!enif_get_uint64(env, argv[1], &ea)) return enif_make_badarg(env); \
    if (!GET(env, argv[2], &v)) return enif_make_badarg(env); \
    if (!IN(m, ea, sizeof(T))) FAIL; \
    w = (T)v; memcpy(m->base + ea, &w, sizeof w); \
    return A_OK; }

static inline int get_u64(ErlNifEnv *env, ERL_NIF_TERM t, uint64_t *v) {
    ErlNifUInt64 u;
    if (!enif_get_uint64(env, t, &u)) return 0;
    *v = u;
    return 1;
}

#define RAISE return enif_raise_exception(env, A_TRAP)
#define ANSWER return A_OOB

LD(n_ld32_raise, uint32_t, in_acquire, RAISE)
LD(n_ld32_oob, uint32_t, in_acquire, ANSWER)
LD(n_ld32_relaxed, uint32_t, in_relaxed, ANSWER)
LD(n_ld8_oob, uint8_t, in_acquire, ANSWER)
ST(n_st32_raise, uint32_t, in_acquire, get_u64, RAISE)
ST(n_st32_oob, uint32_t, in_acquire, get_word, ANSWER)
ST(n_st32_relaxed, uint32_t, in_relaxed, get_word, ANSWER)
ST(n_st8_oob, uint8_t, in_acquire, get_word, ANSWER)

static int load(ErlNifEnv *env, void **priv, ERL_NIF_TERM info) {
    (void)priv; (void)info;
    MEM = enif_open_resource_type(env, NULL, "nifmem", mem_dtor, ERL_NIF_RT_CREATE, NULL);
    if (!MEM) return 1;
    A_OK = enif_make_atom(env, "ok");
    A_TRAP = enif_make_atom(env, "trap");
    A_OOB = enif_make_atom(env, "oob");
    return 0;
}

static ErlNifFunc funcs[] = {
    {"new", 1, n_new, 0}, {"nop", 2, n_nop, 0},
    {"ld32_raise", 2, n_ld32_raise, 0}, {"ld32_oob", 2, n_ld32_oob, 0},
    {"ld32_relaxed", 2, n_ld32_relaxed, 0}, {"ld8_oob", 2, n_ld8_oob, 0},
    {"st32_raise", 3, n_st32_raise, 0}, {"st32_oob", 3, n_st32_oob, 0},
    {"st32_relaxed", 3, n_st32_relaxed, 0}, {"st8_oob", 3, n_st8_oob, 0},
};

ERL_NIF_INIT(nifmem, funcs, load, NULL, NULL, NULL)
