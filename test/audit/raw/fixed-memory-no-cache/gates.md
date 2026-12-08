# Gates for compiled code that reaches a fixed memory without the cache, written before measuring (2026-12-08)

Compiled code reaches memory 0 of the default kind through a translation
cache of six values: two entries, each a block of memory, the array it is in
and where the block starts. Every continuation carries the six. A memory
whose layout cannot change, because its type fixes its size or because the
module keeps it to itself, never grows it and it starts within one chunk,
is one array for its whole life, so the cache only adds work: the six
values on every jump, a tag compare on every access, and a miss on the
first access of every call. The change binds the array and how far it
reaches once on a function's entry and tests each access against that.

A prototype on `main` (530f9b8) screened at `gap` sieve 0.808 / 0.796, rmw
1.002 / 0.984 (three pairs an ordering, nulls passed), and built the
QuickJS, SQLite and kernel units byte for byte as `main` does.

## Builds, host, protocol

`base` is `main` at 530f9b8, `change` this branch with the ABI number held
at the base's for the byte comparisons and the timed runs. Host: the Mac
mini (Apple M5 Pro, OTP 29.1.3). A run is a fresh emulator that starts only
when the 5-minute load is under 4.5 and records it at both ends; six pairs
with base first and six with change first, a null set of base against
itself first. The decision is the median of the paired ratios (change over
base) in each ordering.

| gate | measure | pass |
| --- | --- | --- |
| F-U (the claim) | `gap` sieve, compiled (`bench/paths/gap.erl`, minimum of five calls in a launch) | at most 0.95 in both orderings |
| F-R | `gap` rmw, the same | at most 1.03 |
| F-P | pdp11_beam's W1 (boot, `ls /`, halt) from its unit: a memory whose type fixes its size | at most 1.03 |
| F-W | the QuickJS, SQLite, kernel and CPython units at both qualities | byte for byte the base's |
| F-S | units the change reaches (`gap` sieve and rmw, pdp11_beam) | at most 1.02 of the base's bytes |
| F-C | `wasm:precompile/2` of pdp11_beam's unit, fresh emulator, three pairs per ordering | at most 1.03 |
| F-H | peak resident size of those runs | at most 1.03 |
| F-T | every access against the interpreter at both qualities: each width at the last bytes of memory, out of bounds and straddling a word; a restored memory with an image; a private memory that grows past one chunk; each case seen failing under a deliberate fault first (a limit one word too large) | all agree |
| required | compile, lint, xref, dialyzer, full ct with upstream suites linked | green |

A failed gate is reported as failed. It is not moved.
