# Parallel sharded precompile: gates

Written on 2026-12-13, before any timed run, and not moved after.

## What is measured

The Mac mini. The base is `main` at `35c78f14` (0.24.0 and a changelog
edit: one unit always); the change is the `parallel-sharded-compile` branch
at `0022524a`. Both trees are built the same way, and every run is a fresh
emulator. Fixtures are the pinned CPython reactor, QuickJS and SQLite
builds; SQLite runs through the `wasm_storage` workspace with each tree as
its `wasm` checkout.

The three workloads and their function sets, as `PERF.md` records them:

| workload | set | functions |
| --- | --- | ---: |
| CPython reactor | `handle()`, since a mark after the capture (`raw/inferred-profiles/cpython-mark/sets/handle-mark.hot`) | 1,000 |
| QuickJS | realbench's hot set | 223 |
| SQLite | the point-select request set (`raw/inferred-profiles/step2b/req.hot`) | 116 |

The change splits each by its IR words, 100,000 a unit, at most one unit
for each scheduler and at most eight. The run records how many units each
became and the IR words of each unit.

## The protocol

`docs/contributing/measuring.md`. A run counts if the 5-minute load average
was under 4.5 when it started and under 8 when it ended; otherwise its pair
is redone, at most six times. A pair's ratio is the change's number over the
base's, and a result in an ordering is the median of its pairs.

- P1-BT and P1-RSS are slow builds, minutes each, and run as `PERF.md`'s
  B-T and C2b did: two pairs per ordering, four in all, and no null.
- P1-W and P1-R run six pairs per ordering, twelve in all, after a null of
  the base against itself that passes when its median is within
  [0.95, 1.05] in each ordering and neither side is bimodal; a null that
  fails is run again, at most three times.

## Gates

| gate | measure | sides | pass |
| --- | --- | --- | --- |
| P1-BT | wall time of `wasm:precompile/2` | change (auto) over base | at most CPython 0.40, QuickJS 0.40, SQLite 0.50, both orderings |
| P1-RSS | peak resident size of the emulator during CPython's `precompile/2`, in GB | change over base, the P1-BT runs | at most 1.15, both orderings |
| P1-W | warm request time with the preloaded unit: SQLite select, QuickJS `_start`, CPython `handle()` | change auto over change forced to one unit | at most 1.03 each, both orderings |
| P1-A | heap words allocated by a call-heavy run, four units over one | change | at most 1.02, every run |
| P1-R | `bench/paths/realbench.erl qjs`, default options | change over base | at most 1.02, both orderings |

P1-A is a count and needs no null. P1-W's two sides are the same tree, so
its null is the one-unit arm against itself.

Reported, no gate: units per workload, IR words per unit, unit file sizes,
and the exact peak resident sizes.

## A risk stated before the runs

P1-R at 1.02 sits inside what a null may vary by (up to 1.05). The null is
reported beside it.
