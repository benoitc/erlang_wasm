# Gates for lifting continuations in the generator, written before measuring (2026-12-02)

The OTP compiler lifted each continuation out of its function and named it
after the function, the continuation's arity and a counter. Each name is an
atom, and the guest's code decides them all. The generator now makes each
continuation a function of the module before the compiler runs, named by a
frame name and an arity. That adds a pass over each function's Core (numbering
continuations, collecting their free variables) and takes the compiler's own
lifting away. Generated code should be the same code under other names.

Builds: `base` is the `jit-blocks` branch before the change (`ffa1351`),
`null` a second copy of it, and `change` the branch with it. All are built
from `git archive` with the file NIF, with one `blockcompile.beam` built from
the change for every arm. The host is the Mac mini, with the load under 2.5 at
the start of each section. Each run is a fresh emulator. A ratio is
median(change) / median(base) within one ordering: `ab` runs base first, `ba`
runs change first.

| gate | measure | pass |
| --- | --- | --- |
| N0 | `blockcompile` fixture compile, `total_us`, null against base, five runs per ordering | both orderings in 0.95 to 1.05; otherwise unreadable |
| G1 | the same, change against base | at most 1.03 in both orderings |
| G2 | `blockcompile` fixture `run`, the compiled fixture's `f` called in a loop, change against base | at most 1.03 in both orderings |
| G3 | QuickJS `realbench main qjs on`, the median of its rounds, change against base | at most 1.03 in both orderings |
| G4 | `atomgrowth.erl`: the 174 blocks of step 0's capture, compiled one after another in one node after one compile that loads the compiler, on the change | the node's atom count grows by at most 10 |
| R1 | every captured block compiled once on each build: the summed compile time and how many compile | reported |
| R2 | G4's measure on base | reported |
