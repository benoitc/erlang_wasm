# WASI filesystem I/O: gates

Written before any timed run, on 2026-12-12, and not moved after.

## What is measured

The Mac mini, `main` at `15dad4fc` (base) against the `wasi-fs-io` branch at
`bafaea54` (change). Both trees are built in the test profile, which defines
`TEST` for this application and nothing else, so the 0.3
filesystem module exports `read_via_stream/2` and `read_directory/1` to the
harness; the base gets the same export block, three lines, and nothing else
differs from `main`. `TEST` changes nothing on the paths measured.

One run is one fresh emulator, `escript wfs.escript FAMILY DIR`, measuring a
family of numbers, each the median of its timed rounds after untimed ones:

| family | numbers |
| --- | --- |
| stream | a 4 MiB file through 0.3 `read-via-stream`, read to its end in 64 KiB reads from making the stream (S-T), and to the first 64 KiB (TTFB); native and fallback; 3 untimed, 20 timed rounds |
| dir | a 500-file directory listed: 0.2 `dir_entries/1` native (D-N) and fallback (D-F), 0.3 `read-directory` drained native (D-3); 5 untimed, 50 timed |
| p1 | a WAT guest calling `fd_write` 1,000 times with 4 KiB over 1, 4 and 16 contiguous iovecs (W1, W4, W16), appending 4 KiB 1,000 times native and fallback (A, A-F), and `fd_read` of 4 KiB into 16 contiguous iovecs (R16); per call; 3 untimed, 10 timed |

Proof, read once per run after the timed rounds with `call_count`: the reads
`read-via-stream` makes before its first read (S-0) and for one 64-byte read
and a drop (S-P), and the `wasi_fs:stat/3` calls of one listing.

## The protocol

`docs/contributing/measuring.md`. A run counts if the 5-minute load average
was under 4.5 when it started and under 8 when it ended; otherwise its pair
is redone, at most six times. Six pairs per ordering, alternating; a pair's
ratio is the change's number over the base's, and a result in an ordering is
the median of its six. Each family's null, the base against itself, runs
before its gates and passes when every number's median is within
[0.95, 1.05] in each ordering and neither side is bimodal; a null that fails
is run again, at most three times.

## Gates

| gate | measure | pass |
| --- | --- | --- |
| S-0 | reads before the first read, change, both backends | = 0 in every run |
| S-P | reads for a 64-byte read and a drop, change, both backends | 1 (64 KiB) in every run |
| S-T | stream to the end, native and fallback | at most 1.03 each, both orderings |
| D-N | 0.2 listing, native | at most 0.25, both orderings, and 0 stats a listing |
| D-F | 0.2 listing, fallback | at most 1.03, both orderings |
| D-3 | 0.3 listing, native | at most 0.25, both orderings |
| W1, W4, W16 | `fd_write` of 4 KiB over 1, 4, 16 iovecs, native | at most 1.03, 0.95, 0.80 |
| A | appending `fd_write` of 4 KiB, native | at most 0.85 |
| A-F | the same, fallback | at most 1.03 |

Reported, no gate: TTFB native and fallback, and R16.
