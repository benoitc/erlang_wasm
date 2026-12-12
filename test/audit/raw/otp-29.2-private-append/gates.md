# Reads built by a comprehension: gates

Written before any timed run, on 2026-12-12, and not moved after.

## What is measured

The Mac mini, `main` at `2bd255db` (base) against the
`otp292-private-append` branch at `cc4ff213` (change). The branch changes
`wasm_memory:load_bytes/3` (a read of 512 bytes or more built by a binary
comprehension) and `wasm_snapshot_file:packed/4` (table entries appended
four at a time). Both trees are built in the test profile, which defines
`TEST`, so `wasm_memory:image_of/1` is there to make an image memory;
`TEST` changes nothing on the paths measured.

Two arms, each its own pair of builds of both trees:

| arm | build | stands for |
| --- | --- | --- |
| 29.2 | OTP 29.1.3 with `ERL_COMPILER_OPTIONS='[no_ssa_opt_destructive_update]'` | OTP 29.2's code: the pass 29.2 removed is off |
| 29.1 | OTP 29.1.3 as installed | the parity check |

The mini has only OTP 29.1.3. With the option, `erlc -S` gives the code
29.2 gives for these loops (no `private_append` in the base's read and
table loops, the comprehension's kept in the change), and the heap counts
are the ones measured on 29.2 itself on the maintainer's laptop: 653 and
10,253 words for the base's 4 KiB and 64 KiB reads, 101,365 for its decode.
`setup.sh` checks the built beams for this before any run.

One run is one fresh emulator, `escript otp292.escript`, measuring every
number below through the public calls, each the median of 15 timed rounds
after 3 untimed ones; a round is the mean of enough calls to last about
5 ms.

| number | what |
| --- | --- |
| R-S | `load_bytes/3` of 20 bytes at 5, 100 at 3 and 256 at 0, three numbers |
| R-4K | 4 KiB at 0 |
| R-64K | 64 KiB at 0 |
| R-U | 4,097 bytes at 3 |
| R-M | 192 KiB at 960 KiB of a 32-page memory: across its 1 MiB chunk boundary, in three parts joined |
| R-I | 4 KiB of an image page not yet written |
| R-P | 4 KiB of an image page made private by a write |
| D-20 | `wasm_snapshot_file:decode/2` of a 20,000-slot funcref table |

Counts, read once per run after the timed rounds, as the suites count
them: the heap words of the 4 KiB and 64 KiB reads (`call_memory` on
`wasm_memory`), the heap words of the decode (`call_memory` on
`wasm_snapshot_file`), and the `atomics:get` calls of a 4,010-byte read at
27.

## The protocol

`docs/contributing/measuring.md`. A run counts if the 5-minute load average
was under 4.5 when it started and under 8 when it ended; otherwise its pair
is redone, at most six times. Six pairs per ordering, alternating; a pair's
ratio is the change's number over the base's, and a result in an ordering
is the median of its six. Each arm's null, the base against itself, runs
before its gates and passes when every number's median is within
[0.95, 1.05] in each ordering and neither side is bimodal; a null that fails
is run again, at most three times. The 29.2 arm runs first.

## Gates

Each passes when the median of its paired ratios is at or below the limit
in both orderings; R-S passes when each of its three numbers does.

| gate | 29.2 arm | 29.1 arm |
| --- | --- | --- |
| R-S | 1.03 | 1.02 |
| R-4K | 0.80 | 1.02 |
| R-64K | 0.85 | 1.02 |
| R-U | 0.85 | 1.02 |
| R-M | 0.85 | 1.12 |
| R-I | 1.03 | 1.02 |
| R-P | 0.90 | 1.02 |
| D-20 | 0.85 | 1.02 |

Counts, in every change run of the 29.2 arm: the 4 KiB and 64 KiB reads
under 64 heap words each, and the decode under 40,000 (two a slot).

Reported, no gate: every count in both arms, and the `atomics:get` calls
of the 4,010-byte read, which may be up to six more than the 502 words it
covers.
