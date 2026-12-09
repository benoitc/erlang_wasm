# Step 2a gates (written 2026-12-08 before any run)

Question: does time, sampled while QuickJS runs compiled, rank the parser
functions (46 js_parse_statement_or_decl, 47 js_create_function,
48 js_parse_postfix_expr) ahead of the Rust wrapper (158), where call and
loop counts did not (ranks 221, 155, 186 against 167 of 223)?

Setup: the 223-function set (qjs.hot) at baseline quality, one unit,
preloaded; realbench's script; one warm _start, then 40 sampled _starts,
each in a fresh process. A sampler reads the running process's
current_function every millisecond; a continuation's sample goes to the
wasm function it was lifted from (local call graph of the unit's BEAM
code). Size is the BEAM instructions of the function and its
continuations. Rank is samples per instruction, highest first.

- G2a (decides): 46, 47 and 48 each rank ahead of 158.
- R2a (resolution, must hold for G2a to count): the same order of the four
  in the first 20 runs and the last 20. If not, the result is
  inconclusive, not a pass.
- Cross-check only, no gate: one further _start under call_time on the
  unit, ranked the same way.

Pass: write the Step 2b gates and stop. Fail: record in ATTEMPTS.md and
stop.
