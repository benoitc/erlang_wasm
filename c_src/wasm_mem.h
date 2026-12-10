/* The layout of a linear memory and the checks every access makes, shared by
 * the memory library (`wasm_mem_nif.c') and the engine (`wasm_vm.c'), which
 * are one shared library: a resource type belongs to the library that opened
 * it, so the engine can read a memory only from inside this one.
 *
 * Nothing here is new: it moved out of `wasm_mem_nif.c' unchanged, so both
 * files bounds-check, load and store exactly as the library always has. */
#ifndef WASM_MEM_H
#define WASM_MEM_H

#include <erl_nif.h>
#include <stdint.h>
#include <string.h>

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

/* The resource type of a memory, opened by `wasm_mem_nif.c'. */
extern ErlNifResourceType *wasm_mem_rt;

static inline size_t msize(const mem_t *m)
{
    return __atomic_load_n(&m->size, __ATOMIC_ACQUIRE);
}

/* Written so that `o + n' is never computed: it can wrap. */
static inline int inb(const mem_t *m, uint64_t o, uint64_t n)
{
    size_t s = msize(m);
    return o <= s && n <= s - o;
}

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

#endif
