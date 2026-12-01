# Gates for step 3, written before measuring (2026-12-01)

Step 3 cuts what compiling generated code costs. A continuation, which is how
the generator turns a `block`, `loop` or `if` into Core Erlang, took every
local of the function; it now takes only the locals its construct writes and
closes over the rest. The locals a function may have are bounded by those it
references rather than those it declares. An `i64.shr_u` by a constant from 1
to 63 is no longer wrapped, since its result cannot leave the range. Generated
code changes shape, so the unit ABI moves from 22 to 23.

Builds: `base` is the `jit-blocks` branch before step 3, `null` a second copy
of it, `change` the branch with step 3; all from `git archive`, built with the
file NIF. Host: the Mac mini, load under 2.5 at the start of each section.
Each run is a fresh emulator. A ratio is median(change) / median(base) within
one ordering, `ab` base first, `ba` change first.

| gate | measure | pass |
| --- | --- | --- |
| N0 | `blockcompile main fixture baseline untraced`, `total_us`, null against base, five runs per ordering | both orderings in 0.95 to 1.05; otherwise unreadable |
| G1 | the same, change against base, five runs per ordering | at most 0.5 in both orderings |
| G2 | `blockcompile main fixture baseline run`, the compiled fixture's `f` called in a loop, change against base, five runs per ordering | at most 1.03 in both orderings |
| G3 | QuickJS `realbench main qjs on`, compiled, the median of its rounds, change against base, five runs per ordering | at most 1.03 in both orderings |
| R1 | every block kwemu made in step 0's capture, compiled once each on base and on change: the summed compile time, and how many compile | reported |
| R2 | the three unkernel workloads with and without the JIT, on change | reported |
