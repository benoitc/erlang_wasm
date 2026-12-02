# Gates for step 4, written before measuring (2026-12-02)

Step 4 gives small modules slots of their own and keeps them. The pool grows
from 16 names to 256: sixteen general slots take any unit, and 240 take only
a module compiled whole whose lowered code is at most 40,000 words. A claim
takes a free slot before one whose code nobody runs. An instance that finds
another module's code in its slot forgets it and can compile again. Finding a
key's slot is two `ets:lookup`s where it was a walk over the rows, and at most
sixteen compilers still run at once. Outermost calls and crossings change only
where a slot turns out stale, so the gates check that the compiled paths cost
nothing, and the workloads say what the change is for.

Builds: `base` is `main` with the merged steps 1 to 3 (`8c6aeca`), `null` a
second copy of it, `change` the `jit-slots` branch; all from `git archive`,
built with the file NIF. Host: the Mac mini, load under 2.5 at the start of
each section. Each run is a fresh emulator. A ratio is median(change) /
median(base) within one ordering, `ab` base first, `ba` change first, five
runs per ordering.

| gate | measure | pass |
| --- | --- | --- |
| N0 | QuickJS `realbench main qjs on`, compiled, null against base | both orderings in 0.95 to 1.05; otherwise unreadable |
| G1 | the same, change against base | at most 1.03 in both orderings |
| G2 | `crossbench main both 100000`: a compiled caller calling a compiled callee through a table | at most 1.03 in both orderings |
| G3 | `crossbench main compiled 100000`: a compiled caller, an interpreted callee | at most 1.03 in both orderings |
| R1 | unkernel_beam's three workloads with and without the JIT, one fresh node each, on base and on change | reported, with the node's code memory at the end |
| R2 | on change, a counting run of each workload: crossings, those that found a slot, those that entered compiled code | reported |
