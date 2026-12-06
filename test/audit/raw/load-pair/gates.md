# Gates for two i64 loads in one call of the memory library, written before any code (2026-12-05)

On a `native` memory every load and store is one call of `wasm_mem_nif`. A
call costs about 6.6 ns whatever it reads: 4.1 ns for the call itself, the
rest for the handle, the address and the answer (`bench/paths/nifmem.erl`,
Mac mini). A native sample of unkernel_beam's offline apk lookup has 32% of
its time in that machinery, so the only lever is fewer calls.

`wasm_mem_nif:ld64s_2(Mem, A1, A2)` reads two i64s and answers one cons cell
`[V1 | V2]`, or `oob` when either address is out of bounds. Generated code
for a `native` memory uses it for two `i64.load`s that follow each other
with nothing between them that fixes their order: no memory access, call or
control instruction, nothing that can trap, no global written, and nothing
that takes the first load's result (it may go straight into a local the
second address does not read). On `oob` the two ordinary loads run in
order, so the access that is out of bounds raises its own trap. A load has
no effect, so nothing is done twice that shows.

What chose this change, counted on the kernel's unit (one later lookup,
`call_count` and marked pairs, 2026-12-05):

| | a lookup |
| --- | ---: |
| calls of the memory library | 1,197 million |
| `ld64s` | 64.3% |
| second loads of a pair under the rule above | 132.5 million, 11.1% of the calls |
| two calls against one, 25 values live | 17.2 against 13.0 ns |

The estimate before building is 0.42 to 0.54 s of a 20.4 s lookup.

Left out at screening, each under 2% of the lookup by the same counts and
recorded in `ATTEMPTS.md`: two stores in one call (2.7% of the calls,
0.16 s), a load, an add and a store in one call (at most 1.3%, under
0.1 s), and narrow answers built with `enif_make_uint` and `enif_make_int`
(0.2 ns on 13% of the calls).

## Builds, host, protocol

For the kernel, `base` is `mem/native-bytes` with
`perf/single-site-continuations` merged in, and `change` that with this
branch merged in: two integration branches that are not proposed, one
worker stage a side. Host: the Mac mini (Apple M5 Pro, OTP 29.1.3). Each run
is a fresh emulator and waits for the 5-minute load to be under 4.5; the
range is stated with the result. A ratio is the median of paired
change/base within one ordering, and orderings are interleaved.

| gate | measure | pass |
| --- | --- | --- |
| B-U (the claim) | unkernel_beam `bench/apk-search/run.escript`, native memory, guest JIT off, the later lookups of a run, three interleaved pairs | at most 0.985 in both orderings |
| B-R (the rule fires) | calls of `wasm_mem_nif` in one later lookup, counted with `call_count` | at least 10% fewer |
| B-C (other kinds untouched) | the unit of QuickJS's hot set for a `words64` memory, built by this branch and by its base | byte for byte the same |
| B-S | `scripts/sanitize.sh`: AddressSanitizer, UndefinedBehaviorSanitizer and ThreadSanitizer over the suites that reach the new function | clean |
| B-T | the first address out of bounds, the second, both, an unaligned address, the last 8 bytes of the memory, in both tiers against the interpreter, each case seen failing under a deliberate fault first | all agree |
| End | native with both changes against `mem/native-bytes` alone, the later lookups, three interleaved pairs | at most 0.95 in both orderings |

A failed gate is reported as failed. It is not moved.

## The base, after the gates were run (added 2026-12-06)

These gates name as base the native memory with
`perf/single-site-continuations` merged in. That change missed its own
gates on this lookup (0.986 / 0.981 where 0.97 was asked, 13% fewer
continuation entries where 20% was asked) and is proposed apart, as a
follow-up. So B-U was measured a second time on `mem/native-bytes` alone,
three pairs an ordering: 0.972 / 0.966. `results.txt` has both, and
`PERF.md` reports both. No pass mark changed.
