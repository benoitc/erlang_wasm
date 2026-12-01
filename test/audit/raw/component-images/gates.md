# Gates for component image files, written before measuring (2026-12-01)

Step 1 changed the core image decoder: its frame and body are now pieces it
shares with the component image file, and it reads names through a table
argument. The question is whether reading a core image got slower.

Builds: `base` is `origin/main` (`2574bbf`), `null` a second copy of it,
`change` the `component-image-files` branch. Host: the Mac mini, load under 2.5
at the start of each section. Each run is a fresh emulator (`loadbench.erl`):
it loads the module, then reads the same image file nine times with
`wasm:load_snapshot/2`, releasing each, and its value is the median of the
nine. Six runs in each ordering, `ab` base first, `ba` change first. A ratio is
median(change) / median(base) within one ordering.

| gate | measure | pass |
| --- | --- | --- |
| N0 | the CPython image (2.7 MB), null against base | both orderings in 0.95 to 1.05; otherwise unreadable |
| G1 | the CPython image, change against base | at most 1.03 in both orderings |
| G2 | the QuickJS image (102 KB), change against base | at most 1.03 in both orderings |
| R1 | a component worker's first start in a fresh emulator on the change build, `realupper` and `forwardref`: captured with no storage, against read from a storage an earlier run filed | reported |
