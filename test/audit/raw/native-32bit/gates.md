# Gates for a native memory under 32-bit guests, written before measuring (2026-12-08)

`docs/memory.md` and `docs/tuning.md` tell the reader that a guest of 32-bit
values, such as QuickJS or SQLite, gains nothing from a `native` memory: a
call into the memory library costs more than an access to a small word. That
was reasoned from single accesses (`PERF.md`, "A memory whose bytes a NIF
holds"), not measured on either guest. A screen run on 0.21.0 for
another question measured the opposite in three interleaved runs: SQLite's
point select 50.1 to 50.6 us native against 73.9 to 74.7 us on the default
kind, QuickJS realbench 29.5 to 30.2 ms against 42.2 to 43.7 ms.

## Builds, host, protocol

One tree, `main` at bcddb7d (0.21.0). Each guest's hot-set unit built once
for each kind with `wasm:precompile/2` (QuickJS: the 223 functions realbench's
tier compiles; SQLite: the 382 the bench's tier compiles), preloaded in every
run, so no run compiles. Host: the Mac mini (Apple M5 Pro, OTP 29.1.3). A run
is a fresh emulator that starts only when the 5-minute load is under 4.5 and
records it at both ends. A pair is one run of each side, back to back; six
pairs with the default kind first and six with native first. A ratio is
native over default; the decision is the median of the paired ratios in each
ordering.

| gate | measure | pass |
| --- | --- | --- |
| N0 | each arm below with the default kind on both sides | median in [0.95, 1.05] in each ordering, or the set is redone (three times at most) |
| N-Q | QuickJS realbench script, compiled from the unit, minimum of 20 `_start`s in a launch | at most 0.95 in both orderings |
| N-S | wasm_sqlite point select, 10,000 rows, minimum of five rounds of 5,000 selects in a launch, microseconds a select | at most 0.95 in both orderings |
| N-I | QuickJS realbench script interpreted, minimum of three `_start`s | reported, no pass mark |

The pages change only for a guest whose gate passes. A gate that fails is
reported and the page stays as it is for that guest.
