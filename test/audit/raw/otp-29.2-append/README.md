# Appending on OTP 29.2 (2026-12-09)

The raw files behind `PERF.md`, "Appending on OTP 29.2". OTP 29.2's
compiler (10.0.9) disables its destructive-update pass (OTP-20589,
CVE-2026-133560), so `<<Acc/binary, ...>>` loops no longer append in
place. Nothing here is built into the runtime.

| file | what it is |
| --- | --- |
| `results.txt` | every count and timing, with the machine and load |
| `measure.erl` | heap words allocated, the most words live after any collection, and the bytes of binaries a call leaves on its process, for `wasm_memory:load_bytes/3` and a 20,000- and 40,000-slot `wasm_snapshot_file:decode/2` |
| `timing.erl` | the same calls timed, the best of seven rounds |
| `quad.patch` | broken on purpose: a run built by prepending, so every step copies it |
| `list.patch` | broken on purpose: the packed table built as a list first |
| `b8.patch`, `b16.patch` | eight and sixteen words per append instead of four |
| `bc.patch` | a run built by a binary comprehension |

Apply a patch to `main` at 302c66d, compile the two modules with the
`erlc` of the OTP under test into a directory of their own, and put it last
on the code path; `results.txt` has the commands.
