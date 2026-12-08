# Gates for a narrow native load that states its range, written before measuring (2026-12-08)

On a `native` memory a load of one, two or four bytes answers an integer of
a range the generator knows, but the code it makes tests only `is_integer`,
so the compiler's type pass sees an integer of any size and every operation
on the value keeps BeamAsm's bignum and overflow checks. A screen on 0.21.0
with the range stated at every load (and the cold arm guarded at every
load) gave SQLite's point select 0.944 / 0.967 and cut its unit's machine
code by 12%, but grew the native units 2.7% to 9% at `full` and up to 14%
at `baseline`. `ATTEMPTS.md`, "Types and calls in generated code: the
0.21.0 screen", has the screen.

This change states the range at `full` only, in the guard of the call's
answer, and gives the cold arm one function of the unit per kind of load
whose answer's type the compiler infers once. `baseline` is unchanged.

## Builds, host, protocol

`base` is `main` at bcddb7d, `change` this branch with the ABI number held
at the base's. Units are built with `wasm:precompile/2` from each guest's
hot set (the kernel 347 functions, QuickJS 223, SQLite 382) and preloaded
in every timed run. Host: the Mac mini (Apple M5 Pro, OTP 29.1.3). A run is
a fresh emulator that starts only when the 5-minute load is under 4.5 and
records it at both ends; six pairs with base first and six with change
first, a null set of base against itself first. The decision is the median
of the paired ratios (change over base) in each ordering.

| gate | measure | pass |
| --- | --- | --- |
| A-U (the claim) | SQLite point select on a native memory, minimum of five rounds of 5,000 selects | at most 0.98 in both orderings |
| A-K | the kernel's offline apk lookup on a native memory, mean of the later two lookups | at most 1.03 |
| A-Q | QuickJS realbench compiled on a native memory, minimum of 20 `_start`s | at most 1.03 |
| A-W | every words64 unit of the three hot sets at both qualities, and every native unit at `baseline` | byte for byte the base's |
| A-S | native units at `full`, the three hot sets | at most 1.02 of the base's bytes |
| A-C | `wasm:precompile/2` at `full` on a native memory, the three hot sets, fresh emulator, three pairs per ordering | at most 1.03 |
| A-H | peak resident size of those runs | at most 1.03 |
| A-M (the mechanism) | SQLite's native unit under BeamAsm (`+JDdump`): ARM64 instructions of `is_integer` tests, and all instructions weighted by a counted run's function entries | at most 0.2 and at most 0.92 of the base's |
| A-T | every native access against the interpreter at both qualities, at each width's edges, across the end of memory and past it, and a native unit on an ordinary memory, where every load takes the cold arm; each case seen failing under a deliberate fault first | all agree |

A failed gate is reported as failed. It is not moved.
