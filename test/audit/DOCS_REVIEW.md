# Documentation and maintainability review, 2026-11-17

This review checks the documentation and the source tree of `main` at
`cc3a93f` from a human reader's point of view. It asks whether a developer
can understand the project progressively, find where to make a change, and
validate it. It changed no source code. It is the plan the next release waits
on: the maintainer decides which findings must be fixed before the release
and which can wait. The next review updates this file rather than starting
again.

**How it was done.** Every guide, contributor page, internals page, the
README, AGENTS.md, CONTRIBUTING.md and the audit index were read in full. The
13 largest or most central modules were read for their moduledoc, sections
and exports. About 60 cited function names were checked against `src/`.
Measurements come from a script over `src/` (lines, exports, top-level
functions, the longest functions), and fan-in from grepping callers.

**The numbers.** 94 modules, about 59,700 lines. 101 suites, about 34,300
lines. 36 guides, 5 contributor pages and 12 examples, about 11,000 lines.

## What it found, in short

- **The material is good; the paths through it are not.** Some pages are
  models for the rest: `architecture.md`'s "Where things are" table and "The
  path of a call", `component-internals.md`, `adding-an-instruction.md` and
  `getting-started.md`. But a newcomer meets three different starting points.
  A contributor meets three more (AGENTS.md, CONTRIBUTING.md and
  `docs/contributing/`), and they do not link to each other.
- **History is mixed into guides.** About a third of `features.md`,
  `design-notes.md`, `tuning.md` and `bench/paths/README.md` is measurement
  history or archaeology ("what the harness was not checking", "measured
  before images were shared"). It belongs in `test/audit/`.
- **Tests are hard to find from behaviour.** 35 of the 101 suites are named
  in no document, and no page maps an area to its suites.
- **Some boundaries are clear only in the code.** Which modules are supported
  API is stated nowhere: all 94 are published on hexdocs, internals included.
  The error model ("nothing raises") is stated more strongly than the code
  behaves. The cleanup subsystem is half way through a migration.
- **Three modules carry unrelated responsibilities:** `wasm_component`,
  `wasm_instance` and, to a lesser degree, `wasm_script_worker`. Two have
  unhelpful names: `wasm_core` (the code generator) and `wasm_component_link`
  (also the decoder). The biggest modules by size, `wasm_exec`, `wasm_core`
  and `wasi_preview1`, are mostly dispatch tables and are coherent.
- **Some facts are stale or misleading.** A dozen are listed under section 0,
  and two of them affect the published docs.

## 0. Stale or misleading facts (fix first, small)

| where | what is wrong |
| --- | --- |
| `README.md:36,111` | links `docs/README.md`, which is not in the ex_doc extras (`rebar.config:73-77`), so the link is probably dead on hexdocs |
| `README.md:69-84`, `docs/guests.md:195-199` | present `plugin_worker` and `qjs_worker` from `examples/` as the way to run guests; the installed API is `wasm_script_worker` and its adapters (`what-you-get.md`, `upgrading.md`) |
| `README.md:187-189` | says the reasoning is in `features.md`; it is in `design-notes.md` |
| `docs/embedding.md:147` | "nothing else limits it": there is a node default of 16384 pages, 1 GiB (`wasm_engine.erl:64`) |
| `docs/worker-reference.md:99-110` | "Node-wide" settings leave out `max_module_bytes`, `max_module_loads_per_second`, `max_resident_modules`, `max_resident_module_bytes`, `require_native_fs`, `scratch_roots`, `table_grow_limit`, `max_rec_groups` |
| `test/audit/README.md:16`, `UPSTREAM-OTP.md:10` | cite `wasm_core:reap/2`, which does not exist |
| `scripts/build-nif.sh:15` | points to "the sanitizer section of docs/wasi.md"; it moved to `docs/contributing/nif.md` |
| `design-notes.md:465,473` vs `compiled-tier.md:201-206,252,435` | "four units" against "two units" (`MAX_SHARDS` is 4, `wasm_jit.erl:151`); see question Q8 |
| `Makefile:42-43` | says `p2-fixtures` builds 0.2 programs only; the script builds the 0.3 ones too |
| `Makefile:8` | says its checks are the same as CI's; CI also runs Integration, Docs, NIF checks, wasmtime programs, tsan and audit |
| `test/audit/README.md:97` | says ThreadSanitizer was not done; `tsan.yml` exists now (true for the 0.3.0 audit only) |
| `AGENTS.md:17-45` | the source map leaves out ten modules (`wasm_app`, `wasm_sup`, `wasm_subsup`, `wasm_store`, `wasm_limits`, `wasm_file_cache`, `wasm_worker_images`, `wasm_cleanup_manager`, `wasm_cleanup_steward`, `wasm_cleanup_steward_sup`); nothing checks it |
| `src/wasm_instance.erl:1658` | "standing in for the process that will own this state at milestone M6": see Q5 |
| `component-internals.md:429` | says a WASI interface goes in `wasi_preview2`; it ignores the `wasi_p2_*` split and the 0.3 hosts |
| "Nothing raises" (README:23, concepts:66, getting-started:144, security:47) | overstated: `{bad_net_grant, _}` raises (`wasi_net.erl:108`), and several errors are bare tuples (`{load_rate_exceeded, N}`, `{module_cache_full, Max}`, `{error, no_run_export}`); see Q3 |
| `concepts.md`, `memory.md:17`, `snapshots.md:22` | "image" has two definitions; "profile" has two (compile options, and `script_v1`); "lease" means three things (snapshot capture, GC read lease, cleanup job) |

## 1. The recommended structure

The documentation becomes a path in five parts. A reader goes only as far as
they need, and each part ends by pointing at the next.

```text
 1 Orientation         README.md  ->  docs/start-here.md
   "is this for me, what do I use"     (one decision diagram, reading paths)
          |
 2 Concepts            concepts.md (glossary + mental model)
   "the words and why"  design-principles.md (new)
          |
 3 Use it              getting-started.md, examples/, task guides
   "do my task"         (embedding, WASI 0.1/0.2/0.3, components, HTTP,
                        workers, languages, snapshots, security, operate)
                        configuration.md (new, every setting in one table)
          |
 4 How it works        architecture.md (the map) -> one internals page
   "before you change"  per subsystem: runtime, compiled tier, memory, gc,
                        components, workers
          |
 5 Contribute          CONTRIBUTING.md (the contributor front door)
   "change it safely"   recipes.md ("If you want to..."), testing.md
                        (area -> suites), measuring.md, nif.md, fixtures.md

 Records, not guides:  test/audit/ (PERF, ATTEMPTS, reviews, design records)
```

The rules that keep it this way:

- A guide says what it is, when you need it, how (code), and what to read
  next. It does not carry history or measurement tables; it links to the
  record in `test/audit/` for the number behind a claim.
- An internals page follows `component-internals.md`'s shape: the terms, the
  modules and the function to read first, the flow, where to add a thing,
  and the tests.
- Each fact has one home, and other pages link to it. The protocol for a
  measurement lives in `measuring.md`, the "fuel is work, not time" rule in
  `concepts.md`, the page budget in `memory.md`, and the settings in
  `configuration.md`.
- hexdocs and GitHub show the same front door and the same reading path.

## 2. The starting point for a new developer

`README.md` stays the front door on both GitHub and hexdocs, and becomes
short. It has the pitch, one quick example with the installed API, the status
line, and the build commands, then one link: **docs/start-here.md**.

`start-here.md` replaces `docs/README.md` (which hexdocs cannot show,
`rebar.config:73-77`), `introduction.md` and `what-you-get.md`. It opens
with a decision diagram from what you have to what you use:

```text
 What do you have?
 a core .wasm module ............ wasm, wasi_preview1      -> getting-started
 a WASI 0.2 / 0.3 component ..... wasm_component,
                                  wasi_preview2/3          -> components, wasi-0-2
 untrusted code, one per request  wasm_instance_worker     -> worker
 a script (JS, Python, Lua) ..... wasm_script_worker
                                  + an adapter             -> scripting
 an HTTP handler component ...... wasi_http_listener       -> http
 you want to change the runtime   CONTRIBUTING.md          -> architecture
```

Then it gives one reading path per reader: user, operator and contributor.

## 3. Audience and purpose of each document

For each document: its intent; the reader; what the reader understands
after it; where it points next; the level of detail.

**Orientation**

- `README.md`: decide whether this is for you. Any visitor. After it you know
  what the project is, its status, and where to go. Next: `start-here.md`.
  Detail: one screen.
- `docs/start-here.md` (new): choose your entry point and reading path. A
  first-time user or contributor. After it you know which module and which
  guide fit your case. Next: `getting-started.md`, `concepts.md` or
  `CONTRIBUTING.md`. Detail: short, mostly the diagram and three paths.

**Concepts**

- `concepts.md`: the vocabulary and the mental model (module, instance,
  store, limits, fuel, the error value, image, worker, adapter, component,
  core). A user before their first real program. After it the guides read
  without surprises. Next: `design-principles.md`, `getting-started.md`.
  Detail: one definition per term, user-level only, linking to internals
  pages instead of explaining them.
- `docs/design-principles.md` (new): why the project is built this way. A
  user deciding whether to rely on it, and every contributor. After it you
  know the principles that explain the API: pure Erlang and why, a process
  per untrusted instance, failure as values at the guest boundary, options
  that express semantics and never tactics, guest data never becoming an
  atom, modules loaded once (the module cache's caps and rate), deterministic
  snapshots. Next: `architecture.md`, `security.md`. Detail: one short
  section per principle, each with the reason and where it shows in the API.

**Use it**

- `getting-started.md`, `examples/`: keep. In the examples, keep one "next"
  form (both a `**Next:**` line and a "Read this next" section exist today),
  make the chain reach every example, and use the installed workers.
- `embedding.md` + `otp.md` -> **one page, "Hold modules and instances"**:
  where modules and instances live in your supervision tree, ownership,
  `pin/release` (moved from `gc.md:445-468`, a user API with a leak
  consequence). A user writing a long-running service. Next:
  `host-functions.md`, `configuration.md`.
- `passing-data.md`, `host-functions.md`: keep. host-functions adds
  `{Module, Function}`, the meaning of `Ctx`, and where imports are
  dispatched and tested.
- `wasi.md`: retitle "WASI preview 1", keep the task part, move the syscall
  list and conformance to `features.md` and the NIF part to `nif.md`, and
  explain the backend once.
- `wasi-0-2.md`, `wasi-0-3.md`: keep. Add a table that translates preview 1
  options to 0.2 and 0.3 options (`dirs` vs `preopens`, `net` vs `network`,
  `env` as a map vs a list, `compile` vs `loader`). 0.3 also needs "do you
  need this", its host modules, its suite, and `resource_limit`.
- `components.md`: keep. Add export naming (`iface#func`, `[method]`,
  `[constructor]`), `wasm_component:exports/1`, and one worked example from
  WIT to the descriptor to `call/4`. Link `component-internals.md`.
- `http.md`, `security.md`: keep. In security, put the "Run untrusted code"
  checklist first, say that a snapshot freezes random seeds and clocks across
  tenants, and put "Reporting" last.
- `streams.md`: retitle "Talk to a running guest (stdin and stdout)". The
  word "streams" clashes with the Component Model's `stream<T>`.
- `snapshots.md` (476 lines): split. The guide opens with the raw API.
  The adapter path moves to `worker-contract.md`, the refusal tables go to a
  reference section, and the 0.8 comparison is removed.
- Workers: `worker.md` covers `wasm_instance_worker` only, and its
  `restore_ahead` and pool sections move to `scripting.md` or
  `worker-reference.md`. `scripting.md`, `worker-contract.md`,
  `worker-reference.md`, `javascript.md`, `python.md` and `lua.md`: keep.
- `compiled-tier.md`: keep as the operator guide (when to turn it on, what
  it costs), and drop the tables that predate shared restore (394-416).
- `tuning.md` (534 lines): rewrite to about 150 lines as "Tuning a worker
  host". The history (420-427, 452) and the tables go to `PERF.md`, and the
  repository-only bench tools are named as such.
- `docs/configuration.md` (new): every setting in one table, split into app
  env, instantiate options, worker options and limits, with each default and
  the guide that explains it. An operator. Next: the guide for each setting.
- `features.md` (717 lines): keep lines 1-80 as "Features and conformance".
  Move the rest (harness history, benchmarks, threads internals) to
  `test/audit/`, `contributing/testing.md` or `design-notes.md`.
- `upgrading.md`: rename it "Upgrading", one section per breaking version
  (it covers 0.3 only and the app is 0.9.2), or fold it into the CHANGELOG
  (Q10).

**How it works**

- `architecture.md`: keep as the map, and add the areas it lacks: WASI 0.3,
  HTTP serving, threads, GC, SIMD, the text format, the error model, the
  application tree and worker cleanup. Make the tests column name suites, not
  "the `wasi_*` suites". A contributor. After it you know which modules own
  an area and what to read first. Next: the internals page of that area.
- `component-internals.md`: keep (the model). Add the four suites missing
  from its tests table, and correct the WASI placement (0.2 split, 0.3).
- `worker-internals.md`: rewrite in part. Add a module table (worker,
  guardian and runner inside `wasm_script_worker`, `wasm_script_v1`,
  `wasm_worker_fs`, `wasm_worker_images`, `wasm_worker_error`,
  `wasm_instance_worker`, the cleanup modules), a tests table, and a "where
  to add" section. Remove the 0.3.0 history (159-167). Bring
  `test/audit/CLEANUP_STEWARD.md` here, or link it as the design record.
- `docs/compiled-tier-internals.md` (new): from `design-notes.md:410-698`,
  in the shape of `component-internals.md`: the lifecycle, the four modules
  and their names (see M6), the ABI bump rule, the tests.
- `memory.md`, `gc.md`: keep as internals. In gc.md, give the two "What it
  costs" / "What this cost" sections distinct titles, and move the user API
  out (see above).
- `design-notes.md` (703 lines): keep the rationale only (the control stack,
  the `#inst` / `#mut` split, stamps, atom pools, tables, floats,
  snapshots). Move "A benchmark that lied" and "Where a call's time goes" to
  `PERF.md` or `ATTEMPTS.md`, remove the four "Moved to" stubs, cut the WASI
  section down to its "why", and move the compiled-tier part out (above).

**Contribute**

- `CONTRIBUTING.md`: the contributor front door. Add a table of CI jobs
  (what each runs, which fixtures it needs, what skips without them), the
  wasmtime-programs facts now only in AGENTS.md, and a link to every page
  below.
- `AGENTS.md`: make it thin. Keep the agent-only rules and replace the source
  map with a link to `architecture.md` (or have `wasm_architecture_SUITE`
  check it, Q6). Link CONTRIBUTING and recipes. Its "take minimums" contradicts
  `measuring.md:56-57`; keep one statement, in measuring.md.
- `recipes.md`: keep and extend (section 11).
- `testing.md`: add the area-to-suites map (section 7), a table of test
  environment variables (`WASM_TESTSUITE`, `WASM_SPEC_MAX_FAILURES`,
  `WASM_REQUIRE_WASMTIME_FIXTURES`, `WASM_RUN_SLOW_PROGRAMS`, ...), and the
  check commands (`make check` against the undocumented `rebar3 check`
  alias, Q7).
- `docs/contributing/fixtures.md` (new): for each fixture family, the
  script that builds it, the suite that uses it, how it is verified
  (`.sha256`, `verify-fixtures.sh`), and how to bump an upstream pin.
  Note the trap: `fetch-suites.sh` returns early when the directory exists.
- `measuring.md`, `nif.md`, `adding-an-instruction.md`: keep. measuring.md
  becomes the only statement of the protocol, and the other pages link to it.

**Records**

- `test/audit/`: keep as the record. Label `REVIEW.md` as the 0.3.0 archive,
  clean "What is failing now" in `ATTEMPTS.md` (only solved items remain),
  and move the results sections of `bench/paths/README.md` (1070 lines) into
  `PERF.md`, keeping the arms table and protocol there.

## 4. Existing documents: the verdicts

| document | verdict | reason |
| --- | --- | --- |
| README.md | rewrite | front door; drop the examples API and the 50 lines of per-instruction timings (139-189) |
| docs/README.md | replace by start-here.md | hexdocs cannot show it; three starting points disagree |
| introduction.md | merge into start-here | 35 lines, too thin to stand alone |
| what-you-get.md | merge | dependency into getting-started, runtime fetch into scripting, sys.config into configuration |
| concepts.md | keep, fix | glossary sends users into internals pages; acquire/use/release section comes too early |
| getting-started.md | keep | the best page |
| guests.md | keep, fix | title and file name disagree; drop the examples workflow |
| examples/* | keep, fix | one "next" form; chain reaches every page |
| otp.md, embedding.md | merge | same trigger, overlapping ownership sections |
| passing-data.md, host-functions.md | keep, extend | add where imports are dispatched and tested |
| wasi.md | trim, retitle | preview 1 only; reference parts to features and nif |
| wasi-0-2.md, wasi-0-3.md | keep, extend | options translation table; 0.3 "do you need this" |
| components.md | keep, extend | export naming, worked example |
| http.md | keep | |
| streams.md | retitle | name clash with `stream<T>` |
| memory.md, gc.md | keep | internals; move pin/release to a user guide |
| snapshots.md | split | raw API first; adapter path to worker-contract |
| security.md | reorder | checklist first |
| tuning.md | rewrite short | mostly history and tables |
| features.md | split | lines 81-717 are records |
| upgrading.md | rename, extend or fold | covers 0.3 only |
| worker.md | move sections out | half of it is about the script worker |
| scripting, worker-contract, worker-reference, javascript, python, lua | keep | |
| compiled-tier.md | keep, trim | operator guide |
| architecture.md | keep, extend | the map |
| component-internals.md | keep, fix | the model internals page |
| worker-internals.md | rewrite in part | no module or tests table |
| design-notes.md | split | rationale, history and internals mixed |
| CONTRIBUTING.md | keep, extend | contributor front door |
| AGENTS.md | make thin | duplicates CONTRIBUTING; unchecked map |
| contributing/recipes, testing | extend | missing workflows and the suite map |
| contributing/measuring, nif, adding-an-instruction | keep | |
| test/audit/README.md | keep, fix | stale lines |
| bench/paths/README.md | trim | results to PERF.md |

## 5. Missing documents

`docs/start-here.md`, `docs/design-principles.md`, `docs/configuration.md`,
`docs/compiled-tier-internals.md`, `docs/contributing/fixtures.md`, and a
"Supported API" statement (a section of `start-here.md` or `architecture.md`,
see M12 and Q1).

## 6. Concepts that need a dedicated explanation

- **The error model**: what returns a value, what can raise, how a kind is
  chosen, and `wasm_error:capture/1` at the boundary. Today a user doc says
  "nothing raises", and only an elvis comment in `rebar.config` explains the
  internal throw-and-capture.
- **The module cache**: loaded once into `persistent_term`, capped, and
  limited to 50 loads a second. That limit is why "load once at startup" is a
  rule, and a request path that loads per request fails under load. Today it
  is only in the moduledoc.
- **Images and snapshots**: one definition, then core and component images,
  then the worker path.
- **The page budget and who frees memory** (keeper holders, arenas, images):
  a diagram in `memory.md`.
- **Leases, claims and holders**: three similar words in three subsystems.
- **Components for Erlang users**: lift and lower, the descriptors, export
  naming, the host resource table, subtasks.
- **The worker processes**: worker, guardian, runner, steward, manager and
  reaper, and why there are this many.
- **Fuel, reductions and deadlines**: work against time, with the BEAM
  scheduler explained once.

## 7. Navigation guide: area to modules to tests

This is the skeleton for `architecture.md` and `testing.md`. It names real
modules and suites.

| area | main modules | entry point | tests | doc |
| --- | --- | --- | --- | --- |
| Binary decode | `wasm_decode(_code/_simd/_gc/_atomic)`, `wasm_leb128` | `wasm:compile/2` | `wasm_spec_SUITE`, `wasm_decode_retain_SUITE`, `wasm_prop_SUITE` | adding-an-instruction |
| Validation | `wasm_validate(_code/_simd/_atomic)`, `wasm_types` | `wasm:compile/2` | `wasm_spec_SUITE` | adding-an-instruction |
| Text format, wast | `wasm_wat(_lex/_sexp/_num/_instr)`, `wasm_wast` | `wasm:compile({wat, _})` | `wasm_wat_SUITE`, `wasm_wat_lex_SUITE`, `wasm_wast_SUITE`, `wasm_annotate_SUITE` | none yet |
| Instantiate, link | `wasm_instance`, `wasm_table`, `wasm_global` | `wasm:instantiate/3` | `wasm_linking_SUITE`, `wasm_funcref_SUITE` | embedding, host-functions |
| Interpreter | `wasm_exec`, `wasm_num*`, `wasm_simd` | `wasm:call/3` | `wasm_spec_SUITE`, `wasm_num_SUITE`, `wasm_simd_SUITE`, `wasm_tailcall_SUITE`, `wasm_exception_SUITE` | architecture, "The path of a call" |
| Limits, errors | `wasm_limits`, `wasm_error` | the limits map | `wasm_budget_SUITE`, `wasm_trap_effects_SUITE`, `wasm_prop_SUITE` | none for `wasm_error` |
| Threads, atomics | `wasm_wait`, `wasm_decode_atomic`, `wasm_validate_atomic` | `memory.atomic.*` | `wasm_threads_SUITE` | features, Threads |
| GC proposal | `wasm_heap`, `wasm_decode_gc` | struct and array instructions | `wasm_gc_*_SUITE` | gc.md |
| Memory, page budget | `wasm_memory`, `wasm_keeper`, `wasm_engine` | `wasm_memory:new/1` | `wasm_resource_SUITE`, `wasm_shared_pages_SUITE`, `wasm_paged_memory_SUITE`, `wasm_memory64_SUITE` | memory.md |
| Compiled tier | `wasm_jit`, `wasm_core`, `wasm_code_slots`, `wasm_code_cache`, `wasm_jit_sup` | `wasm_jit:entry/3` | `wasm_core_SUITE`, `wasm_core_prop_SUITE`, `wasm_jit_lifetime_SUITE`, `wasm_jit_bounds_SUITE`, `wasm_code_slots_SUITE` | compiled-tier, new internals page |
| Snapshots | `wasm_snapshot(_owner/_file/_store)` | `wasm:snapshot/2`, `wasm:restore/3` | `wasm_snapshot_SUITE`, `wasm_component_snapshot_SUITE` | snapshots.md |
| Module and file cache | `wasm_module_cache`, `wasm_file_cache` | `wasm:load/1` | `wasm_module_cache_SUITE`, `wasm_file_cache_SUITE` | otp.md (to merge) |
| Application tree | `wasm_app`, `wasm_sup`, `wasm_subsup`, `wasm_store`, `wasm_lifetime` | application start | `wasm_lifetime_SUITE`, `wasm_worker_sup_SUITE`, `wasm_architecture_SUITE` | architecture |
| WASI preview 1 | `wasi_preview1`, `wasi_fs`, `wasi_path`, `wasi_net`, `wasi_sock`, `wasi_file_nif` | `wasi_preview1:imports/1` | `wasi_*_SUITE`, `wasi_nif_SUITE`, `wasi_net_escape_SUITE` | wasi.md, nif.md |
| Components | `wasm_component(_link/_types)`, `wasm_canon`, `wasm_resources`, `wasm_async`, `wasm_recipe` | `wasm_component:instantiate/2,3` | `wasm_component_*_SUITE`, `wasm_canon_prop_SUITE` | components, component-internals |
| WASI 0.2 | `wasi_preview2`, `wasi_p2_*`, `wasi_sock2` | `wasi_preview2:imports/0` | `wasm_wasi2_*_SUITE` (need the wasmtime fixtures) | wasi-0-2.md |
| WASI 0.3 | `wasi_preview3`, `wasi_p3_*` | `wasi_preview3:command/1` | `wasm_wasi3_p3_SUITE` | wasi-0-3.md |
| HTTP | `wasi_http(_h1/_h2/_listener/_transport)` | `wasi_http_listener:start/1` | `wasm_wasi2_http*_SUITE`, `wasm_wasi2_serve_SUITE` | http.md |
| Worker kernel | `wasm_script_worker`, `wasm_worker_adapter`, `wasm_script_v1`, `wasm_worker_fs`, `wasm_worker_images` | `wasm_script_worker:run/2` | `wasm_worker_kernel_SUITE`, `wasm_worker_SUITE`, `wasm_component_worker_SUITE` | worker-internals |
| Worker cleanup | `wasm_cleanup_manager`, `wasm_cleanup_steward(_sup)`, `wasm_worker_reaper` | internal | `wasm_cleanup_*_SUITE`, `wasm_worker_sup_SUITE` | CLEANUP_STEWARD.md |
| Language adapters | `wasm_javascript(_command)`, `wasm_python(_command)`, `wasm_lua`, `wasm_adapter_conformance` | `wasm_script_worker:start_link(Adapter, _)` | `wasm_worker_lang_SUITE`, `wasm_lang_SUITE` | worker-contract, the language pages |

## 8. Modules and subsystems that need better documentation

- `wasm_component`: its "To / Use" table leaves out snapshots, `prepare`,
  `start_async`, `pump`, `hold` and `source`; lines 1-840 have no section
  banner.
- `wasm_async`: no "Where things are" table; its 48 exports are in two
  unlabelled groups; all state lives in the process dictionary (235 calls
  over 36 keys, declared at 90-160) and nothing says why.
- `wasm` (the facade): one "calls" banner covers lines 456-1343, which hold
  the call protocol, GC root collection, destroy and snapshots; three
  `-doc false` internal entry points live on the public module.
- `wasm_jit`: one "compiling" banner covers lines 542-1332.
- `wasm_core`: "Inline memory access" (2343-3049, 706 lines, about 60
  functions) has no sub-banners.
- `wasm_exec`: the moduledoc is excellent. It should also say that about 24
  of its 33 exports are the ABI for generated code, and why the module stays
  one piece (the reason is now only in a `rebar.config` comment).
- The worker cleanup modules: which module owns capacity and the operator
  view while the migration is in progress (M8).
- `wasm_error`: no page, although 36 modules call it.

## 9. Modules hard to understand, with measurements

Lines are total and non-comment; exports; top-level functions.

| module | size | finding | primary problem |
| --- | --- | --- | --- |
| **M1** `wasm_component` | 2159 / 1620, 28 exports, 129 fns | facade, nested composition (541-615), async bridging, snapshots (840-1388, 548 lines), host boundary (1388-1949) and the host resource table, a per-process utility that WASI hosts call about 300 times. Its fan-in of 13 files comes mostly from that utility | module organisation |
| **M2** `wasm_instance` | 2096 / 1378, 49 exports in 14 groups | instantiation plus IR lowering and the peephole pass (774-998), snapshot capture leases (441-774), the per-instance ETS state, the name registry, compiled-tier bookkeeping, thread state commit. It has become the record-accessor hub for every subsystem (fan-in 11 modules, 17 suites) | module organisation |
| **M3** `wasm_async` | 2702 / 2167, 48 exports, 210 fns | 13 related sections (task frame, built-ins, copies, subtasks, the executor 1151-1441, fibers, cooperative threads 1909-2355, host ends), all sharing a process-dictionary frame | navigation |
| **M4** `wasm_script_worker` | 2264 / 1596, 22 exports, 139 fns | the code of three processes (server 501-1116, guardian 1202-1547, runner 1796-2033) plus restore-ahead, mounts and channels; the moduledoc table already solves navigation | module organisation (low) |
| **M5** `wasm_component_link` | 1793 / 1352 | the name hides that it is also the component decoder that `wasm_component:decode` uses; export names are parsed twice (`wasm_component:export_names` and `comp_export`) | naming |
| **M6** `wasm_core` | 3049 / 1920, 17 exports, 157 fns | "core" reads as "the core runtime" and clashes with the Component Model's "core module"; it is the code generator. `module/4..10` and `forms/5..8`: only `module/10` is used by `wasm_jit` | naming, then module organisation |
| **M7** the compiled tier as a whole | `wasm_jit` 1548, `wasm_core`, `wasm_code_slots` 1019, `wasm_code_cache` 504 | you cannot tell from the names which one decides, generates, holds slots or caches on disk; "jit" names what the docs call "the compiled tier" | naming |
| **M8** cleanup and lifetime | `wasm_worker_reaper` 1698 / 1190, `wasm_cleanup_manager`, `wasm_cleanup_steward(_sup)`, `wasm_lifetime` 55, `wasm_keeper` | five metaphors and two prefixes for related jobs. Capacity and the operator view exist in both the reaper and the manager (the manager's moduledoc says they "arrive with the stages that route the guardian through the manager"). This is a migration in progress, not a defect | architecture |
| **M9** sockets | `wasi_sock`, `wasi_sock2`, `wasi_net` | `wasi_sock2` breaks the `wasi_p2_*` / `wasi_p3_*` convention and is used by 0.3 as well | naming |
| **M10** `wasi_preview1` | 2543 / 1748, 6 exports | the `handle/5` dispatch is fine, but sockets take about 660 lines (26%), including the non-standard WasmEdge extension (808) | module organisation (minor) |
| **M11** `wasm` facade | 1400 / 920, 34 exports | navigation only (see section 8); 48 suites call it | navigation |
| **M12** public vs internal API | all 94 modules on hexdocs | no `-moduledoc false` anywhere; only the "Workers" group is marked supported; internals like `wasm_exec` (31 `-doc`), `wasm_instance` (40) and `wasm_async` (47) are published as if they were API | documentation, navigation |

Coherent despite size, leave as they are: `wasm_exec` (2569 lines; the
interpreter and the generated-code ABI belong together, and
`AGENTS.md` warns that `run/3` is performance critical), `wasm_keeper`
(1526; one authority, `handle_call` is a dispatch), `wasm_heap` (1476; facets
of one store), `wasm_validate_code` and the decoders (dispatch tables).

## 10. Unusually large functions

Most of the longest functions are opcode or call dispatch tables, one clause
per case, and are readable. Those that are single long clauses or
deeply nested are worth a look when someone next changes them:

| function | approx. lines | kind |
| --- | --- | --- |
| `wasi_preview1:handle/5` | 815 | dispatch, fine |
| `wasm_exec:run/3` | 646 | the interpreter loop, fine; do not touch without realbench |
| `wasm_validate_code:instr` | 550 | dispatch, fine |
| `wasm_core:instr` | 448 | dispatch, fine |
| `wasi_p2_sockets:sockets/1`, `wasi_http:http/1`, `wasi_p2_filesystem:filesystem/1`, `wasi_preview2:io` | 222, 219, 146, 109 | one function returning the whole import table of an interface; readable, but a reader looking for one method must scroll; a per-method index in the moduledoc would help |
| `wasm_keeper:handle_call/3` | 202 | dispatch, fine |
| `wasm_async:builtin_1/2` | 161 | dispatch, fine |
| `wasm_component_link:step/2` | 134 | a long dispatch over link steps |
| `wasm_instance:build/6` (209) | at least 80 | single clause |
| `wasm_script_worker:loop/1` (1330) | about 75 | a receive dispatch |
| `wasm:invoke_at/6` (554) | at least 69, 3 levels | mostly comments; the call protocol |
| `wasm_core:dispatch_fn/4` (1721), `invoke_fn/4` (805) | about 66 each | verbose `cerl` construction |
| `wasm_jit:generate_1/5` (803) | about 65 | single clause |
| `wasm_async:owner_side/1` (1729) | short, 5 levels deep | the deepest nesting found |

## 11. Contributor workflows ("If you want to...")

`recipes.md` already covers: a preview 1 syscall, a 0.2 interface, an
instruction, an adapter, an option, memory, the tier, dispatch, an HTTP
transport, debugging a trap or a worker request, a module, a page, a speed
claim, a release. Add, each pointing to real places:

- **Add a WASI 0.3 interface**: `wasi_preview3`, `wasi_p3_*`,
  `wasm_wasi3_p3_SUITE`, and the rule for keeping 0.2 and 0.3 in step.
- **Add a canonical or async built-in**: the opcode in
  `wasm_component_link:canon/1`, the behaviour in `wasm_async:builtin_1/2`,
  `scripts/build-wat-component-fixtures.sh`,
  `wasm_component_async_abi_SUITE`, `wasm_component_wast_SUITE`.
- **Change the worker kernel**: the three processes in
  `wasm_script_worker`, `wasm_adapter_conformance`, the fake adapters in
  `test/support/`, `CLEANUP_STEWARD.md` (today one sentence,
  `recipes.md:56-57`).
- **Change the snapshot format**: `wasm_snapshot_file` (`format_version/0`,
  `image_abi/0`, bumped by hand like `wasm_jit`'s `?ABI`),
  `wasm_snapshot_SUITE`.
- **Add or change an error value**: `wasm_error` (`malformed/2`,
  `capture/1`, `add_context/2`), how to choose class and kind,
  `wasm_prop_SUITE`.
- **Bump an upstream pin**: `scripts/fetch-suites.sh` (delete the directory
  first, or the change does nothing), `wasm_spec_manifest:core/0`, the
  baselines in `wasm_spec_SUITE`; `scripts/build-wasmtime-p2.sh` and its CI
  cache key.
- **Rebuild or verify a fixture**: `test/fixtures/lang/*.md`, the `.sha256`
  files, `scripts/verify-fixtures.sh`, `build-snapshot-fixtures.py`.
- **Move to a new OTP release**: the `no_ssa_opt` note
  (`design-notes.md:556-561`), `UPSTREAM-OTP.md`, `OTP` in `ci.yml:12`, the
  tag in `nif.md:70`.
- **Add or upgrade a dependency**: `rebar.lock` (the CI cache key),
  `scripts/audit-deps.sh` and the audit workflow, the h1/h2 libraries.
- **Debug a WASI capability refusal**, and **debug a failing CI job** (which
  jobs skip without fixtures, which fail).
- **Add an application setting** (not a limit): app env against instantiate
  options, and where `configuration.md` lists it.
- **Replace an implementation behind a boundary** (a WASI backend, an HTTP
  transport, a worker adapter): the behaviours that exist
  (`wasm_worker_adapter`, the HTTP transport, the `wasi_fs` backend) and their
  conformance tests.

## 12. Diagrams and examples that would help most

1. The "what do I use" decision diagram (start-here).
2. The compiled-tier lifecycle: interpreted, hot, compiling, loaded in a
   slot, released, with the stamp and purge rule.
3. Memory ownership: images, page table, arenas, keeper holders, and who
   frees what.
4. One view of the worker with its cleanup and supervision: worker, guardian,
   runner, steward, manager, reaper.
5. How a component's shape picks its instantiate path: single core, linked
   cores, composed.
6. The `wasm` application's own process tree beside a user's pool (otp page).
7. CI jobs, the fixtures each needs, and what skips without them.
8. Script to fixture to suite.
9. Worked examples: WIT to descriptor to `call/4`; an error value matched on
   its kind; the preview 1 to 0.2 options translation.

## 13. Questions for the maintainer

1. **Supported API.** Which modules and exports are the supported core and
   component API? Should internals get `-moduledoc false`, or a hexdocs group
   named "Internal"?
2. **Where the plan lives.** Is `test/audit/` the right home for this review
   and the next ones, and should design records (`CLEANUP_STEWARD.md`,
   `REVIEW.md`) stay there or move to `docs/`?
3. **The error promise.** Should "nothing raises" become "guest input never
   raises", or should the raising and bare-tuple cases become error values?
4. **Cleanup migration.** Will `wasm_cleanup_manager` take over the reaper's
   capacity, operator view and journal? What is the end state?
5. **Milestone M6** (`wasm_instance.erl:1658`): what is it, and is it still
   planned?
6. **AGENTS.md.** Should it shrink to agent rules plus links, and should
   `wasm_architecture_SUITE` check its source map?
7. **The check command.** `make check` or `rebar3 check` (which has no lint)?
8. **Compile units.** Is it four (`MAX_SHARDS`) or two? The docs disagree.
9. **`test/sys.config`** is named in `rebar.config:50` but is not in the
   tree. Intended?
10. **Upgrading notes.** One section per breaking version, or fold them into
    the CHANGELOG?
11. **`wasm_recipe`** is in `src/` but nothing in the runtime calls it, only
    its suite. Does it stay?
12. **The host resource table.** Should it move out of `wasm_component`
    (into `wasm_resources` or its own module)? And why does composition live
    in `wasm_component` while core linking lives in `wasm_component_link`?
13. **Names.** Are renames acceptable (`wasm_core` to a name that says code
    generation, `wasi_sock2` to the `wasi_p2_*` convention)? Each would be a
    breaking change for anyone calling them, even though they are internal.
14. **`wasm_core:module/4..9`.** Are the shorter arities kept only for
    tests?
15. **`wasm_lifetime`.** Is it a rule that every spawned helper process goes
    through it?

## 14. Suggested order

Each step is one pull request, one at a time, each merged before the next.

1. **Stale and misleading facts** (section 0). Small, no structure change,
   and two of them are visible on hexdocs. *Suggested as release-blocking.*
2. **Front doors**: the short README with the installed API,
   `start-here.md` replacing `docs/README.md`, `introduction.md` and
   `what-you-get.md`, CONTRIBUTING as the contributor door, AGENTS.md thin
   (after Q6). *Suggested as release-blocking, because hexdocs is published
   with the release.*
3. **Navigation**: the extended map in `architecture.md`, the area-to-suites
   map and environment variables in `testing.md`, and `configuration.md`.
4. **Concepts**: `design-principles.md`, the error model (after Q3), the
   module cache, one definition each for image, profile and lease.
5. **Move the records out of the guides**: `features.md`,
   `design-notes.md`, `tuning.md`, `bench/paths/README.md` results, the
   history paragraphs.
6. **Split and merge the guides**: snapshots, wasi, embedding with otp,
   worker with scripting, streams retitled.
7. **Internals pages**: `compiled-tier-internals.md`, the worker-internals
   rewrite, component-internals fixes, and the moduledoc tables and section
   banners for `wasm_component`, `wasm_async`, `wasm`, `wasm_jit` and
   `wasm_core`.
8. **Recipes** (section 11) and `fixtures.md`.
9. **Only then, code organisation**, each its own pull request and only on
   the maintainer's decision: the host resource table out of
   `wasm_component` (M1), IR lowering out of `wasm_instance` (M2), renames
   (M5-M7, M9), the cleanup migration end state (M8). Steps 1-8 make the
   boundaries visible first, so each of these is a smaller, safer change.

## What this release fixed

The maintainer chose to fix the documentation in full before the release,
in one pull request with one commit per step. No runtime behaviour changed:
every source file the pull request touches has the same code tokens as
before, only its docs and comments differ.

| step | what was done |
| --- | --- |
| 0, stale facts | all fixed, except the "milestone M6" comment (Q5) |
| 1-2, structure and front door | `README.md` is one screen with the installed API; `docs/start-here.md` replaces `docs/README.md`, `introduction.md` and `what-you-get.md`, with the decision table, three reading paths and the Supported API; internal modules are in hexdocs groups named "Internals: ..." (Q1) |
| 3, audiences | as proposed |
| 4, verdicts | as proposed; `otp.md` merged into `embedding.md`; `upgrading.md` is "Upgrading", one section per breaking release (Q10) |
| 5, missing documents | `start-here.md`, `design-principles.md`, `configuration.md`, `compiled-tier-internals.md`, `map.md`, `contributing/fixtures.md`, and `test/audit/CONFORMANCE.md` for the conformance history |
| 6, concepts | the error model is stated precisely in `design-principles.md`, with the host-side exceptions listed (Q3); one definition each for image, profile and lease |
| 7, navigation | `docs/map.md` holds the source map and the area table; `wasm_architecture_SUITE` now fails when a module is missing from it; AGENTS.md links to it (Q6) |
| 8, module docs | "Where things are" tables for `wasm_component` and `wasm_async`, banners in `wasm`, `wasm_jit`, `wasm_core`, `wasm_component`; `wasm_exec` and `wasm_error` say what they are for |
| 9-10, hard modules, large functions | documented, not changed: code organisation is left for later (step 14.9) |
| 11, recipes | all added |
| 12, diagrams | all drawn except the CI jobs and the script-to-fixture graphs, which became tables in CONTRIBUTING and `fixtures.md` |
| 14, order | steps 1-8 done; step 9 (code organisation) left open |

Q8 is answered from the code: an automatic split makes at most two units
(4,096 functions a unit, requests over 8,192 refused); four (`MAX_SHARDS`)
is reached only through the `compile_shards` limit.

### Still open

Questions Q2, Q4, Q5, Q7, Q9 and Q11 to Q15 above are still open. Writing
the documentation found these as well, none of them changed:

- **A tactic in the limits map.** `compile_shards` forces how a compile is
  split (`wasm_jit.erl`, `shard_count`), against the rule that options never
  select a tactic. It is not part of the supported API.
- **`compile` against `loader`.** `wasm_component:instantiate/3` takes
  `loader => load | compile` and picks the module cache only while the
  application runs. The `run_command` and `run_serve` runners of
  `wasi_preview2` and `wasi_preview3` take `compile => boolean()` and answer
  `cache_unavailable` without the application. The docs state both.
- **The cleanup migration.** `wasm_cleanup_manager:admit/1` and `release/1`
  are called by nothing in `src/`; the reaper refuses with
  `cleanup_saturated`. `CLEANUP_STEWARD.md` has the manager granting every
  job slot; the code has two separate counts (Q4).
- **Why `wasm_async` keeps its state in the process dictionary.** Nothing
  says why. The docs now give the reason the code implies: the built-ins
  are host functions in the owning process and return only results.
- **Errors.** A bare `~"unit"` passed for a variant answers `malformed`,
  `internal`, with a stack trace, not a kind of its own.
  `wasm_script_worker:stop/1` exits `noproc` on a dead worker, unlike `run`,
  `submit`, `await` and `cancel`.
- **Tests.** No suite tests the `{Module, Function}` host import form.
  `wasm_wasi2_async_SUITE` never runs in CI (it needs
  `p2_cli_invoke_async`, and its skip ignores
  `WASM_REQUIRE_WASMTIME_FIXTURES`). One case of `wasm_module_cache_SUITE`
  fails instead of skipping on a clone without `qjs.wasm`. The Tests job
  installs neither `wasm-tools` nor `wasmtime`, so the cases that need them
  skip there. The `python_metered` and `python_compiled` groups of
  `wasm_worker_lang_SUITE` are not in `all/0`.
- **Exports nothing calls.** `wasm_exec:check_depth/2`, `table_func/3` and
  `init_state/4` are exported, but only `wasm_exec` itself calls them.
- **Settings.** The `gc_*` thresholds are documented in `gc.md` but marked
  internal in `configuration.md`, because no option may select a collection
  strategy. The snapshot file ceilings are explained only in
  `wasm_snapshot_file`, an internal module. A snapshot format bump breaks the
  committed `pager-0.8.0.img` fixture; the recipe says to update both and
  note it in Upgrading.

## Before 0.10.1

Reviewed on `main` at `b0d4a6f`, 2026-11-18. Since 0.10.0 two pull requests
merged: #126 refuses a NUL byte in every WASI path, and #127 checks an
existing upstream checkout against its pin. Both changed the docs they
touch (`security.md`, `fixtures.md`, the pin recipe). The check found two
gaps, both fixed in the release:

- `docs/map.md` did not name the new `wasi_nul_path_SUITE`.
- `docs/contributing/testing.md` said `wasm_scripts_SUITE` needs `make`
  only; its new cases need `git`, and `wasi_nul_path_SUITE`'s native group
  needs the NIF.

Nothing else is new. The open items above are unchanged.

## Before the release after 0.10.1

Reviewed on `main` at `9e7f556`, 2026-11-19. Since 0.10.1 six pull requests
merged, all from one code review: #129 (three validation defects), #130 (one
graph parse per prepare), #132 (a race in the conformance kit), #133 (shared
staging and decoding in the adapters), #134 (linear text parsing, real
queues) and #135 (documented OTP APIs). No module was added or removed: 94
modules, about 60,200 lines, 102 suites.

**What is already right.** Every function these PRs removed or renamed is
gone from the docs: `parse_types/1`, `derive/1`, `current/2`, the adapters'
own `stage_all/2`. The moduledocs that name functions pass
`wasm_architecture_SUITE`. `wasm_script_v1` documents its new shared steps
and stays internal, so `worker-contract.md`, written for adapters outside
this repository, rightly does not mention them. The rule on OTP APIs is now
stated once with its two exceptions (AGENTS.md), enforced by
`only_documented_otp_calls_are_made`, and pointed to from CONTRIBUTING.md
and the upgrade recipe. The new fixtures `latelift` and `latedtor` come from
`scripts/build-wat-component-fixtures.sh`, which `fixtures.md` already
names for that directory.

**Found, small, fixed in this release.**

- `docs/component-internals.md:34` says `wasm_component_types` holds "the
  signatures read from the type section". Reading one type section was the
  defect #129 fixed: lifts and destructors are now resolved in the whole type
  space (every type section, import and alias). The line should say so.
- `test/audit/PERF.md`, "Documented OTP APIs", says CPython's whole module
  "did not reach `split/2` in the probe". The reason is known: it defines
  10,586 functions, over the 8,192 at which a compile is refused before
  anything is lowered (`compiled-tier-internals.md`, "The compile limits").
  The record should say that, not leave it as a gap.

**Found, a question for the maintainer.**

- **Q16. Where gates are measured.** `measuring.md` asks for a load average
  below 8. This machine ran at 30 to 190 through this cycle. Three gates
  could not be resolved and were recorded as they stood: instantiation in
  #130 (null run up to 1.09), one waiter on the cleanup manager in #134 (null
  run 1.07, pairs up to 1.45), and `prim_file` in #135 (null run 0.65 to
  1.16). Each record says so, and nothing was redefined. Should gates move to
  a quieter machine or a CI runner, so that a 3% gate can pass or fail on
  its own numbers?

  *Answered:* yes, gates run on a quieter machine from now on. None of the
  three needs a re-run for this release. #130 changed preparation, whose
  gates passed in both runs; instantiation reads the same prepared data as
  before. #134 adds one `queue:in/2` and one `queue:out/1`, nanoseconds, to
  a path that starts a process. #135 kept `prim_file`, so nothing changed;
  a quieter run matters only if moving to `file` comes up again.

**Grew, no new finding.** `wasm_component_link` (1,792 to 1,847 lines) now
has readers that take either the bytes or a parsed graph (`parsed()`),
which is what lets `prepare/1` parse once. This adds to M5: the module is
the component decoder as well as the linker, and the name still does not
say so. `wasm_script_v1` grew from 230 to 307 lines with the shared steps,
which is where they belong. The other touched modules changed by under 50
lines each.

**Still open, unchanged.** Every item under "Still open" above, and questions
Q2, Q4, Q5, Q7, Q9 and Q11 to Q15. The CPython groups of
`wasm_worker_lang_SUITE` are still outside `all/0`; this cycle ran them by
hand for #133, and all 91 cases passed.

## Before the release after 0.10.2

Reviewed on `main` at `cc125d6`, 2026-11-19. Since 0.10.2 three pull requests
merged: #138 (`wasi:nn`: the host and the backend behaviour), #139 (WASI 0.3
components built with cooperative threads) and #140 (`wasi:nn`: a model from
bytes under a grant, and tests from the interface and from wasmtime). One
module was added, `wasi_nn`: 95 modules, about 61,000 lines, 105 suites.

**What is already right.** `wasi_nn` has its level in `architecture.md`, its
row and its area in `map.md`, an `ex_doc` group, a line in the supported API
and in the extension points of `start-here.md`, a grant row and an interface
row in `wasi-0-2.md`, a paragraph in `security.md`, a recipe, and a guide of
its own, `wasi-nn.md`, which defines its five words before it uses them, says
which engines fit, and says what its tests do not prove. The two new suites
are in `testing.md`, `fixtures.md`, `CONTRIBUTING.md` and the CI job.
Cooperative threads are in `component-internals.md`, `features.md` and
`map.md`. The changelog has both under "Unreleased", in plain words.

**Found, small.** N1 to N4 are pages a reader looks at first and that do not
know `wasi:nn` exists. N5 and N6 are claims of the guide no test backs.

- **N1. `features.md` has no row for `wasi:nn`.** It is the page that says
  what is implemented and how each part is checked. It needs a row, and a
  short section like the one for preview 1: what is served, what is not
  (a model loaded by the host from a path, streaming, the older
  `wasi_ephemeral_nn` form), and the two suites.
- **N2. `README.md` does not mention it.** The second paragraph lists the
  Component Model and WASI 0.1, 0.2 and 0.3. A reader looking for inference
  finds nothing. One clause, and no more: the README is an entry, not a list.
- **N3. The module doc of `wasi_preview2` has a table of interfaces without
  `wasi:nn`.** `recipes.md` sends a contributor to that table.
- **N4. `component-internals.md` names "who uses" the host resource table
  and leaves `wasi_nn` out**, and its "Where to add things" says a host
  import that returns a resource must provide its `[resource-drop]`. That is
  half of it. A component whose entry core imports only host names drops
  through that import; a linked one, which is every `wasm32-wasip2` build,
  drops through `canon resource.drop`, which calls the instance's
  `resource_closer`. A host module must free in both. `wasi_nn` was written
  from this page and missed the second route until a test found it. The page
  should say it in the place a contributor reads.
- **N5. The guide says the `nn` option works with "the WASI 0.3 runners".**
  It should: `wasi_preview3:command/1` merges the 0.2 map, and its runner
  uses the 0.2 closer. No case runs a 0.3 component that imports `wasi:nn`.
  Either add one case or say "0.2" until one exists.
- **N6. The guide says a component that imports `wasi:nn` cannot be captured
  in a snapshot.** That follows from `snapshot_hooks/0` not declaring the
  interface, and from the handles having no origin. No case asserts it, and
  the table of refusals in `snapshots.md` names files and sockets only. One
  case, and one more example in that table.

**Found, worth doing but not small.**

- **N7. The guide's code is parsed, never run.** Its three Erlang blocks bind
  a `Bin` the reader does not have. Every other feature a user starts from
  has a page under `docs/examples/` that `wasm_docs_SUITE` executes. An
  example page, "Run a model from a component", can run for real: the
  `nncommand` component is committed, and a ten-line backend written on the
  page stands in for an engine. It is also where a diagram belongs: guest,
  host, backend, and which of the three holds the tensor.
- **N8. `start-here.md` has no path for it.** The table "what you have, what
  to read" sends a reader with a component to `components.md` and
  `wasi-0-2.md`. A reader who has a model and wants a guest to call it has
  no row.

**Found, questions for the maintainer.**

- **Q17. Which version.** `wasi:nn` is a new interface and a new behaviour,
  and nothing breaks. By the rule the changelog has followed, that is
  0.11.0, not 0.10.3. Confirm.
- **Q18. Naming a backend.** The guide tells a reader to bring a backend and
  names none. `erllama_wasi_nn` exists (erllama, pull request 81, not
  merged, and not on Hex until this release is). Name it in the guide now,
  as "the backend for llama.cpp", or wait until it is published?
- **Q19. The interface is a release candidate.** The host serves
  `wasi:nn@0.2.0-rc-2024-10-28` and answers any other candidate under the
  same names. The guide says so in its notes. Should `wasi_nn` be marked
  as able to change in the supported API table until the interface is
  stable, so that a change upstream is not a breaking release here?

**Decided, 2026-11-19.** N1 to N6 and N8 are fixed before the release, in
the pull request that carries this section. N7, the example page that runs,
waits. Q17: the release is 0.11.0. Q18: the guide names `erllama_wasi_nn`,
links to its repository and says it is in progress. Q19: `wasi_nn` is marked
a release candidate in the supported API table, the extension points, the
guide, `features.md`, the module doc and the changelog.

N5 was settled by a case, `the_wasi_3_runner_takes_the_grant`: the 0.3
runner serves the grant to the commands it runs. No 0.3 guest that imports
`wasi:nn` exists, and the guide now says which runner takes the key and no
more. N6 by `a_component_that_imports_nn_is_not_captured`.

**N7, done after the release.** `docs/examples/run-a-model.md` is an
example page `wasm_docs_SUITE` runs: it loads `examples/nn_upper.erl`, the
smallest backend, grants a model to the committed `nncommand` component and
shows the answer, then shows what a missing grant does. It has the diagram
of who holds what. `wasm_examples_SUITE` compiles the backend, runs it, and
fails when the page and the file differ. Nothing from this section is open.

**Grew, no new finding.** `wasm_async` went from 2,743 to 2,953 lines with
the cooperative threads of #139: it is still the largest module after
`wasm_exec`, and the open item on why it keeps its state in the process
dictionary stands. `wasi_nn` is 525 lines with one responsibility, of which
about 130 are the module doc, the types and the callbacks; it needs no
split. `wasm_wasi2_nn_SUITE` is 544 lines, of which the last 60 parse the
upstream WIT file; if a second suite needs that parser it moves to
`test/support/`.

**Still open, unchanged.** Every item under "Still open" above, and questions
Q2, Q4, Q5, Q7, Q9 and Q11 to Q15.

**Suggested order.** N3 and N4 first: they are a few lines each and N4 is
the one that cost time. Then N1 and N2. Then N5 and N6, a case each. N7 and
N8 together, since the example page is what the new row points to. Nothing
here needs a source change outside module docs and tests.

## Before 0.11.1

Reviewed on `main` at `9126c8f`, 2026-11-19. Since 0.11.0 one pull request
merged, #143: the example page for `wasi:nn` that N7 asked for, with
`examples/nn_upper.erl` and two cases in `wasm_examples_SUITE`. Nothing in
`src/` changed: 95 modules, 105 suites.

**What is already right.** The page is in the example chain (it follows
"Use a component resource" and is now the last), in both lists of
`rebar.config`, and linked from the top of the guide. `start-here.md` and
`map.md` say `examples/` holds three demonstrations, and `features.md` says
the third is a backend and not a guest. The page states what the component
does when its model is not granted as the suite observed it: a trap, not an
exit code.

**Found.** Nothing new.

**Still open, unchanged.** Every item under "Still open" above, and questions
Q2, Q4, Q5, Q7, Q9 and Q11 to Q15. The three blocks of `wasi-nn.md` itself
are still parsed and not run; the example page is where a reader runs them.

## Before the release after 0.11.1

Reviewed on `main` at `6b1e578`, 2026-11-26. Since 0.11.1 ten pull requests
merged, from an outside performance review of ab4e636: #145 (where a cold
compile spends its time, no source change), #146 (leaving hand-picked
functions uncompiled, recorded only), #147 (one validator clause per scalar
instruction), #148 (one-byte immediates in the decoder loop), #149 (a 64 KiB
translation-cache entry on memory with no image, ABI 16 to 17), #150
(a misaligned flat list refused), #151 (`list<u32>` in blocks), #152
(`memory.copy` by words and blocks), #153 (the NIF build skipped when
nothing changed) and #154 (WAT type declarations in linear time). Still 95
modules, about 61,200 lines; 107 suites, two more:
`wasm_validate_scalar_SUITE` and `wasm_decode_immediates_SUITE`.

**What is already right.** Every change has its `PERF.md` section with the
gates written before measuring, its raw files, and, where something was
dropped or rejected, an `ATTEMPTS.md` entry. The two new suites are in the
decode and validation rows of `map.md`. `compiled-tier-internals.md`
describes the cache as it now is: `cached/9`, `tag_bindings/3`, a block of
64 KiB or 4 KiB, one shift passed to the miss functions. `nif.md` has a
section on when the library is rebuilt. Each new arm has its own section in
`bench/paths/README.md`. No page describes the old behaviour: the 4 KiB
pages the docs still name are the page table of a restored memory, which is
still 4 KiB. Every changelog entry says what changed for a user, and the
generated-code ABI change says that cached code is compiled again once. No
module grew out of proportion: the largest change is `wasm_memory`, 1,339 to
1,411 lines.

**Found, small.**

- **P1. `memory.md` says less than it should about the cache.** Its
  paragraph says the cache holds "page translations" for restored memory.
  It now covers a 64 KiB block on a memory with no image, which is most
  memories and where the speed-up is. One sentence, and the link it already
  has.
- **P2. The table of arms at the top of `bench/paths/README.md` has no row
  for `ssaprofile`, `compilephases`, `listbench` or `copybench`.** Each has a
  section further down; a reader looking for an arm starts at the table.
- **P3. `watbench` has a row and no section.** Every other arm added this
  cycle has one, with the commands; its own module doc has them, and the
  section should say that `corpus` needs `wasm_wat_SUITE` on the path to
  include the suite's inputs, which silently changes the input count if it is
  missing.
- **P4. The WAT entry in the changelog describes the implementation.**
  "builds the type list in linear time and looks up inline function
  signatures by their first matching type" is how, not what it means. The
  rule is plain words and no implementation: "Parsing a text module with
  thousands of type declarations no longer slows down with the square of
  their number; ordinary modules parse as fast as before."

**Found, worth doing before the release.** The measuring protocol learned
four things this cycle that live only in `PERF.md` sections, where the next
contributor will not look first.

- **M1. Which load average, and waiting on the one you check.**
  `measuring.md` says "start below 8, and redo a run that ends above it". It
  does not say which average. The harnesses record the 5-minute one; a driver
  that waited on the 1-minute one launched short runs while the 5-minute one
  was still near 25, and every one of them was discarded. One sentence:
  name the 5-minute average and say the driver waits on the value it checks.
- **M2. Time the public call.** `wasm:compile/1` sets a heap floor before it
  decodes; an arm that called the decoder and validator directly reported a
  69% validation slowdown that the public call does not have, and an 18 to
  28% validation gain that is 3 to 4% through it (#147's record carries the
  correction). The rule: time the call a user makes, and take phase times
  from inside that same call, never minimums from different rounds added
  together.
- **M3. The gate rule every change here used is not written down in the
  guide.** Six pairs per ordering, a null set first between 0.95 and 1.05,
  three failed nulls make a result inconclusive, the decision on the median
  of the paired ratios in each ordering, one-sided limits, and a pair that
  gives up on load rerun under the same rule before a verdict. It is in
  `bench/paths/README.md` under `revision_set` and in every `PERF.md`
  section, not in `measuring.md`, which is the page AGENTS.md calls "the only
  statement of it".
- **M4. Check a driver's acceptance test before a long run.** Two driver
  bugs this cycle threw away hours: a crash check that matched the compile
  counters' `failed => 0` in every healthy run, and a pattern that lost its
  escape. Each was caught by feeding the check one healthy, one failed and
  one hot record. One line in `measuring.md`.

**Found, a record that lives outside the repository.** The plan behind these
pull requests deferred four pieces of work, each with what would reopen it.
Only one is in the repository (`ATTEMPTS.md`, "Leaving QuickJS's parser out
of the compiled set"):

- **D1.** Choosing the compiled set by exclusive interpreted work, with the
  gates already written: frozen selector, cold compile at most 0.90 on a
  declared target, warm and profiled-interpreted execution at most 1.03,
  first request to first compiled response at most 1.03.
- **D2.** Placing shards by call edges and caching a whole shard set (reopen
  with a profile showing cut edges take more than 5% of warm time).
- **D3.** Looking up a cached artifact before `unit/2` prepares the compile
  (reopen if that preparation is more than 10% of a restart's time to the
  first compiled call).
- **D4.** Compiling functions that become hot after the first compile (needs
  a two-phase guest).

They belong in `ATTEMPTS.md`, "Open, and each a decision rather than a task".
D4 was already there as "Multiple shards per module"; it gains its reopening
condition rather than a second entry.

**Questions for the maintainer.**

- **Q20. Which version.** Nothing in the supported API changed. Cached
  compiled code is rebuilt once (ABI 17), and a guest that passes a
  misaligned list as flat values now traps, as the Canonical ABI requires,
  where it was read. By the changelog's rule so far, performance and fixes
  are a patch: 0.11.2. Confirm, or 0.12.0 because of the refusal.
- **Q21. An Upgrading note for the refusal?** Upgrading has one section per
  breaking release. If a refusal of a guest that broke the ABI counts as
  breaking, it needs a section; if not, the changelog entry is enough.

**Still open, unchanged.** Every item under "Still open" above, and
questions Q2, Q4, Q5, Q7, Q9 and Q11 to Q15.

**Decided, 2026-11-26.** P1 to P4, M1 to M4 and D1 to D4 are fixed before the
release, in the pull request that carries this section. Q20: the release is
0.11.2. Q21: the changelog entry is enough; no Upgrading section.

**Suggested order.** P1 to P4 and M1 to M4 together: they are documentation
only, in `memory.md`, `measuring.md`, `bench/paths/README.md` and the
changelog. D1 to D4 in the same pull request, in `ATTEMPTS.md`. Then the
release, once Q20 and Q21 are answered.

## Before 0.12.0

Reviewed on `main` at `34e5e34`, 2026-11-26. Since 0.11.2 one pull request
merged: #157, the actor API (`wasm_actor`, `wasm_actor_registry`,
`docs/actors.md`) and a fix to `wasm_component:prepare/1` that brought a
linker fix with it. Now 97 modules, about 61,700 lines; 108 suites, one more:
`wasm_actor_SUITE`.

**What is already right.** The guide is task-shaped: the contract, how to
start one under a supervisor, what `ok` from a send promises and what it does
not, what to do with `full` and `closed`, and what a trap does. The module
doc says the same in reference form. Both new modules have their level in
`architecture.md`, a line in `map.md` and an `ex_doc` group; `wasm_sup` and
`architecture.md` draw the new subsystem in the supervision tree; the actor
table is in `wasm_store`'s list; the fixture has its source, its build step
and its row in `fixtures.md`; `start-here.md` has a row for the case. The
changelog says there is nothing to upgrade. Sizes are in proportion:
`wasm_actor` is 375 lines and 61 clauses beside `wasm_instance_worker`'s 281
and 29, and the registry is 70.

**Found, small.**

- **P5. Only two pages lead to actors.** A reader reaches `actors.md` from
  the table in `start-here.md` or from `map.md`. The pages where someone
  decides how to hold an instance do not mention it: `worker.md`, "Decide
  whether you need one" (a guest that keeps its state between messages is
  the case a worker does not cover), `concepts.md`, "Put an instance in its
  own process" and the glossary, `components.md`, "Instantiate one component
  many times" and "Read this next", and the README's first paragraph, which
  names workers. One sentence or link each. Primary problem: navigation.
- **P6. `recipes.md` has no recipe for actors.** The Workers line lists the
  adapter, the kernel and a worker request. A recipe would name the two
  modules, the suite and the page, and the three rules a change must keep:
  the name is registered only after the queue exists, the counter goes up
  before the capacity check, and a restarted registry watches every row
  again. Primary problem: navigation.
- **P7. One sentence of the changelog claims more than was shown.** The fix
  entry ends "each function such a component exports is matched to the
  cleanup and allocator its own definition names". The suites show it for
  components that `prepare/1` used to refuse, which took the name-based path
  on 0.11.2 and were right there. No component is shown that 0.11.2 matched
  wrongly. Either drop the sentence or keep it with that scope (see Q22).
  Primary problem: documentation.
- **P8. `components.md` says `prepare/1` returns the errors `instantiate`
  would.** A comment in `prepare/1` says a built-in its parser does not know
  still fails the prepare, while the unprepared path tolerates a graph it
  cannot read in several places (`validate_lifts/3`, `async_builtins/1`).
  Whether the unprepared path then succeeds on such a component has not been
  checked. See Q23. Primary problem: documentation.

**Found, in the code.**

- **C1. The component function index space is rebuilt by eight separate
  folds.** `alias_step/2`, `cfe_step/2`, `lb_step/2`, `lift_types/1`,
  `index_step/2`, `step/2` and `export_funcs_step/2` in
  `wasm_component_link` (1,902 lines, 341 clauses), and `compose_step/2` in
  `wasm_component`, each count the same items in the same order. That is how
  a function export came to be counted in none of them: the fix touched
  seven. The instance index space has the same shape and is counted in two
  of the folds that track instances (`export_funcs_step/2` and
  `compose_step/2`); `step/2` counts only imported instances in `n_pi`. No
  page says what the index spaces are: `component-internals.md` does not
  use the words. Recommended now: a short section there on the rule (every
  import, alias, definition and export takes the next index of its sort, in
  section order) and the folds that apply it. Later: one pass that builds
  every index space once, which the readers then share. Primary problem:
  code complexity.
- **C2. `wasm_actor` restates the value shapes `wasm_canon` lowers.**
  `fits/2` and `plain/1` (about 70 lines) decide what a send accepts. If
  `wasm_canon` changes a shape, for example to accept a list for
  `list<u8>`, the send check and the lowering disagree and nothing fails.
  Two ways to close it: move the check into `wasm_canon` beside the lowering
  it describes, or add a property case that generates values for each
  descriptor and asserts that `fits/2` and a successful lowering agree.
  See Q24. Primary problem: module organisation.

**Release evidence.** The full suite on `08e0b98`, the commit #157 merged:
1,750 passed, 2 skipped (`WASM_DOCS_STRICT` and `WASM_RUN_SLOW_PROGRAMS` not
set). All ten CI jobs passed on it; the Tests job was first cancelled at five
minutes with no failing case and passed when rerun (1,551 passed, the same
201 skips as `main`). Each new case failed on a planted defect, the
page-count case once the instance's builder outlives the actor. `wasm_demo`,
cloned fresh and pinned to `08e0b98`, ran `actor_demo()` as expected and
passed 13 of 14 in `make test` with no C or WebAssembly toolchain on the
path. The one failure is `py_test_`, whose first CPython request misses its
240 s bound without the file NIF; it fails the same way on the demo's `main`
with Hex 0.10.1, and passes in 66 s with the NIF built.

**Questions for the maintainer.**

- **Q22. The second sentence of the fix entry.** Drop it, or keep it scoped
  to components that `prepare/1` used to refuse?
- **Q23. `prepare/1` and an unknown built-in.** Is failing the prepare where
  the unprepared path might succeed intended? If so, `components.md` should
  say so; if not, `prepare/1` should take the unreadable graph as the
  unprepared path does.
- **Q24. Where the actor's value check lives.** In `wasm_canon`, or in
  `wasm_actor` with a property case that ties it to the lowering?
- **Q25. C1 now or later.** The section in `component-internals.md` before
  the release, and the single index-space pass recorded as open work?

**Decided before this review.** The release is 0.12.0: a new supported API,
nothing removed or changed. By Q21's rule there is no Upgrading section. The
demo's `py_test_` timeout without the NIF is a release-specific exception;
its 240 s bound stays until a run without the NIF measures what CPython
needs.

**Still open, unchanged.** Every item under "Still open" above, and
questions Q2, Q4, Q5, Q7, Q9 and Q11 to Q15.

**Suggested order.** P5, P6 and the C1 section together, documentation
only. P7 and P8 once Q22 and Q23 are answered. C2 and the single
index-space pass are code changes for a pull request of their own, after
the release unless you say otherwise. Then the version bump and the release
section of the changelog.

**Decided, 2026-11-26.** P5, P6, P7, P8 and the documentation part of C1
are fixed before the bump, in the pull request that carries this section;
the release pull request follows it. P5: a link at each of the four entry
points. P6: the recipe carries the three rules, with the reason a full queue
takes messages again (a refused send gives its reservation back, and the
actor frees a slot when it takes a message out).

- Q22: the cleanup and allocator sentence is dropped. The entry announces
  what a user gets: a component that uses WIT interface types can be
  prepared before it is instantiated.
- Q23: `prepare/1` keeps refusing a canonical built-in it does not know,
  as its source says. `components.md` no longer claims the same errors as
  `instantiate`: preparing checks the component first and can report
  `unsupported_canon_builtin`, and instantiation still resolves host
  imports and can report more. Whether the unprepared path succeeds on such
  a built-in stays unverified and is not claimed.
- Q24: admission stays in `wasm_actor`. After the release, a property case
  with one direction: given a working instance and enough memory, every
  message `send/2` admits lowers for its type. Refusal of invalid messages
  is tested apart. The two must not be required to accept the same inputs:
  admission range-checks a `u8`, where flat lowering masks the integer.
- Q25: the rule is documented now in `component-internals.md`, with a
  worked example of an export taking an index and moving the next
  definition's, the component and core spaces told apart, and the three
  different instance counts recorded.

**Open after 0.12.0.**

- **O1.** One pass that builds every component and core index space once,
  shared by the readers of the graph, and the instance space counted the
  same way by all of them (C1).
- **O2.** The directional property case for actor admission (Q24).

## Before the release after 0.12.0

Reviewed on `main` at `5d2cb34`, 2026-11-27. Since 0.12.0 one pull request
merged, #160: the encoder (`wasm_encode`, `wasm_encode_code` and the
`0xFD`, `0xFB` and `0xFE` encoders), `wasm:encode/1`, text through
`wasm:load/1` and `wasm:load_file/1`, the specification suite's encode phases,
and two fixes it found, one in the decoder and one in the text parser. Now 102
modules, about 63,100 lines; 109 suites, one more: `wasm_encode_SUITE`.

**What is already right.** The canonical encoding is written where a
contributor changing it will read it, the `wasm_encode` module doc, and the
golden vectors that hold it were written by `wasm-tools`, not by the encoder.
Each new module has its level, its line in `map.md`, its `ex_doc` group, and
the encoder's cycle is the fourth documented one in `architecture.md`, with
its reason. `adding-an-instruction.md` has the encode stage and says which
case fails when an instruction is decoded but not encoded. `getting-started.md`
shows turning text into a `.wasm` and loading a `.wat` file, and runs it. The
changelog says the bytes are stable and that changing them would be breaking.
`PERF.md` records the encoder's cost next to the decoder's. Sizes are in
proportion: `wasm_encode` is 470 lines and 134 clauses against
`wasm_decode`'s 785 and 172, and `wasm_encode_code` 373 and 236 against
`wasm_decode_code`'s 559 and 251.

**Found, small.**

- **P9. CONTRIBUTING's CI table describes the "wasmtime programs" job as it
  was.** The job now fetches the specification suites, installs `wasm-tools`
  on every run rather than only on a cache miss, and runs the encoder's two
  `wasm_spec_SUITE` cases against it. Its row says none of this. Primary
  problem: documentation.
- **P10. `testing.md` gives `wasm_spec_SUITE` only `testsuite/` as a
  need.** Two of its cases need `wasm-tools` and skip without it, which is
  what they do on the Tests job. Primary problem: documentation.
- **P11. `start-here.md`'s "you have" table has no row for text.** A reader
  with a `.wat` file, or a module built in Erlang, who wants a `.wasm` or a
  shared cache entry has no line that points to `wasm:encode/1` or
  `load/1` with `{wat, Source}`; the getting-started section is reached only
  by reading that page through. Primary problem: navigation.
- **P12. The getting-started page still says the `add` bytes are "as
  `wat2wasm` writes it".** Since `wasm:encode/1` writes the same bytes, the
  section could say so, or show encoding them. Small, and optional.
  Primary problem: documentation.

**Found, in the code.**

- **C3. Whether a body names a data segment is decided by three copies of one
  walk.** `uses_data_index/1` in `wasm_decode` and in `wasm_encode`, and
  `names_data/1` in `wasm_wat`, each walk a body for `memory.init` and
  `data.drop` through every kind of block. Both fixes in #160 were these
  copies disagreeing: the decoder's did not look inside a `try_table`, and
  the parser's stopped when there were no segments. Recommended: one exported
  function, in the lowest of the three (`wasm_decode`), that the other two
  call; `wasm_encode` already calls downward into the front end's level, so
  it adds no cycle. A change of a dozen lines, with the existing cases in
  `wasm_encode_SUITE` and `wasm_wat_SUITE` to hold it. Primary problem:
  module organisation.

**Questions for the maintainer.**

- **Q26. Which version.** `wasm:encode/1` is a new supported function and
  `wasm:load/1` takes a new kind of argument; by the practice so far that is a
  minor release, 0.13.0. Confirm.
- **Q27. An Upgrading note?** The decoder now refuses a module that uses bulk
  memory inside a `try_table` without a data count section. It was malformed
  all along. By Q21's rule a refusal of a module the specification already
  forbids is a changelog entry, not an Upgrading section. Confirm.
- **Q28. C3 before or after the release.**

**Still open.** O1 and O2 from "Open after 0.12.0", unchanged: the shared
index-space pass and the directional property case for actor admission. And
every item under "Still open" above, and questions Q2, Q4, Q5, Q7, Q9 and
Q11 to Q15.

**Suggested order.** P9 to P12 together, documentation only. C3 in the same
pull request if you want it before the release, since it is small and
already tested; otherwise with O1 after it. Then the version bump and the
release section of the changelog.

**Decided, 2026-11-27.** P9 to P12 and C3 are fixed before the release, in
the pull request that carries this section. Q26: the release is 0.13.0. Q27:
no Upgrading section; the changelog entry is enough. Q28: C3 before the
release.

Sharing the check found that the copies differed in a third way: the
decoder's and the encoder's did not count `array.new_data` and
`array.init_data`, which name a data segment too, so the decoder read a
module that `wasm-tools validate` refuses for its missing data count. The one
function counts all four instructions, and the decoder refuses that module
now. It is the same kind of refusal as Q27's, of a module the specification
already forbids, and the changelog entry says so.

## Before the release after 0.13.0

Reviewed on `main` at `6a13b14`, 2026-11-28. Since 0.13.0 two pull requests
merged. #163 stores another instance's state after a call only when the call
changed it. #164 lets the processes that call one instance of a cached module
share the bodies they lower: published as they go, under at most 32
`persistent_term` generations per module, erased with the module. Still 102
modules, about 63,300 lines, and 109 suites. `wasm_instance` grew from 2,099
lines and 234 clause heads to 2,265 and 248, `wasm_module_cache` from 653 to
687, `wasm_exec` from 2,601 to 2,610.

**What is already right.** The sharing rule is written where a contributor
changing it will read it: `wasm_instance:body_of/2`'s doc, the
`wasm_module_cache` module doc, and the comments on the macros in
`wasm.hrl` and on the counter in `wasm_exec.hrl`. It adds no setting: the
publishing floor and the cap on generations are constants, each with its
reason. `wasm_module_cache_SUITE` has eleven new cases (727 lines to 978),
and `wasm_core_SUITE` two for #163. `PERF.md` has a section for each pull
request with its raw files, `ATTEMPTS.md` records what was tried, and
`sharedbench` has its row in the bench README. `guests.md`, `embedding.md`
and the changelog say what a user gets, in plain words. The functions #164
added are short, the longest about twenty lines. P9 to P12 and C3 from the
last review are fixed on `main`.

**Found, small.**

- **P13. `embedding.md` says `load/1` takes only bytes.** Line 125: "`load/1`
  takes only bytes. A module built from text gets a new identity each time
  it is validated, so the cache would have no stable key for it." Since 0.13.0
  `load/1` takes `{wat, Source}`, encodes it and keys the entry by those
  bytes, as its own doc says (`wasm.erl:143`). The sentence predates 0.13.0
  and the last review missed it. Primary problem: documentation.
- **P14. A guide points you at an internal module.** `embedding.md:116` and
  the changelog tell you to read `ir_bytes` from `wasm_module_cache:stats/0`.
  `map.md:86` marks `wasm_module_cache` internal, the site lists it under
  "Internals: runtime", and `start-here.md` (127-137), which lists the few
  functions of internal modules that a guide makes supported, does not have
  it. Either the row goes in or the pointer goes out; Q29 decides. Primary
  problem: navigation.
- **P15. The cache's byte limit does not count what is shared, and three
  pages say it bounds the cache.** Published bodies are not counted against
  `max_resident_module_bytes`; `stats/0`'s doc says so
  (`wasm_module_cache.erl:306`). `embedding.md:93` says the cache "holds at
  most 256 modules and 2 GiB", and `configuration.md:40` and
  `design-principles.md:190` call the limit "the memory the cached modules
  hold together". `security.md:131` is the precise one: "as measured when
  each is stored". The bodies published at destroy were already outside the
  limit; #164's generations add more, 17 to 18 MiB for the unkernel boot in
  `PERF.md`. One sentence where each page states the limit: published bodies
  come on top, and `ir_bytes` is how much. Q30 asks whether they should
  count. Primary problem: documentation.
- **P16. `wasm_instance`'s map is out of date, and the lowering code sits
  under the wrong banner.** The module doc says "1,800 lines" (line 30; it
  is 2,265) and puts `body_of/2` and `compiler_ir/2` under `%%% IR` (line
  40). Both, with `lower/2` and everything #164 added (`shared/1` to
  `adopt/4`), are under `%%% leases` (lines 443 to 931), and the IR banner
  starts at line 932. The other half of the mechanism, `unshared_ir/1`,
  `forget_ir/1` and `ir_keys/1`, is near line 2060, under "instance by
  name". This predates #164, which made the misplaced part three times
  longer. Moving the banner and adding a map row, "sharing lowered bodies
  between processes", is a comment-only change. Primary problem: navigation.
- **P17. No contributor page explains lazy lowering.** `guests.md:142` tells
  a user what it costs, and `body_of/2` tells someone already in the code how
  it works. Nothing between them: `architecture.md`'s path of one call does
  not say that a body is lowered on its first call, cached per process, and
  shared node-wide through `persistent_term`, whose erase is a scan of every
  process (the reason for the cap of 32). A short section there, pointing at
  `body_of/2`, `wasm_module_cache_SUITE`, `wasm_scale_SUITE` and
  `sharedbench`, is enough. Primary problem: documentation.

**Found, in the code.**

- **N1. "Published" names two mechanisms in one module.** `published/3`
  (`wasm_instance.erl:781`) finds a body some process shared;
  `published/1` (line 2163, exported) and `publish/2` are the state a call in
  flight hands to a host function. Renaming the body one, for example
  `shared_body/3`, when that code is next touched would be enough. Primary
  problem: naming.

**Questions for the maintainer.**

- **Q29. Is `wasm_module_cache:stats/0` supported?** If yes, it gets a row in
  `start-here.md` and its keys are a contract. If not, the guide and the
  changelog stop pointing at it, and say where `ir_bytes` can be read
  instead, if anywhere.
- **Q30. Should published bodies count against `max_resident_module_bytes`?**
  Counting them would change when a load is refused, so it is a behaviour
  change; P15 only documents today's.
- **Q31. Are the records and macros in `include/wasm.hrl` an interface?**
  Embedders include it for `#module{}` and `#import{}` (unkernel_beam does),
  no page says whether that is supported, and #164 added internal
  `persistent_term` keys to it, next to `?CACHED_MODULE_KEY`.
- **Q32. Which version.** No new function and no changed behaviour apart
  from speed, so by the practice so far a patch release, 0.13.1, unless Q29
  makes `stats/0`'s keys a new supported interface. Confirm.

**Still open.** O1 and O2 from "Open after 0.12.0", unchanged, and every
question still open from earlier runs: Q2, Q4, Q5, Q7, Q9 and Q11 to Q15.

**Suggested order.** P13 to P17 in one pull request, documentation and
comments only, with P14 as Q29 decides. N1 when that code is next changed.
Then the version bump and the release section of the changelog.

**Decided, 2026-11-28.** P13 to P17 are fixed before the release, in the
pull request that carries this section. Q29: `wasm_module_cache:stats/0` is
not supported, so the guide and the changelog no longer point at it, and
`embedding.md` says the shared bodies are in `persistent_term`, which
`persistent_term:info/0` counts. Q30: the shared bodies stay outside
`max_resident_module_bytes`, and each page that states the limit says so.
Q32: the release is 0.13.1. Q31 stays open. N1 waits for the next change to
that code.

**Since the review.** Two pull requests come before the release. #165 keeps
64-bit integers that fit a BEAM immediate out of bignum arithmetic, in the
interpreter and in generated code. Its changelog entry says what is faster
in plain words, and no page states what 64-bit arithmetic costs, so none is
stale (the bignum note in `design-notes.md` is about floats). #166 makes a
supervision-suite check say what the node held when a fallback root had no
record. It changes a test only.

## Before the release after 0.13.1

Reviewed on `main` at `90811db`, 2026-11-29. Since 0.13.1 four pull requests
merged. #169 makes every memory access answer one tuple at `baseline`, which
fixed a miscompilation. #170 runs CI's suites as three shards. #171 lets the
tier compile functions that use a shared global. #172 builds compiled code
ahead of time: `wasm:precompile/2`, `wasm:preload/1`, `wasm:preload_app/1`,
`wasm_jit:compiled_functions/1` and `executed/1`, the new module
`wasm_unit_file` and `scripts/wasm-units.escript`. Two small fixes are in
flight, a module-cache test race and `counts/0` counted before publish. 103
modules, 110 suites. `wasm_jit` grew from 1,596 lines to 1,837,
`wasm_code_slots` from 1,018 to 1,095, `wasm` from 1,548 to 1,655 (39
exports), `wasm_instance` from 2,273 to 2,308; `wasm_unit_file` is 147.

**What is already right.** The new feature is documented where a user looks:
a section of `compiled-tier.md` with the three steps, the build hook and its
notes, the unit file and the slot claim in `compiled-tier-internals.md`, the
two `wasm_jit` functions in `start-here.md`, the application key in
`configuration.md`, the module in `map.md`, `architecture.md` and the ex_doc
groups. `wasm:precompile/2` and `preload/1` document every option and every
miss. The ABI history has entries 18 and 19 with what an old artifact would
do wrong. `PERF.md` has a section per pull request with raw files, and
`ATTEMPTS.md` says where the withdrawn preload returned. The changelog entries
say what was wrong or new in plain words.

**Found, small.**

- **P18. `security.md` does not say a unit file is code.** It has a section
  for `code_cache_dir` and one for `snapshot_dir`, and the summary list names
  both. `wasm:preload/1` calls `code:load_binary/3` on the bytes of a file the
  caller names, and checks nothing about the path: only the digest, which
  catches damage. One section in the same words: trust a unit file as you
  trust your `.beam` files, ship it inside the release. Q35 asks whether
  `preload/1` should check the path as `code_cache_dir` does. Primary
  problem: documentation.
- **P19. The slot limit says a slot frees when no instance exists.**
  `compiled-tier.md`, "The node-wide limit: 16 compiled units at a time":
  a preloaded unit holds its slot for as long as the process that loaded it
  lives, with or without an instance, and a 17th is `{miss, slot_busy}`. One
  bullet. Primary problem: documentation.
- **P20. Two pages still say a worker interprets thousands of requests.**
  `scripting.md` ("compiled, after several thousand requests"; "Compiled
  helps once the code is hot") and the readiness note in `compiled-tier.md`
  ("a known gap"). A worker host that preloads a unit runs request 1 compiled
  (`PERF.md`, G2.1). A sentence and a link in each. Primary problem:
  documentation.
- **P21. The tier recipe does not name the ahead-of-time path.**
  `recipes.md`, "Change the compiled tier", lists the policy, generator,
  slots and cache modules but not `wasm_unit_file`, the `%%% ahead of time`
  half of `wasm_jit` or `claim_slot/4`, nor `wasm_precompile_SUITE`. And step
  2 should say what an `ABI` bump now also does: every unit file a user
  shipped becomes `{miss, abi}` until rebuilt, so the changelog entry must
  tell them to rebuild. Primary problem: navigation.
- **P22. Four module maps miss the new functions.** `wasm`'s "Where things
  are" has no row for its `compiled code ahead of time` banner; `wasm_jit`'s
  has none for its `ahead of time` section; `wasm_instance`'s does not list
  `compile_view/1`; `wasm_code_slots`' moduledoc does not mention
  `claim_slot/4` or the function sets `publish/2` records. Comment and
  moduledoc changes only. Primary problem: navigation.

**Found, in the code.**

- **N2. `wasm_jit` holds two lifecycles.** The tier (entry, ask, compile,
  adopt) and, since #172, building and loading unit files (`precompile/3`,
  `preload_unit/2`, `compiled_functions/1`, `executed/1`, `home_slot/1`,
  `abi/0`, about 230 lines). They share `unit/2`, `sigs/1`, `tsigs/1` and
  the budget, so the split is not free. Documenting it in the module map
  (P22) is enough for this release; Q34 asks whether it should become a module
  of its own. Primary problem: module organisation.
- **N3. The shard weights came from a local run.** On CI shard 1 takes about
  a minute and shards 2 and 3 take eight to eleven, because
  `wasm_docs_SUITE`, the heaviest locally, mostly skips without the language
  fixtures. Reweighting from CI's timings is a one-line change to
  `scripts/ct-shard.escript`. Not documentation.

**Questions for the maintainer.**

- **Q33. Which version.** New supported functions, so by the practice so far
  a minor release, 0.14.0. Confirm.
- **Q34. Where the ahead-of-time API lives.** `compiled_functions/1` and
  `executed/1` are supported functions of an internal module, listed in
  `start-here.md`, as `await/2` and `counts/0` are. Keep them there, or give
  the facade `wasm:compiled_functions/1`? And should the ahead-of-time half of
  `wasm_jit` be its own module (N2)?
- **Q35. Should `preload/1` check the unit file's path?** `code_cache_dir`
  is refused unless absolute, owned by the node's user, with no group or
  other write bit up the path and no symlink. A unit file has none of those
  checks today; the design said you name it as you name a `.beam` file. Keep
  that, and say so in `security.md` (P18), or apply the cache's checks?
- **Q36. The order after the release.** unkernel_beam's change needs 0.14.0
  on Hex for its dependency; its gate passed (boot to prompt 0.317 / 0.318 of
  interpreted, 22.8 s to 7.25 s). Release, publish, then its pull request.

**Still open.** Q31, whether the records in `include/wasm.hrl` are an
interface; unkernel_beam now relies on `#module{}` and `#import{}` and on
`wasm:compile/2`'s `identity`. O1 and O2, and Q2, Q4, Q5, Q7, Q9 and Q11 to
Q15 from earlier runs.

**Suggested order.** P18 to P22 in one pull request, documentation and
comments only, with P18 as Q35 decides. N3 in its own small change. N2 when
that code is next changed, as Q34 decides. Then the version bump and the
release section of the changelog.

**Decided, 2026-11-29.** P18 to P22 are fixed before the release, in the
pull request that carries this section. Q35: a unit file is trusted as the
path you name, as a `.beam` file is, with no path checks, and `security.md`
says so (P18). Q34: `compiled_functions/1` and `executed/1` stay in
`wasm_jit`, supported through `start-here.md`; N2 waits for the next change
to that code. Q33: the release is 0.14.0. Q31 stays open. N3 is its own
small change.

## Before the release after 0.14.0

Reviewed on `main` at `ed37535`, 2026-11-30. Since 0.14.0 five pull requests
merged. #177 holds a memory whose maximum is its size, when that size is a
power of two above 1 MiB, in one `atomics` array, and compiled code covers it
with one cache entry (ABI 20). #178 makes a guest's syncs durable:
`fd_sync` and `fd_datasync`, directory syncs, the sync open flags refused,
long stream writes, `fd_allocate` and `fd_advise`. #179 keeps the state an
exception carries through compiled frames. #180 corrects the preview 1 pages.
#181 adds `wasm_component:describe/1`, `check/2` and `custom_sections/1`,
checks a call's arguments, adds the `http` grant and the `http_authorize`
hook, puts `memory_limit` in errors, and requires `erlang_h1` 0.14 and `h2`
0.19.1. Still 103 modules, now about 65,500 lines (64,000 at 0.14.0); 116
suites, six more. CI on `ed37535` is green.

The modules these pull requests grew, measured from the source at each
commit:

| module | at `f47af10` (0.14.0) | at `ed37535` | longest function now |
| --- | --- | --- | --- |
| `wasm_component` | 2,268 lines, 28 exports, 140 functions | 2,663, 31, 165 | `compose_step/2`, 59 lines; the new `%%% describe` section is 275 |
| `wasm_canon` | 949, 15, 72 | 1,277, 18, 98 | `locate/3`, 84, new; the new `%%% checks` section is 309 |
| `wasm_component_types` | 718, 8, 55 | 833, 11, 63 | `valtype/1`, 68 |
| `wasi_http` | 1,069, 9, 87 | 1,185, 11, 92 | `http/1`, 217, unchanged |
| `wasi_fs` | 819, 28, 60 | 919, 32, 65 | `map_posix/1`, 28 |
| `wasi_preview1` | 2,542, 6, 133 | 2,571, 6, 134 | `handle/5`, from 812 to 841 |
| `wasm_exec` | 2,625, 35, 153 | 2,701, 35, 157 | `run/3`, 596, unchanged |
| `wasm_core` | 3,215, 17, 175 | 3,280, 19, 176 | `instr/4`, 462, unchanged |
| `wasm` | 1,656, 39, 87 | 1,692, 39, 89 | `invoke_at/6`, from 71 to 82 |

`c_src/wasi_file_nif.c` grew from 1,218 lines to 1,352. The growth is where
the features are, and no module took on a new kind of work; the two places
where a pattern grew are N5 and N6.

**What is already right.** Each pull request changed the page a user reads
first. `wasi.md` has "Make writes durable", with a table of what each call
does on each backend, a section on macOS and "Two writers on one file";
`wasi-0-2.md` and `wasi-0-3.md` point to it, and `security.md` says that
nothing locks a file. `components.md` has "Describe a component", "Read the
custom sections" and "When an argument does not fit", each with an example
`wasm_docs_SUITE` runs. `http.md` has "Grant HTTP by host name", and
`security.md` tells you to prefer it. `compiled-tier.md` says what a module
that uses exceptions can rely on; `memory.md` and
`compiled-tier-internals.md` explain the one-array memory. `upgrading.md`
has a table for the changed argument errors and one for the dependencies.
Of the known items: `wasm_component`'s map lists `describe/1`,
`custom_sections/1` and `check/2`, `wasi_fs`'s lists `allocate/3`, `sync/2`
and `sync_dir/2`, `wasm_memory`'s lists `single_chunk_shift/2`, and
`wasm_exec`'s export count is still right: 35, with `call_toplevel/5` gone
and `memory_limit/0` added, and its groups of 25, 2, 5 and 3 still add up.
ABI 20 has its line above the define, and the changelog tells you to build
unit files again, as P21 asked. `PERF.md` has a section for #177, #179 and
#181, with the gates written first and the raw files kept; #181 keeps its
failed gate, G4, with the reason, and #179 records that the maintainer
agreed, before anything was measured, to answer AGENTS.md's `realbench` rule
with a comparison of the instructions. The six new suites are in `map.md`,
four of them in `component-internals.md`'s table too. No new module, no
unlabelled code block and no em-dash were added.

**Found, small.**

- **P23. Two pages say compiled code is entered only at the outermost
  call.** `architecture.md:230`: "The tier is entered once, at the outermost
  call. It is not entered inside `do_call/4`". The comment in
  `wasm:invoke_at/6` (`wasm.erl:685`) says the same, "and nowhere else".
  Both are wrong, and both date from 0.1.0, not from #179.
  `wasm_exec:do_call/4` (line 1705) runs a function the instance's unit
  holds whenever the invocation carries that unit, which `wasm_jit` passes
  when it interprets an export it has not compiled (`wasm_jit.erl:480`); the
  comment above `do_call/4` (`wasm_exec.erl:1697`) says the old claim was
  wrong, and why. Since #179, an exception that leaves those compiled frames
  goes back into the interpreter's unwinding there, in `left_compiled/3`.
  `architecture.md:179` already says that `wasm_exec` re-enters generated
  code, so the page contradicts itself, and `compiled-tier.md` shows a
  `reentered` count from `counts/0` without saying what it counts. The
  paragraph should say what is decided where: `wasm_jit:entry/3` picks
  compiled code once per outermost call, and the interpreter enters a
  compiled callee for one comparison on the call path and nothing on the
  dispatch path, which is why `run/3` and `branch/3` stay untouched. Primary
  problem: documentation.
- **P24. `compiled-tier.md` says the ABI is 16.** Line 578: "Generated code
  uses format version (ABI) 16." It is 20 (`wasm_jit.erl:169`), and the
  sentence has been wrong since 17. The recipe for a bump, "Change the
  compiled tier", step 2, does not name this page and nothing checks it, so
  the next bump would leave it wrong again. Drop the number: the sentence
  tells a user what they need without it. Primary problem: documentation.
- **P25. The changelog's Unreleased section reads as five branches.**
  - Its intro is about #178 alone. It says nothing of the component tools,
    the `http` grant, exceptions in compiled code, the faster fixed memory or
    the new minimum versions, and the release recipe asks for an intro that
    covers the release.
  - "Changed: erlang_h1 0.13.1" (line 102) describes a requirement that never
    reached `main`: `rebar.config` went from `~> 0.11.0` to `~> 0.14.0` in
    one commit, `d1833e0`, and the next entry says 0.14. Remove it; its
    reason, a project that also uses barrel_mcp, is Q39.
  - The next entry's title says `h2` 0.19 and its text says 0.19.1.
  - The 19 entries are in merge order: eight about WASI files, then
    exceptions, then memory, then nine about components, HTTP and errors,
    with New, Changed, Fixed and Faster mixed. Q41 asks for the order.
  - "Fixed: `fd_advise` accepted any number" (line 39) says the wrong thing:
    it accepted any descriptor, and it still accepts any advice
    (`wasi_preview1.erl:392`). It now also needs the right `FD_ADVISE`, and
    answers `EBADF` for a descriptor that is not a file.
  - "whose case leaves a floating-point slot unused" (line 78) needs the
    Canonical ABI to read. "An `option`, `result` or variant with a float in
    one case and not in another" says it in your words.
  - The cost of the argument check is not stated. `PERF.md`, "Checking a
    component call's arguments", G4: a call with a 15 KiB string argument
    went from 37.3 to 44.1 us, one more pass over the string, and the
    maintainer kept it. The 0.14.0 entry for `baseline` stated its cost, 1 to
    2 ns a memory access; by that practice this entry says that a string
    argument costs about 0.45 ns a byte more.

  Primary problem: documentation.
- **P26. Two module maps state line counts, and one points to the wrong
  banner.** `wasm_exec`'s says "2,400 lines" (line 43; it is 2,701),
  `wasi_preview1`'s says "2,400 lines" (line 41; it is 2,571). P16 dropped
  `wasm_instance`'s count; drop these two the same way. `wasm_exec`'s map
  (line 56) says generated code is entered under `%%% call entry`: it is
  entered in `do_call/4`, under `%%% calls`, and the outermost entry is in
  `wasm`. In `wasm_jit`, #177 put `single_chunk/1` between `sigs/1` and its
  comment, so the comment at line 1686, "Every function of the instance,
  compiled or not", now sits above the wrong function. Comment changes only.
  Primary problem: navigation.
- **P27. The component modules' maps lag what #181 added.** `wasm_canon` is
  now 1,277 lines in nine banners with 18 exports, and its checks alone are
  309 lines; it has no "Where things are" table, the size at which
  `wasm_component` got one. Its `check/2` doc (line 213) writes a path
  element as `{case, Name}`, which is not an Erlang term, since `case` is a
  reserved word; the guide writes `{'case', Name}`. `wasm_component_link`'s
  map has no row for `describe_exports/2`, which `describe/1` relies on. And
  the supported `wasm_component:check/2` sends you to the internal
  `wasm_canon:check/2` for the keys of its error (`wasm_component.erl:1723`),
  as P14 found for `stats/0`: point it at "When an argument does not fit" in
  `components.md`, which has the table. Primary problem: navigation.
- **P28. The new host-side raises are missing from the error model.**
  `design-principles.md:107` lists `{bad_net_grant, Term}` for `net` and
  `network`, not for `http`, which raises it too, as `http.md` says.
  `{bad_http_authorize, Term}`, raised when `http_authorize` is not a fun of
  one argument (`wasi_http.erl:800`), is in no page. One row in that table,
  and a line in `http.md`. Primary problem: documentation.
- **P29. Half of some durability cases does not run without the NIF, and no
  page says so.** Six of `wasi_durability_SUITE`'s twelve cases run once on
  each backend the build has (`on_each_backend/1`, line 401). Without the
  NIF the native run is left out and nothing skips, so on a build without a
  C compiler those six pass on the fallback alone. "Know what skips" in
  `testing.md` has no row for it, and the backend row of "Replace an
  implementation behind a behaviour" in `recipes.md` names `wasi_SUITE` and
  `wasi_nif_SUITE`, not this suite. The component row of `fixtures.md` does
  not name `wasi_durability_SUITE`, which reads `wasifs`, or
  `wasm_memory_limit_SUITE`, which reads the new `limits`. That fixture's
  line in `build-component-fixture.sh` and its suite's module doc say it is
  "the same as erlang_wasm_tools' fixture", which nothing in this repository
  links; say what the fixture does instead. Primary problem: navigation.
- **P30. `map.md`'s HTTP and tier rows miss what is new.** The HTTP row
  (line 213) gives `http_transport` as its configuration and the transport
  behaviour as its extension point; `http` and `http_authorize` belong in
  the first, and the hook in the second. The compiled tier row (line 205)
  does not name `wasm_exception_SUITE`, whose `compiled_frames` group
  `compiled-tier-internals.md` lists among the tier's tests. Primary
  problem: navigation.
- **P31. The release recipe misses two steps.** "Cut a release" in
  `recipes.md` (line 671) renames `## Unreleased` in `CHANGELOG.md` only;
  `upgrading.md` now has an `## Unreleased` of its own (line 9), which needs
  the same rename. And the recipe does not say that a release waits on this
  review: `test/audit/README.md:16` says so, but a maintainer follows the
  recipe. A first step, "update `test/audit/DOCS_REVIEW.md` and wait for the
  decision", closes it. Primary problem: documentation.
- **P32. Seven em-dashes in two function docs.** `wasm_code_slots.erl:430`
  to 436 and `wasm_core.erl:314` to 318, both published under the
  "Internals" groups, both from 0.1.0. AGENTS.md forbids the character, and
  nothing checks it. A colon in each place. Primary problem: documentation.

**Found, in the code.**

- **N4. The HTTP/2 transport leaves two messages in the caller's mailbox
  for each request.** Run on this branch's build: one request through each
  transport, from a fresh process, against `wasi_http_server`, then
  `process_info(self(), messages)`. `wasi_http_h1` leaves `[]`;
  `wasi_http_h2` leaves `{h2, Conn, connected}` and
  `{h2, Conn, {closed, normal}}`. `h2` 0.19.1 tells its owner of every close
  (`h2_connection:terminate/3`), and `h2:close/1` is `gen_statem:stop/1`, so
  the message is in the mailbox when `close/1` returns;
  `wasi_http_h2:request/2` closes and returns (line 29). #181 fixed this for
  h1, with `close/2` and `flush/1` in `wasi_http_h1`, and its case,
  `a_server_that_closes_does_not_kill_the_caller`, runs h1 only. At 0.2 the
  caller is the instance's process, so a long-lived process that runs a
  guest making HTTP/2 requests collects two messages a request until it
  reads them. Only `http_transport => wasi_http_h2` is affected; h1 is the
  default. Not checked against 0.14.0. The fix is the same close and flush
  in `wasi_http_h2`, with the case run for both transports. Not
  documentation: a defect of the family #181 fixed for h1. Q40 asks when.
- **N5. `describe/1` reads the composition graph a second way.**
  `shape_step/2` (`wasm_component.erl:582`) repeats the numbering of
  instances and functions that `compose_step/2` (line 939) does, without
  instantiating, and the two must agree for `describe/1` to name the nested
  component `call/4` dispatches to. `component-internals.md` lists it among
  the readers O1 would replace. Until then, one guard:
  `wasm_component_describe_SUITE` describes two of the six composed
  fixtures, `composed_greet` and `composed_counter`, and calls what it
  describes; the four built from text (`composed`, `composedcall`,
  `composedfunc`, `composedasync`) are described by no case. Describing each
  and calling every export it lists would catch the two walks drifting
  apart. Primary problem: module organisation.
- **N6. The `wasm_core` arity ladder grew by two.** `module/4`, `module/6`
  to `module/10` and `forms/5` to `forms/10` are twelve exported arities;
  #177 added `forms/9` and `forms/10`. Outside `wasm_core`, `src/` calls
  `module/10` and `forms/10` (from `wasm_jit`), the suites call `module/4`,
  `module/6` and `forms/5`, and nothing calls `module/7` to `module/9` or
  `forms/6` to `forms/9`. `module/10` already takes a map of options,
  `single_chunk` among them, where `forms/10` takes the same value as a
  tenth argument. One options map for `forms`, as `module/10` has, would end
  the ladder. That answers Q14, so it waits for the maintainer and for the
  next change to that code. Primary problem: module organisation.

**Questions for the maintainer.**

- **Q37. Which version.** New supported functions (`describe/1`, `check/2`,
  `custom_sections/1`), a new grant and hook, an argument error that changes
  what a caller matches (in Upgrading), new minimum versions of `erlang_h1`
  and `h2`, and ABI 20. By the practice so far a minor release, 0.15.0.
  Confirm.
- **Q38. Should Upgrading list what a guest sees change?** The sync open
  flags are refused where they were accepted. `fd_sync`, `fd_datasync` and
  `fd_advise` answer `EBADF` or `ENOTCAPABLE` where they answered `ESUCCESS`,
  and a read-only preopen gives no right to sync. Without the NIF, a
  directory sync answers `ENOTSUP`. Your Erlang code needs no change, but a
  guest that opens a file with `O_SYNC` now fails to open it. Q21 kept out
  of Upgrading the refusal of a guest that was already wrong; these guests
  were not. A WASI table in Upgrading, or the changelog alone?
- **Q39. The release order with barrel_mcp.** barrel_mcp's `main` requires
  `erlang_h1 ~> 0.13.0` and `h2 ~> 0.18.3`; this release requires
  `~> 0.14.0` and `~> 0.19.1`. A project that uses both cannot resolve its
  dependencies until barrel_mcp moves to both. Release barrel_mcp with both
  bumps first, or together with this one?
- **Q40. N4 before the release?** It is the other half of #181's h1 fix, and
  small. With one pull request open at a time, it goes before or after the
  documentation pull request.
- **Q41. The order of the changelog.** By area (WASI files, components and
  HTTP, compiled code, errors, dependencies) with New first in each, or by
  kind across the release, as 0.14.0 was? Either way, the intro names each
  area.

**Still open.** Q31, whether the records in `include/wasm.hrl` are an
interface. N1, the two meanings of "published" in `wasm_instance`, which has
not changed since. N2: #177 changed both halves of `wasm_jit` by one line
each, which is not the change N2 waits for. N3: on `ed37535` the three
shards took 1 min 3 s, 11 min 26 s and 7 min 57 s, and the six new suites
count one second each. O1, to which N5 adds a reader, and O2. And Q2, Q4,
Q5, Q7, Q9 and Q11 to Q15 from earlier runs, unchanged: the M6 comment is at
`wasm_instance.erl:1860`, `rebar.config:50` still names a `test/sys.config`
that does not exist, nothing in `src/` calls `wasm_recipe`, and Q14 now has
N6's numbers.

**Suggested order.** N4 first, as its own pull request with its case, if
Q40 says before the release. Then P23 to P32 in one pull request,
documentation and comments only, with the changelog rewritten as Q38 and
Q41 decide. N5's case can go in either. N3 as its own small change, N6 when
that code is next changed. Then the version bump and the release section of
the changelog, after barrel_mcp as Q39 decides.

**Decided, 2026-11-30.** N4 and P23 to P32 are fixed before the release:
P23 to P32 in the pull request that carries this section, N4 in a pull
request of its own, which adds its own changelog entry. Q37: the release is
0.15.0. Q38: Upgrading lists what a guest now sees differently, in a table of
its own. Q39: barrel_mcp moves on its own schedule, and this release does not
wait for it. Q40: N4 before the release. Q41: the changelog section is
ordered by kind, New, then Changed, then Fixed, then Faster, under one intro
for the whole release. N3, N5 and N6 were not part of the decision and stay
open, with Q31.

Fixing them changed two things the findings did not say. The argument check
moved from Fixed to Changed in the changelog, since it changes what a caller
gets back, and its entry gives the cost in plain words. And P29 added one
line to `wasi_durability_SUITE`: a case that ran the fallback alone says so
in its comment, so a run on a build without the NIF shows it in the log.

## Before 0.15.1

Reviewed on `main` at `92ab802`, with #187's branch `link-key` at
`0d9d116`, 2026-11-30. Since 0.15.0 (`721cb31`) two pull requests merged and
one is open. #185 makes a bulk memory operation touch each word once. #186
adds a section to `tuning.md`: any process that calls a busy compiled guest
needs a heap floor. #187 keeps the linker's record of lowered imports in a
list, where a map keyed by closures over the guest instance hashed the whole
instance. Still 103 modules, 65,609 lines on `main` (65,560 at 0.15.0) and
65,621 with #187; 116 suites, none new. CI on `92ab802` is green; #187's was
still running.

| module | at `721cb31` (0.15.0) | now | longest function now |
| --- | --- | --- | --- |
| `wasm_memory` | 1,446 lines, 35 exports, 110 functions | 1,495, 35, 110 | `create/4`, 54, unchanged; in the bulk path `scatter/3`, 24 |
| `wasm_component_link` | 1,951, 16, 133 | 1,963, 16, 134 on `link-key` | `step/2`, 152, unchanged |

Four private functions of the bulk path went (`collect/4`, `scatter_byte/3`,
`copy_bwd/4`, `word_of_byte/1`) and four came (`bytes/3`, `words/4`,
`splice/4`, `repeat/2`); nothing in `src/`, `docs/` or `test/` names the
ones that went. Neither module took on a new kind of work.

**What is already right.** `PERF.md`, "Bulk copies between the host and
linear memory", has what the guest asks for (a census of redb's bulk
operations), the gates written before measuring, a null run, three runs, the
three gates that failed in some runs kept with the maintainer's acceptance,
and why Q1 was left out, decided before anything was measured. Every number
in #185's changelog entry is in its table. Its two counting cases recorded
what the base does (14 gets and 15 puts for a 22-byte write at offset 1,
against at most 2 and 3), so they fail without the change. `memory.md` says
what a bulk operation costs, the comment above `words/4` names the case that
fails if the in-place append is lost, and `wasm_memory`'s map needs nothing:
no export changed. #186's table is in `PERF.md` under the tuning guide's
measurements, with whose numbers they are, the version and the machine, and
"Do you need this?" links the new section. #187's case fails on the old
linker: run here on `0d9d116` with `wasm_component_link.erl` from `main`,
linking with the 128 MiB term took 3,747 and 3,780 ms against 7 to 8 ms with
the small one, past the case's margin of 1,000 ms; with the fix, 0 ms, in
both runs. The comment on the `lowered` field says why it is a list, the
fixture's line in `build-component-fixture.sh` says why 40, and the entry
sits under Fixed, before Faster, in Q41's order. Nothing breaks, so
Upgrading needs no section: no export, option or error changed, and the ABI
is still 20, so unit files written by 0.15.0 still load. No em-dash, no
unlabelled code block and no new module. P23 to P32 are on `main`.

**Found, small.**

- **P33. The changelog's Unreleased section has no intro, and one entry is
  about the code.** "Cut a release" asks for an intro that covers the
  release, and every patch release so far has one. "A fix and a speed-up,
  with nothing to change in your code" says it, with one sentence each for
  the linker, the copies and the guide.
  - The Faster entry describes the mechanism: "an 8-byte unit of memory",
    "handled those bytes one at a time", "addresses whose distance is not a
    multiple of 8", "each 8 bytes are now read and written once", "left the
    garbage collector work". What you get is the numbers and the last
    sentence: a 4 KiB read about 17% faster, a guest's 1000-byte copy to an
    odd address about 23%, a short copy of that kind about four and a half
    times as fast (M9: 0.222 to 0.230, where the entry says four), a fill at
    an odd address about twice as fast (M11, not in the entry), a redb get
    and a durable commit 2 to 4%, and the same memory as before.
  - The Fixed entry says "a component built from an interpreter"; the case's
    comment says it better: a component that embeds an interpreter. "Once
    the component is prepared" can link "Instantiate one component many
    times" in `components.md`.
  - #186 has no entry. 0.11.1 listed a new guide page as New; "New in the
    guide: give a heap floor to any process that calls a busy compiled
    guest", with the redb numbers in a few words, tells a storage user what
    the release gives them.

  Primary problem: documentation.
- **P34. The linker fix's numbers are in the pull request only.** The entry
  says the componentize-js component took about 19 s an instance, the
  componentize-py one never finished, and both now link in milliseconds.
  #187's description has the 19 s, "over 30 minutes" and about 14 ms for the
  JavaScript instance after the first; it gives no time for the Python one,
  and `PERF.md` has none of it. CONTRIBUTING, "Measure before you claim",
  asks for the record in the same commit. A short section under
  "Components": the two components and their toolchain versions, the
  machine, before and after, and the suite case as the guard with the
  numbers above. Then the entry says only what was measured. Primary
  problem: documentation.
- **P35. The new tuning section's example copies an instance into the
  process it starts.** `tuning.md:149`,
  `spawn_opt(fun() -> serve(Instance) end, [{min_heap_size, 262_144}])`,
  captures an instance another process made. The closure is copied into the
  new process, and an instance carries every function's body, decoded or
  lowered (`#fn.body` in `include/wasm_exec.hrl`), so all of it is copied,
  without the sharing it had. And the instance still belongs to the process
  that made it: when that one exits, its pages are freed under `serve/1`
  ("Know who owns the instance", `embedding.md:133`). Instantiate inside the
  fun, taking the module from `persistent_term` as `embedding.md`'s
  supervisor example does. Two smaller points on the same section. The page
  is still titled "Tuning a worker host" and its first paragraph is about
  workers, and the pages you read when you call a guest from your own
  process, `embedding.md` and `compiled-tier.md`, do not link the section;
  a line in each "Read this next" closes it. And line 155 says the numbers
  were "measured by wasm_storage", a project no page links or explains; "on
  a redb database compiled to WebAssembly, measured in the process that
  calls it" says what you need, and `PERF.md` already names the source.
  Primary problem: documentation.
- **P36. What guards the bulk path is in the code, not in `memory.md`.**
  - The page names `memory_matches_model` as the model check (line 52). The
    four cases #185 added belong beside it:
    `wasm_prop_SUITE:bulk_ops_match_model` and
    `wasm_paged_memory_SUITE:every_bulk_alignment_agrees_with_a_binary`
    compare every path with a binary, and
    `a_bulk_operation_touches_each_word_once` and
    `a_read_appends_its_words_in_place` fail when a change gives back what
    #185 won. The last matters most: the comment above `words/4` says one
    segment of variable width loses the in-place append without a sound.
    `map.md`'s memory row (line 204) names `wasm_paged_memory_SUITE` and not
    `wasm_prop_SUITE`, which holds both model checks.
  - `load_bytes/3`'s doc, which #185 rewrote, still says it "would most
    benefit from the optional native backend, where it becomes a single
    memcpy" (`wasm_memory.erl:822`). There is no such backend: `memory.md`
    says the NIF was declined, and `PERF.md`, "What a bulk NIF would be
    worth, before building one", found 0.05% of a QuickJS run. Drop the
    sentence.
  - One prose line of the new `PERF.md` section is 111 columns (line
    11766).

  Primary problem: documentation.
- **P37. The rule #187 follows is in three comments and on no page.** A
  module, an instance, or a closure over one, is a large term, and hashing
  it walks all of it: a map of more than 32 keys hashes every key on each
  insert and lookup, in a BIF that does not yield, and `phash2` walks the
  whole term too. `wasm_validate:cached_context/1` (line 76) and
  `wasm_instance`'s cache of its own functions (line 315) compare with `=:=`
  for that reason, and `wasm_component_link:link/4` now searches a list.
  Someone adding a field to the linker's state reads `component-internals.md`,
  "Linking several cores", whose `canon lower` bullet (line 241) says the
  function runs with the guest instance as its context, not that it must
  never be a key. One bullet in CONTRIBUTING's "Write code that reads like
  the code around it", naming the three places, is where the next
  contributor looks. Two lines with it: the suite's row in
  `component-internals.md`'s table (line 665) can add "linking time with
  host functions that hold a large term", and `wasm_component_link`'s map
  has no row for the record of imports from outside the component
  (`external_side/3`, `externals/3`, `lowered_origin/2`). Primary problem:
  documentation.

**Found, in the code.**

- **N7. Three processes the runtime starts call a guest, and none can take a
  floor.** The new section says any process that calls a busy compiled
  guest needs one. `wasm_instance_worker` and `wasm_actor` call the guest in
  their own `gen_server`, started with no spawn options
  (`wasm_instance_worker.erl:94`, `wasm_actor.erl:140`) and no option for a
  floor; `wasi_http_listener` runs each request's guest in a process it
  spawns (line 191). Only `wasm_script_worker` has `runner_min_heap_words`.
  Whether any of the three collects as the redb caller did is not
  measured. Until Q43 decides, `tuning.md` should say that these three
  cannot be given a floor today. Primary problem: documentation now; an
  option, if one comes, is new API.

**Questions for the maintainer.**

- **Q42. Which version.** One fix (#187), one speed-up (#185) and a guide
  section (#186): no new function or option, nothing a caller matches
  changes, and the ABI stays 20. By the practice so far (0.13.1 was a
  speed-up alone) a patch release, 0.15.1. Confirm.
- **Q43. N7: a sentence now, an option later?** A floor for the instance
  worker, the actor and the listener's request processes would say what the
  embedder knows, as `runner_min_heap_words` does, so it fits the rule on
  options; it is new API, so a minor release, after a measurement shows one
  of them collecting. The suggestion is the sentence in `tuning.md` for
  0.15.1, with P35.

**Still open.** Q31, N1, N2, N5, N6, O1 and O2, and Q2, Q4, Q5, Q7, Q9 and
Q11 to Q15, unchanged: nothing they name changed since 0.15.0. N3: on
`92ab802` the three shards took 59 s, 13 min 5 s and 8 min 3 s.

**Suggested order.** Merge #187 when its CI is green, since one pull request
is open at a time. Then P33 to P37 in one pull request, documentation and
comments only, with P34's `PERF.md` section and N7's sentence as Q43
decides. Then the version bump and the release section of the changelog.

**Decided, 2026-11-30.** #187 merged first. P33 to P37 are fixed before the
release, in the pull request that carries this section. Q42: the release is
0.15.1. Q43: `tuning.md` now names the three processes that cannot take a
floor yet, and a floor option comes later, in a minor release, once a
measurement shows one of them collecting. N7 stays open for that option.

Fixing them added two things the findings did not say. P34's section in
`PERF.md` also carries the toolchain versions and the sha256 of both
components, and says the numbers are single runs on the development machine,
not a gate; the changelog's Fixed entry now claims only those numbers. And
the tuning page lost "a worker host" from its title, so `features.md` and
`worker-contract.md`, which linked it by that title, say "Tuning" too.

## Before 0.16.0

Reviewed on #191's branch `second-entry` at `f83abe0`, 2026-11-30. It sits
on `main` at `fe99ecb`, where #190 merged. Since 0.15.1 (`e2cb5d6`) #190
writes a mutable i32 or i64 global that no other module can see, such as a
Rust or C stack pointer, in place in both tiers (ABI 21), and with it a
callee reached through a table keeps such a global when it traps. #191
tests both translation cache entries at the access at `full` quality (ABI
22). Still 103 modules, now 65,795 lines (65,620 at 0.15.1), and 116
suites, none new. CI on `f83abe0`: every job passed but Tests (2 of 3),
which was still pending.

| module | at `e2cb5d6` (0.15.1) | now | what grew |
| --- | --- | --- | --- |
| `wasm_core` | 3,280 lines, 19 exports | 3,349, 19 | the access site `cached/9`, 27 to 34 lines, and `either_entry/4`, 19; two `instr/4` clauses for slots |
| `wasm_global` | 93, 8 | 149, 11 and a type | `slot/2`, `held/1`, `value/1`, and a section of its module doc |
| `wasm_instance`, `wasm_exec`, `wasm_validate` | 2,309, 2,705, 652 | 2,324, 2,715, 670 | where a global lives, two interpreter clauses, `slot_globals/1` |

No module took on a new kind of work.

**What is already right.** Both `PERF.md` sections, "A global nothing else
can see, written in place" and "The second cache entry at the access", have
the gates written before measuring, a null set, both orderings and the raw
pairs with a manifest. #190 kept run 1's failed G9 and says what the next
commit changed, and its G9 ran `realbench qjs` interpreted, six pairs in
both orderings, which is what AGENTS.md asks of a change to `run/3`. The
code measured is the code merged: `02c6210` and `4eae206` do not differ in
#190's files, nor `a76c636` and `69ee431` under `src/` and `include/`. The
new cases fail where they should, run here. With `wasm_trap_effects_SUITE`
from `f83abe0` on `e2cb5d6`, `a_callee_reached_through_a_table_keeps_its_global`
fails (`[0]` where 77 is expected) and the other three new cases pass, as
`c9269b0` says: they guard the change, not a defect. With
`wasm_paged_memory_SUITE` on `5026947`, `two_regions_stay_at_the_access`
fails with 200 calls of the miss function against 2. On `f83abe0` both
pass, 9 of 9 and 2 of 2. The ABI history above the define in `wasm_jit` says
what a unit of 20 and of 21 would do. `map.md`'s `wasm_global` row,
`compiled-tier-internals.md`'s "How compiled code holds a global" and its
rewritten translation cache, and `ATTEMPTS.md`'s entry with what would
reopen it are in place. Every number in the Unreleased section is in
`PERF.md`: 28 and 1,700 writes for "dozens" and "well over a thousand"; G1,
G2 and G8 for 2%, 3% and three times; the counts for "a third or more"; R1,
R2 and Q1 for 14%, 2 to 4% and 26%; S1 and C1 for 8% and 15 to 23%. C1 is
one build a tree, but the prototype's builds (106 against 86 s, 594 against
516 s) agree with it. A snapshot image saved by 0.15.1 restores on
`f83abe0` with its i32 and i64 globals in slots, and two restores of it do
not share them, run here; `IMAGE_ABI` is still 1. No em-dash, no unlabelled
code block, no new module. P33 to P37 are on `main`.

**Found, small.**

- **P38. The Unreleased section should say what to do, and less of how.**
  - The intro names the three changes, but not that nothing changes in
    your code, nor that compiled code cached by 0.15 is compiled again and
    unit files must be built again. Both Faster entries end with that
    sentence; say it once, in the intro, as 0.15.0 did. Add that the
    `wasm-units.escript` hook builds them again on the next compile (it
    compares the ABI, `scripts/wasm-units.escript:135`), and that a file
    you made with `wasm:precompile/2` you make again.
  - The second entry's gain is at `full` only. At `baseline`, which
    `profile => script` and a script worker's `compiled => true` set, the
    access still tests one entry (`compiled-tier-internals.md:243`). Someone
    who runs QuickJS in a script worker reads 26% and gets nothing. "At the
    default quality" belongs in the entry and the intro.
  - Mechanism a reader does not need: "leaves garbage behind each time it
    moves", "Each change made garbage for the collector", "remembers the
    last two parts of a guest's memory it used, but only the first was
    reached without a function call", "made that call". What they need is
    who gains (a Rust or C guest; a guest that works across two regions of
    memory, as a database or a JavaScript engine does) and the numbers.
  - A blank line (line 29) splits the list between the two Faster entries.

  Primary problem: documentation.
- **P39. "What a memory access costs" still shows 0.15.** In
  `compiled-tier.md` the diagram puts the second entry in the helper, with a
  swap (lines 556 and 560); line 570 says "A hit costs one comparison", and
  the note at line 586 "A memory access compiles to one comparison and a
  call". At `full` both entries are tested at the access, a hit on the
  second costs two comparisons and swaps nothing, and the helper's test of
  the second entry serves `baseline` and N9's loads. The diagram needs the
  two qualities, and the text "one or two comparisons". Primary problem:
  documentation.
- **P40. The note on the ABI says there is nothing to do.**
  `compiled-tier.md:590` to 593: "Units saved by an earlier release are then
  ignored and compiled again once. Nothing to set." That is the code cache.
  A unit file you built with `wasm:precompile/2` is `{miss, abi}` at every
  boot until you build it again, and until then the module is interpreted
  and compiles in the background: a host that preloads so that it serves
  compiled code from the first request no longer does. `recipes.md`, "Change
  the compiled tier", step 2, already asks the changelog to say so; this
  note should say it too. Primary problem: documentation.
- **P41. Where a global lives is told three ways.**
  - `compiled-tier-internals.md:413` and `wasm_global`'s module doc (line
    30) say the interpreter reaches a slot through `wasm_global:get/1` and
    `set/2`. Since `4eae206` it reads the word itself, with
    `global_get_slot` and `global_set_slot` in `wasm_exec:run/3`; `get/1`
    and `set/2` serve a snapshot, a restore and constant expressions.
    `PERF.md:11880`, written before run 1, says the same and that `run/3` is
    unchanged; one sentence there pointing at run 2 is enough.
  - That page defines **slot** as one of the 16 places a unit loads into
    (line 18), then gives the bold word to a word of `#inst.version` (line
    409), and `memory.md` has a third, a page's private slot. A second row
    in the word table, "slot (of a global)", is the smallest fix; the
    code's names (`global_get_slot`, `wasm_global:slot/2`) can stay.
  - `gc.md`, "What a trap does not undo" (lines 336 to 340), says a global
    that is not a cell is saved by the call's `catch`, and that the suite
    "checks all five cases". A slot is written in place, the suite now has
    nine, and a callee reached through a table still loses the rest (N8).

  Primary problem: documentation, and naming for the second point.
- **P42. The tier's tests do not list the new group.**
  `wasm_trap_effects_SUITE`'s `both_tiers` group runs each case in both
  tiers and checks that the compiled run entered generated code, as
  `wasm_exception_SUITE`'s `compiled_frames` group does, but the test table
  in `compiled-tier-internals.md` (line 539) and `map.md`'s compiled tier
  row (line 205) name only the second. The `wasm_paged_memory_SUITE` row
  can add "and which entries an access tests". Primary problem: navigation.
- **P43. Two comments in `wasm_core` still describe one entry at the
  access.** Line 2718 says the miss function serves an access that "missed
  the first entry"; at `full` it missed both. The argument for the `last`
  order (line 2912) starts "The next access never reads the second entry:
  its hit is in the out-of-line function"; at `full` the site reads it. The
  conclusion still looks right, since a hit at the site hands on all six
  values, but this is the argument a reader checks before touching the
  order, so it should be restated. In `wasm_paged_memory_SUITE.erl` the
  comment for `forced/2` now sits above `two_wat/0` (line 1446), and line
  1491 is 88 columns. Primary problem: documentation.
- **P44. The figures for choosing a quality predate 0.16.0.**
  `compiled-tier.md:493` (QuickJS at 75.0 to 76.8 ms with `full` against
  86.1 to 87.7 with `baseline`, 129.3 s against 58.1 to compile), line 579
  and `configuration.md:143` ("runs about 14% slower") come from
  `PERF.md:3190`, many ABIs ago. #191's 26% went to `full` alone and its
  compile took 23% longer, so both gaps grew, by amounts nobody has
  measured. Until Q46 is decided, say which release the figures are from.
  Primary problem: documentation.

**Found, in the code.**

- **N8. A callee reached through a table still loses part of its state on
  a trap.** Run here on `f83abe0`: B exports a table, A calls B's function
  through it, and the function sets an i32 global and an f64 global, grows
  B's private memory by a page, drops a data segment and traps. B's next
  calls find the i32 at 77, kept; the f64 at 0.0, not 7.5; one page, not
  two; and a `memory.init` from the dropped segment that succeeds. The
  specification keeps all four. The changelog says so in one sentence; no
  page, no row in `features.md` and no case records it. When an exception
  leaves such a callee, `wasm_exec:left_callee/2` stores its state; the
  `catch` in `foreign_call/5` and `indirect_out/9` takes only an exception,
  so a trap passes with nothing stored. Primary problem: code; a sentence
  now.
- **N9. At `full`, some loads still test one entry.** A load whose cache
  only some paths use answers a tuple (`{full, mixed} -> {tuple, New}`,
  `wasm_core.erl:1379`), and `cached/9` picks the one-entry site by that
  form, not by the quality (line 2627). From `wasm_jit:dump/1`, at `full`:
  15 of 1,621 access sites in `plugin.wasm` and 68 of 12,845 in the Lua
  reactor test one entry, 0.5 to 0.9%. How often they run is not measured.
  If it is intended, the pages and the comment that say "at `full` the site
  tests both" add "except a load whose cache only some paths use"; if not,
  it is a small code change. Primary problem: documentation or code (Q47).
- **N10. Whether a global's entry is a handle is read from its shape.**
  `wasm_global:held/1` takes any `{wasm_slot, Ref, Ix}` with a reference for
  a slot, as `is_global/1` takes any `{wasm_global, Ref}` for a cell. A
  private mutable `externref` global holding a host term of that shape makes
  `wasm:snapshot/1` raise `badarg` from `atomics:get/2`, run here; a
  `{wasm_global, Ref}` there throws a `runtime_stopped` trap, as on 0.15.1;
  any other term is refused with `foreign_reference_not_snapshottable`. Only
  a host can make such a term, so the rule on what a guest supplies holds.
  Deciding by the global's index, which `#ctx.slot_globals` and
  `shared_globals` already hold, closes it, when that code is next changed.
  Primary problem: code.

**Questions for the maintainer.**

- **Q44. Which version.** Two speed-ups and a fix: no new function, option
  or error, and ABI 22. By Q42's practice that is a patch, 0.15.2, and
  0.11.2 bumped the ABI as a patch. What 0.11.2 did not have is unit files:
  since 0.14.0 an ABI change makes every unit file a user ships a miss until
  it is built again. If that is why this is 0.16.0, write it down as the
  rule, so the next release need not ask. Upgrading needs no section: the
  recipe puts "build your unit files again" in the changelog, and P38 and
  P40 say it there and in the guide. Confirm 0.16.0, and no Upgrading
  section.
- **Q45. N8 before the release?** The fix stores the callee's state when a
  trap leaves it, as `left_callee/2` does for an exception, in the `catch`
  of `foreign_call/5` and `indirect_out/9`. That is the call path, so it is
  measured as AGENTS.md asks. The suggestion: a sentence in `gc.md` and a
  row in `features.md` for 0.16.0, and the fix in a pull request of its own
  after.
- **Q46. Should a script stay at `baseline`?** `profile => script` and a
  script worker's `compiled => true` choose `baseline` for its compile time.
  0.16.0 makes `full` faster again and slower to compile, and a unit file
  moves the compile to build time. Measuring both qualities on QuickJS,
  warm and cold, answers it, after the release.
- **Q47. N9: intended?** If not, the site's choice follows the quality, and
  a count like `two_regions_stay_at_the_access`, on a load whose cache only
  some paths use, guards it.

**Still open.** Q31, N1, N2, N5, N6, N7, O1 and O2, and Q2, Q4, Q5, Q7, Q9
and Q11 to Q15, unchanged: #190 changed `wasm_instance` but not
`published/3`, `wasm_jit` only in its ABI, and `wasm_core`'s `module/4` to
`module/10` ladder not at all. N3: on `f83abe0` shard 1 took 1 min 8 s and
shard 3 7 min 24 s; shard 2 was still pending.

**Suggested order.** Merge #191 when Tests (2 of 3) is green, since one
pull request is open at a time. Then P38 to P44 in one pull request,
documentation and comments only, with N8's sentence as Q45 decides and
N9's as Q47 decides. Then the version bump and the release section of the
changelog, as Q44 decides. N8's fix, N9's if it is not intended, and N10,
each in a pull request of its own after the release, and Q46's measurement
on the Mac mini.

**Decided, 2026-11-30.** P38 to P44 are fixed before the release, in the
pull request that carries this section, documentation and comments only.
N8 and N9 get a sentence each now: N8 in `gc.md`, "What a trap does not
undo", and a row under "Not implemented" in `features.md`; N9 in
`compiled-tier-internals.md`, where it describes the two-entry site. Their
code fixes come after the release, each in a pull request of its own, as
does N10's. Q44: the release is 0.16.0, and "Cut a release" in `recipes.md`
now says that a release that changes the ABI is a minor release, because a
unit file a user ships misses until it is built again. Q45: N8's sentence
now, its fix after the release. Q46 and Q47 stay open, to be measured after
the release, and N9's code change waits on Q47.

Fixing them added three things the findings did not say. The miss
function's comment named `cached/8`, an arity the access site no longer
has; it says `cached/9` now. `compiled-tier-internals.md` says why the
interpreter takes a slot's index rather than its handle, with run 1's cost
from `PERF.md`. And the loop that runs the compiled tier's suites on that
page now runs `wasm_trap_effects_SUITE` too.

## Before 0.17.0

Reviewed on `main` at `1c08840`, 2026-12-01. Since 0.16.0 (`a8fa319`):
#194 the pdp11 findings in the guides, #195 a component's start-up core on
the single-core path (TinyGo), #197 `WASM_NIF=off` and CI on ARM Linux and
macOS, #198 a lone guest's lowered bodies, #200 a host for
`wasi:config/store`, #201 the TinyGo and Go guides, #202 snapshot storage as
a behaviour, on by default, #203 component images in files and storages,
#204 how long a component's core modules stay loaded. 107 modules (103),
67,844 lines (65,800), 120 suites (116). Four modules are new:
`wasi_config` (59 lines), `wasm_snapshot_storage` (68),
`wasm_snapshot_storage_file` (213) and `wasm_component_image_file` (522).
The JIT ABI is still 22 and the core image ABI still 1, so compiled code,
unit files and core images from 0.16.0 stay valid; a CPython image is
captured once more, because its key now covers its library. CI: `2574bbf`
passed, `012c74b` was cancelled by the shard 2 hang (N3), `1c08840` was still
running.

| module | at `a8fa319` (0.16.0) | now | what grew |
| --- | --- | --- | --- |
| `wasm_component` | 2,664 lines | 3,143, 346 functions, 18 banners | images in files, build paths, the restore's path checks |
| `wasm_file_cache` | 113 | 397 | the directory check and the private atomic write, moved from `wasm_code_cache` and `wasm` |
| `wasm_python` | 447 | 579 | the library digest, read in chunks beside the module load |
| `wasm_snapshot`, `wasm_snapshot_file` | 1,208, 623 | 1,318, 708 | `part_from_parts/5`; the frame, a body and the value codec as pieces |
| `wasm_instance` | 2,324 | 2,426 | `drop_compiled/2` and publishing a lone guest's bodies |

**What is already right.** The four new modules are in
`architecture.md`'s levels, `map.md` and an ex_doc group, and `ex_doc`
builds with no warning. Each of #198, #202 and #203 has its `PERF.md`
section with the gates written first, a null set, both orderings and the
raw files; #202 keeps its two failed G1 runs and what changed between them,
and #203 its two runs that started above the load the gates allow. Each new
case was seen failing on the commit before its step or under a mutation
that removes the check it guards; the pull requests' commits say which. A
core file keeps its bytes (`a_core_file_keeps_its_bytes`, a digest taken on
0.16.0). The upgrading page has the two storage rows, and the guides say what
the default directory is and how to turn it off. No em-dash.

**Found, small.**

- **P45. The release section needs its intro, and names too little.**
  - Released sections open with a paragraph that says what the release is
    and what to do; Unreleased has none yet. It should say: workers keep
    their images by default, in a private directory under your user's cache
    (`snapshot_storage => none` keeps nothing); a `snapshot_dir` must be
    writable only by the node's user; component images now survive a
    restart; compiled code, unit files and core images from 0.16.0 stay
    valid, and a CPython worker captures once.
  - Three new functions are in no entry: `wasm:encode_snapshot/1` and
    `decode_snapshot/2` (#202), and `wasm_component:instantiation_paths/2`
    (#203).
  - The "Faster: a long-lived guest" entry says how more than who gains:
    "publishes the others for every instance of the module once it has
    prepared 256 KiB of them", "A destroy after the first one also
    publishes what the published bodies lack". Who gains (a guest that is its
    instance's only user, a database) and the number are enough.
  - #204's entry comes first, above the new features; at release the order
    is New, Fixed, Faster, then the guides.

  Primary problem: documentation.
- **P46. The upgrading page misses two changes that ask something.**
  - A component restore whose imports build its cores on another path, or
    lack a grant, or build another module in a core's place, answered
    `internal`; it answers `snapshot_wrong_shape`, `{unresolved_import,
    Key}` or `snapshot_wrong_module`. Code that matched `internal` there
    matches these.
  - Your own test runs file images in your user's cache now, and so does
    every node a suite starts. Set `snapshot_storage => none` in the test
    configuration and give it to each peer, as this repository does
    (`test/sys.config`, and the peers of `wasm_docs_SUITE` and
    `wasm_worker_sup_SUITE`).

  Primary problem: documentation.
- **P47. Three things in the snapshot guide.**
  - "Keep a component image in a file" says a save is refused for "a
    compatibility key holding an atom". `true`, `false`, `undefined` and the
    runtime's own names are allowed, as `encode_snapshot/1`'s doc says.
  - "When a file is refused" covers only `wasm:load_snapshot/2`. A component
    load also refuses another component's file (`snapshot_wrong_module`),
    another path or number of parts (`snapshot_wrong_shape`) and a file from
    another component image ABI (`snapshot_abi_mismatch`), and a save refuses
    with `snapshot_not_representable`.
  - "Match an image to a configuration" should say what the adapter contract
    now says: what an initialisation reads from its host, configuration
    included, belongs in the key, or the image is never filed.

  Primary problem: documentation.
- **P48. The contributor pages lag the new pieces.**
  - `recipes.md`, "Change the snapshot format": the component image file has
    an ABI of its own (`wasm_component_image_file:abi/0`), bumped when its
    fields change; a worker's component key carries both ABIs; the cases are
    in `wasm_component_image_file_SUITE`.
  - `recipes.md`, "Replace an implementation behind a behaviour", lists three
    boundaries; `wasm_snapshot_storage` is a fourth, with
    `wasm_snapshot_storage_file`, `recording_image_store` in
    `test/support/`, and the storage cases of `wasm_snapshot_SUITE`.
  - `testing.md`: the fixture table and the variables lack `wasm_go_SUITE`
    and `WASM_REQUIRE_GO_FIXTURE`, and the `WASM_REQUIRE_WASMTIME_FIXTURES`
    row omits `wasm_wasi2_config_SUITE`, which CI runs with it. The test
    support list lacks `recording_image_store`, `fresh_vm` and
    `fake_component_image_adapter`. Nothing says the suites run with
    `test/sys.config`, storage off, nor that a peer a suite starts reads no
    `sys.config` and must be given `snapshot_storage => none`: #202's first
    full run filed CPython images into a real cache through two such peers.

  Primary problem: navigation.
- **P49. `wasm_file_cache`'s doc names one of its three jobs.** Since #202 it
  also judges whether a directory can be trusted (`dir_verdict/2`, for both
  caches) and writes a file atomically, readable by its owner only
  (`write_atomic/2`, for both and for `wasm:save_snapshot/2`). Its module doc
  and `map.md`'s row describe the bounded directory alone, and the module doc
  still names `wasm_snapshot_store` as the snapshot cache, where it is
  `wasm_snapshot_storage_file` now. Documentation first; the name can stay.
  Primary problem: documentation.
- **P50. `wasm_component`'s banners.** The "images in files" banner (line
  1561) comes before `acquire/1`, `release/1`, `restore/3` and the restore's
  path checks, which are snapshot code, so they read as part of the file
  format. The module doc's banner table has no row for "build paths" or
  "images in files", and its "instantiate" row does not name `entry_path/2`,
  which now decides the path for `instantiate_valid/4` and
  `instantiation_paths/2` alike. The fix moves the block below the restore,
  with no change to any line in it, and adds the rows. Primary problem:
  navigation.
- **P51. Small.**
  - `start-here.md` lists `wasm_snapshot_storage` as an extension point but
    not `wasm_snapshot_storage_file` as a supported module, though `map.md`
    marks it supported and the guide configures it with options (Q51).
  - `configuration.md`: `max_snapshot_dir_bytes` is "the disk
    `snapshot_dir` may hold"; it caps the default directory too.
  - `embedding.md`'s paragraph on prepared bodies (#198) gives the mechanism
    (256 KiB, a later destroy adds what is missing) where an embedder needs
    who gains and when.

  Primary problem: documentation.

**Found, in the code.**

- **N11. A core image with more globals or tables than its module restores
  as `internal`.** Run here on `1c08840`, with `reactor.wasm`: a file whose
  globals or tables list has one entry more than the module defines loads,
  and its restore answers `internal`, where "When a file is refused"
  promises `snapshot_wrong_shape`. `part_from_parts/5` checks those counts
  for a component's parts since #203 (`part_shape_ok/2`); `from_parts/3`
  does not, and the `shape` section a core file writes is never read. Only a
  file made by hand reaches it, and the answer is a value, not a raise.
  Running `part_shape_ok/2` in `restore_admissible/2` closes it. Primary
  problem: code.

**Maintainability.**

- **M1. `wasm_component` holds a second subsystem.** 3,143 lines and 346
  functions; the snapshot code (capture, the file form, the restore and its
  path checks) is 725 lines, between the banners at 1344 and 2069, the
  largest block in the module. It is a responsibility of its own, built on
  `wasm_snapshot` and `wasm_component_image_file`, as `wasm_snapshot` serves
  `wasm` for an instance on its own. A `wasm_component_snapshot` module
  would leave `wasm_component` the component's lifecycle and its calls. The
  snapshot suites and `wasm_component_image_file_SUITE` would cover the move
  unchanged. P50 first, either way. Primary problem: module organisation.

**Questions for the maintainer.**

- **Q48. Which version.** New public API (`wasm:encode_snapshot/1` and
  `decode_snapshot/2`, `wasm_component:save_snapshot/2`, `load_snapshot/2`,
  `encode_snapshot/1`, `decode_snapshot/2`, `instantiation_paths/2` and
  `image_paths/1`, the `wasm_snapshot_storage` behaviour and the
  `snapshot_storage` setting), a changed default and changed restore
  answers: a minor release, 0.17.0, with an Upgrading section. Confirm.
- **Q49. N11 before the release or after?** The fix is a few lines on the
  load path, which #203's G1 gate measures; the suggestion is a pull request
  of its own after the release, since only a file made by hand reaches it.
- **Q50. M1: split `wasm_component`?** After the release, if at all, as a
  move with no change in behaviour.
- **Q51. Is `wasm_snapshot_storage_file` supported?** Its options (`dir`,
  `max_bytes`) are what the guide tells you to write in `sys.config`, so the
  suggestion is yes, listed in `start-here.md` beside the behaviour.

**Still open.** N8, N9 and N10, Q46 and Q47, unchanged: nothing since 0.16.0
touched the call path through a table, the access site's choice of entries
or `wasm_global:held/1`. Q31, N1, N2, N5, N6, N7, O1 and O2, and Q2, Q4, Q5,
Q7, Q9 and Q11 to Q15, unchanged. N3: `012c74b`'s Tests (2 of 3) was
cancelled at 35 minutes with no log, and #204's first run the same way; both
passed on a rerun.

**Suggested order.** P45 to P51 in one pull request that carries this
section: documentation and comments, and P50's move of a block of
`wasm_component` with no change in it. Then the release pull request:
`## Unreleased` renamed to 0.17.0 in the changelog and in Upgrading, the
intro P45 describes, `vsn` bumped. Then the tag and the GitHub release, and
the Hex publish, which is the maintainer's. After the release, N11, and M1
if Q50 says so, each in a pull request of its own.

**Decided, 2026-12-01.** P45 to P51 are fixed before the release, in the
pull request that carries this section: documentation and comments, and
P50's move of the images-in-files block of `wasm_component`, with no line
in it changed. Q48: the release is 0.17.0, with an Upgrading section. Q49:
N11 is fixed after the release, in a pull request of its own. Q51: yes,
`wasm_snapshot_storage_file` is supported, and `start-here.md` lists it.
Q50 stays open.

Fixing them added one thing the findings did not say: the testing page now
says why a suite's peer needs `snapshot_storage => none`, with the two ways
to give it, since that is the mistake #202's first full run made.

## Before 0.18.0

Reviewed on `main` at `c615165`, 2026-12-02, with #213 read from its pull
request, which is merging. Since 0.17.0 (`e0ed91a`): #207 a core image whose
globals or tables are not its module's, refused when it is read (N11); #208 a
call into another instance enters its compiled code, a module only called
from another instance compiles, and the generator names continuations from a
pool; #209 256 code slots, 240 of them for small modules; #210 a large
module's bodies kept as bytes, and the module cache kept inside the literal
area; #211 two racy tests; #212 a loop's outside values in one tuple; #213 a
UDP socket's reconnect and disconnect on Linux. 108 modules (107), 69,634
lines (67,863), 121 suites (120). One module is new, `wasm_literal_area` (69
lines), with one header, `include/wasm_body.hrl`, and one suite,
`wasm_body_SUITE`. The JIT ABI is 24 (22), so compiled code in a code cache
is compiled again and unit files must be built again. The core image ABI is
still 1 and nothing under `src/component` changed, so core and component
images from 0.17.0 stay valid. CI on `main`: `c615165`, `8c6aeca` and
`82edece` each failed one case (N12); no run was cancelled.

| module | at `e0ed91a` (0.17.0) | now | what grew |
| --- | --- | --- | --- |
| `wasm_core` | 3,352 lines, 178 functions | 3,737, 195, 23 banners | continuations lifted by the generator (`%%% lifting`), loop environments, only the locals a construct writes |
| `wasm_code_slots` | 1,102, 60 functions, 38 exports | 1,590, 68, 41 | 256 names written out (`slot_index/1` is 266 lines of them), two pools, the key index, free slots before idle ones |
| `wasm_instance` | 2,426, 151 | 2,828, 160 | lowering a body from its bytes (`code/4`, 209 lines, in the `IR` banner, now 524 lines) |
| `wasm_jit` | 1,886, 96 | 2,137, 109 | `crossing/8`, `going_hot/3`, the small-unit choice, the identity guard, `lost/2` |

**What is already right.** `wasm_literal_area` is in `architecture.md`'s
levels, `map.md` and an ex_doc group; `ex_doc` builds with no warning and
`wasm_docs_SUITE` passes. Each of #207, #208, #209, #210 and #212 has its
`PERF.md` section, nine in all, with the gates written first, a null, both
orderings and the raw files; #209 keeps the three runs of the lifted
continuations, a null it could not read and a gate that failed in one
ordering, and #210 its failed run with a side table. The changelog's figures
are the ones `PERF.md` has (9%, 0.56 times, 6%, twice, sixty times: 152 ms to
2.5 ms), except one (P52). `architecture.md`'s tier paragraph, the 256 names
in `design-notes.md`, and the slot section of `compiled-tier.md` match the
code: 16 general slots and 240 small, a small unit being one of 256 functions
or fewer and at most 40,000 IR words, a free slot taken before an idle one.
The upgrading page has the bodies row, and `wasm_validate:body/1`, which it
names, is exported and documented. No em-dash.

**Added on this branch, as asked.** A note in `configuration.md`, "When a
cache directory is refused", linked from "Settings for production": on
Debian and Ubuntu the default umask is `002`, so a `code_cache_dir` or
`snapshot_dir` you make is group-writable and refused, with one warning, and
the node runs without it. It shows the warning, says `leaf` is the directory
and `ancestor` one above it, and gives the fix: `chmod g-w` the parents and
`mkdir -m 0700` the directory, or let the runtime create the last level, or
set `umask 022` before the directories are made. The default snapshot
directory needs nothing. `testing.md`, "Run the suites": run with `umask 022`
and take group write off a checkout made under `002` once; both are needed,
since each run makes new directories under `priv_dir`.

**Found, small.**

- **P52. The release section needs its intro, its order and one number.**
  - Unreleased has no opening paragraph. It should say: a guest that runs
    its own JIT keeps its blocks compiled and calls them compiled; a large
    module takes a fraction of the memory and loads faster; compiled code
    cached by 0.17.0 is compiled again and unit files must be built again;
    core and component images stay valid; the module cache holds at most
    half the literal area, 512 MiB on a node started without `+MIscs`; code
    that reads `#func.body` reads a new form. The two entries that each say
    "compiled code cached by an earlier version is compiled again" then
    need not.
  - Order at release: New, Fixed, Faster. "New: a module only called from
    another instance" is fourth.
  - "CPython's module went from 197 MB in the cache to 22 MB": `PERF.md` has
    194.1 MB for the module (190.5 MB of `persistent_term` growth) and
    21.6 MB. 197 is in no table.
  - "A guest that makes many small modules keeps them compiled" says how
    (240 slots, free before idle) and not how much. `PERF.md` has it: with
    the guest's JIT on, sort 101 s to 45 s, loop 109 s to 39 s, sha 6.8 s
    to 4.5 s.

  Primary problem: documentation. Before the release: yes.
- **P53. The upgrading page misses two changes that ask something.**
  - The module cache refuses a load past half the literal area: 512 MiB on
    a default node, where `max_resident_module_bytes` said 2 GiB. A node
    that cached between 512 MiB and the point where it used to abort now
    gets `module_cache_full`. The change: start the node with `+MIscs`.
  - "Smaller modules and modules from text keep the forms they had" holds
    for `wasm:compile({wat, _})` only. `wasm:load({wat, _})` encodes the
    text and decodes the bytes (`wasm.erl:155`), so a text module of more
    than 256 functions loaded that way holds `{code, Bytes}`.
  - Worth a row too: a module record built by hand, never through
    `wasm:compile/1` or `wasm:load/1`, now always runs interpreted. Build
    it through one of them to keep the tier.

  Primary problem: documentation. Before the release: yes.
- **P54. Five pages give the cache's 2 GiB without the cap.**
  `configuration.md`'s default column says 2 GiB and its text "never more
  than half the node's literal area, 1 GiB unless ..." reads as "half is 1
  GiB"; `concepts.md:290`, `embedding.md:93`, `design-principles.md:191`
  and `security.md:137` say 2 GiB alone, though `security.md:183` describes
  the cap. Say "2 GiB, and at most half the literal area: 512 MiB unless you
  start the node with `+MIscs`". Primary problem: documentation. Before the
  release: yes.
- **P55. The compiled tier's user pages lag #208 and #209.**
  - Both glossaries still say 16 slots: `compiled-tier.md:22` ("A node has
    16") and `compiled-tier-internals.md:18` (`wasm_code_0` to
    `wasm_code_15`); their own slot sections say 256.
  - `configuration.md`'s `compile_after` row counts calls "from another
    instance included" with no condition; they count only for a module of
    256 functions or fewer (`going_hot/3`), as `compiled-tier.md:56` says.
  - "When compiled code is not used" (`compiled-tier.md:444`) omits a
    module that was never validated, which #208 made always interpreted.
  - "At most about 270 MB" (`compiled-tier.md:476`, and the changelog)
    reads as a cap. The cap is 40,000 IR words a unit; 270 MB is the
    estimate from 150 sampled blocks in `PERF.md`. Say it is an estimate.
  - "Through a table" (`compiled-tier.md:52` and `:84`, the changelog):
    `call_ref` and `return_call_ref` cross the same way.
  - `compiled-tier.md:70`: a crossing interprets when the callee's
    `max_depth` is not the invocation's, not the caller's.
    `compiled-tier-internals.md:521` has it right.

  Primary problem: documentation. Before the release: yes.
- **P56. The tier's module docs lag the generator.**
  - `wasm_core`: its doc says "the compiler adds the ones it reads" (line
    57) and a comment at 347 that the OTP compiler turns the locals into
    arguments; `lift/1` does it now, as the same doc says at 69. Its table
    has no row for the `%%% lifting` or `%%% loop environments` banners,
    and the doc never names the loop's one tuple. The arity table at 46 came
    from parameters, locals and height (`subset.erl`), so it is an upper
    bound now.
  - `wasm_exec`: the doc names `do_call/4` and `wasm_jit:entry/3` as the
    ways into generated code, not `cross/6` to `wasm_jit:crossing/8`.
  - `wasm_code_slots`: see M2. Also: `claim_loading/3` answers `no_slot`
    "when every slot is held", but it takes general slots only; and the
    example matches `ok` from `lease_call/2`, which answers `{ok, Gen}`
    (older than these pull requests).
  - `compiled-tier-internals.md`: the lifecycle diagram (line 81) stops at
    "a stale stamp interprets this call"; since #209 the instance forgets its
    slot and adopts the code again or counts toward a new compile
    (`lost/2`). The ABI paragraph (line 544) ends at 23; 24 is the loop's
    one tuple.

  Primary problem: documentation. Before the release: yes.
- **P57. Nothing leads a contributor to the bytes path.**
  - `map.md` lists `wasm_body_SUITE` in no row, and `wasm_literal_area` is
    not in the module cache's area row. `testing.md` sends you to those rows.
  - `adding-an-instruction.md` does not say that an instruction holding a
    body must also go into `wasm_decode_code:next/1`, which answers those
    four alone, and be lowered by `wasm_instance:code/4`, nor name
    `wasm_body_SUITE`, which checks both forms answer the same.
  - `wasm_body_SUITE` skips its real-guest case without `lua_reactor.wasm`;
    the skip table in `testing.md` and the "used by" column in
    `fixtures.md` do not list it.

  Primary problem: navigation. Before the release: yes.
- **P58. The module docs lag #210.**
  - `wasm_decode`: "copies out only names, data segments and the custom
    sections"; it copies the code section too (line 219).
  - `wasm_decode_code`: says nesting spares a pass and a flat stream would
    be scanned again; `next/1`, new and exported, is a flat stream, and the
    doc never names it.
  - `wasm_instance`: its table points "turning one body into IR" at `ir/2`
    alone; no row for a body held as bytes or `code/4`.
  - `wasm_exec.hrl:55`: `{lazy, Body}` holds "the decoded instructions",
    typed `[term()]`; it holds `#func.body`, which can be `{code, Bytes}`.
  - `wasm_module_cache`: "the first instance destroyed publishes them"; it
    publishes only when `wasm_literal_area:fits/1` says so, and the doc names
    neither the area nor the cap.
  - "Below `?LAZY_THRESHOLD`" (`wasm_exec.hrl:64`, `wasm_instance.erl:402`):
    the test is `> 256`, so 256 functions are lowered up front. "At or
    below".
  - `architecture.md:276`: "the decoded body is never built" holds on the
    default path; unfused and for the compiler it is decoded first
    (`wasm_instance.erl:1159`). And line 204 still says "all hundred and
    two" modules.

  Primary problem: documentation. Before the release: yes.
- **P59. `snapshots.md`, "When a file is refused", names the globals and
  tables shape checks, not memories.** A wrong memory count or limits is
  refused with `snapshot_wrong_shape` too (`mems_ok`, older than #207). One
  line. Primary problem: documentation. Before the release: yes.
- **P60. The bench index lags.** `bench/paths/README.md`, which
  `measuring.md` says describes each arm, has no entry for `blockcompile`,
  `crossbench` or `modulesize`, new with #208 and #210, nor for the older
  `gapref`. The recipe "gate cold compile time" (`recipes.md:154`) names
  neither bench. Primary problem: navigation. Before the release: yes,
  cheap.
- **P61. `ATTEMPTS.md` has no line for what these pull requests dropped.**
  It calls itself the index of decisions, and AGENTS.md sends you there
  before you propose an optimisation. `PERF.md` records, and `ATTEMPTS.md`
  does not index: #210's side table of stack heights (G1 failed for lua,
  CPython and the kernel), its two other ways to lower from bytes (a decoder
  step, R1 1.80 to 1.99; a fold, G6 failed), and a lifted continuation
  given its outside values before its arguments (#209, G2 failed in one
  ordering). Primary problem:
  navigation. Before the release: no, but cheap to carry in the same pull
  request.
- **P62. Small.**
  - `CONTRIBUTING.md`, "Run the checks", is where you first run
    `rebar3 ct`; one line pointing at the umask paragraph of `testing.md`
    would save a Debian or Ubuntu contributor the 24 failures.
  - After #213, a WASI 0.3 disconnect can answer an errno when another
    socket took the port in between; no page says so, and none needs more
    than the changelog entry.

  Primary problem: documentation. Before the release: the first, yes.

**Found, in the code and the tests.**

- **N12. Three cases failed once each on `main`'s CI since 0.17.0.**
  - `a_module_only_called_through_a_table_gets_compiled` in
    `wasm_jit_lifetime_SUITE`, new with #208, at `8c6aeca` on
    `ubuntu-24.04-arm`: 3 of 7 entries ran
    compiled where the case expects 7. The case has not changed since;
    #209, merged after, changed what happens when a slot is reused, which
    may be the cause. Not reproduced here.
  - `wasm_module_cache_SUITE:a_waiter_that_gave_up_leaves_no_claim` at
    `82edece` on macOS, a timeout; unchanged since August.
  - `wasm_worker_sup_SUITE:a_request_whose_record_was_lost_is_removed_at_start`
    at `c615165` on macOS, the case known to flake on a loaded host.

  #211 fixed two other races, in `wasm_jit_lifetime_SUITE` and
  `wasm_component_snapshot_SUITE`. Primary problem: tests. Before the
  release: the first should be understood (Q56); the release commit's CI
  should pass, on a rerun if need be.

**Maintainability.**

- **M2. `wasm_code_slots` does more than its doc says.** 1,590 lines (1,102),
  68 functions, 41 exports, six ETS tables and three banners, the `api` one
  776 lines long. Its doc covers slot claims and leases, the two pools and
  the free-before-idle order. It also holds the key index, the compile
  budget (`acquire/2`, `release_budget/0`, `budget/0`, `compilers/0`), the
  directory verdicts of both caches (`cache_verdict/2`, which
  `wasm_code_cache` and `wasm_snapshot_storage_file` call), diagnostics,
  the configuration it watches, and hot counts. Documentation first: a
  table of those jobs in the module doc, with a banner each inside `api`.
  Whether the verdicts and the budget belong in the slot server, or live
  there because it owns the tables, the repository does not say (Q55).
  `wasm_code_slots_SUITE` and `wasm_jit_bounds_SUITE` would cover a move.
  Primary problem: module organisation.

**Questions for the maintainer.**

- **Q52. Which version.** `#func.body` changed for code that reads
  `wasm.hrl`, the module cache refuses earlier, `compile_after => 0` now
  compiles a small module at instantiation, and the ABI moved: a minor
  release, 0.18.0, with an Upgrading section. Confirm.
- **Q53. Is `wasm_code_slots:compilers/0` public?** Exported and documented,
  in the "Internals: compiled tier" ex_doc group, named on no page; you read
  the same number from `wasm_jit:compile_limits/0`. The suggestion is
  internal, with no changelog entry.
- **Q54. `wasm_literal_area` and the OTP rule.** It reads
  `erlang:system_info({allocator, erts_mmap})`, a documented call whose
  answer OTP calls implementation-dependent. If the shape changes, `size/0`
  answers `undefined` and the cap goes, silently; the `+MIscs 160` case in
  `wasm_module_cache_SUITE` would then fail. Is it inside "only documented
  OTP APIs", or a third exception for AGENTS.md and
  `wasm_architecture_SUITE` to list?
- **Q55. M2: why do the directory verdicts and the compile budget live in
  `wasm_code_slots`?** Documentation first either way; a split only if the
  answer is "no reason but the tables".
- **Q56. N12's first case before the release?** It tests a feature this
  release adds, and it failed with most of the crossings interpreted.
- **Q57. The umask paragraph.** The brief said "`umask 022`, or `chmod -R
  g-w` the checkout". Each run makes new directories under `priv_dir`, so a
  shell at `002` fails even on a fixed checkout; the page asks for both.
  Confirm.

**Still open.** N8, N9 and N10, Q46 and Q47: #208 adds a way into a callee
(`cross/6`), but the catch that takes only an exception is unchanged; not run
again. Q50 (M1, split `wasm_component`), Q31, N1, N2, N5, N6, N7, O1 and O2,
and Q2, Q4, Q5, Q7, Q9 and Q11 to Q15, unchanged. N3: no run on `main` was
cancelled since 0.17.0. N11 is fixed, by #207.

**Decided, 2026-12-03.** The maintainer asked for P52 to P62 before the
release, P61 included, and answered:

- Q52: 0.18.0.
- Q53: `wasm_code_slots:compilers/0` is internal: no changelog entry, and the
  module stays in the "Internals: compiled tier" group.
- Q54: an exception. AGENTS.md lists `erlang:system_info({allocator,
  erts_mmap})` in `wasm_literal_area` as the third, and
  `only_documented_otp_calls_are_made` now fails on any reading of an
  allocator's information that `implementation_dependent/0` does not list.
  Seen failing with the entry removed.
- Q56: understood before the release. The case failed 7 times in 120 runs
  at `8c6aeca`, each time with 3 of 7 entries compiled, and passed 120 of
  120 on `main` (`616c192`). At `8c6aeca` a claim took the module's home slot
  first even when it held another module's idle code; the case's two modules
  are built from text, so their keys are references and B's home slot was
  A's about one time in sixteen, which replaced A's code before the count.
  #209 takes a free slot before an idle one, which fixed it. No change.
- Q57: both, as the page says.
- Q55 is not answered; M2 is documented (a table of the server's jobs in its
  module doc) and nothing is moved.

**Fixed on this branch.** P52 to P62, with the umask notes above. Also
`CONTRIBUTING.md`'s count of pinned module cycles (four, not three).

**Suggested order.** P52 to P62 in one pull request that carries this
section and the umask notes: documentation and comments only. Then the
release pull request: `## Unreleased` renamed to 0.18.0 in the changelog and
in Upgrading, the intro P52 describes, `vsn` bumped. Then the tag and the
GitHub release, and the Hex publish, which is the maintainer's. N12's first
case before the release if Q56 says so; M2 after, if Q55 says so.

## Release review after 0.18.0 (2026-12-03)

Compared tag `0.18.0` with `main` at `2b5efc5`. Two changes merged:
#216 reduces peak memory when loading a large binary module, and #217
batches table writes when restoring references between a component's
cores. Reviewed the changelog, Upgrading, Tuning, the decoder and snapshot
module docs, the function-body record, and both entries in PERF.md.

**P63. Add the binary loader to the release notes.** The Unreleased section
covers only component image restore. Add a sentence explaining that large
binary modules now validate one function body at a time. On the Mac mini,
a cold load of the Linux kernel dropped from 1,357 MiB peak process RSS
to 176 MiB. The public decoder still returns decoded instructions. [Loader
measurements](PERF.md#peak-memory-during-a-binary-module-load).

Tuning already gives the process heap floor and cap for binary modules.
The existing restore note describes the affected tables; the measured 326.6 to 72.4 ms
is the full calculator call using a restored image. The compiled-code
ABI is still 24. Neither change alters the image format or requires an
embedder to migrate. [Component restore
measurements](PERF.md#restoring-a-components-references-to-sibling-functions).

**Decision.** The maintainer approved P63 and requested all changes since
0.18.0 in the changelog. The release notes cover both runtime changes and
the module cache test update.

## Release review after 0.18.1 (2026-12-04)

Compared 0.18.1 with main at 2aa5952. PR #219 batches aligned writes
into guest memory. PR #220 changes how an indirect call enters another
instance and how an indirect tail call replaces its frame. PR #221
prepares a small cached module's default instruction form at load.
Reviewed the corresponding measurements, feature guide, architecture,
compiled-tier guides, unit loader, changelog and upgrade instructions.

- The feature guide still described an indirect tail call into another
  instance as an ordinary call that grows the stack. Describe the
  callee's state, the discarded frame and exception handlers.
- The upgrade guide needs the action for embedders shipping unit files.
  The generated ABI moved from 24 to 26. The preload header check
  returns `{miss, abi}` for a 0.18.1 unit. Document the rebuild hook
  and distinguish shipped units from the runtime's on-disk cache.
- The changelog only mentioned small cached modules. Include all three
  PRs and the cold-load and cache-size cost of sharing small functions.
  Scope the memory-write and indirect-call numbers to the operations
  measured. SQLite and the Linux guest gave mixed application results.

The release documentation addresses all three findings. The release
recipe calls for a minor version when generated code changes ABI.

Verified the upgrade in two fresh OTP 29 VMs. The first, on 0.18.1,
wrote a compiled unit and captured a core and component after each
incremented its counter once. On 0.19.0 the old unit returned
`{miss, abi}`, the rebuilt unit preloaded, and each restored counter
returned two on the next call. The maintainer will handle Hex publication.

## Release review after 0.19.0 (2026-12-06)

Compared tag `0.19.0` (`c02915c`) with `main` at `ec2ad03`, after six pull
requests: #224 a continuation takes only live locals, #225 small i64 values
stay small, #226 a compiled unit is named by the kind of memory it is for,
#227 the opt-in `native` memory and its NIF, #228 two i64 loads in one
call, #229 a continuation with one call put where the call is. It was
written on the head of the stack before the last four merged, and `main`
is that tree. 109 modules (108), 71,290 lines (69,899), 123 suites
(121). One module is new, `wasm_mem_nif` (224 lines), with `c_src/
wasm_mem_nif.c` (814 lines) and two suites, `wasm_native_memory_SUITE` and
`wasm_native_kind_SUITE`. The generated-code ABI is 31 (26) and the unit
file format is 2 (1), so unit files have to be built again. Image formats
did not change.

| module | at 0.19.0 | now | what grew |
| --- | --- | --- | --- |
| `wasm_core` | 3,798 lines | 4,480, 27 banners | liveness (`carries/1`), continuations put in place (`in_place/1`, `place/4`), the native access and the paired load |
| `wasm_memory` | 1,505 | 1,788 | the `native` clauses beside each operation, `create_native/3`, `grow_native/4` |
| `wasm_jit` | 2,147 | 2,226 | the kind in a unit's key, the preload check for the memory library |
| `wasm_keeper` | 1,527 | 1,579 | publishing a region's growth, retiring a region |

**What is already right.** `wasm_mem_nif` is in `map.md`, `architecture.md`
and an ex_doc group, and `ex_doc` builds with no warning. The README,
`AGENTS.md`, the design principles and `security.md` no longer say the file
NIF is the only native code, and `memory.md` has when to use the native
kind and what it trades. Each of the six changes has its `PERF.md` entry
with gates written first; three record a gate that failed and was not
moved (the native memory's 10%, the single-site claim and its entry count,
the end gate of the pair). `ATTEMPTS.md` has the 32-bit slots, the three
ways to make fewer memory calls that were not built, and the
value-answering block. `nif.md` covers both libraries, and CI's NIF checks
and the ThreadSanitizer job run `wasm_native_memory_SUITE`. `c_src` is in
the Hex package's files. No em-dash.

**Found.**

- **P64. `wasm:precompile/2` does not document `memory`.** The option is
  what builds a unit for a native memory, `memory.md` tells the reader to
  pass it, and neither the function's doc nor its spec has it: a caller who
  follows the guide breaks the spec. Add it to both. Its refusal message
  names `words32`, which no memory can be (Q59).
- **P65. Three pages still describe one NIF.** `wasi.md`'s glossary says
  "only one small, optional file NIF exists", its build paragraph says
  `WASM_NIF=off` builds without "the NIF", and `features.md`, Platforms,
  says CI runs "with the optional file NIF built". Each should name both
  libraries, and one of them should say that `WASM_NIF=off` leaves out
  both.
- **P66. `memory.md` does not say how the memory library gets built.** It
  says a native memory is refused "where the library is not built" and
  stops. Say it is built by `rebar3 compile` when there is a C compiler,
  on the platforms the file NIF is, that `wasm_mem_nif:available/0`
  answers whether it is there, and link the build section of `wasi.md`.
- **P67. `compiled-tier.md` does not show a unit for a native memory.**
  "Build compiled code ahead of time" explains that a unit is for one
  kind, and its `wasm_modules` example has no `memory`. Add the entry with
  `memory => native`, the file name it writes, and the miss a node without
  the library answers.
- **P68. The ABI history in `compiled-tier-internals.md` skips 29 and
  30.** It goes from 28 to 31. Add the native kind and the paired load.
- **P69. `wasm_core`'s "Where things are" table has no row for what this
  release added.** Three rows: a continuation put in place (`in_place/1`,
  under `%%% continuations put in place`), an access to a native memory
  (`native_load/5`, `native_store/6`), two loads in one call
  (`second_load/2`).
- **P70. The release section of the changelog.** It needs its opening
  paragraph, and its order: the two changes every guest gets first, then
  the native memory, then the unit file note. The paired load has no
  entry; fold it into the native memory's. "10% faster" is 9.7% measured:
  say "about 10%".
- **P71. Nothing points a reader with a slow 64-bit guest at the native
  memory.** `tuning.md` is where they look. One row: a guest that works on
  64-bit values with a large memory, linking `memory.md`.

**Code, no action asked before the release.**

- **C4. `wasm_core` is 4,480 lines.** It was the largest module and grew
  by 682. Its responsibilities are still one pipeline (subset, liveness,
  generation, lifting, memory access), and the banners and the table make
  it navigable, so this is genuine complexity and not a split to make now.
  The memory access part (the translation cache, the miss functions, the
  native access, about 900 lines under seven banners) is the piece with
  the clearest boundary if it is ever split.
- **C5. `wasm_memory` holds two kinds in one module.** Each operation has
  a `words64` clause and a `native` one. With two kinds that is readable;
  a third would make a behaviour per kind the better shape.

**Questions for the maintainer.**

- **Q58. The version.** Generated code changed ABI, the unit file format
  changed and a kind of memory is new: 0.20.0 by the release recipe.
- **Q59. `words32` in the public type.** `wasm_memory:kind/0`,
  `wasm_unit_file` and the precompile message name `words32`, and
  `wasm_memory:new/3` refuses it as unavailable. Keep it as a reserved
  name, or take it out until a kind of that name exists?
- **Q60. A shard that hung once.** On #227, at `fd31ebb`, the Linux job
  "Tests (3 of 3)" ran for 35 minutes where it takes 9 and was cancelled
  at its limit; its log was not kept, so the suite it was in is not known.
  The same shard passed on the next push of #227, on every run of #228 and
  #229 with the same code, and four times in a Linux container. Nothing
  points at a cause. Release with it noted, or hold for more runs?

**What CI showed on the way in.** ThreadSanitizer ran on `wasm_mem_nif`
for the first time and reported nothing with a NIF frame, on #227, #228
and #229. Its job failed once, on a test and not a report:
`a_dropped_memory_is_unmapped` reserved a terabyte at a time, which stops
fitting in the address space a sanitizer leaves; it now reserves 64 GiB.
`an_unpublished_growth_is_undone_for_a_dead_grower` failed once on Linux
because the test killed the grower after the keeper and the grower
sometimes reached the next keeper first; the keeper's hook now kills both.
Two macOS shards failed on a `git` fetch of the test suites, and one on
`wasm_worker_kernel_SUITE`, `cleanup_capacity_refuses_admission`, which
passed on the next run and is in code this release did not touch.

**Suggested order.** P64 and P70 before the release, since one is a public
function whose doc is wrong and the other is the release's own text; P65
to P69 and P71 in the same documentation pull request, an hour's work
together; C4 and C5 stay as notes.

**Decision.** The maintainer asked for P64 to P71 in one pull request
before the release, with C4 and C5 left as notes, and the release as
0.20.0 (Q58). `words32` goes from the public API (Q59): the type, `kinds/0`,
the unit file's specs, the precompile message and the handle's unused
`pages32` field. A unit file keeps 1 reserved between 0, `words64`, and 2,
`native`, so the file format does not move. The handle's layout does, by
that one field, so the ABI is 32: a unit for a native memory reads the
library's region by position, and no release had 31. The shard that hung
once is noted here and does not hold the release (Q60); `main`'s runs after
the last merges were green.

This pull request does all of it. The release section of the changelog has
its opening paragraph, the changes every guest gets first, the paired load
inside the native memory's entry and "about 10%".

**Release.** Released as 0.20.0 from main at e826f13, a minor version since
the generated-code ABI moved from 26 to 32. The release renames the
unreleased sections of the changelog and of the upgrade guide, and points
the changelog's links at the tag.

Verified the upgrade in two fresh OTP 29 VMs. The first, on 0.19.0, wrote
a compiled unit, captured a core after its counter was incremented once,
and saved a component image. On 0.20.0 the old unit returned
`{miss, format}`, the rebuilt unit preloaded, the restored core's counter
returned two on the next call and the component restored with the value it
was saved with. The maintainer will handle Hex publication.

**The shard that hangs.** Q60 said once; CI's history says four times since
2026-12-03. The Linux x64 job "Tests (3 of 3)" was cancelled at its limit,
with no log kept, on `90f2c89` (the 0.18.1 release), on `c02915c` (the merge
of 0.19.0), on `fd31ebb` (#227) and on `b6981bf`, this release's first run.
Each passed when run again, and none of the 33 other runs of that job
since the first one hung. The first two are from before the native memory existed, so that
library is not the cause. The same shard on arm64 Linux and on macOS has not
hung. The cause is still not known. Pull request #232 makes a shard stop
itself before the job's limit, with a crash dump, so that the next one says
where it was.

## Release review after 0.20.0 (2026-12-07)

Compared tag `0.20.0` with `main` at `03a695f`, after five pull requests:
#232 a hung CI shard stops itself and keeps a crash dump, #223 the WASI
runners pass the compiled tier's options to the guest's modules, #233 a
guest thread no longer copies whole instances and takes the caller's heap
floor and ceiling, #234 `wasm_jit:executed_functions/1`, #235 the runners
take `memory => words64 | native`. 109 modules (109), 71,468 lines
(71,290), 123 suites (123). No module is new. The generated-code ABI is
still 32 and no file format changed, so unit files and images from 0.20.0
load as they are.

| module | at 0.20.0 | now | what grew |
| --- | --- | --- | --- |
| `wasi_preview2` | 1,293 lines | 1,348 | the runners' option lists, `core_opts/1`, `memory_kind/1` |
| `wasm_instance` | 2,862 | 2,912 | the module's record of what ran (`ran/2`, `ran_table/1`, `executed_in_module/1`) |
| `wasm_jit` | 2,230 | 2,250 | `executed_functions/1` |
| `wasm` | 1,728 | 1,749 | `extern_sibling/2` names its instance by id |

**What is already right.** Each change has its tests, failing on the
commit before it, and its page: `wasi-0-2.md` has the runners' tier and
memory options and the option table rows, `wasi-0-3.md` says 0.3 takes the
same, `compiled-tier.md` shows a component's unit and points the hot-list
step at `executed_functions/1`, `tuning.md` says a threaded guest's caller
needs a floor and what N threads cost, `memory.md` sends a WASI command to
the runners' option, `start-here.md` names the new function. `PERF.md` has
"A guest thread's process" (with a gate that failed on 0.19.0's code and
passed on 0.20.0's, both recorded) and "Which functions any process ran"
(four gates, every pair of the bimodal one listed). No em-dash.

**Found.**

- **P72. `wasm:precompile/2` names the wrong function for a hot list.** Its
  `functions` option says `compiled_functions/1` and `executed/1` give one.
  `executed/1` answers for the calling process only, which is what a
  threaded guest cannot use; name `executed_functions/1`.
- **P73. `wasm_jit:executed/1` still tells you to ask every process.** Its
  doc says to ask in each process that runs the guest and take the union.
  Say what it answers (this process) and point to `executed_functions/1`
  for the union.
- **P74. The rule #233 relies on is written nowhere a contributor reads.**
  A function placed in a core's function table must not hold an instance
  record: a thread process copies every table at its start, without
  sharing, and one closure holding the instance cost beam.wasm 137 million
  words a thread. `wasm_component_coop_threads_SUITE`'s
  `no_core_function_holds_an_instance` enforces it. Say it in
  `component-internals.md`, "Cooperative threads" (a thread starts with
  the instances, takes the caller's heap floor and ceiling) and in "Where to
  add things" (capture an instance's id and `wasm_instance:lookup/1` it).
- **P75. The worker pages say `max_heap_words` bounds the runner.**
  `worker-reference.md` and `worker-internals.md` ("Why `max_heap_words`
  is applied at spawn") should add that a component guest's threads and
  stackful tasks take the runner's floor and ceiling too.
- **P76. The changelog's release section.** It needs its opening
  paragraph and an order by what a reader gains: the guest-thread fixes
  first (12 to 16 GB down to about 190 MB for a beam.wasm boot, and 20 s
  against 53 with a floor), then the runners' options (tier and memory, one
  entry or two), then `executed_functions/1`.
- **P77. The upgrade guide has no 0.21.0 section.** Two changes can change
  what running code does: a guest thread inside a worker is now bounded by
  `max_heap_words` (before, it had no ceiling), and `profile`,
  `compile_quality` and `compile_after` given to a runner now take effect
  (before, they were ignored; a caller who passed `profile => script` now
  gets a background compile). The runners also refuse a `memory` value
  they do not know, where they ignored it. See Q61.

**Code, no action asked before the release.**

- **C6. Two option lists in `wasi_preview2` must stay in step.** The
  command runner and `serve_options/1` each list the keys that go to the
  cores and not to the import builder; #235's review found `memory`
  missing from one of them. One macro for the keys the cores take, used by
  both lists and by `core_opts/1`, would make a new option impossible to
  route to one runner only.
- **C7. The cached module's entry has its shape in two modules.**
  `wasm_module_cache` builds `{Module, Prep, Ran}` and `wasm_instance`
  matches it in four places. An accessor in one module, or a record, would
  keep the next element from being added to one side only.

**Questions for the maintainer.**

- **Q61. An upgrade section for 0.21.0?** The decision recorded so far is
  one section per breaking release. None of this release's changes breaks
  an API, and each one makes a documented option do what it says; P77's two
  changes still alter what running code does. Add a short section, or
  leave them to the changelog?
- **Q62. The version.** No ABI or format change, new public options and a
  new function: 0.21.0, as the release request says.

**CI.** No shard has hung since #232 merged: the five runs on `main` since,
and every pull request run, passed; #235's merge run was in progress when
this was written. Locally, `p2_http_outbound_request_timeout` fails on a
network whose gateway answers port 80 for any address (TEST-NET-3's
203.0.113.12 connected in 0.04 s), in both the 0.2 and 0.3 program suites;
CI passes it.

**Suggested order.** P72, P73 and P76 before the release (a public
function's doc and the release's own text); P74, P75 and P77 in the same
documentation pull request; C6 and C7 as notes, or C6 in that pull request
since it is a one-macro change with the test it already has.

**Decision.** The maintainer asked for P72 to P77 and C6 in one pull
request before the release, C7 left as a note, an upgrade section for this
release (Q61) and the version 0.21.0 (Q62).

This pull request does all of it. C6 is one macro, `?RUNNER_KEYS`, which
both runners take out of what the import builder sees. The upgrade section
names the three changes to what running code does: the runner's tier
options now act, an unknown `memory` is refused, and a guest's threads are
bounded by the worker's `max_heap_words`.

**Release.** Released as 0.21.0 from main at 25e9cb3, a minor version for
the new runner options and `wasm_jit:executed_functions/1`; the
generated-code ABI stays 32 and no file format changed. The release renames
the unreleased sections of the changelog and of the upgrade guide, and
points the changelog's links at the tag.

Verified the upgrade in two fresh OTP 29 VMs. The first, on 0.20.0, wrote a
compiled unit, captured a core after its counter was incremented once, and
saved a component image after one bump. On 0.21.0 the 0.20.0 unit
preloaded with no rebuild, the restored core's counter returned two on the
next call and the restored component's bump returned two. The maintainer
will handle Hex publication.

## Release review after 0.21.0 (2026-12-08)

Compared tag `0.21.0` with `main` at `4da406e`, after four pull requests:
#238 three worker and reaper faults that could stop a node doing work
without saying so, #239 the native-memory advice for 32-bit guests, #240 the
records of the 0.21.0 generated-code screen, #241 compiled code reaches a
memory the module fixes without the translation cache. 109 modules (109),
71,727 lines (71,474), 123 suites (123). No module is new. The
generated-code ABI is now 33, so unit files built by 0.21.0 are refused
(`{miss, abi}`) and must be built again; no other file format changed.

| module | at 0.21.0 | now | what grew |
| --- | --- | --- | --- |
| `wasm_core` | 4,482 lines | 4,585 | `fixed_access/8`, `fixed_slow_fn/1`, the `fixed` case of `tag_bindings/4` |
| `wasm_worker_reaper` | 1,697 | 1,770 | `validate_options/1`, `validate_manager_options/1`, a bounded `write_record/2` |
| `wasm_jit` | 2,251 | 2,289 | `single_chunk/1` and `kept/2` decide a fixed memory |
| `wasm_validate` | 696 | 719 | `grown_memories/1` |
| `wasm_script_worker` | 2,297 | 2,315 | `artifact_timeout` |

**What is already right.** Each change has its tests, each seen failing on
the code before it (#241: five deliberate faults, each caught by its own
case). `worker-reference.md` has `artifact_timeout` and the values each
reaper setting takes; `memory.md`, `tuning.md`, `guests.md` and
`compiled-tier-internals.md` say how a fixed memory is reached and what
32-bit guests gain from a native one; `compiled-tier.md` already explains
the ABI and the rebuild a new one asks for. `PERF.md` has "A native memory
under QuickJS and SQLite" and "A memory the module fixes, reached without
the cache", every pair listed; `ATTEMPTS.md` has both screens' dropped
candidates. No em-dash.

**Found.**

- **P78. `wasm_core`'s map of where things are misses the third memory
  path.** Its table names the cached path (`access/7` and its banners) and
  the native one (`native_load/5`); add a row for a memory 0 that is one
  array for good: `fixed_access/8`, `fixed_slow_fn/1`, and the `fixed`
  case of `tag_bindings/4`. `concepts.md`'s entry for **translation cache**
  should say it is not used for such a memory.
- **P79. The upgrade guide has no section for this release.** Three things
  change what an upgrade does: unit files must be built again (ABI 33); a
  `reaper_options` value a setting cannot take now refuses the start, of
  the `wasm` application itself for `max_cleanup_jobs` and
  `cleanup_queue_len`; a script worker's start fails after 30 seconds of
  `artifact/1` unless `artifact_timeout` says otherwise.
- **P80. The changelog's release section.** It needs its opening paragraph
  and an order by what a reader gains: the fixed memory (and the rebuild it
  asks for) first, then the three worker faults, then the corrected advice.
- **P81. `worker-internals.md` does not say what happens when a journal
  writer fails.** The reaper now watches the writer for the length of a
  synchronous write and gives up after 30 seconds, killing a wedged writer,
  so it restarts under its supervisor instead of waiting for ever; and the
  artifact load, already in a process of its own ("Why the artifact is
  loaded in a process of its own"), is now bounded by `artifact_timeout`.
  A sentence in each place.

**Code, no action asked before the release.**

- **C7 (still open).** The cached module's entry has its shape in two
  modules.
- **C8. Two walks over every function body in `wasm_validate`.**
  `written_tables/1` and `grown_memories/1` repeat the same descent through
  blocks, loops, `if`s and `try_table`s, each with its own instruction
  clauses. One walk taking the clause as a fun would keep the next module
  fact from copying the descent a third time.

**Questions for the maintainer.**

- **Q63. The version.** The release request says 0.22.0, a minor version
  because the ABI moved from 32 to 33 and unit files must be rebuilt. Kept.

**CI.** The four runs on `main` since 0.21.0 passed. The run on the
0.21.0 merge itself failed once on macOS: `wasm_worker_kernel_SUITE`,
`typed.the_job_deadline_bounds_the_whole_chain`, whose marker file did not
appear within 60 seconds while the reaper logged its actions as out of
deadline. It has not failed since, here or on any pull request, which reads
as a timing case on a loaded runner; it is listed as T1 below so it is not
lost. #240's pull request run had one test shard stall at 28 minutes, and
#241's one macOS job fail while downloading Erlang/OTP; both reran green
and neither touched the code under test.

- **T1. A worker deadline case that failed once on macOS.** Worth reading
  for a fixed wait that a slow runner can miss, before it fails a release
  run again. Not a release blocker.

**Suggested order.** P78 to P81 in one documentation pull request before
the release; C7, C8 and T1 as notes.

**Decision.** The maintainer asked for P78 to P81 in one pull request
before the release, C7, C8 and T1 left as notes, and the version 0.22.0
(Q63).

This pull request does all four. `wasm_core`'s table has a row for the
fixed path and the glossary says a fixed memory has no cache; the upgrade
guide has a 0.22.0 section naming the rebuild, the reaper's value checks
and the artifact timeout; the changelog's section has its opening paragraph
and leads with the fixed memory; `worker-internals.md` says how a journal
writer's death or silence now ends in a restart, and that the artifact load
is bounded.

**Release.** Released as 0.22.0 from main at dfb3ea7, a minor version
because the generated-code ABI moved from 32 to 33 and unit files must be
built again; no other file format changed. The release names the
changelog's section and points its upgrade link at the tag.

Verified the upgrade in two fresh OTP 29 VMs. The first, on 0.21.0, wrote a
compiled unit, captured a core after its counter was incremented once, and
saved a component image after one bump. On 0.22.0 the 0.21.0 unit was
refused with `{miss, abi}` and a new instance of its module answered its
first call right without it; the restored core's counter returned two on
the next call and the restored component's bump returned two. The
maintainer will handle Hex publication.

## Release review after 0.22.0 (2026-12-09)

Compared tag `0.22.0` with `main` at `c1574b9`, after six pull requests:
#244 the records of the inferred-profiles screen, #245
`wasm_jit:mark/1` and `executed_functions/2`, #246 why a BEAM assembly back
end was stopped, #247 the `is_integer/3` range screen for narrow native
loads, #248 the two suites that assumed OTP 29.2's removed in-place append,
#249 the CPython reactor unit built since a mark. 109 modules (109),
71,884 lines (71,728), 123 suites (123). No module is new. The
generated-code ABI is still 33, so unit files built by 0.22.0 load; no file
format changed. Only #245 changed what the runtime does; #248 changed tests,
comments and `memory.md`; the other four are records and pages.

| module | at 0.22.0 | now | what grew |
| --- | --- | --- | --- |
| `wasm_instance` | 2,912 lines | 3,006 | the record of what ran: `ran_table/1`, `executed_in_module/1`, `mark/1`, `executed_since/2`, `mark_moved/2`, and the held bodies a mark sets aside |
| `wasm_jit` | 2,289 | 2,327 | `mark/1`, `executed_functions/2` |
| `wasm` | 1,750 | 1,764 | one comparison in `invoke_at/6` for a module that keeps a record |

**What is already right.** #245's cases were each seen failing first, and
its control case (the set-aside switched off) records nothing after the
mark, as it must. `compiled-tier.md` step 1 shows the mark, `start-here.md`
lists `mark/1` and `executed_functions/1,2` among the supported functions,
and `python.md` has the recipe for a CPython reactor with both modes'
measurements. #248's suites were each seen failing on a broken build on
OTP 29.1.3 and 29.2. Every claim cites a `PERF.md` section that exists
("Recording only what requests run", "Appending on OTP 29.2", "A CPython
reactor unit built since a mark"); `ATTEMPTS.md` has both stopped screens.
The new links resolve (`compiled-tier.md#build-compiled-code-ahead-of-time`,
`python.md#build-compiled-code-for-requests-ahead-of-time`), `ex_doc`
gives no warning, and the strict `wasm_docs_SUITE` run in CI passed with the
three new Python blocks. The changelog's Unreleased section covers every
change a user sees: the mark (SQLite and CPython) and OTP 29.2. No em-dash.

**Found.**

- **P82. A unit for an earlier build of a module is not a miss.**
  `python.md` ("A unit belongs to one build of `py_reactor.wasm`") says
  `wasm:preload/1` answers `{miss, _}` for a unit of another module, and
  `compiled-tier.md` step 3 implies the same ("Any reason the file cannot
  be used ... is `{miss, Reason}`"). It is not so: `preload_checked/2` in
  `wasm_jit` keys the unit by the hash it was built for and never asks
  whether that module is loaded, so a unit left over from an earlier build
  answers `ok`, holds a slot, and the rebuilt module runs interpreted. Both
  pages should say that, and that `wasm_jit:counts()`'s `entered` staying at
  0 is how you see it. (#249 wrote the `python.md` sentence.)
- **P83. Two module maps miss the record of what ran.** `wasm_jit`'s
  where-things-are table names `executed/1` under ahead-of-time code but
  not `executed_functions/1,2` or `mark/1`; `wasm_instance`'s has no row
  for the record itself (`ran_table/1`, `executed_in_module/1`, `mark/1`,
  `executed_since/2`, `mark_moved/2`).
- **P84. No internals page says how a mark works.** What a contributor
  needs before changing it: the record is an `atomics` array the module's
  cache entry holds, whose first slot is the current mark and each
  function's slot the mark it last ran under; a process that holds lowered
  bodies sets them aside at its next outermost interpreted call after the
  mark moves (`wasm:invoke_at/6` calls `wasm_instance:mark_moved/2`), and
  records each again on its next call without lowering it; a module of 256
  functions or fewer keeps no record and pays one comparison, and nothing
  is checked with the tier on. A short section in
  `compiled-tier-internals.md`, beside the passage on what a lazily lowered
  module records per process.

**For the release branch.**

- **P85. The upgrade guide and the changelog's release section.** The
  upgrade guide needs a 0.23.0 section: nothing to rebuild (ABI 33, units
  from 0.22.0 load), the two new functions, and that on OTP 29.2 reading a
  guest's memory into a binary and decoding a snapshot's function tables
  are a fifth to a quarter slower with nothing to change. The changelog's
  section needs its opening paragraph, the mark first.

**Code, no action asked before the release.**

- **C7 (still open).** The cached module's entry has its shape in two
  modules.
- **C8 (still open).** Two walks over every function body in
  `wasm_validate`.

**Questions for the maintainer.**

- **Q64. The version.** 0.23.0, a minor version: two public functions are
  new (`wasm_jit:mark/1`, `wasm_jit:executed_functions/2`), nothing is
  removed or changes meaning, and the ABI stays 33.

**CI.** Every run on `main` since 0.22.0 passed; the run on `c1574b9` was
still going when this was written. CI now installs OTP 29.2, which #248
answered. One pull-request run failed: #244's Integration job, in
`wasm_worker_lang_SUITE`, `qjs_compiled.cleanup_capacity_refuses_admission`.
Its second `submit/2` was refused with `cleanup_saturated`, one request
early, as if a reservation was still held when the case began. #244 changed
no code, and the case has passed on every run since. T1 has not failed
again.

- **T1 (still open).** A worker deadline case that failed once on macOS.
- **T2. A cleanup-capacity case that failed once on Linux.** Worth checking
  whether the case before it can leave a reservation held past
  `restart_reaper/2`. Not a release blocker.

**Suggested order.** P82 to P84 in one documentation pull request before
the release; P85 on the release branch; C7, C8, T1 and T2 as notes.

**Decision.** The maintainer asked for P82 to P84 in one pull request
before the release, T2 left as a note, P85 on the release branch, and the
version 0.23.0 (Q64).

This pull request does the three. `compiled-tier.md` and `python.md` say
that a unit is found by the content of the module it was built from, so a
unit of an earlier build loads with `ok` and goes unused, and that
`compiled` rising in `wasm_jit:counts()` is how you see it; the long line
after the link to the Python recipe is wrapped. `wasm_jit`'s and
`wasm_instance`'s maps have a row for the record of what ran and the mark.
`compiled-tier-internals.md` has "The record of what ran, and a mark",
saying where the record is, what a mark does, how a process that ran
before the mark is recorded again and what it costs, and its table of
suites names `wasm_precompile_SUITE`.

**Release.** Released as 0.23.0 from main at b5a4530, a minor version: two
public functions are new (`wasm_jit:mark/1`, `wasm_jit:executed_functions/2`),
nothing is removed or changes meaning, and the generated-code ABI stays 33,
so no file format changed. The changelog's section has its opening
paragraph and points its upgrade link at the tag; the upgrade guide has a
0.23.0 section (P85).

Verified the upgrade in two fresh OTP 29 VMs. The first, on 0.22.0, wrote
a compiled unit of a counter module, captured a core after its counter was
incremented once, and saved a component image after one bump. On 0.23.0
the 0.22.0 unit preloaded with `ok` and ran the first call (`entered` 1,
`compiled` 0); the restored core's counter returned two on the next call
and the restored component's bump returned two. The maintainer will handle
Hex publication.

## Release review after 0.23.0 (2026-12-13)

Compared tag `0.23.0` with `main` at `83b9207`, after eight pull requests:
#252 an optional native engine (`execution => native`), #253 the engine
through the WASI runners and the instance worker, #254 images restored into
a native memory and script workers on one, #255 WASI file streams, typed
listings and preview 1 writes, #256 memory reads and snapshot tables
without OTP 29.2's in-place append, #257 the NIF safety fixes, #258 loading
a module in time linear in its globals, and #260, which removed the engine
(#252, #253 and the engine's half of #254) before a release carried it.
109 modules (109), 72,524 lines (71,886), 126 suites (123), and 2,694 lines
of C (2,166). No module is new, and the three new suites are the WASI
work's. The generated-code ABI is still 33, so units built by 0.23.0 load;
the snapshot format (1) and the image ABI (1) are unchanged.

| module or file | at 0.23.0 | now | what grew |
| --- | --- | --- | --- |
| `c_src/wasi_file_nif.c` | 1,352 | 1,616 | the walk's `..` check, batched listings, appends |
| `c_src/wasm_mem_nif.c`, `wasm_mem.h` | 814, none | 732, 346 | a memory's layout and accesses in a header, every access atomic |
| `wasm_memory` | 1,790 | 1,939 | reads by comprehension, a native memory made from an image |
| `wasi_fs` | 919 | 1,009 | appends, shared handles, typed and batched listings |

**What is already right.** Each of #254 to #258's new cases was seen
failing on its parent, but for #257's signed reads, which no compiler this
builds with got wrong. Every pull request has its `PERF.md` section, and
`ATTEMPTS.md` records what was replaced, the engine included ("An optional
C execution engine inside the memory library": why it was built, why it
was dropped and what would reopen it). `wasm_architecture_SUITE` passes,
`ex_doc` gives no warning, the strict `wasm_docs_SUITE` passes, no em-dash
was added, and the changelog's Unreleased section has an entry for
everything a user sees and none for the engine.

**Found.** The first pass, on `426c025` before #260, numbered these; the
items about the engine went with it, and the numbers are kept so the
decision below still reads.

- **P86. Changelog figures that the records do not say.** In the
  Unreleased section: a stream's first chunk came in 14 to 31 µs, not "15
  to 30"; an append took half the time on the native backend and three
  fifths on the fallback (0.614 / 0.592), not "about half on both"; the
  4 KiB write "from one buffer" figure is the native backend's; on OTP 29.2
  a 4 KiB read of an image page took 0.94 of the time, so "a read of 4 KiB
  or more takes about three quarters" holds for reads from a memory, not
  from an image; the small reads that are a few percent slower are OTP
  29.2's (1.02 to 1.04), while on 29.1 they are 0.96 to 1.02, and "reads
  over 64 KiB about 3%" is the 192 KiB read across a chunk boundary (a
  64 KiB read is 1.005); and #258's entry says a module of 100,000 globals
  took minutes, which the development machine measured but `PERF.md`'s
  runs, stopped at 40,000, do not.
- **P87. Pages and their figures.** `snapshots.md` says a default CPython
  restore "takes about 0.8 ms" in one paragraph and 0.23 ms in the next;
  the record (G-R) is 219 to 240 µs. The engine's page, and the engine's
  sections in `python.md` and `worker.md`, went with the engine.
- **P88. The front pages** went with the engine: `README.md`, `AGENTS.md`,
  `start-here.md` and `security.md` describe the runtime as they did at
  0.23.0, and that holds again.
- **P89. The options reference.** `memory_opts` is in neither
  `configuration.md`'s instance options nor `wasm:instantiate/3`'s and
  `wasm:restore/3`'s docs.
- **P90. Module docs and maps.** Those of `wasm_vm`, `wasm_store`,
  `wasm_instance`, `wasm_mem_nif` and `wasm_module_cache` went with the
  engine. Left:
  - `wasi_fs`: the map lacks `append/2`, `list_types/1`, `dup/1`,
    `list/1`, `readdir/3` and `open_dir_at/2`.
  - `wasi_file_nif`: "no symlink is followed at any depth" says what the
    kernel does; the walk follows a link itself, inside the preopen, eight
    at most in a path.
  - `wasm_async`: `new_stream_pull/2` pulls "nothing more than the reader
    takes", but a pull hands over a whole chunk, which waits for later
    reads.
- **P91. Memory and WASI pages, tighter.** `wasi.md` says a guest that
  splits 4 KiB across 16 touching buffers "pays for about one"; it saved 4
  to 10%. `memory.md` and `wasm_memory`'s comment say every OTP release
  appends a comprehension in place, which was measured on 29.1.3 and 29.2,
  and "into a binary of exactly the read's size", where `run_bytes/3`
  builds whole groups of four words and answers a part of them, up to 48
  bytes more. `wasm_snapshot_file`'s comment gives "three quarters of the
  time" without a source; the record is 0.68 (D-20).
- **P92. Two broken anchors**, both older than 0.23.0. `tuning.md:264`
  points at
  `guests.md#give-the-guest-a-memory-that-cannot-grow`,
  whose heading a853126c dropped (its text now sits under "Build with
  Go"), and `recipes.md:577` at `nif.md#run-the-nif-under-a-sanitizer`,
  which is `#run-the-nifs-under-a-sanitizer`.

**For the release branch.**

- **P93. The upgrade guide and the changelog's release section.** The
  upgrade guide needs a 0.24.0 section: nothing to rebuild (ABI 33, units
  and images from 0.23.0 load); the defaults do not change; a script
  worker takes `memory => native` and refuses a kind it does not have
  before it loads a guest; the 0.23.0 note about OTP 29.2 no longer holds;
  a WASI path may follow eight symbolic links in all, and a `..` that does
  not lead back the way the walk came is refused; and every access to a
  native memory is atomic now, which costs large fills and copies 1.4 to
  3.2 times their time. The changelog's section needs its opening
  paragraph.

**Code, no action asked before the release.**

- **C7, C8 (still open).**
- **C9. Loading and instantiating were quadratic in a module's globals.**
  Closed by #258. `wasm_validate:check_globals/2` built the visible prefix
  as a fresh tuple for each global, `wasm_instance:build_globals/5`
  converted the whole accumulator and appended to it for each one, and each
  active segment's offset read every global again. 40,000 globals took
  12.5 s and take 15 ms.
- **C10. `wasi_preview1:compact/1` copies every single-piece read.** The
  copy paid 3 µs on a 4 KiB write when reads were binaries open for
  appending; after #256 a read of 512 bytes or more is a comprehension or a
  part of one. Worth measuring again.
- **C11. Preview 1 `fd_readdir` on macOS.** `readdir_nif` seeks with
  `telldir` and `seekdir`, quadratic in a large directory there, and tests
  `_DIRENT_HAVE_D_TYPE`, which only glibc defines, so it stats every entry.
- **C12. What #257 left** (`PERF.md`, "NIF safety"), now the engine's part
  is gone: opening a FIFO in a preopen blocks a dirty I/O thread, and a
  file handle's destructor can close on a normal scheduler.
- **C13. A test file no tool can read.** `wasi_nif_SUITE` leaves
  `noread.txt` unreadable in its log directory. CI's artifact upload failed
  on it at `15dad4f`, so that run kept no log, and `scripts/sanitize.sh`'s
  `cp -a` dies on it in any tree that has run the suite.

**Questions for the maintainer.**

- **Q65. The version.** 0.24.0, a minor version: native memories restored
  from images and on script workers are new and opt-in, nothing released
  is removed, and the ABI stays 33; #257 refuses two path shapes it used to
  accept, which the upgrade guide names.

**CI.** Every run on `main` since 0.23.0 passed but two: `15dad4f`,
#254's merge, where macOS shard 2 ran past its 1,320 s in
`wasm_worker_lang_SUITE` and the log was lost (C13), and `6657213`, #257's
merge, where one case of the engine's missed its bound on macOS shard 3
(T4); `426c025`'s run missed the same way and passed when the shard ran
again. #258's own run failed the NIF check build once, on #257's Linux
release case, which #258 made sturdier before it merged. #252 failed CI
twice and ThreadSanitizer four times before it went green, and #257 failed
ThreadSanitizer twice, each a destructor or a hand-over between threads
ordered by atomics the sanitizer cannot see, fixed before the merge. #260
passed every job on its first run, ThreadSanitizer included. T1 and T2 have
not failed again.

- **T1, T2 (still open).**
- **T3. The macOS shard that ran out of time.** Unexplained, since its log
  is gone; it has not recurred. Shard 2's suites took 10 to 21 minutes on
  macOS in four runs on `main` since, against the shard's limit of 22, and
  20 in #260's run without the engine's suites, so the spread is the
  runner's; the margin is small.
- **T4. A kill and a killer late on macOS** in `wasm_vm_SUITE`, on the
  merges of #257 and #258, went with the engine and its suite.

**Suggested order.** P86 to P92 in one documentation pull request before
the release; P93 on the release branch; C7 to C13 and T1 to T3 as notes.

**Decision.** The maintainer confirmed the version 0.24.0 (Q65) and asked
first for a pull request fixing C9, which #258 is: one commit for each of
the three steps, and cases that count reductions as the globals double.
Then P86 to P92 in one pull request before the release, P93 on the release
branch, and C7, C8, C10 to C13 and T1 to T3 left as notes. Before that
pull request merged, the maintainer chose to drop the native engine before
0.24.0 shipped it, which #260 did, and to go on with the release once it
merged.

This pull request does P86 to P92, as far as the engine's removal left
them. The changelog's figures say what the records say, #258's included.
`snapshots.md` gives a restore's 0.23 ms. `configuration.md` has
`memory_opts`, and `wasm:instantiate/3` and `wasm:restore/3` name it. Three
module docs say what their modules do now; `wasi.md`, `memory.md`,
`wasm_memory` and `wasm_snapshot_file` say only what was measured.
`guests.md` has its heading back, and every link resolves.

**Release.** Released as 0.24.0 from main at 8730a9b, a minor version: a
snapshot image restores into a native memory and script workers take
`memory => native`, nothing released is removed, and the generated-code ABI
stays 33, so no file format changed. The changelog's section has its
opening paragraph and points its upgrade link at the tag; the upgrade guide
has a 0.24.0 section (P93). No locked dependency has a known vulnerability
or is retired.

Verified the upgrade in two fresh OTP 29 VMs on the Mac mini. The first, on
0.23.0, wrote a compiled unit of a counter module, captured a core after
its counters in a global and in memory were incremented once, and saved a
component image after one bump. On 0.24.0 the 0.23.0 unit preloaded with
`ok` and ran the first call (`entered` 1, `compiled` 0); the restored
core's counters returned two on the next call, restored into the default
memory and into a native memory alike, and the restored component's bump
returned two. The maintainer will handle Hex publication.

## Release review after 0.24.0 (2026-12-14)

Compared tag `0.24.0` with `main` at `087fb9f`, after five pull requests:
#263 the 0.24.0 release notes in plain English, #264 units built in parallel
parts (`wasm:precompile/2` splits a large request into up to eight units in
one file), #265 a preview 1 write of one large buffer without a copy, #266
`i8x16.bitmask` and `all_true` without lists, and #267 five real programs
measured on each engine, a CPython worker shipped with its unit and image,
and both ways to run Python in the guide. 109 modules (109), 73,061 lines
(72,524), 126 suites (126), and 2,694 lines of C (2,694). No module or suite
is new. The generated-code ABI is 34 (33) and the unit file format 3 (2), so
a unit built by 0.24.0 must be built again; the snapshot format (1) and both
image ABIs, a core's and a component's (1), are unchanged, so images from
0.24.0 restore.

| module or file | at 0.24.0 | now | what grew |
| --- | --- | --- | --- |
| `wasm_code_slots` | 1,610 | 1,865 | groups of slots for a unit in parts, 64 general slots |
| `wasm_core` | 4,586 | 4,738 | a request split into parts that call each other directly |
| `wasm_jit` | 2,328 | 2,339 | 357 lines rewritten: building, claiming and loading parts |
| `wasm_unit_file` | 169 | 213 | format 3, a file of up to eight units |
| `wasm_simd` | 817 | 877 | `bitmask` and `all_true` read in place, at every lane width |
| `bench/paths/realworld.erl` | none | 327 | the five programs and the shipped CPython start |

**What is already right.** Each of #264 to #266's new cases was seen
failing on its parent: #264's four lifetime and core cases, two of them
also with the never-repair rule switched off; #265's copy count, on OTP
29.1.3 and 29.2; #266's allocation case, at 571,096 words for 8,192 calls
against 40,960. #267 changes no runtime code. Every pull request that
claims a figure has its `PERF.md` section, and `ATTEMPTS.md` records #264's
missed warm gate and what was tried to find its cause. `wasm_architecture_SUITE`
passes, `ex_doc` gives no warning, the strict `wasm_docs_SUITE` passes (on
the Mac mini, which has `luac`), every relative link and anchor in the
README, the changelog and `docs/` resolves, no em-dash was added, and the
changelog's Unreleased section has an entry for everything a user sees. No
locked dependency has a known vulnerability or is retired (`erlang_h1`
0.14.0, `h2` 0.19.1).

**Found.** Two reads, one of every figure added since the tag against
`PERF.md` and one of each changed module's docs against its code, each
finding checked again in the code.

- **P94. "Up to 4%" understates #264's warm cost.** The changelog,
  `compiled-tier.md:347`, `upgrading.md:21` and `wasm:precompile/2`'s doc
  say requests run up to (or as much as) 4% slower on a unit in parts. P1-W
  measured 4.6 and 3.9% on SQLite and 4.4 and 4.1% on CPython: "about 4%,
  up to 4.6%". The upgrade guide's line cites no section.
- **P95. Two changelog figures.** #266's entry ends "The same holds for the
  other lane widths": P3-A and the allocation case measure `i8x16` only,
  and the other widths are tested for their answers, not their allocation;
  say that they read in place too, without a figure. SQLite's base build
  was 106.0 to 107.3 s, a median of 106.7: "107 s", not "106 s".
- **P96. The Python guide's citations, and one claim.** `python.md:613-617`
  cites "A CPython worker shipped ready" for 31.5 s and 30.6 s, which are
  G-F and its phases in "Native restore and script workers on the engine".
  `python.md:90` says a component image "saves less than for the reactor";
  the page's own probe shows no saving on the development machine (a
  restore and its call 49 to 84 ms, against 56 to 64 for a later fresh
  instance and its call), and only the Mac mini's calculator (72.4 against
  87.6 ms) shows one. Say both.
- **P97. Figures without a record.** `compiled-tier.md:562`'s "about
  220 MB" for the 192 small slots is right, 192 times the 1,144,237 bytes
  of `raw/jit-blocks/blockmem-main.txt`, but `PERF.md` has only the 240
  slots and 270 MB of before #264, and so has the comment at
  `wasm_jit.erl:612`. `fixtures.md:30`'s "about 20 s" for building the
  real-world fixtures has no record.
- **P98. The slot pools, as the pages count them.** #264 made 64 general
  slots and 192 small ones. Still 16 and 240: `compiled-tier.md:22`'s
  glossary and `compiled-tier-internals.md:18` and `:44`. Still 0 to 15:
  `wasm_jit:home_slot/1`'s doc, whose spec says 0..63. `compilers/0` says
  one compiler for each general slot; it is 16 of 64, because the pool grew
  to hold groups, not to run more compiles. `upgrading.md:19` says as many
  modules fit as before: eight modules of eight parts each fill the 64,
  against sixteen modules before, and a module of four parts or fewer fits
  as before.
- **P99. `wasm_code_slots`' docs, after groups.** Its module doc says code
  built ahead of time claims one slot through `claim_slot/4`, where a
  preload claims a group through `claim_slots/4` (`recipes.md:161` names
  the old one too). Its job table lacks `claim_followers/2`,
  `claim_slots/4`, `publish_group/2`, `abort_group/1`, `followers/1` and
  `general/0`. `claim_slots/4` says a failed claim takes no slot; it
  empties the idle slots it had already taken, on purpose (a head left
  without its followers would call slots that may hold another module's
  code), and `compiled-tier-internals.md:156` repeats it. The module doc's
  counter that "stays raised for ever" holds for a group, while a single
  unit's is repaired, and `compiled-tier-internals.md:108` says the
  manager "may repair" without saying which. `home/1` says a precompile
  builds for that slot, where a group's head goes there and the rest after
  it; `resident/0` leaves followers out of "every slot that holds
  something".
- **P100. `wasm_jit` and `wasm_core` docs, after groups.** `wasm_jit`'s
  module table lacks `precompile_shards/1` (and, from before, `home_slot/1,2`
  and `abi/0`). `preload_unit/2` loads "into the slot it names": the slots,
  as one group. `precompile_shards/1`'s doc shows the macro names
  `?PRECOMPILE_WORDS` and `?MAX_UNITS`, which `ex_doc` renders as names:
  100,000 words and 8. `wasm_core:module/10`'s options name
  `max_heap_words` and `single_chunk`, not the `analysis`, `peers` and
  `exported` a group passes. `module/9`'s and `forms/8`'s `Elsewhere`
  still describes the direct call into another unit that ABI 34 replaced
  with a group's peers (every caller passes `#{}`), and so do the comments
  at `wasm_core.erl:2713` and `:4713`; `forms/6` compiles every function
  "until something asks for shards", where a precompile now splits by
  itself; the comment at `:115` names `wasm_jit:artifact/8`, now `/10`; the
  module table lacks `analyze/1`, `group/4` and `forms/11`.
  `wasm_unit_file`'s first line still says "a compiled unit".
- **P101. An old unit file, and the slots a preload needs.**
  `compiled-tier.md:807` says a unit file of an earlier release is
  `{miss, abi}` at every boot; a 0.24.0 file is `{miss, format}`, since the
  format is checked first, as `upgrading.md` says. `wasm:preload/1`'s
  table (`wasm.erl:1496`) and `compiled-tier.md:577` say a preload misses
  when another module holds "the slot it was built for": one of its slots.

**For the release branch.**

- **P102. The upgrade guide and the changelog's release section.** The
  upgrade guide's Unreleased section becomes 0.25.0: unit files from 0.24.0
  must be built again (ABI 34, format 3) and preload as `{miss, format}`
  until then, while what the tier cached on disk is compiled again once,
  with nothing to set; images from 0.24.0 restore into a default and a
  native memory with nothing rebuilt; a large unit takes up to eight of the
  64 general slots, and a group whose caller was killed inside it is never
  repaired. The changelog's section needs its opening paragraph, and its
  upgrade link points at the tag.

**Code, no action asked before the release.**

- **C7, C8, C11 to C13 (still open).** No pull request since 0.24.0 touched
  their code.
- **C10. `wasi_preview1:compact/1` copies every single-piece read.** Closed
  by #265: a buffer of 512 bytes or more, and any buffer in a native
  memory, is written as it is; a 64 KiB write from a native memory takes
  0.88 of the time.
- **C14. Calls between the units of a group cost about 4%, for a reason
  not found.** #264's P1-W missed on SQLite and CPython. A call between
  units costs what a local one does in a tight loop; about 10 ns a crossing
  is left, and a profile of the generated code on Linux is what would find
  it (`PERF.md`, "Building ahead of time in parallel units").
- **C15. The rest of `wasm_simd:unary/2` still pays a hoisted match.**
  #266 moved `bitmask` and `all_true` out of it; an operation further down
  still pays the match the compiler starts before it looks at the
  operation, and for most vectors a bignum or two: 13 words a call, where a
  function of its own costs 5 (`PERF.md`, "Bitmask and all_true without a
  list").
- **C16. The build hook crashes on a module it cannot compile.**
  `scripts/wasm-units.escript:92` matches `{error, Kind, _}` with `Kind`
  already bound to the memory kind, so a compile error is a `case_clause`,
  raised in the `try`'s `of` body, which its `catch` does not cover. The
  script's doc says such a module is reported and skipped and the script
  exits 0; instead it stops, and a `rebar3` post-hook that runs it fails the
  build. It dates from the script's first version (`d3c8bd6`); no case
  makes a compile fail. One variable's name fixes it, with a case that
  fails before. Fixed by #268.
- **C17. `wasm_unit_file:encode/1` checks the slots, not the functions.**
  It requires distinct slots; `decode/1` requires distinct slots and
  distinct functions, so `encode/1` can write a file that `decode/1` calls
  corrupt. Every caller hands it disjoint parts, so nothing writes one today.

**Questions for the maintainer.**

- **Q66. The version.** 0.25.0, a minor version: the generated-code ABI goes
  to 34 and the unit file format to 3, so every unit file must be built
  again; a large request builds in parallel parts; nothing released is
  removed, no option is added, and snapshot images keep restoring.
- **Q67. C16 before the release?** It is a crash in a script users run from
  their own build, and a one-line fix with its case; it is not a
  documentation change, so it would be a pull request of its own.

**CI.** Every run on `main` since 0.24.0 passed but one: `217a5f2`, #265's
merge, where the NIF checks failed `wasm_native_memory_SUITE`'s
`a_release_gives_the_pages_back` in their AddressSanitizer pass (T5).
`087fb9f`'s run, #267's merge, passed every job, and so did `0175d27`'s,
#268's, and `912a61e`'s, #269's.

- **T1 to T3 (still open).** None failed again. macOS shard 2 took 17 to 20
  minutes on `main` since the tag, and its job 22 min 50 s on #267's own
  run, against the shard's limit of 22 minutes for its suites: T3's margin
  is still small.
- **T5. A native memory's pages, read under the sanitizer.** The case fills
  64 MiB and expects the resident size to rise by more than half of it; at
  1.18 GB resident under AddressSanitizer it fell by 4 MB instead
  (`{not_resident, 1175535616, 1171496960}`). The sanitizer's own
  allocations move the resident size by as much as the case measures. It
  passed on every other run, and #265 changed nothing it reaches. Worth
  skipping the resident check under the sanitizer, or measuring the pages
  of the region itself.
- **T6. A socket case whose echo helper waits for data it never gets.**
  Seen once locally, never in CI: `wasi_sock_ext_SUITE`'s
  `a_mapped_address_is_checked_as_the_address_it_reaches` connects and
  sends nothing, while `echo_server/0`, linked to the case, waits five
  seconds for data. At a load average of 33 to 43 the connection closed
  first, the helper's `recv` answered `{error, closed}`, and its crash
  failed the case; three runs of the suite after it passed. A helper that
  does not expect data, or is not linked, would remove the race.

**Suggested order.** P94 to P101 in one documentation pull request before
the release, with C16 in its own if the maintainer wants it first (Q67);
P102 on the release branch; C7, C8, C11 to C15, C17, T1 to T3 and T5 as
notes.

**Decision.** The maintainer confirmed the version 0.25.0 (Q66) and asked
for two code pull requests before the documentation. #268 fixed C16
(Q67): the build script reports a module it cannot compile, skips it,
builds the others and exits 0, and a case that declares one such module
beside a good one fails without the fix. #269 made units portable: a unit
file and the code cache record the machine's word size and byte order,
`<<"64-little">>`, where they recorded the platform name OTP was configured
with, so a unit built on Linux loads on macOS; a unit that carries a
platform name is `{miss, architecture}`. The format stays 3, which no
release has shipped. Then P94 to P101 in this pull request, P102 on the
release branch, which now also says that a unit file no longer names the
operating system, and C7, C8, C11 to C15, C17, T1 to T3, T5 and T6 left
as notes.

This pull request does P94 to P101. The four places that said "up to 4%"
say about 4%, at most 4.6%, and the upgrade guide cites its section. The
changelog's SQLite base is 107 s, and the other lane widths read in place,
with no figure. The Python guide cites G-F for 31.5 and 30.6 s, and says
what a component's image saved and where it saved nothing. `PERF.md` has
the 192 small slots and their 220 MB, which `compiled-tier.md` and
`wasm_jit` cite, and the fixtures row gives no build time. The glossary,
the internals page, `home_slot/1` and `compilers/0` count 64 and 192
slots, and the upgrade guide says which modules fit as before.
`wasm_code_slots`, `wasm_jit` and `wasm_core` describe groups as they are,
a failed claim and the repair of a single unit's counter included. Where a
preload is described, a 0.24.0 unit file is `{miss, format}` and a group
needs every one of its slots.

**Release.** Released as 0.25.0 from `main` at `d147b66`, a minor version:
the generated-code ABI goes to 34 and the unit file format to 3, so every
unit file is built again; a large request builds in parallel parts; a unit
file records the machine's word size and byte order rather than its
platform, so it loads on any system with the same OTP release; nothing
released is removed and no option is added. The changelog's section has its
opening paragraph and points its upgrade link at the tag. The upgrade guide
has a 0.25.0 section (P102), which also says that images keep working and
that a group of parts is never repaired. No locked dependency has a known
vulnerability or is retired (`erlang_h1` 0.14.0, `h2` 0.19.1).

Verified the upgrade in two fresh OTP 29 VMs on the Mac mini. The first, on
0.24.0, wrote a compiled unit of a counter module, captured a core after its
counters in a global and in memory were incremented once, and saved a
component image after one bump. On 0.25.0 the 0.24.0 unit was
`{miss, format}`, twice, and reading it made no atom: the first preload
loaded `filelib`, whose 74 atoms are its own code's, and the second made
none. A unit built there recorded `64-little`, preloaded with `ok`, and ran
the first call (`entered` 1, `compiled` 0). The restored core's counters
returned two on the next call, restored into the default memory and into a
native memory alike, and the restored component's bump returned two. The
maintainer will merge, tag and handle Hex publication.

## Release review after 0.25.0 (2026-12-15)

Compared tag `0.25.0` with `main` at `7ae8637`, after two pull requests:
#272 six flaky tests and the CI shards' weights, and #273
`max_compiled_modules`, which sizes the slot pool for compiled code when the
application first starts on the node. 109 modules (109), 72,833 lines
(73,107), 126 suites (126), and 2,694 lines of C (2,694). No module or suite
is new. The generated-code ABI (34), the unit file format (3), the snapshot
format (1) and both image ABIs (1) are unchanged, so unit files and images
from 0.25.0 keep working.

| module or file | at 0.25.0 | now | what changed |
| --- | --- | --- | --- |
| `wasm_code_slots` | 1,877 | 1,586 | the 256 written-out names and index clauses gave way to a pool made at start |
| `wasm_adapter_conformance` | 1,260 | 1,276 | two cases wait for what they cancel or slow down |
| `scripts/ct-shard.escript` | 57 | 78 | a weight for each slow suite, from CI's macOS times |

**What is already right.** Each new case of #272 and #273 was seen failing
on its parent, and #273's guard and unit-slot change each failed when
reverted alone. `PERF.md` has #273's figures ("Finding a slot in a pool
sized at start"). `wasm_architecture_SUITE` passes, `ex_doc` gives no
warning, the strict `wasm_docs_SUITE` passes on the Mac mini, every relative
link and anchor in the README, the changelog and `docs/` resolves, no
em-dash was added, and the changelog's Unreleased section has an entry for
everything a user sees. No locked dependency is retired or has an advisory
(`erlang_h1` 0.14.0, `h2` 0.19.1); newer releases exist, 0.15.0 and 0.20.0
(Q69).

**Found.** A read of every figure added since the tag against `PERF.md`,
and of each changed module's docs against its code.

- **P103. "About three times as slow".** `compiled-tier-internals.md`, in
  "How the slot pool is sized", says the first design made finding a slot
  about three times as slow as the fixed list. `PERF.md` has 61 to 76 ns
  against 19: three to four times.
- **P104. A precompile's slot is not `home/1`'s.** #273 builds a unit for
  `wasm_jit:home_slot/2`, a hash over the first 64 slots, so that a unit
  file loads on any node. `wasm_code_slots:home/1` hashes over the general
  pool, which is larger than 64 from 260 slots. Its doc still says
  `wasm:precompile/2` builds a unit for its slot, and so does
  `compiled-tier-internals.md`'s "The head goes in the module's home slot
  (`wasm_code_slots:home/1`)". The two agree only while the general pool is
  64. `compilers/0`'s doc says sixteen is fewer than "the 64 slots that
  take any unit": at least 64 now.

**For the release branch.**

- **P105. The changelog's release section.** Its opening paragraph. The
  upgrade guide needs no 0.26.0 section: nothing a user wrote has to
  change, the default pool is 0.25.0's, and unit files and images keep
  working.

**Code, no action asked before the release.**

- **C7, C8, C11 to C15, C17 (still open).** No pull request since 0.25.0
  touched their code.
- **C18. Nothing tests that a restarted application keeps its pool.** The
  guides say a new `max_compiled_modules` takes effect only when the node
  restarts, because the pool lives in `persistent_term`. No case stops and
  starts the application with another value and checks the size and the
  atom count; the cases start one node per value.

**Questions for the maintainer.**

- **Q68. The version.** 0.26.0, a minor version: one option is added,
  nothing released is removed, and unit files, images and the default pool
  are unchanged.
- **Q69. `erlang_h1` 0.15.0 and `h2` 0.20.0.** Both are newer than the
  locked versions and neither locked version is retired. Bump them in this
  release, in a pull request of their own, or after it?
- **Q70. A changed setting is ignored without a word.** Starting the
  application again with another `max_compiled_modules` keeps the pool in
  force and logs nothing. A warning that names the size in force would say
  why the setting did nothing; it is a code change.

**CI.** Every run on `main` since 0.25.0 passed: `f4a247f`, #272's merge
(`7ae8637`'s, #273's, was still running when this was written). #272's and
#273's own runs passed every job on the first attempt. The macOS shards took
14, 10 and 11 minutes on #272 and 10, 11.5 and 11 on #273, against 2, 17 to
20 and 8 to 10 before, so T3's margin is back.

- **T1, T2, T3, T5, T6 (closed by #272).** T1: the conformance kit's
  deadline case gives the cleanup chain a margin of 700 ms and waits for
  the reservations to go rather than sleeping. T2: each case and group of
  the kernel and language suites has a root of its own, and the capacity
  case waits for what it cancels. T3: the shards are weighted by CI's
  macOS times. T5: the resident check is skipped under the sanitizers,
  while the calls are still checked. T6: the echo helper ends when its
  connection closes or sends nothing.
- **T7 (closed by #272).** Seen on #271's run:
  `wasm_worker_kernel_SUITE`'s `a_runner_killed_at_the_deadline_is_replaced`
  gave its follow-up call 300 ms, and a replacement that restored slowly
  reached the deadline. The call now has a second.

**Suggested order.** P103 and P104 in one documentation pull request before
the release; P105 on the release branch; C7, C8, C11 to C15, C17 and C18 as
notes; Q69 and Q70 as the maintainer decides.

**Decision.** The maintainer confirmed the version 0.26.0 (Q68), deferred
the bump of `erlang_h1` and `h2` to after the release (Q69), and asked for
the warning (Q70). #274 added it: an application started again with
another `max_compiled_modules`, or with none while the pool is not the
default, logs one warning that names the size in force, and a restarted
slot manager says nothing. Its case restarts the application on a node of
its own and checks that no slot name past the pool is made, which closes
C18; it fails without the change, where no warning is logged. `7ae8637`'s
run on `main`, #273's merge, passed every job, and so did #274's. Then P103
and P104 in this pull request, P105 on the release branch, and C7, C8, C11
to C15 and C17 left as notes.

This pull request does P103 and P104. The internals page says the first
design made finding a slot three to four times as slow. The unit built
ahead of time is placed by `wasm_jit:home_slot/2` among the first 64 slots,
which the internals page and `wasm_code_slots:home/1`'s doc now say, with
`home/1` described as where the tier's own compile prefers to load; and
`compilers/0` counts sixteen against 64 or more slots.

**Release.** Released as 0.26.0 from `main` at `2b121f7`, a minor version:
one option is added, `max_compiled_modules`, nothing released is removed,
and the generated-code ABI (34), the unit file format (3), the image formats
and the default pool are 0.25.0's. The changelog's section has its opening
paragraph and no upgrade link, since the upgrade guide needs no 0.26.0
section (P105). `erlang_h1` and `h2` stay at 0.14.0 and 0.19.1 (Q69).

Verified the upgrade in fresh OTP 29 VMs on the Mac mini. On 0.25.0, a unit
file of a counter module was built and an image saved after one bump of its
global and memory counters. On 0.26.0, with the default 256 slots and with
`max_compiled_modules` at 1024, the 0.25.0 unit file preloaded with `ok` and
ran the first call compiled (`entered` 1, `compiled` 0), and the image
restored and its next bump returned four.

- **T8. A listing's timing on macOS.** On #275's first run,
  `wasi_nif_SUITE`'s `a_listing_lets_other_file_work_through` failed on
  macOS shard 2: the longest stat waited 23.4 ms against a listing of
  86.2 ms, where the case asks for less than a quarter. #275 changed no
  code, and the job passed when run again. The case compares two wall-clock
  times on a shared runner, as T1 and T7 did; a bound on the stat's own
  time, or a count of the batches it waited behind, would not depend on the
  runner's load.
