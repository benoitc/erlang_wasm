# Writing a large single buffer without a copy: gates

Proposed on 2026-12-13, before any timed run. Once approved they are not
moved.

## What is measured

The Mac mini, OTP 29.1.3. The base is `main` at `ec3ccc0f`, which copies
every single-buffer write; the change is the `p1-compact-exact-reads` branch
at `6d3156a6`, which copies only a read with more than 64 bytes past its end.
Every run is a fresh emulator.

One run times a guest that calls preview 1 `fd_write` 1,000 times with one
buffer, rewinding the file before each round, as `raw/wasi-fs-io/`'s W1 does:
three untimed rounds, then the median of ten, in nanoseconds a call. On the
native file backend, for each of:

| measure | buffer | memory |
| --- | --- | --- |
| W4-D | 4 KiB | default (`words64`) |
| W4-N | 4 KiB | `native` |
| W64-D | 64 KiB | default |
| W64-N | 64 KiB | `native` |

## The protocol

`docs/contributing/measuring.md`. A run counts if the 5-minute load average
was under 4.5 when it started and under 8 when it ended; otherwise its pair
is redone, at most six times. Six pairs per ordering, alternating; a pair's
ratio is the change's number over the base's, and a result in an ordering is
the median of its six. Each measure's null, the base against itself, runs
first and passes when its median is within [0.95, 1.05] in each ordering and
neither side is bimodal; a null that fails is run again, at most three times.

## Gates

| gate | measure | pass |
| --- | --- | --- |
| P2-W64 | W64-N | at most 0.95, both orderings |
| P2-W64-D | W64-D | at most 1.00, both orderings |
| P2-W4 | W4-D and W4-N | at most 1.03 each, both orderings |

## Why these differ from the plan

The plan had P2-W64 at 0.95 on both memories and P2-W4 at 1.00. A probe on
the mini (three runs, not under this protocol) timed the write path alone,
as it is against copied first:

| | as it is | copied |
| --- | ---: | ---: |
| 64 KiB, native memory | 4.57 us | 5.73 us |
| 64 KiB, default memory | 65.1 us | 66.4 us |
| 4 KiB, default memory | 6.15 us | 6.27 us |

On the default memory the read of 64 KiB is about 60 us of the 65, so the
copy is 2% and cannot reach 0.95; the gate there says only that skipping it
costs nothing. And P2-W4 is a no-slowdown gate, which `measuring.md` sets at
1.03; the 3 us a writable read used to cost would be a third or more of a
4 KiB write, far past it.
