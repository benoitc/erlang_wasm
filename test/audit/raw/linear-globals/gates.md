# Gates for linear globals (2026-12-13)

Written before any timed run. A failed gate is reported as failed; it is not
moved.

## Builds, host, protocol

- **base**: `main` at 6657213, the commit the branch was cut from.
- **change**: branch `linear-globals` at cb9b932, the three fixes.
- Each tree is copied to the mini with `git archive` and built there, with
  `python.wasm` and `qjs.wasm` from the CPython and QuickJS fixtures.
- **Host**: the Mac mini (Apple M5 Pro, OTP 29.1.3).
- **Run**: a fresh emulator, started at a 5-minute load under 4.5 and
  counted only if it is under 8 at the end, redone otherwise, six times at
  most.
- **Pair**: one run of each side, back to back. Six pairs per ordering,
  alternating which side goes first. A ratio is change over base, the
  decision the median of the paired ratios in each ordering, and both
  orderings must pass.
- **Null first**: base against itself, the same way, every number in
  [0.95, 1.05] in each ordering; a set whose null fails is run again, three
  times at most.

## What one run measures

`jobs/lgk.escript`: for CPython (`python.wasm`) and QuickJS
(`qjs.wasm`), validating the decoded module, and instantiating the
validated module with WASI imports then destroying it, each the minimum of
seven rounds in the launch, in microseconds.

## Gates

| gate | measure | pass |
| --- | --- | --- |
| G-V | validating CPython's and QuickJS's modules, each | at most 1.02 |
| G-I | instantiating them, each | at most 1.02 |

Neither module has many globals, so the fixes should not show; these gates
say that the bound and the map cost a module of ordinary size nothing.

Reported, no pass mark: modules of n immutable i32 globals, each read from
the one before, decoded, validated and instantiated once each, three
launches per side: n of 10,000, 20,000 and 40,000 on the base, and up to
1,000,000 on the change.
