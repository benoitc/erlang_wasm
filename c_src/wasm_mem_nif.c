/* Linear memory in one mmap region per memory.
 *
 * No WebAssembly runs here. The Erlang that executes a module stays on the
 * BEAM; this file owns the bytes of a memory and makes the one check that
 * matters, the bounds.
 *
 * A memory reserves its whole address range PROT_NONE when it is made and maps
 * pages read-write inside it as it grows, so its base never moves and an access
 * is base plus offset after one bounds test against the published size.
 *
 * Two things Erlang decides and this file only carries out:
 *
 *  - Growth is two calls. `grow_stage' maps the new pages, and `grow_publish'
 *    makes them reachable only after the caller has committed the growth. A
 *    refused growth is unstaged, so the bounds never run ahead of the
 *    caller's ledger, and only while no later stage relies on its pages.
 *
 *  - Release is two calls, made by whoever decides the memory has no holder
 *    left, not by the garbage collector. `retire' publishes the size as zero,
 *    and `finish_release' maps the range over with fresh anonymous pages,
 *    which gives the physical pages back: in place for a small region, on a
 *    dirty scheduler for a large one. A reference kept past that reads zeros,
 *    never a fault, and every access through it answers `oob'. The destructor
 *    only unmaps the reservation.
 *
 * Aligned accesses of eight bytes or less are relaxed atomic loads and stores,
 * so two processes racing on one memory is defined behaviour in C. Unaligned
 * and bulk accesses may tear, which WebAssembly allows.
 */
#include <erl_nif.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/types.h>

#ifndef MAP_ANONYMOUS
#define MAP_ANONYMOUS MAP_ANON
#endif
/* Every mapping here is made with it, the readable pages included: a guest
 * declares far more memory than it touches, and without the flag a host that
 * accounts for commit strictly charges each page when it is mapped and not
 * when it is written. The page budget of `wasm_keeper' is what bounds a
 * memory; the host refusing a page that was mapped is then a fault at the
 * write, as it is for any process that overcommits. */
#ifndef MAP_NORESERVE
#define MAP_NORESERVE 0
#endif

/* Guest bytes copied in bulk, or by a scalar access that is not aligned, may
 * race another process's access to the same bytes, and WebAssembly lets such
 * an access tear. ThreadSanitizer would report each of those, so a build under
 * it is told that these copies are the guest's races: GUEST_BYTES wraps exactly
 * the copy, and nothing of the NIF's own state is touched inside it. */
#if defined(__SANITIZE_THREAD__)
#define WASM_TSAN 1
#elif defined(__has_feature)
#if __has_feature(thread_sanitizer)
#define WASM_TSAN 1
#endif
#endif
#ifdef WASM_TSAN
void AnnotateIgnoreReadsBegin(const char *file, int line);
void AnnotateIgnoreReadsEnd(const char *file, int line);
void AnnotateIgnoreWritesBegin(const char *file, int line);
void AnnotateIgnoreWritesEnd(const char *file, int line);
#define GUEST_BYTES(copy)                                                    \
    do {                                                                     \
        AnnotateIgnoreReadsBegin(__FILE__, __LINE__);                        \
        AnnotateIgnoreWritesBegin(__FILE__, __LINE__);                       \
        copy;                                                                \
        AnnotateIgnoreWritesEnd(__FILE__, __LINE__);                         \
        AnnotateIgnoreReadsEnd(__FILE__, __LINE__);                          \
    } while (0)
#else
#define GUEST_BYTES(copy) do { copy; } while (0)
#endif

/* Above this, fill, copy, read, write and the remap of a release move to a
 * dirty CPU scheduler: 64 KiB is one WebAssembly page, and copying it is the
 * order of a millisecond's thousandth, well inside the time a normal scheduler
 * may be held. */
#define BULK_DIRTY (64 * 1024)

#define WASM_PAGE 65536

typedef struct {
    uint8_t *base;              /* NULL when nothing is reserved */
    size_t reserved;            /* bytes reserved, fixed */
    size_t size;                /* bytes reachable; atomic, published */
    size_t mapped;              /* bytes mapped read-write; under lock */
    ErlNifMutex *lock;
    int released;               /* LIVE to RELEASED; under lock */
    size_t remap;               /* bytes to give back; under lock */
    uint64_t tickets;           /* stages handed out; under lock */
    uint64_t last_stage;        /* the most recent stage's ticket; lock */
} mem_t;

/* RETIRED has pages to give back, REMAPPING has a call giving them back. */
enum { LIVE = 0, RETIRED = 1, REMAPPING = 2, RELEASED = 3 };

static ErlNifResourceType *MEM;
static size_t PG;
static ERL_NIF_TERM A_OK, A_ERROR, A_OOB, A_UNALIGNED, A_GONE, A_ENOMEM,
    A_BADARG, A_ADD, A_SUB, A_AND, A_OR, A_XOR, A_XCHG, A_UNMAPPED, A_REMAP,
    A_DONE;

/* ------------------------------------------------------------- lifecycle */

/* The last callback on a region, and the only place it is unmapped. The lock
 * is taken and let go first, though nothing else can hold it now: that orders
 * this after every change made under it, by the region itself rather than
 * only by the emulator's reference count. */
static void mem_dtor(ErlNifEnv *env, void *obj)
{
    mem_t *m = obj;
    (void)env;
    if (m->lock) {
        enif_mutex_lock(m->lock);
        enif_mutex_unlock(m->lock);
        enif_mutex_destroy(m->lock);
    }
    if (m->base) munmap(m->base, m->reserved);
}

static inline size_t msize(const mem_t *m)
{
    return __atomic_load_n(&m->size, __ATOMIC_ACQUIRE);
}

static int on_load(ErlNifEnv *env, void **priv, ERL_NIF_TERM info)
{
    const uint16_t probe = 1;
    long pg = sysconf(_SC_PAGESIZE);
    (void)priv; (void)info;
    /* Memory is read and written in host order, and WebAssembly's order is
     * little-endian. */
    if (*(const uint8_t *)&probe != 1) return -1;
    /* A memory is whole host pages, and its own pages are 64 KiB. */
    if (pg <= 0 || pg > WASM_PAGE || (pg & (pg - 1)) != 0) return -1;
    PG = (size_t)pg;
    A_OK = enif_make_atom(env, "ok");
    A_ERROR = enif_make_atom(env, "error");
    A_OOB = enif_make_atom(env, "oob");
    A_UNALIGNED = enif_make_atom(env, "unaligned");
    A_GONE = enif_make_atom(env, "gone");
    A_ENOMEM = enif_make_atom(env, "enomem");
    A_BADARG = enif_make_atom(env, "badarg");
    A_ADD = enif_make_atom(env, "add");
    A_SUB = enif_make_atom(env, "sub");
    A_AND = enif_make_atom(env, "and");
    A_OR = enif_make_atom(env, "or");
    A_XOR = enif_make_atom(env, "xor");
    A_XCHG = enif_make_atom(env, "xchg");
    A_UNMAPPED = enif_make_atom(env, "unmapped");
    A_REMAP = enif_make_atom(env, "remap");
    A_DONE = enif_make_atom(env, "done");
    MEM = enif_open_resource_type(env, NULL, "wasm_mem", mem_dtor,
                                  ERL_NIF_RT_CREATE, NULL);
    return MEM ? 0 : -1;
}

/* What the runtime itself hands over: a term of the wrong type there is the
 * caller's mistake, and raises. */
#define GETMEM(m, i)                                                         \
    if (!enif_get_resource(env, argv[i], MEM, (void **)&(m)))                \
        return enif_make_badarg(env)
#define GETU(v, i)                                                           \
    if (!enif_get_uint64(env, argv[i], &(v))) return enif_make_badarg(env)

/* The memory and the address of an access. Generated code passes both as it
 * has them, so what is not a memory, or not an address a memory can have, is
 * out of bounds and never an exception. */
#define ACCESS(m, o)                                                         \
    if (!enif_get_resource(env, argv[0], MEM, (void **)&(m))                 \
        || !enif_get_uint64(env, argv[1], &(o)))                             \
        return A_OOB

static ERL_NIF_TERM mk_error(ErlNifEnv *env, ERL_NIF_TERM why)
{
    return enif_make_tuple2(env, A_ERROR, why);
}

/* Written so that `o + n' is never computed: it can wrap. */
static inline int inb(const mem_t *m, uint64_t o, uint64_t n)
{
    size_t s = msize(m);
    return o <= s && n <= s - o;
}

/* A value in either sign, as its 64 bits. */
static int get_word(ErlNifEnv *env, ERL_NIF_TERM t, uint64_t *v)
{
    ErlNifSInt64 s;
    ErlNifUInt64 u;
    if (enif_get_int64(env, t, &s)) { *v = (uint64_t)s; return 1; }
    if (enif_get_uint64(env, t, &u)) { *v = u; return 1; }
    return 0;
}

/* ------------------------------------------------------------------- new */

static size_t round_pg(uint64_t n)
{
    return (size_t)((n + PG - 1) & ~(uint64_t)(PG - 1));
}

/* new(InitBytes, MaxBytes) -> {ok, Mem} | {error, badarg | enomem}
 *
 * The reservation is `MaxBytes' when the host can give it, and halved until
 * it can, but never below the initial size: growth past what was reserved is
 * refused, which `memory.grow' allows for any refusal. A memory that can
 * never hold a byte reserves nothing, because a mapping of no bytes is an
 * error, and its base stays NULL. */
static ERL_NIF_TERM mem_new(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
    ErlNifUInt64 n, res;
    uint8_t *base = NULL;
    mem_t *m;
    ERL_NIF_TERM t;
    (void)argc;
    GETU(n, 0);
    GETU(res, 1);
    if (n > res || n % PG != 0 || res % PG != 0 || (size_t)res != res)
        return mk_error(env, A_BADARG);
    while (res != 0) {
        base = mmap(NULL, res, PROT_NONE,
                    MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
        if (base != MAP_FAILED) break;
        if (res <= n || res <= PG) return mk_error(env, A_ENOMEM);
        res = round_pg(res / 2);
        if (res < n) res = n;
    }
    if (n && mmap(base, n, PROT_READ | PROT_WRITE,
                  MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED | MAP_NORESERVE,
                  -1, 0)
             == MAP_FAILED) {
        munmap(base, res);
        return mk_error(env, A_ENOMEM);
    }
    m = enif_alloc_resource(MEM, sizeof *m);
    if (!m) {
        if (res) munmap(base, res);
        return mk_error(env, A_ENOMEM);
    }
    memset(m, 0, sizeof *m);
    m->base = res ? base : NULL;    /* from here the destructor unmaps it */
    m->reserved = res;
    m->mapped = n;
    m->size = n;
    m->lock = enif_mutex_create("wasm_mem");
    if (!m->lock) {
        enif_release_resource(m);
        return mk_error(env, A_ENOMEM);
    }
    t = enif_make_resource(env, m);
    enif_release_resource(m);
    return enif_make_tuple2(env, A_OK, t);
}

static ERL_NIF_TERM mem_size(ErlNifEnv *env, int argc,
                             const ERL_NIF_TERM argv[])
{
    mem_t *m;
    (void)argc;
    GETMEM(m, 0);
    return enif_make_uint64(env, msize(m));
}

static ERL_NIF_TERM reserved(ErlNifEnv *env, int argc,
                             const ERL_NIF_TERM argv[])
{
    mem_t *m;
    (void)argc;
    GETMEM(m, 0);
    return enif_make_uint64(env, m->reserved);
}

/* ---------------------------------------------------------------- growth */

/* grow_stage(Mem, NewBytes) -> {ok, Ticket} | oob | gone | {error, enomem}
 *
 * Maps up to `NewBytes' and answers a ticket naming this stage. Only the
 * latest stage can be unstaged: a stage made since may be relying on the
 * pages this one mapped. */
static ERL_NIF_TERM grow_stage(ErlNifEnv *env, int argc,
                               const ERL_NIF_TERM argv[])
{
    mem_t *m;
    ErlNifUInt64 n;
    ERL_NIF_TERM r;
    (void)argc;
    GETMEM(m, 0);
    GETU(n, 1);
    if (n % PG != 0) return enif_make_badarg(env);
    enif_mutex_lock(m->lock);
    if (m->released != LIVE) r = A_GONE;
    else if (n > m->reserved) r = A_OOB;
    else if (n > m->mapped
             && mmap(m->base + m->mapped, n - m->mapped,
                     PROT_READ | PROT_WRITE,
                     MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED | MAP_NORESERVE,
                     -1, 0)
                == MAP_FAILED)
        r = mk_error(env, A_ENOMEM);
    else {
        if (n > m->mapped) m->mapped = n;
        m->last_stage = ++m->tickets;
        r = enif_make_tuple2(env, A_OK, enif_make_uint64(env, m->last_stage));
    }
    enif_mutex_unlock(m->lock);
    return r;
}

/* grow_publish(Mem, NewBytes) -> ok | unmapped | gone. Only ever moves the
 * size up, and only over pages already staged, so it is a lock and a store
 * and no system call. `ok' means the size is at least `NewBytes' now, whoever
 * published it. */
static ERL_NIF_TERM grow_publish(ErlNifEnv *env, int argc,
                                 const ERL_NIF_TERM argv[])
{
    mem_t *m;
    ErlNifUInt64 n;
    ERL_NIF_TERM r = A_OK;
    (void)argc;
    GETMEM(m, 0);
    GETU(n, 1);
    enif_mutex_lock(m->lock);
    if (m->released != LIVE) r = A_GONE;
    else if (n > m->mapped) r = A_UNMAPPED;
    else if (n > m->size) __atomic_store_n(&m->size, n, __ATOMIC_RELEASE);
    enif_mutex_unlock(m->lock);
    return r;
}

/* grow_unstage(Mem, Ticket) -> ok. The pages staged past the published size
 * go back to the reservation, for a growth the caller was refused, unless a
 * stage was made since. */
static ERL_NIF_TERM grow_unstage(ErlNifEnv *env, int argc,
                                 const ERL_NIF_TERM argv[])
{
    mem_t *m;
    ErlNifUInt64 t;
    size_t s;
    (void)argc;
    GETMEM(m, 0);
    GETU(t, 1);
    enif_mutex_lock(m->lock);
    s = round_pg(m->size);
    if (m->released == LIVE && m->last_stage == t && m->mapped > s
        && mmap(m->base + s, m->mapped - s, PROT_NONE,
                MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED | MAP_NORESERVE,
                -1, 0) != MAP_FAILED)
        m->mapped = s;
    enif_mutex_unlock(m->lock);
    return A_OK;
}

/* --------------------------------------------------------------- release */

/* retire(Mem) -> remap | done
 *
 * Nothing is reachable from here on: the size is published as zero at once,
 * under the lock. `remap' says there are pages to give back, which is
 * `finish_release', a call of its own because remapping a large region takes
 * time nothing else should wait behind. Only the first call on a memory that
 * mapped anything answers it. */
static ERL_NIF_TERM retire(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
    mem_t *m;
    int remap = 0;
    (void)argc;
    GETMEM(m, 0);
    enif_mutex_lock(m->lock);
    if (m->released == LIVE) {
        __atomic_store_n(&m->size, 0, __ATOMIC_RELEASE);
        m->remap = m->mapped;
        remap = m->remap != 0;
        m->released = remap ? RETIRED : RELEASED;
    }
    enif_mutex_unlock(m->lock);
    return remap ? A_REMAP : A_DONE;
}

/* Outside the lock. Nothing else maps inside the region once it is retired,
 * so the remap has the range to itself. An access that passed its bounds test
 * before the size went to zero lands on the old pages or on the new ones, and
 * either way on mapped memory. */
static ERL_NIF_TERM remap_now(ErlNifEnv *env, int argc,
                              const ERL_NIF_TERM argv[])
{
    mem_t *m;
    size_t n;
    (void)argc;
    GETMEM(m, 0);
    enif_mutex_lock(m->lock);
    n = m->remap;
    enif_mutex_unlock(m->lock);
    if (mmap(m->base, n, PROT_READ | PROT_WRITE,
             MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED | MAP_NORESERVE, -1, 0)
        == MAP_FAILED)
        /* The mapping stays as it was. Advising the kernel is the next best
         * way to give the pages back; a failure here is not reportable. */
        (void)madvise(m->base, n, MADV_DONTNEED);
    enif_mutex_lock(m->lock);
    m->released = RELEASED;
    enif_mutex_unlock(m->lock);
    return A_OK;
}

/* finish_release(Mem) -> ok
 *
 * Gives back the pages of a retired memory: in place when the region is
 * small, and on a dirty scheduler, by the same call, when it is not. One call
 * does it; any other, and one on a memory that was not retired, changes
 * nothing. */
static ERL_NIF_TERM finish_release(ErlNifEnv *env, int argc,
                                   const ERL_NIF_TERM argv[])
{
    mem_t *m;
    size_t n = 0;
    int mine;
    GETMEM(m, 0);
    enif_mutex_lock(m->lock);
    mine = m->released == RETIRED;
    if (mine) {
        m->released = REMAPPING;
        n = m->remap;
    }
    enif_mutex_unlock(m->lock);
    if (!mine) return A_OK;
    if (n > BULK_DIRTY)
        return enif_schedule_nif(env, "finish_release",
                                 ERL_NIF_DIRTY_JOB_CPU_BOUND, remap_now,
                                 argc, argv);
    return remap_now(env, argc, argv);
}

/* ------------------------------------------------------- loads and stores */

/* `p' is base plus offset and the base is page-aligned, so `p' is aligned
 * exactly when the offset is. */
static inline uint64_t load_n(const uint8_t *p, unsigned n)
{
    uint64_t v = 0;
    uintptr_t a = (uintptr_t)p;
    switch (n) {
    case 1: return __atomic_load_n(p, __ATOMIC_RELAXED);
    case 2:
        if (!(a & 1))
            return __atomic_load_n((const uint16_t *)p, __ATOMIC_RELAXED);
        break;
    case 4:
        if (!(a & 3))
            return __atomic_load_n((const uint32_t *)p, __ATOMIC_RELAXED);
        break;
    case 8:
        if (!(a & 7))
            return __atomic_load_n((const uint64_t *)p, __ATOMIC_RELAXED);
        break;
    }
    GUEST_BYTES(memcpy(&v, p, n));
    return v;
}

static inline void store_n(uint8_t *p, unsigned n, uint64_t v)
{
    uintptr_t a = (uintptr_t)p;
    switch (n) {
    case 1: __atomic_store_n(p, (uint8_t)v, __ATOMIC_RELAXED); return;
    case 2:
        if (!(a & 1)) {
            __atomic_store_n((uint16_t *)p, (uint16_t)v, __ATOMIC_RELAXED);
            return;
        }
        break;
    case 4:
        if (!(a & 3)) {
            __atomic_store_n((uint32_t *)p, (uint32_t)v, __ATOMIC_RELAXED);
            return;
        }
        break;
    case 8:
        if (!(a & 7)) {
            __atomic_store_n((uint64_t *)p, v, __ATOMIC_RELAXED);
            return;
        }
        break;
    }
    GUEST_BYTES(memcpy(p, &v, n));
}

/* ldN(Mem, Addr) -> V | oob, unsigned, and ldNs the same sign-extended. */
#define LOADU(name, N, T)                                                    \
static ERL_NIF_TERM name(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) \
{                                                                            \
    mem_t *m; ErlNifUInt64 o; (void)argc;                                    \
    ACCESS(m, o);                                                            \
    if (!inb(m, o, N)) return A_OOB;                                         \
    return enif_make_uint64(env, (T)load_n(m->base + o, N));                 \
}
#define LOADS(name, N, T)                                                    \
static ERL_NIF_TERM name(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) \
{                                                                            \
    mem_t *m; ErlNifUInt64 o; (void)argc;                                    \
    ACCESS(m, o);                                                            \
    if (!inb(m, o, N)) return A_OOB;                                         \
    return enif_make_int64(env, (T)load_n(m->base + o, N));                  \
}
LOADU(ld8, 1, uint8_t) LOADU(ld16, 2, uint16_t)
LOADU(ld32, 4, uint32_t) LOADU(ld64, 8, uint64_t)
LOADS(ld8s, 1, int8_t) LOADS(ld16s, 2, int16_t)
LOADS(ld32s, 4, int32_t) LOADS(ld64s, 8, int64_t)

/* ld64s_2(Mem, A1, A2) -> [V1 | V2] | oob: two signed i64 loads in one call,
 * for generated code that makes two with nothing between them that orders
 * them. A call costs more than what it reads, so one call for both is most of
 * a call saved. Either address out of bounds answers `oob' for both: a load
 * has no effect, so the caller makes the two again one by one and the one that
 * is out of bounds says so itself. The size is read once, so both loads are
 * bounded by the same size. */
static ERL_NIF_TERM ld64s_2(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
    mem_t *m; ErlNifUInt64 a1, a2; size_t sz; ERL_NIF_TERM v1, v2;
    (void)argc;
    ACCESS(m, a1);
    if (!enif_get_uint64(env, argv[2], &a2)) return A_OOB;
    sz = msize(m);
    if (sz < 8 || a1 > sz - 8 || a2 > sz - 8) return A_OOB;
    v1 = enif_make_int64(env, (int64_t)load_n(m->base + a1, 8));
    v2 = enif_make_int64(env, (int64_t)load_n(m->base + a2, 8));
    return enif_make_list_cell(env, v1, v2);
}

/* stN(Mem, Addr, V) -> ok | oob. The value is cut to the width. */
#define STORE(name, N)                                                       \
static ERL_NIF_TERM name(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) \
{                                                                            \
    mem_t *m; ErlNifUInt64 o; uint64_t v; (void)argc;                        \
    ACCESS(m, o);                                                            \
    if (!get_word(env, argv[2], &v)) return enif_make_badarg(env);           \
    if (!inb(m, o, N)) return A_OOB;                                         \
    store_n(m->base + o, N, v);                                              \
    return A_OK;                                                             \
}
STORE(st8, 1) STORE(st16, 2) STORE(st32, 4) STORE(st64, 8)

/* ---------------------------------------------------------------- atomics */

/* Bounds first and alignment second, which is the order the specification
 * checks them in. Answers 1 with `p' and `n' set, or 0 with `*r' the answer. */
static int atomic_args(ErlNifEnv *env, const ERL_NIF_TERM argv[], mem_t **m,
                       uint8_t **p, unsigned *n, ERL_NIF_TERM *r)
{
    ErlNifUInt64 o;
    if (!enif_get_uint(env, argv[2], n)
        || (*n != 1 && *n != 2 && *n != 4 && *n != 8)) {
        *r = enif_make_badarg(env);
        return 0;
    }
    if (!enif_get_resource(env, argv[0], MEM, (void **)m)
        || !enif_get_uint64(env, argv[1], &o)
        || !inb(*m, o, *n)) {
        *r = A_OOB;
        return 0;
    }
    if (o & (*n - 1)) { *r = A_UNALIGNED; return 0; }
    *p = (*m)->base + o;
    return 1;
}

/* aload(Mem, Addr, N) -> V | oob | unaligned */
static ERL_NIF_TERM aload(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
    mem_t *m;
    uint8_t *p;
    unsigned n;
    uint64_t v;
    ERL_NIF_TERM e;
    (void)argc;
    if (!atomic_args(env, argv, &m, &p, &n, &e)) return e;
    switch (n) {
    case 1: v = __atomic_load_n(p, __ATOMIC_SEQ_CST); break;
    case 2: v = __atomic_load_n((uint16_t *)p, __ATOMIC_SEQ_CST); break;
    case 4: v = __atomic_load_n((uint32_t *)p, __ATOMIC_SEQ_CST); break;
    default: v = __atomic_load_n((uint64_t *)p, __ATOMIC_SEQ_CST); break;
    }
    return enif_make_uint64(env, v);
}

/* astore(Mem, Addr, N, V) -> ok | oob | unaligned */
static ERL_NIF_TERM astore(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
    mem_t *m;
    uint8_t *p;
    unsigned n;
    uint64_t v;
    ERL_NIF_TERM e;
    (void)argc;
    if (!atomic_args(env, argv, &m, &p, &n, &e)) return e;
    if (!get_word(env, argv[3], &v)) return enif_make_badarg(env);
    switch (n) {
    case 1: __atomic_store_n(p, (uint8_t)v, __ATOMIC_SEQ_CST); break;
    case 2:
        __atomic_store_n((uint16_t *)p, (uint16_t)v, __ATOMIC_SEQ_CST);
        break;
    case 4:
        __atomic_store_n((uint32_t *)p, (uint32_t)v, __ATOMIC_SEQ_CST);
        break;
    default: __atomic_store_n((uint64_t *)p, v, __ATOMIC_SEQ_CST); break;
    }
    return A_OK;
}

#define CAS(T, p, e, d)                                                      \
    do { T x_ = (T)(e);                                                      \
         __atomic_compare_exchange_n((T *)(p), &x_, (T)(d), 0,               \
                                     __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);    \
         old = x_; } while (0)

/* cmpxchg(Mem, Addr, N, Expected, Desired) -> Old | oob | unaligned.
 * Answers the old value either way. */
static ERL_NIF_TERM cmpxchg(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
    mem_t *m;
    uint8_t *p;
    unsigned n;
    uint64_t e, d, old;
    ERL_NIF_TERM r;
    (void)argc;
    if (!atomic_args(env, argv, &m, &p, &n, &r)) return r;
    if (!get_word(env, argv[3], &e) || !get_word(env, argv[4], &d))
        return enif_make_badarg(env);
    switch (n) {
    case 1: CAS(uint8_t, p, e, d); break;
    case 2: CAS(uint16_t, p, e, d); break;
    case 4: CAS(uint32_t, p, e, d); break;
    default: CAS(uint64_t, p, e, d); break;
    }
    return enif_make_uint64(env, old);
}

#define RMW(T, p, op, x)                                                     \
    do { T *q_ = (T *)(p); T v_ = (T)(x);                                    \
         switch (op) {                                                       \
         case 0: old = __atomic_fetch_add(q_, v_, __ATOMIC_SEQ_CST); break;  \
         case 1: old = __atomic_fetch_sub(q_, v_, __ATOMIC_SEQ_CST); break;  \
         case 2: old = __atomic_fetch_and(q_, v_, __ATOMIC_SEQ_CST); break;  \
         case 3: old = __atomic_fetch_or(q_, v_, __ATOMIC_SEQ_CST); break;   \
         case 4: old = __atomic_fetch_xor(q_, v_, __ATOMIC_SEQ_CST); break;  \
         default: old = __atomic_exchange_n(q_, v_, __ATOMIC_SEQ_CST); break; \
         } } while (0)

/* rmw(Mem, Addr, N, Op, Operand) -> Old | oob | unaligned */
static ERL_NIF_TERM rmw(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
    mem_t *m;
    uint8_t *p;
    unsigned n;
    uint64_t x, old;
    int op;
    ERL_NIF_TERM r;
    (void)argc;
    if (enif_is_identical(argv[3], A_ADD)) op = 0;
    else if (enif_is_identical(argv[3], A_SUB)) op = 1;
    else if (enif_is_identical(argv[3], A_AND)) op = 2;
    else if (enif_is_identical(argv[3], A_OR)) op = 3;
    else if (enif_is_identical(argv[3], A_XOR)) op = 4;
    else if (enif_is_identical(argv[3], A_XCHG)) op = 5;
    else return enif_make_badarg(env);
    if (!atomic_args(env, argv, &m, &p, &n, &r)) return r;
    if (!get_word(env, argv[4], &x)) return enif_make_badarg(env);
    switch (n) {
    case 1: RMW(uint8_t, p, op, x); break;
    case 2: RMW(uint16_t, p, op, x); break;
    case 4: RMW(uint32_t, p, op, x); break;
    default: RMW(uint64_t, p, op, x); break;
    }
    return enif_make_uint64(env, old);
}

/* ------------------------------------------------------------------- bulk */

/* Each of these answers as soon as its bounds are checked when there is
 * nothing to move: a memory that reserved nothing has a NULL base, and a NULL
 * pointer is not one `memcpy' may be given, whatever the length. */

/* fill(Mem, Addr, Byte, Len) -> ok | oob */
static ERL_NIF_TERM fill_now(ErlNifEnv *env, int argc,
                             const ERL_NIF_TERM argv[])
{
    mem_t *m;
    ErlNifUInt64 o, len;
    uint64_t b;
    (void)argc;
    ACCESS(m, o);
    if (!get_word(env, argv[2], &b)) return enif_make_badarg(env);
    if (!enif_get_uint64(env, argv[3], &len) || !inb(m, o, len)) return A_OOB;
    if (len == 0) return A_OK;
    GUEST_BYTES(memset(m->base + o, (int)(b & 0xff), len));
    return A_OK;
}

/* copy(Dst, DstAddr, Src, SrcAddr, Len) -> ok | oob. One memory or two, and
 * the ranges may overlap. */
static ERL_NIF_TERM copy_now(ErlNifEnv *env, int argc,
                             const ERL_NIF_TERM argv[])
{
    mem_t *dm, *sm;
    ErlNifUInt64 d, s, len;
    (void)argc;
    ACCESS(dm, d);
    if (!enif_get_resource(env, argv[2], MEM, (void **)&sm)
        || !enif_get_uint64(env, argv[3], &s)
        || !enif_get_uint64(env, argv[4], &len)
        || !inb(dm, d, len) || !inb(sm, s, len))
        return A_OOB;
    if (len == 0) return A_OK;
    GUEST_BYTES(memmove(dm->base + d, sm->base + s, len));
    return A_OK;
}

/* read(Mem, Addr, Len) -> Bin | oob | {error, enomem}
 *
 * Up to a page the binary is the process's own to make. A larger one is
 * allocated by the call that can be refused, and filled before it becomes a
 * term: `enif_make_binary' may copy a small one onto the heap and free what
 * `b.data' pointed to. */
static ERL_NIF_TERM read_now(ErlNifEnv *env, int argc,
                             const ERL_NIF_TERM argv[])
{
    mem_t *m;
    ErlNifUInt64 o, len;
    ErlNifBinary b;
    ERL_NIF_TERM t;
    unsigned char *p;
    (void)argc;
    ACCESS(m, o);
    if (!enif_get_uint64(env, argv[2], &len) || !inb(m, o, len)) return A_OOB;
    if (len == 0) {
        (void)enif_make_new_binary(env, 0, &t);
        return t;
    }
    if (len <= BULK_DIRTY) {
        if (!(p = enif_make_new_binary(env, len, &t)))
            return mk_error(env, A_ENOMEM);
        GUEST_BYTES(memcpy(p, m->base + o, len));
        return t;
    }
    if (!enif_alloc_binary(len, &b)) return mk_error(env, A_ENOMEM);
    GUEST_BYTES(memcpy(b.data, m->base + o, len));
    return enif_make_binary(env, &b);
}

/* write(Mem, Addr, Bin) -> ok | oob */
static ERL_NIF_TERM write_now(ErlNifEnv *env, int argc,
                              const ERL_NIF_TERM argv[])
{
    mem_t *m;
    ErlNifUInt64 o;
    ErlNifBinary b;
    (void)argc;
    ACCESS(m, o);
    if (!enif_inspect_binary(env, argv[2], &b)) return enif_make_badarg(env);
    if (!inb(m, o, b.size)) return A_OOB;
    if (b.size == 0) return A_OK;
    GUEST_BYTES(memcpy(m->base + o, b.data, b.size));
    return A_OK;
}

/* The length is read here only to choose the scheduler; the work, bounds
 * included, is done again by the function that runs, on whichever one. A
 * length that cannot be read is that function's to answer, where it is. */
#define BULK(name, erl, now, li)                                             \
static ERL_NIF_TERM name(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) \
{                                                                            \
    ErlNifUInt64 len;                                                        \
    if (enif_get_uint64(env, argv[li], &len) && len > BULK_DIRTY)            \
        return enif_schedule_nif(env, erl, ERL_NIF_DIRTY_JOB_CPU_BOUND,      \
                                 now, argc, argv);                           \
    return now(env, argc, argv);                                             \
}
BULK(fill, "fill", fill_now, 3)
BULK(copy, "copy", copy_now, 4)
BULK(read_, "read", read_now, 2)

static ERL_NIF_TERM write_(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
    ErlNifBinary b;
    if (enif_inspect_binary(env, argv[2], &b) && b.size > BULK_DIRTY)
        return enif_schedule_nif(env, "write", ERL_NIF_DIRTY_JOB_CPU_BOUND,
                                 write_now, argc, argv);
    return write_now(env, argc, argv);
}

static ErlNifFunc funcs[] = {
    {"new", 2, mem_new, 0}, {"size", 1, mem_size, 0},
    {"reserved", 1, reserved, 0},
    {"grow_stage", 2, grow_stage, 0}, {"grow_publish", 2, grow_publish, 0},
    {"grow_unstage", 2, grow_unstage, 0},
    {"retire", 1, retire, 0}, {"finish_release", 1, finish_release, 0},
    {"ld8", 2, ld8, 0}, {"ld16", 2, ld16, 0}, {"ld32", 2, ld32, 0},
    {"ld64", 2, ld64, 0}, {"ld8s", 2, ld8s, 0}, {"ld16s", 2, ld16s, 0},
    {"ld32s", 2, ld32s, 0}, {"ld64s", 2, ld64s, 0},
    {"ld64s_2", 3, ld64s_2, 0},
    {"st8", 3, st8, 0}, {"st16", 3, st16, 0}, {"st32", 3, st32, 0},
    {"st64", 3, st64, 0},
    {"aload", 3, aload, 0}, {"astore", 4, astore, 0},
    {"cmpxchg", 5, cmpxchg, 0}, {"rmw", 5, rmw, 0},
    {"fill", 4, fill, 0}, {"copy", 5, copy, 0},
    {"read", 3, read_, 0}, {"write", 3, write_, 0},
};

ERL_NIF_INIT(wasm_mem_nif, funcs, on_load, NULL, NULL, NULL)
