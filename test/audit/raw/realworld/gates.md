# Real-world programs, and a CPython worker shipped ready: gates

Proposed on 2026-12-14, before any timed run. Once approved they are not
moved.

## What is measured

The Mac mini, OTP 29.1.3, `main` at the commit the run names, every run a
fresh emulator.

**The real-world programs** (`bench/paths/realworld.erl`, built by
`scripts/build-realworld-fixtures.sh`): pulldown-cmark rendering a 20 KiB
Markdown document, jaq running a filter over a 100 KiB JSON document, BLAKE3
of 1 MiB scalar and with SIMD, and the Rust plugin normalising a record. Each
on three engines: interpreted, compiled on the default memory, compiled on a
`native` memory, the compiled ones from a unit built ahead of time from the
functions one run executed. For each:

| measure | what |
| --- | --- |
| build | wall time of `wasm:precompile/2`, and the unit file's bytes |
| cold | from loading the module to the first answer, the unit preloaded |
| warm | the median of 20 runs after 5, each a fresh instance |
| memory | what one more live instance adds to the node's memory, the median over 20 held at once |

**A CPython worker shipped ready**: a release carries the unit of what
requests run since a mark (`raw/inferred-profiles/cpython-mark/sets/
handle-mark.hot`) and the image a worker captured, in a directory it names
as `snapshot_dir`. A run starts a fresh emulator, preloads the unit, starts a
`wasm_python` worker that finds the image, and sends one `handle()` request.

## The protocol

`docs/contributing/measuring.md`'s load rule: a run counts if the 5-minute
load average was under 4.5 when it started and under 8 when it ended,
otherwise it is redone, at most six times. The real-world figures are
reported, each the median of six runs, with no gate. P4-C is six runs, as
B-T was: no base to pair with, so no null.

## Gates

| gate | measure | pass |
| --- | --- | --- |
| P4-C | CPython, from a fresh emulator to the first answer, with the shipped unit and image | at most 1.5 s, the median of six runs |

Reported beside P4-C: the restore of one request (0.23 ms in `PERF.md`'s
G-R) and the memory a live request's instance holds of its own (2 pages
charged, nothing until it writes); against the 31.5 s from loading the
module to the first answer when no image is filed.
