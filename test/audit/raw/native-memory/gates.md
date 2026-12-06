# Gates for a memory whose bytes a NIF holds (set 2026-12-05, before the kind was wired)

A memory is `atomics` arrays of 64-bit words. A word at or past 2^59 is a
bignum on the BEAM, so a load of part of one shifts and masks a bignum and a
store reads, splices and writes one; and a continuation of compiled code
carries six values of translation cache for memory 0 through every join.
unkernel_beam's offline apk lookup, an aarch64 emulator working on 64-bit
values, spent 30.5% of its time in the big-integer helpers.

The `native` kind keeps a memory's bytes in one region the optional
`wasm_mem_nif` library maps. A load or a store is one call that answers a
value or `oob`; compiled code for such a memory carries no cache. It is
opt-in for each memory, and a memory that does not ask for it is what it
was.

## Go or no-go, before any wiring

`bench/paths/nifmem.erl`: one access through a NIF that owns the bytes
against the `atomics` shape generated code makes, on words that are small
integers and on words with their high bits set. The table went to the
maintainer whatever it showed; the expected result was a loss on small
words and a win on high-bit ones.

## Gates, written with the request for the kind

Host: the Mac mini (Apple M5 Pro, OTP 29.1.3). A fresh emulator per run,
orderings interleaved, the 5-minute load stated with the result.

| gate | measure | pass |
| --- | --- | --- |
| U (the claim) | unkernel_beam `bench/apk-search/run.escript`, guest JIT off, the later lookups, a `native` guest memory against an ordinary one, the same erlang_wasm tree and worker stage, three interleaved pairs | at least 10% faster |
| H | the big-integer helpers' share of a native sample of a later lookup | lower |
| M | peak resident size of the emulator running the 512 MiB guest | not higher |
| Q (regression) | QuickJS `realbench`, compiled and interpreted, on an ordinary memory, this branch against the one before it | at most 1.03 in both orderings |
| S (regression) | the SQLite point select of `sqlitebench time`, on an ordinary memory, each arm from its own code cache | at most 1.03 in both orderings |

A failed gate is reported as failed. It is not moved.
