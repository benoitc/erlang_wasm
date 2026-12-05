# Gates for a continuation with one call site put in place, written before any code (2026-12-05)

A block, a loop or an `if` followed by more code gets a continuation: a
function of the module that every way out of the construct calls with the
values that are live. Entering one is a jump with its arguments moved into
registers and, since nearly every continuation calls into memory, a stack
frame of its own with every live value saved to it again.

When a continuation is called from one place only, it does not have to be a
function. `lift/1` now puts the body of such a continuation where its one
call is, each parameter bound to its argument by a `let` of one variable, and
lifts what is left as before. Instruction order does not change, so neither
does the order of traps and effects, and no `let` of several values is made,
so both qualities take it.

What chose this change: unkernel_beam's offline apk lookup on a native
memory. One later lookup enters a continuation 839 million times, 0.70 times
for each of its 1,197 million memory calls, with a mean of 18 arguments.
255 million of those entries (30.5%) are of a continuation with one call
site, counted in Core: 23.9% block exits, 4.7% `if` joins whose other arm
branches away, 1.9% loop exits. Entering a function that calls into memory
with 25 values live costs 4.0 ns more than the same code in line
(`bench/paths/nifmem.erl`, "join after an if": 21.5 against 17.5 ns). The
estimate before building is 0.8 s of a 20.4 s lookup.

## What is not put in place

- A loop head, which is called from its own body.
- A continuation whose call is inside a loop it is defined outside of, when
  its own body holds a loop: the inner loop would become part of the outer
  one's nest and lose its tuple of outside values (`envs/5`).
- A continuation over the size cap, or one that would take its enclosing
  function over its budget. Sizes are Core nodes of the continuation's body,
  those put in place inside it included.

## The cap grid

| setting | cap, Core nodes a continuation | budget, Core nodes put in place in one function |
| --- | ---: | ---: |
| none | no limit | no limit |
| wide | 2,048 | 8,192 |
| narrow | 512 | 2,048 |

The setting that ships is the least limited one that passes A-G3, A-G4 and
A-G6, chosen from those three gates alone, before any run-time number of
any setting is read. If none passes, the change is dropped and recorded in
`ATTEMPTS.md`.

## Builds, host, protocol

`base` is `perf/i64-small-values`, `null` a second copy of it, `change` this
branch; all from `git archive`. For the kernel, `base` is `mem/native-bytes`
and `change` that branch with this one merged in (an integration branch that
is not proposed), one worker stage a side. Host: the Mac mini (Apple M5 Pro,
OTP 29.1.3); the SQLite compile on the second host (MacBook Pro, Apple M2).
Each run is a fresh emulator and waits for the 5-minute load to be under 4.5;
the range is stated with the result. A ratio is the median of paired
change/base within one ordering, and orderings are interleaved.

| gate | measure | pass |
| --- | --- | --- |
| N0 | QuickJS `realbench main qjs on`, compiled, null against base, five pairs per ordering | both orderings in 0.95 to 1.05; otherwise unreadable |
| A-U (the claim) | unkernel_beam `bench/apk-search/run.escript`, native memory, guest JIT off, the later lookups of a run, three interleaved pairs | at most 0.97 in both orderings |
| A-G1 (regression) | QuickJS `realbench main qjs on`, compiled, ten sweeps, five per ordering | at most 1.03 in both orderings |
| A-G2 (regression) | the SQLite point select of `sqlitebench time`, lowest round mean of six, each arm loading its hot set from its own code cache, twelve sweeps, six per ordering | at most 1.03 in both orderings |
| A-G3 (regression) | the compile of a hot set: SQLite's (the warm-up's reported milliseconds, no cache, second host, four sweeps), QuickJS's (from the first run to `wasm_jit:await/2`, six sweeps) | at most 1.05 in both orderings, each guest |
| A-G4 (regression) | `blockcompile main fixture baseline run`, the fixture's compile, ten sweeps, five per ordering | at most 1.03 in both orderings |
| A-G5 (regression) | bytes of the kernel's 329-function unit file | at most 1.02 |
| A-G6 (regression) | peak resident size of the emulator that builds the kernel's 329-function unit, and of one that compiles QuickJS's hot set, three runs a side | at most 1.10, each guest |
| A-R (the pass fires) | continuation entries in one later lookup, counted with `call_count` on the unit's functions | at least 20% fewer |

A-G3, A-G4 and A-G6 are measured for each setting of the grid first. A-U,
A-G1, A-G2, A-G5 and A-R are measured for the chosen setting only.

A failed gate is reported as failed. It is not moved.

## A-G4 measured a second time (added 2026-12-05, after its first run, before the second)

The first run of A-G4 read 0.998 / 1.001 for `none`, 0.991 / 1.126 for
`wide` and 1.000 / 1.035 for `narrow`. The fixture's Core is the same
20,961 nodes on base and on all three settings, and its compile time has
two modes on every arm, base included: about 99 ms, and about 110 ms in 3
runs of 10. Five pairs an ordering cannot read 3% through that, and the
sweep had no null to say so.

A-G4 is measured again with a null arm (a second copy of base) and thirty
sweeps, fifteen an ordering. It is readable when the null against base is
within 0.97 to 1.03 in both orderings; the pass mark is unchanged, at most
1.03 in both orderings. Both runs are reported.

## The setting chosen (2026-12-05, before any run-time number was read)

| gate | none | wide | narrow |
| --- | --- | --- | --- |
| A-G3, QuickJS's hot set (base 106.1 s) | 1.065 / 1.070, fails | 1.015 / 1.014 | 1.004 / 1.010 |
| A-G3, SQLite's hot set, second host (base 298.9 s) | 1.045 / 1.039 | 0.989 / 0.975 | 0.990 / 0.980 |
| A-G4, first run, no null, five pairs an ordering | 0.998 / 1.001 | 0.991 / 1.126 | 1.000 / 1.035 |
| A-G4, second run, null 0.997 / 1.003, fifteen pairs an ordering | 1.001 / 0.996 | 1.001 / 1.000 | 1.006 / 1.004 |
| A-G6, the kernel's unit build (base 9,489 MB) | 1.009 / 1.008 | 1.018 / 1.015 | 0.981 / 1.018 |
| A-G6, QuickJS's hot set (base 8,048 MB) | 0.957 / 0.973 | 0.970 / 0.986 | 0.964 / 0.982 |

`wide` is chosen: 2,048 Core nodes a continuation, 8,192 put in place in
one function. With no limit QuickJS's hot set takes 6.5 to 7% longer to
compile, over the 5% of A-G3, and the kernel's unit 4% longer to build.
`wide` is the least limited setting that passes A-G3 and A-G6, and A-G4 in
its second run. A-G4's first run failed `wide` in one ordering and
`narrow` in one; it is reported, and why it could not be read is above.

## Where the branch sits (added 2026-12-06, after every gate was run)

The gates above were run with this change on `perf/i64-small-values`, and
merged into `mem/native-bytes` for the kernel, as written. The claim, A-U,
and A-R were missed: 0.986 / 0.981 where at most 0.97 was asked, and 13.0%
fewer entries where at least 20% was asked. No pass mark was moved. The
change is proposed for what it gives, after the native memory and the
paired load, so the branch was moved onto them; the pass itself is the code
that was measured.
