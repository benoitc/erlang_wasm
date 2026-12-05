# Guest threads: what a thread process starts with

The measurements behind "A guest thread's process" in `test/audit/PERF.md`.

## What was run

One beam.wasm boot per fresh emulator (`erl +S 8`), through beam_on_beam's
`eval/2` with `io:format("~p~n", [lists:sum(lists:seq(1,10))]), halt().`,
on the M5 Pro Mac mini, OTP 29.1.3, five-minute load 3.3 to 7.8.
beam_on_beam's build and runtime directory were the same for every run.

`boot_pair.erl` records, for one boot:

- `ok`: the output is `55` and the exit code 0;
- `ms`: wall time of the `eval/2` call;
- `max_start_heap`: the largest `heap_size` of a process the boot spawned,
  read when its spawn is traced, so the size it started with;
- `peak_mb`: the largest `erlang:memory(total)`, sampled each second.

`boot_floor.erl` is the same, with the process that runs the guest spawned
with `{min_heap_size, Floor}`.

## The builds

| name | tree |
| --- | --- |
| `base` | `c02915c`, main |
| `a0` | `64d7f24`: core functions name sibling instances by id |
| `a0r` | `c02915c` with the `bind_realloc/3` change alone |
| `a0a` | `e91ac13`: `a0` plus threads taking the caller's heap floor and ceiling |

## Order

- `pair-run.sh`: base/a0, a0/base, base/a0 (`pairs.out`).
- `rot-run.sh`: four rounds of base, a0 and a0r, each order rotated (`rot.out`).
- `floor-run.sh`: base with a0a at floors of 1,000,000 and 4,000,000 words,
  three rounds, order rotated (`floor.out`).

## Gates, set before measuring

1. The largest thread heap at start is at most 2,000,000 words. Passed:
   196,650 against 137,319,567.
2. Every boot gives the right output. Passed, 21 of 21.
3. A boot with `a0` takes at most 1.03 of `base` (median of paired ratios).
   **Failed**: 1.039 on `pairs.out`; `rot.out` shows `a0` at 62.5 to 63.7 s
   against `base` at 56.3 to 60.2 s. The threads lost the heap their copy
   gave them: `a0r`, whose threads start at 12.8 million words, sits between
   the two. With a floor on the caller (`a0a`), the boot takes 21.7 to 26.8 s.
   The maintainer chose to ship `a0` and `a0a` together.

## Again on 0.20.0

After the rebase onto `66f00b8` (0.20.0), the same boot was run again with
the branch's last commit (`boots-0.20-run.sh`, `boots-0.20.out`): main, the
branch with no floor (`boot_floor:run(233)`, the emulator's default) and the
branch with a floor of 4,000,000 words, three rounds, order rotated,
five-minute load 1.2 to 2.6. These are the numbers PERF.md gives.

Gate 3 on this base: paired ratios 1.017, 1.008 and 1.059, median 1.017,
within 1.03. The 0.19.0 runs above stay as they were measured.
