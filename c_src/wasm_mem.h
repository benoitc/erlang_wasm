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
        unsigned k = (unsigned)(a & 7);
        const uint64_t *q = (const uint64_t *)(a - k);
        v = __atomic_load_n(q, G_RELAXED) >> (8 * k);
        if (k + n > 8)
            v |= __atomic_load_n(q + 1, G_RELAXED) << (64 - 8 * k);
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
    /* The widest naturally aligned piece at each step, lowest byte first. */
    while (n) {
        a = (uintptr_t)p;
        if (n >= 4 && !(a & 3)) {
            __atomic_store_n((uint32_t *)p, (uint32_t)v, G_RELAXED);
            p += 4; n -= 4; v = n ? v >> 32 : 0;
        } else if (n >= 2 && !(a & 1)) {
            __atomic_store_n((uint16_t *)p, (uint16_t)v, G_RELAXED);
            p += 2; n -= 2; v >>= 16;
        } else {
            __atomic_store_n(p, (uint8_t)v, G_RELAXED);
            p += 1; n -= 1; v >>= 8;
        }
    }
}

/* An aligned guest word, loaded or stored relaxed. A loop of atomic
 * accesses is kept as written, so the loops below unroll by hand: eight
 * words, 64 bytes, at a time. */
#define G_LD(p) __atomic_load_n((const uint64_t *)(p), G_RELAXED)
#define G_ST(p, v) __atomic_store_n((uint64_t *)(p), (v), G_RELAXED)
#define G_LD8(w, p)                                                          \
    do {                                                                     \
        (w)[0] = G_LD((p)); (w)[1] = G_LD((p) + 8);                          \
        (w)[2] = G_LD((p) + 16); (w)[3] = G_LD((p) + 24);                    \
        (w)[4] = G_LD((p) + 32); (w)[5] = G_LD((p) + 40);                    \
        (w)[6] = G_LD((p) + 48); (w)[7] = G_LD((p) + 56);                    \
    } while (0)
#define G_ST8(p, w)                                                          \
    do {                                                                     \
        G_ST((p), (w)[0]); G_ST((p) + 8, (w)[1]);                            \
        G_ST((p) + 16, (w)[2]); G_ST((p) + 24, (w)[3]);                      \
        G_ST((p) + 32, (w)[4]); G_ST((p) + 40, (w)[5]);                      \
        G_ST((p) + 48, (w)[6]); G_ST((p) + 56, (w)[7]);                      \
    } while (0)

/* `n' guest bytes from `src' to the caller's own `dst'. */
static inline void guest_read(uint8_t *dst, const uint8_t *src, size_t n)
{
    uint64_t w[8];
    for (; n && ((uintptr_t)src & 7); n--)
        *dst++ = __atomic_load_n(src++, G_RELAXED);
    for (; n >= 64; n -= 64, src += 64, dst += 64) {
        G_LD8(w, src);
        memcpy(dst, w, 64);
    }
    for (; n >= 8; n -= 8, src += 8, dst += 8) {
        w[0] = G_LD(src);
        memcpy(dst, w, 8);
    }
    for (; n; n--)
        *dst++ = __atomic_load_n(src++, G_RELAXED);
}

/* `n' of the caller's own bytes from `src' to guest `dst'. */
static inline void guest_write(uint8_t *dst, const uint8_t *src, size_t n)
{
    uint64_t w[8];
    for (; n && ((uintptr_t)dst & 7); n--)
        __atomic_store_n(dst++, *src++, G_RELAXED);
    for (; n >= 64; n -= 64, src += 64, dst += 64) {
        memcpy(w, src, 64);
        G_ST8(dst, w);
    }
    for (; n >= 8; n -= 8, src += 8, dst += 8) {
        memcpy(w, src, 8);
        G_ST(dst, w[0]);
    }
    for (; n; n--)
        __atomic_store_n(dst++, *src++, G_RELAXED);
}

static inline void guest_fill(uint8_t *dst, uint8_t b, size_t n)
{
    uint64_t v = UINT64_C(0x0101010101010101) * b;
    uint64_t w[8] = {v, v, v, v, v, v, v, v};
    if (n <= 16) {
        /* Most fills a compiler emits are this short: at most two stores
         * split into aligned pieces, not a byte at a time to alignment. */
        if (n > 8) {
            store_n(dst, 8, v);
            store_n(dst + 8, (unsigned)(n - 8), v);
        } else if (n) {
            store_n(dst, (unsigned)n, v);
        }
        return;
    }
    for (; (uintptr_t)dst & 7; n--)
        __atomic_store_n(dst++, b, G_RELAXED);
    for (; n >= 64; n -= 64, dst += 64)
        G_ST8(dst, w);
    for (; n >= 8; n -= 8, dst += 8)
        G_ST(dst, v);
    for (; n; n--)
        __atomic_store_n(dst++, b, G_RELAXED);
}

/* Bytes a backward copy between ranges aligned differently moves at a
 * time, through a buffer on the stack. */
#define GUEST_CHUNK 512

/* `n' guest bytes from `src' to guest `dst', in one memory or two, the ranges
 * possibly overlapping: as `memmove', front to back when the destination is
 * below the source or clear of it, back to front otherwise, so no byte is
 * written before it is read. Each block of words is loaded whole before any
 * of it is stored, which keeps that true inside a block. */
static inline void guest_move(uint8_t *dst, const uint8_t *src, size_t n)
{
    int up = dst < src || dst >= src + n;
    uint64_t w[8];
    if (dst == src || n == 0) return;
    if (n <= 16) {
        /* Most copies a compiler emits are this short. Every byte is read
         * before any is written, so an overlap moves as `memmove' moves it:
         * at most four aligned loads and two stores split into pieces, not
         * a byte at a time to alignment. */
        uint64_t lo = load_n(src, n < 8 ? (unsigned)n : 8);
        uint64_t hi = n > 8 ? load_n(src + 8, (unsigned)(n - 8)) : 0;
        store_n(dst, n < 8 ? (unsigned)n : 8, lo);
        if (n > 8) store_n(dst + 8, (unsigned)(n - 8), hi);
        return;
    }
    if ((((uintptr_t)dst ^ (uintptr_t)src) & 7) == 0) {
        if (up) {
            for (; (uintptr_t)src & 7; n--)
                __atomic_store_n(dst++, __atomic_load_n(src++, G_RELAXED),
                                 G_RELAXED);
            for (; n >= 64; n -= 64, src += 64, dst += 64) {
                G_LD8(w, src);
                G_ST8(dst, w);
            }
            for (; n >= 8; n -= 8, src += 8, dst += 8)
                G_ST(dst, G_LD(src));
            for (; n; n--)
                __atomic_store_n(dst++, __atomic_load_n(src++, G_RELAXED),
                                 G_RELAXED);
        } else {
            src += n;
            dst += n;
            for (; (uintptr_t)src & 7; n--)
                __atomic_store_n(--dst, __atomic_load_n(--src, G_RELAXED),
                                 G_RELAXED);
            for (; n >= 64; n -= 64) {
                src -= 64;
                dst -= 64;
                G_LD8(w, src);
                G_ST8(dst, w);
            }
            for (; n >= 8; n -= 8) {
                src -= 8;
                dst -= 8;
                G_ST(dst, G_LD(src));
            }
            for (; n; n--)
                __atomic_store_n(--dst, __atomic_load_n(--src, G_RELAXED),
                                 G_RELAXED);
        }
        return;
    }
    if (up) {
        /* Aligned differently, front to back, in one pass: the destination
         * aligned a byte at a time, then each of its words made of two
         * aligned source words shifted together, little-endian as the
         * library requires. The source word after the last one a byte is
         * taken from is never read, so nothing past the range's last word
         * is. A word stored is never one a later word is read from, since
         * the destination is below the source or clear of it. */
        const uint8_t *s;
        unsigned k, r, l;
        uint64_t lo;
        for (; (uintptr_t)dst & 7; n--)
            __atomic_store_n(dst++, __atomic_load_n(src++, G_RELAXED),
                             G_RELAXED);
        k = (unsigned)((uintptr_t)src & 7);
        s = src - k;
        r = 8 * k;
        l = 64 - r;
        lo = G_LD(s);
        for (; n >= 64; n -= 64, s += 64, dst += 64) {
            G_LD8(w, s + 8);
            G_ST(dst, (lo >> r) | (w[0] << l));
            G_ST(dst + 8, (w[0] >> r) | (w[1] << l));
            G_ST(dst + 16, (w[1] >> r) | (w[2] << l));
            G_ST(dst + 24, (w[2] >> r) | (w[3] << l));
            G_ST(dst + 32, (w[3] >> r) | (w[4] << l));
            G_ST(dst + 40, (w[4] >> r) | (w[5] << l));
            G_ST(dst + 48, (w[5] >> r) | (w[6] << l));
            G_ST(dst + 56, (w[6] >> r) | (w[7] << l));
            lo = w[7];
        }
        for (; n >= 8; n -= 8, s += 8, dst += 8) {
            uint64_t hi = G_LD(s + 8);
            G_ST(dst, (lo >> r) | (hi << l));
            lo = hi;
        }
        for (src = s + k; n; n--)
            __atomic_store_n(dst++, __atomic_load_n(src++, G_RELAXED),
                             G_RELAXED);
        return;
    }
    {
        uint8_t buf[GUEST_CHUNK];
        for (size_t end = n; end > 0;) {
            size_t c = end < GUEST_CHUNK ? end : GUEST_CHUNK;
            end -= c;
            guest_read(buf, src + end, c);
            guest_write(dst + end, buf, c);
        }
    }
}

#endif
