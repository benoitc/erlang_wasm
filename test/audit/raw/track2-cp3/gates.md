# Gates for the optional native engine, Checkpoint 3 (2026-12-10)

Written before any timed run. The gates are the ones approved for Stage 1 of
the engine (`execution => native`); this page fixes how each is measured.
A failed gate is reported as failed; it is not moved.

## Builds, host, protocol

- **change**: branch `track2-vm` at the commit that closes Checkpoint 2.
- **base**: `main` at 517cae2, the commit the branch was cut from, for G3-R
  only.
- Each tree is copied to the mini with `git archive` and built there. The
  SQLite runs use a copy of the `wasm_storage` workspace whose
  `_checkouts/wasm` is the change tree.
- **Units** (G3-C's compiled side): `wasm:precompile/2` at `full` on the
  change tree, `memory => native`, from the lists already recorded: QuickJS
  `out/qjs.hot` (223 functions realbench's tier compiles), SQLite
  `out/sqlite-native/sqlite.hot` (382 the bench's tier compiles), CPython
  `sets/entry-mark.hot` (313 functions a fixed-entry request runs,
  `raw/inferred-profiles/cpython-mark/`). Built once, preloaded in every
  compiled run, so no timed run compiles.
- **Host**: the Mac mini (Apple M5 Pro, OTP 29.1.3).
- **Run**: a fresh emulator. It starts only when the 5-minute load average is
  under 4.5 and counts only if it is under 8 at the end; otherwise it is
  redone, at most six times. Each run prints the load at both ends.
- **Pair**: one run of each side, back to back. Six pairs per ordering (twelve
  in all), alternating which side goes first. A ratio is the change side over
  the baseline side as each gate names them; the decision is the median of the
  paired ratios in each ordering, and both orderings must pass.
- **Null first**: for every paired gate, the baseline side against itself, the
  same way. It passes when its median is in [0.95, 1.05] in each ordering;
  a set whose null fails is discarded and run again, three times at most, and
  three failures make that gate inconclusive.

## The arms

| arm | what one run measures |
| --- | --- |
| QuickJS | realbench's script (`var a=0; for (i<30000) ...`), one warm `_start`, then N `_start`s each on a fresh instance in a fresh process; the run's number is the minimum |
| SQLite | `wasm_sqlite`, 10,000 rows, one warm round, then five rounds of 5,000 point selects; the run's number is the lowest round mean, microseconds a select |
| CPython | one live `py_reactor` instance, `_initialize`, `init`, the entry script registered by one `handle`; 20 warm requests, then 50 timed fixed-entry requests (the A2 request, 200 items); the run's number is the median request |

Sides: **engine** is `execution => native`; **interp** is the default
execution on a native memory 0 (`memory_opts => #{0 => #{kind => native}}`),
no unit; **compiled** is `compile => true` on a native memory 0 with the
preloaded unit. Every engine run asserts the engine was entered
(`wasm_mem_nif:vm_start/8` call count) and that the module loaded into it
(no `vm_load` refusal); every compiled run reports `wasm_jit:counts()`.

## Gates

| gate | measure | pass |
| --- | --- | --- |
| G3-R | realbench `qjs` with no opt-in, change over base; the run's number is the minimum of realbench's three `_start`s | at most 1.02 in both orderings |
| G3-L | lowering the whole `py_reactor.wasm` (`wasm_vm_lower:lower/1` and `wasm_mem_nif:vm_load/1`, what the first native call does), three fresh emulators; peak resident size of the emulator from `/usr/bin/time -l` | every run at most 15 s and at most 2 GB |
| G3-I | engine over interp: SQLite and QuickJS (QuickJS N = 3) | at most 0.25, each workload, both orderings |
| G3-C | engine over compiled: SQLite, QuickJS (N = 20), CPython | at most 1.00 on at least two of the three and at most 1.20 on the third, both orderings |
| G3-P | `wasm_vm_SUITE`'s `a_runaway_loop_yields_and_dies_promptly` on a `+S 1:1` peer, run three times | the ticker's p99 gap at most 2 ms in every run |

Nulls: G3-R base/base; G3-I interp/interp for each workload; G3-C
compiled/compiled for each workload.

Reported, no pass mark:

- `gap.erl` kernels (`loop`, `fib`, `sieve`, `rmw`, `mandel`, `fnv`,
  `xorshift`, `indirect`, `brtable`): engine, compiled, interp and Erlang,
  three launches each, interleaved, minimum of each launch. Kernels with a
  memory run the engine on a native memory and the other wasm arms on the
  default one.
- Time to the first fast CPython request: engine (load, instantiate, lower,
  init, first request) against the compiled side's unit build time plus its
  first request.
- What the engine leaves to Erlang in each guest, from `lower/1`.
- The unkernel lookup or `beam.wasm` boot, if either runs natively.

## Stop rule

If G3-R, G3-L or G3-I fails, or G3-C misses on two of the three workloads,
Stage 1 is not merged: the result goes in `ATTEMPTS.md` instead, per "a NIF
is used only where it wins on measurement".

## The runs

The gates above were not changed between the two rounds.

- **Round 1**, at 36f7c48, the commit that closed Checkpoint 2:
  `results-cp3/`. G3-I failed on QuickJS and G3-C on all three workloads,
  so the stop rule applied.
- **Round 2**, at defce712, after the lowering was rewritten and QuickJS's
  SIMD moved into the engine, on the maintainer's decision to try once more
  against the same gates: `results-cp3b/`. Every gate passed.
