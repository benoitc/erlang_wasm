# Gates for handing a loop's outside values in one tuple, written before measuring (2026-12-02)

A continuation inside a loop took, one argument each, every value it reads
from outside the loop, and each call into it passed them all again. Values
that never change while the loop runs now go into one tuple, built where the
loop is entered, and the loop's continuations take the tuple and read each
value with `element/2` where it is used. Values that change on each iteration
are still passed one by one: a per-iteration tuple was tried
(`test/audit/raw/sqlite-profile/`, P2 and variants B and C) and made SQLite
slower.

The screen that chose this change (variant A, three pairs per ordering on the
mini, `test/audit/raw/sqlite-profile/`): QuickJS 0.912 / 0.893, SQLite
0.995 / 1.007.

Builds: `base` is `main` (`45e7f21`), `null` a second copy of it, `change`
the `loop-env` branch; all from `git archive`, built with the file NIF, the
same harness for both. Host: the Mac mini, with the load under 2.5 at the
start of each run. Each run is a fresh emulator. A pair is one run of each
side; ordering alternates by pair. A ratio is the median of paired
change/base within one ordering.

| gate | measure | pass |
| --- | --- | --- |
| N0 | QuickJS `realbench main qjs on`, compiled, null against base, five pairs per ordering | both orderings in 0.95 to 1.05; otherwise unreadable |
| G1 (the claim) | the same, change against base | at most 0.95 in both orderings |
| G2 (regression) | the SQLite point select of `sqlitebench time`, lowest round mean, six pairs per ordering | at most 1.03 in both orderings |
| G3 (regression) | the SQLite hot set's compile, the warm-up's reported milliseconds, paired over G2's runs | at most 1.10 in both orderings |
| G4 (regression) | `blockcompile main fixture baseline run`, the compiled fixture's `f`, five pairs per ordering | at most 1.03 in both orderings |
| R1 | continuation arguments passed per SQLite query, change against base (`sqlitebench calls`) | reported |
