# Which functions any process ran: the gates

The measurements behind "Which functions any process ran" in
`test/audit/PERF.md`. `gates.py` is the driver as it ran, with its gates in
its docstring, written before measuring; `gates.json` holds every pair.

- Base `65a8a67`, change `4c3e571` (the same code rebased as `673399e`), each
  from `git archive`, built on the M5 Pro Mac mini, OTP 29.1.3. wasm_storage's
  SQLite harness from the copy the lone-guest measurements used
  (`raw/lone-process-bodies/`).
- A fresh VM per run, the 5-minute load below 8 at both ends of every run
  (it stayed between 1.4 and 1.8), six pairs per ordering, a null set first.
- Each row of `gates.json` is `[ordering, first side, its value, second
  side, its value, first run's loads, second run's loads]`.

realbench on QuickJS is bimodal on this machine, about 1240 ms or about
1340 ms on either build. Its first null set failed in one ordering (1.059)
and the second passed (1.004 / 0.979), as the rules allow. In the change
set, 5 of the 12 base runs and 5 of the 12 change runs fell in the slower
mode, and one base run took 1798.9 ms.
