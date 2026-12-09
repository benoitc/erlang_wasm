# Gates for a CPython reactor unit built since a mark (2026-12-09)

Written before any timed run. Checkpoint A1 counted, with the tier off and
three requests of each shape, what `py_reactor.wasm` runs
(`counts.txt`): since load 2,301 functions in `handle()` mode and 2,305
with a fixed entry; since a mark taken after the capture 1,000 and 313.
This measures what a unit built from the since-mark list costs and saves
against one built from the since-load list.

## Builds, host, protocol

- Code: `main` at 58c9548, one tree for every run; only the unit differs.
- Units: `wasm:precompile/2` at `full`, from a handle `wasm:load_file/1`
  gave, with `functions` set to one of the four lists in `sets/`. No
  `compile_whole`.
- Host: the Mac mini (Apple M5 Pro, OTP 29.1.3).
- A run is a fresh emulator. It starts only when the 5-minute load average
  is under 4.5 and counts only if it is under 8 when it ends; a pair with a
  run that fails this, or that fails, is redone, at most six times.
- Timed run: preload the unit (`wasm:preload/1`, held by the run's process),
  start a `wasm_python` worker with `compile => true`, `fuel => infinity`,
  `max_heap_words => 33,554,432`, `capture_min_heap_words => 2,000,000`;
  20 warm-up requests, then a mark and `wasm_jit:counts()`, then 50 timed
  requests, then `counts()` again and `executed_functions(H, #{since =>
  Mark})`. The run's number is the median of the 50 request times
  (`wasm_script_worker:run/2`, wall clock).
- A pair is one run of each side, one after the other. Ratios are the
  since-mark unit over the since-load unit (for a null, the second run over
  the first). The decision is the median of the paired ratios in each
  ordering.

## Gates

| gate | measure | pass |
| --- | --- | --- |
| B-T handle | precompile time, since-mark list over since-load list, `handle()` mode; one build per ordering | reported; the docs claim the saving only if at most 0.60 |
| B-T entry | the same, fixed-entry lists | reported; claimed only if at most 0.30 |
| B-S, B-H | unit bytes, and peak resident size of the build's emulator, both modes | reported |
| W-N handle | realistic `handle()` request, since-load unit against itself, 3 pairs per ordering | 0.98 to 1.02 in both orderings |
| W-N entry | realistic entry request, the same | 0.98 to 1.02 in both orderings |
| W-H | realistic `handle()` request, since-mark unit over since-load unit, 3 pairs per ordering | at most 1.02 in both orderings |
| W-E | realistic entry request, the same, entry lists | at most 1.02 in both orderings |
| W-X | a held-out `handle()` request (`re` and string formatting, not in the mark run), the same | reported |
| C-1 | on every timed run, `counts()` over the 50 timed requests | `entered` at least 50, `compiled`, `refused`, `failed` and `crashed` 0; a run that misses it is reported, not redone |
| C-2 | functions recorded during the timed requests (they ran interpreted) | reported for W-H, W-E and W-X |

## Stop rule

If the first since-load build takes more than 30 minutes, or its peak
resident size goes past 16 GB, the driver stops before any other build and
the result is reported.

A failed gate is reported as failed. It is not moved.
