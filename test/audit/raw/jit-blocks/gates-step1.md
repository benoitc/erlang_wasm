# Gates for step 1, written before measuring (2026-12-01)

Step 1 makes both crossings into another instance (`wasm_exec:foreign_call/5`
from the interpreter, `wasm_exec:indirect_out/9` from generated code) go
through `wasm_exec:cross/6`, which enters the callee's compiled code when it
has some. `run/3`, `branch/3` and `do_call/4` are unchanged. The questions:
does the interpreter get slower, and does a crossing into a callee that does
not compile pay for the new check?

Builds: `base` is `origin/main` (`82edece`), `null` a second copy of it,
`change` the `jit-blocks` branch at step 1; all built with the file NIF, from
`git archive`. Host: the Mac mini, load under 2.5 at the start of each
section. Each run is a fresh emulator. A ratio is median(change) /
median(base) within one ordering, `ab` base first, `ba` change first.

| gate | measure | pass |
| --- | --- | --- |
| N0 | `realbench main qjs off`, null against base, the median of its rounds, five runs per ordering | both orderings in 0.95 to 1.05; otherwise unreadable |
| G1 | `realbench main qjs off`, change against base, five runs per ordering | at most 1.03 in both orderings |
| G2a | `crossbench main interp 100000`, neither instance compiles, change against base, five runs per ordering | at most 1.03 in both orderings |
| G2b | `crossbench main compiled 100000`, A compiled and B not, change against base, five runs per ordering | at most 1.03 in both orderings |
| R1 | `crossbench main both 100000` against `compiled` on the change build | reported |
