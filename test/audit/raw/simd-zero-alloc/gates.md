# Bitmask and all_true without a list: gates

Proposed on 2026-12-13, before any timed run. Once approved they are not
moved.

## What is measured

The Mac mini, OTP 29.1.3. The base is `main` at `217a5f28`; the change is
the `simd-zero-alloc` branch at `1a5023e1`. Every run is a fresh emulator.

- **Scan.** 4,096 vectors of 16 random bytes, 64 KiB, each passed to
  `wasm_simd:unary/2` as `i8x16_bitmask` and as `i8x16_all_true`. A run
  times 20 untimed scans and 50 timed ones and reports their median in
  microseconds, then the heap words one scan allocates, from its collection
  trace (`bench/paths/allocwords.erl`).
- **QuickJS.** `bench/paths/realbench.erl qjs`, three runs a launch, their
  minimum, with the tier off (interpreted) and on (compiled).

## The protocol

`docs/contributing/measuring.md`. A run counts if the 5-minute load average
was under 4.5 when it started and under 8 when it ended; otherwise its pair
is redone, at most six times. Six pairs per ordering, alternating; a pair's
ratio is the change's number over the base's, and a result in an ordering is
the median of its six. Each measure's null, the base against itself, runs
first and passes when its median is within [0.95, 1.05] in each ordering and
neither side is bimodal; a null that fails is run again, at most three times.
The scan's heap words are a count and need no null.

## Gates

| gate | measure | pass |
| --- | --- | --- |
| P3-A | the scan's heap words | at most 0.40, every pair |
| P3-A | the scan's time | at most 0.70, both orderings |
| P3-R | realbench `qjs`, interpreted and compiled | at most 1.02 each, both orderings |

## What a probe already showed

Three runs a side on the mini, not under this protocol: one scan took about
1,122 us on the base and 52 us on the change, and allocated 571,096 words
against 40,960 (`wasm_simd_SUITE`, which bounds it at 8 words a call). The
other unary operations now pass one more test of the operation before the
match they share, which realbench is there to price.
