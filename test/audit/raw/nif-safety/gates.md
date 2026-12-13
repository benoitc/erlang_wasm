# Gates for the NIF safety fixes (2026-12-13)

Written before any timed run. A failed gate is reported as failed; it is not
moved.

## Builds, host, protocol

- **base**: `main` at ee340c20, the commit the branch was cut from.
- **change**: branch `nif-safety` at 83071f95, every code change of the
  branch. Commits after it touch documents only. A first drive ran on
  a8ecf90f and was stopped after its guest sets: N-QJ and N-PY missed.
  Its results are kept in `results-a8ecf90f/`, the cause is in `PERF.md`,
  and this drive is the same sets on the fixed branch.
- Each tree is copied to the mini with `git archive` and built there. The
  SQLite runs use a copy of the `wasm_storage` workspace whose
  `_checkouts/wasm` is the tree being run, one workspace for each side.
- **Host**: the Mac mini (Apple M5 Pro, OTP 29.1.3). Linux numbers come from
  the suite's own release case in a container on the same machine, and are
  reported only.
- **Run**: a fresh emulator. It starts only when the 5-minute load average is
  under 4.5 and counts only if it is under 8 at the end; otherwise it is
  redone, at most six times. Each run prints the load at both ends.
- **Pair**: one run of each side, back to back. Six pairs per ordering
  (twelve in all), alternating which side goes first. A ratio is change over
  base; the decision is the median of the paired ratios in each ordering,
  and both orderings must pass.
- **Null first**: for every paired gate, base against itself, the same way.
  It passes when its median is in [0.95, 1.05] in each ordering; a set whose
  null fails is discarded and run again, three times at most, and three
  failures make that gate inconclusive.

## The arms

The three guests are Track 2's (`raw/track2-cp3/jobs/`), on the engine
(`execution => native`), each run asserting the engine was entered:

| arm | what one run measures |
| --- | --- |
| SQLite | `wasm_sqlite`, 10,000 rows, a warm round, then five rounds of 5,000 point selects; the lowest round mean, microseconds a select |
| QuickJS | realbench's script, a warm `_start`, then three `_start`s each on a fresh instance in a fresh process; the minimum |
| CPython | one live `py_reactor`, the A2 entry registered, 20 warm requests then 50 timed; the median request |
| realbench | `realbench main qjs`, the Erlang interpreter, no opt-in; the minimum of its three `_start`s |
| memk | `jobs/memk.escript`, every kernel the minimum of five rounds in the launch |
| fsk | `jobs/fsk.escript` on a tree of `setup.sh`'s, every kernel the minimum of its rounds in the launch |

## Gates

| gate | measure | pass |
| --- | --- | --- |
| N-SQ | SQLite on the engine | at most 1.03, both orderings |
| N-QJ | QuickJS on the engine | at most 1.03, both orderings |
| N-PY | CPython on the engine | at most 1.03, both orderings |
| N-R | realbench `qjs`, the interpreter | at most 1.02, both orderings |
| K-AL | memk `ld32+0`, `ld64+0`, `st32+0`, `st64+0`, each | at most 1.05 |
| K-UN | memk `ld32+1`, `ld64+3`, `st32+1`, `st64+3`, each | at most 1.50 |
| K-FC | memk `fill`, `copy`, `nif_fill`, `nif_copy` at 4 KiB and more, each | at most 1.25 |
| K-MS | memk `copy_mis` and `nif_copy_mis` at 4 KiB and more, each | at most 1.50 |
| K-SH | memk `shared/2` and `shared/4` | at most 1.10 |
| K-RL | memk `release` | at most 1.10 |

memk is paired like the guests, one launch per run, the ratio per kernel.
Its null is base against base, every kernel in [0.95, 1.05]; a kernel whose
null misses is reported inconclusive and is not judged.

Why these marks. Aligned scalar accesses compile to the same loads and
stores as before, so they must not move. An unaligned access is now two
aligned atomic loads and a shift, or a store split into aligned pieces, which
is the price of an access a racing thread may tear at a byte: compilers emit
unaligned accesses only for packed data, and the three guests decide. A bulk
move of words is no longer the C library's `memmove`, which may use wider
vector stores; the guests decide again.

Reported, no pass mark:

- memk at 64 bytes, and `shared/1`.
- fsk, change over base, the same pairs: the three opens and the two
  listings. The walk's identity check on `..` and the listing in batches are
  what the security and starvation fixes cost.
- `gap.erl` kernels on the engine (`loop`, `fib`, `sieve`, `rmw`, `mandel`,
  `fnv`, `xorshift`, `indirect`, `brtable`), change and base, three launches
  each, interleaved, the minimum of each launch.
- The release case's Linux numbers, change and parent, three runs each.

## Stop rule

If N-SQ, N-QJ, N-PY or N-R fails, the cause is found and reported before
anything is opened; nothing is reverted without asking.
