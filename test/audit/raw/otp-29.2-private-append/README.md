# Reads built by a comprehension (2026-12-12)

The raw files behind `PERF.md`, "Reads built by a comprehension". The
gates were written and committed before any timed run.

| file | what it is |
| --- | --- |
| `gates.md` | what is measured, the protocol and every gate |
| `otp292.escript` | one run: every number and count on one line |
| `check.escript` | which functions of the two modules append in place, from the beams on disk |
| `setup.sh` | unpacks and builds the four trees on the mini and checks their beams |
| `drive.sh` | every set in `gates.md`, nulls first, with the load rule; `./drive.sh selftest` is its acceptance check |
| `report.py` | paired ratios, gates and counts from `timed.tsv` |
| `results/timed.tsv`, `report.txt`, `progress.log` | every pair of the gate run, its report and its progress |
| `results/diag.sh`, `diag-timed.tsv`, `diag-report.txt`, `diag-progress.log` | the diagnostic run after R-S missed, not a gate |

The diagnostic run measured, after the gate run and on the same machine, the
same base and change trees again (`D-292-chg`, `D-291-chg`) and a build of
the change with one more line after `-define(LONG_READ, 64).` in
`src/wasm_memory.erl`, `-compile({inline, [{words, 3}]}).`, which takes away
the call short reads gained (`D-292-inl`, `D-291-inl`). `diag.sh` is
`drive.sh` with those four sets in place of the gate sets.
