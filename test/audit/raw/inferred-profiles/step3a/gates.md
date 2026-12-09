# Step 3a gates (written 2026-12-09 before any run)

Question: with a mark on a module's record of what ran, does a profiling
run record exactly the functions requests enter after setup, for a guest
that keeps one instance and for one that takes a fresh instance per
request, at no measurable cost to a call?

Change (scratch copy of main at cecc247, no PR): the module's ran table
gets one more slot, the mark, starting at 1; `ran/2` writes the current
mark into a function's slot when the slot holds less; `wasm_jit:mark/1`
adds one to the mark and returns it; `executed_functions/2` with
`#{since => Mark}` gives the slots at Mark or above. `#inst{}` holds the
table (`undefined` for a module of 256 functions or fewer). At an
outermost call with the tier off and a table, the calling process reads
the mark; when it moved since this process last looked, the process sets
aside the bodies it holds for the instance, so its next call of each takes
it again (from what it set aside, never lowering again and never queueing
it for publishing) and records it. wasm_exec is not touched.

- S3a (decides, exact): wasm_sqlite, tier off, open, create, fill 10,000
  rows, 5,000 point selects; mark; 5,000 point selects. The set since the
  mark equals Step 2b's 116 functions (`raw/inferred-profiles/step2b/
  req.hot`), nothing more and nothing less.
- P3a (decides): in that run, the shared-body generations and the bytes
  this process queued for publishing do not grow between the mark and the
  end of the selects.
- F3a (reported): a module with a fresh instance per request (CPython
  reactor if its fixture runs here, else QuickJS's _start in a fresh
  instance each time): functions since load, functions since a mark taken
  after the first request.
- K3a (decides): the 193-ns-class trivial call (`callk.erl`, a module of
  one function), change over base, three pairs per ordering after a null
  set: null within 0.99 to 1.01, change at most 1.01 in both orderings.
- Q3a (decides): an interpreted SQLite point select (tier off, so the
  check runs on every call), change over base, three pairs per ordering
  after a null set: null within 0.98 to 1.02, change at most 1.02.

Timed gates on the Mac mini, each run in a fresh emulator, 5-minute load
below 4.5 at both ends. Any failure: stop and report. Pass: propose the
PR.

## K3a rerun (written 2026-12-09, before running)

The first K3a null was 0.935/1.091: per-launch callk times are bimodal
(about 165 vs 180 ns), so three pairs cannot resolve 1%. Rerun:

- callk takes the fastest of 20 rounds of 200,000 calls per launch
  (`callk20.erl`), never a minimum across launches.
- 15 pairs per ordering, base vs base (null) first, then base vs change,
  interleaved, fresh emulator per run, 5-minute load below 4.5.
- Statistic: median over pairs of the per-pair ratio, per ordering.
- K3a passes: null within 0.99 to 1.01 in both orderings, and change over
  base at most 1.01 in both orderings.
- If the null fails again, K3a is recorded as below the instrument's
  resolution, and the decision rests on the code reading (one record field
  compared with undefined on the call path of a small module).

## On the PR tree (written 2026-12-09, before running)

The PR code keeps the process's key list at a mark, returns a set-aside
body from a split `body_of/2`, and keeps a published literal aside when the
body is set aside. Rerun on that tree (`pr`, `ws-pr` on the mini): S3a and
P3a as above; Q3a as above (null first, three pairs per ordering, base vs
pr, null within 0.98 to 1.02, pr at most 1.02). K3a is not rerun: the
check in `invoke_at/6` is the one measured.
