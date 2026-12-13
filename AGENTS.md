# Agents

Instructions for AI coding agents working on this project. The contributor
guide, [CONTRIBUTING.md](CONTRIBUTING.md), applies to you in full; this page
adds what an agent most often gets wrong.

## Project overview

`erlang_wasm` is a WebAssembly runtime implemented in Erlang/OTP. Decoding,
validation, instantiation, execution, linear memory, the Component Model and
WASI are all here. It is not a binding to Wasmtime, Wasmer, WAMR or wasm3.
The only native code is two optional NIFs: a file NIF that closes a
time-of-check-to-time-of-use window in WASI path resolution, and a memory NIF
that holds the bytes of a linear memory created with `kind => native` and
holds the native engine, which runs an instance made with
`execution => native`. The runtime works without either, and nothing uses
the second unless asked.

One OTP application, every module prefixed `wasm_` or `wasi_`. The core
runtime is in `src/`; the Component Model, WASI and the workers each have a
folder under it, which is for finding them and not a namespace.

- [Where things are](docs/map.md) lists every directory and module, and for
  each area the entry point, configuration and suites.
- [Architecture](docs/architecture.md) has the module levels, the cycles and
  the path of one call.
- [Recipes](docs/contributing/recipes.md) names the files, the test and the
  page for each kind of change.

Authoritative behaviour is the suites under `test/` and the module docs.

## Required checks

Every change must pass these before you commit or open a pull request:

```bash
rebar3 compile      # warnings_as_errors is on
rebar3 lint         # elvis
rebar3 xref
rebar3 dialyzer
rebar3 ct           # every suite under test/
```

A suite that needs a missing fixture skips, and a skip is green: fetch the
upstream suites first (`make suites`) and read the skips in the log before
you report a run as passing. CONTRIBUTING.md has the CI jobs, what each needs
and what skips there; [Testing](docs/contributing/testing.md) has the
environment variables, and [Fixtures](docs/contributing/fixtures.md) where
each fixture comes from.

## Measure before you claim

This project keeps a measurement record and it is not decoration.

- `test/audit/PERF.md` is what every performance claim cites. Add to it in the
  same commit as the change it describes.
- `test/audit/ATTEMPTS.md` is what was tried and reverted. Read it before
  proposing an optimisation; several obvious ones are already there with the
  numbers that killed them.
- [Measuring](docs/contributing/measuring.md) is the protocol, and the only
  statement of it: write the gates first, build the other side somewhere
  else, check the load average, run each side in a fresh emulator,
  interleave both orderings, and compare paired runs. Inside one launch an
  arm may take the minimum of its rounds; never compare minimums picked
  across launches.

Three changes to `wasm_exec:run/3`, `branch/3` or `do_call/4` have cost about
70% on QuickJS while the synthetic loop measured nothing or measured an
improvement, and a fourth cost 8% for reasons still unexplained. Anything on
that path goes through `bench/paths/realbench.erl` on qjs, five interleaved
pairs, both orderings, before you believe it.

**A test that cannot fail is worse than no test.** Four in this repo have
passed vacuously: run every new case against the commit *before* the fix and
watch it fail. `wasm_jit_lifetime_SUITE` and `ATTEMPTS.md` record how each of
them managed it.

## Conventions

The full rules are in CONTRIBUTING.md: "The rules", "Write code that reads
like the code around it", "Write documentation the same way" and "Commit and
open a pull request". The ones to check before every commit:

- Nothing a guest supplies makes a call raise, and nothing a guest supplies
  becomes an atom. A guest's failure comes back as `{error, Error}`; the
  promise and its known exceptions are in
  [Design principles](docs/design-principles.md#failures-are-values-at-the-guest-boundary).
- Options express what the embedder knows, never an implementation tactic.
  Do not add a knob for a tactic that wins only on some workloads.
- Use only documented OTP APIs, and do not rely on an answer OTP calls
  implementation-dependent. Three exceptions are kept:
  `erts_debug:size_shared/1`, the only measure of a cached module that keeps
  its sharing; `prim_file`, which keeps file operations off
  `file_server_2`; and `erlang:system_info({allocator, erts_mmap})` in
  `wasm_literal_area`, the only reading of how full the literal area is,
  which a `persistent_term` put must not fill. `wasm_architecture_SUITE`
  lists them with their reasons and fails on any other such call; the
  numbers are in `test/audit/PERF.md`.
- Do not run a formatter; keep 80 columns by hand.
- Do not use the em-dash character in code, docs or messages.
- A new module needs a level in `docs/architecture.md`, a line in
  `docs/map.md` and an `ex_doc` group; `wasm_architecture_SUITE` checks all
  three.
- Every code block in `README.md`, `docs/` and the module docs is checked by
  `wasm_docs_SUITE`; label each with its language.
- One pull request per feature or defect family, one commit per step. Commit
  messages have no "generated by" or "co-authored-by" trailers.
