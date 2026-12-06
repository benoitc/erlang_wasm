# What one lookup calls, counted before either change was built (2026-12-05)

The counts behind `../gates.md` and the gates of
`perf/single-site-continuations`. All on unkernel_beam's kernel, its
329-function unit built for a `native` memory, one offline apk lookup after
a first one, guest JIT off, on the Mac mini (Apple M5 Pro, OTP 29.1.3).
None of it is a timed run.

| file | what it is |
| --- | --- |
| `static.escript`, `static/` | accesses, pairs and `if` shapes over the compiler's IR: `kw_run`, `a64.decode.exec`, the kernel's hot set, QuickJS, SQLite |
| `count.escript`, `count-job.sh` | one lookup under `call_count` on `wasm_mem_nif` and the unit, then one lookup with call tracing on in 15 ms windows for the order of calls |
| `count-wasm_core.patch` | a measurement copy of the generator that names a continuation by the kind of its construct |
| `count2-wasm_core.patch`, `count2.escript` | names it also by whether it has one call in Core and whether its construct could answer values |
| `count3-wasm_core.patch` | marks the second access of each pair one call could take with a call of a memory function the guest does not make (`size`, `reserved`, `ld16s`, `ld32s`) |
| `kinds.escript`, `classes.escript`, `pairs.escript` | read the three runs |
| `results.txt` | what they printed |
| `nifmem/` | `bench/paths/nifmem.erl`, five fresh emulators |

The patches apply to `src/wasm_core.erl` of `mem/native-bytes`. They change
names and add marking calls only; the unit a patched generator builds runs
the lookup to the same answer. They were never part of a branch.

Two things the first counts got wrong, kept here because the gates were
written after them:

- Two loads in a row with only arithmetic between is not a pair one call can
  take. In `kw_run` 47% of the `i64.load`s are in such a pair and 23% in one
  whose first result is not used before the second load. The marked count
  (`count3`) is the one the gates use: 11.1% of the calls.
- A continuation with one call site in the BEAM code is not always one in
  Core, where the compiler has not yet shared identical tails. The Core
  count (`count2`) is the one used: 30.5% of the entries.
