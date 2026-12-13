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

/* Guest bytes are only ever read and written with atomic loads and stores.
 * Two processes may use one memory at once, whether a shared memory's agents
 * or an embedder reading a guest's memory while it runs, and a plain load or
 * store racing another access to the same bytes is undefined in C11, however
 * WebAssembly lets such an access tear. A relaxed atomic access races nothing:
 * it orders nothing either, so the bytes can still tear as WebAssembly allows,
 * at the size each access is made, and an aligned relaxed load or store of
 * eight bytes or less is the plain instruction on every target this builds
 * for. So:
 *
 *  - an aligned scalar access is one atomic access;
 *  - an unaligned load reads the one or two aligned words around it and
 *    shifts the value out, and an unaligned store writes naturally aligned
 *    pieces, each atomic;
 *  - a bulk access moves aligned eight-byte words, with single bytes at its
 *    ends, and a copy between ranges aligned differently goes through a
 *    buffer of the caller's in chunks.
 *
 * An aligned word holding an in-bounds byte is itself in bounds, since a
 * memory's base is page-aligned and its size a whole number of pages: the
 * unaligned load never reads past the mapping. ThreadSanitizer sees every one
 * of these accesses as atomic, so it watches the guest's bytes as it does the
 * library's own state. */
#define G_RELAXED __ATOMIC_RELAXED

/* Two's-complement bit patterns read as signed values, in arithmetic C11
 * defines: converting an unsigned value past the signed type's maximum is
 * implementation-defined, so the top half is moved down by hand. Clang and
 * GCC compile each to the instructions the plain cast gave. */
static inline int64_t s64(uint64_t x)
{
    return x <= (uint64_t)INT64_MAX
               ? (int64_t)x
               : (int64_t)(x - (uint64_t)INT64_MIN) + INT64_MIN;
}

static inline int32_t s32(uint32_t x)
{
    return x <= (uint32_t)INT32_MAX
               ? (int32_t)x
               : (int32_t)(x - (uint32_t)INT32_MIN) + INT32_MIN;
}

/* The low `bits' of `x' (8, 16 or 32) sign-extended to 64. */
static inline uint64_t sext(uint64_t x, unsigned bits)
{
    uint64_t m = (uint64_t)1 << (bits - 1);
    return ((x & ((m << 1) - 1)) ^ m) - m;
}

/* The same to 32, for an i32 result: computed in 32 bits, so it compiles to
 * the one sign-extending instruction the cast did. */
static inline uint32_t sext32(uint32_t x, unsigned bits)
{
    uint32_t m = (uint32_t)1 << (bits - 1);
    return ((x & ((m << 1) - 1)) ^ m) - m;
}

/* An arithmetic shift right: the sign copied into the bits shifted in. No
 * portable spelling compiles to one shift under GCC (three instructions at
 * best), so this is the signed shift, on a value `s32' or `s64' made without
 * an implementation-defined conversion, and the one assumption it makes is
 * checked when it is compiled: an implementation that shifts a negative
 * value otherwise does not build this. */
_Static_assert((-8 >> 1) == -4, "signed >> must shift the sign in");

static inline uint32_t sar32(uint32_t x, unsigned s)
{
    return (uint32_t)(s32(x) >> s);
}

static inline uint64_t sar64(uint64_t x, unsigned s)
{
    return (uint64_t)(s64(x) >> s);
}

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
    {
        /* The aligned word holding the first byte, and the next one only
         * when the bytes run into it: otherwise that word again, so a load
         * at the memory's end stays inside it. No branch on the address,
         * which an interpreter reading operands at every alignment would
         * mispredict. */
        unsigned k = (unsigned)(a & 7);
        const uint64_t *q = (const uint64_t *)(a - k);
        uint64_t lo = __atomic_load_n(q, G_RELAXED);
        uint64_t hi = __atomic_load_n(q + (k + n > 8), G_RELAXED);
        v = (lo >> (8 * k)) | ((hi << 1) << (63 - 8 * k));
    }
    return n == 8 ? v : v & ((UINT64_C(1) << (8 * n)) - 1);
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
    /* A byte at a time, lowest first: no branch on the address, and a
     * racing access may tear an unaligned store at any byte anyway. */
    for (unsigned i = 0; i < n; i++)
        __atomic_store_n(p + i, (uint8_t)(v >> (8 * i)), G_RELAXED);
}

/* `n' guest bytes from `src' to the caller's own `dst'. */
static inline void guest_read(uint8_t *dst, const uint8_t *src, size_t n)
{
    for (; n && ((uintptr_t)src & 7); n--)
        *dst++ = __atomic_load_n(src++, G_RELAXED);
    for (; n >= 8; n -= 8, src += 8, dst += 8) {
        uint64_t w = __atomic_load_n((const uint64_t *)src, G_RELAXED);
        memcpy(dst, &w, 8);
    }
    for (; n; n--)
        *dst++ = __atomic_load_n(src++, G_RELAXED);
}

/* `n' of the caller's own bytes from `src' to guest `dst'. */
static inline void guest_write(uint8_t *dst, const uint8_t *src, size_t n)
{
    for (; n && ((uintptr_t)dst & 7); n--)
        __atomic_store_n(dst++, *src++, G_RELAXED);
    for (; n >= 8; n -= 8, src += 8, dst += 8) {
        uint64_t w;
        memcpy(&w, src, 8);
        __atomic_store_n((uint64_t *)dst, w, G_RELAXED);
    }
    for (; n; n--)
        __atomic_store_n(dst++, *src++, G_RELAXED);
}

static inline void guest_fill(uint8_t *dst, uint8_t b, size_t n)
{
    uint64_t w = UINT64_C(0x0101010101010101) * b;
    if (n <= 16) {
        /* Most fills a compiler emits are this short: at most two stores
         * split into aligned pieces, not a byte at a time to alignment. */
        if (n > 8) {
            store_n(dst, 8, w);
            store_n(dst + 8, (unsigned)(n - 8), w);
        } else if (n) {
            store_n(dst, (unsigned)n, w);
        }
        return;
    }
    for (; n && ((uintptr_t)dst & 7); n--)
        __atomic_store_n(dst++, b, G_RELAXED);
    for (; n >= 8; n -= 8, dst += 8)
        __atomic_store_n((uint64_t *)dst, w, G_RELAXED);
    for (; n; n--)
        __atomic_store_n(dst++, b, G_RELAXED);
}

/* Bytes a copy between ranges aligned differently moves at a time, through
 * a buffer on the stack. */
#define GUEST_CHUNK 512

/* `n' guest bytes from `src' to guest `dst', in one memory or two, the ranges
 * possibly overlapping: as `memmove', front to back when the destination is
 * below the source or clear of it, back to front otherwise, so no byte is
 * written before it is read. */
static inline void guest_move(uint8_t *dst, const uint8_t *src, size_t n)
{
    int up = dst < src || dst >= src + n;
    if (dst == src || n == 0) return;
    if (n <= 16) {
        /* Most copies a compiler emits are this short. Every byte is read
         * before any is written, so an overlap moves as `memmove' moves it:
         * at most four aligned loads and two stores split into pieces, not
         * a byte at a time to alignment, or through the buffer below. */
        uint64_t lo = load_n(src, n < 8 ? (unsigned)n : 8);
        uint64_t hi = n > 8 ? load_n(src + 8, (unsigned)(n - 8)) : 0;
        store_n(dst, n < 8 ? (unsigned)n : 8, lo);
        if (n > 8) store_n(dst + 8, (unsigned)(n - 8), hi);
        return;
    }
    if ((((uintptr_t)dst ^ (uintptr_t)src) & 7) == 0) {
        if (up) {
            for (; n && ((uintptr_t)src & 7); n--)
                __atomic_store_n(dst++, __atomic_load_n(src++, G_RELAXED),
                                 G_RELAXED);
            for (; n >= 8; n -= 8, src += 8, dst += 8)
                __atomic_store_n((uint64_t *)dst,
                                 __atomic_load_n((const uint64_t *)src,
                                                 G_RELAXED),
                                 G_RELAXED);
            for (; n; n--)
                __atomic_store_n(dst++, __atomic_load_n(src++, G_RELAXED),
                                 G_RELAXED);
        } else {
            src += n;
            dst += n;
            for (; n && ((uintptr_t)src & 7); n--)
                __atomic_store_n(--dst, __atomic_load_n(--src, G_RELAXED),
                                 G_RELAXED);
            for (; n >= 8; n -= 8) {
                src -= 8;
                dst -= 8;
                __atomic_store_n((uint64_t *)dst,
                                 __atomic_load_n((const uint64_t *)src,
                                                 G_RELAXED),
                                 G_RELAXED);
            }
            for (; n; n--)
                __atomic_store_n(--dst, __atomic_load_n(--src, G_RELAXED),
                                 G_RELAXED);
        }
        return;
    }
    {
        uint8_t buf[GUEST_CHUNK];
        if (up) {
            for (size_t off = 0; off < n; off += GUEST_CHUNK) {
                size_t k = n - off < GUEST_CHUNK ? n - off : GUEST_CHUNK;
                guest_read(buf, src + off, k);
                guest_write(dst + off, buf, k);
            }
        } else {
            for (size_t end = n; end > 0;) {
                size_t k = end < GUEST_CHUNK ? end : GUEST_CHUNK;
                end -= k;
                guest_read(buf, src + end, k);
                guest_write(dst + end, buf, k);
            }
        }
    }
}

#endif
