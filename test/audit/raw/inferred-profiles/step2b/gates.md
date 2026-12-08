# Step 2b gates (written 2026-12-09 before any run)

Question: built from the functions SQLite's point selects enter (116, from
the counted run of 5,000 selects kept from the 0.21.0 screen) instead of
every function that ran since load (382: open, create, fill, selects), is
the unit much cheaper to build and as fast for selects?

Tree: the screen's base (erlang_wasm 0.21.0 era, ABI 32) with wasm_storage
as kept in ~/bench-shared/bsa/ws; words64 memory; quality full. Mac mini.
Each run is a fresh emulator. The driver waits for a 1-minute load below
4.5 before each run and records the 5-minute load at both ends; a run
with a 5-minute load of 4.5 or more at either end is reported, not kept.

- Warm select: one launch preloads a unit, opens, fills 10,000 rows,
  runs 5,000 selects untimed, then 5 rounds of 5,000; the launch's figure
  is its fastest round's mean per select.
- Null (first): the 382 unit against itself, 3 pairs per ordering.
  Passes when both orderings' median paired ratio is within 0.98 to 1.02.
- C2b (compile): wasm:precompile time, 116 over 382, 2 pairs per ordering
  (fewer than the warm gate's three, to keep the step near 40 minutes;
  the gate is far from the noise). Passes at 0.70 or less in both
  orderings.
- W2b (warm select): 116 unit over 382 unit, 3 pairs per ordering.
  Passes at 1.02 or less in both orderings.
- Reported, no gate: unit bytes, and wasm_jit:counts() after the timed
  rounds (a crossing into interpreted code would show there).

Pass: the cycle's PR family 1 has a first case (a profile taken over
requests, not since load). Fail: record and stop. Either way, one
audit-only PR with Checkpoint 1, Step 2a and Step 2b.
