# Gates for the core image shape check, written before measuring (2026-12-01)

Reading a core image now checks that its globals and tables are as many as
the module defines and each table within its limits, as reading a part of a
component image already did. The question is whether reading a core image
got slower.

Builds: `base` is `origin/main` (`e0ed91a`, 0.17.0), `null` a second copy of
it, `change` the `core-image-shape` branch; all built with the file NIF.
Host: the Mac mini, load under 2.5 at the start of each section. Each run is
a fresh emulator (`loadbench.erl`, #203's, unchanged): it loads the module,
then reads the same image file nine times with `wasm:load_snapshot/2`,
releasing each, and its value is the median of the nine. Six runs in each
ordering, `ab` base first, `ba` change first. A ratio is median(change) /
median(base) within one ordering. The images are #203's.

| gate | measure | pass |
| --- | --- | --- |
| N0 | the CPython image (2.7 MB), null against base | both orderings in 0.95 to 1.05; otherwise unreadable |
| G1 | the CPython image, change against base | at most 1.03 in both orderings |
| G2 | the QuickJS image (102 KB), change against base | at most 1.03 in both orderings |
