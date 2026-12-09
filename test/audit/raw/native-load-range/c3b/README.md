# A narrow native load's range by `erlang:is_integer/3` (2026-12-09)

The raw files behind `ATTEMPTS.md`, "A narrow native load's range by
`erlang:is_integer/3`". Nothing here is built into the runtime. Base is
`main` at 302c66d; every measured number comes from the Mac mini (Apple M5
Pro, OTP 29.1.3), at a 5-minute load of 1.3 to 1.8.

| file | what it is |
| --- | --- |
| `helper-variant.patch` | the first design: the fast arm's guard is `is_integer(R, Lo, Hi)`, the cold arm a function of the unit per kind of load (PR A's mask design with the guard changed), with its tests |
| `inline-variant.patch` | the second: the same guard, and the cold arm `wasm_exec:load_at/5` inline with its range stated by a mask (unsigned) or the same guard (signed), no local call |
| `drive.sh`, `ubuild.escript` | the paired compile-time and peak-RSS driver: a fresh emulator per build, start at a load under 4.5, end under 8, a pair redone when either fails |
| `runs.tsv`, `report.py`, `pairs.txt` | every pair of the null and the helper variant, SQLite (382 functions) and QuickJS (223), native, `full`; ratios and medians |
| `passes.txt`, `ptime.escript` | each compiler pass's time on the captured SQLite Core, base against the helper variant, sorted by the difference |
| `lint.txt`, `lint.escript`, `lintprof.escript` | `core_lint_module` on both Cores, and where its time goes |
| `tycount.escript`, `inline-variant.txt` | operands typed with a narrow integer range, and the inline variant's unit sizes, typed operands and lint time; the last line is the inline variant with signed loads left as they are (one guard of `native_load/6` narrowed to `u32` and `i64_u`) |
