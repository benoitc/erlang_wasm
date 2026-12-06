# Gates for i64 operations that keep a small value small, written before measuring (2026-12-05)

`wrap(64, _)` masks with 2^64-1 and folds with 2^63, and `uns(64, _)` masks
with 2^64-1. Both literals are past the 60 bits of a BEAM immediate, so the
operation is bignum work however small the value. Five places used one where
the value is already in range, or where a mask of at most 59 bits does:

- a load of 1, 2 or 4 bytes into an i64 (`decode/3`), and a sign-extending
  load into an i32;
- a product or a left shift known to fit an immediate (`emit2_canon/4`);
- `i64.lt_u`, `le_u`, `gt_u`, `ge_u`, which now compare by sign first;
- `i64.shr_u` by a constant of 5 or more, which shifts the signed value and
  masks after.

`i64.shr_u` by a variable count or a constant below 5 keeps its mask: a case
on the sign was measured and dropped (`ATTEMPTS.md`, "Avoiding `uns(64, _)`
in `i64.shr_u`").

What chose this change: unkernel_beam's offline apk lookup spends 30.5% of
its scheduler time in the runtime's big-integer helpers
(unkernel_beam, `bench/apk-search/README.md`). The memory layouts measured
next are compared on what remains of that share, so the part the generator
itself causes is removed first.

Builds: `base` is `perf/live-continuation-locals`, `change` the
`perf/i64-small-values` branch on top of it; both from `git archive`. Host:
the Mac mini (Apple M5 Pro, OTP 29.1.3). Each run is a fresh emulator and
waits for the 5-minute load to be under 4.5; the range is stated with the
result. A ratio is the median of paired change/base within one ordering.

G1, G2 and G3 are read from the sweeps of `../live-locals/gates.md`, which
run `main`, the base and the change in turn, forwards and backwards: the
base here is the middle arm there. Its null set, and the code cache each arm
of G2 loads its hot set from, are described there.

| gate | measure | pass |
| --- | --- | --- |
| G1 (regression) | QuickJS `realbench main qjs on`, compiled, ten sweeps, five per ordering | at most 1.03 in both orderings |
| G2 (regression) | the SQLite point select of `sqlitebench time`, lowest round mean of six, twelve sweeps, six per ordering | at most 1.03 in both orderings |
| G3 (regression) | the SQLite hot set's compile, the warm-up's reported milliseconds, four sweeps with no cache on the second host, two per ordering | at most 1.05 in both orderings |
| P1 (the claim) | `perinstr`, nanoseconds an operation, for each of the five on a value that fits 60 bits, three fresh emulators per side | faster in every run |
| P2 (regression) | `perinstr` for `i64.shr_u` by a variable count and by 1, and the signed comparisons | within 5% |
| R1 | unkernel_beam `bench/apk-search`: the later lookups, and the share of big-integer helpers in a native sample, change against base | reported |
