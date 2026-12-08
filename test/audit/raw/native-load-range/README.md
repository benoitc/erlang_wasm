# A narrow native load that states its range (2026-12-08)

The raw files behind `ATTEMPTS.md`, "Types and calls in generated code: the
0.21.0 screen" and "A narrow native load that states its range". Nothing
here is built into the runtime.

| file | what it is |
| --- | --- |
| `gates.md` | the gates of the change, written before it was measured |
| `results.txt` | every pair of every timed set, every compile run, the unit sizes and the ARM64 counts, for both designs |
| `mask-variant.patch` | the mask design against `main` at bcddb7d, with its tests and an ABI number |
| `screen/counts.txt` | what each candidate's sites run, from a marked copy of the generator, per workload and kind of memory |
| `screen/units.txt`, `screen/arm64.txt` | unit sizes and compile times, and ARM64 instruction counts, of the screen's builds |
| `screen/screen.txt` | the screen's timed pairs, all of family A built together |
| `screen/tools/` | the measurement copies of the generator (`mark_patch.py`, `proto_patch.py`) and the scripts that drove and read the runs |
