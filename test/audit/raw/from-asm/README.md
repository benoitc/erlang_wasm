# A BEAM assembly back end, Checkpoint 1a (2026-12-09)

The raw files behind `ATTEMPTS.md`, "A BEAM assembly back end in place of
Core Erlang". Nothing here is built into the runtime. Each script compiles
hand-written BEAM assembly with `compile:forms(Asm, [from_asm, binary])` on
OTP 29.1.3 and loads it; run each in a fresh emulator from this directory
after `erlc *.erl`.

| file | what it is |
| --- | --- |
| `results.txt` | the output of every run below, with the load average |
| `mech.erl` | a `{tr, ...}` annotation that lies and one that holds: both load, and the Type chunk the second gets |
| `lie.erl` | calls the lying function with a small integer, an atom, a bignum, 2^59 - 1 and a float |
| `pre.erl` | an endless loop on `+S 1:1` with three back edges (raw `jump`, `call_only`, a no-op `call` then `jump`), and the cost of each |
| `ty.erl`, `t1.erl` | Erlang's own loop through `to_asm` then `from_asm`, with its annotations and with every one removed |
| `inf.erl` | untyped `band` then `+`, and untyped range guards then `+`, for `+JDdump` |
