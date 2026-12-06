# Gates for a continuation that takes only live locals, written before measuring (2026-12-05)

A continuation took every local its block, loop or `if` writes. A local that
is written again before it is read from where the continuation starts is
dead there, and the continuation now leaves it out: `carries/1` in
`wasm_core` gives each construct the written locals that are live at its
continuation, and a loop two lists, one for its head and one for what follows
it. The call depth, which no instruction changes, is closed over and not
passed.

What chose this change: unkernel_beam's kernel, whose instruction loop
(`kw_run`, 80 locals) passed 75 to 80 values at every join. 54.3% of its
340,729 BEAM instructions were moves, 43.5% to or from the stack, and a
backward liveness pass over its IR counted a median of 28 locals live after
a memory access, 16 at the head of its main loop
(unkernel_beam, `bench/apk-search/README.md`).

Builds: `base` is `main` (`c02915c`, 0.19.0), `null` a second copy of it,
`change` the `perf/live-continuation-locals` branch; all from `git archive`,
the same harness for both. Host: the Mac mini (Apple M5 Pro, OTP 29.1.3).
Each run is a fresh emulator and waits for the 5-minute load to be under
4.5 (N0 ran first, under 2.5); the range is stated with the result. A ratio
is the median of paired change/base within one ordering.

G1 and G2 share their runs with the gates of the change stacked on this one
(`../i64-small/gates.md`): a sweep runs `main`, this branch and that one,
forwards on odd sweeps and backwards on even ones, so each neighbouring pair
is run in both orders (`sweeps/rbsweep.sh`, `sqlsweep.sh`, `sweep.py`).

`sqlitebench time` compiles SQLite's hot set at every launch, about four
minutes of a five-minute run. For G2 each arm runs with a `code_cache_dir`
of its own, filled by one sweep before the timed ones, so a launch loads the
code it compiled and the runs measure the query. G3 is measured apart, on
launches with no cache, on a second host (a MacBook Pro, Apple M2, OTP 29)
so that the Mac mini keeps to the timed runs.

| gate | measure | pass |
| --- | --- | --- |
| N0 | QuickJS `realbench main qjs on`, compiled, null against base, five pairs per ordering | both orderings in 0.95 to 1.05; otherwise unreadable |
| G1 (regression) | the same, change against base, ten sweeps, five per ordering | at most 1.03 in both orderings |
| G2 (regression) | the SQLite point select of `sqlitebench time`, lowest round mean of six, twelve sweeps, six per ordering | at most 1.03 in both orderings |
| G3 (regression) | the SQLite hot set's compile, the warm-up's reported milliseconds, four sweeps with no cache on the second host, two per ordering | at most 1.10 in both orderings |
| G4 (regression) | `blockcompile main fixture baseline run`, the compiled fixture's `f`, ten sweeps, five per ordering | at most 1.03 in both orderings |
| G5 (regression) | bytes of the kernel's 329-function unit file | not larger |
| U1 (the claim) | unkernel_beam `bench/apk-search/run.escript`, guest JIT off, the later lookups of a run, three interleaved pairs, one worker stage per side | at least 15% faster |
| R1 | continuation arities and the share of moves in the BEAM assembly of `kw_run`, change against base | reported |

U1 was set in unkernel_beam's plan before any run of the change.
