# Gates for compact bodies, written before measuring (2026-12-01)

A module decoded from bytes with more than 256 functions now keeps each body as
the bytes of its expression and a side table of the validator's stack heights,
and lowers a body from those bytes on its first call. The questions: does a
cached module shrink to a few times its code, does loading get faster, do
steady requests stay where they were, and what does a first call cost now.

Builds: `base` is `origin/main` (`82edece`), `null` a second copy of it,
`change` the `compact-bodies` branch; all built with the file NIF, from
`git archive`. Host: the Mac mini, load under 2.5 at the start of each
section. Each run is a fresh emulator. A ratio is median(change) /
median(base) within one ordering, `ab` base first, `ba` change first, five
runs per ordering unless a row says otherwise. Modules: `lua_reactor.wasm`,
`qjs_reactor.wasm`, `python.wasm` and unkernel_beam's kernel.

| gate | measure | pass |
| --- | --- | --- |
| N0 | `modulesize main load` of the kernel, load time, null against base | both orderings in 0.95 to 1.05; otherwise unreadable |
| N1 | `workerbench main steady qjs_reactor latency 200 200000`, compiled median, null against base, three runs per ordering | both orderings in 0.95 to 1.05; otherwise unreadable |
| G1 | the cached module on the change, `persistent_term` growth across `wasm:load/1` plus the off-heap bytes it refers to, for each module | at most 3 times its code section's bytes |
| G2 | the kernel's `persistent_term` growth across `wasm:load/1` on the change | at most 64 MiB |
| G3 | `modulesize main load`, load time, change against base, for each module | at most 0.95 in both orderings |
| G4 | `workerbench main steady qjs_reactor latency 200 200000`, compiled and metered medians, change against base, three runs per ordering | at most 1.03 in both orderings |
| G5 | `workerbench main steady py_reactor latency 40 1000000`, compiled and metered medians, change against base, three runs per ordering | at most 1.03 in both orderings |
| R1 | `modulesize main lower`, each picked function's first-call lowering, change against base | reported, with the change's cost per function and in total |
| R2 | instantiate time from a handle, the instance's functions' size, and putting the instance in `persistent_term` (time and growth) | reported |
| R3 | unkernel_beam: the kernel instance's functions' size, the time to put that instance in `persistent_term`, the boot to the shell prompt, and the most machines one node boots with the default literal area | reported |

G1 as written fails for CPython (3.51 times). The maintainer decided on
2026-12-02, after the measurement, that data segments do not count toward the
goal: they are copied into memory at instantiation and are not code. Without
them CPython holds 2.4 times its code. The gate above is unchanged; the
decision is how its result is read.

**Run again, 2026-12-01, later.** The side table was dropped at the
maintainer's decision: a large module's body is now its bytes alone. The same
gates, unchanged, were run again on the change without it.

## G6: a first call no slower than main (written 2026-12-02, before measuring)

Step 4 now lowers a body kept as bytes through `wasm_decode_code:fold/3`,
which matches the body in one function from start to end and calls back for
each instruction, so reading an instruction no longer allocates a sub-binary
and two tuples. The question: does a function's first call now cost what it
costs on main?

Builds and host as above: `base` is main (`82edece`), `null` a second copy
of it, `change` the new step 4 commit. A ratio is median(change) /
median(base) within one ordering, `ab` base first, `ba` change first.

`modulesize main lower` now reads the instance in each process as a
`persistent_term` literal, and the function by its index, instead of
carrying both in the closure. The closure copied the instance into each
process, and on base, whose instance holds every validated body, that gave
the process a heap large enough never to collect. Every process now starts
at the default heap on both builds.

| gate | measure | pass |
| --- | --- | --- |
| N2 | `modulesize main lower`, the picked functions' times summed, null against base, for each module, five runs per ordering, run before G6 | both orderings in 0.95 to 1.05; a module whose null fails is run again, at most three times, and is inconclusive after that |
| G6 | `modulesize main lower`, every picked function's first-call lowering at the default heap, summed per module, change against base, five runs per ordering | at most 1.0 in both orderings, for each of lua, qjs, python and the kernel |

N0 to G5 and R1 to R3 are run again on the new step 4 commit as they stand.

**Run again, 2026-12-02, later.** G6 failed on the step 4 above, at 1.8 to
2.1 of main (`results-fold.txt`). At the maintainer's decision, step 4 now
lowers each instruction straight from its bytes to its lowered form, without
building the decoded instruction first. N0 to G6 and R1 to R3, unchanged,
were run again on it with `cbrun-direct.py`, a copy of `cbrun-fold.py` that
writes `raw-direct.json`.
