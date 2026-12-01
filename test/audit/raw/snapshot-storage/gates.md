# Gates for the snapshot storage, written before measuring (2026-12-01)

Builds: `base` is `origin/main`, `null` a second copy of it, `change` the
`snapshot-storage` branch rebased on it. Host: the Mac mini, load under 2 at
the start of each section. Each run is a fresh emulator (`storebench.erl`);
`first_us` is the first worker's `start_link/2`, which reads the image from
storage, and `second_us` the start of a second worker while the first holds
the image in memory.

Each build is primed once per adapter (capture and file). Each gate then runs
six pairs in each ordering, `ab` with base first and `ba` with change first.
A ratio is median(change) / median(base) within one ordering.

| gate | measure | pass |
| --- | --- | --- |
| N0 | `py_reactor` `first_us`, null against base, both with `snapshot_dir` set | both orderings in 0.95 to 1.05; otherwise the run is unreadable |
| G1 | `py_reactor` `first_us`, change with nothing set against base with `snapshot_dir` set | at most 1.03 in both orderings |
| G2 | `qjs_reactor` `first_us`, the same arms | at most 1.03 in both orderings |
| R1 | the CPython library digest: an artifact load over the shipped library against one over an empty library, median of nine, on each build | reported |
| R2 | `second_us` for both adapters, from the G1 and G2 runs | reported |
