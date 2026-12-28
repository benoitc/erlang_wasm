# The measurement record

Every measured figure this project cites, with how it was taken. Each `##`
section answers one question, roughly in the order they were asked; the
first ones are the original exploration of where the interpreter's 30x went.
Read `ATTEMPTS.md` for what was tried and dropped, and
`docs/contributing/measuring.md` before you add an entry.

## Topics

**Interpreter and dispatch**

- [Four defects, and one change that cost 75% for a reason nothing explains](#four-defects-and-one-change-that-cost-75-for-a-reason-nothing-explains)
- [The synthetic loop lied, and a real module said so](#the-synthetic-loop-lied-and-a-real-module-said-so)
- [The bounded operand cache](#the-bounded-operand-cache)
- [The instrument, before any of the numbers](#the-instrument-before-any-of-the-numbers)
- [What carrying the stack heights costs, and what it uncovered](#what-carrying-the-stack-heights-costs-and-what-it-uncovered)
- [The BEAM is not the limit](#the-beam-is-not-the-limit)
- [What each instruction costs](#what-each-instruction-costs)
- [Three things stand out](#three-things-stand-out)
- [Done: the comparison defect](#done-the-comparison-defect)
- [Done, and now settled: extending fusion](#done-and-now-settled-extending-fusion)
- [What to do, in order](#what-to-do-in-order)
- [What is honestly reachable](#what-is-honestly-reachable)
- [Instantiation and the call boundary, which nobody had measured](#instantiation-and-the-call-boundary-which-nobody-had-measured)
- [Head to head with erlang-wasmtime](#head-to-head-with-erlang-wasmtime)
- [Head to head with erlang-wasmtime, again, on 0.9.x](#head-to-head-with-erlang-wasmtime-again-on-09x)
- [The comparison harness, run against itself](#the-comparison-harness-run-against-itself)
- [Compiled calls as cheap as plain Erlang](#compiled-calls-as-cheap-as-plain-erlang)
- [Typed frames, unsigned loads, inline f64, local table calls](#typed-frames-unsigned-loads-inline-f64-local-table-calls)
- [Signed words, priced](#signed-words-priced)
- [Compiled wasm against the same work written in Erlang](#compiled-wasm-against-the-same-work-written-in-erlang)
- [The second audit's fixes, held against QuickJS](#the-second-audits-fixes-held-against-quickjs)
- [The stress run's fixes, held against QuickJS](#the-stress-runs-fixes-held-against-quickjs)

- [Sharing a small module's lowered functions](#sharing-a-small-modules-lowered-functions)

**Decoding and loading**

- [`load/1` is 4.6x slower than `compile/1` on a large guest](#load1-is-46x-slower-than-compile1-on-a-large-guest)
- [What a decoded module keeps of its input](#what-a-decoded-module-keeps-of-its-input)
- [What a module's function bodies cost to hold (2026-12-01)](#what-a-modules-function-bodies-cost-to-hold-2026-12-01)
- [Function bodies kept as bytes (2026-12-02)](#function-bodies-kept-as-bytes-2026-12-02)

**Compiled tier**

- [Compiled-code lifetime, before any of it is generated](#compiled-code-lifetime-before-any-of-it-is-generated)
- [The QuickJS arm was measuring a usage error](#the-quickjs-arm-was-measuring-a-usage-error)
- [`call_indirect` was 64% of the refusals](#call_indirect-was-64-of-the-refusals)
- [Eight-word stores into guest memory](#eight-word-stores-into-guest-memory)
- [Bulk memory finishes the plugin, and the tier gate fails](#bulk-memory-finishes-the-plugin-and-the-tier-gate-fails)
- [The boundary was a one-way door, and the hot function is refused for floats](#the-boundary-was-a-one-way-door-and-the-hot-function-is-refused-for-floats)
- [Floats compile, and the tier is still not faster on QuickJS](#floats-compile-and-the-tier-is-still-not-faster-on-quickjs)
- [SIMD, and the tier finally pays: 9.0x on QuickJS](#simd-and-the-tier-finally-pays-90x-on-quickjs)
- [Bitmask and all_true without a list (2026-12-14)](#bitmask-and-all_true-without-a-list-2026-12-14)
- [Closing over locals instead of passing them: reverted](#closing-over-locals-instead-of-passing-them-reverted)
- [The lifetime gate, and the defect it found](#the-lifetime-gate-and-the-defect-it-found)
- [The gate on the tier, item by item](#the-gate-on-the-tier-item-by-item)
- [Should the tier be on by default? No, and the plugin says why](#should-the-tier-be-on-by-default-no-and-the-plugin-says-why)
- [Compiled code, cached: 43.7 seconds to 0.2](#compiled-code-cached-437-seconds-to-02)
- [The compiled tier: 2.6 ns/iteration, and what the safety property cost](#the-compiled-tier-26-nsiteration-and-what-the-safety-property-cost)
- [The Core Erlang spike: 2.59 ns/iteration](#the-core-erlang-spike-259-nsiteration)
- [The rule the cache turned out to have: consumers are free, entry points are not](#the-rule-the-cache-turned-out-to-have-consumers-are-free-entry-points-are-not)
- [Where the tier's compile time goes](#where-the-tiers-compile-time-goes)
- [The cost model: what generated code actually pays for](#the-cost-model-what-generated-code-actually-pays-for)
- [Telling the JIT what validation already proved](#telling-the-jit-what-validation-already-proved)
- [Lowering once per module, not once per request](#lowering-once-per-module-not-once-per-request)
- [A compiled worker's first request, with the code cache warm](#a-compiled-workers-first-request-with-the-code-cache-warm)
- [What a code load holds up, and `preload => async`](#what-a-code-load-holds-up-and-preload--async)
- [The preload loads on the last scheduler](#the-preload-loads-on-the-last-scheduler)
- [What pdp11_beam measured (2026-11-30)](#what-pdp11_beam-measured-2026-11-30)
- [Building ahead of time in parallel units (2026-12-13)](#building-ahead-of-time-in-parallel-units-2026-12-13)
- [Real programs on each engine (2026-12-14)](#real-programs-on-each-engine-2026-12-14)

**The native engine**

- [The native engine, ahead of the compiled tier](#the-native-engine-ahead-of-the-compiled-tier)

**Compiler bounds and memory**

- [Peak memory per IR word, and why the estimator matters more than the guest](#peak-memory-per-ir-word-and-why-the-estimator-matters-more-than-the-guest)
- [Sampling cannot bound a compile, at any interval](#sampling-cannot-bound-a-compile-at-any-interval)
- [Owning the compiler worker: the ceiling is free, and the row that killed it does not reproduce](#owning-the-compiler-worker-the-ceiling-is-free-and-the-row-that-killed-it-does-not-reproduce)
- [The other half of the bound: one budget the whole node draws on](#the-other-half-of-the-bound-one-budget-the-whole-node-draws-on)
- [Compiling on another node is 0.5%, and the helper needs none of our code](#compiling-on-another-node-is-05-and-the-helper-needs-none-of-our-code)
- [The aggregate bound belongs in the VM, and the entry above oversold the OS](#the-aggregate-bound-belongs-in-the-vm-and-the-entry-above-oversold-the-os)

**Garbage collection and allocation accounting**

- [Repeating QuickJS in one process is a garbage collection artefact](#repeating-quickjs-in-one-process-is-a-garbage-collection-artefact)
- [What the garbage collection is actually about: 1.4 billion words a run](#what-the-garbage-collection-is-actually-about-14-billion-words-a-run)
- [Charging the object store, and two versions that were too expensive](#charging-the-object-store-and-two-versions-that-were-too-expensive)
- [Giving the collector a byte-side trigger](#giving-the-collector-a-byte-side-trigger)
- [One reconcile cadence for writes and allocations](#one-reconcile-cadence-for-writes-and-allocations)
- [The reconcile counter counts words, not operations](#the-reconcile-counter-counts-words-not-operations)
- [Covering the paths that reached no counter, and inlining to pay for it](#covering-the-paths-that-reached-no-counter-and-inlining-to-pay-for-it)
- [The bulk array arm could not fail, and now reports allocation](#the-bulk-array-arm-could-not-fail-and-now-reports-allocation)
- [The array.copy loop moves next to the accounting](#the-arraycopy-loop-moves-next-to-the-accounting)
- [Direction decides an overlapping array.copy, so nothing is materialised](#direction-decides-an-overlapping-arraycopy-so-nothing-is-materialised)
- [The partial fill loop stops building a list of the indices it will use](#the-partial-fill-loop-stops-building-a-list-of-the-indices-it-will-use)
- [What the per-element charge costs, measured by deleting it](#what-the-per-element-charge-costs-measured-by-deleting-it)
- [What `uns(64, _)` costs: about 3.5 nanoseconds, and not worth a change](#what-uns64-_-costs-about-35-nanoseconds-and-not-worth-a-change)
- [Four rows of the price table had stopped measuring anything](#four-rows-of-the-price-table-had-stopped-measuring-anything)
- [The bimodality, caught on a bigger guest: 183 major collections against one](#the-bimodality-caught-on-a-bigger-guest-183-major-collections-against-one)
- [Where the words go: an 11-word record, rebuilt once per instruction](#where-the-words-go-an-11-word-record-rebuilt-once-per-instruction)
- [Lowered bodies on the heap of a lone guest (2026-12-01)](#lowered-bodies-on-the-heap-of-a-lone-guest-2026-12-01)

**Linear memory and shared pages**

- [What linear memory costs, and the floor underneath it](#what-linear-memory-costs-and-the-floor-underneath-it)
- [The inline memory path had never run, and what was left underneath it](#the-inline-memory-path-had-never-run-and-what-was-left-underneath-it)
- [The NIF floors, measured](#the-nif-floors-measured)
- [What a bulk NIF would be worth, before building one](#what-a-bulk-nif-would-be-worth-before-building-one)
- [Shared pages: the page table against the mmap NIF](#shared-pages-the-page-table-against-the-mmap-nif)
- [Where A4's time goes: the 0.8-to-A4 attribution](#where-a4s-time-goes-the-08-to-a4-attribution)
- [What makes A4's generated code large: two diagnostics](#what-makes-a4s-generated-code-large-two-diagnostics)
- [The miss path out of line](#the-miss-path-out-of-line)
- [Bulk copies between the host and linear memory (2026-11-30)](#bulk-copies-between-the-host-and-linear-memory-2026-11-30)
- [Reads built by a comprehension (2026-12-12)](#reads-built-by-a-comprehension-2026-12-12)
- [Writing a large single buffer without a copy (2026-12-13)](#writing-a-large-single-buffer-without-a-copy-2026-12-13)

**Snapshots and restore**

- [What the snapshot lease costs on the call path](#what-the-snapshot-lease-costs-on-the-call-path)
- [What a snapshot buys a JavaScript worker](#what-a-snapshot-buys-a-javascript-worker)
- [What a snapshot buys a CPython worker](#what-a-snapshot-buys-a-cpython-worker)
- [What a restored table cost, and what the memory runs did not](#what-a-restored-table-cost-and-what-the-memory-runs-did-not)
- [What a filed image is worth](#what-a-filed-image-is-worth)
- [Recycling a restore's memory](#recycling-a-restores-memory)
- [Recycling in a worker that does not restore ahead](#recycling-in-a-worker-that-does-not-restore-ahead)

**Workers and pools**

- [The tier through a per-request worker, QuickJS](#the-tier-through-a-per-request-worker-quickjs)
- [The switchover a worker host sees, per cache arm](#the-switchover-a-worker-host-sees-per-cache-arm)
- [A third language, and what it cost to add](#a-third-language-and-what-it-cost-to-add)
- [The worker numbers, re-measured after both merges](#the-worker-numbers-re-measured-after-both-merges)
- [Where a QuickJS request actually goes](#where-a-quickjs-request-actually-goes)
- [Where a CPython reactor request actually goes](#where-a-cpython-reactor-request-actually-goes)
- [The kernel moved into the application, compared against the one it replaced](#the-kernel-moved-into-the-application-compared-against-the-one-it-replaced)
- [Two numbers the docs had been citing without a run behind them](#two-numbers-the-docs-had-been-citing-without-a-run-behind-them)
- [Requests on a pool, and what they queued behind](#requests-on-a-pool-and-what-they-queued-behind)
- [A CPython request that compiles nothing](#a-cpython-request-that-compiles-nothing)
- [Where a compiled QuickJS run and a CPython request spend their time](#where-a-compiled-quickjs-run-and-a-cpython-request-spend-their-time)
- [A precompiled CPython standard library](#a-precompiled-cpython-standard-library)
- [One image for a pool](#one-image-for-a-pool)
- [A CPython worker shipped ready (2026-12-14)](#a-cpython-worker-shipped-ready-2026-12-14)

**Worker cleanup**

- [The cleanup steward's terminal handoff is off the latency path](#the-cleanup-stewards-terminal-handoff-is-off-the-latency-path)
- [Journal v2 and adoption stay off the latency path too](#journal-v2-and-adoption-stay-off-the-latency-path-too)
- [Local cleanup off the guardian stays off the latency path](#local-cleanup-off-the-guardian-stays-off-the-latency-path)
- [The steward, manager and ceiling stages leave the request path where it was](#the-steward-manager-and-ceiling-stages-leave-the-request-path-where-it-was)

**Heap floors**

- [Default heap floors for runners](#default-heap-floors-for-runners)
- [Compiled CPython's floor, by tier](#compiled-cpythons-floor-by-tier)
- [Default floors in a pool](#default-floors-in-a-pool)
- [Why RSS rose more than `erlang:memory` with the floors](#why-rss-rose-more-than-erlangmemory-with-the-floors)

**Components**

- [Running a real WASI 0.2 component costs a cold instantiation per call](#running-a-real-wasi-02-component-costs-a-cold-instantiation-per-call)
- [Multi-core component linking: native decode unchanged (2026-09-23)](#multi-core-component-linking-native-decode-unchanged-2026-09-23)
- [Multi-core linking: the realloc override is off the guarded path (2026-09-23)](#multi-core-linking-the-realloc-override-is-off-the-guarded-path-2026-09-23)
- [Checking every lift, at no cost to preparation (2026-11-18)](#checking-every-lift-at-no-cost-to-preparation-2026-11-18)
- [Preparing a component with one graph parse (2026-11-18)](#preparing-a-component-with-one-graph-parse-2026-11-18)
- [Linking a component that embeds an interpreter (2026-11-30)](#linking-a-component-that-embeds-an-interpreter-2026-11-30)
- [TinyGo's scheduler on every call (2026-11-30)](#tinygos-scheduler-on-every-call-2026-11-30)
- [A componentize-py component, first and later instances (2026-12-14)](#a-componentize-py-component-first-and-later-instances-2026-12-14)

**The design**

- [The six results behind the design, as the README gave them (2026-11-17)](#the-six-results-behind-the-design-as-the-readme-gave-them-2026-11-17)

**Moved from the guides (2026-11-17)**

- [A benchmark that lied, and how it was caught (from the design notes)](#a-benchmark-that-lied-and-how-it-was-caught-from-the-design-notes)
- [Where a call's time goes (from the design notes)](#where-a-calls-time-goes-from-the-design-notes)
- [The feature page's benchmarks (from docs/features.md)](#the-feature-pages-benchmarks-from-docsfeaturesmd)
- [Path arm results (from bench/paths/README.md)](#path-arm-results-from-benchpathsreadmemd)
- [The tuning guide's measurements (from docs/tuning.md)](#the-tuning-guides-measurements-from-docstuningmd)
- [Restore against the 0.8 releases (from docs/snapshots.md)](#restore-against-the-08-releases-from-docssnapshotsmd)
- [A reactor request before shared restore (from docs/compiled-tier.md)](#a-reactor-request-before-shared-restore-from-docscompiled-tiermd)
- [What adding the collector cost (from docs/gc.md)](#what-adding-the-collector-cost-from-docsgcmd)


## Compiled-code lifetime, before any of it is generated

`src/wasm_code_slots.erl` is the mechanism the spike is not allowed to use
until it exists. A fixed pool of sixteen slots, each owning one **pre-interned
module name** written into the source, so the complete set of atoms this module
can ever create is decidable by reading it. Nothing derived from a user's
module becomes an atom: the atom table is node-wide and never reclaimed, so a
generated name taken from a module's own bytes is a permanent leak with the
sender holding the tap.

A slot is held by **leases**, and there are two kinds because an instance can
be destroyed while a call into it is still running. Releasing the instance's
lease must not let the code be replaced underneath that call, so a call holds
one of its own and reuse waits for the last of either.

Exhaustion answers `{error, no_slot}`, which means interpret this module
instead. A manager that could not say that would have to kill a caller or grow
the atom table, and both are worse than being slower.

### Where `soft_purge/1` actually helps, which is not where it looks

`code:purge/1` kills processes still running old code and is never called.
Reuse goes through `code:soft_purge/1` -- but **`soft_purge/1` can only see
*old* code**, which exists only once a name has been loaded twice. So it says
nothing at all about a process sitting in the generation that is current.

That makes the leases the primary guarantee and `soft_purge/1` the second: the
leases say nobody is in the current generation, and `soft_purge/1` catches
anyone still in the one before. The test walks both generations for exactly
this reason. Checking one of them proves nothing, and the first version of that
case asserted `false` where the answer is trivially `true`.

### The cases, named in the plan before the mechanism existed

An old instance still reaching its own code after a reuse was attempted; an
instance destroyed during a call; exhaustion answering `no_slot`; the same
module loaded and unloaded fifty times taking one slot rather than walking the
pool; a manager restart keeping the slots *and* rebuilding the monitors; a
holder that dies; 500 distinct modules generated and loaded with the atom table
growing by less than 100; and code still running never being purged.

Two mutations were tried against them. Releasing an instance lease dropping the
call's lease as well fails the case named for it. Handing out a slot without
`soft_purge/1` fails the two-generation case.

## Four defects, and one change that cost 75% for a reason nothing explains

### The gate was measuring 215 of 259 suites

`wasm_spec_SUITE` runs `wasm_spec_manifest:core/0` and logs whatever is left
over. 41 suites sat in that log, and they were not new proposals: `memory_copy1`,
`instance`, `linking0..3`, `imports0..4`, `load0..2`, `store0..2`, `traps0`.
`docs/features.md` said everything outside `core/0` was named as an out-of-scope
proposal, which was simply not true.

All 41 are core. Classifying them took the gate from 215 suites to 256, which is
every suite in the checkout, and turned up a real defect immediately.

**Cross-memory `memory.copy` never bounds-checked a zero-length copy.**
`wasm_memory:copy/5` answered `ok` for `Len = 0` before looking at either
address. The specification admits an address exactly at the end of a memory and
requires a trap one byte past it, whatever the length, and `memory_copy1.wast`
asserts both directions. The same-memory `copy/4` had it right, and `fill/4` and
`init/5` too, so this was one clause. A zero-length short-circuit reads as an
optimisation and is a hole.

**18 `assert_exception` commands had never run.** The harness skipped them as
belonging to an out-of-scope proposal, but exception handling is implemented and
has its own suite. So did the 4 `module_definition` commands, which are how
`instance.wast` checks that instantiation is generative -- core semantics, and
`wasm_wast` already parsed them. Both were gaps in `wasm_spec_runner`, not
missing features.

The gate now reads 65481 pass, 0 fail, **0 skip**, over 256 suites.

### Code-slot leases leaked a monitor each, and cost 5.8 us

`wasm_code_slots:drop/3` removed the ETS lease and left the monitor, so the
manager accumulated one monitor per lease it had ever handed out: 111 monitors
after 110 released leases. The fix needs a reverse index, because a `DOWN'
arrives with a reference and a release arrives with a lease and each has to find
the other.

The cost was the more interesting half. At 5.8 us a lease cannot be taken per
compiled call, and against a 1.4 us `call-fac-10` it cannot be taken per
outermost call either. So the two lease kinds now use two mechanisms, which is a
measurement rather than an inconsistency:

| | mechanism | cost |
| --- | --- | ---: |
| instance lease | `gen_server` call, monitored | 5.8 us |
| call lease | `atomics` counter per slot | **46.2 ns** |

That is the shape `wasm_heap` already uses for execution leases, and the reason
is the same: a lease on the call path costs more than the thing it guards. The
exposure it accepts is the same too. A process killed with `exit(Pid, kill)'
skips the `after' and leaves its count raised, so that slot is never reused
again; callers then interpret instead, which is the fallback the module exists
to provide, so it costs speed and never safety.

### `br_table` lowered to a tuple, and a branch change that had to be dropped

Two changes were planned here. One paid and one cost 75%.

**The one that paid.** `select_label/3` did `length/1` and then `lists:nth/2`,
two walks of the label list on every dispatch. Lowering the labels to a tuple in
`wasm_instance:ir_instr/2` makes both `tuple_size/1` and `element/2`, so a jump
table with a hundred entries costs what one with two costs.

| arm | before | after | change |
| --- | ---: | ---: | ---: |
| `br_table-32-labels-x10000` | 976 to 991 us | 615 to 639 us | **-36%** |
| `qjs-300k-js-iterations` | 108.0 ms | 93.8 ms | none |
| `loop.wasm` | 67.2 to 68.6 ns/iter | 65.6 to 65.8 | -3% |
| `call-fac-10` | 1193.0 ns | 1195.7 ns | none |
| `call_indirect` | 271.5 ns | 267.7 ns | none |
| `call-through-host-import` | 271.4 ns | 268.3 ns | none |

**The one that cost 75%.** `branch/3` calls `lists:nth(N + 1, Ctrl)` and then
`lists:nthtail(N + 1, Ctrl)`, walking the same cells twice. Replacing the pair
with one traversal returning `{Target, Rest}` is strictly less list work.

| | qjs, minimum of five interleaved passes |
| --- | ---: |
| `lists:nth` + `lists:nthtail` | 102.7 ms |
| one traversal returning a tuple | 181.8 ms |

Five pairs, every one of them, at a load average under 5. Reverted.

**This is the third time a small change to the dispatch path has cost about 70%
on real code and nothing on the loop**, after the operand-cache entry points and
the locals threading. The suspected mechanism is still unproven, and the honest
statement is the empirical one: `run/3` and the functions reached from it are a
regime where adding one call and one allocation to a hot path is not a small
change, and only QuickJS says so. `loop.wasm` was 3% *faster* with the
regression in place.

The rule that follows: **any change to `branch/3`, `run/3` or what they call has
to clear `bench/paths/realbench.erl` before it clears anything else.** The
synthetic loop cannot see this class of regression at all.

## The QuickJS arm was measuring a usage error

`bench/paths/realbench.erl` reports `qjs-300k-js-iterations` and did not run any
JavaScript. `_start` exits with `#{wasi_exit => 2}` and QuickJS prints its usage
message to stderr; the arm discarded the result of `wasm:call/3`, so it timed an
argument-parsing failure and labelled it 300,000 iterations.

**Pre-existing, and not caused by the compiler work**: the `391ea9a` tree, from
before any of it, fails identically.

What that does and does not invalidate:

- The **regression findings stand**. The arm is a deterministic workload that
  decodes a 1.8 MB module, instantiates it and interprets its way through
  startup, so a change that made it 70% slower really did make real compiler
  output 70% slower. That is what it caught three times, and it was right.
- The **label does not stand**. Every `qjs` figure in this document is startup
  and argument handling, not a compute-bound script, and the numbers are not
  comparable to anything that does run one.

The arm now asserts the call succeeded, so it can never quietly report a number
for a failed run again.

**Why it failed**: this is not a stock QuickJS. `qjs --help` answers
`qjs FILE [ARG ...]` and lists no `-e` at all, so every attempt to pass a script
on the command line was always going to print usage. The script is now written
out and handed over through a preopened directory, which is also the only way
this module gets a filesystem: no `dirs` means no filesystem, not the working
directory.

The difference that makes is the measure of how wrong the old number was.
Running the same 300,000 iterations for real takes **24,920 ms**, against the
109 ms the arm used to report for not running them. The arm is now 30,000
iterations so that it finishes.

### What the tier does to real compiler output

| | 30,000 JS iterations |
| --- | ---: |
| interpreted | 2610.7 ms |
| compiled | **1960.9 ms** |

**1.33x**, with `#{compiled => 918, entered => 2}` confirming generated code was
entered. Taken at a load average between 9 and 14, so read it as indicative.

That is a long way from the 26x the arithmetic loop gets, and the reason is not
mysterious: 55% of QuickJS functions compile, the other 45% cross back through
the interpreter on every call, and `call_indirect` -- which a bytecode
interpreter's dispatch loop is built out of -- is refused outright. The loop
measures what compiled code can do; this measures what a half-compiled module
does, and both are true.

**One number is withdrawn rather than recorded.** With the tier on this arm
measured 38.4 ms against 109.1 interpreted, and `wasm_jit:counts/0` answered
`#{compiled => 918, entered => 0}` for the same run -- generated code was never
entered at the outermost call, so a threefold speedup cannot be attributed to
it. It is unexplained, so it is not a result.

## `call_indirect` was 64% of the refusals

The first refusing instruction per function, before and after compiling
indirect calls:

| | plugin before | plugin after | qjs before | qjs after |
| --- | ---: | ---: | ---: | ---: |
| `call_indirect` | 20 | — | 481 | — |
| `memory.copy` | 16 | 16 | 43 | **107** |
| `memory.fill` | 2 | 2 | 0 | **31** |
| SIMD | 0 | 0 | ~57 | ~63 |
| **compilable** | **74.0%** | **87.3%** | **55.1%** | **76.6%** |

`memory.copy` more than doubling is not a regression: it is what was standing
behind `call_indirect` in functions that use both. Removing the top item reveals
the next one, which is the whole reason this histogram is kept per *first*
refusal and read as an ordering rather than as a census.

QuickJS came out at 76.6% against a prediction of about 84%, and the shortfall
is exactly that effect.

**Every indirect call crosses back into the interpreter**, including one whose
target was compiled alongside the caller, because the target is not known until
it runs. Turning that into a local call needs a per-module dispatcher and is
worth its own measurement.

The resolution is `wasm_exec:indirect_target/5`, which the interpreter already
used and which now takes the instance and the mutable half rather than a whole
`#st{}` -- generated code has the two and not the record. Reused rather than
restated, so `undefined_element`, `uninitialized_element` and the type mismatch
are one implementation. Dialyzer caught the first version fabricating a partial
`#st{}` to fit the old signature.

## Bulk memory finishes the plugin, and the tier gate fails

`memory.copy`, `fill`, `size`, `grow`, `init` and `data.drop`. The histogram,
same walk as above, now from `bench/paths/coverage.erl` so it is repeatable
rather than an ad-hoc script:

| | plugin before | plugin after | qjs before | qjs after |
| --- | ---: | ---: | ---: | ---: |
| `memory.copy` | 16 | — | 107 | — |
| `memory.fill` | 2 | — | 31 | — |
| `memory.size` | 1 | — | 1 | — |
| SIMD | 0 | 0 | ~63 | ~113 |
| f64 conversions and loads | 0 | 0 | ~90 | ~160 |
| **compilable** | **87.3%** | **100.0%** | **76.6%** | **83.0%** |

The plugin is finished: every one of its 150 functions compiles. QuickJS's
remaining 283 refusals are floats and SIMD and nothing else, which is items 3
and 4 of the plan and no surprises.

One implementation, as with the arithmetic: the interpreter's own bulk-memory
clauses were rewritten to call the same `wasm_exec:memory_*_at` helpers
generated code calls, so a bound or an operand width cannot be restated
differently on the two paths. `memory.copy` across two memories therefore gets
the fixed bounds check rather than a second copy of the broken one, and the
suite has a case for the zero-length copy at 65536 and at 65537 that pins it.

### The differential harness could pass without compiling anything

`wasm_core_SUITE` generated the module and compared it against the interpreter,
but never checked that the *exported* function was in the generated unit. A
case whose subject the generator quietly refused would compare the interpreter
against itself and pass. It now asserts membership. Nothing was actually
slipping through, but that is luck rather than design.

### The benchmark gate: the tier buys nothing on QuickJS, and costs 51 seconds

Tier off and on, `bench/paths/realbench.erl`, every run reported rather than the
minimum, `wasm_jit:counts/0` confirming generated code was entered:

| | run 1 | run 2 | run 3 |
| --- | ---: | ---: | ---: |
| tier off | 2097 ms | 12997 ms | 12623 ms |
| tier on | **53123 ms** | 12906 ms | 12447 ms |

**The 12-second figures here are an artefact and have been superseded.** They
are one process repeating the workload, which is a garbage collection effect and
not the cost of running QuickJS. See the section below: under a fresh process
per run it is 1.6 to 1.8 seconds either way. The conclusion of this section does
not change, and is stronger on the corrected numbers.

Generating and loading QuickJS's 1383 compilable functions takes **51 seconds**
and produces a 7.9 MB BEAM module; one function alone (index 112, 9577
instructions) takes 2.2 s. After that the compiled code is **indistinguishable
from the interpreter**. `entered` is 3, so this is not a fallback being
mislabelled -- the compiled code ran and was no faster.

Why it is no faster is not yet measured. The two candidates are that every
`call_indirect` crosses back into the interpreter, which is what a bytecode
dispatch loop is built out of, and that the 17% still refused are called from
the hot path so each of those calls crosses too. Both are worth measuring
before any more instructions are added.

**The tier must not be enabled by default for a module this size.** Nothing
here is a regression from the bulk-memory change: `0a833f3` measures the same,
53.1 s against 12.8 s.

The plugin arm is flat, 544-620 us off against 558-606 us on across three
interleaved passes, with all 150 functions compiled and generated code entered
1000 times. That arm instantiates and destroys per iteration and is dominated
by it, so it cannot show a per-call win either way. It needs replacing before
it can answer this question.

`bench/cross/loop.wasm` is unmoved at 2.58 ns/iteration against the recorded
2.59, so the synthetic compiled path still does what it did.

## Repeating QuickJS in one process is a garbage collection artefact

`bench/paths/matrix.erl` exists to answer this, and `msacc` answered it in one
run. Three iterations of QuickJS in one process:

| run | wall | reductions | msacc gc | msacc emulator |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 2064 ms | 795,826,525 | 310,082 | 1,737,230 |
| 2 | **13,444 ms** | 838,349,463 | **10,948,009** | 2,468,700 |
| 3 | 1744 ms | 794,660,136 | 25,445 | 1,691,691 |

Identical reductions, comparable emulator time, and **35x to 430x the collection
time**. The slow run does *fewer* collections (793 against 1218), so each one is
far more expensive: the signature of a large live set being swept rather than of
allocation churn. The interpreter's process heap peaks at 10 million words and
90 MB on this workload.

Over five iterations it is bimodal, not monotonic: 2299, 13096, 13026, 1721,
13021 ms. A run either spends about 25,000 units in collection or about
10,500,000. An explicit `erlang:garbage_collect/0` before each run does not
prevent it, so this is not leftover garbage from the previous iteration.

**A fresh process per run removes it**: 2002, 1628, 1660 ms, and runs 2 and 3
are within 2%. Collection time drops to 20,000 units.

### What this corrects

The earlier entry here called it node-global on the strength of an experiment
that ran in a fresh process and still measured slow. That was wrong. It is
per-process heap state, and the earlier experiment was measuring something else.

It also corrects the numbers. **QuickJS runs in about 1.6 to 1.8 seconds, not
12.5.** Every 12-second figure in this file was one process repeating the
workload, and is an artefact.

`realbench` now runs each iteration in a fresh process and reports every run
rather than a minimum. Under that protocol:

| qjs | run 1 | run 2 | run 3 |
| --- | ---: | ---: | ---: |
| tier off | 1974 ms | 1823 ms | 1645 ms |
| tier on | 54,023 ms (compiling) | 1730 ms | 1584 ms |

So the steady-state tier win on QuickJS is **4 to 6%, which is inside the
noise**, against 54 seconds paid once. The conclusion of the section above
stands and is now measured on numbers that can be trusted.

**The withdrawal of the 1.33x from `cbad77c` also stands.** That arm took a
minimum across a fast run and a slow one, so which arm looked faster was decided
by which run the minimum landed on.

### Still open

Why a run is bimodal rather than uniformly expensive. The heap is about the same
size either way, the reductions are within 5%, and a forced fullsweep beforehand
changes nothing. The likely direction is the interpreter's live set: a
10-million-word heap for a workload whose real live data is a 1.7 MB linear
memory is itself the defect, and the per-process lowered-IR cache
(`{wasm_ir, Id, Idx}` in `wasm_instance`) is the first place to look. Reducing
that heap would make the collector's choice stop mattering.

Sharpened later on a larger guest: the difference is 183 major collections
against one, not collection time in general. See the CPython section at the end
of this file.

## What the garbage collection is actually about: 1.4 billion words a run

The section above found that collection time explains QuickJS. This is what
collection is about, and the first answer was wrong.

### The wrong answer

The interpreter's process heap peaks at 10 million words on QuickJS. Broken
down at peak, before `destroy` erases anything:

| dictionary key | count | MB |
| --- | ---: | ---: |
| `wasm_ctx_cache` | 1 | 35.4 |
| `wasm_inst` | 1 | 35.2 |
| `wasm_ir` | 223 | 4.8 |

The first two share, so it is one copy of the decoded module, not two. And the
decoded module is 35.4 MB for a 1.8 MB binary, of which **25.5 MB is the bodies
of the 1443 functions out of 1666 that are never called**.

That looked like the whole story, and the obvious fix followed: keep each body
as a slice of the module binary, a sub-binary of about six words, and decode and
re-check it on first call. It works, and `#module{}` drops from 35.4 MB to
0.9 MB.

**It is a 10x regression.** Interleaved against the same commit:

| | run 1 | run 2 | run 3 |
| --- | ---: | ---: | ---: |
| before | 2231 ms | 12,698 ms | 1576 ms |
| after | 16,842 ms | 16,551 ms | 16,647 ms |

The heap fell from 10.1 million words to 1.2 million and the collection count
rose from 1218 to 7101. Reductions moved by 7%.

### The right answer

**The interpreter allocates 1.4 billion words per QuickJS run.** That is about
11 GB of garbage for 30,000 JavaScript iterations, or roughly 47,000 words per
iteration. Collection cost is governed by how often that allocation forces a
collection, which is set by the size of the heap, and not by the size of the
live set at all.

The 35 MB of decoded module was accidentally acting as a heap floor. Removing it
let the heap settle at 1.2 million words, and 1.4 billion words of allocation
through a 1.2-million-word heap is 7100 collections.

Setting `min_heap_size` explicitly says so directly:

| `min_heap_size` | run 1 | run 2 | run 3 | collections |
| --- | ---: | ---: | ---: | ---: |
| default, bodies shed | 16,727 ms | 16,605 ms | 16,842 ms | ~7100 |
| 4,000,000 words, shed | 2606 ms | 2284 ms | 4800 ms | ~350 |
| 16,000,000 words, shed | 2824 ms | 2937 ms | 3096 ms | ~85 |
| 4,000,000 words, not shed | 2765 ms | 2636 ms | 6139 ms | ~330 |

Three things fall out of that table. Heap sizing removes the bimodality whether
the bodies are shed or not, so it is the fix for the anomaly. Shedding plus a
sized heap is **better** than the same heap without it, so the two are
complementary rather than alternatives. And past about 4 million words a bigger
heap stops helping, because each collection costs more than the ones it saves.

`wasm.erl`'s `with_room/2` already does exactly this around module building, for
exactly this reason, with the numbers recorded next to it. What is missing is
the same treatment at the invocation boundary, and a policy for the size: a
fixed 32 MB minimum on every call would be absurd for a plugin making two
hundred small ones, so it has to be adaptive or opt-in.

### The regimes, measured

Chasing it further found the shape of the thing. Live set at the start of each
run, in one process, against wall time and the cost of a single collection:

| live before | wall | collections | units each |
| ---: | ---: | ---: | ---: |
| 5,157,867 | 2261 ms | 1208 | 227 |
| 6,189,440 | **13,553 ms** | 772 | **13,154** |
| 7,427,328 | **1726 ms** | 1181 | **20** |
| 6,189,440 | 12,708 ms | 782 | 13,218 |
| 7,427,328 | 1582 ms | 1181 | 18 |

**A larger live set is 8x faster.** That kills the "big live set is expensive"
reading outright. What alternates is the collector's mode: 1181 cheap
collections at about 20 units each, against 772 sweeps at 13,000. The process
oscillates between generational collection working and every collection being a
sweep, and the oscillation is deterministic run to run.

Nothing pins it to the fast side. `min_heap_size` at 7.5 or 10 million words
gives a stable 4 seconds, with few collections that are each expensive: a bigger
young generation means more survives each collection, so the old heap fills and
sweeps anyway. `fullsweep_after` at 0 gives a stable 4.3. Both are better than
the 12.7-second mode and worse than the 1.6-second one.

Shedding the bodies changes the picture, because it is the live set that makes a
sweep expensive:

| configuration | runs | collections | units each |
| --- | --- | ---: | ---: |
| shed, default heap | 17,324 / 17,023 / 17,242 | ~7100 | 2030 |
| shed, `min_heap_size` 2M | **1510 / 3713 / 1499 / 3845 / 1540** | ~690 | 11 to 2300 |
| shed, `min_heap_size` 4M | 2595 / 3708 / 3728 / 3694 | ~365 | 2900 |
| unshed, default heap | 1582 to 13,553 | 772 to 1208 | 18 to 13,218 |
| fresh process per run | 2002 / 1628 / 1660 | ~1420 | 14 |

**1499 ms is the fastest QuickJS number measured anywhere in this project**, and
it is shedding plus a 2-million-word floor. It still alternates with a
3.7-second mode, so it is not yet a configuration to ship.

The one thing that is reliably fast is **a fresh process per invocation**, at
1.63 seconds with collection at 1.3% of the run. That is what `realbench` does
now, and it is fast for the reason the others are not: a process that has never
run an invocation has no old heap to sweep.

### What this means for the plan

**Neither change ships alone.** Shedding without heap sizing is a 10x
regression. Heap sizing without shedding leaves 35 MB on the heap for nothing.
Together they are stable at about 2.4 seconds with 39x less memory, against a
bimodal 1.6 to 12.7 today. The shedding half is on the `lazy-bodies` branch
with its own round-trip test over all 1666 functions.

**Reducing the allocation rate is not the lever, and this was checked before
acting on it.** In a healthy run collection is 1.3% of the time: `msacc` reports
`gc=20557` against `emulator=1580743`. The synthetic loop allocates 42 words per
iteration, about 2.8 per instruction, which is already low because the bounded
operand cache took that win: the record update it removed was ten words per
instruction that touched the stack. There is no second -45% waiting there. The
allocation rate only matters through the collector's mode, and the mode is what
needs fixing.

**What is left is a choice about where an invocation runs**, and it is the
embedder's to make rather than a tuning constant:

- **A fresh process per invocation.** Reliable, 1.63 seconds, and the only
  configuration measured that does not oscillate. Costs a spawn and a copy of
  the results, which is nothing against a long invocation and everything against
  two hundred small ones.
- **Shedding plus a heap floor.** The fastest measured, 1.50 seconds, and 39x
  less memory, but still alternating with a 3.7-second mode.
- **A heap floor alone.** Stable at about 4 seconds. Worse than both, and the
  simplest.

None of these is free and none is obviously right for every embedder, so the
next step is a decision rather than a commit.

The plugin, at 150 functions and a 364,000-word heap, shows none of this: 1.2,
1.6 and 0.9 ms across repeated runs with 455 units of collection time. The
effect needs a real module to appear, which is why the synthetic loop never saw
it.

## The boundary was a one-way door, and the hot function is refused for floats

### The defect

`wasm_jit:entry/3` was called only at `Depth =:= 0` (`src/wasm.erl`), and
`wasm_exec` never consulted the code slot. There was no path from the
interpreter into compiled code, so the first refused function or the first
`call_indirect` dropped execution into the interpreter **permanently**, taking
the rest of the program with it including everything that had been compiled.
`entered => 3` across three runs was the fingerprint: one entry per run, never
re-entered.

`wasm.erl` argued against exactly this fix, on the grounds that a test inside
`do_call/4` is the kind of change that has cost 70% on QuickJS three times. It
was right about the risk and wrong about the conclusion. The risk is answered by
measuring the interpreted arm, which is unmoved.

### The fix

`#st.code` names the generated module, and is set only where a call lease is
already held for the whole invocation: `wasm_jit:compiled/3`'s not-compiled
fallback, and `call_out/5`. So no lease is taken per call, no slot can be reused
underneath one, and the tier-off cost is one element comparison on the call path
and nothing at all on the dispatch path. It is cleared when fuel is finite, so
a metered invocation cannot reach compiled code that does not charge fuel.

Generated `invoke/5` takes the caller's **depth** as its fifth argument, where
it used to take a limits map it ignored. Entering at zero from part way down a
call stack would let a recursion go the whole depth budget deeper at every
crossing. `?ABI` goes to 2.

An indirect call whose target is in this instance and compiled now dispatches
into generated code instead of crossing. The generator writes its own module
name in as a literal, because which module it is was decided at generation time
and a dispatch loop reaches this often enough that an `atomics` read to
rediscover it would be part of the cost being removed.

### It works, completely

| | interpreted calls per run |
| --- | ---: |
| tier off | 23,069 |
| tier on | **1,013** |

**95.6% of calls now reach compiled code**, against none below the outermost
invocation before. Re-entries fell from 20,760 to 11,454 across three runs when
indirect dispatch landed, which is the same thing seen from the other side:
an indirect call that used to cross and then re-enter now goes straight there.

### And it buys nothing, for a reason worth having

| qjs, fresh process per run | run 2 | run 3 |
| --- | ---: | ---: |
| tier off | 1798 ms | 1773 ms |
| tier on | 1909 ms | 1772 ms |

Tier-off makes 23,069 calls in 1773 ms. Tier-on makes 1,013 and takes the same
time. **Those 1,013 calls therefore carry essentially the whole run**, and every
one of them is a function the generator refused:

| func | calls | share of what is left | refused for |
| ---: | ---: | ---: | --- |
| 120 | 554 | 54.7% | `f64_convert_i32_u` |
| 54 | 121 | 11.9% | `f64_convert_i32_u` |
| 215 | 60 | 5.9% | `f64_convert_i64_s` |
| 545 | 59 | 5.8% | `f64_load` |
| 580 | 57 | 5.6% | `v128_const` |

JavaScript numbers are f64, so QuickJS's bytecode loop converts between integers
and doubles constantly, and **one refused conversion keeps the hottest function
in the module interpreted**. Compiled code runs 95.6% of the calls and 268,000
memory operations a run, which at 21 ns each is 5.6 ms of 1770: it is executing
the cold 95% of the program.

### What this settles

**A static coverage histogram is not a plan.** 83% of QuickJS compiles and it is
worth zero, because the share that matters is time and not functions. That is
what `PERF.md` meant by reading the refusal table as a ceiling, and this is the
first measurement that puts a number on the gap: 83% by function, about 0% by
time.

The next change is **floats**, and specifically the integer-to-double
conversions, not more coverage in general and not the memory path. `load_at` is
ten frames deep and it does not matter yet, because compiled code is not where
the loads are happening. Phase 3 was the wrong next step and this is why the
plan gated it behind measuring re-entry.

## Floats compile, and the tier is still not faster on QuickJS

### The change

Every float operation is in the subset now: arithmetic, comparisons, the
conversions, the reinterprets, `f32`/`f64` loads and stores, and float
constants (an immediate that may be a symbolic infinity or a NaN with a payload,
which `cerl:abstract/1` takes either way). All of them route to
`wasm_num_float` through `wasm_exec:op1/2` and `op2/3`, so the NaN payloads and
symbolic infinities have one implementation and the two paths cannot drift.

**Four are inlined instead**, and only four: `f64.convert_i32_s`,
`convert_i32_u`, `convert_i64_s` and `convert_i64_u`. They are *total*, so they
need none of `wasm_num_float`: `round_to(64, F)` is the identity, the signed
pair is `float/1`, and the unsigned pair is `float/1` of the value masked to its
width. The BEAM keeps a float unboxed inside a function and boxes it at a call
boundary, so calling out for these would allocate on every conversion in the
hottest function of the module. f32 is deliberately not inlined: every f32
result has to be rounded to single precision and Erlang has no native way.

| compilable functions | before | after |
| --- | ---: | ---: |
| Rust plugin | 100.0% | 100.0% |
| QuickJS | 83.0% | **93.0%** |

QuickJS's remaining 117 refusals are SIMD and nothing else.

### It does what it was meant to, and that is not what it looked like

Interpreted *calls* per QuickJS run, with the tier on:

| | interpreted calls |
| --- | ---: |
| tier off | 23,069 |
| two-way boundary | 1,013 |
| plus floats | **204** |

Every one of the 204 is refused for SIMD, and the run takes the same time it
always did: 1782 ms with the tier on against 1760 off.

**Counting calls was measuring the wrong thing, and it said the opposite of the
truth.** Counting the interpreter's dispatch instead, by call-count tracing on
`wasm_exec:run/3` rather than by inference:

| | wall | `wasm_exec:run/3` calls |
| --- | ---: | ---: |
| tier off | 2408 ms | 148,803,822 |
| tier on | 67,938 ms | **147,586,565** |

**The interpreter still executes 99.2% of every instruction with the tier on.**
Those 204 remaining entries average about 720,000 dispatches each: they are
functions entered rarely that loop enormously, which is exactly what a bytecode
interpreter's main loop is. A function entered once and a function entered once
that runs for a second are indistinguishable by call count, and that is the
mistake.

So the functions still interpreted are not the leftovers. **They are the
program.** And they are refused for SIMD.

Compiled code performs 283,000 memory operations a run and about 1.2 million
dispatches worth of work, which is the same 1% seen from two other directions.

### What this settles, again and harder

93% of QuickJS's functions compile and **about 1% of its executed instructions
do**. The gap between a static coverage count and a time-weighted one is not a
correction of a few points, it is two orders of magnitude, and it has now
mis-directed this plan twice: once into the memory path and once into believing
floats had finished the job.

**SIMD is not worth "about 4 points". It is worth essentially all of QuickJS**,
because one `v128.const` in the bytecode interpreter keeps the whole loop out of
compiled code, exactly as one `f64.convert_i32_u` did one level above it.

### The benchmark is sound, which had to be checked

Three defects have been found in this arm already, so before concluding anything
about the tier, whether it measures its workload at all:

| JavaScript iterations | run 1 | run 2 |
| ---: | ---: | ---: |
| 0 | 366 ms | 61 ms |
| 1000 | 116 ms | 116 ms |
| 30,000 | 1668 ms | 1664 ms |
| 300,000 | 16,751 ms | 16,892 ms |

It scales: 55.6 microseconds per JavaScript iteration, with startup at about
60 ms. The loop is the workload and the arm measures it.

### Ruling out the generator, which was the wrong suspect

Before blaming the generated code, three shapes were measured against the
interpreter on synthetic modules built for the purpose. A bytecode dispatch
loop, which is what QuickJS is and what `loop.wasm` is not:

| arms | locals | interpreted | compiled | ratio |
| ---: | ---: | ---: | ---: | ---: |
| 4 | 0 | 134.3 ns | 3.8 ns | 35.1x |
| 64 | 0 | 658.1 ns | 3.9 ns | 170.1x |
| 256 | 0 | 2305.3 ns | 4.4 ns | 519.4x |
| 256 | 64 | 2407.3 ns | 10.2 ns | 236.9x |

And with the work inside each arm grown, so the generated module grows while the
interpreted work per dispatch grows with it:

| instructions per arm | interpreted | compiled | ratio |
| ---: | ---: | ---: | ---: |
| 1 | 2365.8 ns | 10.0 ns | 235.7x |
| 32 | 3288.9 ns | 34.8 ns | 94.5x |
| 128 | 6912.0 ns | 134.2 ns | 51.5x |
| 512 | 18,374.3 ns | 530.6 ns | 34.6x |

**The generator handles this shape well.** A 256-arm dispatch with 64 locals runs
at 10 ns against the interpreter's 2400, and it is still 35x ahead at 131,000
instructions in a function. Neither the dispatch shape, nor the operand count,
nor code size explains QuickJS. Nothing was wrong with the generated code; it
simply was not running.

### A real cost, but not this one: the frame convention

Every control frame the generator emits is a Core function taking the locals and
the live operands as arguments, so a loop back edge copies all of them. The same
counted loop, with dead-but-live locals added:

| extra locals | interpreted | compiled | ratio |
| ---: | ---: | ---: | ---: |
| 0 | 40.4 ns | **3.4 ns** | 11.8x |
| 8 | 38.8 ns | 3.5 ns | 11.2x |
| 24 | 48.0 ns | 3.9 ns | 12.2x |
| 48 | 60.4 ns | 6.7 ns | 9.1x |
| 72 | 60.5 ns | 9.5 ns | 6.3x |
| 120 | 69.7 ns | **15.6 ns** | 4.5x |

**Compiled code is 4.6x slower at 120 locals than at none**, and its advantage
falls from 11.8x to 4.5x. `bench/paths/subset.erl` measured QuickJS's worst
function at 71 locals and 257 nesting levels, against `loop.wasm`'s three and
two, which is why the synthetic loop reports 12x and the real module reports 1x.

This is a real cost and a real lever, and it is **not** the explanation for
QuickJS: the dispatch table above shows compiled code winning by 35x to 237x on
the shape QuickJS actually has. It is worth having for its own sake and it is
not the next thing to do.

### What to do about it

Not next. SIMD is next, and for the reason above. When the frame convention does
come up, the question is whether locals have to be arguments at all. The alternative is the one the interpreter already
uses and that the bounded operand cache was built on: keep a bounded number in
arguments and spill the rest, so a branch copies a fixed small number rather than
all of them. `PERF.md` records that Erlang caps arity at 255 and real functions
exceed that in locals alone, so a version that passed everything was never
available; what this table says is that passing everything is not merely
unavailable at the top end, it is already the dominant cost at 48.

## SIMD, and the tier finally pays: 9.0x on QuickJS

The whole vector set, as a handful of generator clauses. Every vector
instruction was already shape-tagged by `wasm_instance:ir_instr/2` into
`simd_unary`, `simd_binary`, `simd_shift`, `simd_splat`, `simd_ternary`,
`simd_lane`, `simd_replace`, the four memory forms, `i8x16_shuffle` and
`v128_const`, so thirteen clauses cover the 240 opcodes the proposal lists. The
pure ones call `wasm_simd` directly, which is the function the interpreter
calls; the four that touch memory go through `wasm_exec` so the address width
and the bounds check keep one definition, and the interpreter's own clauses were
rewritten onto the same helpers.

| compilable functions | before | after |
| --- | ---: | ---: |
| Rust plugin | 100.0% | 100.0% |
| QuickJS | 93.0% | **100.0%** |

### The gate that matters

Coverage has mis-directed this plan twice, so the gate is the interpreter's
dispatch count:

| | wall | `wasm_exec:run/3` calls |
| --- | ---: | ---: |
| tier off | 2138 ms | 148,803,822 |
| tier on | (compiling) | **0** |

**Zero.** The interpreter executes not one instruction. And the steady state,
fresh process per run:

| qjs | run 1 | run 2 | run 3 |
| --- | ---: | ---: | ---: |
| tier off | 2045 ms | 1769 ms | 1796 ms |
| tier on | 107,650 ms (compiling) | **202 ms** | **196 ms** |

**9.0x**, with `reentered => 0` and `compiled => 1666`. This is the first time
the tier has moved a real module at all.

`bench/cross/loop.wasm` is unmoved at 2.51 ns/iteration, and the plugin arm is
flat at 535 to 587 microseconds either way, which is what it has always been:
that arm instantiates and destroys per iteration and is dominated by it.

### What the sequence says

Four changes, each of which looked finished and was not:

| | QuickJS functions | QuickJS execution | wall |
| --- | ---: | ---: | ---: |
| one-way boundary | 83% | ~0% | 1.0x |
| two-way boundary | 83% | ~1% | 1.0x |
| plus floats | 93% | ~1% | 1.0x |
| plus SIMD | **100%** | **100%** | **9.0x** |

Coverage moved 83, 83, 93, 100 and bought nothing until the last step. **The
tier was worth zero at 93% and 9x at 100%**, because a single unsupported
instruction anywhere in the hot function keeps that whole function interpreted,
and a bytecode interpreter is one function. There is no partial credit on a
module whose execution is concentrated the way a language runtime's is.

That is the argument for finishing a subset rather than growing it, and it is
not visible in any static count. It also retires the reading of
`bench/paths/subset.erl` that started all of this: floats and SIMD were "under a
percentage point" and "about four points" of QuickJS by function, and between
them they were the entire thing.

### What is now the cost

Compiling 1666 functions, paid once per module and inside the first call. That
is the remaining defect and it is `wasm_jit`'s, not the generator's.

**The OTP compiler's passes, priced on the real module:**

| options | compile | BEAM | steady state |
| --- | ---: | ---: | ---: |
| default | 119.9 s | 14.7 MB | 141 ms |
| `no_ssa_opt` | **45.9 s** | 15.4 MB | 155 ms |
| `no_ssa_opt` + type, bsm, postopt | 42.1 s | 15.8 MB | 154 ms |

**The SSA optimiser is 74 of the 120 seconds and buys 10% of run time.** While
compilation happens inside the first call that trade is obviously wrong, so
`baseline` is the default and `#{compile_quality => full}` asks for the other
one. It is the same reason V8 ships Liftoff and Wasmtime ships Winch: the first
thing a tier owes you is not to be slower than interpreting. The other three
passes together were worth a further 3.8 seconds and are left on.

Measured end to end, that is **107.6 seconds down to 46.5**, with the steady
state unmoved at 196 to 198 ms against 1850 to 2098 interpreted.

### And compilation moved off the call

A call no longer waits for it. What an embedder sees now, `compile_after => 1`
so the very first call triggers it:

| | wall | compiled code |
| --- | ---: | --- |
| call 1 | 1971 ms | not yet |
| calls 2 to 6 | 1724 to 1829 ms | not yet |
| (background compile) | 35.3 s | |
| warm call | **146 ms** | in use |

Every call runs at interpreter speed until the module is ready and then drops to
compiled speed. **Nothing is ever slower than interpreting**, which is the
property the tier lacked and the one that decides whether it can be on by
default.

The process that does the work also *owns* the slot reservation. That is what
makes it safe rather than merely asynchronous: if it dies the reservation dies
with it, and the generation token in `publish/1` already stops a compiler slow
enough to be overtaken from publishing over whatever replaced it. A caller could
not own it, because a caller returns long before the compile finishes and would
take the reservation with it. Nothing bounds the number of compilers except the
sixteen slots, which is the bound that matters: the seventeenth interprets.

An instance is asked for once, not once per hot call, through a third counter in
the `atomics` array it already carries. Asking copies the instance to the
process that will do the work, and on QuickJS that is 35 MB.

`wasm_jit:await/2` blocks until an instance will run compiled, for tests and for
embedders warming an instance before serving with it. `#{compile_sync => true}`
keeps the old behaviour for callers that would rather wait than measure
something half compiled.

### And it compiles what ran, not what exists

Which functions a workload uses is already recorded, for free and for a
different reason: a body is lowered on first call and the indices are kept so
that releasing the instance erases exactly those. Reading that record answers
"what does this workload run" without counting anything on the call path, where
a per-function counter would cost every call.

**QuickJS is 1666 functions and the workload reaches 223.** A function left out
is not a correctness question: `invoke/5` answers `not_compiled` and it is
interpreted, and since the boundary became two-way it can still call back in.
For this workload nothing is left out that matters, and `reentered => 0` says
so.

The record is read at the **end** of an invocation, and that is the whole point.
At the start it is empty, so an instance asking then compiles all 1666 because
it cannot yet know that 223 is the answer. Adopting stays at the start, because
an instance that waited until the end of its first call to adopt a module
somebody else already built would interpret that call for nothing, and for a
workload of one call per instance that means interpreting always.

### Two regressions this caused, and what they taught

**The plugin arm went from 684 microseconds to 64,386.** Adopting was written as
`claim_loading` followed by `abort` when nothing was resident, which is two
gen_server round trips on every hot call, and `compile_after => 1` makes every
call hot. On a three-microsecond call that is 320 microseconds of overhead.
Reading first with a match spec over sixteen rows and claiming only when
something is there fixes it.

**`bench/cross/loop.wasm` went from 2.51 nanoseconds an iteration to 4.66**, and
this one changed a decision. `no_ssa_opt` was measured at 10% on QuickJS and
adopted as the default on that basis. It costs **86% on tight arithmetic**,
which is what the SSA optimiser is actually for; 10% is what a bytecode
interpreter's dispatch loop happens to lose. So `full` is the default again, and
it is affordable now for the two reasons this section is about: nobody waits for
it, and it runs over 223 functions rather than 1666.

### Where it ends up

| | |
| --- | ---: |
| functions compiled | **223** of 1666 |
| background compile | **22.6 s**, at full optimisation |
| calls while it compiles | 1.7 to 2.0 s, interpreter speed |
| warm call | **150 ms** |

And under the benchmark protocol, warmed:

| qjs | run 1 | run 2 | run 3 |
| --- | ---: | ---: | ---: |
| tier off | 1922 ms | 2011 ms | 1924 ms |
| tier on | **223 ms** | **226 ms** | **217 ms** |

**8.8x**, against 107.6 seconds of blocking compilation four commits ago.
`loop.wasm` is unmoved at 2.77 ns/iteration and the plugin arm is flat at 687
against 702 microseconds, which is what it has always been.

### What is left

**One shot, and honestly so.** A function that becomes hot after the module is
built is never compiled, because there is one slot per module and no mapping
from a function to a shard. A workload with phases would want more than this.
Multiple shards per module is the change, and it is not urgent: nothing waits,
and what is compiled is already what ran.

## What linear memory costs, and the floor underneath it

With the tier running the whole of QuickJS, the memory path is back on the table
for the first time: it was 0.3% of a run when compiled code executed 1% of the
program, and it is now about a fifth of one. **1.9 million memory operations per
QuickJS run.**

Priced directly, in a tight loop, so the numbers are the path and not the
workload around it:

| | ns |
| --- | ---: |
| `atomics:get/2` alone | 5.14 |
| `atomics:put/3` alone | 6.13 |
| **`atomics` get then put, same word** | **19.13** |
| aligned 8-byte load, `wasm_memory` | 11.19 |
| i32 load, `wasm_memory` | 14.56 |
| i32 load, through `wasm_exec:load_at/5` | 21.26 |
| i32 store, `wasm_memory` | 33.33 |
| i32 store, through `wasm_exec:store_at/6` | 37.77 |

And in generated code, measured as the difference between the same counted loop
with and without one store and one load: **72.1 nanoseconds for the pair**,
against 3.29 for the loop itself.

### The floor

A four-byte store into a 64-bit `atomics` word is a read-modify-write, and
**get-then-put on one word costs 19.13 nanoseconds**, far more than the 11.3 the
two operations cost separately: the read-after-write dependency and the
barriers are most of it. That is the floor for a narrow store, and it is a
property of backing linear memory with `atomics` rather than of any code in this
project. An aligned 8-byte store escapes it, because `write/4` writes the word
whole; a 32-bit one cannot, because `atomics` arrays are 64-bit.

So the ceiling on this runtime's memory performance without a NIF is about **5
nanoseconds a load and 19 a store**, against 21.3 and 37.8 when this was
measured. The gap is address arithmetic, masking, the bounds check and the
dispatch on the operation.

Part of it needs no coupling at all and is taken below. Re-measured once that
part landed, minimum of five:

| | ns | above the floor under it |
| --- | ---: | ---: |
| `atomics:get` alone | 4.77 | |
| `atomics` get then put, one word | 9.59 | |
| `wasm_memory:load/3` | 13.76 | 9.0 |
| `wasm_exec:load_at/5` | 17.55 | 3.8 |
| `wasm_memory:store/4` | 32.67 | 23.1 |
| `wasm_exec:store_at/6` | 34.59 | 1.9 |

The wrapper is nearly gone: 3.8 nanoseconds on a load and 1.9 on a store. **What
is left is inside `wasm_memory`, and it is mostly the store**: 23 nanoseconds
above the read-modify-write floor, against 9 on a load. The bounds check, the
chunk index and the shift and mask account for it, and generating them inline
would be worth roughly 12% of a compiled QuickJS run, most of that on stores.

That is the coupled part, and it is a decision rather than a task for two
reasons.

It needs the generator to index `#mem{}`, which is a silent breakage waiting for
the next field: the way to make it defensible is a header of field indices
beside the record and a test asserting they agree, so a field addition fails a
test rather than corrupting memory.

And it needs the memory handle hoisted out of the loop to be worth much, which
needs invalidating it wherever the chunk tuple can change: `memory.grow` and any
call, since a callee can grow. That is ordinary compiler work and it is also
exactly the shape of change this project has got wrong four times by trusting a
synthetic loop over a real module.

### Done, and what it was worth

A load or a store is generated inline now, and **only the ordinary case**:
a private memory, so the page count and chunk tuple are in the handle rather
than published in a cell; the access in bounds; and the access not straddling
two 64-bit words. Anything else calls `wasm_exec`, which is unchanged and stays
the only path that can trap. That is what bounds the risk: the inline path
cannot reach a trap, cannot see a growing memory, and cannot handle a straddle,
and the guard is what says so.

The coupling is made loud rather than avoided. `include/wasm_memory.hrl` holds
the field indices, `wasm_memory:field_indices/0` answers the real ones, and
`wasm_core_SUITE` asserts they agree, so adding a field to `#mem{}` fails a test
instead of reading the wrong word.

One store plus one load in compiled code, five interleaved pairs on a box at
load average 39 to 104:

| pair | calling | inline |
| ---: | ---: | ---: |
| 1 | 73.24 ns | 62.61 ns |
| 2 | 106.52 | 71.06 |
| 3 | 168.11 | 60.27 |
| 4 | 62.24 | **35.17** |
| 5 | 62.36 | 46.42 |

**Inline wins all five.** Minimum of each arm, which is the statistic that
survives a loaded machine, is 62.24 against 35.17: **43% off a store and a
load**, or about 27 nanoseconds a pair. On the roughly 950,000 pairs a QuickJS
run performs that is about 26 milliseconds of 195, which is the 12% this section
predicted before it was written.

The noise floor deserves saying. The `arith` arm of the same benchmark contains
no memory access at all and so is untouched by the change, and it moved between
3.24 and 6.53 nanoseconds across these runs: about 35%. A single pair proves
nothing here. Five pairs agreeing in direction, and a minimum that moves by more
than the noise, is what the claim rests on.

### What was free of the coupling too

The 6.2 nanoseconds between `wasm_memory:load/3` and `wasm_exec:load_at/5` is
not part of the coupled prize. It is `load_spec/1` and its tuple match, a remote
call to `wasm_num:to_u32/1`, and the offset addition, and **the generator knows
every one of those answers when it emits the call**: the operation is a literal
at the call site, so its width and signedness follow, and the offset is an
immediate.

So the generator consults the table at generation time and emits the address
arithmetic as Core, and the wrapper takes a settled width, kind and address.
`wasm_exec:load_spec/1` is exported for the generator to read rather than copied
into it, so a width can still only be wrong in one place, and masking to the
width replaces `to_u32/1`: the same answer on a value already in range, which an
operand of this subset always is.

Interleaved, minimum of five, on a box at load average 12.9 which inflates every
absolute by about twice:

| | old | new |
| --- | ---: | ---: |
| load | 43.24, 42.28 ns | 39.87, 32.48 ns |
| store | 81.99, 83.81 ns | 74.60, 72.60 ns |

**15% off a load and 11% off a store**, which is about three and four
nanoseconds at the uninflated scale, or roughly 3% of a compiled QuickJS run.

The workload measurement could not resolve that: the same box gave 189, 200,
447, 507 and 573 milliseconds for the same arm within a few minutes. Measuring
what changed rather than what contains it is the answer to a loaded machine, and
the per-operation number is the honest one to quote here.

### What was free

`wasm_memory` inlined `size_pages/1` and `chunk/2` and nothing else, so
`mask/1`, `word/2`, `put_word/3`, `check_bounds/3`, `read/3` and `write/4` were
all calls on the hot path. Inlining them is a one-line change and worth **7% of
a load** (15.3 and 15.5 nanoseconds against 14.1 and 14.4, interleaved), and
about nothing on a store, where the read-modify-write dominates. Both paths get
it, since the interpreter calls the same functions.

## Closing over locals instead of passing them: reverted

Every control frame the generator emits takes all of the function's locals as
arguments, so a branch or a loop back edge copies all of them. A local only
needs to be a *parameter* if the frame's body might `local.set` it; otherwise
the binding is unchanged and Core can close over it, which is the treatment an
operand below the frame's base already gets. Passing only the reassigned ones is
a small, obviously-correct change, and the conformance suite and the
differential cases all pass with it.

On the synthetic loops it is dramatic. The same counted loop with dead locals
added:

| extra locals | compiled, before | compiled, after |
| ---: | ---: | ---: |
| 0 | 3.4 ns | 3.5 ns |
| 48 | 6.7 ns | 4.1 ns |
| 120 | **15.6 ns** | **3.4 ns** |

The scaling with local count disappears completely, and the advantage over the
interpreter at 120 locals goes from 4.5x to 20.6x. A 256-arm dispatch loop with
64 locals goes from 10.2 nanoseconds an iteration to 4.9.

**On QuickJS it is 2.7% slower.** Five interleaved pairs, run 2 and run 3 of
each:

| | ms |
| --- | --- |
| before | 194.8, 193.4, 197.2, 199.0, 200.0, 200.2 |
| after | 202.6, 203.5, 202.2, 204.4, 201.6, 202.1 |

### Why, and why the synthetic lied

What the change really does is move locals from a continuation's *parameters* to
its *free variables*. A `letrec` function with free variables is a closure, and
building one costs an allocation proportional to how many it captures. A frame
entered once amortises that to nothing, which is every one of these synthetic
loops. A frame entered constantly pays it every time, and QuickJS's hot function
nests 257 deep.

The synthetic's win is not even the win it appears to be. Its extra locals are
written before the loop and read after it, so they are genuinely live across it:
a real liveness analysis would pass them too. What made them cheap was becoming
free variables of a closure created once, not becoming unnecessary.

So there is no free lunch in this direction. Parameters cost per branch; free
variables cost per frame entry; which is cheaper depends on the ratio, and on
real compiler output with deep nesting it is parameters.

**This is the fourth change in this project that was obviously better on
`bench/cross/loop.wasm` and worse on QuickJS**, after `frame_at/2` and two
others that cost about 70%. This one costs 2.7%, and it is the first where the
mechanism is understood rather than merely measured. The rule stands: the
synthetic loop is never the last word.

## The lifetime gate, and the defect it found

Before the tier could reasonably be on by default, one gate item was unmet:
atom-slot, code-lifetime and killed-process handling verified under load.
`test/wasm_jit_lifetime_SUITE` is that verification, and writing it found a real
defect on the first run.

### A killed caller pinned its slot for ever

A call lease is taken around every entry into generated code and given back in
an `after`. **An `after` does not run when a process is killed untrappably**, and
`exit(Pid, kill)` is how an embedder stops a runaway invocation on this runtime:
there is no interruption check on a compiled loop, deliberately, because a check
on every back edge costs what compiling the loop bought.

So the lease counter is permanently incremented, and `reusable/1` claimed a slot
with `compare_exchange(counter, 0, ?EXCL)`, which from a non-zero counter fails
for ever. **Sixteen killed callers, one per slot, and nothing could be compiled
again for the life of the node.**

The test that finds it has to pin **every** slot. One pinned slot proves nothing,
because the next module simply takes a different one; the first version of this
case passed with and without a fix for exactly that reason.

### The obvious repair is unsound, and the existing suite said so

Asking `code:soft_purge/1` whether anybody is really inside, and treating it as
the authority when the counter disagrees, looks right and is not.
`wasm_code_slots_SUITE` has a case that takes a call lease without running any
code and asserts the slot cannot then be claimed, and that case fails.

It is describing a real window. `wasm_jit:compiled/3` takes the lease and *then*
calls `Mod:invoke`, and in between the process holds a lease but is not yet in
the code. Reuse there means the caller invokes the new module with the old
module's function index: **the wrong function runs**, and answers rather than
failing.

`soft_purge/1` is worse than merely blind to that window. It purges code already
marked *old*, so with nothing old it answers `true` whoever is running the
current code. It was never evidence that nobody is inside, and a second test
written to assert the converse failed for exactly that reason.

### The fix: check the generation in the callee

Stop trying to exclude reuse. Generated code carries the **slot generation** it
was built for and compares it with the one its caller was promised when it took
its lease, which is atomic with the call in a way no lease can be. A caller that
was overtaken holds an older generation and is answered `stale`, which means
interpret.

The generation and not the module's identity, because an identity may be a
`reference()` and a reference is not a literal. A generation is an integer that
only increases for a slot.

`invoke/5` becomes `invoke/6` and `?ABI` goes to 3. The name and the generation
travel as literals wherever generated code needs them, so `call_out/7` and
`indirect_out/9` cost no lookup: the caller *is* the generated module and knew
both when it was built.

Then the counter stops carrying correctness. It becomes a hint about whether a
slot is busy, a leaked one is harmless, and `take_exclusive/1` repairs a stuck
one so a killed caller costs nothing. **`bench/paths/realbench.erl` measures
198 to 204 ms on QuickJS with the check in, which is where it was without it.**

### What the suite covers

| | |
| --- | --- |
| a compiler killed mid-flight | leaves no slot reserved |
| the instance destroyed while it compiles | harmless |
| a caller killed inside generated code | slot still usable |
| every slot pinned by a leaked lease | still recovers |
| 24 processes compiling at once | all answer identically |
| more modules than slots | the ones that miss interpret, and answer |
| a metered invocation | never reaches generated code |

The last one is the resource-control answer, and it is a refusal rather than a
mechanism. Fuel is charged at every loop back edge, and charging it round a
compiled loop gives back what compiling it bought, so a metered invocation is
interpreted outright. That holds even for an instance whose module is already
compiled and adopted, and it is per invocation: the same instance called without
a limit is compiled again.

**Cancellation is killing the process**, which is what BEAM is for and why
compiled code carries no epoch or deadline check. That is now a tested property
rather than an assumption, and the defect above is what it costs to make it
true.

## The gate on the tier, item by item

| gate | |
| --- | --- |
| stable QuickJS measurement | met: fresh process per run, `matrix.erl` |
| no synchronous compilation pause | met: nothing waits, `wasm_jit:after_call/2` |
| at least 1.5x steady state on QuickJS | met: **8.4x** |
| no plugin regression | met: 687 against 702 microseconds |
| no interpreter regression | met: `loop.wasm` 2.57 ns/iteration |
| bounded compilation memory and BEAM size | met: 223 functions of 1666 |
| forced-compiled conformance green | met |
| lifetime handling under load | met: `wasm_jit_lifetime_SUITE`, and it found a defect that is now fixed |

**Every item is met.** 8.4x on QuickJS, nothing waiting on compilation, no
regression on the plugin or the interpreter, conformance green with the tier
forced, 223 functions compiled of 1666, and a killed caller no longer costs a
slot.

Turning `compile => true` on by default is now a decision about defaults rather
than about readiness, and it is left as one: it changes what an embedder gets
without asking, it spends a core for twenty-odd seconds per module, and the
workloads that gain are the ones running a real language runtime rather than a
plugin. `bench/paths/tiered.erl` is the instrument for deciding it on a workload
of your own.

## Should the tier be on by default? No, and the plugin says why

Every gate item is met, so the question is now about defaults rather than
readiness, and the measurements answer it.

| workload | tier off | tier on | what compiling costs |
| --- | ---: | ---: | ---: |
| QuickJS | ~1800 ms | **~200 ms** | 223 functions, ~22 s of a core |
| Rust plugin | 687 us | 702 us | 150 functions, seconds of a core |

**The tier is 8.4x on a language runtime and nothing on a plugin**, and a default
cannot tell which it has. Turning it on would spend tens of seconds of a core
per module on a guess, and for the plugin shape the guess is wrong: two hundred
calls of three microseconds do not repay it, and the arm is flat.

So `compile => true` stays opt-in. That is not a gate failing; it is the gate
passing and the answer still being no. What an embedder needs instead is the
means to decide, which is `bench/paths/tiered.erl` on their own module: if the
interpreter's dispatch count goes to nearly zero and the module is long-lived,
turn it on.

The default that *would* be defensible is a policy this runtime does not have:
compile when a module has been called enough times to have repaid the cost.
`compile_after` is a count and not a budget, and making it one means measuring
what a compile cost and what a call saves, per module. That is a real design and
it is not this.

## Compiled code, cached: 43.7 seconds to 0.2

Compiling a module is off the calling process and nothing waits for it, so it
was never a latency problem. It was still twenty to forty seconds of a core
every time a node started. On disk it is paid once.

| | wall | |
| --- | ---: | --- |
| cold | **43.7 s** | 149 functions compiled |
| after a restart | **0.2 s** | answered from the cache |

The restart is simulated by throwing the slots away, which is what a fresh node
has: no resident code and no memory of having compiled anything. The artifact is
4.7 MB and survives it.

### What had to change first

An artifact used to bake in the **slot generation**, which increments on every
claim, so a cached one could never be valid. Generated code is built for the
module's **content hash** now, which is what the check wanted to say all along
-- "am I the code for the module you meant" -- and is stable across loads and
across nodes. The generation remains the fallback for a module identified by a
`reference()`, which is every module built from text; those are never cached, so
nothing is lost.

That change caught a bug the moment it was tested. `cerl:abstract/1` on a binary
produces a *constructed* binary, which cannot be a Core pattern, so matching on
one made every module with a content hash fail to compile. Comparing with `=:=`
works for a binary and an integer alike. It had passed until then only because
every earlier test used a text module, whose stamp is an integer.

### Slot affinity

A module's name is part of its BEAM file, so a cached artifact is only usable in
the slot it was compiled for. Slots are handed out by preference now: a module's
home slot is `phash2` of its key, and any free slot will still do. Without it a
cache hit would depend on which slot happened to be free at the time.

Two cases in `wasm_code_slots_SUITE` were asserting the pool is handed out in
order and had to be told which key they meant. That is the affinity working, not
a regression.

### What it does not do

No sharing between nodes, no signature, no compression, and **off unless a
directory is configured**:

```erlang
application:set_env(wasm, code_cache_dir, "/var/cache/my_app/wasm").
```

Reading a `.beam` from disk and loading it is executing whatever is in that
file, so that directory is as trusted as the code in the release. Wasmtime's
cache is opt-in for the same reason.

The key covers everything that would make an artifact wrong: the content hash,
the ABI between generated code and `wasm_exec`, the OTP release, the emulator
flavour, the architecture, the compile quality, the set of functions compiled,
and the slot. Eviction is by total size, least recently used first.

## The compiled tier: 2.6 ns/iteration, and what the safety property cost

The spike is now a tier. `bench/cross/loop.wasm`, one module, instantiated with
and without `#{compile => true}`, minimum of five, same checksum:

| | ns/iteration |
| --- | ---: |
| interpreted | 68.6 |
| compiled | **2.6** |

That is **26x**, and it is the spike's own 2.59 reached through the real path:
`can_compile/2`, the slot transaction, a lease per call, and generated code
loaded into a pooled module name.

### Routing every operation through `wasm_exec` cost 12x

The design said one implementation of every operation, so compiled and
interpreted arithmetic cannot diverge and the conformance suite checks both at
once. Taken literally -- *every* operation a call to `wasm_exec:op2/3` -- that
came out at **30.5 ns/iteration**, better than the interpreter's 68.2 and eleven
times worse than the spike.

So the rule is narrower than "route everything": the **total** operations are
inlined, and everything else keeps the single implementation. Total means it
cannot trap and does not depend on a representation decision -- addition wraps,
division does not. Division, remainder and every conversion still go through
`wasm_exec`, which is where the semantics are actually difficult and where a
second implementation would eventually be wrong.

| | ns/iteration |
| --- | ---: |
| every operation through `wasm_exec` | 30.5 |
| total operations inlined | **2.6** |

The interpreted arm did not move: 68.2 before, 68.6 after.

### Coverage, by the oracle rather than by the analysis

| | before calls | with calls |
| --- | ---: | ---: |
| Rust plugin | 13.3% | **74.0%** |
| QuickJS | 6.1% | **55.1%** |

Nothing at all is refused by a bound on either module, which is what the arity
and nesting measurements predicted. The remainder is `call_indirect`, floats,
SIMD, tables and the GC types, all of which are interpreted.

## The Core Erlang spike: 2.59 ns/iteration

The gate was 10 ns and this clears it by four times. The same loop, the same
checksum at five sizes, compiled from wasm IR to Core Erlang, through
`compile:forms(_, [from_core])` and `code:load_binary/3`:

| runtime | kind | ns/iteration |
| --- | --- | ---: |
| wasmtime | JIT, C | 0.77 |
| node (V8) | JIT, C++ | 1.68 |
| **erlang_wasm, compiled** | **JIT, BEAM** | **2.59** |
| wasm3 | interpreter, C | 4.15 |
| erlang_wasm, interpreted | interpreter, BEAM | 60.54 |

**Compiled BEAM code beats the C interpreter this project has been measured
against all along**, and lands between V8 and wasm3. It is 23x the interpreter
after all of the interpreter work.

868 bytes of BEAM, and `r2` of 0.99999 across five sizes, so it is running the
loop and not being folded away.

### Why it is this fast

Three things, and none of them is code generation:

- **The operand stack does not exist at run time.** It is a compile-time list
  of Core variables and literals. That is what the validator's heights make
  sound and why Phase 1 came first: knowing the stack shape statically is
  exactly what lets the stack be compiled away rather than interpreted.
- **Locals are Core variables, not a tuple.** Core is single-assignment, so a
  `local.set` is a new binding and there is no `setelement` and no record
  update. The bounded cache spent Phase 2 getting locals into arguments; here
  they start there.
- **Every control frame is a Core function taking the locals, and a branch is a
  tail call.** The BEAM already compiles that shape well, which is the whole
  argument for targeting the existing compiler rather than writing a back end.

Wrapping is branch-free: masking to 32 bits, flipping the sign bit and
subtracting it, three BIFs and no test. Values stay signed exactly as the
interpreter holds them, which is why the checksums match rather than merely
looking plausible.

### What it does not do, which is nearly everything

The spike is `bench/paths/corespike.erl` and it lives in `bench/` deliberately.
It loads one literal, pre-interned module name, once, and never unloads or
purges. No user input reaches a generated name. It covers blocks and loops with
no label operands and the i32 arithmetic the loop uses, and raises
`{unsupported, Instr}` on anything else rather than skipping it quietly.

Absent, and each one is a materially different path in the interpreter today:
compiled-to-interpreted and interpreted-to-compiled calls, lazily lowered
functions, direct calls, `call_indirect`, `call_ref`, tail calls, calls into a
foreign instance, host calls, traps, fuel, host re-entry, exceptions, store
mutation and checkpointing, memory, and code-slot reuse.

**So this says the direction is worth a project. It does not say anything here
is landable**, and the lifetime work that would make generated code safe is a
phase of its own that has not started.

### The subset that spike covers is 0.02% of QuickJS

`bench/paths/subset.erl` walks the lowered IR of every function in a module and
sorts each instruction into a category, so that "a compiler supporting these
categories can take these functions" is a count rather than a guess. Run on
QuickJS and on the Rust plugin, by share of instructions:

| compiler supports | qjs funcs | qjs instrs | plugin funcs | plugin instrs |
| --- | ---: | ---: | ---: | ---: |
| i32, control, locals | 0.5% | 0.02% | 4.7% | 0.04% |
| + i64, div/rem | 1.1% | 0.03% | 4.7% | 0.04% |
| + memory | 8.2% | 2.4% | 16.0% | 22.7% |
| + globals, floats | 10.3% | 3.2% | 16.7% | 22.8% |
| + calls | 94.1% | 73.8% | 100% | 100% |

**This kills the incremental plan I had.** The reasoning was: start with leaf
functions of pure integer arithmetic, where none of the hard boundary cases
arise, and fall back to the interpreter everywhere else. That subset is 8 of
QuickJS's 1666 functions and 107 of its 560,000 instructions. It would have
been several hundred lines to reach a feature that never fires.

So the ordering inverts. **Calls are the first thing a back end needs, not the
last**, and memory is the second: memory alone takes the plugin from nothing to
22.7%. Everything in the absent list above that concerns crossing between
compiled and interpreted code has to work before the first function is worth
compiling.

That makes the next measurement obvious and much cheaper than the project it
decides: **what does a call cost in each direction?** Compiled to interpreted,
interpreted to compiled, against interpreted to interpreted. Real compiler
output is call-heavy, so if crossing costs more than the compiled body saves,
the back end loses on exactly the code it exists for, and no amount of code
generation fixes it.

The remaining 5.9% of QuickJS is SIMD. Neither module uses tables, the GC types
or atomics, so those can wait regardless.

Static counts weight every instruction equally and a loop body is not equal, so
read the table as a ceiling on coverage rather than as a share of run time.

### The boundary costs the same as the interpreter's own call

`bench/paths/callcost.erl` prices the crossing the section above says has to
come first. Inside the interpreter a call is a trampoline through `#st.frames`
with no Erlang frame and no state rebuilt; a compiled function cannot use it,
because its continuation is a Core Erlang frame, and has to make a nested
invocation through `wasm_exec:call/5`. Three passes at load average 4.5:

| | ns per call |
| --- | ---: |
| interpreted call, trampolined | 43.5 to 44.7 |
| nested invocation, the floor | 37.4 to 43.4 |

**Level, which was not the expected answer.** The nested path rebuilds a state
and publishes fuel on return, and still comes out even, because it skips the
`call` dispatch and the operand-stack traffic the trampoline pays instead.

That settles the question the coverage table raised. The boundary is about
40 ns; the body it replaces runs about 25x faster, 68 ns against 2.59. A
compiled function breaks even once its interpreted body would have cost more
than the crossing, which is roughly six instructions, and QuickJS functions
average 336. A compiled function calling a compiled one is an ordinary Erlang
call, and at 94% coverage that is most calls.

Not priced, each of which only adds: the caller's own state threaded into the
crossing, the interpreter's side of an interpreted-to-compiled call, and the
try/catch a trap unwinds through.

## The rule the cache turned out to have: consumers are free, entry points are not

Measured three times now, twice by accident:

| change | QuickJS |
| --- | ---: |
| memory and global **consumers** in the cache | 107.3 to 105.6 ms |
| `lg_load` as an **entry point** | 105.6 to **175.7 ms** |
| the locals threading, which made *leaving* dearer | 106.0 to **179.6 ms** |
| entering on `i64_const` | worth 40% on its own |

A **consumer** fires only when the cache is already holding something, so it
can remove a spill and can never add one. An **entry point** costs every time
the next instruction is one the cache does not hold, and in real compiler
output that is most of the time: a load's result usually feeds a call, a
different load, or an instruction the cache never learned.

The cost is far larger than an extra function call should be, and the same
magnitude every time -- around 70%. The likely mechanism is not arithmetic at
all: `run/3` is roughly two hundred clauses and `run1/4` is another region, and
an entry point that spills immediately makes execution bounce between the two
on nearly every instruction. Whatever the cause, the rule is empirical and
holds:

**Add consumers freely. Measure every entry point on `realbench` before
believing it.**

`{i32_load}` and `{global_get}` in `run1/4` and `{i32_store}` in `run2/5` are
consumers and are landed: -1.6% on QuickJS, the loop unchanged. Modest, because
the cache is rarely holding an address when a load arrives -- most loads come
from the fused `lg_load`, which is in `run/3` and must stay there.

## The synthetic loop lied, and a real module said so

`fb22b06` was -45% on `bench/cross/loop.wat` and **+40% on QuickJS running
JavaScript**. Both numbers are real. The loop is fifteen instructions of i32
arithmetic chosen to be easy to reason about; QuickJS is what clang actually
emits, and the cache holds a minority of the instruction set.

`bench/paths/realbench.erl` exists so that never goes unnoticed again. It runs
a compute-bound script through QuickJS, which is this interpreter running a
JavaScript engine, and it is the arm any interpreter change has to clear.

Interleaved, minimum of two, load average 6:

| | QuickJS, 300k JS iterations | loop, ns/iteration |
| --- | ---: | ---: |
| `16ded2c`, no cache | 131.5 ms | 107.5 |
| `73ccf16`, K=2 and lookahead | 106.6 ms | 65.2 |
| `fb22b06`, locals threaded | **179.6 ms** | **58.5** |
| landed here | 106.0 ms | 69.1 |

### What went wrong, and it is not what it looked like

The first suspicion was the guard chain: with i64 in, run1 walked forty-two
atom comparisons before the fallback. Replacing it with one type test and a
jump table on the atom changed nothing measurable. Recorded because it was
wrong and the code kept the jump table anyway, which is the better shape.

The second was the cache *entry* points, and that one is half right. Entering
on `i64_const` was worth 40% on its own in one configuration -- QuickJS is full
of i64 constants followed by loads, stores and calls, none of which the cache
holds, so each one entered and immediately paid an extra call to spill itself
back. That entry point is gone.

The cause in `fb22b06` is the locals threading. It made the family cheap to
*stay in* and more expensive to *leave*: every exit through `runl` or a branch
writes the locals back, an update that did not exist before. The loop stays
inside for fifteen instructions and pays once; QuickJS enters and leaves
constantly and pays every time. **So it is reverted**, and the loop gives back
9 ns for QuickJS getting 74 ms.

### What is landed

The cache with two operand slots, the constant lookahead, i64 through a jump
table, and the loop back edge that allocates nothing. **-19% on QuickJS and
-36% on the loop**, with `call-fac-10` 1213 to 1186 ns.

The locals threading is not wrong, it is mis-sited: locals belong in arguments,
and the Core Erlang spike gets that for free because Core is single-assignment.
Doing it in the interpreter means paying at every boundary, and real code is
mostly boundaries.

## The bounded operand cache

The largest win in this project, and the first that came from a named technique
rather than from a profile: **-45% off the loop**, on the same size ladder both
sides, top size 10,000,000, checksums equal.

| | ns/iteration |
| --- | ---: |
| `16ded2c` | 109.46 |
| bounded cache | **60.01** |

Under the cross-runtime protocol this runtime goes from 115.58 to 60.54 ns and
the gap to wasm3 from **28x to 15x**. Calls got faster too: `call-fac-10` 1249
to 1139 ns.

### What the cost actually was

Not the cons cell, which is two words. **The record update.**
`St#st{stack = [V | S]}` copies a nine-field record, ten words, and every
instruction that touched the stack or a local did one. Counting dispatches had
already said the same thing from the other side: `fc183c1` removed 6.25% of the
dispatches and bought 2.5% of the time, so the time was in what a dispatch
does, not in reaching it.

The top one or two operands, and the locals tuple, now live in arguments.
`run/3` is unchanged and remains the spill area; `runl/4`, `run1/5` and
`run2/6` hold zero, one and two operands with the locals threaded alongside.
While any of them is running, `#st.locals` is stale and the argument is
authoritative; every way out writes it back. Anything not in their clause lists
spills and hands back, which is what made this landable a piece at a time
rather than all at once.

This is wasm3's technique and deliberately not more of it. wasm3 caches one
integer and one float register in its calling convention, not the whole stack;
Erlang caps arity at 255 and real functions exceed that in locals alone, so the
version that passed everything was never available to copy.

### What each piece was worth

| | ns/iteration | against base |
| --- | ---: | ---: |
| `16ded2c` | 99.93 | — |
| K=1 | 87.77 | -12.2% |
| K=2 | 76.08 | -23.9% |
| plus constant lookahead | 65.22 | -34.7% |

(Top size 1,000,000 for those four; the later rows were measured at 10,000,000,
which is why the absolute numbers differ. The comparison within a column is
what matters.)

The plan asked for K=1 and K=2 separately because one number could not say
whether the second slot earned its place. It does, and it is worth as much as
the first. So is the constant lookahead, which is one clause pair: a constant
feeding an operation is *one* operand and not two, so reading the next
instruction keeps both slots and skips a dispatch. Without it a constant was
what forced the cache to shift, and on this loop that was four of the fifteen
instructions.

The last three took it from -34.7% to -45%:

- **The locals threaded as an argument.** Three of the loop's remaining record
  updates were locals writes, and locals lived in the record.
- **The loop back edge inside the cache.** `branch/3` wrote back a stack it
  already held. The frame's saved tail now appears twice in the head, once
  bound and once as the pattern the stack must match, so a parameterless loop
  with fuel off allocates nothing at all on the edge.
- **`if` taken from the slot.** The condition is exactly what is cached, so
  neither the spill nor the pop on the other side happens.

### The i64 regression, which the call arm caught

The first version handled i32 only, and `call-fac-10` went **+10% slower**.
`fac` is i64: every `local.get` and `i64.const` entered the cache, found no
clause, and paid an extra call to spill itself back. A cache that covers half
the type space is worse than no cache for the other half. With i64 in, the same
arm is 8.8% faster than before any of this.

That is the argument for measuring a path the change was not aimed at. The loop
was 39% faster at the moment calls were 10% slower.

**The gate was 40% and this clears it at 45%.** `call_indirect` and
`call-through-host-import` are unchanged. Conformance and all 332 tests pass.

## The instrument, before any of the numbers

Three ways a measurement here went wrong, all now closed:

- **Two sizes subtracted by hand.** Replaced by five sizes and a least-squares
  slope with r2 reported, in `bench/cross/loop_erl.erl`, plus warmup inside the
  measured process and repeated samples with the spread printed next to each
  minimum.
- **The JIT taken on trust.** `jit = erlang:system_info(emu_flavor)` is now a
  failing match at the top of both cross-runtime entry points. An
  interpreter-only build used to produce numbers nothing questioned.
- **A fusion change that could not be told from a no-op.**
  `bench/paths/fusecount.erl` counts which rules fire by walking the lowered
  IR, never inside a timed run.

`bench/cross/xrun.erl` puts all four runtimes through that one implementation,
each with a size ladder calibrated until it spends 400 ms on iterations. That
last part is not a detail: a ladder sized for this interpreter left node fitting
at r2 `0.11`, which is the fit reporting process spawn instead of the loop.

Re-measured that way, at load average 4.5 to 5.3, three runs, minimum of each:

| runtime | kind | ns/iteration |
| --- | --- | ---: |
| wasmtime | JIT | 0.77 |
| node (V8) | JIT | 1.56 |
| wasm3 | interpreter, C | 4.10 |
| erlang_wasm | interpreter, BEAM | 115.58 |

**28x to the like-for-like arm, not 30x**, and the older figures in this
document were taken the old way. Where one of them is quoted below, it is the
number that was recorded at the time and it is not comparable with these.

## What carrying the stack heights costs, and what it uncovered

The validator now returns each body annotated with the operand-stack height at
every instruction, tagged `{validated, Annotated}` on `#func.body`. Execution,
instantiation and cache hits are untouched, which is the part that had to hold.
Compilation of a large module got **faster**, which was not the expectation.

Interleaved passes against `b9dbacf`, minimum of each, load average 5:

| arm | before | after | change |
| --- | ---: | ---: | ---: |
| `call-fac-10` | 1224 ns | 1206 ns | none |
| `instantiate-qjs-lazy` | 3.04 ms | 2.91 ms | none |
| `load-cache-hit` | 17.6 us | 17.5 us | none |
| `compile-plugin-46k` | 1512 us | 1770 us | +17% |
| `compile-qjs-1.8m` | 282 ms | 162 ms | **-42%** |

The module itself is larger, held once and shared by every instance of it:

| fixture | decoded | validated before | validated after |
| --- | ---: | ---: | ---: |
| `plugin.wasm`, 46 KB | 0.6 MB | 0.6 MB | 0.9 MB |
| `qjs.wasm`, 1.8 MB | 22.3 MB | 22.3 MB | 35.4 MB |

### The annotation cost 16 ms of work and 200 ms of collection

A pair per instruction is three words, and QuickJS has 559,987 of them, so the
annotation is 1.7 M words of new live data grown incrementally in the
validating process, which the collector then copies again at every collection
along the way. Validating the same module in a fresh process each time,
minimum of three:

| heap | before | after |
| --- | ---: | ---: |
| default (233 words) | 27.6 ms | 243.8 ms |
| `min_heap_size` set in place | 28.9 ms | 149.0 ms |
| set in place, then collected | 28.9 ms | 141.2 ms |
| two words per input byte, then collected | — | **55.0 ms** |
| 4 M words at spawn | 34.2 ms | 50.5 ms |
| spawn with 4 M and copy the result home | 89.3 ms | 130.3 ms |

`min_heap_size` takes effect at the next collection, so setting it from inside
the call recovers only a third: by then the thrashing has happened. Collecting
immediately after setting it makes the new size real and recovers three
quarters. Validating elsewhere and copying the answer home costs more than it
saves.

`wasm:compile/1` now sizes the heap that way, at two words per input byte, for
modules above 16 KB. **That is why compiling QuickJS is 42% faster than before
any of this**: the collector was doing the same wasted work on the unannotated
module and nothing had made it visible. The annotation did not cause that
inefficiency, it exposed it.

What is left is +17% on a 46 KB module, where the fixed cost of a collection is
a larger share, and +59% on the module's size in memory. Runtime is unchanged,
which is the order these are traded in.

If the memory is judged too high, the alternative worth trying is a flat one:
keep `{validated, ...}` and the idempotence, but hold the body term unchanged,
shared with the decoded module, beside a binary of heights in pre-order. That
is around 1.1 MB rather than 13.1 MB and allocates no term per instruction. It
is *not* the side structure the plan rejected, which was a second nested
instruction tree that could drift from the first; a flat index derives its
positions from the one tree there is.

## The BEAM is not the limit

The same loop, three ways:

| | ns/iteration |
| --- | ---: |
| Erlang doing the arithmetic directly | **2.6** |
| wasm3 (interpreter, C) | 4.3 |
| erlang_wasm | 131 |

The BEAM computes this loop *faster than wasm3 interprets it*. So none of the
gap is the language or the platform. All of it is interpretation overhead, and
that is the good news: it is ours to remove.

Cost per iteration: **65.4 reductions**, about three BEAM function calls for
every WebAssembly instruction, on a body of roughly 21 instructions.

## What each instruction costs

Marginal cost, measured by building the same loop with K copies of a snippet
and with 2K and taking the difference, so loop overhead cancels:

| snippet | ns per instruction |
| --- | ---: |
| `nop` | **1.43** |
| `i32.const` | 2.6 |
| `local.get` | 2.95 |
| `i32.add` | ~3.3 |
| `f64.add` | 7.9 |
| `local.set` | **~9.25** |
| `i64.add` | ~12 |
| `i32.load` | ~21 |
| `call` (empty function) | 18.1 |
| `i32.ge_u` | **~30** |

`nop` is the floor of the current design: match the list head, tail call, touch
nothing. 1.43 ns times 21 instructions is 30 ns per iteration before any work
happens at all.

## Three things stand out

### 1. Comparisons convert an atom to a string, per comparison

`wasm_exec:int_relop/4` is:

```erlang
int_relop(Op, A, B, W) ->
    case atom_to_list(Op) of
        [_, _, _, _ | "eq"] -> b(A =:= B);
        ...
        [_, _, _, _ | "ge_u"] -> b(u(A, W) >= u(B, W))
    end.
```

Every integer comparison allocates a list from the atom's text and then walks
up to ten string patterns. Measured against the same answers matched on the
atom directly:

| | as written | direct clauses |
| --- | ---: | ---: |
| `i32.ge_u` | 25.3 ns | **5.1 ns** |
| `i32.eq` | 17.1 ns | **2.1 ns** |

Five to eight times, on instructions that appear in every loop bound and every
branch. `int_unop/3` (clz, ctz, popcnt) has the same shape, and so do
`wasm_simd:extend_shape/1` and `extmul_shape/1`.

This is a defect rather than a design trade-off, it is confined to three
functions, and nothing else has to change for it.

### 2. `local.set` copies the locals tuple

At ~9.25 ns it is the third most expensive thing in the table and by far the
most common of the expensive ones. `setelement/3` copies the whole locals
tuple on every set, so the cost grows with the number of locals in the
function, and real compiler output has tens of them.

### 3. Dispatch count, not dispatch cost, is the ceiling

Fusion already exists and already pays. On this loop:

```
fuse => false   157.1 ns/iter
fuse => true    125.3 ns/iter      -20%
```

That is with five superinstructions, none of which fires often here. The set
stops at the producing end (`local.get, i32.const, i32.add`) and never fuses
the consuming end, so `i32.add, local.set` and
`local.get, local.get, i32.add, local.set` stay four dispatches, four record
updates and three cons cells.

## Done: the comparison defect

Fixed. `int_relop/4` and `int_unop/3` match on the opcode atom now, one clause
each, and the compiler turns that into a jump table.

Measured on the cross-runtime loop, three interleaved passes, minimum of each,
with both sides returning the same checksum:

| | ns per iteration |
| --- | ---: |
| before | 148.6 |
| after | **124.8** |

**-16% for a change that touches two functions.** `call-fac-10` moved with it,
1489 to 1249 ns. The gap to wasm3 goes from 34.6x to 29.0x, which is the honest
way to say it: this was free money and there is not much more of it lying
around.

The same defect is still in `wasm_simd:extend_shape/1` and `extmul_shape/1`.
Those are SIMD shape decisions rather than per-instruction dispatch, so they
are worth less, but they are the same three lines.

## Done, and now settled: extending fusion

Four rules added, chosen from 45,810 instructions of real Rust and clang
output rather than from the benchmark loop: `local.get local.get i32.store`
(667 occurrences), `local.get i32.load local.tee` (542), and
`local.get i32.const i32.add` followed by `local.set` (304) or `local.tee`
(253).

Rebuilding that table first was worth it. The candidates guessed from the loop
were `{i32_add, local_set}` and `{lg_lg, i32_add}`, and neither appears in the
top adjacencies of real output at all. What the table showed is that the
valuable extensions are not new pairs but the *consumers* of the rules already
there, which the greedy left-to-right match leaves stranded: a new pair mostly
steals instructions an existing rule already fuses, so a pair's own frequency
says little.

It first measured -1.3% against a threshold of 20%, and what was *not*
established was why: whether the rules fired on the loop at all. The probe
written to check that was wrong and the question was left open.

**It is now answered, by `bench/paths/fusecount.erl`.** That walks the lowered
IR of an instance built with `fuse => true` against one built with
`fuse => false`, so nothing is counted inside a timed run. On the loop, one of
the four fires: `lg_const_add_set` takes the `lg_const_add`, `local.set` pair
the older rules left stranded. On real modules all nine fire, and fusion
removes 22.1% of the dispatches in QuickJS and 24.1% in the Rust plugin.

Re-measured against `54761de` under the Phase 0 protocol, three interleaved
passes, minimum of each:

| | dispatches per loop iteration | ns/iteration |
| --- | ---: | ---: |
| `54761de` | 16 | 111.6 |
| `fc183c1` | 15 | 108.8 |

**So it is a small real win, not a nothing: 6.25% fewer dispatches for 2.5% of
the time.** It stays. The threshold it misses was the right threshold and the
change is kept on the strength of the real-module counts, which is a different
argument from the one the threshold was testing.

The number that matters for what comes next is the ratio. A dispatch removed is
worth about a third of its share of the time, so the remaining two thirds are
in the operand traffic around the dispatch and not in the dispatch itself.
**Peephole fusion cannot reach the interpreter's cost**; every remaining rule
buys the same discounted third. That is the measured case for a bounded
top-of-stack cache, and the measured case against another round of rules.

Correctness is not in question: 324 tests and the conformance suite pass.

## What to do, in order

**~~First, the comparison defect.~~** Done, above. The two `wasm_simd` shape
functions still have it.

**Then, extend fusion through the consuming end.** Add
`{i32_add, local_set}`, `{lg_lg, i32_add}` and the
`local.get local.get <binop> local.set` triple. This loop's 21 instructions
would collapse to roughly 8. Each removed dispatch takes a record update and a
cons cell with it, so the saving is well above the 1.43 ns floor per
instruction. The frequency table in `wasm_instance` was built from real
compiler output and should be rebuilt the same way before choosing the set.

**Then, look again at `i32.load` (21 ns) and `call` (18 ns).** Both are common
in real modules and both are far above the neighbours in the table. Neither has
been investigated yet; they may hold something as simple as the comparison
defect.

**Only then, the structural change.** Stop threading `#st{}` through every
clause and pass the hot fields (stack, locals) as arguments to `run/N`, where
the BEAM keeps them in registers instead of rebuilding a nine-field record per
instruction. This touches most of `wasm_exec`, and the measurements suggest it
is worth 1 to 1.5 ns per instruction rather than the large multiple one might
assume, because allocation on the BEAM is a pointer bump.

## What is honestly reachable

Dispatch alone is 1.43 ns and the body is 21 instructions. Fusion to ~8
instructions at ~3 ns each puts the iteration near 25 ns, which would be **5x
faster than today and about 6x slower than wasm3**. Parity with a C interpreter
is not reachable this way, and would need either a NIF for the dispatch loop,
which the project rejects for good measured reasons, or compilation to BEAM
bytecode, which is a different project.

The comparison defect and the fusion work are worth doing on their own terms.
The rest is a decision about how much of the runtime's shape to spend on it.

## The inline memory path had never run, and what was left underneath it

Measured against wasmtime 47.0.2 and wasm3 on the same box, same bytes, same
checksums, with startup subtracted by timing two values of `n`.

The compiled tier is not uniformly behind. Arithmetic is 3.33 ns an iteration
and a call is 6.3 ns, both **faster than wasm3** (4.8 and 9.2) and 4.6x and 7x
Cranelift. One `i32.store` and one `i32.load` per iteration was 125.9 ns
against wasm3's 4.3. The memory path was the whole gap.

**The fast path was guarded on something no real module satisfies.**
`wasm_core:ordinary/4` required `pages_ref` and `chunks_ref` to be `undefined`,
which is a *private* memory. `wasm_validate:shared_mems/1` publishes a memory
that is imported **or exported**, and every toolchain exports its memory so the
host can read strings out of it. Both fixtures in this repository are
published, so neither had ever taken the path. Call-count tracing: two million
iterations, two million calls to `wasm_exec:load_at/5`.

Dropping the two tests is safe for the reason the slow path already relies on.
`wasm_memory:chunk/2` prefers the handle's own chunk tuple and consults the
published cell only beyond it, because growth appends chunks and never moves
one. In bounds against this handle's own `pages` means covered by this handle's
own `chunks`, whoever grew it since; past that, the bounds test fails and the
helper reads the published count or traps. Staleness is always conservative.

The guard also composed its tests with `erlang:and/2`, which is strict, so all
four ran after the first had failed.

| | ns per store and load |
| --- | ---: |
| before | 125.9 |
| guard fixed, short-circuited | 57.5 |
| aligned splice folded | 48.5 |

Clean numbers without the tracing overhead: 29.0 ns, against wasm3's 3.8. From
about 30x wasm3 on this path to about 7.6x.

### Two that were not worth doing, and why

**Hoisting the memory handle: 1.15 ns.** `PERF.md` had this as the open item
and the estimate was tens of nanoseconds. Hand-written Erlang doing the same
accesses with the handle, `shift` and the byte limit bound once outside the
loop ran at 33.04 ns against 34.19 refetching all of them per access. BeamAsm
compiles `element/2` on a known-size tuple to about one instruction; five of
them are not 30 ns. **Do not do this**: it is an invasive dataflow change to
the generator for three percent.

**One `atomics` slot per i32 is not available.** A 32-bit store into a 64-bit
word is read-modify-write, and the floor for a store and a load is 22.7 ns
against 10.35 for one slot per 32-bit word. It costs 2x the footprint, which
would be arguable, but it is blocked outright: `wasm_memory:update_word/4`
CAS-loops on a whole 64-bit `atomics` element, and that is what makes
`i64.atomic.rmw` atomic. Split across two slots it could not be. The threads
proposal passes 297 assertions today and this would break them.

What the aligned splice recovered instead is 6.3 of that 16 ns at no cost: for
an aligned access `Bit` is 0 or 32, so the keep-mask and the shift are literals
the compiler folds rather than `bsl`, `bnot`, `bsl` at run time.

### What is left on the memory path

A store is 17.8 ns of which 10 is two `atomics` operations, and a load is 6.7
of which 5 is one. The representation is most of what remains, and changing it
is the item above.

## Instantiation and the call boundary, which nobody had measured

With the memory path fixed, the remaining distance to wasmtime turned out not
to be in steady-state execution at all. Instantiation was 317 us for a 46 KB
plugin and 2.0 ms for QuickJS against wasmtime's single-digit microseconds, and
a host call 373 ns against 10 to 20. For the plugin-per-request shape
`docs/worker.md` describes, those two are the whole cost.

Decode and validate, by contrast, is fine: 125 ms for QuickJS's 1.84 MB, which
is roughly what Cranelift takes to compile the same module to machine code.

### A module's functions were built once per instance

`compile_fn/4` reads a `#func{}`, the validation context and an index, and all
three belong to the module: the index counts *declared* function imports, not
the imports an embedder supplied. So nothing in the resulting `#fn{}` differs
between two instances, and instantiation was lowering every body again. eprof
put `ir/2`, `ir_instr/2`, `fuse/1` and `unann/1` at about 85% of it.

One entry compared with `=:=` against the last module seen, which is the cache
`wasm_validate:cached_context/1` already keeps in the same call path and whose
comment records the same lesson. **317 us to 75.**

The second of the two tests it came with matters more than the first. Without a
case that instantiates two *different* modules in one process and calls both,
the cache key can be deleted entirely and every other test in the tree passes.

### The compiled entry was rebuilt on every call

| | ns of a 373 ns call |
| --- | ---: |
| `lease_call/2` + `release_call/1` | 108.4 |
| `wasm_instance:mut/1`, a cache *hit* | 28.5 |
| `wasm_jit:entry/3`, allocating a closure | 24.8 |
| `open_budget` + `close_budget` | 17.9 |
| `export_kind` | 14.2 |

`compiled/3` walked the slot list, built the slot key, resolved the lease
counter and allocated a closure per call, all of it fixed while an instance
keeps its slot. Cached under a bare reference on `#inst{}`, invalidated by one
`atomics:get` on the slot.

The lease also drops its `ets:lookup` when the stamp is a content hash. The row
check is for a caller overtaken by a slot reuse, and generated code already
refuses a stamp that is not its own, so another module's code cannot be entered
by mistake. A `reference()` identity has no stamp but the generation and keeps
`lease_call/2`. **373 ns to 304.**

### Bulk memory resolved the chunk per word

`copy_fwd/4` and `fill_loop/5` called `word/2` and `put_word/3` for every eight
bytes, each recomputing the chunk, the shift and the index. The chunk changes
only when a run crosses one. **A 4 KB `memory.copy`: 12.5 us to 5.1**, which is
the floor two `atomics` operations per word puts underneath it, against wasm3's
100 ns for a `memcpy`.

### Lazy chunk allocation: not done, and why

Two `atomics:new(131072)` at 35.4 us each is 68 us of the plugin's 317, and it
is proportional to *declared* rather than used memory, so allocating a chunk on
first touch looks obvious.

A memory handle is an immutable record inside `#mut{}`, so allocating one means
publishing a new handle, and `wasm_exec:store_at/6` answers `ok`. Stores never
touch `#mut{}` on purpose: that is what makes `Mut1 =:= Mut` in
`wasm:invoke_at/6` a pointer comparison, and skipping that write-back is
already measured at 177 ns of a 386 ns call.

So the options are a mutable side channel for the chunk tuple, which is the ETS
cell at 37 ns a read, or threading a new `#mut{}` out of every store, which
gives back more than the 68 us buys. Either way every load and store also pays
a comparison against the unallocated marker. An instance serves many calls;
paying per access to save once at instantiation is the wrong direction.

### Where it stands

| | ours | wasm3 | wasmtime |
| --- | ---: | ---: | ---: |
| arithmetic, per iteration | 3.33 ns | 4.8 | 0.73 |
| a call | 6.3 ns | 9.2 | 0.85 |
| a store and a load | 29.5 ns | 3.8 | 0.22 |
| 4 KB `memory.copy` | 5.1 us | 0.1 | 0.45 |
| instantiate and destroy | 79 us | | single-digit |
| a host call | 304 ns | | 10 to 20 |

Arithmetic and calls are faster than wasm3 and will not move much: 4.6x and 7x
Cranelift is about what generating BEAM rather than machine code costs. What is
left is the `atomics` representation, and `ATTEMPTS.md` records why the two
ways out of it are closed.

## Head to head with erlang-wasmtime

Measured around 0.1.0. For the same comparison on 0.9.x see "Head to head
with erlang-wasmtime, again, on 0.9.x" below.

The comparisons above put `wasmtime` numbers next to ours, but they came from
the `wasmtime` CLI. This section runs the *Erlang binding*,
`~/Projects/erlang-wasmtime` (Wasmtime 48 through a NIF), on the same box, in
the same beam, over the same `.wasm` bytes. Harness: `vs.erl` and `vsq2.erl` in
the session scratchpad. Load average about 5, minimum of three passes.

Both arms compile eagerly: theirs is Cranelift, ours is `compile_whole` with
`compile_sync`, so neither is being timed while a compiler runs beside it.

### Steady state, where our tier covers the code

| | erlang_wasm | erlang-wasmtime | ratio |
| --- | ---: | ---: | ---: |
| arithmetic, per iteration | 3.38 ns | 1.01 ns | 3.3x |
| store and load, per iteration | 29.5 ns | 0.51 ns | 58x |
| `fib(30)`, whole call | 25.4 ms | 4.3 ms | 5.9x |
| 4 KB `memory.copy` | 5074 ns | 53 ns | 95x |

Arithmetic at 3.3x is the honest cost of emitting BEAM instead of machine code,
and it is the number that will not move much. The other three are all the
`atomics` memory representation, which is what `ATTEMPTS.md` records two closed
exits from. Note that Cranelift can forward the store to the load in the `mem`
loop, so 0.51 ns is not a claim that a wasm store costs half a nanosecond.

### The boundary, where we win

| | erlang_wasm | erlang-wasmtime |
| --- | ---: | ---: |
| Erlang to guest, one exported call | 483 ns | 5814 ns |
| compile and instantiate a 46 KB plugin | 3630 us | 4336 us |

**A call from Erlang into the guest is 12x cheaper here**, and the reason is
architectural rather than a slow path chosen by the harness. `wasmtime.erl`'s
`do_call/4` has no synchronous variant: every call is `enqueued` and the result
comes back as a message, because their `docs/design.md` gives each instance one
OS thread that owns the store. That buys them preemption, fuel and a timeout;
it costs a thread handoff per call. We run the guest on the calling process, so
a call is a BEAM call.

Compile plus instantiate is a tie for a small module. Their compile is
Cranelift codegen; ours is parsing, validation and Core Erlang generation for
all 150 functions.

### QuickJS, where the tier does not cover the code

Our own `test/fixtures/lang/qjs.wasm` cannot run on Wasmtime at all: it is a
WasmEdge build whose `sock_accept` takes three parameters where WASI preview 1
takes two, and Wasmtime binds its own before an import map is consulted. The
cross-runtime run therefore uses a plain wasi-sdk QuickJS, same script, same
preopened directory, one run per fresh OS process:

| qjs-wasi.wasm, 30k JS iterations | erlang_wasm | erlang-wasmtime |
| --- | ---: | ---: |
| module compile | 143 ms | 87 ms |
| instantiate, run, destroy | 16,900 ms | 1.9 ms |

That is four orders of magnitude, and none of it is the compiled tier. It is
the interpreter: generating this build's compilable functions takes six
minutes, and a 17-second run never waits for it.

### QuickJS again, once it is compiled

The number above answers "what does it cost to run a module you just handed
me". The other question is what the code costs once it exists, and for that the
tier has to be allowed to finish. Instance 1 takes `compile_whole` with
`compile_sync` and pays whole-module generation; instances 2 and after adopt
the code already in the slot, so their runs are execution and nothing else.

| qjs-wasi.wasm, 30k JS iterations | erlang_wasm | erlang-wasmtime | ratio |
| --- | ---: | ---: | ---: |
| instantiate | 0.63 ms | 0.15 ms | 4.2x |
| `_start`, the whole JS run | 109 ms | 0.99 ms | 110x |

**The tier is worth 155x on this workload**: the same call is 16,900 ms
interpreted and 109 ms compiled. What is left against Cranelift is 110x, which
is a long way from the 3.3x the arithmetic loop shows, and the difference is
what QuickJS does that the loop does not: `atomics` memory on every bytecode
dispatch, and f64 boxing, because JavaScript numbers are f64 and QuickJS's
interpreter converts on every operation.

Whole-module generation for this build cost **378 seconds**. That is the number
that decides whether the tier is reachable at all for a module this size, and
it is a compilation-throughput problem rather than an instruction-selection
one.

**The gap is not one number.** Where the tier compiles the code we are within
one order of magnitude of Cranelift on arithmetic and ahead of it at the Erlang
boundary. On a bytecode interpreter compiled to wasm it is two orders. Where
the tier cannot finish in time, there is no tier.

## Head to head with erlang-wasmtime, again, on 0.9.x

The section above was measured around 0.1.0. Since then compiled code got a
new memory path (0.9.0 shares a restored snapshot's pages, 0.9.2 moves the
slow part of each access into a helper), so its numbers no longer describe
`main`. This is the same comparison on `main` at `4a3ddf3`, 2026-10-24, with a
harness that is now in the repository.

**What was run.** `bench/cross/vs/` (`vs.erl`, `run.sh`, `summary.escript`).
Each run measures one runtime in a fresh VM at `+S 10:10`; five rounds, the
order swapped every round; a run starts below a one-minute load of 8 and is
redone if it ends at 8 or more (none was). The other side is
`~/Projects/erlang-wasmtime` at `c3402c2`, Wasmtime 48.0.1 through its NIF.
Both runtimes get the same module bytes, and every workload returned the same
checksum on both, in every round. The figure is the median of the five
rounds.

erlang_wasm compiles every function on the first call (`compile_whole`,
`compile_sync`, `compile_after => 1`), so it is measured compiled, as
Wasmtime is. Without `compile_after => 1` a module waits for 32 calls before
it compiles, and a benchmark of a few long calls measures the interpreter:
the first version of this harness did exactly that and read 70 ns an
iteration for arithmetic.

| | erlang_wasm | erlang-wasmtime | ratio | at 0.1.0 |
| --- | ---: | ---: | ---: | ---: |
| arithmetic, per iteration | 3.18 ns | 0.98 ns | 3.2x | 3.3x |
| one store and one load, per iteration | 20.4 ns | 0.51 ns | 40x | 58x |
| 4 KiB `memory.copy` | 5,127 ns | 40 ns | 128x | 95x |
| `fib(30)` | 18.1 ms | 4.1 ms | 4.4x | 5.9x |
| one call from Erlang into the guest | 375 ns | 5,027 ns | **0.075x** | 0.083x |
| compile and instantiate the 46 KB plugin | 4,024 us | 5,258 us | **0.77x** | 0.84x |
| QuickJS, compile the module | 85 ms | 68 ms | 1.3x | 1.6x |
| QuickJS, instantiate | 0.50 ms | 0.11 ms | 4.6x | 4.2x |
| QuickJS, `_start`, compiled | 117 ms | 1.13 ms | 104x | 110x |

The QuickJS build is `qjs-wasi.wasm` (1,566,956 bytes, sha256 starting
`d2939e98c808e8b9`), the plain wasi-sdk build the earlier section used,
running `bench/cross/vs/bench.js`: 30,000 iterations, printing `59999` on
both runtimes. The script of the earlier run was not kept, so its QuickJS
times are not directly comparable; the ratios are.

On our side, the same script runs interpreted in 2,151 ms. The first compiled
instance compiles the whole module before it runs: 325.6 s. Every instance
after it reuses that code, which is the 117 ms row.

**Our own numbers, then and now.** The ratios above compare with a Wasmtime
that also changed, so read them with this beside them:

| our side | at 0.1.0 | now | change |
| --- | ---: | ---: | ---: |
| arithmetic, per iteration | 3.38 ns | 3.18 ns | 6% faster |
| one store and one load | 29.5 ns | 20.4 ns | 31% faster |
| `fib(30)` | 25.4 ms | 18.1 ms | 29% faster |
| one call from Erlang | 483 ns | 375 ns | 22% faster |
| QuickJS, compile the module | 143 ms | 85 ms | 41% faster |
| QuickJS, instantiate | 0.63 ms | 0.50 ms | 21% faster |
| 4 KiB `memory.copy` | 5,074 ns | 5,127 ns | the same |
| compile and instantiate the plugin | 3,630 us | 4,024 us | see below |

The plugin row is not a slowdown of the runtime. Measured on its own, each
phase timed separately, five rounds below load 8, 0.1.0 and `main` are the
same: compile 2.95 ms against 2.98, instantiate 0.67 ms against 0.71 (paired
by round, 0.985x and 1.00x); destroy grew from 7 us to 18 us. The 3,630 us
came from the earlier harness, which kept the minimum of three passes in a VM
that also had Wasmtime loaded; this one keeps the median of five, one runtime
per fresh VM.

The copy's ratio grew from 95x to 128x only because Wasmtime's copy went from
53 ns to 40 ns. The QuickJS run is not in this table: the earlier script was
not kept, so its time is not comparable.

**What it says.**

- **Running pure computation costs about 3 to 4 times Wasmtime**: 3.2x for
  arithmetic, 4.4x for `fib(30)`. That is roughly the cost of generating BEAM
  code instead of machine code, and it has not moved since 0.1.0.
- **Memory is the large gap, and it is smaller than it was.** A store and a
  load went from 29.5 ns to 20.4 ns, so from 58x to 40x, even though a
  memory access now also checks the page table of a restored snapshot. The
  4 KiB copy did not change on our side (5.1 us); the ratio grew because
  Wasmtime's own copy is faster than in the earlier run.
- **Calling into the guest from Erlang is 13 times cheaper here**, and
  compiling and instantiating a small plugin is about a quarter cheaper. The
  guest runs in the calling Erlang process; the binding sends every call to
  the instance's own OS thread and back.
- **A language interpreter compiled to WebAssembly is still about 100 times
  slower**, because it touches memory on almost every step. The compiled
  tier is worth 18x on it (2,151 ms interpreted against 117 ms), but its
  whole-module compile took 5.4 minutes.

Raw results: `test/audit/raw/vs-wasmtime/`, one `.terms` file per runtime
and round, and the load log.

## The comparison harness, run against itself

`bench/cross/vs/` compares a change (the candidate tree) with a fixed
baseline commit, with plain Erlang (`bench/paths/gapref.erl`) and
erlang-wasmtime beside them. Before trusting it for a change, it was run with
the candidate equal to the baseline: `main` at `e5b05f4` against the working
tree on top of it, which changes only benchmark files. Five rounds, one fresh
VM per arm, the order rotating, every run below load 8 (one redone once),
2026-11-06.

Every check passed: every run present, checksums equal everywhere, every
compiled run entered generated code, one build per tree, the same QuickJS hot
set (324 functions) on both trees. Each check was also shown to fail on a
deliberately broken input before this run.

Same runtime on both sides, so each ratio is the noise of its row:

| row | baseline | candidate | paired candidate / baseline |
| --- | ---: | ---: | ---: |
| loop, ns an iteration | 3.497 | 3.551 | 1.032 |
| one store and one load, ns | 20.80 | 20.24 | 0.974 |
| 4 KiB `memory.copy`, ns | 5,258 | 5,057 | 0.943 |
| `fib(30)`, ms | 17.50 | 17.74 | 1.016 |
| a call from Erlang, ns | 592 | 582 | 0.980 |
| plugin compile and instantiate, us | 3,837 | 3,676 | 0.940 |
| QuickJS module compile, ms | 88.9 | 84.9 | 0.950 |
| QuickJS instantiate, ms | 0.445 | 0.441 | 0.996 |
| QuickJS `_start`, compiled, ms | 117.5 | 117.9 | 0.998 |
| cold compile of the hot set, ms | 123,121 | 127,175 | 1.016 |
| its generated code, bytes | 12,926,070 | 12,926,070 | 1.000 |
| CPython compiled request, median of each VM's p50, ms | 10.603 | 10.578 | 0.998 |

The rows the call-protocol gates read (`fib(30)`, QuickJS `_start`, the
CPython request and the cold compile) move by 2% or less, under their 1.03x
and 1.05x gates. The copy, the plugin and the QuickJS module compile move by
up to 6%, so a change there under that size is not a result.

For reference in the same run: plain Erlang computes `fib(30)` with the same
32-bit wrapping in 2.47 ms (3.70 ms without wrapping), Wasmtime in 4.17 ms.

The cold compile takes about two minutes for 324 functions at load 4 to 7,
where `docs/compiled-tier.md` says about 23 seconds for QuickJS's 223-function
hot set. The hot set and the measurement differ (this one includes
generation, `compile:forms/2` and writing the cache file); the difference is
not yet explained.

Raw results: `test/audit/raw/vs-harness-self/`, with each tree's manifest and
the summaries.


## Compiled calls as cheap as plain Erlang

Against plain Erlang with the same 32-bit semantics, compiled `fib(30)` took
3.8 times as long (8.57 against 2.25 ms), although a local Erlang call costs
about what a Wasmtime call does. The gap was in what the generator emitted.
This section records how it was closed, in the order it was done, with
`bench/cross/vs/` against `main` at `e5b05f4`: five rounds, a fresh VM per
arm, the order rotating, every run started below load 8 and every overloaded
round set aside and run again. The gates were fixed before the first
measurement and never moved.

| gate | threshold |
| --- | --- |
| `fib(30)` against `main` | at least 2.5x faster |
| `fib(30)` against plain Erlang (`gapref:fib32/1`) | within 2.5x |
| `loop` (from Step 2) | no slower than the Step 1 tree, 3.525 ns |
| `perinstr` `call` row | lower than `main` |
| QuickJS, `realbench qjs on`, five pairs, both orders | at most 1.03x |
| CPython request, median over five VMs of each VM's p50 | at most 1.03x |
| cold compile of QuickJS's hot set, time and code size | at most 1.05x |

**Step 1, the call protocol.** Three calling conventions inside a unit
(`pure`, `calls_only`, `stateful`), the depth checked inline instead of by a
remote call, one result returned bare.

| `fib(30)`, ms | `main` | Step 1 | plain Erlang |
| --- | ---: | ---: | ---: |
| first run | 17.52 | 8.57 (2.04x) | 2.25 (3.80x) |

Both `fib` gates failed; every other gate passed. Hand-written copies of the
generated shape, timed in one VM, explained the gap: the hand copy's caller
passed constants, so the compiler knew the types of the depth and the limit,
and the generated code did not. With opaque arguments the hand copy was no
faster than the real thing. Two changes followed: a frame that ends its body
branches to its exit instead of calling a continuation, and `invoke/6`
guards the depth and the limit as integers so the type pass carries them.

**Step 1c, a cheaper depth.** The depth became one "frames left" argument,
and only a call that can recurse checks it (see `docs/design-notes.md`, "How
a compiled function calls another"). Against the Step 1 tree, `fib(30)`, ten
pairs, both orders: paired median **0.88**, 8.00 to 6.79 ms
(`step1c-ab.txt`).

| | `main` | Step 1 + 1c | plain Erlang |
| --- | ---: | ---: | ---: |
| `fib(30)`, ms | 18.56 | 6.59 (2.82x faster) | 2.38 (**2.77x**) |
| `loop`, ns/iter | 3.643 | 3.525 | 1.726 |

The Erlang gate still failed, everything else passed. What remained was the
i32 representation: two comparisons and a branch to wrap each sum, where
plain Erlang uses one `band`.

**Step 2, i32 held unsigned.** See `docs/design-notes.md`, "How compiled code
holds an i32". The first run passed every gate but code size:

| | `main` | Step 2, first | limit |
| --- | ---: | ---: | ---: |
| `fib(30)` against plain Erlang | | 1.88x | 2.5x |
| code size | 12,926,070 | 13,932,514 (**1.078x**) | 1.05x |

Counting constructs in the Core generated for 400 QuickJS functions found
the cause: 27,517 conversions from unsigned to signed, 13,698 of them masked
straight back to unsigned by a memory address. Addresses now take the
unsigned value as it is, and an i32 store writes either form unconverted
(every store masks to its width). The same count after the fix: 3,187
conversions, none masked back, and 16% less Core.

**Final run, 2026-11-09:**

| | `main` | candidate | plain Erlang | Wasmtime | gate |
| --- | ---: | ---: | ---: | ---: | --- |
| `fib(30)`, ms | 17.734 | **3.795** | 2.379 | 3.920 | 4.67x faster, 1.60x Erlang: pass |
| `loop`, ns/iter | 3.289 | **1.415** | 1.539 | 0.893 | pass |
| `perinstr` `call`, ns | 3.56 to 3.79 | 0.68 to 0.73 | | | pass |
| QuickJS `realbench`, paired median | | 0.996 | | | pass |
| CPython request p50, ms | 9.228 | 8.362 (0.906x) | | | pass |
| cold compile, ms | 115,090 | 101,970 (0.89x) | | | pass |
| code, bytes | 12,926,070 | 12,151,690 (0.94x) | | | pass |

Every harness check passed: every run present, checksums equal, compiled
code entered in every timed call, one build per tree, the same hot set.
`fib(30)` is now level with Wasmtime and the arithmetic loop is a little
faster than plain Erlang. QuickJS `_start` and the memory rows did not move:
their time is in memory access through `atomics`, which this work did not
touch.

Raw results: `test/audit/raw/call-protocol/`, one directory per gate run
(`cp-gates2` Step 1, `cp-gates4` Step 1c, `cp-gates5` Step 2 first,
`cp-gates6` final), with the candidate tree's manifest, the load log, and the
request, `perinstr` and `realbench` outputs.

## Typed frames, unsigned loads, inline f64, local table calls

Four gaps the previous section left: block, loop and `if` values travelled
signed; i32 loads were folded to signed and masked back; f64 arithmetic
called `wasm_exec`; a `call_indirect` to a function of the same unit went
back through `invoke/6`. Three harness rows were added first, so both trees
run them: `fibi30` (`fib(30)` through a table), `f64` (a multiply, add and
compare per iteration) and `blocks` (an i32 load and a block result per
iteration); the first two have a plain Erlang reference in
`bench/paths/gapref.erl`.

Each step against the one before it, on its own kernel, a fresh VM per run,
ten pairs, both orders, the paired median of candidate over reference:

| step | kernel | paired ratio |
| --- | --- | ---: |
| frames hold i32 unsigned | `blocks` | 0.978 (10 of 10 pairs) |
| unsigned i32 loads | `blocks` / `mem` | 0.979 / **0.893** |
| inline f64 | `f64` | **0.448** (46.8 to 21.0 ms) |
| `call_indirect` through a local dispatcher | `fibi` | 0.798 (204 to 163 ms) |

The dispatcher left `fibi` at 163 ms: the target lookup was 55.4 ns a call
(the table read twice through `atomics` and the process dictionary, an
`array` walk, the type check). A table nothing can change after
instantiation is now resolved when compiling, from a literal; other tables
are read once a call and check the exact type first. The check for writes
first ran at validation and charged every module loaded 3.5 ms on QuickJS
(context 0.11 to 3.59 ms); it now runs when the compiler compiles.

**Gate runs against PR #85's head, `ced03e1`, 2026-11-10.** Three runs;
the last:

| | `ced03e1` | candidate | plain Erlang | Wasmtime | gate |
| --- | ---: | ---: | ---: | ---: | --- |
| `fib(30)` through a table, ms | 210.998 | **7.790** | 5.367 | 4.883 | within 2.5x of Erlang: 1.45x, pass |
| `f64` loop, ns/iter | 22.813 | **10.304** | 5.102 | 1.432 | within 2.5x of Erlang: 2.02x, pass |
| block result + load, ns/iter | 39.951 | 39.347 | | | no slower: pass |
| store+load, ns/iter | 20.313 | 18.222 | | | no slower: pass |
| QuickJS `_start`, ms | 113.202 | 99.301 | | | |
| QuickJS `realbench`, paired median | | 1.014 | | | at most 1.03: pass |
| CPython request p50, ms | 9.793 | 9.029 (0.922x) | | | pass |
| cold compile / code size | | 0.99x / 0.98x | | | pass |
| QuickJS module compile, ms | 86.495 | 94.110 (1.09x, paired 1.018) | | | at most 1.03x: **fail** |

Every harness check passed in all three runs. The other rows were within the
spread the harness showed against itself: plain `fib(30)` read 1.06x, 1.22x
and 0.89x on byte-identical generated code (4,215 bytes on both trees).

**The QuickJS module compile row, diagnosed.** It read 1.10x, 1.13x and 1.09x
(paired 1.085, 1.060, 1.018). `wasm:compile` itself does not do more work:

- Fresh VMs, compile alone, eight pairs: paired 0.997
  (`qjs-compile-fresh-vm.txt`).
- `cprof` call counts of one compile of QuickJS: 6,742,327 calls on the
  baseline, 6,744,139 on the candidate, every function called exactly as
  often except 1,812 calls to the new table check (`table_candidates/1`,
  `static_contents/3`), 0.06 ms (`qjs-compile-call-counts.diff`).
- In one VM after the harness's earlier rows, ten pairs: paired 1.027 with
  nothing run first and 1.052 after the six older rows, each with a spread of
  0.85 to 1.24 (`compile-probe-*.txt`). No single row reproduces it.

The difference is in the machine's state around the compile, not in the
compile, and it stays recorded as a failing row rather than a passing one.
Loads ended above 8 often during these runs, and once at 218.

Raw results: `test/audit/raw/compiled-gaps/`.
## Where the tier's compile time goes

Measured to answer "get hot code compiled sooner". QuickJS, the 223-function
hot set the default policy actually compiles, box at load 7 to 30 where noted.

### The SSA optimiser buys nothing and costs 68 seconds

| quality | compile, 223 funcs | warm `_start` | speedup |
| --- | ---: | ---: | ---: |
| `baseline` | **54.8 s** | 141.1 ms | 13.1x |
| `full` | **123.1 s** | 142.1 ms | 13.0x |

This default has been both ways. It went to `full` because the optimiser was
measured at 10% on QuickJS and **86% on a tight arithmetic loop**, 2.51 ns an
iteration against 4.66. That is no longer reproducible: the same loop over five
interleaved pairs is **3.35 ns either way**, memory access is 28.58 against
28.42 ns, and bulk copy is 102.1 ms against 102.0. The generator changed
underneath the trade, and whatever the optimiser was recovering `wasm_core` no
longer leaves for it. `baseline` is the default again.

### It is all the OTP compiler

| | |
| --- | ---: |
| lowering wasm IR to Core (`wasm_core:forms/5`) | **362.8 ms** |
| `compile:forms/2` on that Core | **53,928.9 ms** |
| | **99.3% compiler** |

223 functions produce **10.9 MB** of BEAM. Nothing about the front end is worth
optimising for this; the whole cost is what the OTP compiler does with what it
is handed.

### Cost is linear in what is generated, and I was wrong about why

Compiling prefixes of the hot set:

| funcs | compile | BEAM |
| ---: | ---: | ---: |
| 16 | 30.0 s | 6212 KB |
| 32 | 40.0 s | 8647 KB |
| 64 | 43.2 s | 9556 KB |
| 128 | 47.0 s | 10395 KB |
| 223 | 49.5 s | 10883 KB |

**Sixteen functions already cost 30 seconds**, and 207 more add 65%. My first
reading of that was that a few tiny functions explode: function 45 reports "24
instructions" and generates 1.9 MB. That was wrong, and the mistake was mine:
`length(IR)` counts *top-level* terms and a whole function nests inside one
`block`, so it measures nothing. Flattened, function 45 is 98,191 words.

Per function, against the real size:

| idx | bytes | ms | vars | ir words | bytes/word |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 45 | 1,897,524 | 8403 | 60 | 98,191 | 19.3 |
| 158 | 1,559,744 | 9373 | 37 | 98,262 | 15.9 |
| 46 | 1,018,748 | 4345 | 32 | 61,554 | 16.6 |
| 48 | 473,760 | 1812 | 16 | 32,590 | 14.5 |
| 80 | 107,176 | 320 | 9 | 8,071 | 13.3 |

**Bytes per IR word is 11 to 19 whatever the function looks like**, and barely
moves with the number of locals, so the locals-as-arguments shape is not
exploding either. There is no pathology. Code size is linear in IR size,
compile time is linear in code size, and the first sixteen cost thirty seconds
because they are the big ones.

### What that means for compiling sooner

**Sharding for early partial delivery is worth much less than it looks.** A
16-function first shard is 55% of the whole cost, because the functions worth
compiling are the expensive ones to compile. Choosing a first shard by *IR
words* rather than by count would compile quickly and would compile the wrong
functions, which is [[compiled-tier-coverage-not-speed]] over again.

**Sharding for parallelism is the lever.** The units are independent BEAM
modules and `compile:forms/2` is 99.3% of the work, so N shards compile on N
schedulers. Four functions are about 19 seconds of the 54, and this box has 14
cores.

The remaining front is bytes per IR word. Twelve to nineteen bytes of BEAM per
word of wasm IR is what sets the floor under all of it, and nothing here has
looked at why.

### A tuple in `#st.code` costs 8%, twice, for reasons still unexplained

Sharding needs the interpreter to know which generated module holds a function.
A tuple indexed by function number, read in `wasm_exec:do_call/4`, replaces a
cross-module call that returned `{error, not_compiled}`: strictly less work.

`realbench` on qjs with the tier on, five interleaved pairs, run 3 of each:

| | base | with the tuple |
| --- | ---: | ---: |
| 1 | 181.7 | 201.2 |
| 2 | 182.8 | 192.8 |
| 3 | 191.1 | 203.7 |
| 4 | 186.3 | 200.2 |
| 5 | 188.5 | 200.0 |

No overlap. Built a second time with the tuple as a *literal* in the generated
code so the crossing does no lookup at all: 193.8, 201.0 against 178.6 base,
and head ran **first** in those, so it is not the ordering. Generated code grew
22 KB of 10,905, so it is not size. The literal is shared, as expected.

Reverted. It is the fourth time an extra call on `do_call`/`branch`/`run` has
cost multiples of what it does, and the mechanism is still unproven.

**The design changes instead.** Shards can chain in generated code: shard 1's
`invoke/6` calls shard 2's by name when handed an index it does not hold, and
the interpreter is not involved at all.

### Shards work on the calling process and fail off it

One wasm module compiled into several generated ones, each answering for the
functions it holds and handing anything else to the next by name. QuickJS's
223-function hot set, `#{compile_shards => 4}`:

| | funcs | warm `_start` | speedup |
| --- | ---: | ---: | ---: |
| one unit | 223 | 174.4 ms | 13.2x |
| four units, `compile_sync` | 223 | 157.2 ms | 11.8x |

Correct, and every function accounted for. Through the **background** compiler
the same options fail, twice over and differently each time: once with 223
functions lowered, 16.3 seconds spent and **nothing published**, once with a
shard raising out of `invoke/6` on a later instance's first call. A harness
that skips the interpreted first instance does not reproduce either, in six
attempts.

The thread to pull is that `spawn_compile/2` re-lowers every body **in the
compiler process**, where the fusion decision the calling process made is not
set. That has been true for the single-unit path all along and is apparently
survivable there.

So the mechanism is in and the policy is not: `auto` is one unit until this is
understood. No wall-clock number for parallel compilation yet, because the
arrangement that would produce it is the one that fails.

### Shards: 3.8x to compile, 1.5x to run

The failure above was not the fusion decision. Publishing shard one is what
makes the whole chain adoptable -- `wasm_jit:await/2` returns on it and the
next instance calls straight in -- and the loop was loading and publishing each
unit in turn. In the window between shard one going live and shard four being
loaded, the chain reached a module that did not exist and generated code raised
`undef`, which arrived as an internal error on somebody else's first call.
Only off the calling process, because nothing else was racing that loop.

Every unit is loaded before any is published now. QuickJS's 223-function hot
set, background compiler:

| | compile | warm `_start` | speedup |
| --- | ---: | ---: | ---: |
| one unit | 57.8 s | 174.4 ms | 13.2x |
| four units | **15.2 s** | **268.5 ms** | 7.5x |

**3.8x faster to compile and 1.5x slower to run**, and the second half was not
inherent. `wasm_core:forms/7` built `Known` from its own unit only, so a call to
a function in another unit crossed back into the interpreter and re-entered
through the head of the chain. Which unit holds which function is decided before
anything is generated, so it can be a direct call instead, and now is:

| | compile | warm `_start` | speedup |
| --- | ---: | ---: | ---: |
| one unit | 55.6 s | 133.0 ms | 13.9x |
| four units | **15.5 s** | **154.4 ms** | 14.6x |

**3.6x faster to compile and about 16% slower to run.** What is left is that a
call between units is a cross-module call through `wasm_exec:shard_call/8`
where a call within one is a local `apply`, and that is inherent to their being
separate BEAM modules.

**The default stays one unit**, because the trade depends on something the
runtime cannot know: forty seconds saved against twenty-one milliseconds a run
is about nineteen hundred invocations to break even. A worker that serves one
module all day should not split. Something that compiles a module to run it a
few times should. So it is `compile_shards` and it is the embedder's call.
## The cost model: what generated code actually pays for

Built because the alternative was guessing. Two things it killed on the first
day: that boxing dominates (a compiled run reclaims 3,989,087 words against the
interpreter's 1,432,733,751, GC at 0.0% by `msacc`), and that `call_indirect`
matters for QuickJS (5,145 of them in a run).

### Prices

`bench/paths/perinstr.erl` builds the same loop with K copies of a snippet and
with 2K and takes the difference, so loop overhead cancels. It priced the
*interpreter* until now; `-run perinstr main on` prices generated code.

| snippet | interpreted | **compiled** |
| --- | ---: | ---: |
| `nop`, `i32.const`, `local.get`, `local.set` | 1.9 to 11.1 | **~0** |
| `i32.add` | 14.45 | **1.26** |
| `i32.mul` | 15.05 | 2.45 |
| `i32.shl` | 14.92 | 1.95 |
| `global.get` | 7.43 | 1.65 |
| `call` (empty) | 19.63 | 3.77 |
| `f64.convert_i32_u` | 32.52 | 4.73 |
| `i32.load` | 25.75 | 9.35 |
| `global.set` | 23.84 | 15.80 |
| `i32.store` | 36.53 | 22.25 |
| **`i64.add`** | 29.11 | **26.40** |
| **`i64.shl`** | 29.56 | **24.99** |
| **`f64.load`** | 51.12 | **35.91** |
| **`i64.load`** | 48.70 | **39.51** |
| **`call_indirect`** | 78.47 | **63.22** |
| `memory.copy`, 64 bytes | 123.59 | 319.41 |

The operand stack and locals really are compiled away: `nop` and `local.get`
cost nothing at all. i32 arithmetic is 1 to 2.5 ns. What stands out is that
**an `i64` operation is 21x its `i32` twin** -- 26.40 against 1.26 -- and that
`memory.copy` is *worse* compiled than interpreted.

### Counts

The interpreter never runs, so `run/3` cannot be counted. What can be counted
is every function the generator emits a call to; `wasm_core`'s `call_op/2`
names them. One QuickJS run, `call_count` tracing:

| escape | calls |
| --- | ---: |
| **`op1/2`** | **1,317,284** |
| `check_depth/2` | 23,085 |
| `set_global_at/4` | 9,552 |
| `indirect_out/9` | 5,145 |
| `global_at/2` | 4,800 |
| `load_at/5` | 4,543 |
| `store_at/6` | 2,259 |
| everything else | under 1,000 each |

`check_depth/2` is one per call, so **the whole run makes about 23,000 wasm
calls** and `call_indirect` at 5,145 cannot matter however expensive it is.
`load_at`/`store_at` are only the slow path; the fast one is inlined and
invisible here.

`op1/2` is two orders of magnitude above everything else, and four operations
are all of it:

| op | calls | share |
| --- | ---: | ---: |
| `i32_eqz` | 581,201 | 44% |
| `i32_wrap_i64` | 521,684 | 40% |
| `i64_extend_i32_u` | 154,285 | 12% |
| `i64_eqz` | 60,031 | 5% |

### The first thing it found

Every one of those four is pure arithmetic with no trap and no state, and every
one was a cross-module call because `wasm_core:inline1/1` covered only four f64
conversions. Inlining them is the interpreter's own definition written in Core:
`wasm_num:wrap_s32/1` is `wrap(32, _)`, `wasm_num:to_u32/1` over the i32 domain
is `uns(32, _)`, and `i64.extend_i32_s` is the identity because an i32 is
already held signed.

**`op1/2` disappears from the escape table entirely**, and the constructs
themselves, priced the same differential way on both trees:

| | before | after |
| --- | ---: | ---: |
| `i32.eqz` into a local | 9.96 | **0.13** |
| `i32.eqz` in a `br_if` | 2.82 | **1.91** |
| `i32.wrap_i64` | 2.95 | **0.77** |
| `i64.extend_i32_u` | 2.56 | **0.19** |
| `i32.add`, the control | 1.26 | 1.31 |

End to end, QuickJS warmed and timed five times per process, four alternating
pairs in both orderings once the box was quiet:

| | runs (ms) | min |
| --- | --- | ---: |
| before | 125.8, 122.3, 121.6, 122.6 | 121.6 |
| after | 119.7, 118.7, 115.4, 115.9 | **115.4** |

**About 5%**, and the two sets do not overlap: 1,317,284 cross-module calls at
roughly 4.5 nanoseconds each. `bench/cross/loop.wasm` is unmoved at 3.38
against 3.35 ns an iteration, which it should be -- it has no unary escape in
it. The plugin arm cannot resolve the change: twelve interleaved pairs in both
orderings spread from 146 to 198 microseconds, and every construct the change
touches got faster while the control did not move.

### What it says to do next

- **`i64` operations at 21x their `i32` twins.** `wrap(64, _)` masks with
  `16#FFFFFFFFFFFFFFFF`, which is past the 60-bit immediate range, so every
  64-bit wrap is bignum arithmetic on values that are usually small. This is
  the largest single lever the model has found and it is pure code generation.
- **`memory.copy` slower compiled than interpreted**, at 5 ns a byte.
- **`i32.store` at 22.25 against `i32.load` at 9.35**, which is the
  read-modify-write the `atomics` representation forces and what the NIF
  question is about.
- **`call_indirect` and boxing are not worth touching for this workload**, and
  the model is what says so.

### What the model found next: 60 bits is the whole story

Three changes, one cause. A BEAM immediate holds 60 bits, so any literal at or
above 2^59 is a bignum, and the generator was reaching for `2^64-1` and `2^63`
on paths that almost never need them.

| construct | before | after |
| --- | ---: | ---: |
| `i64.add` | 26.40 | **0.48** |
| `i64.load` | 39.81 | **7.79** |
| `i64.store` | 22.55 | **9.58** |
| `f64.load` | 35.91 | **25.18** |
| `f64.store` | 29.21 | **14.08** |
| `i32.add`, the control | 1.26 | 1.29 |

- **`i64.add` and `i64.sub`.** `wrap(64, _)` masks with `2^64-1` and folds with
  `2^63`. An i64 is always held in `[-2^63, 2^63)`, so a sum lands in
  `(-2^64, 2^64)` and one comparison decides it. Two tiers, because comparing
  against `2^63` is itself bignum work: 26.40 with the mask, 12.30 with one
  range test, **0.48** with an immediate-bounded test first.
- **The full-word load.** `ordinary/6` only takes the fast path when the access
  fits in one word, so for eight bytes the shift and the mask are both
  identities -- but `mask(8)` is `2^64-1` and the compiler cannot see through
  it. An aligned `i64.load` is one `atomics:get`; it now costs less than
  `i32.load`, which is the right way round.
- **The full-word store.** Same shape: the read, the splice and the mask are
  all unnecessary when the value fills the word.

End to end on QuickJS, warmed and timed five times per process, alternating
against the branch point:

| | ms |
| --- | ---: |
| before | 124.4 |
| after `op1` inlining | 115.4 |
| after the `i64` load | 92.4 |
| after the `i64` store | **85.4** |

**31%.** `bench/cross/loop.wasm` is unmoved at 3.38 ns an iteration and the
i32 memory loop is unmoved at 28.68 against 28.89 interleaved, both of which
they should be: neither change touches a path they take.

### And a method correction

The opcode census run against the interpreter reports 132,583,392 `block`
entries a run, more than every other opcode combined, because QuickJS's
bytecode dispatch is a `br_table` inside a deep nest of them and the
interpreter re-enters the whole nest per dispatch. **That count does not
transfer to compiled code**, where a control frame is a function and a branch
is a tail call, so the nest is not executed at all. An empty `block` does cost
1.32 ns compiled and eight nested cost 2.11 each, but they are entered once
rather than 240 times per dispatch.

Data operations do transfer, and those are what the table above is weighted by.
Control flow has to be counted in compiled code or not at all.

### The narrow store, and where the floor actually is

A four-byte store into a 64-bit `atomics` word is a read, a splice and a write,
and the splice reached for `16#FFFFFFFF00000000` as its keep-mask. That literal
is a bignum, so it took the whole expression off the immediate path for the
sake of a constant -- even when the half of the word not being written is zero,
which is most of a grown memory and any value that fits in the half being
written.

The bits above the field are kept by shifting them out and back and the bits
below by a mask that is small because the offset is at most 32, so nothing in
the common case is a bignum. The literal-offset list also covered only 0 and
32, which is where an i32 lands; every byte and 16-bit store fell to the
dynamic form that builds its mask and both shifts at run time. It covers every
offset the width can naturally sit at now.

| | before | after |
| --- | ---: | ---: |
| `i32.store` | 22.16 | **13.77** |
| `i32.store8` | 22.13 | **14.41** |
| `i64.store` | 22.55 | **9.49** |
| `f64.store` | 29.21 | **15.67** |
| `i32.load`, untouched | 8.80 | 8.80 |

**Neither benchmark can show this.** QuickJS is i64-heavy -- 488,629 `i64.store`
against 92,022 `i32.store` -- and its i64 path was already fixed, so it sits at
87.6 ms against 124.7 either way. The plugin arm calls a trivial `capacity` two
hundred times, is not memory-heavy at all, and spans 161 to 216 microseconds
over four interleaved pairs. The construct prices are the evidence, and the
change cannot cost anything: it is strictly fewer and cheaper operations on
every path it touches.

`wasm_core_SUITE:every_memory_access_agrees_with_the_interpreter` is what says
it is correct, and it walks every load and store against boundary patterns.

**This is close to the floor for the representation.** `PERF.md` put that at
about 19 nanoseconds a store when `atomics` get-then-put on one word cost
19.13; that pair is 9.59 now and a four-byte store is 13.77. What is left is
the address arithmetic and the bounds check. Going below it means changing the
representation, and the two ways to do that -- a 32-bit lane layout, or a NIF --
are both profile decisions, because a lane layout would make i32 cheaper and
i64 dearer and QuickJS is i64-heavy while a Rust plugin is not.

## The NIF floors, measured

The gate Phase 0 existed for. A dozen lines of C on a *regular* scheduler --
every NIF this project ships is dirty-scheduled I/O and says nothing about
this -- timed by the same differential method, dedicated loops, no fun
indirection.

| operation | ns |
| --- | ---: |
| **a NIF call that does nothing** | **7.80** |
| NIF read, 4 bytes from NIF-owned memory | 6.0 to 8.7 |
| NIF write, 4 bytes | 9.21 |
| `atomics:get/2` | **4.66 to 4.93** |
| `atomics:put/3` | 5.77 |
| `atomics` get then put, one word | 9.77 |
| binary view, fixed offset | 9.10 to 11.57 |
| binary match at a varying offset | 8.95 |
| `binary_part/3` at a varying offset | 17.50 |
| empty loop, the control | 0.63 |

### A per-operation memory NIF is not worth building

**`atomics` is the fastest read primitive on this runtime.** A NIF call costs
more than an `atomics:get` before it has read anything, so a per-operation NIF
read is a regression however good the C is. The resource-backed binary, which
was the one design that could have avoided the call entirely, is slower still:
8.95 nanoseconds at a varying offset against 4.93.

A NIF *write* does win, because a four-byte store is a read-modify-write:
9.21 against the 13.77 a generated `i32.store` costs. But priced against what
the two workloads actually execute, that is under a millisecond of QuickJS's
87.6, because it does 488,629 `i64.store` -- already 9.49 -- against 92,022
narrow ones.

**And this answer is a consequence of doing the pure-Erlang work first.**
Before the immediate-path changes an `i32.store` was 22.16 nanoseconds and a
NIF write at 9.21 would have been a 2.4x win worth building. Keeping the
generated code inside BEAM immediates took the case away.

### What a NIF is still for

Bulk. `memory.copy` runs at about 1.8 nanoseconds a byte through generated
code, where a NIF is one 7.80-nanosecond call plus `memcpy`. That is two orders
of magnitude on a copy of any size, and it applies to `memory.fill`,
`memory.init` and the `read_memory`/`write_memory` embedder API as much as to
`memory.copy`.

QuickJS makes 953 bulk calls a run and will not notice. A memcpy-heavy Rust
plugin is a different workload, which is what the profiles are for.

## Telling the JIT what validation already proved

Since OTP 25 the JIT emits better arithmetic when the compiler knows a value's
range: an addition drops from ten instructions to four, a comparison from
eleven to four, a tuple test from five to three. That range comes from the SSA
type pass, which `no_ssa_opt` turns off.

This morning `full` bought nothing -- QuickJS 141.1 ms against 142.1 -- and it
was demoted for costing 123.1 seconds against 54.8 to compile. That measurement
was correct. It is no longer true, and what changed is the code handed to the
pass rather than the pass itself.

The immediate-path work above is written as *guards*: `wrap_sum/2` tests
`W >= -2^63, W < 2^63`, `decode_word/2` tests `W =< 2^59-1`. A guard is how a
range gets stated, and stating it is all the type pass ever needed. The
generator had been proving every value's width in validation and throwing it
away.

`wrap(32, _)` was then given the same shape deliberately, through `inline_w/1`.
Its constants were immediates already so the branch-free form cost nothing to
*run*; what it cost was the information. It is faster both ways:

| | before | after |
| --- | ---: | ---: |
| `i32.add` | 1.29 | **0.76** |

QuickJS, warmed and timed five times per process:

| quality | ms |
| --- | ---: |
| `baseline` | 86.1 to 87.7 |
| **`full`** | **75.0 to 76.8** |

So `full` is the default again. It still costs **129.3 seconds against 58.1**
to compile the hot set, and that is what `compile_shards` is for.

### Where the branch ends up

Against its branch point, everything measured moved and nothing regressed:

| | before | after |
| --- | ---: | ---: |
| QuickJS, warm | 124.7 ms | **76.5** |
| `bench/cross/loop.wasm` | 3.35 ns/iter | **2.98** |
| the i32 memory loop | 28.42 ns/iter | **25.28** |
| `i64.add` | 26.40 ns | 0.48 |
| `i64.load` | 39.81 | 7.79 |
| `i64.store` | 22.55 | 9.49 |
| `i32.store` | 22.16 | 13.77 |
| `i32.add` | 1.26 | 0.76 |

**39% on QuickJS**, and the whole of it is one idea: a BEAM immediate holds 60
bits, and generated code should stay inside them and say so.

## What a bulk NIF would be worth, before building one

The one NIF shape the floors left standing. Priced before writing any C.

### Bulk through generated code today

| | ns | ns per byte |
| --- | ---: | ---: |
| `memory.copy`, 8 bytes | 40.92 | 5.11 |
| `memory.copy`, 64 bytes | 117.34 | 1.83 |
| `memory.copy`, 1024 bytes | 1290.70 | 1.26 |
| `memory.fill`, 1024 bytes | 756.54 | 0.74 |
| `wasm:write_memory/3`, 64 KB | 87,000 | 1.33 |
| `wasm:read_memory/3`, 64 KB | 110,000 | 1.68 |
| `wasm:write_memory/3`, 1 MB | 1,580,000 | 1.51 |

A NIF is one 7.80-nanosecond call plus `memcpy`, so about 0.05 nanoseconds a
byte once it is moving.

### And what the workload actually moves

A QuickJS run makes 953 `memory.copy` calls totalling **18,437 bytes** and 117
`memory.fill` calls totalling 14,539: an average of 19 and 124 bytes. That is
**0.04 milliseconds of an 80.8-millisecond run, or 0.05%**.

**So the guest side is not the case.** `bulk.wasm` shows 95x against wasmtime
because it exists to isolate the operation, not because real programs spend
time there.

### Where it is the case

The embedder boundary. `docs/worker.md`'s pattern hands a request body in and
takes a response out on every call, and that is `read_memory`/`write_memory` at
1.0 to 1.8 nanoseconds a byte:

| round trip | today | with a NIF |
| --- | ---: | ---: |
| 64 KB in and out | ~197 us | ~7 us |
| 1 MB in and out | ~3.5 ms | ~55 us |

A plugin call is about 690 microseconds, so a 64 KB round trip spends roughly a
quarter of a request copying buffers, and a NIF removes almost all of it.

**The recommendation is therefore narrow.** Not `memory.copy`: a NIF there is
9 to 19x on an operation nothing measurable spends time in. The embedder's
`read_memory`/`write_memory`, where the buffers are large and the caller is
Erlang rather than the guest, and only for an embedder that passes large ones.
The plugin arm passes a handful of bytes and would not notice either.

### The bulk NIF cannot be built, and did not need to be

`erl_nif.h` has **no atomics API at all** -- zero mentions. A NIF cannot reach
the memory an `atomics` array holds, so the narrow bulk NIF recommended above
is not implementable without moving linear memory into NIF-owned buffers. That
is the whole layout change, and it would make every per-operation access slower:
a NIF call is 7.80 nanoseconds against `atomics:get`'s 4.66.

**So no NIF shape survives.** Per-operation reads lose to `atomics`, the
resource-backed binary loses to `atomics`, guest-side bulk is 0.05% of a run,
and the embedder boundary cannot be reached from C without giving up the
representation.

What the boundary needed was the treatment the access path already had. Both
`scatter/3` and `collect/4` resolved the chunk once per *word*, and
`put_word/3` masked with `16#FFFFFFFFFFFFFFFF` on a value that came out of a
64-bit binary field and was already in range.

| | before | after |
| --- | ---: | ---: |
| `write_memory`, 64 KB | 87 us | **56** |
| `read_memory`, 64 KB | 110 us | **68** |
| `write_memory`, 1 MB | 1580 us | **1147** |
| `read_memory`, 1 MB | 1908 us | **1178** |

**A 64 KB round trip is 124 microseconds against 197**, which is about 11% of a
690-microsecond plugin call.

Two things this cost to learn, both worth keeping:

- **Returning a binary tail from a loop costs a sub-binary per iteration.** The
  first version of `scatter_run/4` returned its remainder so the caller could
  continue, and that defeats the match-context optimisation: a 64 KB write went
  to 133 microseconds, *worse* than the 87 it started at. Splitting once per run
  with `split_binary/2` and letting the loop consume its binary to exhaustion is
  what makes it 56.
- **The append was the read's cost, not the read.** `atomics:get` is 4.66
  nanoseconds a word and the loop measured nearly twice that; four words per
  append rather than one closed most of it.

## The second audit's fixes, held against QuickJS

Nothing in that branch is meant to move a number. Two of the fixes touch code
a call passes through anyway -- `wasm_heap:lease/1` and `unlease/2` on the
outermost invocation, and `wasm_jit:cached_entry/3` on the entry path -- and
this project has had three changes on the dispatch path cost about 70% while
the synthetic loop measured nothing, so "it should be free" is not evidence.

Five interleaved pairs on `qjs.wasm` with the tier on, minimum of three runs
each, orderings alternated. Load average rose from 9 to 20 across the run,
which is why the ordering matters more than the totals.

| pair | order | base | branch |
| ---: | --- | ---: | ---: |
| 1 | base first | 131.8 ms | 135.2 ms |
| 2 | **branch first** | 133.8 ms | 133.0 ms |
| 3 | base first | 128.6 ms | 138.4 ms |
| 4 | **branch first** | 135.8 ms | 136.9 ms |
| 5 | base first | 132.0 ms | 133.5 ms |

**Read it by the ordering, not by the totals.** Whichever arm runs *second*
loses, in every pair: the branch loses all three base-first pairs and the two
branch-first pairs are a tie, one each. That is the shape a rising load average
produces and not the shape a code change produces, and it is exactly why the
protocol in `bench/paths/README.md` says to run both orderings.

There is also no mechanism. QuickJS declares no struct or array type, so
`lease/1` answers `false` on its first comparison and none of the heap change
is reached; and `wasm_jit:counts/0` reports `entered => 3` for the whole run,
so `cached_entry/3` runs three times against 30,000 JavaScript iterations.

Worth re-running on a quiet box before the next performance claim leans on it.

## The stress run's fixes, held against QuickJS

Two of these touch code every embedder call passes through: `wasm:call/4` now
checks the limits map when it is not empty, and `call_1/4` checks argument arity
and types before either engine is chosen. Neither is per-instruction, but this
project has had three changes near the dispatch path cost about 70% while the
synthetic loop measured nothing, so the protocol applies whatever the shape of
the change.

Five interleaved pairs on `qjs.wasm` against `f8d4f13`, minimum of three runs
per launch, orderings alternated. Load average 10.4 to 10.9 throughout, which is
below the 12 to 14 the rest of this file was taken at.

| pair | order | base | branch |
| ---: | --- | ---: | ---: |
| 1 | base first | 1679.3 ms | 1843.2 ms |
| 2 | **branch first** | 1672.9 ms | 1717.1 ms |
| 3 | base first | 1653.8 ms | 1659.8 ms |
| 4 | **branch first** | 2760.5 ms | 1692.8 ms |
| 5 | base first | 1694.2 ms | 1660.7 ms |

Minimums: base 1653.8 ms, branch 1659.8 ms, a difference of 0.36%.

**This establishes no large regression, not no regression.** The base arm's own
spread across the five launches is 1653.8 to 2760.5 ms, which is sixty-seven
per cent, and the difference being measured is well inside it. Pair 4's base is
plainly an outlier; the ordering does not explain the rest, since the branch
wins one base-first pair and loses one branch-first pair.

The mechanism agrees. `wasm:call/3` reaches the limits check as a clause head on
an empty map and does no work, and the argument check runs once per embedder
call: this workload makes one, then runs 30,000 JavaScript iterations inside it.

Worth re-running on a quiet box before any claim leans on the 0.36%.

## Charging the object store, and two versions that were too expensive

Garbage-collected objects are ETS rows, so neither `max_heap_size` nor the page
budget could see them: a guest filled a twenty-million element array and took
1.8 GB with every limit reading zero. Charging the heap against the node page
budget puts a check on the allocation and array-write paths, which is exactly
where this project has been bitten before, so it was priced three times.

`wasm_gc_bench_SUITE`, `allocation_throughput` and `bulk_array_ops`, against
`05720c4`.

| version of the check | struct.new | array.fill part, 100 |
| --- | ---: | ---: |
| base, no charge | 171.9 ns/object | 84.6 ns/element |
| `application:get_env/3` per operation | 234.9 (+37%) | 120.0 (+42%) |
| interval cached in an `atomics` slot | 200.6 (+17%) | 92.9 (+10%) |
| `band` against a literal mask | 181.4 (+5.5%) | 92.9 (+10%) |

The first two are the finding. `application:get_env/3` is an ETS lookup, and
`gc_alloc_threshold` beside it gets away with being read from the environment
only because `should_collect/1` asks once per outermost call; this is asked once
per *allocation*. Caching it in the counter array removed the lookup and still
cost 17%, because it is another read on a path whose whole body is one
`ets:insert`. A power-of-two constant needs no read at all, and the allocation
path already has the id in hand, so `Id band 16#FFF` replaces both.

**The third row, priced properly.** Timing could not resolve it: ten interleaved
pairs of `allocation_throughput` gave base 189.4 to 244.7 ns and branch 185.9 to
274.1, a 29% and 47% spread against a difference of a few per cent, and the
minimum said -1.8% while the median said +8.8%. The null experiment settled that
it was noise and not the change: removing the hook from `new_struct/3` entirely
and repeating gave 182.0 / 186.3, 211.2 / 222.4 and 216.0 / **170.0**, the arm
with nothing in it winning a pair by 21%. Load average was 21 to 26, and starting
at 4.6 did not help because running all ten arms twice a pair drives it there.

So the instrument was wrong. Reductions are a *count*, immune to whatever else
the box is doing, and they are what this change should be measured in:

| operation | base | branch | added |
| --- | ---: | ---: | ---: |
| `struct.new` | 68.11 reductions | 70.09 | **+1.98, +2.9%** |
| `array.set` | 44.10 reductions | 47.24 | **+3.14, +7.1%** |

Identical to two decimal places across three runs on both trees, at load 5.8,
and exactly what the code adds: a call, a `band` and a compare on the allocation
path; an `atomics:add_get`, a `band` and a compare on the write path. Dropping
the `ok =` match beside the write changed nothing, so those three are
irreducible for what they do.

Read it as work and not as time. Reductions overstate a BIF's share, and the
dominant cost of both operations is an `ets:insert` the VM charges lightly and
the clock does not. What can be said is that the added work is small, bounded,
attributable instruction by instruction, and does not scale with heap size.

The reconcile itself is not on the path: `ets:info(memory)` on both tables is
1.78 microseconds for the pair, once per 4096 operations.

## Giving the collector a byte-side trigger

`major_due/1` and `should_collect/1` both counted objects, so a store of few
large objects was never collected at all: four rounds of a fifty thousand
element array left all four, sixteen megabytes, with one reachable. Making both
rules see bytes as well as rows means collections that never used to happen now
do, and that is work.

Reductions, the instrument the section above settles on, against `67a4e83`:

| operation | before | after | added |
| --- | ---: | ---: | ---: |
| `struct.new` | 70.09 | 80.10 | **+10.01, +14.3%** |
| `array.set` | 47.24 | 50.26 | **+3.02, +6.4%** |

Both workloads allocate twenty thousand objects in one call and keep none, so
before this they leaked two megabytes a call and collected nothing. The added
reductions are the collector doing the work it was skipping, not overhead around
it: the triggers are two `atomics:get` each and they run once per outermost
call, not per allocation, so at twenty thousand allocations a call their share
rounds to nothing.

Nothing was added to a collection itself. `major/3` and `minor/3` are untouched;
`collect/2` gains two `atomics:put`. What changed is how often a major is due,
which is the whole point, and what it buys is a bound: the same workload's store
now oscillates between one and two arrays instead of growing without end.

The trade is explicit. A workload that allocates heavily and keeps nothing pays
about fourteen per cent more work to stop leaking.

**A stable live set is not free, and the claim that it was is withdrawn.** Both
triggers are read once per outermost call, and the benchmark above does twenty
thousand operations *inside* one call, which amortises a per-call check to
nothing and cannot say anything about it. A review pointed that out and it was
right.

Measured properly -- a hundred thousand short calls on a GC instance whose live
set is one struct:

| tree | per short call |
| --- | ---: |
| before the charge | 171.461 reductions |
| charge only | 173.465 |
| charge, byte triggers and the review fixes | 176.310 |

So **+2.8%** per call on a stable live set, not nothing. What it buys is that the
store cannot grow without bound, which it previously could. The two environment
lookups the review found on that path are gone: `gc_major_ratio` and
`gc_min_major_pages` are read where collections are decided and the answer is
kept in an `atomics` slot, so the per-call check is two `atomics:get` and a
comparison.

## One reconcile cadence for writes and allocations

A second review found that a refused allocation left its row and then went 4095
allocations unchecked: the allocation path rode the id it had already taken,
`Id band ?RECONCILE_MASK`, and a refusal rewinds `?WRITES`, which that path
never read. Allocations now count on `?WRITES` like every other mutation, which
costs the `atomics:add_get` the id trick existed to avoid.

Reductions, against `401b91c`, three runs each, identical to three decimals:

| operation | before | after | added |
| --- | ---: | ---: | ---: |
| `struct.new` | 61.103 reductions | 62.128 | **+1.025, +1.7%** |
| `array.new_default` | 57.129 | 58.132 | **+1.003, +1.8%** |

One reduction, which is the one BIF call. The measurement that argued for the id
trick priced *reading `gc_alloc_threshold` from the environment* at 37%, an ETS
lookup rather than an atomic; it does not transfer, and the number above is what
the alternative actually costs.

## The reconcile counter counts words, not operations

A third review found that the interval bounds *bytes* only while every row is
the same size, and a struct row is as wide as its type declares. Nothing caps a
struct's field count, so one `struct.new_default` of a hundred thousand fields
was one mutation on the cadence and an 800 KB row, admitted whole at a one-page
ceiling. The counter now takes each row's word cost and `?RECONCILE_MASK` goes
from 4,095 operations to 65,535 words, which is half a megabyte of overshoot
against the 370 KB the old constant was chosen for.

Reductions against `16c109e`, two runs each, stable to three decimals:

| operation | before | after | change |
| --- | ---: | ---: | ---: |
| `struct.new` | 62.094 -- 62.127 | 62.096 | flat |
| `array.new_default` | 58.094 | 58.089 | flat |
| `array.set` | 48.042 | 48.040 | flat |
| a call returning a reference | 150.539 | 155.018 | **+4.48, +2.9%** |

Flat where the work is, because a five-word struct row now reconciles every
13,107 allocations where operations reconciled every 4,096, and an element row
at twelve words every 5,461 where it was 4,096. Fewer reconciles paid for the
`tuple_size` and the changed comparison.

The last row is the one that moved, and it is reconcile *timing* rather than
work added to the call: nothing on that path gained an instruction. Charging the
row size at the old 4,095 constant cost 161.6 on the same measurement and
charging one word cost 150.5, so the figure tracks how often the store is
measured and not what a call does. It is 2.9% on a call that returns a fresh
reference and holds it, which is the shape that keeps the store growing.

## Covering the paths that reached no counter, and inlining to pay for it

`struct.set` writes a field in place and `pin/2` inserts a row, and neither
called `wrote/2` at all: field writes took a store from 10.4 MB to 16.8 MB and
a hundred thousand pins from 123 pages to 257, both with the charge unmoved.
Both now count. Nothing cheaper works -- bounded per operation and unbounded per
program is not a bound -- so the question was only what it costs.

`wrote/2`, `touched/2` and `crossed/2` are `-compile({inline, ...})`. As calls
they cost two reductions on **every** mutation in the runtime, which is more
than the arithmetic they wrap. Inlined, against `16c109e`:

| operation | `16c109e` | this branch | change |
| --- | ---: | ---: | ---: |
| `struct.new` | 62.094 | 60.087 | **-2.01, -3.2%** |
| `array.new_default` | 58.094 | 56.089 | **-2.01, -3.5%** |
| `array.set` | 48.042 | 46.039 | **-2.00, -4.2%** |
| `struct.set` | 63.025 | 64.040 | **+1.02, +1.6%** |
| a call returning a reference | 150.539 | 163.9 | **+13.4, +8.9%** |

Three paths are *faster* than before the review, because inlining gave back more
than the wider interval cost. `struct.set` pays one reduction for a counter it
did not have.

The last row is the price, and it is worth being exact about where it comes
from. Counting a pin as one word costs 152.0 and counting it as a row's twelve
costs 163.9, so none of it is the counting: it is the store being *measured*
more often, which is the thing that makes the growth visible. The shape is a
call returning a freshly allocated reference that the embedder never releases,
so every pin is a new row; a call returning numbers reaches
`pin(_H, _Other) -> ok` and pays nothing, and one that reuses a reference
increments a counter on a row that already exists.

And a module that uses no GC types still pays nothing at all, which is the
number the whole branch has to keep flat:

| operation | `16c109e` | this branch |
| --- | ---: | ---: |
| a loop iteration with a memory store | 44.035 | 44.035 |
| a short call | 84.811 -- 84.826 | 84.794 |

## The bulk array arm could not fail, and now reports allocation

`bulk_array_ops` asserted `{ok, []}` on `alloc` and then handed `wasm:call/3`
to `best_ms/1`, which discards the result. A call refused on its first
instruction was timed exactly as a call that filled the array was, and reported
a much better number. Checking the destination afterwards would not have caught
it either: the fixture filled the whole array with 7, which the shortcut turns
into a new default, then measured a partial fill writing 7 over 7, and a copy
whose destination equalled its source from the second round on.

The arm now writes a value the destination does not already hold, over an
interior range with a sentinel at each end, and reads it back through
`wasm:get_global/2` and `wasm_heap:array_get/3` outside the timed region. Three
injections, each reverted after:

| what was skipped | what the arm said |
| --- | --- |
| the `array_fill` clause's call into `wasm_heap` | `{array_not_written, src, 0, 7, 0}` |
| `fill_each/5`, the partial-fill loop alone | `{array_not_written, src, 1, 7, 0}` |
| the writes in the `array_copy` clause | `{array_not_written, dst, 0, 7, 0}` |

The second one is the sharpest: it gets past the whole-array arm and is caught
at index 1, which is what the interior range and its two sentinels are for. A
range ending at the array boundary would hide a loop writing an invisible row
at `Len`.

Sparse and dense are separate arms because they are different operations: one
creates an element row per index and the other replaces one.

### Reductions, not nanoseconds

Two runs of the arm, ten thousand elements, load average 4:

| arm | ns | reductions | words reclaimed |
| --- | ---: | ---: | ---: |
| `array.fill` whole | 0.5, 0.6 | 0.0 | 0.0 |
| `array.fill` sparse | 185.6, 184.2 | 7.8, 7.9 | 8.8 |
| `array.fill` dense | 160.5, 163.1 | 7.8 | 8.1, 8.0 |
| `array.copy` | 282.4, 294.5 | 19.9 | 18.4, 18.8 |

The time column moves 4% between two runs of the same code at the same load,
and at a hundred elements it moves 60%. The reduction column does not move.
Every claim about this path comes from that column, with the time beside it for
scale.

Reclaimed words come from `erlang:statistics(garbage_collection)` around an
isolated worker with a forced collection either side. That counter is
node-wide, so the figure is only readable on a quiet box. Neither reductions
nor a collection count would say it alone: a ten-thousand element temporary
list can fit in the heap the process already has and provoke no collection at
all.

Per element means per element *written*, so an interior fill divides by
`Len - 2` and not by the array's length.

## The array.copy loop moves next to the accounting

`wasm_exec`'s `array_copy` clause built three lists per copy and did a table
lookup per element that the range check had already answered:
`lists:seq(0, Len - 1)`, a `Vals` list from it, and then a third list of index
pairs inside `write_elements/4` through `lists:enumerate/2`. Every read went
through `array_get/3`, which calls `array_len/2`, which is
`ets:lookup_element` on the object table, once per element, to re-check a range
`check_array_range/4` had just checked.

`wasm_heap:array_copy/6` holds the loop instead, beside the accounting it has
to go through anyway. It reads the source's default *once*: most elements of an
array have no row of their own, so a copy out of a defaulted array was that
second lookup and nothing else.

Ten thousand elements, load average 5, two runs each:

| | `858b2fe` | this commit |
| --- | ---: | ---: |
| reductions per element | 19.9, 19.9 | **8.6, 8.6** |
| words reclaimed per element | 18.4, 18.8 | **11.8, 11.9** |
| ns per element | 282.4, 294.5 | 201.3, 193.5 |

**This is not an isolated measurement of the table lookup**, and it cannot be
made into one without exporting the raw getter for one commit and making it
private again in the next. Moving the loop removes the two lists at the same
time. The three together are 57% of the reductions a copied element cost.

The fill arms do not move, which is what says the change is where it claims to
be: sparse stays at 7.8 reductions an element and dense at 7.8.

## Direction decides an overlapping array.copy, so nothing is materialised

`array_copy/6` read the whole source into a list before writing any of it, so
that an overlapping copy behaved as though an intermediate copy were taken.
That is one way to get the answer and it costs a list per copy. The other is
the direction: downwards when the destination starts later inside the same
array, upwards everywhere else, which is what `memmove` does and what the
specification's "as if an intermediate copy" means.

Ten thousand elements, two runs each:

| | `f94e5b4` | this commit |
| --- | ---: | ---: |
| reductions per element | 8.6, 8.6 | **7.0, 7.0** |
| words reclaimed per element | 11.8, 11.9 | **9.9, 9.4** |

Times are not quoted: the box went from load 5 to load 14 between the two
measurements and the column is unreadable across that.

**It cost 0.4 reductions an element before `elem_at/2` was inlined**, at 9.0
against the 8.6 it started from, which is more than the lookup it wraps. As a
loop body it was inline already; pulling it into a function so both directions
could share it is what put the call there. `-compile({inline, ...})` is the
same answer `wrote/2` and `crossed/2` needed, and for the same reason.

No new case pins this. Commit `f94e5b4` keeps a full snapshot, so it is already
right for every overlap direction and a new overlap case would pass against it,
which is the vacuous test AGENTS.md forbids. `testsuite/array_copy.wast` is
what pins it: 35 assertions, 0 fail, 0 skip, two of them the overlap cases,
inside the 65,481 the floor asserts.

A copied element is now cheaper than a filled one, 7.0 against `array.fill`
sparse at 7.8, which is the next thing to look at: the fill loop still runs
`lists:foreach` over a `lists:seq`.

## The partial fill loop stops building a list of the indices it will use

`fill_each/5` was `lists:foreach` over `lists:seq(0, Len - 1)`: one cons cell
per element of a list nothing outside the loop ever sees, and a fun call on top
of each write. It counts down instead.

Ten thousand elements, load average 7, two runs each:

| | `ca58eb5` | this commit |
| --- | ---: | ---: |
| `array.fill` sparse, reductions | 7.8, 7.8 | **6.0, 6.0** |
| `array.fill` sparse, words reclaimed | 8.8, 8.6 | **6.7, 6.8** |
| `array.fill` dense, reductions | 7.8, 7.8 | **6.0, 6.0** |
| `array.fill` dense, words reclaimed | 8.1, 8.1 | **6.0, 6.1** |
| `array.copy`, the control | 7.0 | 7.0 |

`array.copy` not moving is what says this landed where it claims to: it shares
`array_set_unchecked/4` with the fill and nothing else.

### Where the bulk array path stands

Reductions per element written, ten thousand elements, across the four commits:

| | `16c109e` baseline | now | change |
| --- | ---: | ---: | ---: |
| `array.copy` | 19.9 | **7.0** | **-65%** |
| `array.fill` sparse | 7.8 | **6.0** | **-23%** |
| `array.fill` dense | 7.8 | **6.0** | **-23%** |
| `array.fill` whole | 0.0 | 0.0 | the row-update shortcut |

What is left in an element is two ETS operations and one `atomics:add_get`.
Whether the atomic is worth removing is the next measurement, not the next
change: see the bulk plan's fourth step for why a block reservation as it
stands would be a false refusal waiting to happen.

## What the per-element charge costs, measured by deleting it

The fourth step of the bulk plan was block accounting. It is a measurement
instead, and the measurement is the answer.

**The null experiment.** `array_set_unchecked/4`'s `wrote(H, ?ELEM_WORDS)`
removed altogether, which is the ceiling on what any block scheme could
recover. Ten thousand elements, load average 4, two runs:

| arm | charged | uncharged |
| --- | ---: | ---: |
| `array.fill` sparse, reductions | 6.0 | 5.0 |
| `array.fill` dense, reductions | 6.0 | 5.0 |
| `array.copy`, reductions | 7.0 | 6.0 |
| words reclaimed, every arm | unchanged | unchanged |

Exactly one reduction an element, and no allocation at all.

**And in time**, from `store_primitives`, which now has the row it was missing:

| operation | ns/op net |
| --- | ---: |
| `ets:lookup_element` | 37.0 |
| `ets:lookup`, whole row | 36.3 |
| **`atomics:add_get`** | **4.8** |
| null arm, the loop alone | 2.8 gross |

The primitives table in this file had `atomics:get` at 4.66 to 4.93 and
`atomics:put` at 5.77 and nothing for the read-modify-write the mutation
counter actually is, so its cost could be reasoned about and not read. It is
4.8, against the two table operations beside it at about 36 each: **the charge
is about 6% of a bulk element.**

The two views disagree in proportion, 17% of the reductions against 6% of the
time, and the time is the one to believe here. A reduction is not proportional
to nanoseconds and an ETS BIF is the case where they come apart furthest.

Six per cent, against a design that needs the keeper to reserve prospective
words rather than only check them. `ATTEMPTS.md` has the three ways the cheap
version is wrong and why the correct one waits.

## What `uns(64, _)` costs: about 3.5 nanoseconds, and not worth a change

`wasm_core:uns(64, E)` is `band 16#FFFFFFFFFFFFFFFF`, a literal past the 60-bit
immediate range, applied to values already held in `[-2^63, 2^63)`. It is
reached by `i64.shr_u` and by every unsigned 64-bit comparison, and **not** by
`i64.div_u` or `i64.rem_u`: neither has an `inline/1` clause, so both generate a
call to `wasm_exec:op2/3`.

Each unsigned form measured next to its signed twin, which is the same
instruction without the mask, so the *difference* between a pair is what the
mask costs. Generated code, `perinstr`, interleaved:

| pair | signed | unsigned | the mask |
| --- | ---: | ---: | ---: |
| `i64.lt`, small | 0.99 | 1.05 | nothing |
| `i64.lt`, high bit | 0.98 | 0.85 | nothing |
| `i64.ge`, high bit | 1.12 | 0.87 | nothing |
| `i64.shr`, high bit, by 1 | 26.05, 27.14 | 30.16, 30.17 | **~3.5 ns** |
| `i64.shr`, high bit, by 47 | 0.42, 0.64 | 0.61, 0.67 | ~0.1 ns |

Nothing here is worth a change, and one was attempted anyway. See
`ATTEMPTS.md`: routing `i64.shr_u` through a three-clause case that avoids the
mask for the two cases that can avoid it made every measured case **two to
three times slower**, because the case is what stops the SSA pass doing better
than any of it.

The shift rows are large for both signs because the snippet accumulates its
results, and a value shifted right by one is around 2^62, which puts the
accumulating `i64.add` on `wrap_sum/2`'s slow clause. That is the snippet, not
the shift. It is why the pair matters and neither number does.

### It took four tries to make this probe measure anything

Every row read 0.00 twice, then the two shift rows disagreed by 43x, and only
the fourth version measured the instruction. Each failure was a different way
for the optimiser to be right about code that was not doing anything:

1. **`(drop (i64.lt_u ...))`.** A computation whose result is dropped is dead.
2. **A loop-invariant operand.** `(i64.lt_u (local.get $h) (i64.const 5))` with
   `$h` set before the loop is hoisted out of it.
3. **Repeated `local.set $t`.** Forty independent writes to one local are
   thirty-nine dead stores.
4. **Variation the instruction discards.** Xoring the loop counter into the low
   bits varies bits 0 to 17, and a shift of 47 throws them away, so the
   expression was loop-invariant again. This one was the dangerous one: it did
   not read 0.00, it read *0.74 for the signed row and 30.71 for the unsigned
   one*, and that 43x was reported as a finding before the fourth version
   showed the pair is 26.05 against 30.16.

The fix is what `i32.add` had been doing all along: accumulate into the local
you read, and vary a part of the operand the instruction actually keeps.
`run_case/3` prints `<- eliminated, or below the noise floor` beside any row
under 0.05 ns, which catches the first three but not the fourth. Nothing
catches the fourth except reading the pair.

## Four rows of the price table had stopped measuring anything

`PERF.md`'s compiled price table above has `i32.mul` at 2.45 ns, `i32.shl` at
1.95, `i64.shl` at 24.99 and `f64.convert_i32_u` at 4.73. Re-running the arm
that produced them now gives 0.02, 0.00, -0.01 and -0.00. The snippets had not
changed. The compile quality default has moved to `full` since they were taken,
and `full` collapses forty shifts of one local into one shift and drops
thirty-nine stores to a local nothing reads.

Each snippet now xors the loop counter into its operand, or accumulates, so no
copy is the same computation as the one before it. Two passes, load average 10:

| snippet | ns | what else is in it |
| --- | ---: | --- |
| `i32.xor`, the null arm | 0.52, 0.53 | the loop, and the xor |
| `i32.add`, for scale | 0.69 | nothing |
| `i32.mul` | 2.71, 2.97 | the xor |
| `i32.shl` | 2.99, 2.95 | the xor |
| **`i64.shl`** | **30.97, 28.90** | the xor, and an `i64.extend_i32_u` |
| `f64.convert_i32_u` | 10.29, 10.47 | an `f64.add`, which is 6.57 |

Net of what each carries, that is about 2.3 for `i32.mul`, 2.4 for `i32.shl`
and 3.7 for `f64.convert_i32_u`, against the 2.45, 1.95 and 4.73 the table
records. The rows reproduce, which is what says the zeros were the artefact and
not a change in the runtime.

**`i64.shl` does not reproduce so much as persist: about 29 ns against
`i32.shl`'s 2.4, a 12x gap.** It is the last of the i64 constructs the 60-bit
work did not reach, and for a reason: `wrap(64, bsl(A, Sh))` shifts *before* it
masks, so the intermediate is up to 2^126 whatever the answer turns out to be.
Masking first, `(A band (2^64-1 bsr Sh)) bsl Sh`, keeps the intermediate inside
64 bits but needs a bignum literal of its own.

That is a real number and it is not acted on here. The `i64.shr_u` attempt
recorded in `ATTEMPTS.md` was also a correct rewrite of a genuinely masked
path, and it was two to three times slower, because a guarded form stops the
SSA pass doing better than the guard. Anything done to `i64.shl` gets measured
against that expectation, interleaved, before it is believed.

## The bimodality, caught on a bigger guest: 183 major collections against one

`PERF.md` has had "why a run is bimodal rather than uniformly expensive" open
since the tier work. CPython makes it easy to catch, because the run is long
enough to trace: **the first CPython start-up in a fresh emulator costs 34
seconds and every one after it costs 14, and the difference is entirely garbage
collection.**

The guest is CPython 3.12.0 built for `wasm32-wasi`, 25 MB, reading one JSON
line from stdin and writing one back. Decode and validate is 643 ms and
instantiate 554 ms, neither of which moves. What moves is the first request,
which is CPython importing `encodings` and `site`.

Garbage collection traced on the worker process itself, `garbage_collection`
plus `monotonic_timestamp`, three runs in one emulator:

| run | wall | in GC | minor | major | peak heap |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 32,989 ms | **20,575 ms, 62.4%** | 787 | **183** | 242 MB |
| 2 | 13,763 ms | 867 ms, 6.3% | 1129 | **1** | 227 MB |
| 3 | 14,172 ms | 915 ms, 6.5% | 1132 | 1 | 227 MB |

The whole 19-second gap is the 20.6 seconds of collection, and the collection is
183 fullsweeps of a heap that ends at the same size either way. A separate run
with `msacc` and reduction counts says the work is the same: 3.239 G reductions
against 3.149 G, 2.8% apart, and words reclaimed within 1%.

**What it is not**, each ruled out by an experiment rather than an argument:

- **Not per-module lowering, or any cache keyed on the module.** Compiling once
  and sharing the handle across all three runs leaves run 1 at 33.0 seconds.
- **Not the emulator obtaining and faulting in carriers.** Churning several
  gigabytes through the allocator before the first wasm run leaves run 1 at
  35.3 seconds.
- **Not collection count.** The slow run does *fewer* collections, 970 against
  1130. It does more *major* ones.

So the open question is narrower than it was. It is not "collection time
varies": it is why a fresh process in a warm emulator reaches a 227 MB heap
with one fullsweep while the same code in a cold one takes 183. A heap that
grows to 227 MB for a workload whose live data is a linear memory is still the
underlying defect, and the direction in the older entry above stands.

**And it is a trap for every measurement in this file.** A number taken from
the first run in an emulator and a number taken from the fourth are 2.4x apart
on identical work. `benchlib:in_process/1` gives each iteration a fresh
*process*, which is right and is not enough; the emulator is the thing that has
to be stated. Two `rebar3 eunit` runs of the same four cases came out at 16.8
and 61.5 seconds before this was understood.

## `load/1` is 4.6x slower than `compile/1` on a large guest

The section above left the 227 MB process heap as the underlying defect, and
the obvious fix is the one this runtime already implements: `wasm:load/1` puts
the decoded module in `persistent_term`, where reads do not copy and the
collector never scans it. `wasm.erl` says so too, in `load/1`'s own doc: "Use
this rather than `compile/1`."

On CPython that advice is expensive. Same harness, same guest, same three runs
in one emulator, the only difference being which function built the module:

| | `compile/1` | `load/1` |
| --- | ---: | ---: |
| peak process heap | 227 MB | **22 MB** |
| wall, run 1 | 32,989 ms | 33,855 ms |
| wall, run 2 | **13,763 ms** | 66,448 ms |
| wall, run 3 | **14,172 ms** | 64,009 ms |
| in GC, run 2 | 867 ms, 6.3% | 50,434 ms, **75.9%** |
| minor, run 2 | 1,129 | 11,130 |
| major, run 2 | **1** | **5,553** |

**Getting the module off the process heap works, and costs 4.6x.** The heap
does drop by ten times, exactly as the theory says. The collection it was
supposed to save then arrives thirty times over: 5,553 major collections
against one, and three quarters of the run spent collecting.

It also inverts the cold and warm pattern the section above measured. Under
`compile/1` the first run is the slow one and the rest are 2.4x faster; under
`load/1` the first run is the *fast* one at 33.9 seconds and the later ones are
64 to 66.

So the 227 MB heap is not what the time is going on, and "keep the large term
off the process heap" is the right general principle and the wrong fix here.
The mechanism is not established. The per-process lowered-IR cache
(`{wasm_ir, Id, Idx}`) is the first suspect, since it is the one thing that
holds derived data per process and its contents depend on whether the module it
was built from is heap data or a literal.

**Until it is, `load/1`'s doc oversells itself on a large module.** It is right
about what it was written about, which is not paying to decode the same bytes
twice; it is wrong if read as advice for the steady state.

### The mechanism: the decoded module is ballast the collector sizes the heap from

The section above left this open. It is not the module cache, the allocator or
the binary vheap on their own. **The collector sizes a process's heap, and its
binary vheap threshold, from that process's live set, and the decoded module is
live data the hot loop never reads.** On the heap it is ballast that buys a
large heap; off the heap the same churn collects into a small one.

`garbage_collection` trace on the worker, one CPython start-up, medians over
every collection:

| | `compile/1` | `load/1` | `load/1` + `min_heap_size` |
| --- | ---: | ---: | ---: |
| collections | 1,057 | **17,648** | **344** |
| `heap_size` | 5,048,040 | 311,549 | 18,062,236 |
| `old_heap_size` | 24,834,443 | 1,360,290 | 1,310,226 |
| `bin_vheap_block_size` | 3,387,320 | **46,422**, the default | 923,153 |

Read the last two columns together. Under `load/1` the live set is 1.36 M words
against 24.8 M, so every threshold the collector derives from it stays at or
near its default, and the interpreter's 4.8 G words of churn cross that
threshold 17,648 times instead of 1,057. Over half of those are fullsweeps.

**`min_heap_size` gives the ballast back without the live set**: 344
collections, fewer than `compile/1` manages, with an `old_heap_size` still at
1.31 M. The floor is doing exactly what the module was doing by accident.

~~What is not measured yet is the wall time of that third column, cleanly.~~
**Measured**: a CPython worker start goes from 92 s to 17 s with
`capture_min_heap_words` at 2,000,000. See "The same floor on the capture"
below, which is where that setting and the request-side one are recorded.

Two of the measurements on the way to this table were wrong and are worth
recording as traps, because both produced plausible numbers rather than obvious
failures:

- **A node-wide counter for a per-process question.** `erlang:statistics(
  garbage_collection)` counts the whole node, and it reported no change from
  `min_heap_size` while the worker's own collections fell 51x. Trace the
  process.
- **A stale `.beam`.** A three-way comparison returned byte-identical rows for
  all three configurations, which is what a harness that never took the branch
  looks like. Print something that proves the branch was taken: this one now
  prints whether the module is a handle or inline, and the 22 MB peak heap says
  so too.

### The baseline, on an instrument that was proved first

`bench/paths/allocwords.erl` derives one process's allocation from its own
collection trace: `wordsize` summed over the end events between two forced
majors, plus the change in live words. It is proved before use, against a list
of N cons cells retained (which exercises the live-set half) and discarded
(which exercises the reclaimed half), and agrees to 0.0% at N up to four
million. `bench/paths/guestarm.erl` runs the pinned CPython through it.

One start-up plus one request, worker positions reported separately because the
first run in an emulator is not the second:

| | `compile/1` w1 | `compile/1` w2 | `load/1` w1 | `load/1` w2 |
| --- | ---: | ---: | ---: | ---: |
| wall ms | 39,177 | 18,397 | 49,897 | 63,606 |
| **allocated words** | 5,452,429,940 | 5,433,402,532 | 5,446,956,230 | 5,440,531,391 |
| collections | 1,297 | 880 | 18,073 | 17,790 |
| live at end | 23,777,394 | 23,777,394 | 342,430 | 342,430 |

**Allocation is the same to within 0.1% across all four.** The live set differs
by 69x and the collection count by 20x. That is the mechanism above, measured
per process rather than inferred from a node-wide counter, and it is now the
baseline any change is judged against.

**The figure to beat is 5.45 G words, not 4.8 G.** The 4.8 G quoted earlier in
this file came from `erlang:statistics(garbage_collection)`, which counts the
node; it was about 12% low. Every allocation number here from now on comes from
`allocwords`.

### CPython compiles completely, and the tier still never runs it

Before attributing the 5.45 G words, the cheap question: can the compiled tier
take this guest? `bench/paths/coverage.erl` on the pinned CPython:

```
functions                             11448
compilable                            11447  100.0%
over a generator bound                    1
    too_many_locals                       1
```

**One refusal in 11,448**, and it is a generator bound rather than a missing
instruction. `PERF.md` records QuickJS at 1.0x when 93% of its functions compile
and 9.0x at 100%, so on coverage alone this is the best case there is.

The tier still does nothing. With `compile => true, compile_after => 1`:

| | wall w1 | wall w2 | `wasm_jit:counts/0` |
| --- | ---: | ---: | --- |
| tier off | 39,177 | 18,397 | not applicable |
| tier on | 33,825 | 15,493 | `compiled => 0, entered => 0` |

Nothing was compiled and nothing was entered, so the two rows differ by run
position and noise, not by tiering.

**The reason is the adoption point, and `wasm_jit:maybe_adopt/3` states it:**
"what to compile is read from what this process has run and at the start of a
call it has run nothing", so a call that finds nothing resident sets an ask and
interprets, and the module is adopted *on a later call*.

CPython does all of its work in **one** `_start` call. It asks when that call
ends, and there is no later call. That is not special to CPython: it is the
shape of every `wasm32-wasi` command-line program, which is most of what a
toolchain emits. The tier is built for a workload of many calls into a resident
instance, and a `_start` guest is a workload of one.

So coverage is 100% and reachability is zero, for a reason that has nothing to
do with instruction support. Two ways out, neither measured yet: adopt at a
function boundary inside a running call rather than at a call boundary, or let
`wasm_code_cache` carry a profile across runs so a second run adopts at its
first call. The second is what the cache is already for and is the cheaper
experiment.

### A one-call guest can reach generated code, and keep it

The section above found the tier unreachable for a `_start` guest, because
`wasm_jit:maybe_adopt/3` adopts on a *later* call and such a guest has none.
That is true of the call and false of the *instance*. `bench/paths/adopt.erl`
runs one `_start`, watches `wasm_jit:counts/0` until the compiler lands, then
runs a second instance of the same module. QuickJS, one JSON line in and out:

| | cold cache | warm cache |
| --- | ---: | ---: |
| call 1, interpreted | 128 ms | 182 ms |
| time until `compiled` | **150 s** | **1 s** |
| call 2 | **28 ms** | **14 ms** |
| counts after call 2 | `compiled 402, cached 0, entered 1` | `compiled 402, cached 1, entered 1` |

The ask *is* raised by a one-call guest, 402 functions do get compiled, and a
fresh instance adopts them at its first call. `entered => 1` is what says so;
the wall time alone would not.

**And the artifact persists**, which turns 150 seconds into 1. `cached => 1`
is the proof it came off disk.

### The fast layout and the cacheable one were only coupled by a default

`wasm_code_cache:key/6` answers `undefined` for any identity that is not
`{sha256, _}`, and `wasm:compile/1` leaves the identity unset, so nothing it
compiles is ever kept. `wasm:load/1` hashes, and is also the path that puts the
module in `persistent_term` -- which the sections above measured at **4.6x
slower** on CPython, because the collector then sizes the heap for a live set
the hot loop never reads.

That reads like a trap with no way out: the only cacheable path is the slow one.
It is not. `compile/2` already takes the identity, and its doc says why one
would pass it. Passing the content hash gives both halves at once:

```erlang
wasm:compile(Bin, #{identity => {sha256, crypto:hash(sha256, Bin)}})
```

| | cold cache | warm cache |
| --- | ---: | ---: |
| time until `compiled` | 155 s | **0 s** |
| call 2 | 18 ms | 16 ms, `cached => 1, entered => 1` |

Module on the process heap, which is the layout that collects cheaply, and
named by its content, which is what the cache needs. The five milliseconds of
hashing that `compile/2`'s doc declines to spend by default buys a 150 second
compile, once per machine rather than once per emulator.

**Two harness bugs on the way here, both of which read as results.** A second
call in the same process reused the stdin fun's "already sent" flag, so it hit
end of file at once and returned in 19 ms with no reply: a 16x speedup that was
a guest doing nothing, which is why the reply assertion is in the harness. And
an earlier diagnosis that "the ask dies with the process" was wrong:
`wasm:call/3` runs `after_call/2` at depth 0 before the caller moves on.

## Where the words go: an 11-word record, rebuilt once per instruction

The price half of the attribution. `bench/paths/perinstr.erl` gained the same K
against 2K differential on **allocated words**, taken from `allocwords` rather
than the node-wide counter. Interpreter, words per snippet and per instruction:

| snippet | words/snip | words/instr |
| --- | ---: | ---: |
| `nop` | **0.00** | **0.00** |
| `block`, empty | 7.00 | 7.00 |
| `block` x8 nested | 56.00 | 7.00 |
| `local.get` + `drop` | 24.00 | 12.00 |
| `i32.const` + `drop` | 24.00 | 12.00 |
| `i32.add` | 19.00 | 4.75 |
| `i32.mul` | 19.00 | 3.17 |
| `i32.load` | 19.00 | 6.33 |
| `i64.load` | 45.00 | 15.00 |
| `global.set` | 40.00 | 20.00 |
| `call`, empty function | 34.00 | 34.00 |
| `call_indirect` | 67.00 | 33.50 |
| `memory.copy`, 8 B and 1024 B | 55.00 | 13.75 |

**`nop` allocates nothing and everything else allocates about twelve words an
instruction, whatever it computes.** That rules out dispatch, the arithmetic and
the operand stack in one reading: a cons cell is two words, and a push with a
pop costs twenty-four.

`#st{}` has ten fields, so `St#st{stack = S}` allocates **eleven words**, the
tag and ten fields, and the interpreter writes one per instruction. That is the
floor the table is made of. `memory.copy` costing the same for 8 bytes as for
1024 is the same story from the other side: the copy is not on the process heap
and the record update is.

Blocks are cheaper because a control frame is not a whole `#st{}`, and they are
the ones that add up: `PERF.md` records QuickJS entering **132,583,392 blocks**
in a run, which at seven words is 928 M words from `block` alone.

Against the measured 5.45 G words for a CPython start-up, twenty words an
instruction implies about 270 M instructions, which at 35 seconds interpreted is
130 ns each and agrees with the timing table.

**This is the price half only.** The executed histogram keyed by
`{FunctionIndex, OpcodeTag}` is not built yet, so the model does not close to
the 80% the plan requires, and no change should be made on the strength of this
table alone. What it does say is which candidate to price first: not rebuilding
interpreter state per instruction.

### The model closes at 50%, and the missing half is not dispatch at all

Price times frequency, on QuickJS serving one JSON line. The histogram comes
from a throwaway `wasm_exec` whose 123 `run/3` clause heads are renamed and
wrapped by a counting one, so every dispatch is counted and the tail calls are
kept:

| | words |
| --- | ---: |
| measured allocation | 33,128,640 |
| model, 11 a dispatch and 7 a block | 16,660,622 |
| **closure** | **50.3%** |

1,618,706 dispatches over 89 distinct opcodes, `block` the largest single one at
17.69%. The plan's bar is 80%, so by its own rule nothing gets optimised on
this.

**Where the other half is.** Three stages, each a fresh process, each doing
strictly more than the last, so every component is a difference:

| stage | words |
| --- | ---: |
| instantiate only | 137,673 |
| instantiate + one request | 33,138,857 |
| instantiate + two requests | 33,744,447 |
| **marginal second request** | **605,590** |
| **premium paid by the first request** | **32,395,594** |

**A second identical request costs 605 K words against the first request's
33 M.** Ninety-eight per cent of what a `_start` guest allocates is paid once,
and the steady state the dispatch model prices is under two per cent of it.

**What the 32.4 M is, and what it is not.** `_start` is one call that serves
every line and exits, so "two requests" is one start-up serving two, and the
premium is everything the first request pays that the second does not: this
runtime's lazy IR lowering *and* QuickJS parsing `worker.js` and building its
own JS runtime. **This experiment cannot separate those two**, and the earlier
line in this file calling it "lowering" would be wrong. Separating them needs
lowering counted where it happens, in `wasm_instance:body_of/2`.

That reorders the candidates in the plan's step 3. Not rebuilding `#st{}` per
instruction is a real cost and the right target for a long-running guest; for a
one-shot `wasm32-wasi` command, which is most of what a toolchain emits, it is
under two per cent and the one-time path is the whole thing.

### Lowering is 2.7% of a request, and the 39% was the instrument

An earlier version of this section reported lowering at **20,606,076 words,
39.0% of a QuickJS request**, and said lowering allocates twenty-eight words of
garbage per word of IR it keeps. **Both numbers were the measuring instrument.**
They are kept here with the correction because the way they went wrong is the
useful part.

The isolation itself was right: discover which functions a deterministic request
reaches, then on a fresh instance lower exactly those **before the window
opens**, in the same process, because the IR cache is keyed on the instance and
lives in the process dictionary. What was wrong is that the run carried an
instrumented `wasm_instance` whose `body_of/2` called `erts_debug:size/1` on
every lowered body, to report how many words the IR retained. In the cold arm
that call is inside the window. In the pre-lowered arm it is inside the setup,
where nothing is counted. The difference between the arms was therefore mostly
the instrument.

**`erts_debug:size/1` allocates, and not a little.** Ten calls on a
200,000-word list, measured with `allocwords`:

| | |
| --- | ---: |
| term walked | 200,000 words |
| allocated per call | 34,490,334 words |
| **per word of term** | **172 words** |

At 725,535 words of retained IR that is enough to account for the whole
20.6 M, and the "twenty-eight words per word kept" ratio was reading the
instrument's own cost back as the runtime's.

**The clean numbers.** Same harness, same arms, `bench/paths/pyarms.erl`, with
nothing instrumented in the window:

| arm | words |
| --- | ---: |
| cold, lowering inside the window | 28,145,449 |
| pre-lowered, every function lowered in the setup | 27,380,916 |
| **lowering of the reached set** | **764,533, 2.7% of the run** |

Which agrees with the retained figure it was supposed to contradict: 764,533
allocated against 725,535 retained for the same 402 functions. Lowering keeps
almost everything it allocates.

Priced on its own, in a window holding nothing else, all 1530 QuickJS functions
lower for **2,005,901 words** and retain 1,103,338 of them. Transient garbage is
0.8 words per word kept, not 28.

**The old numbers reproduce exactly when the instrumented modules are put
back.** Same `pyarms` arms, `-pa` pointed at the instrumented build:

| arm | clean | instrumented |
| --- | ---: | ---: |
| cold | 28,145,449 | 52,832,905 |
| pre-lowered | 27,380,916 | 32,209,799 |
| difference | 764,533 | 20,623,106 |

against the 20,606,076 the original experiment reported. That is the same
number, so the correction is not a difference of runs.

**The rule this leaves.** A module loaded into the window is part of the
measurement, and `-pa` is enough to make one so. `pyarms` prints `code:which/1`
for `wasm_exec`, `wasm_instance` and `wasm_jit` on every arm for this reason.
Counting instrumentation belongs outside the window or in its own arm, never
inside the one being subtracted from.

`allocwords:measure/3` is still what makes the isolation possible: it runs a
setup in the measured process with tracing off, and opens the window only once
the setup has returned. The first attempt at this experiment put the
pre-lowering inside the measured fun, so both arms paid it and the difference
came out at **4,176 words, 0.0%** -- a confident null produced by a window that
was open too early.

### Where the run goes, so far

Against the clean 28,145,449-word QuickJS request:

| component | words | share | how it was separated |
| --- | ---: | ---: | --- |
| dispatch, `#st{}` at 11 a time | 16.7 M | 59% | executed histogram times measured price |
| lowering, reached set | 0.76 M | 2.7% | pre-lowered outside the window |
| instantiation | 0.13 M | 0.5% | `inwin` arm against `cold` |
| **accounted** | **17.6 M** | **~62%** | |

The correction reorders the ranking it used to support. **Dispatch is the
dominant allocator and lowering is a rounding error next to it**, the reverse of
what this file said before the instrument was taken out of the window. Against
the plan's 80% bar the model is further from closing than the inflated version
appeared to be, and the missing 38% is not yet named.

### CPython: lowering is 0.03% of the run, and the second request is free

The same four arms on CPython 3.12, which is the workload the investigation
started from. Every arm is its own emulator, the reply is asserted, and the
walls are from the untraced repetition because the GC trace itself doubles them.

| arm | allocated | clean wall |
| --- | ---: | ---: |
| cold, one request | 5,447,952,387 | 19,220 ms |
| pre-lowered, all 11,448 functions lowered in the setup | 5,446,176,895 | 23,774 ms |
| two requests to one instance | 5,446,975,427 | 18,963 ms |
| instantiation inside the window | 5,455,801,206 | -- |

Read as differences:

| | words | share of the run |
| --- | ---: | ---: |
| lowering | 1,775,492 | **0.033%** |
| instantiation | 7,848,819 | 0.14% |
| second request | below zero, inside run-to-run noise | **~0%** |

**Lowering every one of CPython's 11,448 functions takes 249 ms and 12,114,304
words**, priced on its own in a window holding nothing else. That is 0.22% of a
run. On the 25 MB guest the whole lazy-lowering design is worth a fifth of one
per cent, and pre-lowering it makes the run *slower*: 23.8 s against 19.2 s,
because the 6.8 M words of IR it retains enlarge the live set every major
collection then has to walk.

**The second request is free.** Two requests allocate what one does, to within
run-to-run noise, and produce both replies. `_start` serves every line, so a
prewarmed instance answers out of a Python interpreter that is already up.
Nothing in the request path is worth optimising; all 5.45 G words are Python
starting.

That is the whole shape of the problem restated: for a `wasm32-wasi` command
guest, essentially everything is start-up, and start-up is the interpreter
executing the guest's own initialisation.

### 383 million dispatches, and the model closes to 78%

`call_count` tracing on `wasm_exec:run/3` counts one CPython request at
**383,284,913 dispatches**. The instrument is a counter in the emulator and not
a wrapper in the module, so unlike the sizing call it does not distort what it
measures: the counted run allocated 5,454,869,254 words against the uncounted
5,447,952,387, a difference of 0.13%.

`trace_pattern/3` needs the module loaded first. On a module the emulator has
not reached yet it matches nothing and answers 0, and `trace_info/2` then reads
`undefined`, so the count comes back missing rather than failing.
`bench/paths/tiered.erl` never hit this because it warms the workload before
setting the pattern.

At the measured 11 words an interpreted operation:

| component | words | share |
| --- | ---: | ---: |
| dispatch, 383,284,913 at 11 | 4,216,134,043 | **77.4%** |
| instantiation | 7,848,819 | 0.14% |
| lowering | 1,775,492 | 0.03% |
| **accounted** | **4,225,758,354** | **77.6%** |

Against the plan's 80% bar that is close and not there. It is also a different
answer from QuickJS, where the same model reaches 62%, and the gap between the
two workloads is itself unexplained.

What it settles is what to do next. Everything that is not the interpreter
running the guest's instructions is under half a per cent: lowering, decoding,
validating, instantiating and the request itself, all of them together, cannot
pay for more than a rounding error of a CPython cold start. The only lever with
the right order of magnitude is not executing those 383 million operations
interpreted.

### The compiled tier refuses CPython, silently, at function 2049

CPython never runs compiled, and the reason is neither the `_start` shape nor
the one function refused for `too_many_locals`. The compilation is attempted,
runs, and **throws**:

    wasm_jit:compile/4 threw {error, {limit, too_many_functions}}

`wasm_core` pre-generates every atom a compiled unit can use, because nothing a
guest supplies may become an atom. `?MAX_FUNS` is **2048**, and its comment says
what it was sized against: "qjs has 1666 compilable functions". One CPython
request reaches **2,333**. `fun_name/1` raises at the 2049th, while `forms/8` is
building the Core Erlang definitions (`wasm_core.erl:521`) and therefore before
`compile:forms/2` is reached at all: the compiler worker is gone within 15
seconds of what would have been a 464-second compile. It fails early, and
`limits/0` exists so that "a caller can refuse before it starts rather than part
way".

What makes it invisible is what happens next. `compiler_loop/0` catches
everything, gives the ask back and exits:

| | |
| --- | --- |
| logged | nothing |
| `wasm_jit:counts()` | unchanged, all zeros |
| next hot call | asks again, and the whole thing repeats |

So a caller sees a compiled tier that is enabled, asks for compilation on every
call, and never reports an error or a compilation. Only an exception trace on
`compile/4` says why.

**A correction, and the trap that caused it.** An earlier version of this
section said the ask does not survive the process that raised it, on the
evidence that a spawned priming process left `workers` at 0 while a surviving
one kept a compiler running. That was wrong twice over. The trace patterns that
were supposed to show `compile/4` being entered had matched **nothing**, because
`erlang:trace_pattern/3` on a module the emulator has not loaded answers 0 and
`trace_info/2` then reads `undefined` -- the same trap this file already records
for the dispatch counter, hit a second time in the same session. And the
difference between the arms was the watch, not the runtime: QuickJS takes 165
seconds to compile, and the failing arm had been given 60. With the patterns
actually set, the spawned arm enters `compile/4` and its compiler is still
running at 45 seconds.

Set the pattern, then check it returned 1. A trace that matches nothing looks
exactly like a runtime that does nothing.

### A fresh instance that adopts before its first `_start` allocates 1.9% as much

QuickJS, same guest and same request, measured the same way. The first arm is
the cold interpreted run; the second is a fresh instance in a fresh process,
after the module has been compiled, entering generated code on its **first and
only** call:

| | cold, interpreted | adopted before `_start` |
| --- | ---: | ---: |
| allocated | 28,145,449 | **532,789** |
| collections | 32 minor, 14 major | 0 minor, 1 major |
| clean wall | 53 ms | **16 ms** |
| `entered` | 0 | **1** |

**98.1% of the allocation is gone**, and the wall with it, 3.3x. The arm is not
readable from the wall alone, which is why `entered` is in the table: it is 1,
so this instance ran generated code on its first call, which is the thing that
was in doubt.

Compiling 402 functions took **165 seconds** and produced a 13.5 MB `.beam`,
written to the on-disk cache. The cost is paid once per module, per runtime and
per OTP version; the second emulator to see that module reads it back.

This is the answer to the allocation question the whole investigation has been
asking. The 5.45 G words CPython allocates are the interpreter executing 383
million operations, and generated code does not allocate them. Nothing else
measured -- lowering, decoding, validation, instantiation, the request itself --
is worth one per cent.

### CPython compiled: 4.9 seconds instead of 19.2, and 94% of the allocation gone

`compile_shards => 4` is enough to get CPython past `?MAX_FUNS`. The split is by
size, so 2,333 functions become four units of a few hundred each and
`fun_name/1` is never asked for a 2049th name. **This needs no change to the
runtime**: it is an existing limit, and the default is one shard.

Fresh instance, fresh process, generated code adopted before its first and only
`_start`:

| | cold, interpreted | adopted, four shards |
| --- | ---: | ---: |
| allocated | 5,447,952,387 | **305,591,745** |
| collections | 1102 minor, 171 major | 47 minor, 24 major |
| GC share of the traced wall | 59.3% | 37.3% |
| clean wall | 19,220 ms | **4,851 ms** |
| `entered` | 0 | **1** |

**94.4% of the allocation is gone and the cold start is 4.0x faster**, on a box
that was at load average 13 for the compiled arm and 9.9 for the interpreted
one, so the wall is if anything pessimistic.

Compiling the 2,333 reached functions took **464 seconds** and wrote a 19.8 MB
`.beam`.

Both guests now say the same thing, and it is the answer the whole
investigation was after: an interpreted `wasm32-wasi` start-up is dominated by
interpreted dispatch, and generated code does not allocate it.

| | QuickJS | CPython |
| --- | ---: | ---: |
| allocation removed | 98.1% | 94.4% |
| wall | 53 ms to 16 ms | 19.2 s to 4.9 s |
| functions compiled | 402 | 2,333 |
| compile time, once | 165 s | 464 s |

### Two shards against four

`ceil(2333 / 2048)` is two, and two is what the automatic policy chooses. Four
was measured first, by hand:

| shards | clean wall | allocated | time to compiled | load during the arm |
| ---: | ---: | ---: | ---: | ---: |
| 2 | 4,813 ms | 259,856,472 | 637 s | 4.73 |
| 4 | 4,851 ms | 305,591,745 | 464 s | 13.24 |

**Two shards allocate 15% less and compile 37% slower.** A call between units
goes through `wasm_exec:shard_call/8` and a call within one does not, so fewer
units means fewer crossings; more units means more of `compile:forms/2` running
at once. The policy optimises the run, because the compile is paid once per node
and the run is paid per instance.

### The fix, and what it measures

Three changes, and only the first is the one anybody would have guessed.

**The refusal was not a value.** `wasm_core:forms/8` already ended in

```erlang
catch
    throw:{limit, _} = L -> {error, L};
    throw:{unsupported, _} = U -> {error, U}
```

and nothing in `src/` ever threw `{limit, _}`: `fun_name/1` and `frame_name/1`
raise with `erlang:error/1`, so that clause was dead and the refusal escaped.
The class was wrong at the boundary, not in the helpers -- `wasm_core_SUITE`
asserts `?assertError` on both and still does -- so the catch matches `error:`
now.

What that looked like on the commit before, on a synthetic module of 2,056
eligible functions:

| | parent | now |
| --- | --- | --- |
| `compile_sync`, first call | **raises `{limit, too_many_functions}` into `wasm:call/3`** | `{ok, [11]}` |
| `counts()` after | all zeros | `compiled => 2056, entered => 1` |
| asynchronous, same module | `compiled => 0`, silence | compiled, entered |

The synchronous arm is the sharper half: a runtime whose rule is that nothing
raises was raising a compiler's internal bound at the embedder, on a call the
interpreter would have answered correctly.

**`auto` never split.** `auto_shards/1` returned 1 whatever it was given, so the
split that keeps a unit under `max_funs` happened only when a caller asked for
it by hand. It is now `ceil(NFuns / max_funs)`, capped at `?MAX_SHARDS`, and 1
for anything that fits -- so a guest that fitted before is bit-identical.

**The bin packing balanced words, not functions.** `bins/2` took the lightest
bin outright. One QuickJS function is 98,191 words, so a word-balanced split
puts it alone and everything else in the bin beside it: a shard count computed
against the bound and a packing free to ignore it is not a bound. It now takes
the lightest bin *that can still take a function*, with the count carried in the
bin so the choice stays one comparison.

**The refusal is visible and paced.** `counts/0` gains `refused`, `failed` and
`crashed`; `diagnostics/0` gives the reasons, normalised to a bounded shape and
kept 64 deep in an ETS ring owned like every other tier table. A refusal leaves
the ask standing rather than releasing it, so the retry interval paces it: on
the parent commit `release_ask/1` set the timestamp to zero and the next hot
call asked again at once, for ever, invisibly.

**What it buys**, both guests through `bench/paths/pyarms.erl` with
`compile_shards` left at `auto`, each arm its own emulator:

| | QuickJS | CPython |
| --- | ---: | ---: |
| shards resident | **1** | **2** |
| `entered` on the first `_start` | 1 | 1 |
| allocated | 554,383 | 282,396,699 |
| clean wall | 14 ms | **3,941 ms** |
| interpreted, for comparison | 53 ms, 28.1 M words | 19,220 ms, 5.45 G words |
| refused / failed / crashed | 0 / 0 / 0 | 0 / 0 / 0 |
| compiled, once | 402 functions, 1 s from cache | 2,333 functions, 609 s |

Against the thresholds fixed before the measurement: CPython at most 6,000 ms
and 300 M words, two shards, QuickJS one shard. All met.

**The regression gate is inconclusive on timing and clean on structure.**
`realbench.erl` on QuickJS, eleven interleaved pairs across two runs in both
orderings, minimum per half: the arms are indistinguishable, and the spread
inside one arm (1,568 to 1,656 ms) is wider than the gap between them. Every
half ran above the protocol's load-average gate of 8 -- this box sat between 9
and 14 throughout -- so no speed claim is made in either direction. The
structural argument is the one that carries: QuickJS reaches 402 functions,
stays in one unit, and never enters `shard_call/8`, and the interpreter's own
path is not touched by any of this.

### The disk cache saves 4% of a sharded compile

Sharding is what gets CPython compiled, and it is also what stops the artifact
being reusable. `wasm_jit:artifact/8` caches a unit only when it is the last in
the chain:

    %% Not cached when it is one of several. The key would have to carry which
    %% module the chain points at next, and a shard set is only reproducible if
    %% the same split falls out of the same workload, which nothing promises.

Four shards, so one is written and three are rebuilt on every emulator. Measured
by running the same arm twice against the same cache directory:

| | cold cache | warm cache |
| --- | ---: | ---: |
| time to compiled | 464 s | **446 s** |
| `cached` | 0 | 1 |
| files in the cache directory | 1 | 1 |

Which makes the on-disk cache worth **4%** here, and the whole 464 seconds is
paid again by every node that runs this guest. For QuickJS, which fits in one
unit, the same cache is worth the entire 165 seconds.

So the two mechanisms that would make a large guest cheap are mutually
exclusive as they stand: a module small enough to cache is one that fits under
`?MAX_FUNS`, and a module that needs sharding to fit cannot be cached.

### Making CPython fit one unit, and the cache that follows

The two mechanisms stopped excluding each other by making the guest fit. The
name pool went from 2048 to **4096**, so CPython's 2,333 executed functions are
one unit rather than two, and a unit that ends its chain is the one
`wasm_jit:artifact/8` will cache.

**What the pool costs**, measured in a clean emulator per arm, separate builds
rather than two pools in one node, `wasm_core` loaded and then `atoms/0` forced:

| | 2048 + 512 | 4096 + 512 | change |
| --- | ---: | ---: | ---: |
| atoms created | 2,881 | 4,929 | +2,048 |
| `erlang:memory(atom)` | +116,592 B | +155,504 B | **+38,912 B** |
| `erlang:memory(atom_used)` | +116,540 B | +155,452 B | +38,912 B |
| `erlang:memory(total)` | +271,768 B | +324,240 B | +52,472 B |
| naming every slot again | 0 further atoms | 0 further atoms | -- |

38 KB of atom memory, node-wide, paid lazily on the first compile. The
alternative was `?MAX_SHARDS`, which reaches the same 16,384 ceiling and cannot
do this job at all: more shards cannot make a 2,333-function set *one* unit, so
it cannot make the artifact cacheable, and it spends code slots, of which the
node has sixteen.

**What one unit buys.** CPython, `auto`, fresh instance entering generated code
on its first `_start`:

| units | allocated | clean wall | time to compiled | load |
| ---: | ---: | ---: | ---: | ---: |
| 4 | 305,591,745 | 4,851 ms | 464 s | 13.24 |
| 2 | 259,856,472 | 4,813 ms | 637 s | 4.73 |
| **1** | **217,071,655** | **3,704 ms** | **1,105 s** | 3.11 |

Monotone, and for the reason the four-shard arm already suggested: a call
between units crosses through `wasm_exec:shard_call/8` and a call inside one
does not. **29% less allocation in one unit than in four**, at the price of a
compile with no parallelism left in it.

**The allocation column is the claim; the wall column is not.** Each row is one
run in its own emulator, not five interleaved pairs in both orderings, so it does
not meet this file's bar for a speed claim and none is made. Allocated words are
what the change is being judged on and they do not care about the load average.
The three configurations cost about 40 minutes of compiling between them, on a
box shared with other work, which is why the protocol was not run; it is the
measurement to add if the wall difference ever has to be relied on.

**And the compile is now paid once per node, not once per start.** A second
emulator against the same cache directory:

| | cold | warm |
| --- | ---: | ---: |
| time to compiled | 1,105 s | **2 s** |
| `cached` | 0 | **1** |
| shards resident | 1 | 1 |
| `entered` on the first `_start` | 1 | 1 |
| clean wall | 3,704 ms | 3,812 ms |

The artifact is an 80 MB `.beam`. That is the item this file listed as open --
"the compile recurs per node" -- closed for this guest, and closed by making it
fit rather than by making the chain cacheable.

**`compile_whole` on CPython does not finish, and the reason is memory.** With
the pool at 4096 the ceiling is 16,384, so CPython's 11,447 eligible functions
are no longer refused: `shard_count/2` asks for three units and the compiler
starts. It was stopped after eleven minutes, not for being slow but for what it
was doing to the box:

| | |
| --- | --- |
| resident | **33 GB**, still climbing, on a 48 GB machine |
| free memory | 66 MB |
| CPU | 0%, so the time was paging and not compiling |
| progress | `compiled => 0` at 600 s, nothing published |

So the option is affordable exactly where `docs/compiled-tier.md` already says it
is -- specification modules of a few functions each -- and the ceiling no longer
refusing a 25 MB guest is not an invitation to point it at one. Compiling what
ran, which is what every default does, is 2,333 functions and 1,105 seconds in
16 GB less than this consumed before it was killed.

Recorded because the alternative is somebody discovering it on a production
node. The ceiling is a bound on names, not a promise that everything under it
compiles.

### `max_depth` did not survive a tier boundary

Two mutually recursive functions, `max_depth => 1000`, one program, three ways of
running it:

| arm | deepest recursion that returns | counters |
| --- | ---: | --- |
| both interpreted | 999 | -- |
| both compiled | 1,000 | `compiled 2, reentered 0` |
| **one compiled, one interpreted** | **99,999**, the search ceiling | `compiled 1, entered 18, reentered 799,994` |

The third row is unbounded recursion for an untrusted guest, bounded only by BEAM
memory. **Four separate breaks**, and the first two are the ones the measurement
found:

1. `call_out/7` reduced the *ceiling* on the way out, and `init_state/4`
   discarded it: with a `?BUDGET` present, which it always is under
   `wasm:call/4`, both the depth and the ceiling come from the budget. Coming
   back, `do_call/4` handed a depth relative to that interpreter run to a check
   against an absolute ceiling. Each round trip started again.
2. `check_depth(Inst, G0#g.d)` validated the *caller's* depth where `enter/5`
   validates the depth of the frame doing the calling. `invoke_fn/4`'s own
   comment says the argument is the caller's, so a generated function's own depth
   is `deeper(G0)`, and compiled code got one frame more than interpreted. That
   is the 1,000 against 999.
3. `indirect_out/9`'s foreign branch ignored its `Depth` entirely, and
   `foreign_call/5` never published the caller's, so **two instances calling each
   other through a shared table evaded the limit the same way**: 8 and 9 frames
   both returned against a limit of 8.
4. Found while fixing the others: the interpreter checks before creating an
   *interpreted* frame and did not before entering a *compiled* one. Generated
   code checks before its own calls, not on entry, so a callee that returned
   without calling sat one frame past the limit unnoticed. The mixed arm bounded
   at 9 where both pure arms bounded at 8.

All four now bound at the same frame. The fix is one helper -- publish the
crossing depth into the budget, restore **only that field** afterwards, `after`
so a trap restores it too. Only that field because the nested run raises fuel
through `publish_fuel/1` and the host-call count through `charge_host_call/1`;
putting the whole tuple back would let a compiled function reset
`max_host_calls` by crossing out and returning.

A per-call `max_depth` still cannot reach generated code, which reads its ceiling
from the instance. Rather than put a process-dictionary read inside
`check_depth/2`, on the compiled call path, `entry/3` refuses compiled entry when
the call overrides it -- the same thing it already does for finite fuel.

**Left open, and named rather than hidden.** A foreign callee that spends fuel
and then throws loses its final fuel value: only `leave/2` publishes, and
`uncaught/1` is `erlang:throw({wasm_exception, Exn})` and nothing else. And
`foreign_call/5` reads the callee's *committed* `#mut{}`, so an A -> B -> A
recursion does not see A's in-flight state, and the exception branch drops
mutations B made before throwing. Neither is visible to a depth test.

### A heap fuse on the compiler cannot be had at a price worth paying

The admission ceiling bounds how many functions a request may contain and says
nothing about how big their bodies are, so an accepted request can still exhaust
a node. The obvious cover is `max_heap_size` with `kill => true` on whatever runs
`compile:forms/2`: an unanticipated guest then dies as one killed compiler, which
this design already handles, instead of as a paging node.

It does not work, and the measurement says why in one line. **`compile:forms/2`
spawns a process of its own and runs everything in it.** A limit set on the
process `wasm_jit` spawns bounds a process that only waits:

| | compile | our process's heap | node RSS |
| --- | ---: | ---: | ---: |
| default, the compiler spawns | **167 s** | **0.34 GB** | 6.19 GB |
| `no_spawn_compiler_process` | **293 s** | **4.16 GB** | 7.01 GB |

QuickJS, one unit, `full`, same box at load 2.5 for both.

The option exists for callers that already own worker processes, which we are,
and with it the growth happens where a fuse can see it: 0.34 GB becomes 4.16 GB.
It also costs **75% more compile time**, and the reason is the mechanism itself.
`compile:forms/2`'s child never collects: it allocates its several gigabytes,
returns the binary and exits, and a dying process frees its heap without a
collection. Doing the work in a process that has to live through it means paying
for those collections.

So the choice is a fuse that sees nothing, or one that costs three quarters of
the compile time again. **Neither ships.** The ceiling lands, and bounding what a
compile may spend stays open with the reason recorded: it is not a matter of
picking a number, it is that the memory is spent in a process nobody but the OTP
compiler can pass flags to.

### The two demo shapes: one the tier can see, one it cannot

`wasm_demo` is the worked example, and running it against this branch answers
two separate questions: whether the depth fix costs the interpreter anything,
and what the tier is worth to the shape a worker runtime actually wants.
`origin/main` (66bee0a) against the branch head (3aee434), interleaved in both
orderings, load average 1.7 to 6.8 throughout.

**The demo as written is unchanged, and it had to be.** One blocking `_start`
per worker, requests through a mailbox, both pinned guests:

| | before | after |
| --- | ---: | ---: |
| js, first request | 282-583 ms | 279-318 ms |
| js, steady, 6 runs x 199 requests (min / med) | 1.175 / 11.36 ms | 1.153 / 11.39 ms |
| py, first request | 32.58-33.46 s | 32.48-32.78 s |
| py, steady, 3 runs x 29 requests (min / med) | 6.12 / 9.23 ms | 5.80 / 7.82 ms |

The sign flips with ordering on every row. None of this branch is on that path:
`do_call/4`'s new depth check is in the `#st{code = {Mod, Gen}}` clause and an
uncompiled instance takes `#st{code = undefined}`; WASI imports are charged by
`charge_host_call/1` and never reach `with_depth/2`; and the new
`multiple_supertypes` check fires only on a declared supertype, which neither
guest has. The demo's own four entry points answer identically on hex 0.2.0,
`origin/main` and this branch.

**And that shape cannot use the tier at all.** With
`compile => true, compile_after => 1` on the instance, both arms answer
`compiled => 0, entered => 0`. `after_call/2` asks at the *end* of an outermost
invocation, because that is when `wasm_instance:executed/1` is full, and the
demo's `_start` is one invocation that blocks in `fd_read` for the worker's
whole life. No option changes it: the worker is structurally outside the tier,
and the fix is a different shape rather than a different setting.

**A fresh instance per request is the shape that reaches it.** Same module, one
JSON line in and one out, `profile => script`:

| QuickJS, `qjs-wasi.wasm` | before | after |
| --- | ---: | ---: |
| interpreted | 98 ms | 98 ms |
| interpreted while the compile runs | ~147 ms | ~147 ms |
| compiled, tail 200 (min / med, 3 pairs) | 57.58 / 60.12 ms | 57.86 / 60.30 ms |
| functions compiled / entries | 410 / 459-471 | 410 / 461-469 |
| the tier lands at request | 420-432 | 422-430 |

Identical, which is the row that had to be checked: `check_depth(deeper(G0))` is
on the compiled call path. The switchover costs nothing visible either. The peak
across it is 159 to 176 ms, against a 98 ms floor and a 147 ms
compile-in-progress rate.

CPython is the same shape and a different order of magnitude. The compile is
long enough that paying for it in 16-second requests wastes an hour, so it is
timed directly through `wasm_jit:await/2` instead:

| CPython 3.12, `python.wasm` | before | after |
| --- | ---: | ---: |
| interpreted, 3 pairs, both orderings (min / med) | 15.15-15.83 / 15.69-16.25 s | 15.53-15.73 / 15.69-15.81 s |
| the request that asks | 28.4-43.1 s | 28.2-44.0 s |
| compile, one unit, `baseline` | did not complete | **567 s** |
| artifact | -- | 72.5 MB |
| functions compiled | -- | 2,332 |
| compiled, per request, n=6 (min / med / max) | -- | **6.19 / 6.22 / 6.51 s** |

**2.5x, and it costs 567 seconds of a core to get.** The same trade QuickJS
makes, an order of magnitude further along: a guest that spends 15.7 seconds
interpreting spends 6.2 compiled, and 91 requests go by before the compile has
paid for itself.

**And the compiler is not free while it runs.** A CPython request measured 15.7
seconds with nothing else happening and **67.5 seconds** with the compile in
flight, at 198% CPU and 4.59 GB resident. On a node serving requests, the
compile is not background in any sense the latency budget recognises.

**The `before` compile did not complete, twice, and nothing on that arm says
why.** Once it died after roughly an hour with the emulator back to 0.13 GB and
no counter moved; once no compiler process appeared under `wasm_jit_sup` at all
for a full hour of waiting. **No causal claim is made**: `before` ran first on
both attempts, so ordering is confounded, and the runs were stopped rather than
repeated in the other order. What the two attempts do show is the diagnostic
gap. `counts/0` on the parent is `#{compiled, entered, cached}` and there is no
`diagnostics/0`, so a compile that dies or is never spawned is indistinguishable
from one still running. The `failed`, `crashed` and `refused` counters and the
diagnostics ring this branch adds are exactly the instrument that was missing,
and finding that out took two hours of watching `compiled => 0`.

**`wasm:compile/1` cannot reach the on-disk cache, and nothing says so.** It
gives the module a fresh `reference()` identity, and both `wasm_jit:key/1` and
`wasm_code_cache:key/6` key on that identity, so `key/6` answers `undefined` and
`artifact/8` never stores. Verified directly: 410 functions compiled, cache
directory empty. Through `wasm:load/1`, which passes the content hash, the same
run writes the artifact and the next start adopts it:

| QuickJS, per request | ms |
| --- | ---: |
| interpreted, `wasm:load/1` | 151 |
| compiled, `wasm:load/1`, cold | 17 |
| compiled, `wasm:load/1`, warm cache (`cached => 1`) | **17** |

Warm is the point rather than the number: it is 17 ms from the first request
instead of from request 425, and the 63 seconds of a core are not paid again.
Interpreted, `wasm:load/1` is *slower* than `wasm:compile/1` by half, 151
against 98 ms and reproducible across three runs each. That is unexplained, is
the same on both arms, and is the measurement to chase if the interpreted path
of a cached module ever matters.

**Found while measuring, and not fixed here.** `wasm_jit:await/2` is spec'd
`-spec await(#inst{}, timeout())` and computes
`erlang:monotonic_time(millisecond) + Timeout`, so the `infinity` its own spec
admits is a `badarith`. Identical on `origin/main`; it predates this branch.

## Owning the compiler worker: the ceiling is free, and the row that killed it does not reproduce

The section above closed with "neither ships", on two measurements: a
`max_heap_size` ceiling on the process `wasm_jit` spawns sees 0.34 GB of a
compile whose node reaches 6.19 GB, and `no_spawn_compiler_process` on that same
coordinator costs 293 s against 167. The first says the ceiling cannot reach the
work. The second says the only option that moves the work is too expensive.

**Neither experiment tried the third shape**: `no_spawn_compiler_process` in a
*fresh, disposable* process of our own, which is the lifecycle OTP's own child
already has. `bench/paths/compileheap.erl` is that arm, beside the other two.

QuickJS, one unit of 10 functions, 385,428 IR words, 17.2 M Core words, `full`,
five samples per arm interleaved in both orderings, load 2.0 to 5.2 throughout,
spread within 20% on every arm. Wall times are from a **second, untraced** run
of each arm, because tracing charges the arms unequally.

| arm | min s | med s | max s | runner MB | worker MB | alloc Mw |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `otp`, as called today | 70.4 | 72.0 | 76.6 | 169.2 | **2054.8** | > 14559.4 |
| `inline`, on the coordinator | 71.8 | 72.7 | 77.2 | 2102.7 | 2102.7 | 14542.4 |
| `child`, a fresh capped process | 71.0 | 71.6 | 74.6 | **141.0** | 2467.8 | 14542.4 |

`beam_lib:md5/1` is identical across all thirty compiles, so the arms did the
same work. The `otp` artifact is 60 bytes smaller than the other two, which is
`no_spawn_compiler_process` landing in the `compile_info` chunk's option list.

**The ceiling costs 0.9%.** `R = child min / otp min = 1.009`, against a gate of
1.10 written before the numbers arrived.

**The 0.34 GB finding reproduces exactly, at a tenth the scale.** A ceiling on
the process `wasm_jit` spawns would watch **141 MB while the compiler spends
2,055 MB**: 6.9%, against the 5.5% the 0.34 / 6.19 GB row records. That is the
whole argument for owning the spawn, and it is not an argument about a number.

### The 293-second row does not reproduce, and that matters more

`inline` is **71.8 s against `otp`'s 70.4**, a 2% difference where
`ATTEMPTS.md` records 75%. This is not the earlier measurement repeated with a
smaller unit and a shrug: the runner in this arm holds the `#inst{}` and the
whole unit IR live across the compile, which is precisely the condition the
larger live set was supposed to explain, and it still costs 2%.

So the plan that produced this harness was **right in its conclusion and wrong
in its mechanism**. It predicted the +75% came from collecting the coordinator's
live set on every pass, and that a fresh child would avoid it. The child is
indeed free, but so is the coordinator, so the live set was never the cause.
What produced 293 s against 167 s on that day is unexplained and is now the
open question rather than the closed one.

Two things follow, and the second is the one to act on. `no_spawn_compiler_process`
carries no intrinsic penalty on this box at this scale, so the option is not the
obstacle it was recorded as being. And the earlier row should be re-run at its
own scale before anyone leans on it again: it is the single measurement standing
between this project and a bounded compile, and it is now the least reproducible
thing in this file.

### What the arms cost to instrument, and what they cannot say

`alloc Mw` is the compiling process's own allocation, from its own collection
trace, over a window a forced major collection closes at each end. **The `otp`
arm cannot have that window**, marked `>`: its compiler is spawned inside
`compile:do_compile/2` and exits with its result, so no closing collection can
be forced and the final live set is unmeasured. The figure is the reclaimed sum
alone and is a floor. `inline` and `child` agree to five digits, 14,542.4 Mw,
which is the estimator agreeing with itself across two different process
topologies.

**294.77 KB allocated per IR word**, over 385,428 words. `src/wasm_jit.erl:95-98`
asserts "11 to 17 KB of allocated peak per IR word on both guests" and cites
nothing, and that figure appears nowhere under `test/audit/`. These are not the
same quantity: this one is total allocation over a whole compile, the comment's
is a peak. Recorded here so the comparison exists. **The comment lost the
number**, in the commit that added "Peak memory per IR word" below, which
measures the peak it was claiming to be about and finds 4.95 to 6.77 KB.

Peaks are **sampled at 50 ms and are lower bounds**, always: a peak between two
samples is invisible, and so is the memory the collector needs while collecting.
Nothing here sizes a ceiling by them.

### Six ways to measure this wrong, all of them found the hard way

Recorded because each one produced a plausible, wrong number rather than an
error, and the next person to instrument a compile will meet them again.

- **`erlang:monotonic_time/1` is negative.** It reads about
  -576,460,751,902 ms on this box, so a sampler seeded at `0` finds
  `Now - Last >= 50` false for the next eighteen thousand years. Every peak
  reads 0.0 MB and the run otherwise looks perfect.
- **A sampler driven by `after` starves exactly where the peak is.** A compile
  floods the tracer's mailbox, every message matches a clause, and the timeout
  never fires while the compile is busiest. Drive it from the clock.
- **`[procs, set_on_spawn]` delivers zero collection events.** A child inherits
  only the flags its parent carries, so the trace needs
  `garbage_collection` too, and `monotonic_timestamp` for the collection time.
- **`monotonic_timestamp` renames the messages.** They become `trace_ts` with a
  timestamp appended, so a spawn is a six-tuple. A harness matching
  `{trace, ...}` matches nothing and silently discovers no compiler.
- **`lists:max([N, undefined])` is `undefined`.** Atoms sort above numbers, so
  one absent measurement discards every present one.
- **`erts_debug:flat_size(Unit)` is not the IR size.** A unit entry carries the
  whole `#fn{}` beside its IR, so budgeting on one and reporting the other
  selected four times the unit it meant to. QuickJS's first eligible function
  alone is 98,191 IR words and 4.4 M words of Core, and its first 402 functions
  by index carry 8.07 M of the module's 12.0 M: function count is the wrong
  handle on a compile whose functions differ by three orders of magnitude.

`compileheap:main("validate")` proves the pid-keyed estimator against a known
allocation in two processes at once, which `allocwords` cannot do because its
own arithmetic assumes the events it pairs come from one process. It agrees to
0.0% at 200 K, 1 M and 3 M words. Run it before believing anything above.

### What shipped, and the decision the gate made for us

`R = 1.009` fell in the plan's `=< 1.10` branch, which had been written to mean
**own the compiler worker unconditionally** rather than only when a ceiling is
configured. So that is what shipped, and the argument is not the ceiling:

| | conditional | unconditional |
| --- | --- | --- |
| ceiling reaches the compiler | when configured | when configured |
| a killed compiler stops OTP's | only when configured | **always** |
| artifact bytes vs the parent | identical when off | 60 bytes, `md5` identical |
| topologies to reason about | two | one |

The orphan is the reason. `compile:forms/2` spawns with `spawn_monitor/1`,
which monitors and does not link, so on the parent commit a compiler killed by
`wasm_jit_sup`'s `brutal_kill` or by `application:stop(wasm)` leaves the OTP
compiler running to completion, holding its own copy of the forms, with nothing
in the tree able to see or stop it. Measured directly: a caller killed 400 ms
into a compile leaves its child alive, and the child is still alive three
seconds later. Making that conditional on an opt-in ceiling would have left the
default path with a defect for no reason but a promise about byte-identical
artifacts, and the artifacts are `beam_lib:md5`-identical anyway.

`compile_max_heap_words` stays **off by default**. There is still no defensible
number: the only bracket is QuickJS's 2.5 GB worker against CPython's 33 GB
pathology, with CPython's *legitimate* 2,333-function compile somewhere between
them, and a ceiling low enough to catch the second would refuse the third.
`kill => true` is destructive and belongs to the embedder.

### The orphan case is the fourth vacuous test this project has caught

It passed on the parent commit three times, for three different reasons, before
it was made to fail there. Recorded because every one of them is a way to write
a lifetime test that proves nothing.

1. **It failed on the parent for the wrong reason**: `undef` on a helper calling
   `wasm_code_slots:observe_config/1`, which the parent does not have. A failure
   in the harness looks exactly like a failure in the runtime.
2. **It found our own coordinator instead of OTP's child.** A process *waiting*
   in `compile:do_compile/2`'s receive has `compile` frames in its stacktrace
   just as the process doing the work does. Killing the coordinator then
   satisfied "no compiler is running".
3. **The detector flickered.** Testing "is any process currently inside the
   compiler" samples a stacktrace against a handful of module names, and a
   compiler moves between passes constantly. A live orphan read as present, and
   one millisecond later as gone. The fix is to catch the pid once and then ask
   `is_process_alive/1`, which has no such gap.

And a fourth, in the fix rather than the test: the reaper was spawned as
`spawn(fun () -> reap(Owner, self()) end)`, where `self()` is the *reaper's* pid.
It monitored itself, killed itself when the owner died, and left the compiler it
exists to stop running to completion. The case caught it.

## The other half of the bound: one budget the whole node draws on

The heap ceiling bounds one compiler. The slot pool allows sixteen, and sixteen
compilers each under a ceiling is not a bound on the node: `?MAX_COMPILE_FUNS`
is per request, `compile_max_heap_words` is per process, and neither says what
may be in flight at once. `src/wasm_jit.erl:448` has said so all along, in its
own words: "Nothing bounds the number of compilers except the sixteen slots."

`compile_budget_words` was that bound, in IR words. **It was replaced**: see
"Peak memory per IR word" below for why a predicted quantity could not be one,
and the key is now `compile_budget_heap_words`, counting the ceiling each
compile is held to. A request that does not fit is **refused**, so the guest interprets and
asks again at the next hot call, and `wasm_jit:diagnostics/0` says
`{limit, {compile_budget, Words}}`.

Three decisions worth their reasons.

**Refuse, never queue.** A caller that waited would be holding the unit IR it
was admitted to compile for the whole wait, which is the memory the budget
exists to bound. Refusing gives it back at once and the ask's own retry interval
paces the next attempt.

**A request larger than the whole budget is still admitted, when nothing else is
out.** Otherwise a budget set below one guest's hot set refuses every compile
there is, for ever, and a configuration mistake becomes a silent permanent
outage. The bound is on *concurrency of large compiles*, not on their size;
size is what the admission ceiling and the heap ceiling are for.

**The reservation is monitored, not just wrapped in an `after`.** `admitted/9`
gives the words back however the build ends, including a trap on the way out.
It cannot give them back for a compiler that is *killed*, which is the ordinary
case here: `wasm_jit_sup` kills brutally and the heap ceiling kills untrappably.
`wasm_code_slots` monitors the holder, so a killed compiler returns its words
without anything having to notice.

Off by default, for the same reason the ceiling is: there is no number right for
every deployment, and the failure mode of a wrong one is a tier that quietly
stops compiling.

### Two ways this test passed while proving nothing

Both found by running it against the parent commit, and both are the same trap
in different clothes.

- **The same module twice contends for the slot, not the budget.** The second
  caller finds it already `loading` and answers `retry` before admission is ever
  reached, so the case passed with the budget doing nothing. It takes two
  distinct modules to make them contend for the budget at all.
- **`undef` on a helper is not a differential.** Waiting on
  `wasm_code_slots:budget/0` makes the case fail on any commit that lacks the
  function, which is a failure indistinguishable from the one a present but
  broken bound would produce. Guarded, the case reaches its real assertion and
  fails on the parent at `refused() >= 1`, which is the defect.

## Compiling on another node is 0.5%, and the helper needs none of our code

The plan for a separate compiler OS process assumed the crossing was the
problem: "Sending Core forms over distribution encodes a multi-GB term, which is
worse than the compile; the viable variant sends the module bytes and the wanted
index list." That is wrong, and it was wrong in the direction that matters.

QuickJS, `full`, two unit sizes, on the box that compiled them:

| unit | Core words | `term_to_binary` | `binary_to_term` | compile | crossing |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 function, 98 K IR words | 4.4 M | 0.04 s, 12.8 MB | 0.05 s | 19.27 s | **0.5%** |
| 10 functions, 385 K IR words | 17.2 M | 0.16 s, 51.5 MB | 0.24 s | 79.11 s | **0.5%** |

The ratio holds because encoding is linear in the term and compiling is worse
than linear, so it only improves with size. A 17.2 M word Core is 138 MB in
memory and 51.5 MB on the wire, and distribution moves 128 MB in 528 ms, so the
whole round trip is under a second against a compile of eighty.

### The helper is a bare OTP node

Proved rather than assumed. A `peer` started with `-pa /tmp` and no `wasm` ebin
at all:

```
peer start         0.16 s
peer has wasm_core  non_existing
remote compile     19.81 s, beam 1.9 MB      (19.27 s locally)
md5 identical      true
bytes identical    true
```

`wasm_core:forms/8` answers a `cerl:c_module()`, which is ordinary OTP terms;
the wasm-specific part of generated code is atoms naming `wasm_exec` functions
that are resolved when the artifact is *loaded*, back on the application node.
So the helper needs `compile` and nothing else, and the artifact comes back byte
identical.

Three of the four costs the plan listed for this path therefore do not exist: no
compact versioned request format, no `wasm_core` on the helper, and no
erlang_wasm `?ABI` to keep in step. What remains is an OTP version match, since
the Core representation is explicitly undocumented and free to change between
releases, and the operational cost of a second VM.

**This is not an argument for building it.** It is an argument that if the
requirement ever becomes "an adversarial compile must not take down the serving
node", the path there is much shorter than it looked: ship the Core, get a
`.beam` back, and put the helper in a cgroup. The bounds that shipped are
in-VM and cannot cover allocator memory, RSS or paging, which is what actually
happened to CPython at 33 GB.

## The aggregate bound belongs in the VM, and the entry above oversold the OS

The section on compiling out of process ended by saying the in-VM bounds "cover
process heap, not allocator memory, RSS or paging". That is true as far as it
goes and it framed the question wrongly: it implied the OS is needed to *measure*
a compile, and it treated RSS as the quantity to bound. Neither survives
measurement.

**The compiler's memory is process memory, because it is compiling to BEAM.**
The OTP compiler allocates ordinary terms on process heaps. It has no arena, no
NIF and no off-heap store, so what we want to bound is already denominated in a
quantity the VM counts per process and can attribute to an owner. HotSpot had to
build arena accounting into C2 to get this; `process_info(P, memory)` is it.

Summing over the compile team, against the node, QuickJS units, teams traced
with `set_on_spawn` so nothing is assumed:

| | 1 compile | 4 concurrent |
| --- | ---: | ---: |
| sum of the compile team | 511.5 MB (3 procs) | 2095.3 MB (12 procs) |
| `erlang:memory(processes)` | 529.6 | 2248.7 |
| `erlang:memory(binary)` | **4.5** | **5.6** |
| `erlang:memory(total)` | 609.1 | 2328.1 |
| OS RSS | 1061.2 | 2215.1 |
| **team / (total - baseline)** | **101.7%** | **94.3%** |

And the residual is not hiding anywhere. At the instant node process memory
peaks, the largest process *outside* the team is **4.7 MB**, the test's own main
process, followed by `code_server` at 0.7 MB. There is nowhere else for a
compiler's memory to be.

**RSS is the worse instrument, not the better one.** At one compile it read
twice the team, entirely from allocator carriers the emulator retains from
earlier work: memory no compile caused, that killing a compile does not return.
A cap on RSS refuses compiles for somebody else's garbage. At four compiles the
two nearly agree (94.6%), which is the coincidence, not the rule.

**Sampling is free.** One aggregate sample costs 2.4 us over 3 processes,
11.1 us over 12, 34.9 us over 48, so a 100 ms sampler is 0.01% of a core at the
largest team the slot pool allows. Reading a process that is collecting hard is
stable: 300 reads during continuous churn returned no `undefined` and moved
between 0.9 and 1.7 MB, which is the quantity itself changing across
collections. A transient under-read delays a kill; it does not cause a wrong
one.

### What this changes

`compile_budget_words` admitted on *predicted* cost, in IR words, which was
chosen because it was the only quantity available before the work began.
**Neither prediction nor sampling survived measurement.** The predictor's
constant spans 4.95 to 6.77 KB per IR word on one guest by estimator choice
alone, and a sampler cannot be made precise at any interval. What shipped
instead reserves the per-compiler ceiling, so the aggregate is a sum of
quantities the VM enforces at every collection: no constant, no timer, no OS
dependency, and identical on every platform, which `memory.max` and Job Objects
are not.

What the VM still cannot do is stop the operating system paging once memory is
committed, which is what actually happened to CPython at 33 GB. But that is an
argument for refusing earlier and killing sooner, both of which the numbers
above make possible, and not for moving the compiler out of the node to find out
how big it is.

## The tier through a per-request worker, QuickJS

Load average 10.7 to 15.5, which is high for this box; `bench/paths/README.md`
warns it swings between 4 and 84, so treat these as an order of magnitude
rather than a measurement. Taken while building `wasm_worker_lang_SUITE`,
because a case that waits for the tier has to wait for the right number.

One `script_worker` over `qjs_adapter`, `script_v1.combined`, one instance per
request, the same trivial script each time:

| | |
| --- | --- |
| first request, cold module cache | 530 ms |
| steady state, interpreted | 200-215 ms |
| requests before `entered` moved | **353** |
| wall clock to that point | **76.2 s** |
| functions compiled at that point | 326 |

`PERF.md:4354-4357` records the tier landing at request 420-432 for a
synthetic per-request loop, so 353 is the same phenomenon at the same scale.

**The tier advances with calls, not with time.** `wasm_jit:after_call/2` asks
at the end of an outermost invocation, so a case that ran eight requests and
then slept for twenty seconds saw nothing and would have gone in as "the tier
does not enter". It has to keep making requests.

**Fuel and the tier are exclusive, and the failure is silent.**
`wasm_jit:entry/3` enables generated code only when fuel is `infinity`, so a
host that sets `compile => true` and keeps `wasm_limits:untrusted/0`'s ceiling
gets the interpreter with no error anywhere. Asserted over the same 500-request
span, because a shorter run is silent whether the tier is off or merely slow.

## The switchover a worker host sees, per cache arm

`bench/paths/workerbench.erl`. Nothing here prices a path inside the runtime:
it times a request arriving at a `script_worker`, an instance being made for
it, and the latency changing under the host when generated code lands.

**Load average checked first**, and recorded beside every arm below. This box
swings between 4 and 84, and an arm taken at 20 is in here only as the reason a
second one was taken.

### The null experiment

Two identical arms, QuickJS, `metered`, 60 requests, load average 3.4 at start:

| | minimum | median |
| --- | ---: | ---: |
| run 1 | 153.6 ms | 202.8 ms |
| run 2 | 129.0 ms | 194.2 ms |

**16% apart on the minimum.** Nothing below that can be claimed from this
setup, which is what makes the tier numbers below worth printing: they are a
factor of five, not a percentage.

### QuickJS, `compiled`, three cache arms

500 requests each, two rounds, interleaved, minimums taken. Load average 3.0 to
7.2 at start.

| arm | `code_cache_dir` | entered at request | before | after | `cached` |
| --- | --- | ---: | ---: | ---: | ---: |
| adoption | unset | 363, 353 | 113.0, 130.6 ms | 26.8, 29.1 ms | 0 |
| cold | empty | 360, 351 | 138.7, 159.5 ms | 27.8, 26.9 ms | 0 |
| warm | populated | **3, 9** | -- | 26.8, 26.3 ms | **1** |

Three findings, in order of how much they change what a host should do.

**The warm arm is the whole difference**, and it is not a latency difference:
the steady state is the same 26 to 29 ms in all three. What changes is *when*,
and it changes by two orders of magnitude, from request 351-363 to request 3-9.
A host that restarts without a populated `code_cache_dir` pays the interpreted
rate for its first several hundred requests, every time.

**`cached => 1` appears on the warm arm and only there**, which is what
distinguishes it. A wall time alone would not: the adoption and cold arms are
indistinguishable by latency, because within one node run nothing has been
written to disk yet for the cache to be credited with.

**The compiled steady state is about 4.7x**, 130 ms to 27.5 ms, well clear of
the 16% floor. `PERF.md:4405-4409` records 151 ms to 17 ms for a synthetic
per-request loop; this is the same phenomenon with a worker's staging, JSON and
bootstrap in the path.

The peak during the transition is 1.47 to 1.56 s, against a 130 ms floor.

### CPython, and what could not be measured

Four rounds of each configuration, interleaved in both orderings, four requests
each. Load average 2.9 to 8.2.

| | minimum of minimums | spread within the arm |
| --- | ---: | ---: |
| `metered`, fuel 4e9 | 53.9 s | **41%** |
| `compiled`, fuel `infinity` | 53.1 s | **33%** |

**The two arms are 1.5% apart and each one varies by a third**, so this
experiment cannot see a difference between them and none is claimed.

That matters because a single pair of runs earlier said something else. One
measurement with `fuel => infinity` came out at 48 s and one with a finite
ceiling at 85 s, and "metering costs 75% on CPython" was very nearly written
down. It is not supported: interleaved and repeated, the minimums are 53.9 and
53.1. The rule that caught it is the one in `bench/paths/README.md`, and this
is what it is for.

**The tier was never reached.** Six requests against the 351 to 363 QuickJS
needed, and at ~55 s each that is five and a half hours before the first
generated code, plus the 567 s compile recorded at `PERF.md:4370-4374`. The
`compiled` CPython worker path is therefore **not measured**, and the arithmetic
rather than an opinion is why.

### The gate

A CPython request through a worker costs **53 to 76 seconds**. The plan set the
bar at "6.2 s is not a worker"; this is an order of magnitude past that, in the
configuration a host would actually run.

So initialized runtime snapshots are justified by the number, and the number is
written down here rather than asserted. The reactor that was missing when this
was written now exists for JavaScript, and the section below has what it
bought. CPython's is still a build-toolchain task.

## What the snapshot lease costs on the call path

`bench/paths/realbench.erl`, QuickJS, ten interleaved pairs in both orderings,
three runs each, load average 4.1 to 7.5 at the start and 5.0 at the end.
Baseline is the commit before the leases; the candidate is the same tree with
them.

| | minimum | median |
| --- | ---: | ---: |
| before | 1471.6 ms | 1681.1 ms |
| after | 1469.5 ms | 1647.2 ms |

**0.1% on the minimum, against a 23% spread inside the baseline arm alone.**
The change is free at this resolution, which is what the threshold asked: a
branch on an instance field was not to be assumed free, and three changes to
this path have cost about 70% while a synthetic loop measured nothing.

It is free by construction rather than by luck. The lease is taken at the
**outermost** invocation only, and an ordinary instance's `#inst.leases` is
`undefined`, so the whole cost is one tuple element read and one comparison per
outermost call. A nested call short-circuits on the depth test before reaching
it. Putting the flag in `#inst.limits` would have made it a map lookup, and
allocating the counters for every instance would have put an allocation on the
instantiation path that `pathbench inst_small` watches.

## What a snapshot buys a JavaScript worker

The measurement Phase 6 was gated on, for the guest that has a reactor. Two
adapters over the same profile, the same tenant source and the same context,
through `script_worker:run/2`: `qjs_adapter` starts the engine inside every
request, `qjs_reactor_adapter` restores an image captured once at
`start_link/2`.

Load average 8.99 before the run and 7.91 after. Six five-request arms in both
orderings, interleaved, minimums taken.

| arm | minimum | median |
| --- | ---: | ---: |
| command: engine started per request | 173.4 ms | 178.1 ms |
| reactor: restored from an image | 28.5 ms | 39.7 ms |

**6.1x on the minimum.** The null experiment is what says that can be believed:
the reactor arm against itself, same protocol, is **28.1 ms against 33.6 and
33.8 ms, 0.6% apart**, so two identical arms differ by half a percent where the
effect is six hundred.

Where it goes, from the same artifact outside the worker (load average 5.07):
instantiate 10.4 ms, `init()` 60.6 ms, capture 2.4 ms for a 393,216-byte image,
restore 6.6 ms. So a restore replaces a 71 ms start with a 7 ms copy, and the
rest of the request is unchanged.

Capturing costs one `init()` at `start_link/2`, which measured 579 ms for the
whole start including loading and validating a 1.3 MB module. It is paid once
per worker, not once per request, which is the entire point.

**This does not transfer to CPython**, and nothing here should be read as
predicting it. QuickJS starts in 71 ms and CPython takes 53 to 76 **seconds**
through a worker; the shape of the win is the same and its size is not
measurable until that reactor is built.

## What a snapshot buys a CPython worker

The other half of the gate, for the guest the gate was about. Two adapters over
the same profile, the same tenant source and context, through
`script_worker:run/2`: `py_adapter` starts CPython inside every request,
`py_reactor_adapter` restores an image captured once at `start_link/2`.

Load average 3.80 before the run and 3.30 after. Two-request arms in both
orderings, interleaved, minimums taken. The arms are short because a command
request costs a minute and the effect is not subtle.

| arm | minimum | every run |
| --- | ---: | --- |
| command: interpreter started per request | 65,856 ms | 65.9, 87.3, 90.3, 90.6 s |
| reactor: restored from an image | 919 ms | 919, 925, 963, 975 ms |

**71.7x on the minimum**, and the null experiment is what says that can be
believed: the reactor arm against itself is **924 ms against 924 ms**, the same
number to the millisecond, where the effect is a factor of seventy.

Where a restored request goes, from the same artifact outside the worker:
restore 615 ms of a 41,943,040-byte image, `handle()` 330 ms. Most of a request
is now copying 40 MB of interpreter, which is the thing to attack next if this
is ever not fast enough.

What it costs: `init()` is **83 to 90 seconds**, and a worker pays it once at
`start_link/2` rather than once per request. That is past the 60 s
`capture_timeout` default, so a CPython host raises it knowingly like every
other ceiling this guest needs. `PYTHON.md` has the rest.

### The gate, answered

The section above set the bar at "53 to 76 s is not a worker". A request is now
**0.92 s**, and the plan's Phase 6 is what closed the gap. That is the
justification it was gated on, measured rather than asserted, for both guests
that have a reactor:

| guest | per request, command | per request, restored |
| --- | ---: | ---: |
| QuickJS | 173.4 ms | 28.5 ms |
| CPython | 65,856 ms | 919 ms, and 351 ms after the table fix below |

## What a restored table cost, and what the memory runs did not

Two changes to the restore path, measured separately because they turned out to
matter by wildly different amounts. Interleaved in both orderings, minimums
taken, load average 7.94 before and 11.65 after.

### Writing a restored table once

`restore_tables/4` called `wasm_table:set/3` per element, and each of those is
an `array:set` plus a whole-array `wasm_engine:table_put` plus a version bump.
CPython's indirect function table is large, so a restore was thousands of
whole-array writes. `wasm_table:init/3` folds the list and stores once.

A CPython request through `script_worker:run/2`, six requests per arm:

| arm | minimum | every run |
| --- | ---: | --- |
| as shipped | 890 ms | 890 to 918 |
| one table write | 351 ms | 351 to 402 |

**2.5x**, and the arms do not overlap: the worst fixed run is 402 ms against a
best unfixed of 890. The null experiment is each arm against itself, 898 vs 890
and 351 vs 353, so **0.6 to 0.9%** where the effect is 150%.

This also corrects the 919 ms recorded above for a CPython request. That number
was right for the code that produced it; the cost was a table being written
back once per element, and it is 351 ms now.

### Keeping only the non-zero runs of a memory

A started CPython is 41,943,040 bytes of which 88.5% is zero, so an image kept
37 MB of nothing and wrote it back on every restore. Capture keeps the non-zero
runs; restore writes those and **fills the gaps**, because a fresh instance is
not zero -- `wasm_instance:new/3` applies the module's active data segments
before a restore sees it.

| | retained | restore, in isolation |
| --- | ---: | ---: |
| whole memories | 41,943,040 bytes | 46.8 ms |
| runs and fills | 7,417,000 bytes | 41.3 ms |

**5.7x less held, and 12% off a restore measured on its own** -- which does
**not** show at the worker level: 348 ms against 344 ms for a whole request,
inside the noise. The restore is 41 ms of a 351 ms request, so a 6 ms saving
was never going to be visible there.

So the memory change earns its place on what an image *holds*, not on what a
request costs, and `max_snapshot_bytes` now admits about six times as many
images for the same ceiling. Saying it made requests faster would not survive
the measurement.

### QuickJS sees neither

0.7 to 0.9 ms to restore, in both arms, on an image of 393 KB against 211 KB.
Nothing here is worth anything to a guest whose whole image fits in a few
hundred kilobytes, which is the useful half of measuring two guests.

## A third language, and what it cost to add

Lua 5.4 through the same profile, added after the kernel, the profile and the
snapshot mechanism were written. Load average 8.29 before and 7.95 after, five
workers, ten requests each, minimums taken:

| guest | worker start | a request | image retained |
| --- | ---: | ---: | ---: |
| Lua | 75 ms | 25 ms | 77,280 bytes |
| QuickJS | 579 ms | 28.5 ms | 211,064 bytes |
| CPython | 91,927 ms | 351 ms | 7,417,000 bytes |

**The two QuickJS figures did not reproduce** when the whole set was taken
again on merged `main`: 228 ms to start and 46 ms a request. Lua and CPython
reproduced to the millisecond. See the re-measurement at the end of this file
for what was checked and what it could not be pinned on; read this row as an
order of magnitude.

Three orders of magnitude between the start times and two between the images,
which is the span the mechanism now has evidence over rather than an argument.

**What adding it cost the runtime: nothing.** The kit's 30 cases passed
unmodified on the first run. No kernel change, no profile change, no change to
capture or restore, no new capability, no format concession. The acceptance
rule in `docs/worker-contract.md` asks for exactly that, and this is the first
time it has been met by a language the code was not designed around.

**What it cost the guest: two build flags**, both about `longjmp`.
`-mllvm -wasm-enable-sjlj` and, the one that is not optional,
`-mllvm -wasm-use-legacy-eh=false` -- LLVM still emits the superseded
exception-handling encoding by default and this runtime implements the
standardised one, so without it the module fails to load on opcode 6.
`test/fixtures/lang/LUA.md` has it, because anything unwinding with `longjmp`
will meet the same thing.

## What a filed image is worth

`application:set_env(wasm, snapshot_dir, Dir)` and a worker reads its image
instead of running `init()`. A CPython worker, load average 13.83 before the
run and 5.31 after, each arm one worker start followed by one request:

| | |
| --- | ---: |
| cold: captured, then filed | 104,093 ms |
| warm: read from the file | **998 ms**, and 1002, 1007 |
| the store switched off | 102,870 ms |
| the file | 2,717,634 bytes |

**104x**, and the off arm is what says the saving is the file rather than
anything else warming up: with `snapshot_dir` unset the start is 102,870 ms,
indistinguishable from cold.

2.7 MB of file for an image covering 41.9 MB of address space, which is the
runs and zlib together.

### Against the only published number for the same technique

Cloudflare report **1.027 s** mean cold start for a Python Worker loading
httpx, fastapi and pydantic, against about 10 s unsnapshotted. This is 998 ms
for an interpreter plus `json`, `importlib` and `sys`.

Those are not the same benchmark and the systems have nothing in common: theirs
is Pyodide under V8 in production, ours is one machine with one guest. What the
comparison is good for is the order of magnitude, and the order of magnitude
now matches. What does **not** match is the per-request cost, and the reason is
architectural rather than incidental: they reuse the isolate and we build a
fresh instance per request, on purpose, because that is the only isolation
boundary `docs/worker.md` is willing to claim.
## Peak memory per IR word, and why the estimator matters more than the guest

Measured to decide whether an aggregate compile budget could be *predicted*
from a unit's IR words. It cannot, and this section is why.

QuickJS, `full`, one compile at a time, team traced with `set_on_spawn` and the
**maximum of the summed team** sampled at 100 ms:

| IR words | functions | peak team MB | KB per IR word | compile s |
| ---: | ---: | ---: | ---: | ---: |
| 98,191 | 1 | 509.9 | **5.32** | 27.2 |
| 159,745 | 2 | 892.2 | **5.72** | 39.7 |
| 385,428 | 10 | 1862.6 | **4.95** | 87.6 |

Across a 4x range of unit sizes that looks like a stable constant, and taken
alone it would justify predicting memory from IR words.

**It is not stable, and the tree already said so.** The `child` row of the
three-arm table above records the same 385,428-word unit at runner 141.0 MB plus
worker 2467.8 MB, which is **6.77 KB per IR word** against 4.95 here: 37% apart
on the same guest, the same unit and the same box. The difference is entirely
the estimator. That table sums each process's *own* maximum, which is an upper
bound on the maximum of the sum, because the two peaks need not coincide. This
one samples the sum.

The harness's own header table gives a third point at 1 function, 53.6 + 477.8
= 531.4 MB or **5.41 KB/word**, which agrees with 5.32 here. So the two
estimators agree at one function and diverge by 37% at ten, which is the shape
you would expect: the more processes, the less their peaks coincide.

**So the honest range is 4.95 to 6.77 KB per IR word on one guest by estimator
choice alone**, before any second guest is considered. `src/wasm_jit.erl` used
to assert "11 to 17 KB of allocated peak per IR word on both guests" with no
source anywhere in this file; that comment is corrected in the same commit as
this section, because it is a third quantity again (allocation over a whole
compile, not peak) and 2 to 3 times either of these.

A factor of three is not a basis for a bound. This is why the compile budget
reserves the *ceiling*, which the VM enforces, rather than a prediction, which
nothing does.

## Sampling cannot bound a compile, at any interval

The obvious way to enforce an aggregate is to sample the team and kill past a
threshold. It does not work, and the reason is not the sampling rate.

Same unit, same guest, one compile, largest increase between two consecutive
samples:

| interval | peak MB | largest jump between samples |
| ---: | ---: | ---: |
| 100 ms | 509.9 | **185.0 MB** |
| 10 ms | 510.0 | **185.0 MB** |

**Identical at both intervals**, to the tenth of a megabyte, with the same peak.
So it is not an allocation rate that a faster sampler would resolve: it is one
BEAM heap resize at a collection, roughly doubling a process's heap in a single
event that no sampler can subdivide. A tenfold faster sampler buys nothing.

The consequence for any design: a sampled threshold `T` guarantees
`T + 185 MB` per process, and the slot pool allows sixteen, so `T + 2.96 GB` on
a node. `max_heap_size` has no such gap, because the VM checks it *inside* the
collection before committing the new heap. Enforcement belongs there, and
admission belongs before the memory is spent. Sampling belongs in neither.

## The worker numbers, re-measured after both merges

Everything above was measured while the work was being built. This is the same
set taken again on merged `main`, which now carries the compile-budget work as
well. All arms in **one** VM, interleaved, both orderings, minimums taken.
Load average 4.36 before and 5.33 after on the one-minute figure -- and **16 to
17 on the fifteen-minute figure**, which matters below.

| arm | start | a request | recorded before | |
| --- | ---: | ---: | ---: | --- |
| Lua | 76 ms | **25 ms** | 25 ms | reproduces |
| CPython, reactor | 91,091 ms | **351 ms** | 351 ms | reproduces |
| QuickJS, command | 234 ms | **190 ms** | 173.4 ms | +10% |
| QuickJS, reactor | 228 ms | **46 ms** | 28.5 ms | **+61%** |
| CPython, command | 1,228 ms | **86,608 ms** | 65,856 ms | +31% |

And the one the whole on-disk piece exists for, measured separately because it
needs a directory configured. Load average 4.24 before and 6.25 after:

| CPython worker start | | recorded before | |
| --- | ---: | ---: | --- |
| captured, then filed | 97,108 ms | 104,093 ms | |
| **read from the file** | **908 ms** | 998 ms | reproduces |
| with the store switched off | 101,667 ms | 102,870 ms | reproduces |
| the file | 2,718,389 bytes | 2,717,634 bytes | |

So the headline holds: a CPython worker starts in **under a second** from a
2.7 MB file against a hundred seconds capturing, and the off arm still says the
saving is the file rather than anything else warming up.

Spreads inside each arm are tight -- QuickJS reactor ran 47, 48, 47, 46 -- so
these are what the box does today.

### What moved, and what I could not pin it on

The two that reproduce to the millisecond are real reproductions, not luck, and
they bracket the range: the smallest guest and the largest.

The three that moved are all **older** measurements and all moved the same way.
Things I checked, none of which explains it:

- **It is not the compile-budget work.** Measured either side of that merge,
  interleaved: 48 ms against 47 ms for the QuickJS reactor. Flat.

  **But note what that does and does not establish.** Both points are *after*
  every change that could have caused the drift: the 28.5 ms predates the
  snapshot work, and the intermediate commits were squashed before anyone
  thought to bisect them. So "not attributable to any commit" -- which an
  earlier version of this section came close to saying -- claims more than was
  checked. What is established is that the compile-budget merge did not do it.
- **It is not the restore.** That got *faster*: 6.2 ms to **1.0 ms** for
  QuickJS, which is the memory-runs change paying off on a small image after
  all.
- **It is not kernel overhead.** A worker request with `fake_reactor_adapter`,
  which stages nothing and imports no WASI, is **0.9 ms** median over forty.

So for QuickJS a request is 1.0 ms of restore plus 20.6 ms of `handle` plus
0.9 ms of kernel, and the worker measures 46. **Where the rest goes was guessed
at here and the guess was wrong**; see the section below, which measures it.

**The most likely cause of the drift is the box**, and `bench/paths/README.md`
is explicit that this one swings between 4 and 84. The fifteen-minute load was
16 to 17 across today's runs against 7 to 8 when the originals were taken, and
the one-minute figure being settled is not the same thing. I have not proved
that, and the way to settle it is to take the set again on a quiet machine
rather than to argue about it here.

**What is safe to say**: Lua at 25 ms, CPython at 351 ms a request and 908 ms
to start from a file are solid, and the restore path is 6x better than recorded
for a small image. The two QuickJS figures and the CPython command figure
should be read as the order of magnitude they have always been rather than as
numbers to three digits.

Note which ones held. Every figure the **snapshot** work rests on reproduced:
the CPython request, the from-file start, the off arm, the file size. The three
that drifted are the two QuickJS arms and the CPython command arm, none of
which is a claim about snapshots.

## Where a QuickJS request actually goes

The section above subtracted three numbers taken in three different harnesses
and concluded the remainder was "staging two files and building the WASI import
set". That was arithmetic, not a measurement, and it was wrong. Each phase
timed directly, in the process shape the worker uses, minimums over twelve
runs, against a worker request measured in the same minute on the same box:

| | |
| --- | ---: |
| stage the two files | 0.3 ms |
| build the WASI import set | 0.0 ms |
| `wasm:restore/3` | 1.5 ms |
| **`handle`** | **17.4 ms** |
| decode the framed result | 0.0 ms |
| all of it | 19.4 ms |
| the same request through a worker | **46 ms** |

**Staging and WASI are 0.3 ms between them, not 24.** The guest's own `handle`
is 90% of the work anyone can account for, which is the opposite of what was
claimed.

The kernel's share was measured separately, with a probe adapter that is
`fake_reactor_adapter` plus a mount and two staged files and nothing else: 0.8
ms without staging and **1.1 ms with**, so the kernel's mount, staging and
cleanup together cost 0.3 ms.

### The 26 ms nobody has found

19.4 ms of accounted work against 46 ms measured, side by side. Five candidates
ruled out, each by measurement:

| candidate | effect |
| --- | ---: |
| a fresh runner process per request, cold per-process caches | +0.9 ms |
| the runner's `max_heap_size`, at 1M, 4M and 16M words | none |
| the per-call limits map the worker passes | +0.5 ms |
| the kernel's own per-request work | 0.8 ms |
| mount, staging and cleanup | 0.3 ms |

It is not the box: both numbers above were taken within a minute of each other
at load 14. So there is about 26 ms in a worker request that nothing here
accounts for, it is the largest single cost in a small request, and **it is
still unexplained**. Written down as an open question rather than filled with
another guess. (That was the state when this was written. The section
immediately below answers it; this paragraph is kept as the record of what the
table above did and did not support.)

### ~~The 26 ms~~. Found: it is the runner's own garbage collection

The second row of that table is the trap. `max_heap_size` was tried at 1M, 4M
and 16M words and changed nothing, and that was read as "the runner's heap is
not it". It is a **ceiling**. The collector never sizes a heap from it, so
raising it cannot move a collection count and the experiment could not have
answered the question it was asked.

The floor is the other flag. `bench/paths/workerbench.erl`'s `floors` mode
drives one worker per floor round robin in a single emulator, order reversed on
alternate rounds, tracing `garbage_collection` on the processes each request
creates. QuickJS, ten requests a floor, load 12.5 to 13.3:

| `runner_min_heap_words` | request, min | collections | in |
| ---: | ---: | ---: | ---: |
| none | 56.0 ms | 98 | 35.0 ms |
| 50,000 | 48.1 ms | 71 | 29.6 ms |
| 100,000 | 45.8 ms | 67 | 25.9 ms |
| 130,000 | 22.4 ms | 49 | 3.0 ms |
| 200,000 | 21.1 ms | 34 | 2.9 ms |
| 400,000 | 21.3 ms | 25 | 3.0 ms |

**61% of an unfloored request was collection**, and the knee between 100,000
and 130,000 words removes almost all of it. The null experiment first, two
zero-floor arms in one emulator: 51.2 and 51.2 ms minimum, 95 collections
each, so the spread the table is read against is a few per cent.

This is the same mechanism as the start path two sections below, and the
reason it reaches an extreme here is that a restored request instance is the
extreme case of the shape: the module is a cache handle, the memories are
`atomics` pages, the image's runs are refc binaries. The collector sizes a
heap from the live set, and the runner has almost none, so it gets the
emulator's default 233 words and collects through a call that allocates
hundreds of millions.

**The value is the guest's, not the runtime's**, which is why it is a worker
option and not a default:

| guest | no floor | at 200,000 | at 400,000 | at 1,000,000 |
| --- | ---: | ---: | ---: | ---: |
| Lua | 30.0 ms, 98 collections | **12.7 ms**, 23 | | |
| QuickJS | 56.0 ms, 98 | **21.1 ms**, 34 | 21.3 ms, 25 | |
| CPython | 367.1 ms, 223 | 331.7 ms, 177 | 200.5 ms, 99 | **117.8 ms**, 43 |

CPython's knee is at 1,000,000 words and 2,000,000 buys nothing further
(120.3 ms, 29 collections), so the three guests want 200,000, 200,000 and
1,000,000: a 5x spread, which is why this is a worker option and not a default.
Its collection time over that sweep is 242.0, 211.8, 83.3 and **6.7 ms**.

One CPython sweep is not in the table. Run over 400,000 to 4,000,000 with **no
zero-floor arm**, it came back flat at 223 collections for every floor,
including the 400,000 that three other runs put at 97 to 99. There was nothing
inside it to say whether the floors were working at all. It was looked for
three more times with the control added and not found; `ATTEMPTS.md` has that.
Every row above comes from a run containing its own control.

**Past the knee a floor costs.** Those three runs carried on to 4,000,000, and
the request gets slower while the collections keep falling:

| floor | collections | in | request, min |
| ---: | ---: | ---: | ---: |
| 1,000,000 | 43 | 8.3 ms | 123.9, 126.0, 132.4 ms |
| 2,000,000 | 29 | 8.8 ms | 123.9, 128.1, 137.6 ms |
| 4,000,000 | 19 | 12.6 ms | 145.2, 149.3, 158.9 ms |

Fewer collections and more time in them, which is what a heap too large for its
live set looks like: each collection walks more. So "more is better" is false
past the knee and a sweep has to go past it to find out where that is.

**`+hms` is not this measurement.** The first version of this finding used the
node-wide flag, which sizes the guardian, the reaper's children and every other
process in the emulator. Every number in this section is per-process
`min_heap_size` given to the runner at `spawn_opt`, which is the only form that
ships. That distinction is not pedantry: the section below records a floor set
*in place* recovering a third of what the same floor set at spawn recovered.

`examples/script_worker.erl` resolves `runner_min_heap_words` once per worker
and clamps it against the worker's `max_heap_words`. The clamp needs headroom
rather than a plain comparison, because the emulator rounds a requested floor
**up** to a heap-size class and the jump is large:

| asked | got | ratio |
| ---: | ---: | ---: |
| 1,000 | 1,598 | 1.598 |
| 50,000 | 75,113 | 1.502 |
| 100,000 | 121,536 | 1.215 |
| 200,000 | 318,187 | 1.591 |
| 400,000 | 514,838 | 1.287 |
| 1,000,000 | 1,199,557 | 1.200 |

A floor merely smaller than the ceiling can therefore round to a heap above it,
and a heap above `max_heap_size` is a kill at spawn: not a slow worker, a
worker whose every request dies before the runner has run a line. The factor is
2, which covers the measured 1.598.

### The same floor on the capture, which is worth more

`PERF.md` has recorded since the CPython work that a `min_heap_size` floor
takes a CPython worker start from 17,648 collections to 344, and has said in
as many words that "what is not measured yet is the wall time of that third
column, cleanly". Here it is. A CPython worker start with `snapshot_dir`
unset, so every arm really captures, alternating:

| `capture_min_heap_words` | worker start |
| ---: | ---: |
| none | 91.3, 92.1, 92.8 and 94.8 s |
| 2,000,000 | **17.4 s**, and 17.7 |

**5x**, which is larger than anything the request floor buys, on a process
whose live set is small for exactly the same reason and whose work is longer.

Unlike the request sweeps these arms are separate emulators, because a worker
start is the thing being timed and two in one node would share a module cache.
So they are not self-controlling, and they were taken over a window in which
this box went from load 12 to load 187. What makes them readable anyway is that
the floored run sits between unfloored ones in both orderings and the effect is
5x: nothing in that range of load moved the unfloored arm by more than 4%.

It is a separate setting from the runner's rather than one number for both,
because it is a different process doing different work: CPython wants
2,000,000 words to capture and 1,000,000 to answer, and a guest that never
captures wants only the second. It costs nothing where no capture happens,
which includes every worker that reads its image from `snapshot_dir`.

### Every reactor number here is interpreted

Said once, because the tier's numbers and the reactor's numbers are in this
file together and a reader will otherwise combine them. **They are different
configurations and they do not multiply.**

`wasm_jit:entry/3` needs both `compile => true` and `fuel => infinity`. The
three reactor adapters set the second and none sets the first, so every
reactor measurement in this file ran interpreted, and every tier measurement
(`8.4x`, `entered at request 353`) came from the command path.

**The tier does reach a reactor, and 31 requests in 32 still do not use it.**

`workerbench`'s `tier` mode, QuickJS, 8000 rounds of a compiled and a metered
worker alternating in one emulator, heap floor at 200,000 in both:

| | metered | compiled |
| --- | ---: | ---: |
| before entry, min / median | 20347 / 23893 us | 8846 / 23877 us |
| after entry, min / median | 19303 / 21670 us | 7340 / 21624 us |

Entry at request **3295**, about 150 s, with 264 functions compiled. The
medians are the same in both arms and move together, so what changed between
the halves is the box, not the tier.

The counter says why. Over the 4705 rounds after entry, `entered` reached
**148**, and 4705 / 32 is 147.0. **Adoption is gated behind the same hotness
counter that triggers compilation** (`wasm_code_slots:hot/2`, threshold
`?DEFAULT_AFTER` = 32), and a reactor builds a fresh instance per request, so
an instance can only adopt on a call where that counter happens to fire. One
request in 32 enters generated code and the other 31 interpret.

That is why the median does not move while the minimum does: 7340 us against a
metered 19303 is the compiled code being real, and it is reached by 3% of
requests.

So the honest answer to "should I turn the tier on for a reactor" is **not
yet**. It is not a configuration mistake and not a defect in restore; it is
that per-instance adoption and per-request instances multiply badly, and 32 is
a threshold chosen for a workload that reuses an instance. Nothing here is
worth changing on one guest's evidence, and it is written down rather than
acted on.

Every other number in this section was taken with the tier off.

### What a reactor host pays before the tier is running

The cache numbers above this section are all **command** path. A reactor
restores a snapshot per request, and until recently the tier was worth nothing
to one, so none of it had been measured on that path. These runs use
`workerbench`'s `coldnode` arm: a trusted absolute cache directory under
`_build`, the snapshot image prepared outside every timed arm and the worker's
start time checked against a ceiling only a load can meet, and the clock for
residency starting **after** the worker is up so the snapshot is not counted.

| guest | | to residency | requests | compiled |
| --- | --- | ---: | ---: | ---: |
| Lua | cold | 47,340 ms | 3,835 | 224 |
| | **warm** | **541 ms** | **44** | 224, `cached => 1` |
| QuickJS | cold | 146,503 ms | 6,412 | 264 |
| | **warm** | **1,460 ms** | **34** | 264, `cached => 1` |
| CPython | cold | 319,234 ms | 1,908 | 971 |
| | **warm** | **7,676 ms** | **33** | 971, `cached => 1` |

**87x, 100x and 42x**, in requests as well as in wall time. A warm node reaches
the tier in a second or a few, after two or three dozen requests; a cold one
spends forty-seven seconds to five minutes and thousands of requests
interpreting.

CPython's cold arm takes *fewer* requests than Lua's while taking six times
longer, which is the shape to expect: the request is slower, so the compile has
more wall time per request to work with.

#### Serving while it compiles, against waiting for it

The compiler runs off the request path, so a host has a choice nobody had
measured. Lua, same guest and same directory state:

| | wall | interpreted requests |
| --- | ---: | ---: |
| serve through | 47,340 ms | **3,835** |
| trigger and wait | 51,012 ms | **32** |

**The wall time is the compile either way.** What changes is how many requests
are served interpreted while it happens: 32, the threshold, against nearly four
thousand.

That is what a readiness barrier would be worth, and it is why the gap below
matters. **Trigger-and-wait is not a host strategy today**: the wait is a poll
of `wasm_code_slots:resident/0`, an internal API, so this row is an idealised
lower bound rather than something a host can implement.

#### A different script does not hit a warm cache

The question a host with varied tenant scripts actually has. `W` is the
arithmetic echo; `B` sorts a list, joins it and measures the result. Two
emulators per guest over two clones of a W-only cache, because a single
emulator would let `B` adopt `W`'s resident code and never look in the cache at
all:

| guest | arm | `cached` | compiled | slot | to residency |
| --- | --- | ---: | ---: | --- | ---: |
| Lua | control, W | **1** | 224 | -- | 534 ms |
| | experimental, B | **0** | 227 | -- | 48,761 ms |
| QuickJS | control, W | **1** | 264 | `wasm_code_8` | 1,460 ms |
| | experimental, B | **0** | 271 | `wasm_code_8` | 152,381 ms |
| CPython | control, W | **1** | 971 | `wasm_code_11` | 7,676 ms |
| | experimental, B | **0** | 1,062 | `wasm_code_11` | 325,460 ms |

**B pays the full cold cost against a warm cache**, and writes a second entry
of its own. The attribution is to the executed function set and not to anything
else, because in the same runs: the control on an identical clone hit; B
reached residency with `compiled > 0`; `refused`, `failed` and `crashed` were
0; the compile was **one unit**, so `cached/6` did look in the cache rather
than skipping it as it does for a sharded compile; and B took the **same slot**
as W, which is also in the key.

The compiled counts differ by three, seven and ninety-one functions, which is
the independent variable doing what it was chosen to do. On CPython the effect
is stark: a script that sorts, serialises and substitutes pays **five and a
half minutes** against a warm cache that cost the first script the same.

#### CPython was unmeasurable until a defect this found was fixed

Its first arms exited on the harness's own guard,
`{worker_captured_rather_than_loaded, 104035, 20000}`: the worker spent 104
seconds **capturing** although a 2.6 MB image for that exact configuration was
already filed where it was looking.

Not the key, which computes to exactly the filename on disk. The load refused
with `snapshot_unknown_atom` on `funcref`: `wasm_snapshot_file` decodes atoms
with `binary_to_existing_atom/2`, and a node that had only started the
application had never interned that one. So **whether an image loaded depended
on which modules the emulator happened to have loaded**, Erlang loading them
lazily.

`wasm_snapshot_file:own_atoms/0` now lists the six atoms an image's own values
can contain, as literals, so loading the decoder interns them before it can
decode anything. Worker start went from **104,035 ms to 1,134 ms**, and CPython
appears in the tables above.

**The guard is what made this findable.** Without it every CPython arm would
have reported a cold window a hundred seconds longer than the truth, with
nothing in the output to say why, and the number would have gone into this
file.

**The guard is the point.** Without it the CPython arms would have reported a
cold window a hundred seconds longer than the truth, with nothing in the output
to say why, and the number would have gone into this file.

#### The host cannot wait for any of this

There is **no supported way for a reactor host to know the tier is ready**.
`wasm_jit:await/2` takes an instance and a worker destroys its instance every
request. `cached > 0` is not a barrier either: it is bumped before
`code:load_binary/3` and before the slot is published. The arms above poll
`wasm_code_slots:resident/0` and `supervisor:count_children/1`, both internal.

So the `trigger and wait` row is what a barrier would be worth and not
something a host can do, and no request count substitutes for one: publication
depends on background wall time and load, so a count that worked in one
measurement is not a guarantee in another.

### Adoption, separated from the compile threshold

`wasm_jit:maybe_adopt/3` used to ask `wasm_code_slots:hot/2` first and look for
resident code only inside the `true` branch, so one counter decided both when
to *start compiling* and when an instance might *use* what was already
compiled. For an instance that lives across many calls that is invisible:
adopting sets a `code_slot` and `entry_1/3` never returns. For a reactor, which
builds a fresh instance per request, it meant an instance could only adopt on
the one call in 32 where the counter fired.

The change asks for residency first and consults the threshold only when
nothing is resident. `bench/paths/workerbench.erl`'s `steady` mode measures it
from a node that has **arrived**: module compiled, compiler gone, counters
zeroed, quiescence asserted rather than assumed.

#### Latency, 200 alternating requests, heap floor on in both arms

| guest | | parent | changed |
| --- | --- | ---: | ---: |
| QuickJS | adoption rate | 3.0% | **100%** |
| | compiled median | 20,570 us | **7,364 us** |
| | metered median | 20,612 us | 20,599 us |
| | ratio compiled/metered | 0.998 | **0.357** |
| Lua | adoption rate | 3.0% | **100%** |
| | compiled median | 11,345 us | **4,422 us** |
| | metered median | 11,333 us | 11,563 us |
| | ratio compiled/metered | 1.001 | **0.382** |
| CPython | adoption rate | 3.0% | **100%** |
| | compiled median | 119,325 us | **64,509 us** |
| | metered median | 119,645 us | 121,431 us |
| | ratio compiled/metered | 0.997 | **0.531** |

The parent's ratio is the finding restated: with the tier on, compiled and
interpreted medians are the same number, because 31 requests in 32 are
interpreted. The compiled *minimum* was already 7,172 us on the parent, so the
generated code was real and almost nothing reached it.

**The compiled function set is unchanged**, which is the check that says this
moved when code is adopted and not what gets built: 264 on QuickJS, 224 on Lua
and 971 on CPython, equal on both revisions.

All three guests give the same shape and the parent's ratio is within 0.3% of
1.000 in every one of them: three independent confirmations that with the tier
on and code resident, the parent was interpreting almost everything.

#### Throughput at 14 workers, five alternating pairs

Rates normalised by the metered arm from the same emulator at the same worker
count, then compared as paired ratios. Normalising is not decoration here: the
metered control ranged from 182 to 331 req/s across these runs, so a raw
comparison would have been mostly box.

| pair | parent normalised | changed normalised | ratio |
| ---: | ---: | ---: | ---: |
| 1 | 1.029 | 1.943 | 1.888 |
| 2 | 1.030 | 2.005 | 1.947 |
| 3 | 1.048 | 1.530 | 1.460 |
| 4 | 1.002 | 1.745 | 1.742 |
| 5 | 1.035 | 1.673 | 1.617 |

Median paired ratio **1.742**. The gate was "at most 5% below the parent",
against the risk that an adoption claim per request would contend on the
`wasm_code_slots` singleton; it is 74% above instead. The parent's own
normalised figure sits between 1.002 and 1.048 in every pair, which is the
tier being worth nothing to it.

Adoption at 14 workers: 17 or 18 of 560 on the parent, 560 of 560 on the
changed build, in every pair.

#### What the added lookup costs, priced on its own

A call that finds nothing resident now does one `ets:select` over sixteen rows
that it did not do before. The control arm prices exactly that: the tier
enabled so every call pays the lookup, `compile_after` above every call the arm
makes so no compile ever starts, nothing resident at either end.

| pair | parent median | changed median | ratio |
| ---: | ---: | ---: | ---: |
| 1 | 20,114 us | 20,144 us | 1.0015 |
| 2 | 20,519 us | 20,404 us | 0.9944 |
| 3 | 20,306 us | 20,400 us | 1.0046 |

Median **1.0015**, against a 2% bar. The lookup is not measurable at this
scale.

#### Why quiescence had to be waited for rather than assumed

`publish/1` makes a slot resident **before** the compiler bumps `compiled` and
takes its own lease (`wasm_jit.erl:846-849`, and the sharded path at `913-915`).
A harness that saw residency and immediately reset the counters would race all
three, and the compiled-set comparison could read 0 on both revisions and agree
vacuously. `steady` waits for the target's lease count to reach zero and
`wasm_jit_sup` to have no children, then reads and asserts a non-zero compiled
count, and only then resets.

### How the floor behaves under concurrency, and what it costs in memory

`workerbench`'s `throughput` mode: N workers, one client process each, a fixed
request count apiece. Both arms of a count run back to back with the order
alternating, which is as close to self-controlling as a scaling curve gets.
QuickJS at 25 requests a worker, 70.5% idle before and 74.5% after:

| workers | no floor | at 200,000 | ratio |
| ---: | ---: | ---: | ---: |
| 1 | 17.8 req/s | 44.4 | 2.49x |
| 2 | 34.3 | 89.8 | 2.62x |
| 4 | 65.1 | 159.7 | 2.45x |
| 8 | 107.6 | 255.2 | 2.37x |
| 14 | 126.1 | 300.4 | 2.38x |

CPython at 20 requests a worker, floor 1,000,000, 60.0% idle before and 59.8%
after:

| workers | no floor | at 1,000,000 | ratio |
| ---: | ---: | ---: | ---: |
| 1 | 2.4 req/s | 7.2 | 3.00x |
| 2 | 4.2 | 13.1 | 3.12x |
| 4 | 6.4 | 18.7 | 2.92x |
| 8 | 9.1 | 27.5 | 3.02x |
| 14 | 10.5 | 30.8 | 2.93x |

**The floor is a constant factor, not one that erodes**, and the scaling is
sublinear in both arms alike: 7.08x against 6.77x from 14 QuickJS workers,
4.38x against 4.28x from 14 CPython ones. A floor moves the height of the curve
and not its shape.

**Neither ceiling is the runtime's** and neither should be quoted as one. The
two runs had roughly 10 and 8 of 14 cores actually free, which is most of why
they flatten where they do. What survives that is the ratio column, because
both arms of a row met the same machine in the same minute.

An earlier CPython run at 8 requests a worker was not monotonic in the floored
arm (7.5, 12.2, 12.5, 29.0, 24.5 req/s). It agreed on the ratio at every count
and is not reproduced above, because a rate over 8 requests is not a rate.

#### It costs less memory, not more

Peak `erlang:memory(processes)`, sampled every 5 ms:

| | 14 QuickJS workers | 14 CPython workers |
| --- | ---: | ---: |
| no floor | 204 MB | 556 MB |
| floored | **129 MB** | **398 MB** |

That is the opposite of what a per-runner ballast suggests: 14 QuickJS runners
at 318,187 words are 34 MB the unfloored arm never pays, and the floored total
is still 75 MB lower.

The obvious objection is sampling. A floored arm finishes sooner, so it is
sampled fewer times and its maximum is the worse estimate, which biases the
column in the floor's favour. **So the QuickJS pair was re-run with the request
counts chosen to make the two arms the same length**, 25 against 10:

| | wall | peak |
| --- | ---: | ---: |
| floored, 350 requests | 1156 ms | **122 MB** |
| unfloored, 140 requests | 1130 ms | 195 MB |
| unfloored, 140 requests | 1205 ms | 210 MB |

It holds. The garbage a floor stops accumulating is larger than the heap it
reserves. The CPython pair needs no such control because its bias runs the
other way: the unfloored arm ran 26.6 s against 9.1 and still peaked higher.

### What this leaves of the QuickJS drift

The 28.5 to 46 ms drift is not one thing. With the floor at 200,000 a QuickJS
request is 21.1 ms, below either figure, so the question is no longer what to
do about it but what it was. Recovering the squashed trees from the reflog and
measuring the image each holds:

| tree | image, heap words | request |
| --- | ---: | ---: |
| before non-zero memory runs | 6,164 | 47.5 to 50.7 ms |
| after memory runs | 10,068 | 53.7 to 55.3 ms |

So about 5 to 6 ms of it is the image growing, which is consistent with the
mechanism above rather than a second one: a larger live term is copied at every
collection, and there were 98 of them. The compile-budget merge accounts for
none of it.

**The image was going to be taken out of the runner's live set and is not**,
because the floor removed the reason. `#g{}` is copied into the runner whole
and only `post_restore/3` needs the image, so dropping it after the instance
exists was the obvious follow-up. With the floor there are 34 collections and
2.9 ms of collection in the whole request: the image's share of that is a
fraction of a fraction, and the change would be complicating the record's
shape to chase it. The 5 to 6 ms was never the image's size as such, it was
the image's size multiplied by a collection count that is now a third of what
it was. **The remaining difference is not attributed to any commit** and is
left that way, following the `#st.code` precedent above: the conditions the two
original numbers were taken under differ, and no experiment run since has
separated them.
## Where a CPython reactor request actually goes

`PERF.md` has carried 64.5 ms for a warm, tiered, floored CPython request and
no account of what it is. The tier looked worth 1.88x on CPython against 2.80x
on QuickJS, and that gap was unexplained. Both of those ratios are **compiled
over metered**, which prices metering and compilation together, so they were
never a tier-only comparison either.

`bench/paths/phasing_adapter.erl` wraps the real adapter and timestamps both
sides of all five request-path callbacks; `workerbench`'s `phases` mode takes
T0 and T11 around `submit/2` and `await/3` and joins them by a `make_ref()` the
wrapper mints. The boundaries are contiguous, so the eleven intervals sum to
the total identically and **the residual is an assertion, not a finding**:
every sample fails if it is not exactly zero.

Twelve paired samples per arm, arms alternating in one emulator with the order
reversed on alternate rounds. `interpreted` is the fuel-matched control
(`fuel => infinity`, no `compile`), not `metered`. The heap floor is on in both
arms at each guest's knee, 1,000,000 words for CPython and 200,000 for QuickJS.

Every arm asserts a manifest of the runtime, kernel, adapter and harness BEAMs
by content, plus HEAD and a diff hash, so "the same build" is checked rather
than assumed. It refused an arm the first day it existed, after a recompile
between a seed and its run. Load was 4.8 to 6.7 across the set.

### The answer: two thirds of a CPython request is deliver-plus-restore

Medians of twelve, tier adopted, in microseconds:

| interval | CPython | QuickJS |
| --- | ---: | ---: |
| submit | 2,256 | 1,660 |
| requirements | 4 | 2 |
| mounts | 73 | 65 |
| prepare | 379 | 353 |
| **deliver + restore** | **42,474** | **889** |
| post_restore | 1 | 0 |
| **invocation envelope** | **17,900** | **3,806** |
| classify | 1 | 1 |
| destroy + channels | 66 | 38 |
| decode | 5 | 2 |
| reply | 867 | 25 |
| **total** | **64,331** | **6,833** |

Per-phase medians are independent summaries and do not sum to the median total.
The row that does sum is the sixth and seventh samples by total, averaged phase
by phase, and it is in the raw records.

**`deliver + restore` is 66.5% of a CPython request and 13.1% of a QuickJS
one** (medians of the twelve per-request shares, not a ratio of medians).

### So the tier is worth the same on both guests

The interval the tier can act on is the invocation envelope, and the medians of
the twelve paired interpreted-over-adopted ratios are:

| guest | envelope speedup | min |
| --- | ---: | ---: |
| QuickJS | **4.31x** | 3.66 |
| CPython | **3.98x** | 3.66 |

The trigger for a second investigation was preregistered as
`S_cpython / S_qjs < 0.75`. It is **0.922**, so it does not fire: there is no
guest-specific deficit in what the tier does to CPython's code. The
whole-request difference is Amdahl on a bucket the tier cannot touch.

That is the predeclared reading of a dominant restore bucket, and its
arithmetic check passed: with the restore-side constant taken out, the two
guests' speedups agree to within 8%.

**It reproduces.** An earlier set on a different build gave 4.21x and 3.95x,
and a `deliver + restore` share of 0.665 on CPython against 0.665 here.

### What the bucket is, and what it is not

**T4-T5 is a bucket, not a measurement of `wasm:restore/3`.** It holds
`deliver/3`, `check_spec/1`, `wasm:restore/3` and `snapshot_info/1`, and an
adapter cannot separate them. What can be said is that it is 42.5 ms on CPython
and 0.89 ms on QuickJS, on images of 40 MB and a few hundred kilobytes, which
makes the restore the candidate inside it. Naming it takes another measurement.

It also does not make the retained image the lever. Restore builds an instance
covering 41.9 MB and fills the gaps, because active data segments make a fresh
instance non-zero, so the 7.4 MB the image holds is not what a restore does.

**T6-T7 is an envelope, not `handle()`.** T6 is taken inside `call_fun/2`
before `post_restore/3` returns (`script_worker.erl:1599`) and T7 inside
`invoke_loop/5`'s dispatch into `classify/2` (`:1632`), so it wraps the guest
call rather than bounding it: the returns through `post_restore/3` and
`start_instance/2`, the dispatch, and all of `wasm:call/5`. Isolating guest
execution would need a boundary around `wasm:call/5`, which no adapter reaches.

### Two things nobody had measured

**`submit` is 1.7 to 2.3 ms.** T0-T1 is the guardian reservation, the request
directory, the channels and the runner spawn, and on QuickJS it is 24% of a
tiered request, second only to the envelope. The earlier per-phase table
(`PERF.md:5254`) could not see it: it timed from inside.

**`reply` is 0.87 ms on CPython and 0.025 ms on QuickJS**, a 35x difference in
the runner's relay and the guardian's shutdown for the same kernel. It is far
above the probe's resolution and is **not explained here**.

### What is below the probe's resolution

The overhead arm runs the real adapter against the timing wrapper, paired and
alternated, and reports the median of the paired differences. It is **297 us
interpreted and 49 us compiled** on QuickJS, and 528 us and 120 us on CPython.

Phases under that are **below probe resolution** and are not values of the
uninstrumented request: `requirements`, `post_restore`, `classify` and `decode`
everywhere, and `mounts` and `destroy + channels` on both guests. The overhead
is never subtracted from a phase, because where it lands is unknown.

Taking the difference of the medians rather than the median of the paired
differences read 3,643 us of "probe overhead" on one run, which was the box
moving between the two halves of the arm and would have disqualified every
phase but the envelope. The rule that ratios come from pairs, not from
medians, applies to differences too.

### The collector: the tier removes 92% of the runner's collections

One dedicated collector process per request, `new_processes` traced, filtered
to the runner pid the wrapper reports, and the `trace_delivered` **message**
waited for before draining. Twelve requests per arm, and an unpaired event
would invalidate the whole arm rather than its own sample. None came.

| guest | arm | minor | major | collection |
| --- | --- | ---: | ---: | ---: |
| QuickJS | interpreted | 24 | 1 | 2.72 ms |
| QuickJS | adopted | **2** | 1 | **0.17 ms** |
| CPython | interpreted | 33 | 1 | 6.40 ms |
| CPython | adopted | **3** | 1 | **1.70 ms** |

Every one of the twelve samples in each arm gave the same collection counts, to
the collection.

Two things follow. **Collection is not the missing time in a CPython request**:
it is 1.70 ms of 64.3 ms, 2.6%. And **the tier removes most of what the heap
floor left**, 92% of the collections on QuickJS and 91% on CPython, because
generated code does not build the interpreter's per-call terms.

### Cleanup does not inflate these numbers, and waiting has its own cost

The worker publishes a result before the reaper removes the request directory
(`script_worker.erl:1183`), so a following request can overlap the previous
one's cleanup. Two batches of twelve in one emulator, in both orderings, the
reaper waited empty before every batch of either kind and before each request
of an isolated one. Ratios are continuous over isolated, per interval:

| guest | interval | cont first | iso first |
| --- | --- | ---: | ---: |
| QuickJS | total | 0.789 | 0.764 |
| QuickJS | submit | 0.784 | 0.953 |
| QuickJS | envelope | 0.782 | 0.724 |
| QuickJS | reply | 0.819 | 0.671 |
| CPython | total | 1.016 | 1.011 |
| CPython | submit | 1.046 | 0.969 |
| CPython | envelope | 1.029 | 1.022 |
| CPython | reply | 1.087 | 1.016 |

**Read the direction before the magnitude.** Every QuickJS ratio is below 1,
which is the *continuous* arm being faster: waiting for the reaper costs
something, it is not cleanup leaking into the next request. Cleanup
contamination would put these above 1.

The cost looks fixed rather than proportional. About 2 ms on a 9 ms QuickJS
request is 22%; the same 1 ms or so on a 64 ms CPython request is inside the
1 to 3% the CPython rows show. So the control's answer is that **the immediate
regime the primary run uses is not inflated by cleanup on either guest**, and
the only interval where the continuous arm is consistently slower is CPython's
`reply`, by 2 to 9%, which is the phase already recorded as unexplained.

### The floor, observed rather than assumed

Its own worker per configuration, with the timed worker's limits, six discarded
requests, and `process_info(self(), garbage_collection)` read inside the runner
by the wrapper. Never in a sample: it allocates and enlarges the reply.

| guest | asked | got | ceiling |
| --- | ---: | ---: | ---: |
| QuickJS | 200,000 | 318,187 | 8,388,608 |
| CPython | 1,000,000 | 1,199,557 | 16,777,216 |

At least, not equal: the emulator rounds a requested floor up to a heap-size
class, by as much as 1.598x here. All six probes agreed in every arm.

### What the instrument had to survive first

**Calibration.** A 50 ms sleep injected into each of the five wrapped callbacks
in turn, six paired samples each, no-delay and delayed alternating. Every
injection landed in its own interval and the largest movement anywhere else was
265 us, against a preregistered tolerance of 10 ms. Without this, a boundary
wired to the wrong phase is invisible: every interval would still be positive
and still sum.

**Three defects in the harness, found by these rules and not by inspection.**
The bimodality check ran on both arms concatenated, which is bimodal by
construction when the arms differ by 4x, and so reported the effect being
measured as a defect in the samples; it runs per arm now. The resolution floor
was a difference of medians and read 3.6 ms of probe overhead that was the box
drifting inside one arm. And the counter assertion had a clause-per-shape with
a silent catch-all, so an unexpected pair of configurations asserted nothing.

### Inside the restore: half of it is writing zeros over zeros

The section above leaves `deliver + restore` as a bucket, because an adapter
cannot see inside it. `bench/paths/restorebits.erl` can: it restores a filed
image directly and prices the parts.

Seven rounds each, one emulator per guest, load 5.4 to 7.1 throughout:

| | CPython | QuickJS |
| --- | ---: | ---: |
| image held / memory span | 7.4 MB / 41.9 MB (17.7%) | 211 KB / 393 KB (53.7%) |
| runs in the image | 1,487 | 433 |
| `wasm_instance:new/3` | 9,019 us | 336 us |
| — `atomics` allocation alone | 2,511 us | 18 us |
| **filling the gaps between runs** | **25,220 us** | **154 us** |
| writing the runs | 7,543 us | 225 us |
| **one `wasm:restore/3`** | **46,496 us** | **793 us** |

Minimums. **These parts are isolation measurements and do not partition the
whole**, deliberately: `new` and the fills overlap, because what the fills
overwrite is what `new` wrote. The arm says so in its own doc, and subtracting
them from one another would be the arithmetic the QuickJS section above exists
to warn about.

**54% of a CPython restore is zeroing memory that was already zero.**
`wasm_snapshot.erl:588` says why the gaps are filled at all: a fresh instance's
memory is not zero, because `wasm_instance:new/3` applies the module's active
data segments before a restore sees it. But `atomics:new/2` hands back zeroed
memory, and `runs/1` captures every non-zero byte, aligned outward. So the only
thing making the memory non-zero is a pass whose entire output the image then
overwrites, and the fill exists to undo it.

The share follows the image's density rather than its size: CPython's image
covers 17.7% of its memory and pays 54% of its restore in fills, QuickJS's
covers 53.7% and pays 19%.

### What the image costs to carry, twice per request

`do_submit/3` spawns the guardian with a closure over `Args`, which holds the
image (`script_worker.erl:948-954`), and the guardian spawns the runner with
`#g{}`, which holds it again. A term in a spawn closure is copied.

| | CPython | QuickJS |
| --- | ---: | ---: |
| table entries in the image | 5,958 | 580 |
| `erts_debug:size` | 426 KB | 65 KB |
| carried into one spawned process | **298 us** | **59 us** |

The memory runs are refc binaries and are shared; it is the **tables** that
copy, as a list of terms. So about 600 us of CPython's 2.26 ms `submit` is the
image being copied twice, against about 120 us for QuickJS.

**Two candidate explanations for `submit` were tested and discarded.** A heap
floor costs nothing at `spawn_opt`: 0 to 1 us at every floor from 0 to 2,000,000
words, 200 spawn-and-exit round trips each. And the request directory with one
mount, created and removed, is 115 us of the 1.7 to 2.3 ms. Three channels are
below a microsecond.

`submit` is also **acceptance plus runner-start latency, and the two overlap**:
the guardian sends `guardian_ready` and only then calls `start_runner/3`
(`script_worker.erl:1056-1057`), so `submit/2` returns before the runner is
spawned and part of T0-T1 happens after it returned.

**The `reply` interval is a hypothesis and not a finding.** The image is a
candidate for CPython's 867 us against QuickJS's 25 us, because T10-T11 holds
the runner's death and the wait for its `DOWN`, and two image copies are freed
there. What is measured above is the cost of carrying one *in*, which is not
the cost of tearing one down. A process-lifetime experiment settles it and has
not been run.

### Not applying what the image overwrites: a CPython request is 35 ms

`restore/4` now asks `wasm_instance:new/3` for `segments => false`, and
`restore_mems/2` writes the runs onto memory that is therefore still zero. The
bounds decision the active segments carry is still made, by `init_mem/4` and
`init_table/5`, so a module that could not be instantiated is refused exactly
as before; what is skipped is only the writing.

Inside a restore, `restorebits` on the same images, seven rounds, minimums:

| | CPython | QuickJS |
| --- | ---: | ---: |
| before | 46,496 us | 793 us |
| after | **13,493 us** | **383 us** |
| | **3.4x** | **2.1x** |

End to end, `phases pairs`, twelve paired samples, medians, load 5.0 to 10.2:

| | CPython before | CPython after | QuickJS before | QuickJS after |
| --- | ---: | ---: | ---: | ---: |
| submit | 2,256 | 1,807 | 1,660 | 1,104 |
| **deliver + restore** | 42,474 | **13,281** | 889 | **548** |
| invocation envelope | 17,900 | 19,026 | 3,806 | 3,912 |
| reply | 867 | 870 | 25 | 37 |
| **total** | **64,331** | **35,498** | **6,833** | **6,171** |

**A tiered CPython request is 1.81x faster**, and the bucket that was two
thirds of it is 37.5%. QuickJS gains 10%, which is what a guest whose image is
53.7% non-zero has to gain.

The envelope is unchanged in both, 17.9 to 19.0 and 3.81 to 3.91, which is the
check that this moved the restore and nothing else: the guest's own work is not
on this path and must not have moved. The envelope speedup is 3.77x on CPython
and 4.29x on QuickJS, a quotient of 0.879 against the 0.75 trigger, so the
second cut still does not fire.

**The interpreted arm is now dominated by the envelope alone**: 88.2 ms of
which 71.6 is the envelope and 13.4 the restore. Before, an interpreted CPython
request was 118.2 ms with 43.0 of restore in it.

#### The guard that makes the argument, and the one that could not

`a_data_segment_the_guest_zeroed_stays_zero` looked like the regression guard
for exactly this change and **is insensitive to it**. Its fixture zeroes one
byte inside a data segment, `runs/1` aligns a run's start down to 8 and its end
up to 8, and a `?MIN_GAP` of 64 carries any shorter zero stretch along inside
the run. So the byte is written back by the run whatever the memory underneath
held, and the case passes against a build that skips the fills while still
applying the segments. It was asserting that a run is written.

`a_zeroed_gap_between_runs_stays_zero` is the case that can fail. Its fixture
zeroes 128 bytes, which splits the image into two runs with a genuine gap
between them that nothing writes. Run against a build with `segments => true`
and no fills it reads 16#AAAA where it wants 0, and that is what says a
restored memory is zero where the image is zero.

Four fixtures were tried before one worked: a 16-byte gap is inside `?MIN_GAP`
and produced a single run of 256 bytes. The threshold is the thing to know
here, and no test had encoded it.

### The controls, re-run after the restore change

Same protocol, same build, load 4.1 to 6.1. The floor is unchanged and still
observed rather than assumed: 200,000 words asked and 318,187 given on QuickJS,
1,000,000 and 1,199,557 on CPython, all six probes agreeing in every arm.

Collections, twelve requests per arm, every sample identical to the collection:

| guest | arm | minor | major | collection | was |
| --- | --- | ---: | ---: | ---: | ---: |
| QuickJS | interpreted | 24 | 1 | 2.85 ms | 2.72 ms |
| QuickJS | adopted | **1** | 1 | **0.03 ms** | 0.17 ms |
| CPython | interpreted | 32 | 1 | 7.09 ms | 6.40 ms |
| CPython | adopted | 3 | 1 | 1.80 ms | 1.70 ms |

The restore change took a collection off an adopted QuickJS request, 2 to 1,
and its collection time with it. It is 0.03 ms of a 6.2 ms request now.

Cleanup overlap gives the same answer as before and in the same direction:
every QuickJS ratio below 1 (0.75 to 0.99), CPython's total and envelope inside
[0.95, 1.05]. The continuous regime is the faster one, so waiting for the
reaper is what costs and cleanup is not leaking into the next request.

### `reply` is not the image, and not anything else the process carries

The image was the candidate for CPython's `reply` against QuickJS's, because
`do_submit/3` puts it in the guardian's spawn closure and the guardian puts it
in the runner's, and both are torn down inside that interval.
`bench/paths/teardown.erl` opens its window with the process already up and
holding the term and closes it on the `DOWN`, so the copy is outside it: 200
rounds per arm, each interleaved with a bare one and read against it.

| what the process held | CPython | QuickJS |
| --- | ---: | ---: |
| the whole image | **3 us** | 0 us |
| a 640-page memory, 40 MB of `atomics` | **2 us** | 0 us |
| a heap floor it had written across | 0 us | 0 us |

Minimums, against a teardown carrying a handle. **The gap to explain is 833 us
and the image is 3 us of it.** Freeing 40 MB of `atomics` is 2 us, and a used
heap floor is free. Carrying a term in costs 298 us on CPython; taking it down
costs nothing, and the two are not the same measurement.

**And `reply` does not scale with the request.** Across the four arms of one
paired run:

| guest | arm | envelope | reply |
| --- | --- | ---: | ---: |
| CPython | interpreted | 71,640 us | 807 us |
| CPython | adopted | 19,026 us | 870 us |
| QuickJS | interpreted | 16,925 us | 48 us |
| QuickJS | adopted | 3,912 us | 37 us |

A 3.8x change in the work the request did moves `reply` by 8%. It is a
per-guest constant of about 830 us and about 42 us, which rules out everything
proportional to what was executed as well as everything proportional to what
was carried.

**So it stays open, with four candidates struck off rather than one.** It is
0.1% of a QuickJS request and 2.4% of a CPython one, which is why it is
recorded and not chased further here.

### The tier compiles everything a request reaches, and the interpreter runs none of it

The original plan asked how much of CPython's eval loop is still interpreted,
given that only 971 of its 11,447 eligible functions were compiled. The answer
is none of it, and the 11,447 was the wrong denominator.

`phases census` runs the frozen request on a node with the tier off and nothing
resident, and asks `wasm_core:can_compile/2` about every index
`wasm_instance:executed/1` reports, from inside `classify/2` against the live
instance. The tally is disjoint and exhaustive over every matched index, and an
index matching no function is an error rather than a row:

| | CPython | QuickJS |
| --- | ---: | ---: |
| functions the request reaches | 971 | 264 |
| eligible | **971** | **264** |
| unsupported | 0 | 0 |
| over a generator bound | 0 | 0 |

**Every function a reactor request reaches is compilable, on both guests.** The
reached set and the compiled set are the same 971 and 264 the seed asserts, so
there is no coverage left to win on this workload: `?MAX_COMPILE_FUNS` is not
binding, no instruction is refused, and no bound is hit.

A census counts functions, which `PERF.md` has been wrong about before --
QuickJS once reached 93% of functions compiled while about 1% of its executed
instructions were. So the count is corroborated by the instrument that cannot
be fooled that way, `call_count` on `wasm_exec:run/3`, three requests per arm:

| | interpreted | adopted |
| --- | ---: | ---: |
| QuickJS | 1,158,954 | **0** |
| CPython | 6,589,401 | **0** |

**The interpreter does not execute a single instruction of a tiered request on
either guest.** Coverage and dispatch agree, from opposite directions.

So the envelope that is left -- 19.0 ms on CPython and 3.9 ms on QuickJS -- is
generated code running, not a mixture. The tier's 3.8x and 4.3x are its code
quality and not its reach, and nothing in the compiled tier's *coverage* can
improve a reactor request further. That closes the second cut's question
whether or not its trigger fires.

**This is about the frozen echo request.** A different script reaches a
different set, and the eligible-function set is part of the cache key, so a
second script pays the full cold cost and writes its own entry. That was
already recorded when the cache arms were measured, and it is why this result
is about what the tier can reach rather than about what a host will see.

### All three guests, one session, after the restore change

The reactor table in `docs/compiled-tier.md` had a Lua row from the older
`steady` arm and lost it when the phase numbers replaced it: `phases` knew two
guests. It knows three now. Re-seeded and re-run in one session so the table is
one measurement rather than three, twelve paired samples per guest, medians,
load 10.6 to 11.8 throughout and every gate passed.

| guest | interpreted | tier adopted | envelope speedup |
| --- | ---: | ---: | ---: |
| Lua | 11,424 us | **4,379 us** | 3.93x |
| QuickJS | 20,449 us | **6,918 us** | 4.02x |
| CPython | 93,092 us | **37,572 us** | 3.68x |

By phase, tier adopted:

| guest | T0-T1 accept | T4-T5 deliver+restore | T6-T7 envelope | T10-T11 reply |
| --- | ---: | ---: | ---: | ---: |
| Lua | 1,179 us | 255 us | 2,351 us | 31 us |
| QuickJS | 1,416 us | 563 us | 4,384 us | 55 us |
| CPython | 1,991 us | 13,465 us | 20,681 us | 862 us |

**The envelope speedup is within 9% across three guests** -- 3.93, 4.02 and
3.68 -- which is the tier doing the same thing to three unrelated interpreters.
Everything that separates the guests is outside it.

`deliver + restore` is 5.9% of a Lua request, 8.5% of a QuickJS one and 36.2%
of a CPython one, tracking image size: 192 KB, 393 KB and 41.9 MB of address
space. Lua is the guest that shows the floor of that cost rather than its
ceiling, which is why losing its row mattered.

**`accept` is the cost nothing has attacked.** T0-T1 is 1.2 to 2.0 ms whatever
the guest, so it is a quarter of a Lua request and 5% of a CPython one. It is
the guardian reservation, the request directory, the channels and the runner
spawn, and the earlier per-phase work ruled out the image copy (600 us of it on
CPython), the heap floor (free) and the request directory (115 us) without
accounting for the rest.

Both earlier tables in this file stand: this run is at a different load and the
numbers differ from them by a few per cent, which is what interleaved pairs on
a busy box are for. What is not allowed is reading a row from one and a row
from another.

## The kernel moved into the application, compared against the one it replaced

The worker kernel moved from `examples/` into `src/worker/` under `wasm_`
names, and the reaper became supervised. No hot path changed, but every
module the worker benchmarks drive was renamed, so the comparison was run
rather than assumed.

`workerbench`'s `revision` mode loads the old kernel twice, from `main` at
`eef4701` with every module renamed `o1_` and `o2_`, beside the new one at
`1cf58d3`, in one emulator: the null is o1 against o2, the comparison o1
against new, each side with its own worker, reaper and scratch root.
`revision_set` runs three pairs of runs in each ordering (six for throughput),
each in a fresh emulator, and gates each ordering on the median of paired
ratios inside [0.95, 1.05]. Every null passed on the first attempt; no
throughput run was rerun for idle time. CPython reactor
`b4a78ad5046df47d0c8422eca122aa660f83933b70fcf0736519dc0dd0bc5514`. Load
average 14 at the start, 70 at the end, most of it macOS indexing.

| arm | size | null, F | new over old, F | null, R | new over old, R |
| --- | --- | ---: | ---: | ---: | ---: |
| QuickJS latency | 200 rounds, floor 200,000 | 1.0009 | 1.0011 | 0.9995 | 1.0013 |
| Lua latency | 200 rounds, floor 200,000 | 1.0013 | 0.9996 | 0.9995 | 1.0007 |
| CPython latency | 50 rounds, floor 1,000,000 | 1.0033 | 1.0012 | 1.0020 | 0.9965 |
| QuickJS throughput | K = 4, 60 s, floor 200,000 | 1.0005 | 0.9998 | 0.9999 | 0.9999 |

**No arm moved.** The largest difference is 0.35%, inside the null's own
spread. The gate is known to see a change of this kind: a new kernel slowed
by 3 ms a request fails both orderings at about 1.19.

On the new tree alone: `rebar3 bench` passes; `restorebits` and `teardown` run
under the new names (a QuickJS restore 444 us minimum, 540 median). The
`phases` null and overhead arms were first refused by their own load gate at
load 74, then by the code manifest when committing this record moved HEAD;
re-seeded and rerun below load 20, both gates pass. The null reads 19.6 ms
against 19.5 ms median for a QuickJS reactor request, envelope paired ratio
0.999; the probe resolution floor is 67 us.

## Two numbers the docs had been citing without a run behind them

A pass over every figure in `README.md` and `docs/` against this file found
nineteen claims that no measurement supports, most of them superseded rows
whose replacement is already here. Two were neither superseded nor recorded,
so they were measured rather than deleted. Load average 11.8 to 12.7, which is
high for this box; both are minimums over seven runs of work that takes
milliseconds, and neither is a comparison, so the load bounds the noise rather
than the conclusion.

**The Lua reactor image on disk.** `snapshot_dir` set, one `wasm_lua` worker,
one request, then the file read back: **35,366 bytes**. `docs/snapshots.md`
said 35,355 and `wasm_snapshot_store` says 35 KB, so both were right and
neither said where from. Its retained size is 77,280 bytes, recorded with the
third-language work above; `docs/snapshots.md` had 70,456, which appears in no
run.

**The committed Rust WASI fixture**, `test/fixtures/rust/wasi_demo.wasm`,
122,596 bytes:

| | minimum | every run |
| --- | ---: | --- |
| compile | **4.06 ms** | 11.7, 4.5, 4.2, 4.1, 4.1, 4.1, 4.1 ms |
| instantiate, WASI imports | **103 us** | 18.2 ms, 939, 130, 136, 103, 105, 106 us |

`docs/features.md` said a 98 KB build compiles in 20 ms and instantiates in
11 ms. The artefact is 120 KB and neither time is within 5x of the measurement.
The first run of each column is the cold one, which is why it is shown: a
reader who runs this once and sees 11.7 ms should know that is the first
compile and not the number.

## The cleanup steward's terminal handoff is off the latency path

The steward and the finish barrier add process coordination to every request:
the guardian monitors a steward, and at the end sends `complete`, the steward
submits `finish` to the reaper, and the reaper confirms it owns cleanup. All of
that happens **after the result is published**, so it does not sit on the path
the caller waits on.

Measured: `fake_typed_adapter` echo, one worker, 3000 requests after a 100-run
warm-up, time from `submit` to `await`. The handoff commit against its parent,
three runs each, load average 8.5:

| | minimum | median |
| --- | ---: | ---: |
| before (no steward finish) | 436, 437, 449 us | 708, 732, 755 us |
| after (finish handoff) | 444, 445, 605 us | 724, 744, 751 us |

The minimums and medians overlap; the 605 us minimum is a single noisy sample on
a loaded box, not a floor. The ratio sits inside `[0.95, 1.05]`: the handoff
costs nothing the caller sees, which is the point of publishing before handing
off. A wedged reaper is bounded separately by the handoff grace and never
reaches this measurement, because the result is already returned.

## Journal v2 and adoption stay off the latency path too

Adoption adds a v2 journal field (the steward pid), a steward monitor at reserve,
and a steward-side mirror updated when a `register`/`withdraw`/`transfer` is
acknowledged. The mirror is not on the echo path at all -- echo registers no
cleanup action -- and the other two are a few bytes and one monitor.

Measured the same way (`fake_typed_adapter` echo, 3000 requests after warm-up),
load average 17 (high, so the minimum is the signal): min 436 us, median 711 to
761 us. The 436 us floor is the same as before the handoff and before adoption,
so neither change costs the caller anything. Recovery itself runs only on a
reaper restart, never on a request's own path.

## Local cleanup off the guardian stays off the latency path

Stage 5 moved the local cleanup fallback out of the guardian into a manager-leased
terminal replacement steward. It runs only after the guardian has published its
result and freed the worker slot, so no request's own path reaches it; the guest
execution envelope is untouched (only cleanup ownership changed).

Measured the same way (`fake_typed_adapter` echo, 3000 requests after warm-up),
load average 8 (moderate, so the minimum is the signal): min 423 us, median 718
us. The 423 us floor matches the 436 us recorded before this change (within
noise), and the median sits in the same 711 to 761 us band, so the fallback
rework costs the caller nothing. The job lease and its queue run only on the
fallback path, never on a request's own.

## The steward, manager and ceiling stages leave the request path where it was

The cleanup-ownership stages (terminal state, manager lifecycle and operator
view, pinned resend, leased local cleanup, deadline-aware startup, the operation
ceiling) all sit off `wasm_exec`, so the guest execution envelope cannot move.
Confirmed by measuring the `fake_typed_adapter` echo envelope (3000 requests
after warm-up, minimum is the signal), interleaved and re-bracketed at load
average 4 to 6:

| build | echo min |
| --- | --- |
| before this work (session start) | 446, 454, 464 us |
| after this work (branch head) | 450, 457, 465, 470 us |

The minima overlap, so the whole span of stages added nothing the caller sees on
the request path. Against the pre-steward baseline (before the whole PR) the min
floor is about 420 us, so the per-request steward the PR introduces costs roughly
30 us; that lands in the accept phase, which the measurement border allows to
grow, not in the guest execution envelope.

## Running a real WASI 0.2 component costs a cold instantiation per call

`wasi_preview2:run_command/2` decodes a `wasi:cli/command` component, instantiates
its inner core module with the full command import bundle (io, clocks, random,
environment, exit, terminals), calls `wasi:cli/run.run`, and drops it. Measured
on the committed `realupper` fixture (a real `wasm32-wasip2` Rust program that
upper-cases stdin), 200 calls after warm-up, minimum-of-run the signal:

| step | per call |
| --- | --- |
| decode only | ~17 us |
| run_command (decode + instantiate + run + drop) | ~810 us |

So a real command is dominated by instantiation, not decode: wiring the WASI host
and loading the inner core module per request is the ~795 us. This is the
cold-start-per-request cost of a component with no snapshot; component snapshot is
deferred (live resource handles), so there is no warm path to compare against yet.
The number is for orientation, not a regression gate; the core-module worker
envelope above is unchanged, since the component path is a separate default-off
branch.

## Multi-core component linking: native decode unchanged (2026-09-23)

`wasm_component` now reads a component's core-instance graph so a core can take an
import from another core (the linker, `wasm_component_link`), not only from a host
function. The risk was slowing the common path, where the guest core imports WASI
directly and no linking is needed.

The graph is parsed only when the entry core has a cross-core import; the common
`decode/1` keeps its single cheap section walk. Measured on the committed
fixtures, 5000 decodes after warm-up, minimum the signal, the linker build against
the pre-change shortcut interleaved:

| fixture | decode, shortcut | decode, linker |
| --- | --- | --- |
| realupper | ~2 us | ~2 us |
| realcat | ~3 us | ~3 us |
| filewrite | ~3 us | ~3 us |
| counter | ~0 us | ~0 us |

Identical: a native component never parses the graph. An earlier version parsed
the full graph in every `decode` and cost ~11 us on realupper (~5x); making the
parse lazy removed that. The graph parse runs only for a component that actually
links core to core (the two-core fixture, the preview1 adapter), where it precedes
a per-request instantiate already dominated by loading the inner core module.

## Multi-core linking: the realloc override is off the guarded path (2026-09-23)

Running a preview1->preview2 adapter component needs a canon-lowered host function
to allocate its result through the realloc the lowering names (the adapter's own,
reached through a shim table), not a `cabi_realloc` export on the calling
instance. `wasm_canon:realloc/3` now consults a per-call override
(`wasm_canon:with_realloc/2`, installed by the linker around the host function)
before the default export call.

The override is one `get/1` on the by-memory result path, and it is `undefined`
for every single-core component (native fixtures), so their path is byte-for-byte
the one they had. This is not on `wasm_exec:run/3`/`branch/3`/`do_call/4` -- the
core-execution path the realbench guard covers -- so it needs no realbench run;
`wasm_canon` is the component ABI, entered only on a component call. The component
suites (vectors, import, resource) that exercise the lowering path stay green.

## Requests on a pool, and what they queued behind

hornbeam serves a CPython reactor per request from 14 `wasm_script_worker`s
and measured 140 to 170 requests a second at 16 to 64 clients, where 14
workers at 47 ms a request would give about 290. `bench/paths/reqbench.erl`
reproduces the shape here: `wasm_python` over `py_reactor.wasm`, hornbeam's
worker options (`runner_min_heap_words => 1_000_000`, the tier on with
`compile_after => 1`), a pool that hands out the most recently freed worker,
and every queue a request can wait on sampled every 10 ms. The machine is a
14-core Mac, 10 performance and 4 efficiency cores.

**Messages per request**, one worker, counted by tracing the servers' receives
over 20 warm requests:

| server | main | this branch |
| --- | ---: | ---: |
| `file_server_2` | 34 | 0 |
| `wasm_worker_reaper` | 10 | 7.6 |
| `wasm_keeper` | 6 | 4 |
| `wasm_code_slots` | 7 | 2 |
| `wasm_cleanup_manager` | 5 | 0.6 |
| `wasm_cleanup_steward_sup` | 3 | 3 |

The file server's 34 were WASI path resolution (`read_link_info`,
`read_file_info`, and `filelib:safe_relative_path/2`'s `read_link`), the
request directory and mounts, staging, and cleanup. Call-time tracing of the
reaper, after the file calls were made raw but while it still wrote its own
journal, put `open`, `rename` and `delete` at about 110 us each under load and
about 430 us of file I/O per request inside the one process; with the journal
on writer processes its own time per request is a few microseconds.

**Main against this branch**, interleaved, both orderings, 64 callers, 10 s per
arm. The load average in this session never came below 77 while the three
rounds ran (macOS background indexing), so read it as the two builds meeting
the same contended machine:

| round, load | main | branch | branch, `restore_ahead` |
| --- | ---: | ---: | ---: |
| 1, 78 to 147 | 179.1 req/s | 190.3 | 183.8 |
| 2, 163 to 203 | 108.3 | 170.5 | 173.9 |
| 3, 178 to 208 | 119.8 | 167.7 | 170.6 |

Queues at 64 callers, the worst arm of each build across the three rounds:

| queue, max / mean | main | branch |
| --- | ---: | ---: |
| `file_server_2` | 18 / 7.07 | 0 / 0 |
| `wasm_worker_reaper` | 31 / 10.67 | 5 / 0.09 |
| `wasm_keeper` | 1 / 0.02 | 2 / 0.06 |
| `wasm_code_slots` | 2 / 0.02 | 2 / 0.03 |

Two more rounds once the indexing eased, same protocol:

| round, load | main | branch | branch, `restore_ahead` |
| --- | ---: | ---: | ---: |
| 4, 19 to 43 | 98.7 req/s | 198.1 | 201.6 |
| 5, 43 to 66 | 127.6 | 187.8 | 211.3 |

`main`'s schedulers were 30 and 38% busy in those, the branch's 67 to 83%.

Under contention `main` does worst: its schedulers were 33 to 37% busy in
rounds 2 and 3 against 70 to 81% for the branch, because every request waited
on the reaper, which waited on the file server. Earlier the same day, with
the load average between 10 and 30 and the arms not interleaved, `main` gave
173 req/s and the branch 202 to 218.

**What is left is CPU.** Microstate accounting over a loaded branch arm: normal
schedulers 74% emulator, 16% other (spinning for work), 7% sleep, under 1%
collection. With 78% of 14 schedulers busy at 210 req/s a request costs about
52 ms of scheduler time against 45 ms of latency alone. A CPython restore is
12 ms alone and 22 ms with 14 at once; eprof puts it almost entirely in
`wasm_memory:scatter_run/3` writing 924k image words and in allocating 43
fresh 1 MiB chunks, which alone and touched costs 4.0 ms, 11.1 ms with 14 at
once, and 2.4 and 5.2 ms with `+MMmcs 30 +MMamcbf 1000000`. That flag is worth
about 3% end to end (210.6 against 217.8 req/s, one pair). Why the chunks are
not reused is in `ATTEMPTS.md`.

**`restore_ahead`**, measured with `bench/paths/phasing_adapter.erl` over the
same guest, one request at a time with 150 ms between them, 60 each, the two
workers alternating in one emulator (load 48 to 75):

| interval, median | per request | `restore_ahead` |
| --- | ---: | ---: |
| mounts and environment | 143 us | 129 us |
| stage | 632 us | 538 us |
| deliver and restore | 14,832 us | 38 us |
| invocation envelope | 28,276 us | 28,250 us |
| first to last callback | 46,351 us | 29,965 us |

The invocation envelope is the same, so forwarding the imports and keeping the
runner costs the guest nothing measurable. An earlier run of 30 each at load
175 had it 4 ms apart in the other direction; that did not reproduce.

It needs idle time between a worker's requests. With `REQBENCH_POOL=fifo`,
which rotates idle workers, and 4 callers: p50 44 ms and 90.6 req/s without
it, 30 ms and 123.4 req/s with it. With the last-in pool and 64 callers there
is no idle time and it adds nothing (the rounds above).

## A CPython request that compiles nothing

hornbeam timed a request's `handle()` from inside Python at about 28 ms, of
which about 12 ms was the reactor compiling and importing the same text every
time: the `BOOT` runner through `PyRun_SimpleString`, the `importlib` spec for
`/main.py`, compiling `main.py` itself, and reading `/context.json`. The agent's
own work was 0.1 to 0.2 ms.

Measured with `bench/paths/phasing_adapter.erl` over `wasm_python`, the compiled
tier on and warm, three workers alternating in one emulator, 40 requests each.
The request is hornbeam's benchmark agent (`hb_bench_layers`'s source plus a
`dispatch`): sent as `main.py` for `handle()`, set once as the entry for
`call()`. The 0.5.0 reactor is the same adapter over the previous
`py_reactor.wasm`, which ignores the new imports.

| arm | T6-T7 median | T6-T7 min | T1-T10 median | T1-T10 min |
| --- | ---: | ---: | ---: | ---: |
| `handle()`, 0.5.0 reactor | 59,122 us | 46,825 us | 88,363 us | 67,430 us |
| `handle()`, this reactor | 40,422 us | 30,949 us | 69,979 us | 54,257 us |
| `call()` | 2,050 us | 1,816 us | 19,905 us | 16,354 us |

Load average 248 to 274: another session's stress run held 14 to 28 `yes`
processes for the whole night this was taken in, so the absolute times are
inflated and the gaps are the result. An earlier pair of the new reactor alone,
load 100 to 200, gave `handle()` 36,796 us and `call()` 1,981 us. The saving is
more than the prompt's 10 ms by a wide margin at every load measured.

## Recycling a restore's memory

A CPython `call()` request, restored and then compared byte by byte with the
memory the restore laid down, changes 29 of the image's 640 pages of 64 KiB,
17 of 160 at 256 KiB and 7 of 40 at 1 MiB. Counted by write rather than by
change, it marks 44 chunks of 64 KiB. A restore that rewrites only those, from
the last instance's memory, in a process with the runner's 1M-word heap floor,
median of 16 after one warm-up, alternating fresh and recycled:

| restore | median | minimum |
| --- | ---: | ---: |
| fresh | 11,979 us | 11,110 us |
| recycled, 64 KiB chunks | 3,907 us | 3,303 us |
| recycled, 256 KiB chunks | 6,092 us | 5,366 us |
| recycled, 1 MiB chunks | 7,450 us | 6,544 us |

What is left of a recycled restore, split with timers around each phase:
instance build 0.2 ms, tables 0.6 ms, the plan 0.2 ms, and the memory: the
44 fresh chunks and the image's runs clipped to them, about 2.8 ms at one
`atomics:put/3` a word.

The mark every store makes, `bench/paths/storebench.erl`, interleaved three
times, minimum of nine: 12.3 ns a store before, 12.6 in a memory that does not
track, 16.7 in one that does with a read before the write, 17.3 with an
unconditional write. On the CPython request with `restore_ahead`, the guest's
call: `handle()` 26.3 ms before and 30.4 after; `call()` 2.34 and 2.49.

Throughput, CPython, 14 workers, 64 callers, `restore_ahead` on, 420 s of warm-up
so each build loads or compiles its tier, three builds interleaved twice:

| round, load | 0.5.0 | main (lean reactor) | recycling |
| --- | ---: | ---: | ---: |
| 1, 57 to 98 | 156.0 | 275.0 | 465.8 |
| 2, 73 to 80 | 127.7 | 200.7 | 368.3 |

The loads were uneven and high, and a first run of the same comparison without
the lean arm gave 0.5.0 128.7 and 165.5 against 333.9 and 290.8. Every round
puts recycling at 1.7x to 1.8x the lean reactor and over 2x 0.5.0.

## Recycling in a worker that does not restore ahead

A default script worker's runner lives for one request, so before 0.7.0 the
memory its instance left died with it and every restore started fresh. The
worker now carries it to the next restore. `bench/paths/reqbench.erl`, CPython,
14 workers, no `restore_ahead`, 420 s of warm-up, 30 s per arm, 0.6.0 and the
branch interleaved in both orders:

| order, load | 0.6.0, 1 caller | branch, 1 caller | 0.6.0, 64 callers | branch, 64 callers |
| --- | ---: | ---: | ---: | ---: |
| 0.6.0 first, 23 to 62 | 34.5 | 49.6 | 233.6 | 346.4 |
| branch first, 38 to 44 | 35.0 | 47.0 | 245.6 | 328.3 |

One caller's p50 went from 28 ms to 19 to 20 ms; 64 callers', from 258 to
273 ms to 185 to 195 ms. That is about 1.4x in both rounds, with schedulers
slightly less busy (64 to 65% against 68 to 73%).

## Compiled wasm against the same work written in Erlang

`bench/paths/gap.erl` runs each kernel as hand-written Erlang, interpreted and
compiled. 0.7.0, OTP 29, one kernel and arm per VM, five interleaved rounds
alternating the order, minimum of five runs per VM, load 11 to 20. The same
Erlang under two arm names differed by 0.6%.

| kernel, per | Erlang | interpreted | compiled | compiled / Erlang | words: Erlang, interpreted, compiled |
| --- | ---: | ---: | ---: | ---: | --- |
| i32 loop, iteration | 1.55 ns | 71.5 | 2.92 | 1.9x | 0, 45, 0 |
| `br_table`, iteration | 1.38 | 123 | 2.96 | 2.1x | 0, 108, 0 |
| FNV-1a 64, iteration | 25.8 | 156 | 50.4 | 1.95x | 6.9, 108, 10.6 |
| xorshift64, iteration | 68.7 | 305 | 150 | 2.2x | 15.7, 87, 27.1 |
| sieve, i8, element | 20.4 | 496 | 62.4 | 3.1x | 0, 209, 0 |
| mandelbrot f64, inner iteration | 21.2 | 290 | 87.4 | 4.1x | 10.3, 427, 20.7 |
| fib(27), call | 1.11 | 84.8 | 7.10 | 6.4x | 0, 109, 5 |
| byte read-modify-write, byte | 10.5 | 201 | 76.5 | 7.3x | 0, 122, 9.5 |
| `call_indirect`, call | 2.49 | 181 | 75.0 | 30x | 0, 129, 20 |

The Erlang memory arms keep one byte per `atomics` slot. The layouts an Erlang
programmer would use lose to the compiled kernel: `array` runs the sieve at
210 ns an element, and a binary rebuilt per lap runs the byte kernel at 3.49 ns
a byte but copies 64 KiB a lap.

The BEAM assembly of each compiled kernel, read against `erlc -S` of the Erlang
arm, names what compiled code pays on top:

- **Signed values.** An unsigned compare is two `band`s before the test, an
  `i32.add` a range test and a correction, a multiply or a shift three more
  operations. The i32 loop body is 14 arithmetic instructions and 4 tests
  against 6 and 1. i64 code does the same on bignum literals.
- **Calls.** Each one calls `wasm_exec:check_depth/2`, which reads
  `max_depth` from a map, passes three extra arguments and answers
  `{[R], Mut}`: exactly 5.00 words per `fib` call and a 6-slot frame against 1.
- **`call_indirect`** leaves generated code on every call: `indirect_out/9`, a
  type check with `lists:member/2`, and `Mod:invoke/6` with an argument list.
- **Floats** are not inlined: all 17 float operations of the mandelbrot loop
  are remote calls to `wasm_exec:op2/3`, and it contains no `fadd` or `fmul`.
- **Packed words.** A byte access reads the whole 64-bit word, and a word at or
  past 2^59 is a heap bignum: 9.6 to 10.4 ns and 0 words for a read-modify-write
  of `0x0102...`, 29.6 to 30.0 ns and 4 words for `0xFF02...`.

## Where a compiled QuickJS run and a CPython request spend their time

`bench/paths/guestprof.erl`, compiled code loaded from the cache, a fresh VM
per run. QuickJS runs a 30,000-iteration loop as a command, 78 to 80 ms at load
5 to 14. Shares from macOS `sample` at 1 ms over 60 runs in each of three VMs;
counts exact and identical to within 8 calls in 6.03M.

| QuickJS | share | calls per run |
| --- | ---: | ---: |
| bignum helpers (`erts_band`, `erts_shift`, `big_*`, `small_to_big`) | 21 to 23% | inlined, not countable |
| `atomics` | 11 to 12% | 2.13M `get`, 0.72M `put` |
| collection | 11 to 16% | |
| generated code, estimated | about 42% | |
| floats, `check_depth`, `call_indirect`, interpreter | under 1% each | 1.3k, 23k, 5k, 0 `run/3` |

Half of the run's 4.0M allocated words are bignums answered by `atomics:get/2`,
and 30.4% of the words it answers are at or past 2^59: 648k per run. Counted
per access on the interpreter, which makes the same accesses: 93% come from
one-byte loads of a packed word; 0.45% are i64 values that are bignums as
values, whatever the layout.

A CPython request, `reqbench`'s guest, 35 to 39 ms at load 2 to 12: the call is
77%, the restore 16%, bignum helpers 1.4 to 2.0%, collection about 1%.
`check_depth` and `call_indirect` are about 1% each, floats under 0.1%, the
interpreter 0. 5.8% of words read are bignums.

Accesses by width, interpreted, one run of each:

| width | QuickJS | CPython request |
| ---: | ---: | ---: |
| 1 byte | 24.1% | 7.0% |
| 2 bytes | 1.3% | 1.5% |
| 4 bytes | 30.4% | 89.6% |
| 8 bytes | 44.2% | 1.9% |

Every 8-byte QuickJS access is an integer; neither guest loads an f64. So for
these two guests the float, call and `call_indirect` gaps above are worth
under 1% each, and the packed word is what costs.

## Signed words, priced

A byte read-modify-write on one word, `unsigned` against `signed` `atomics`,
two runs in fresh VMs at load 10:

| word | unsigned | signed |
| --- | ---: | ---: |
| small bytes | 10.5 ns, 0 words | 10.1 ns, 0 words |
| all ones, or a negative i32 in the high half | 38.4 ns, 2 words | 10.4 ns, 0 words |
| ASCII text | 38.3 ns, 2 words | 37.3 ns, 2 words |

Signed storage makes a word whose top five bits are equal small; it does
nothing for arbitrary bytes. Of QuickJS's 648k bignum words, 0.3% would become
small; of CPython's, 23% (1.3% of its words). Not built.

## Default heap floors for runners

The floors measured in "~~The 26 ms~~. Found: it is the runner's own garbage
collection" are now each adapter's `defaults/0`: 200,000 words for Lua and
QuickJS, 1,000,000 for CPython. So a worker started with no floor option gets
them. The gates were fixed before the run: interpreted Lua and QuickJS at
least 30% faster with a default worker, and the compiled tier not worse.

Each arm is a fresh VM with `+S 10:10` and one worker. The options are only
the path, `root` and the guest's limits: `wasm_lua:limits()`,
QuickJS's documented 16 M-word limits, and `wasm_python:limits()`. Compiled
adds `fuel => infinity, compile => true, compile_after => 1` and warms until
`wasm_jit:counts()` shows `entered`; every compiled VM printed `cached => 1`,
from a 0700 cache under `$HOME`. The snapshot store and the code cache were
filled in an earlier pass that is not in the tables. Each arm then answered
20 warm-up requests and 200 timed ones (CPython: 100). Baseline is
`git archive origin/main` (0.7.0), with the same fixtures. There were three
rounds, and the order alternated between them. Load was 18.0 at the start of
round 1, 8.3 at round 2, 5.7 at round 3 and 5.6 at the end. Values are in ms
as min / p50 / p99, one row per round:

| guest, tier | 0.7.0 | default floors |
| --- | ---: | ---: |
| Lua, interpreted | 24.3 / 26.9 / 115.8 | 10.0 / 10.5 / 16.8 |
| | 23.8 / 25.7 / 28.1 | 9.2 / 10.3 / 11.7 |
| | 24.5 / 25.9 / 28.4 | 10.1 / 10.6 / 11.4 |
| QuickJS, interpreted | 46.6 / 55.9 / 67.2 | 19.3 / 19.9 / 20.6 |
| | 45.4 / 53.6 / 61.1 | 19.5 / 20.3 / 26.6 |
| | 46.4 / 55.6 / 67.9 | 19.4 / 20.0 / 21.2 |
| CPython, interpreted | 128.5 / 140.5 / 149.1 | 42.8 / 43.9 / 45.2 |
| | 127.3 / 138.8 / 148.1 | 42.6 / 43.7 / 44.8 |
| | 128.3 / 142.2 / 150.6 | 42.6 / 43.8 / 47.8 |
| Lua, compiled | 3.5 / 4.1 / 4.9 | 2.8 / 3.2 / 3.9 |
| | 3.7 / 4.2 / 4.7 | 2.7 / 3.1 / 3.9 |
| | 3.6 / 4.0 / 4.6 | 2.8 / 3.2 / 4.1 |
| QuickJS, compiled | 6.4 / 7.0 / 7.5 | 5.2 / 5.9 / 6.4 |
| | 6.3 / 7.0 / 7.9 | 5.3 / 5.9 / 6.5 |
| | 6.7 / 7.3 / 8.0 | 5.4 / 6.0 / 6.6 |
| CPython, compiled | 19.7 / 20.3 / 21.2 | 15.5 / 17.2 / 17.8 |
| | 18.9 / 20.1 / 21.2 | 16.1 / 17.1 / 18.2 |
| | 19.7 / 21.0 / 22.2 | 16.3 / 17.5 / 18.5 |

By median p50, interpreted Lua is 59% faster (25.9 to 10.5 ms), QuickJS 64%
(55.6 to 20.0 ms) and CPython 69% (140.5 to 43.8 ms). Both gates pass. Compiled
is also faster, not merely not worse: Lua is 4.1 to 3.2 ms, QuickJS 7.0 to 5.9
ms and CPython 20.3 to 17.2 ms. In every row, the floored arm's worst p99 is
under the 0.7.0 arm's best min, apart from Lua and QuickJS compiled, where the
two overlap by under a millisecond.

**What it costs.** Collections per request and the largest heap block any
process under the worker reached, read from `garbage_collection` trace events
over ten further requests. The worker's own events are excluded, so this is
the runner. The figures were identical in every round:

| guest, tier | collections, 0.7.0 | floors | peak heap, 0.7.0 | floors |
| --- | ---: | ---: | ---: | ---: |
| Lua, interpreted | 78 to 80 | 17 | 954,562 words | 1,151,213 |
| QuickJS, interpreted | 83 to 85 | 28 | 1,396,207 | 1,151,213 |
| CPython, interpreted | 77 to 78 | 15 | 2,805,586 | 3,166,829 |
| Lua, compiled | 30 | 5 | 139,267 | 318,187 |
| QuickJS, compiled | 22 | 5 | 225,340 | 318,187 |
| CPython, compiled | 18 | 5 | 1,396,207 | 2,878,936 |

Interpreted, the peak moves by one heap-size class, up for Lua and CPython
and down for QuickJS: the floor is small beside what an interpreted request
grows to anyway. Compiled, where a request allocates little, the floor is the peak for
Lua and QuickJS. That is 318,187 words, 2.5 MB, against 1.1 and 1.8 MB. For
CPython it roughly doubles the peak, to 23 MB from 11 MB. That memory is held
only while a request runs, because the runner dies at the end of each request.

**No default capture floor for CPython.** The capture floor measured at 5x on a
worker start, 2,000,000 words, is not a default. On this branch, four fresh
starts at `wasm_python:limits()`, whose ceiling is 16,777,216 words, with
`capture_min_heap_words => 2_000_000` and no `snapshot_dir`: three died with
`the capture died` and one started, each after 17 to 19 s, at load 4.6 to 8.4.
That is the `ATTEMPTS.md` result again: the floor raises the baseline under an
unchanged ceiling. A default cannot know the caller raised `max_heap_words`,
so the capture floor stays an option, set beside 32 M words as
`docs/python.md` shows. Lua's capture also rules out a no-room Lua test: a
Lua worker does not start under 1,000,000 words (its capture dies) and does at
2,000,000, while the 200,000 default lacks room only under 400,000.

## Compiled CPython's floor, by tier

The section above gives CPython 1,000,000 words on both tiers. On the compiled
tier that floor still lets the heap grow once mid-request, so the default now
depends on the tier: `defaults/1` is asked with the worker's limits, and
`wasm_python` answers 1,500,000 when `compile => true` and `fuel => infinity`,
1,000,000 otherwise.

One CPython worker per fresh VM, `+S 10:10`, built from c5ae8f9, the
`reqbench` CPython guest and request, `wasm_python:limits()` with
`max_heap_words` raised to 32 M words. Compiled adds `fuel => infinity,
compile => true, compile_after => 1, compile_quality => baseline` and warms
until `entered`, then 40 more; every compiled VM loaded its code from the
cache. 100 timed requests per arm, then collections and the peak heap block
from `garbage_collection` trace events over 20 more. Three rounds over
0 to 2,000,000, order reversed on the middle one, load 5.2 to 12.3; then four
rounds over 400,000 to 2,000,000 with the order alternating, load 6.4 to 8.6.
Collections and peak were the same in every round. p50 in ms:

| floor | class | compiled p50 | collections | peak heap |
| ---: | ---: | ---: | ---: | ---: |
| 0 | 233 | 23.6 / 25.3 / 24.4 | 18 | 1,396,207 |
| 100,000 | 121,536 | 23.5 / 22.1 / 23.1 | 14 | 1,347,864 |
| 200,000 | 318,187 | 22.0 / 21.3 / 23.0 | 8.5 | 1,347,864 |
| 400,000 | 514,838 | 21.5 / 21.9 / 23.0 | 6 | 1,666,052 |
| 600,000 | 833,026 | 21.5 / 20.7 / 22.2 | 5 | 1,999,262 |
| 1,000,000 | 1,199,557 | 21.6 / 21.1 / 20.6 | 5 | 2,878,936 |
| 1,500,000 | 1,727,361 | (rounds 4 to 7 only) | 4 | 1,727,361 |
| 2,000,000 | 2,072,833 | 20.0 / 19.5 / 20.5 | 4 | 2,072,833 |

At 1,000,000 the peak is 2.88 M words: the heap outgrows its floor and is
reallocated mid-request. At 1,500,000 and above the floor is the peak. In the
four paired rounds, p50 at 1,000,000 then 1,500,000: 21.3 / 20.7, 21.9 / 20.8,
21.8 / 21.0, 21.7 / 20.5. 1,500,000 was faster in every round, by 0.6 to
1.2 ms (3 to 6%). 2,000,000 was within about a millisecond of 1,500,000 either
way (20.2, 19.7, 20.5, 21.9) for a floor a fifth larger.

Interpreted, p50 in ms over the three rounds:

| floor | p50 | collections | peak heap |
| ---: | ---: | ---: | ---: |
| 0 | 141.2 / 144.5 / 142.4 | 77 to 78 | 2,805,586 |
| 400,000 | 74.3 / 77.1 / 76.7 | 33 | 3,002,237 |
| 1,000,000 | 44.0 / 45.0 / 45.8 | 15 | 3,166,829 |
| 2,000,000 | 42.9 / 43.5 / 44.2 | 10 | 5,057,711 |

2,000,000 buys about a millisecond for 60% more peak heap, so 1,000,000 stays
the interpreter's default.

Both defaults fit under `wasm_python:limits()`'s 16 M words and under the
untrusted preset's 8 M with the worker's 2x headroom: 3 M words at most.

## Default floors in a pool

The question a host asks is what the floors cost across a pool. Ten workers
per fresh VM, `+S 10:10`, built from c5ae8f9, a last-in pool of idle workers,
64 and then 256 callers each looping on the `reqbench` request, 10 s of
warm-up (compiled: until `entered`), then 20 s timed. Limits as above, QuickJS
with no limits beyond the tier's. Each arm is the adapter's default floor
against `runner_min_heap_words => 0`, plus CPython at 1,500,000. Two rounds,
the second in reverse order. Load was 18 to 69 in round 1 and 20 to 135 in
round 2, which is why only ratios within a round are read.

Throughput in req/s, round 1 then 2:

| guest | callers | floor off | floor on | change |
| --- | ---: | ---: | ---: | ---: |
| Lua, compiled | 64 | 999.0 / 1066.6 | 1146.4 / 1202.8 | +15%, +13% |
| | 256 | 1062.9 / 1042.0 | 1226.6 / 1225.2 | +15%, +18% |
| QuickJS, compiled | 64 | 730.0 / 755.1 | 825.3 / 834.0 | +13%, +10% |
| | 256 | 738.2 / 775.2 | 831.3 / 836.8 | +13%, +8% |
| CPython, compiled, 1,000,000 | 64 | 287.4 / 278.1 | 336.0 / 345.6 | +17%, +24% |
| | 256 | 297.8 / 294.4 | 355.6 / 351.1 | +19%, +19% |
| CPython, compiled, 1,500,000 | 64 | 287.4 / 278.1 | 370.0 / 373.5 | +29%, +34% |
| | 256 | 297.8 / 294.4 | 385.1 / 383.6 | +29%, +30% |
| Lua, interpreted | 64 | 253.8 / 248.8 | 557.5 / 540.4 | 2.2x, 2.2x |
| | 256 | 259.1 / 256.1 | 548.5 / 549.8 | 2.1x, 2.1x |

With the floors, p99 fell in every arm, for example Lua compiled at 256
callers 275 to 236 ms and CPython at 1,500,000 934 to 726 ms. The collector's
share of scheduler time (`msacc`) fell from 8.9 to 9.6% to 0.9% on Lua
compiled, 7.4 to 7.8% to 1.0% on QuickJS and 4.4 to 4.6% to 1.2 to 1.3% on
CPython. `mseg_alloc` calls for the heap allocator fell 4.0 to 4.7x on Lua
compiled, 3.3 to 3.6x on QuickJS, 2.5 to 3.7x on CPython and 2.0 to 2.1x on
Lua interpreted.

**Memory.** Mean `erlang:memory(total)`, sampled every 10 ms, floor on minus
floor off: Lua compiled +17.1 to 17.8 MB, QuickJS +12.7 to 13.3 MB, CPython
+51.1 to 54.7 MB at 1,000,000 and +52.6 to 56.1 MB at 1,500,000, Lua
interpreted +14.4 to 15.7 MB. It did not grow from 64 callers to 256: a floor
is held by a runner while it executes, a worker runs one request at a time,
and a queued request has no runner. So the bound is floor x busy workers,
about 10 here.

Peak OS RSS went the other way on CPython, 114 to 291 MB lower with the floor,
and up on Lua and QuickJS, 100 to 258 MB higher. The next section explains
both, and the CPython half turned out to be the operating system's doing.

**Little's law, as an extrapolation and not a measurement.** Busy workers =
rate x time per request, and time per request is 10 workers / measured
throughput. At 10,000 req/s, using the round means and the per-busy-worker
memory above:

| guest | busy workers, off | on | fewer | held by floors |
| --- | ---: | ---: | ---: | ---: |
| Lua, compiled | 96 | 83 | 13% | about 145 MB |
| QuickJS, compiled | 133 | 120 | 10% | about 155 MB |
| CPython, compiled, 1,500,000 | 346 | 265 | 23% | 1.4 to 1.5 GB |
| Lua, interpreted | 393 | 182 | 54% | about 280 MB |

## Why RSS rose more than `erlang:memory` with the floors

**The segment cache holds the freed runner heaps.** A 200,000-word floor
rounds to a 318,187-word heap, about 2.5 MB, above `eheap_alloc`'s
single-block threshold (`sbct` 524,288 bytes; `lmbcs` 5 MB, `acul` 45 and
`as aoffcbf` are the defaults already). So each floored runner heap is a
single-block carrier. A runner exits after its request and the carrier goes
to `mseg`, which keeps up to 10 segments per instance (`mcs` 10) across 11
instances: about 73 cached segments, roughly 185 MB of dirty pages that RSS
counts and `erlang:memory` does not. Sampled every 100 ms, about 10.5
single-block heap carriers were live with the floors on (24 MB, one per busy
runner) against about 11 small ones (4.5 MB) with them off. Standalone, five
floored processes exiting took single-block bytes to 0, cached segments from
13 to 18, and left RSS where it was. `footprint` agreed with `ps` (Lua with
floors: 283 to 314 MB against 218 to 322), and the extra showed as dirty
untagged regions, so it is not pages freed with `MADV_FREE`.

Ten workers, 64 callers, two interleaved rounds gated on a load under 20, RSS
max / mean in MB:

| | off | on | on, `+MMmcs 0` | on, `+MMmcs 2` | off, `+MMmcs 0` |
| --- | ---: | ---: | ---: | ---: | ---: |
| Lua compiled | 182 / 150 | 284 / 261 | 185 / 151 | 220 / 194 | 163 / 126 |
| QuickJS compiled | 336 / 317 | 568 / 496 | 382 / 317 | 404 / 332 | 272 / 260 |

`+MMmcs 0` closes Lua's gap and takes QuickJS's from about 230 MB to about 45.
Throughput is not settled: the rounds varied by 30 to 60% from load outside
the lock, and Lua with the floor and `+MMmcs 0` ran at 818 req/s against 760
without the flag, which is inside that. A quiet machine and five pairs are
needed before a throughput claim either way.

Tried in a first pass at load 30 to 190, so only their memory counts, RSS
max / mean in MB with the floors alone at Lua 272 / 229 and QuickJS 568 / 490:
`+MHsbct 4096` 323 / 295 and 566 / 509 (the heaps move into 5 MB multiblock
carriers, which are cached the same way); with `+MHlmbcs 20480` as well,
377 / 333 and 642 / 565; `+MHlmbcs 20480` alone 349 / 330 and 603 / 559;
`+MHacul 0` 296 / 283 and 572 / 546; `+MHramv true` 320 / 279 and 441 / 404,
mixed; `+MHmmbcs 32768` 369 / 345 and 586 / 556, and it pins a main carrier
per instance. A floor small enough to stay under `sbct` would be under 65,536
words, which gives up the collection it exists to save.

**CPython's lower RSS was the machine.** It did not reproduce: gated, floors
on read 1,356 / 1,301 against 1,189 / 1,150 off. The machine had about 300 MB
free, a compressor holding about 44 GB and 8 GB of swap in use, and CPython's
`footprint` exceeded its `ps` RSS by up to 400 MB: idle pages, cached segments
among them, were being compressed out of RSS. By footprint, two rounds each:
off 1,609 and 1,318 MB, on 1,668 and 1,658, on with `+MMmcs 0` 1,309 and
1,315, off with `+MMmcs 0` 1,447 and 1,458. With the cache off, the floor
saves about 140 MB: an unfloored runner grows through about 3x as many
collections and 2.5x the segment calls (56k to 76k against 24k to 27k), each
new heap size a 10 to 130 MB carrier alongside the one it outgrew.

`docs/tuning.md` gives the flag, and the trade against `+MMmcs 30`, which makes
concurrent restores cheaper: a larger cache is faster allocation, a smaller one
is memory returned sooner.

## Lowering once per module, not once per request

A request builds its instance in a fresh runner, and the validation context,
the function table and every lowered body lived in that runner's dictionary,
so every request built them again. The module cache now publishes the first
two with the module and the bodies the first request lowered beside it, under
`{wasm_ir_shared, Hash, Fuse}`.

`bench/paths/lowbench.erl`, a default worker, no `restore_ahead`, `+S 10:10`,
60 timed requests per run after 30 requests and 3 s of warm-up (10 s for the
compiled arm), 3 interleaved fresh-VM rounds against main with the default
heap floors (#49). Load averages 2.6 to 9.5.

| guest, tier | #49 median | branch median | change |
| --- | ---: | ---: | ---: |
| Lua, interpreted | 9.27 ms | 6.77 ms | -27% |
| QuickJS, interpreted | 17.85 ms | 11.12 ms | -38% |
| CPython, interpreted | 39.97 ms | 25.43 ms | -36% |
| CPython, compiled | 18.33 ms | 16.05 ms | -12% |

`realbench` QuickJS, 5 pairs each tier, both orders, three runs each: median
1697 ms against 1679 interpreted, 130.9 against 134.3 compiled, minimums 1581
against 1620 and 125.4 against 125.1. Flat; the call path is not touched.

The first request of a fresh node publishes, in the runner that destroys its
instance: 1.7 ms for Lua, 4.7 ms for QuickJS, 9.6 to 11.9 ms for CPython. Its
wall was 23 to 26 ms against 23 to 26 (Lua), 38 to 47 against 32 to 45
(QuickJS) and 74 to 78 against 77 to 84 (CPython). The table was measured with
the publish called from `wasm_instance:release/1`; it moved to `wasm:destroy/1`
unchanged, to keep `wasm_instance` from calling the cache, and one run each
afterwards gave Lua 7.48 ms with a 1.8 ms publish and QuickJS 11.84 ms with
5.2 ms, the same bodies to the word.

What stays resident per module: the published bodies are 248,022 words for
Lua (1.9 MiB), 657,209 for QuickJS (5.0 MiB) and 1,162,237 for CPython
(8.9 MiB); the context and function table add 0.16, 0.35 and 2.8 MiB to the
module's own entry.

They share the module's entry rather than a key of their own because a
`persistent_term` preserves sharing only within one term. Published apart, the
function table took 30.4 M words for CPython against 15.2 M for the whole
module, since it carried its own copy of every raw body.

A term read from `persistent_term` and put in the process dictionary is not
copied: a process that put a 2 M-word literal there and collected had the same
610-word heap before and after.

## A compiled worker's first request, with the code cache warm

`compiled => true` preloads the cached artifact at worker start. The question
is which request first runs compiled, and what the start pays for it.
`bench/paths/firstreq.erl`, one worker per fresh VM, `+S 10:10`, code cache and
snapshot directory under `~/.cache` (`0700`), each filled by a warm VM of the
same build, every measured VM reporting `cached => 1`. The 0.7.0 arm asks for
the tier with the four keys spelled out in `limits`, since it has no option.
Three rounds, order alternating, load 4.9 to 5.3:

| guest | build | start, ms | first compiled request | its latency, ms | steady p50, ms |
| --- | --- | ---: | ---: | ---: | ---: |
| Lua | 0.7.0 | 57.5 to 60.3 | 9 to 10 | 5.8 to 6.6 | 4.81 to 5.38 |
| Lua | branch | 251.2 to 253.5 | **1** | 17.7 to 21.5 | 4.60 to 5.48 |
| QuickJS | 0.7.0 | 208.2 to 226.1 | 13 to 23 | 9.4 to 9.5 | 8.31 to 8.94 |
| QuickJS | branch | 1213.5 to 1227.8 | **1** | 22.0 to 23.5 | 8.05 to 8.83 |
| CPython | 0.7.0 | 1021.7 to 1100.8 | 61 to 62 | 21.6 to 23.0 | 20.12 to 20.95 |
| CPython | branch | 3765.0 to 3796.4 | **1** | 50.7 to 54.2 | 20.03 to 20.98 |

The first compiled request is slower than a steady one because it is also the
VM's first request. Against 0.7.0's first request, which interprets, it is
faster: a second set of three rounds, at load 59 to 80, gave request 1 at 17.2
to 30.4 ms against 34.7 to 40.4 on Lua, 21.9 to 22.4 against 69.7 to 72.3 on
QuickJS, and 49.3 to 52.9 against 78.3 to 92.1 on CPython, with the same
start times and first-compiled request numbers as above.

**The start gate (at most 10% added) fails for the first worker on a node**,
by +0.19 s on Lua, +1.0 s on QuickJS and +2.7 s on CPython. That is why the
blocking preload became `preload => wait` and the default is `async`; see the
next section.
All of the difference is `code:load_binary/3` of the artifact, which is the
emulator translating it to native code, timed alone: 206 ms for Lua's 4.3 MB,
1107 ms for QuickJS's 12.4 MB, 2872 ms for CPython's 19.3 MB; the read is 1 ms
and the digest 11 to 17 ms. 0.7.0 pays the same load, in the compiler a request
starts, while the early requests interpret. A second worker on the same node
finds the module resident and starts as it did: 0.9 to 1.3 ms on Lua, 1.9 to
2.7 on QuickJS, 37.1 to 37.9 on CPython, in both builds.

## What a code load holds up, and `preload => async`

`async` first started the preload at worker start and returned. Its request
1 then took the whole load: 190 to 230 ms on Lua, 1.0 to 1.15 s on QuickJS,
2.6 to 2.8 s on CPython. An earlier version of this section put that down to
the load pausing every process on the node. That was wrong, and the probe
behind it was measuring something else.

**What does not wait.** `+S 10:10`, the QuickJS artifact (12.4 MB) prepared
while a ticker wakes every 1 ms, and a second ticker runs in a separate VM:

| loader on | ticker bound to 2 | ticker unbound | ticker in another VM |
| --- | ---: | ---: | ---: |
| scheduler 2 (by chance) | 979 ms gap | 979 ms gap | 2 ms |
| scheduler 1 (bound) | 2 ms | 2 ms | 3 ms |
| scheduler 7 (by chance) | 2 ms | 2 ms | 5 ms |
| scheduler 1 (bound) | 2 ms | 2 ms | 2 ms |

The first probe's 995 ms gap was a ticker that shared the loader's scheduler.
With the loader bound to scheduler 1, a process idle on scheduler 3 answers a
message at once, a 1 ms `receive after` on scheduler 7 takes 2 ms, and
`ets:new/2` and `atomics:info/1` return at once.

**What does wait.** `erlang:prepare_loading/2` does not yield, and two things
wait for the whole of it, 0.9 s for QuickJS:

- **Any other module load.** With the loader bound to scheduler 1,
  `code:ensure_loaded(json)` from scheduler 10 at 90 ms returned at 917 ms, and
  `persistent_term:put/2` from scheduler 10 at 920 ms. In a traced worker the
  code server went into `erlang:finish_loading/1` for the runner's `sets` at
  262 ms and trapped (`erlang:bif_return_trap/2`) until 1174 ms, 0.1 ms after
  the preload's `prepare_loading` returned.
- **Processes queued on the loader's scheduler.** In the same trace the
  worker, the runner and the caller went off scheduler 1 at 280.7 ms and came
  back, on scheduler 2, at 936.8 ms: nothing took them from the busy
  scheduler's queue until then.

**Why request 1 took the load.** Traced, request 1 of an interactive node
loads `json`, `array` and `sets` on first use. `json` and `array` finished at
190 ms, the preload's `prepare_loading` began at 195.5 ms, and `sets`
(`load_ok`, 228.7 ms) came back at 1085.2 ms, 11 ms after the prepare
returned. With those three loaded before the request, the same request
interpreted in 52 ms while the load ran. `wasm_jit:maybe_adopt` does not
wait: a slot that is `loading` is not resident, and the call interprets.

**So `async` now claims at start and loads after the first request has
answered.** It reads the manifest and the artifact and claims the slot at
start, so the compile that request 1 asks for finds the slot `loading` and
does not start an uncached one, and it loads once request 1 has answered.
That removes the module loads from the window. It cannot remove the second
effect: a process queued on the loader's scheduler still waits.

`bench/paths/firstreq.erl`, every module of `wasm`, `stdlib` and `kernel`
loaded before the start (`FIRSTREQ_LOADALL=1`, as an embedded release does),
three arms per guest in fresh VMs, order reversed each round, three rounds,
load 49 to 57. `ready` is from the start of `start_link/2` to the answer of
the first compiled request; `worst` is the slowest request up to it:

| guest | arm | start, ms | req 1, ms | first compiled | worst, ms | ready, ms |
| --- | --- | ---: | ---: | --- | ---: | ---: |
| Lua | 0.7.0 | 39.1 to 42.0 | 26.2 to 27.8 | 9 to 10 | 28.2 to 32.0 | 267 to 288 |
| Lua | async | 39.1 to 41.9 | 26.7 to 210.7 | 2 to 10 | 29.7 to 210.7 | 256 to 295 |
| Lua | wait | 219.0 to 222.9 | 5.7 to 6.0 | **1** | 5.7 to 6.0 | 225 to 229 |
| QuickJS | 0.7.0 | 185.1 to 196.0 | 53.0 to 55.5 | 3 to 23 | 59.1 to 969.1 | 1218 to 1313 |
| QuickJS | async | 183.8 to 202.6 | 56.4 to 744.2 | 6 to 22 | 65.0 to 847.3 | 1243 to 1268 |
| QuickJS | wait | 1140.3 to 1154.2 | 9.1 to 10.3 | **1** | 9.1 to 10.3 | 1149 to 1164 |
| CPython | 0.7.0 | 865.5 to 907.6 | 48.2 to 57.2 | 61 to 63 | 53.8 to 66.2 | 3674 to 3733 |
| CPython | async | 903.5 to 930.3 | 49.2 to 2641.8 | 2 to 56 | 59.5 to 2641.8 | 3565 to 3647 |
| CPython | wait | 3424.6 to 3525.1 | 27.3 to 31.1 | **1** | 27.3 to 31.1 | 3452 to 3556 |

Steady compiled p50 is the same in every arm: 4.07 to 4.24 ms on Lua, 7.12 to
7.30 on QuickJS, 18.35 to 18.83 on CPython.

In four `async` runs of nine, the caller of request 1 was queued on the
loader's scheduler and got its answer only when the load ended; in the other
five nothing waited. 0.7.0 has the same exposure, where its compiler loads
the cached artifact: one QuickJS run above has a 969 ms request. `async`
starts as 0.7.0 does and is ready no later; `wait` is the only arm in which no
request waits, because the load is over before traffic.

`wasm_jit:counts/0` called between two requests also waited for the load in
this harness, and why is not established: `atomics:info/1` and
`counters:get/2` alone do not. The harness reads the `entered` counter
directly.

## The preload loads on the last scheduler

The gate above kept the load out of request 1's module loads but not out of
its latency. A cold-start run against 0.7.0 still had CPython's request 1 at
2.75 to 2.99 s in 4 rounds of 5 under `async`.

**Timeline.** Probes (an ETS insert with the scheduler id, no tracer: a
tracer keeps the other schedulers awake and hid the stall in 4 traced runs of
4) in the preload, the worker and the caller, CPython, warm cache, `+S 10:10`:

| ms | scheduler | event |
| ---: | ---: | --- |
| 942.6 | 1 | `start_link/2` returns, request 1 submitted |
| 955.5 | 3 | preload has read and claimed, waits at the gate |
| 991.2 to 1002.4 | 1 | runner's IR `persistent_term:put` |
| 1002.6 | 1 | worker replies (`publish`), gate opens |
| 1002.6 | 1 | preload starts `code:load_binary/3` |
| 3641.3 | 1 | worker receives the caller's `consumed` call |
| 3660.6 | 1 | caller's `run/2` returns: request 1 is 2,718 ms |
| 3661.0 | 1 | load ends |

The gate held: the load never began before the answer. But the preload had
been compacted onto scheduler 1 with the worker and the caller, and
`prepare_loading` does not yield, so the `consumed` call that `run/2` makes
after the answer waited out the load. In another run the three were on
scheduler 2 and request 1 took 64 ms, and request 6 took 2.54 s once they
came back to scheduler 1.

**Fix.** `wasm_jit` binds the loading process to the last online scheduler
for the length of `code:load_binary/3` (`process_flag(scheduler, N)`, not
documented), which compaction empties first. The same probe with the binding:
0 stalls in 6 starts, the load on scheduler 10 every time. Module loads and
`persistent_term:put/2` elsewhere still wait for a load, as above.

`combined/cmb.erl` lat mode, five interleaved fresh-VM rounds, `+S 10:10`,
warm caches, HEAD (`head`) against the fix. One-minute load 3.2 to 12.0.
Per round, in ms; `worst` is the slowest request before the first compiled
one, `first` its number:

| guest | preload | build | start | req 1 | worst | first |
| --- | --- | --- | --- | --- | --- | --- |
| CPython | async | head | 872 to 908 | 57.5 71.4 **2702 2716** 60.7 | **2611 2676 2702 2716** 60.7 | 3 3 2 2 94 |
| CPython | async | fix | 895 to 977 | 65.7 62.0 60.2 61.2 60.8 | 65.7 62.0 60.2 75.2 60.8 | 90 93 92 92 90 |
| CPython | wait | head | 3532 to 3595 | 24.9 to 27.5 | same | 1 |
| CPython | wait | fix | 3499 to 3609 | 24.8 to 27.5 | same | 1 |
| QuickJS | async | head | 151 to 166 | 25.1 to 29.7 | 28.5 **936 980** 29.7 25.4 | 84 8 3 84 84 |
| QuickJS | async | fix | 151 to 166 | 24.6 to 26.9 | 24.6 to 35.8 | 83 to 85 |
| QuickJS | wait | head | 1146 to 1166 | 8.5 to 9.1 | same | 1 |
| QuickJS | wait | fix | 1140 to 1188 | 8.5 to 10.8 | same | 1 |
| Lua | async | head | 37.1 to 42.6 | 12.9 to 15.6 | 13.3 15.6 **166 180** 12.9 | 28 28 7 4 26 |
| Lua | async | fix | 37.8 to 39.2 | 12.7 to 13.1 | 13.1 to 13.6 | 27 or 28 |
| Lua | wait | head | 221 to 233 | 5.1 to 5.3 | same | 1 |
| Lua | wait | fix | 224 to 242 | 5.4 to 7.6 | same | 1 |

A small `first` under head is the stall: requests queued behind the load and
the next one found it done. Under the fix they interpret through it, about
90 CPython requests in the 2.7 s, and the load lands at the same time.

**Withdrawn.** The binding and `async` went, and a compiled worker now loads at
start, as `wait` did. The binding relied on `process_flag(scheduler, N)`,
which OTP does not document, and `async` kept clear of requests only because
of it: without it, `async` was 0.7.0's behaviour, a load that can stall
whichever requests share its scheduler, only later. Loading at start gives the
guarantee with public calls only: no request waits for the load, request 1 is
compiled, and the first worker on a node pays for it.

The same `cmb.erl` lat mode with a second worker started after the first
one's steady requests: five interleaved fresh-VM rounds, `+S 10:10`, head
(`async` with the binding) against loading at start (`new`), with 0.7.0
(`base`) for the second worker. Head and new share one warm cache. One-minute
load 5.0 to 15.7. In ms, per round, or the range of five:

| guest | tier | build | start | req 1 | first compiled | 2nd start | steady p50 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| CPython | compiled | base | 961 to 1079 | 155 to 172 | 3 to 21 | 40.2 to 41.2 | 23.4 to 25.6 |
| CPython | compiled | head | 957 to 1053 | 60.9 to 70.0 | 88 to 92 | 23.2 to 24.1 | 17.2 to 17.9 |
| CPython | compiled | new | 3670 to 3864 | 25.3 to 28.8 | 1 | 22.9 to 24.5 | 16.8 to 17.9 |
| CPython | interp | head | 954 to 1075 | 58.4 to 63.6 | | 22.6 to 23.5 | 26.7 to 28.2 |
| CPython | interp | new | 956 to 1011 | 59.1 to 61.3 | | 22.2 to 23.2 | 26.9 to 28.4 |
| QuickJS | compiled | base | 211 to 220 | 56.3 to 64.4 | 21 or 22 | 2.1 or 2.2 | 8.6 to 9.4 |
| QuickJS | compiled | head | 173 to 188 | 25.8 to 29.4 | 69 to 81 | 2.0 or 2.1 | 7.6 to 8.2 |
| QuickJS | compiled | new | 1188 to 1232 | 9.2 to 10.2 | 1 | 2.1 to 2.9 | 7.5 to 8.2 |
| QuickJS | interp | head | 176 to 187 | 26.1 to 29.7 | | 2.0 or 2.1 | 12.1 to 13.9 |
| QuickJS | interp | new | 178 to 193 | 25.8 to 29.4 | | 2.1 to 2.4 | 12.2 to 13.1 |
| Lua | compiled | base | 44.1 to 48.0 | 28.6 to 35.3 | 3 to 10 | 1.0 or 1.1 | 4.9 to 5.6 |
| Lua | compiled | head | 40.5 to 45.9 | 14.0 to 15.3 | 24 to 27 | 1.0 to 1.2 | 3.9 to 4.2 |
| Lua | compiled | new | 232 to 244 | 5.3 to 6.9 | 1 | 1.1 to 1.3 | 4.1 to 4.6 |
| Lua | interp | head | 40.8 to 81.6 | 12.8 to 14.3 | | 1.1 or 1.2 | 7.1 to 7.8 |
| Lua | interp | new | 40.3 to 44.7 | 13.1 to 14.2 | | 1.0 to 1.7 | 7.3 to 8.1 |

Request 1 of a compiled worker enters generated code in every round, inside
the gates set before the run (30, 11 and 8 ms). The first worker's start grows
by the load, as `wait` measured it; the second worker's start, a worker that
does not compile, and the steady request are where head has them.

## What a decoded module keeps of its input

The decoder matched custom sections, data segments and names longer than 64
bytes out of the input as sub-binaries, and a sub-binary keeps the whole input
alive off heap. So a module, and the `persistent_term` entry the cache made of
it, pinned the entire `.wasm`: for the CPython reactor, 31 MB, 23 MB of which
is DWARF nothing reads. The decoder now copies what it keeps and drops
`.debug_*` sections.

`bench/paths/retainbench.erl`, one fresh VM per file, 0.7.0 and the branch
interleaved three times in both orders, load 10 to 25. "Held" is the binary
memory given back when the only process holding the module exits;
`wasm:compile/1` is decode and validate, minimum of three:

| module | size | held, 0.7.0 | held, branch | compile, 0.7.0 | compile, branch |
| --- | ---: | ---: | ---: | ---: | ---: |
| `py_reactor.wasm` | 30.9 MB | 30.9 MB | 3.40 MB | 464 ms | 485 ms |
| `qjs_reactor.wasm` | 1.35 MB | 1.35 MB | 105 KB | 119 ms | 118 ms |
| `qjs.wasm` | 1.84 MB | 1.84 MB | 552 KB | 142 ms | 146 ms |

What is held now is the data segments (3.17 MB of the CPython reactor's,
488 KB of QuickJS's) and the name section. Compile time moves within the run
to run spread of each arm (464 to 507 ms and 486 to 495 ms on CPython).

## A precompiled CPython standard library

The reactor's standard library shipped as 554 `.py` files and no `.pyc`, so a
module a request imported that was not in the image was compiled in that
request. The build now compiles the library with its own host interpreter,
strips the DWARF from the artifact (30.9 MB to 7.4), and the shim ends its
start with a throwaway `compile()` and `gc.collect(); gc.freeze()`.

Each of the three parts is needed. A trivial request, interpreted, on the
precompiled library: 1,430 ms with neither, 237 ms with the `compile()` alone,
138 ms with both, against 134 ms for the build that compiled its library at
start. The `compile()` is 1.24 s of the first: the first call after start pays
a one-time setup, and a start that loads every module from a `.pyc` compiles
nothing through it. The rest is a cyclic collection due just after the
capture and so due in every request.

Old fixture against new, `psplit.erl` from the investigation (one fresh VM
per fixture, tier and variant, fixtures alternating, `+S 10:10`, 1M-word
runner floor, 2M-word capture floor, 30 requests after warm-up unless noted),
three rounds, per-round medians of the whole request:

| request | tier | old | new | old / new |
| --- | --- | ---: | ---: | ---: |
| trivial `main` | compiled | 23.4 / 23.4 / 26.6 ms | 23.1 / 22.0 / 24.5 ms | 1.01 |
| trivial `main` | interpreted | 130.5 / 131.2 / 151.0 ms | 130.4 / 131.1 / 134.7 ms | 1.00 |
| entry, `call()` | compiled | 10.9 / 10.7 / 11.4 ms | 10.0 / 9.4 / 10.3 ms | 1.08 |
| entry, `call()` | interpreted | 32.9 / 31.2 / 32.6 ms | 32.5 / 29.4 / 30.0 ms | 1.09 |
| imports `datetime` | compiled | 49.5 / 48.9 / 49.7 ms | 41.3 / 40.2 / 42.3 ms | 1.20 |
| imports `datetime` | interpreted | 464 / 469 / 467 ms | 394 / 396 / 397 ms | 1.18 |
| six heavy imports | compiled | 12.9 / 12.5 / 14.6 s | 2.04 / 0.93 / 1.11 s | 11.3 |
| six heavy imports | interpreted | 207 / 203 / 204 s | 17.0 / 18.0 / 19.6 s | 11.3 |

The heavy imports are `dataclasses, typing, urllib.parse, base64, hashlib,
decimal`: 5 requests compiled and 3 interpreted for the old fixture, 10 for
the new. The old one takes over 200 s a request interpreted, past the
adapter's 120 s default `timeout`, so those runs raise it.

The capture, a fresh image directory each time:

| capture | old | new | old / new |
| --- | ---: | ---: | ---: |
| plain, 2M floor | 18.7 / 18.3 / 18.4 s | 4.9 / 4.5 / 5.0 s | 3.8 |
| entry, 2M floor | 18.6 / 18.4 / 18.3 s | 4.7 / 4.4 / 4.7 s | 3.9 |
| plain, no floor, once | 104.3 s | 13.6 s | 7.7 |

The image is 2,747,289 bytes old and 2,032,933 new for a plain worker,
2,746,838 and 2,030,826 with an entry. One-minute load average 5.7 to 43
across the three rounds; the heavy-import rows' first round ran at 20 to 39.

## Shared pages: the page table against the mmap NIF

Restored memory had two candidate shapes, both built, and a rule written before
either was measured decided between them. The rule chose A4, the pure-Erlang
page table with a two-entry translation cache. B, the mmap NIF, was faster on
every request but fit a third fewer CPython instances in the page budget.

| arm | tree | what it is |
| --- | --- | --- |
| base | `a2bda33` | before shared pages: a restore copies the image |
| A3 | `9fcf3a8` | 4 KiB page table over a shared image, one-entry cache |
| A4 | `9230dbf` | A3 with a two-entry cache |
| B | `435bace` (`mmap-pages`) | linear memory in an mmap region, copied on write by the kernel |

### The rule and how it came out

A4 replaces A3 only if both hold, A4 against A3:

| clause | py | qjs | lua | |
| --- | ---: | ---: | ---: | --- |
| compiled guest time (`split` call) below 1 | 0.983 | 0.969 | 0.939 | pass |
| compiled whole request p50 at most 1 | 0.965 | 0.964 | 0.997 | pass |

B replaces A, now A4, only if every clause holds, B against A4:

| clause | py | qjs | lua | |
| --- | ---: | ---: | ---: | --- |
| compiled guest time at most 0.90 | 0.343 | 0.350 | 0.516 | pass |
| compiled whole request p50 below 1 | 0.394 | 0.431 | 0.594 | pass |
| interpreted whole request p50 at most 1.05 | 0.873 | 0.844 | 0.880 | pass |
| budget density at least 1 | **0.669** | 1.000 | 1.000 | **fail** |
| physical footprint per instance at most 1.25 | 1.246 | 0.936 | 0.944 | pass |
| full ct on `mmap-pages` | | | | pass |

So A4 ships first and B is deferred. `ATTEMPTS.md` has why B lost density
and what would bring it back.

### Per guest, against base

Each figure is the median of the per-round medians; each ratio is the median
of the per-round ratios, the reference arm named in its column. Requests are
`requestbench`, a stock script worker with `restore_ahead` off.

Whole request p50, ms:

| guest, tier | base | A3 | A4 | B | A4 / base | B / A4 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| py compiled | 16.93 | 18.35 | 17.66 | 7.15 | 1.034 | 0.394 |
| py interpreted | 26.87 | 24.96 | 24.90 | 21.35 | 0.923 | 0.873 |
| qjs compiled | 6.53 | 8.12 | 7.72 | 3.39 | 1.190 | 0.431 |
| qjs interpreted | 11.62 | 12.48 | 12.42 | 10.46 | 1.061 | 0.844 |
| lua compiled | 3.64 | 3.90 | 3.88 | 2.27 | 1.083 | 0.594 |
| lua interpreted | 6.94 | 7.42 | 7.34 | 6.42 | 1.066 | 0.880 |

Compiled guest time, the `split` call phase, ms:

| guest | base | A3 | A4 | B | A4 / base | B / A4 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| py | 10.39 | 15.90 | 15.43 | 5.49 | 1.485 | 0.343 |
| qjs | 4.99 | 6.97 | 6.75 | 2.32 | 1.343 | 0.350 |
| lua | 2.38 | 2.80 | 2.68 | 1.36 | 1.123 | 0.516 |

The page table makes the restore cheap and every compiled access dearer: A4's
compiled request is slower than base on all three guests, by 3% to 19%, and
its guest time by 12% to 49%. Gate 1 of the next part holds A4 as the
reference, not base.

`restorebench`, `wasm:restore/3` and `wasm:load_snapshot/2`, median us:

| guest | restore base | A4 | B | A4 / base | B / A4 | load base | A4 | B | A4 / base | B / A4 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| py | 11955 | 792 | 740 | 0.067 | 0.904 | 24359 | 24591 | 28161 | 1.021 | 1.152 |
| qjs | 419 | 118 | 171 | 0.283 | 1.442 | 1036 | 1257 | 1634 | 1.230 | 1.312 |
| lua | 167 | 60 | 111 | 0.366 | 1.845 | 318 | 306 | 573 | 1.024 | 1.894 |
| plain | 11.0 | 9.5 | 19.6 | 0.877 | 2.088 | 29 | 36 | 216 | 1.305 | 6.043 |

Density, `densitybench density`, instances under `page_limit` 4096, identical
in all eight rounds:

| guest | base | A3 | A4 | B |
| --- | ---: | ---: | ---: | ---: |
| py | 6 | 124 | 124 | 83 |
| qjs | 682 | 1024 | 1024 | 1024 |
| lua | 1365 | 2048 | 2048 | 2048 |

Per held instance, `optbshare` with K = 50, KiB:

| guest | `erlang:memory` base | A4 | B | B / A4 | footprint base | A4 | B | B / A4 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| py | 42930 | 4050 | 3266 | 0.807 | 43049 | 3502 | 4342 | 1.246 |
| qjs | 914 | 939 | 714 | 0.759 | 1403 | 1301 | 1188 | 0.936 |
| lua | 780 | 539 | 461 | 0.856 | 942 | 707 | 666 | 0.944 |

`erlang:memory/0` cannot see B's mmap regions, so B's own column there is
low by construction; the footprint (`footprint -p`) is the comparable one.

### realbench QuickJS is a collector mode, not a speedup

`realbench qjs`, median ms over the three runs of each VM: base 12437, A3
12230, A4 12279, B 1722 (B / A4 0.140). The 7x is not the engine. Rerun of
one VM per tree, realbench's shape with `msacc` around each run, load 11 to
13:

| | A4 | B |
| --- | ---: | ---: |
| wall | 11.9 s | 1.65 s |
| dirty scheduler time in `gc` | about 9.5 s | about 0.03 s |
| scheduler time in `emulator` | about 2.4 s | about 1.6 s |
| reductions | 822 M | 776 M |
| collections | 772 | 1439 |
| words reclaimed | 1.434 G | 1.431 G |

The same work, within 6% of reductions and with the same words reclaimed;
the 10 s between them is collection, A4's runs falling in the mode where
QuickJS's 10-million-word heap is collected expensively on the dirty
schedulers (the bimodality in "The measurement protocol" in
`bench/paths/README.md`). The equality is checked, not inferred: both print
`864318946`, and the smallest fuel with which `_start` completes, found by
bisection, is 805062 on both trees. Spawned without realbench's warm-up and
`+S 10:10`, the same run takes 1.80 s on A4 and 1.78 s on B. Realbench on qjs
compares A against A; between a heap-backed and an mmap-backed memory it
compares collector modes.

### The hornbeam path: CPython with an entry

`py_entry` captures an entry into the image, so a request is one function
call. Arms base, A4 and B; three arms in all six orderings, one round each:

| | base | A4 | B | A4 / base | B / A4 |
| --- | ---: | ---: | ---: | ---: | ---: |
| whole request p50 compiled, ms | 5.44 | 3.01 | 1.91 | 0.549 | 0.633 |
| whole request p50 interpreted, ms | 7.83 | 5.08 | 4.64 | 0.638 | 0.913 |
| compiled call phase, ms | 1.00 | 1.71 | 0.64 | 1.675 | 0.367 |
| compiled restore phase, ms | 3.18 | 0.39 | 0.38 | 0.121 | 0.965 |
| compiled destroy phase, us | 79 | 18 | 55 | 0.218 | 3.078 |
| density at `page_limit` 4096 | 6 | 455 | 124 | 75.8 | **0.273** |
| `erlang:memory` per held instance, KiB | 42322 | 2620 | 2645 | 0.062 | 1.010 |

455 instances is about 9 pages each, 124 about 33. The footprint and RSS
deltas per instance came out negative for A4 and B (A4 -4.4 MB), so the OS
numbers for `py_entry` are not used. The decision block `analyze.escript`
prints for this pass is empty: it reads only py, qjs and lua.

### First writes

What a request pays to make image pages private, from `requestbench
firstwrite` on scratch builds with counters (`arb_inst`), never timed arms.
Mean per request; A's `fault` copies a 4 KiB page, B's `buy` is a budget
purchase through the keeper and a new bit is a host page first written:

| guest, tier | A3 faults | A3 us | A4 faults | A4 us | B buys | B buy us | B pages | B page us |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| py compiled | 255 | 1321 | 256 | 1314 | 6 | 50 | 140 | 315 |
| py interpreted | 255 | 1485 | 256 | 1366 | 6 | 55 | 140 | 356 |
| qjs compiled | 41 | 209 | 41 | 214 | 2 | 14 | 12 | 29 |
| qjs interpreted | 41 | 172 | 41 | 168 | 2 | 16 | 12 | 33 |
| lua compiled | 12 | 58 | 12 | 56 | 1 | 8 | 4 | 11 |
| lua interpreted | 12 | 53 | 12 | 54 | 1 | 6 | 4 | 10 |
| py_entry compiled | | | 90 | 456 | | | | |
| py_entry interpreted | | | 90 | 461 | | | | |

A CPython request makes 1 MiB private under A (256 pages of 4 KiB) and 2.2
MiB under B (140 host pages of 16 KiB on this machine), in about a quarter
of the time.

### Protocol

- Four arms, each in its own fresh VM with `+S 10:10`, run from inside its
  own tree, with its own code cache primed before the rounds.
- Eight rounds in Williams order: rounds 1 to 4 have every arm precede every
  other once, rounds 5 to 8 repeat them.
- A cell, one metric for one guest and tier on all four arms, starts at a
  one-minute load below 8 and is redone when the load at the end of its last
  arm is 8 or more; the discarded files are kept under `redone/`.
- 732 arm runs, 23 cells redone, 0 void. The `py_entry` pass: 117 arm runs, 3
  cells redone, 0 void.
- Every arm carried byte-identical harness sources, checked by sha256 in
  `manifest.txt`; B's NIF was checked to be built without sanitizers.
- Samples: 200 timed requests after warm-up (interpreted 20; compiled, until
  a request enters generated code), 200 restores and 20 loads, K = 50 held
  instances, three realbench runs per VM.

Scripts, raw terms, logs and both `analysis.txt` are in
`test/audit/raw/shared-pages/arbitration/`; the harnesses are in
`bench/paths/`. One machine: 14 cores (10 performance), Darwin 27, OTP 29.

## Where A4's time goes: the 0.8-to-A4 attribution

What a request costs on `main` (A4, `a67a4b2`) against the 0.8 baseline
(`a2bda33`), split into categories so the next change targets a measured
cost. Measurement only; nothing in `src/` changed.

### Arms and protocol

| arm | tree | what it is |
| --- | --- | --- |
| base | `a2bda33` | 0.8: a restore copies the image, memory recycled |
| main | `a67a4b2` | A4: shared image pages, two-entry translation cache |
| null | `a67a4b2` | main again, same tree and cache, for the null comparison |
| inst | `a67a4b2` + `inst.diff` | counters only, never timed against the others |

- Each arm in its own fresh VM, `+S 10:10`, its own primed code cache.
- Three arms in all six orderings, one per round. `split` and `steady`: six
  rounds; paced: six; saturated: four.
- A cell starts at a one-minute load below 8 and is redone when the load at
  the end of its last arm is 8 or more (1 of 72 gated cells redone). Saturated cells
  push the load up themselves: they were not redone, and the two lua cells
  that ended at 8 or more are void.
- Every figure below is the median over VMs of the per-VM p50 (p95, p99). main
  and null are pooled, so 12 VMs against base's 6. The uncertainty is the
  null comparison: the median of |null - main| per round, then the largest.
- `requestbench split` and `steady` unchanged. `attrbench` (a scratch copy)
  adds paced, saturated, prof (msacc and a per-runner GC trace), tprof
  (`call_time`), bigword and the counting modes.

### Compiled call phase, steady back to back

| guest | base | main | gap | null \|d\| med / max | gap / base |
| --- | ---: | ---: | ---: | ---: | ---: |
| py_entry | 1.44 ms | 2.00 ms | 0.56 ms | 0.21 / 1.03 | 1.39 |
| qjs | 5.40 ms | 7.38 ms | 1.98 ms | 0.08 / 0.59 | 1.37 |
| lua | 2.44 ms | 3.37 ms | 0.93 ms | 0.83 / 1.25 | 1.38 |
| py | 11.34 ms | 16.80 ms | 5.46 ms | 0.84 / 1.60 | 1.48 |

These gaps are larger than in "Shared pages: the page table against the mmap
NIF" (qjs 1.75 then, 1.98 now; lua 0.30 then, 0.93 now). Lua's per-VM p50 on
the main tree is two-moded, 2.7 to 2.9 ms or 3.4 to 4.1 ms, with the same
code, the same compiled set and the same reductions. qjs shows it in the prof
pass: main 7.57 ms against null 6.21 ms, both 372,846 reductions, msacc
emulator time 7.6 ms against 6.4 ms. Equal work done in 18% more time. A
scheduler placed on an efficiency core would explain it; that is not checked.

Tails and whole requests, ms (main column; null within the stated noise):

| guest | call p95 base / main | call p99 base / main | steady p50 base / main | steady p95 base / main | steady p99 base / main |
| --- | ---: | ---: | ---: | ---: | ---: |
| py_entry | 1.95 / 2.85 | 2.11 / 3.27 | 6.08 / 3.65 | 6.76 / 4.27 | 7.10 / 4.73 |
| qjs | 6.53 / 8.65 | 7.10 / 9.19 | 7.59 / 8.82 | 8.68 / 9.98 | 9.45 / 10.99 |
| lua | 3.01 / 4.33 | 3.59 / 5.12 | 3.89 / 4.39 | 4.69 / 5.76 | 5.35 / 6.44 |
| py | 13.17 / 18.43 | 13.67 / 19.55 | 17.93 / 18.85 | 19.96 / 21.05 | 21.62 / 23.01 |

Other phases, p50 ms, base / main: restore py_entry 3.30 / 0.40, py 4.47 /
0.42, qjs 0.31 / 0.12, lua 0.16 / 0.09. Worker overhead outside the four
phases (steady minus split total): py_entry 1.22 / 1.23, qjs 1.82 / 1.25,
lua 1.26 / 0.90, py 1.93 / 1.53. A4 does not cost anything outside the call.

### Per request, compiled steady

Memory-0 accesses from `inst`, mean per request (every one went through the
translation cache; the uncached path saw none):

| guest | accesses | hit 1st | hit 2nd | miss to private slot | untouched image read | store to untouched page | straddle | `load_at` + `store_at` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| py_entry | 12,635 | 4,224 | 2,084 | 3,258 | 2,940 | 90 | 39 | 129 |
| qjs | 82,290 | 42,052 | 10,818 | 21,889 | 6,654 | 39 | 838 | 877 |
| lua | 46,166 | 24,352 | 7,611 | 10,933 | 3,227 | 12 | 31 | 43 |
| py | 104,403 | 40,995 | 14,567 | 35,525 | 12,822 | 252 | 242 | 494 |

No growth-region access and no unseen-chunk slow path in any guest. The cache
hit rate is 50% (py_entry), 64% (qjs), 69% (lua), 53% (py).

First writes, `inst`, mean per request (two VMs agree within 4%):

| guest | faults | fault total | page copy | arena extensions | arena time | rest |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| py_entry | 90 | 470 us | 418 us | 3 | 38 us | 13 us |
| qjs | 41 | 232 us | 163 us | 2 | 60 us | 9 us |
| lua | 12 | 69 us | 51 us | 1 | 15 us | 3 us |
| py | 255 | 1334 us | 1148 us | 5 | 145 us | 41 us |

A 4 KiB copy costs 4.5 us (1.1 ns a byte, 512 `atomics:put`). An arena
extension is a keeper round trip and costs 15 to 30 us each.

Collections, reductions, bignums and time, per request, base / main:

| guest | GC count | GC time | msacc GC | reductions | `atomics:get` bignums | generated self time (tprof) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| py_entry | 2 / 2 | 112 / 81 us | 0.12 / 0.09 ms | 848 k / 230 k | 1,229 / 648 | 1.96 / 1.97 ms |
| qjs | 2 / 3 | 27 / 51 us | 0.04 / 0.07 ms | 353 k / 373 k | 10,079 / 6,700 | 10.75 / 11.82 ms |
| lua | 2 / 0 | 14 / 0 us | 0.02 / 0.01 ms | 189 k / 183 k | 5,751 / 4,182 | 4.87 / 5.63 ms |
| py | 2 / 2 | 110 / 84 us | 0.13 / 0.11 ms | 1,519 k / 819 k | 7,657 / 4,638 | 16.42 / 21.20 ms |

The reductions include the restore, which is why base's py and py_entry are
higher. The tprof times are traced (`call_time` on every function, one VM per
arm, about 3x slower than untraced). The generated-code functions are called
the same number of times on both trees, so the per-call overhead cancels in
their difference, but the absolute values do not. Bignums were counted from
`atomics:get` return values only; arithmetic and decode bignums were not
separated.

Unit cost of an inline access, `accbench` (a scratch kernel on a restored 1
MiB memory), ns per loop iteration, median of three VMs per tree:

| access | base | main | main - base |
| --- | ---: | ---: | ---: |
| load, cache hit | 20.0 | 19.2 | -0.8 |
| load, miss to a private slot | 19.9 | 25.8 | +5.9 |
| load, untouched image page | 20.4 | 27.7 | +7.4 |
| store, cache hit | 24.9 | 23.6 | -1.3 |
| store, miss to a private slot | 24.9 | 30.0 | +5.2 |

### Attribution of the call-phase gap, compiled steady, ms per request

| category | py_entry | qjs | lua | py | how |
| --- | ---: | ---: | ---: | ---: | --- |
| gap | 0.56 ± 0.21 | 1.98 ± 0.08 | 0.93 ± 0.83 | 5.46 ± 0.84 | split rounds |
| first-write page copy | 0.42 | 0.16 | 0.05 | 1.15 | `inst` |
| arena extension (keeper) | 0.04 | 0.06 | 0.02 | 0.15 | `inst` |
| fault bookkeeping | 0.01 | 0.01 | 0.00 | 0.04 | `inst` |
| inline access operations | 0.04 | 0.14 | 0.06 | 0.26 | counts x unit cost |
| rest of generated code | 0.00 | 0.92 | 0.69 | 4.52 | tprof generated delta minus the row above |
| garbage collection | -0.03 | +0.02 | -0.01 | -0.03 | GC trace |
| bignum allocation | < 0 | < 0 | < 0 | < 0 | fewer on main |
| **unexplained** | **0.08** | **0.67** | **0.12** | **-0.63** | gap minus the rows |

± is the null comparison's median |d|; its largest is in the first table.
The "rest of generated code" row comes from one traced VM per arm with no
null, so treat it as uncertain to at least the gap's own ± (0.8 ms for lua
and py). The unexplained row for qjs (0.67) is about the size of the
two-mode effect (1.36 ms between main and null in the prof pass), and py's
-0.63 is inside its ±0.84.

What this says:
- **py_entry's gap is first writes.** 0.47 of 0.56 ms.
- **For qjs, lua and py most of the gap is generated code, outside the
  memory operations themselves.** The inline accesses explain 0.04 to 0.26
  ms. The rest of the generated functions' self time grew by 0.7 to 4.5 ms
  with the same calls on both trees. The translation cache is carried
  through every call and continuation: in qjs, `wasm_k_1/7` became
  `wasm_k_1/13` and `wasm_k_5/11` became `wasm_k_5/17`, and loads whose
  cache is used on some paths only return an eight-word tuple. That shape was
  the first suspect and is ruled out below: the cost is what each access site
  expands into, not what is carried.
- **Garbage collection, bignums and worker overhead are not the
  regression.** Each is equal or lower on main.

### Other regimes

Whole request p50 ms, base / main, gap with null |d| median:

| guest | paced 20 ms idle | gap | saturated (pool 10) | gap | saturated rps base / main |
| --- | ---: | ---: | ---: | ---: | ---: |
| py_entry | 11.86 / 11.59 | -0.27 ± 0.13 | 7.71 / 5.38 | -2.33 ± 0.08 | 1276 / 1811 |
| qjs | 11.78 / 11.88 | +0.10 ± 0.11 | 11.09 / 12.71 | +1.61 ± 0.31 | 883 / 772 |
| lua | 11.63 / 11.61 | -0.02 ± 0.19 | 7.48 / 8.41 | +0.94 ± 0.47 | 1314 / 1176 |
| py | 18.01 / 19.78 | +1.77 ± 0.34 | 21.18 / 22.08 | +0.90 ± 0.54 | 457 / 430 |

Paced requests for py_entry, qjs and lua are around 11.7 ms on both trees,
against 3.6 to 8.8 ms back to back: waking after 20 ms idle costs some 6 to
8 ms that A4 neither causes nor removes. One py_entry VM did not pay it
(5.2 ms). The cause is not measured. In that regime A4 costs nothing on
those three guests, and 1.8 ms on py. Saturated lua: two of four rounds
void.

Cold compile, time from a worker's start with an empty code cache to the
first request that enters generated code (`requestbench steady`, one VM per
tree, load below 8; priming runs at load 7 to 13 agree within 7%):

| guest | functions compiled | base | main | main / base |
| --- | ---: | ---: | ---: | ---: |
| py_entry | 233 | 44 s | 160 s | 3.7 |
| qjs | 264 | 71 s | 273 s | 3.8 |
| lua | 223 | 24 s | 103 s | 4.2 |
| py | 896 | 109 s | 413 s | 3.8 |

The same functions in both, and main served three to four times more
interpreted requests before getting there. Compiling the same set takes
about four times as long on main. That points at the same generated-code
shape as the steady residual.

Footprint, `optbshare` K = 50, per held instance, two rounds:

| guest | `erlang:memory` base / main | footprint base / main | instances in 1 GiB base / main |
| --- | ---: | ---: | ---: |
| py_entry | 42.4 / 1.9 MB | 43.2 MB / not usable | 24 / about 530 |
| qjs | 0.89 / 0.94 MB | 1.48 / 1.19 MB | 700 / 860 |

py_entry's footprint deltas on main came out negative in three of four runs,
as in the shared-pages pass, so its count uses `erlang:memory`. At 1 GiB both
trees hold more instances than the 10 schedulers can run, so throughput is
the saturated rps: py_entry 1.42x on main, qjs 0.87x. Below about 400 MiB
base holds fewer than 10 py_entry instances, and main's advantage grows.

### Counting studies

**Copy-on-write granularity.** Distinct written regions of the image per
request, from every store to memory 0 (inline, helper and bulk), at each
size. 4 KiB matches the fault count exactly (90, 41, 12, 255). Estimated cost
= regions x (size x 1.1 ns + 0.2 us per fault), the measured copy rate and
bookkeeping, without arena extensions:

| guest | 512 B | 1 KiB | 2 KiB | 4 KiB | 8 KiB |
| --- | ---: | ---: | ---: | ---: | ---: |
| py_entry regions | 121 | 108 | 101 | 90 | 77 |
| py_entry bytes copied | 61 KiB | 108 KiB | 202 KiB | 360 KiB | 616 KiB |
| py_entry cost | 0.09 ms | 0.14 ms | 0.25 ms | 0.42 ms | 0.71 ms |
| qjs regions | 135 | 97 | 67 | 41 | 23 |
| qjs bytes copied | 68 KiB | 97 KiB | 134 KiB | 164 KiB | 184 KiB |
| qjs cost | 0.10 ms | 0.13 ms | 0.16 ms | 0.19 ms | 0.21 ms |
| lua regions | 40 | 26 | 18 | 12 | 7 |
| lua cost | 0.03 ms | 0.03 ms | 0.04 ms | 0.06 ms | 0.06 ms |
| py regions | 484 | 393 | 322 | 255 | 193 |
| py bytes copied | 242 KiB | 393 KiB | 644 KiB | 1020 KiB | 1544 KiB |
| py cost | 0.37 ms | 0.52 ms | 0.79 ms | 1.20 ms | 1.78 ms |

Not included: a table eight times larger at 512 B (one entry per slot, so
restore allocates and zeroes more) and more translation-cache misses with
smaller pages, which were not measured.

**Full-page bulk overwrites.** First-write faults raised by a bulk write
(`memory.fill`, `memory.copy`, `store_bytes`) that covers the whole 4 KiB
page: py 3 of 255 per request, qjs 0 of 41 (2 partial), py_entry 0 of 90,
lua 0 of 12. Almost every fault comes from a scalar store.

### Candidates, ranked by addressable cost

Compiled steady call phase per request unless stated.

| rank | candidate | py_entry | qjs | lua | py | note |
| --- | --- | ---: | ---: | ---: | ---: | --- |
| 1 | cold compile | 116 s | 202 s | 79 s | 304 s | time to compiled code; main / base 3.7 to 4.2 |
| 2 | generated code outside the access operations (carried cache, tuple returns) | 0.00 | 0.92 | 0.69 | 4.52 | traced, one VM; at least ± the gap's null |
| 3 | copy-on-write granularity, 4 KiB to 1 KiB | 0.28 | 0.06 | 0.03 | 0.68 | to 512 B: 0.33 / 0.09 / 0.03 / 0.83; table and miss cost not counted |
| 4 | arena extension per request | 0.04 | 0.06 | 0.02 | 0.15 | keeper round trips; sizing the arena from the last restore is already in `ATTEMPTS.md` |
| 5 | inline access operations (cache misses, untouched reads) | 0.04 | 0.14 | 0.06 | 0.26 | counts x `accbench` unit cost |
| 6 | idle-preparation redesign | 0.47 | 0.23 | 0.07 | 1.33 | the most it can take off a paced request is the first-write cost; the paced A4 gap is 0 for three guests and 1.8 ms for py |
| 7 | full-page bulk skip | 0 | 0 | 0 | 0.01 | 3 faults per py request |
| 8 | 32-bit slots | < 0.1 | < 0.1 | < 0.1 | < 0.1 | 650 to 6,700 bignums a request, fewer than base; not part of the gap |

The candidates are ordered by their cost on qjs and py, where the gap is
largest. Rows 1 and 2 probably share a cause, the code the generator emits
for the translation cache. A test of that would be to compile one hot module
with and without the carried cache and compare its compile time and self
time. The next section does that.

### Not done

- No null arm for tprof, bigword or the cold compile; `inst` counters from one
  VM per guest (two for first writes, which agree within 4%).
- Arithmetic and decode bignums were not counted, only `atomics:get` returns.
- Saturated: four rounds, lua two valid. Paced idle wake-up cost unexplained.
- Footprint for py and lua not measured; py_entry's OS footprint unusable.
- The efficiency-core explanation of the two-mode VMs was not checked.

Raw terms, scripts, the instrumentation diff and logs are in
`test/audit/raw/a4-attribution/`. One machine: 14 cores (10 performance),
Darwin 27, OTP 29.

## What makes A4's generated code large: two diagnostics

Scratch variants of `main`'s generator, each with its own ABI number and code
cache, each passing the paged-memory, core, core-prop, bounds, lifetime and
spec suites, and core, bounds and spec again with the quality forced to
`baseline`. Same protocol as the attribution: fresh VMs at `+S 10:10`,
interleaved, five rounds, a null arm (`main` twice), a cell started below load
8 and redone at 8 or more. Each cell below is cold compile in seconds (median
of three, empty code cache, same functions compiled) / BEAM instructions in
millions / compiled call p50 in ms (`requestbench split`). Nothing in `src/`
changed.

### Is it the carried cache? No

| arm | py_entry | qjs | lua | py |
| --- | --- | --- | --- | --- |
| base 0.8 | 43 / 1.08 / 0.64 | 72 / 1.94 / 4.26 | 24 / 0.67 / 2.02 | 110 / 2.99 / 8.82 |
| V0 `main`, two entries carried | 159 / 3.05 / 1.43 | 272 / 5.54 / 5.12 | 104 / 2.03 / 2.10 | 419 / 8.52 / 13.24 |
| V1 one entry | 130 / 2.46 / 1.55 | 217 / 4.47 / 5.36 | 82 / 1.62 / 2.40 | 327 / 6.87 / 13.31 |
| V2 no cache | 89 / 1.71 / 1.59 | 149 / 3.09 / 6.04 | 53 / 1.10 / 2.91 | 223 / 4.74 / 13.85 |
| V3 two entries, not carried | 157 / 2.81 / 1.67 | 272 / 5.11 / 6.10 | 102 / 1.87 / 2.73 | 408 / 7.79 / 15.39 |
| null, median / largest, ms | 0.04 / 0.18 | 0.04 / 0.06 | 0.01 / 0.03 | 0.05 / 0.21 |

- **Carrying is not the cause.** V3 resets the cache at every block, loop and
  function entry, so its continuations have 0.8's arity; it compiles within 1
  to 3% of `main` and its calls are slower on every guest.
- **The cache earns its place.** Without it (V2) a call costs 0.12 (py_entry),
  0.93 (qjs), 0.81 (lua) and 0.62 ms (py) more than `main`.
- **The compile time is the per-site expansion.** V2 has no cache and 0.8's
  arities and still compiles 2.0 to 2.2 times as long as 0.8: the page-table
  path inlined at every access. Each cache entry adds about 30% more.

### Out of line: yes

| guest | base 0.8 | V0 `main` | V4 | V5 | V6 | null ± |
| --- | --- | --- | --- | --- | --- | --- |
| py_entry | 43.0 / 1.08 / 0.68 | 159.8 / 3.05 / 1.45 | 58.0 / 1.60 / 1.03 | 41.9 / 1.32 / 0.99 | 57.9 / 1.62 / 1.08 | 0.07 |
| qjs | 72.1 / 1.94 / 4.35 | 274.6 / 5.54 / 5.57 | 96.9 / 2.88 / 3.97 | 70.4 / 2.38 / 3.69 | 96.6 / 2.91 / 4.14 | 0.06 |
| lua | 24.4 / 0.67 / 2.04 | 103.5 / 2.03 / 2.10 | 34.1 / 1.02 / 1.86 | 23.5 / 0.83 / 1.86 | 33.7 / 1.04 / 1.94 | 0.03 |
| py | 111.5 / 2.99 / 9.51 | 419.1 / 8.52 / 14.17 | 144.4 / 4.43 / 9.48 | 106.2 / 3.68 / 8.59 | 145.8 / 4.50 / 9.87 | 0.02 |

- **V4** keeps both hits inline and moves the miss path (page table, image
  read, growth, slow path) into one module-local function per access shape,
  answering a tuple. **V5** also moves the second-entry hit there. **V6** is V4
  with the function in `wasm_exec`, generic over width and kind.
- **V5 compiles as fast as 0.8 and its calls beat `main` on every guest**, by
  0.25 to 5.6 ms, and beat 0.8 on qjs, lua and py.
- **Why:** 31 to 50% of accesses miss (py_entry 6.3k of 12.6k a request, qjs
  28.6k of 81.5k, lua 14.2k of 46.2k, py 48.6k of 104.2k, from a counting
  build never timed), because the cache starts empty in every function. The
  miss path was hot code inlined at every site.
- **The tuple a miss answers** is eight words, about 3 MB of heap a py request,
  and V5 is still 5.6 ms faster there.
- The controls ran about 7% slower on py and qjs than in the first table, so
  compare within a table.

Raw results and the variant patches: `test/audit/raw/a4-attribution/cache-diag/`
(the generated BEAM files are not kept).

## The miss path out of line

The fix for "What makes A4's generated code large", built on `main` and held
to gates written before it was measured. An access to memory 0 now emits the
straddle test and the first cache entry's hit, and applies one function of the
generated module per access shape for the rest: the second entry's hit, the
page table, growth, the untouched image and the helper. Generated code is ABI
15. Every gate passed.

### Arms and protocol

| arm | tree | what it is |
| --- | --- | --- |
| main | `14d3d81` | the miss path inline at every access, ABI 14 |
| cand | `9b53543` | the miss path out of line, two cache entries, ABI 15 |
| one | `9b53543` + `one_entry.diff` | cand with a cache of one entry; scratch, never committed |
| null | `14d3d81` | main again, same tree and code cache, for the null comparison |

- Each arm in its own fresh VM at `+S 10:10`, from its own tree, with its own
  code cache. The harness is `bench/paths` at `14d3d81`, byte-identical in
  every tree.
- Guests: `py_entry` (CPython with an entry), `py`, `qjs`, `lua`, as
  `requestbench` names them.
- Five rounds. A cell is one metric and guest on all four arms; round r
  rotates the arms by r and reverses them on even rounds. A cell starts at a
  one-minute load below 8 and is redone when the load at the end of its last
  arm is 8 or more: 2 of 90 cells redone, 0 void. Cold compile: three reps on
  main, cand and one, same rule, 2 of 12 cells redone.
- A VM's figure is the p50 of its 200 samples. An arm's figure is the median
  of its five VMs. A ratio is the median of the five per-round ratios against
  main. The uncertainty is |null - main| per round: its median, then its
  largest.

### Gate 1: cold compile at most 0.5x main

Seconds from a worker's first request to the first request that enters
generated code, with an empty code cache: median of three. The same functions
were compiled on every arm (233, 264, 223 and 896).

| guest | main | cand | cand / main | |
| --- | ---: | ---: | ---: | --- |
| py_entry | 157.4 | 41.3 | 0.262 | pass |
| qjs | 270.6 | 68.9 | 0.255 | pass |
| lua | 101.6 | 23.1 | 0.227 | pass |
| py | 414.6 | 104.2 | 0.251 | pass |

### Gate 2: compiled call phase at most 0.95x main

`requestbench split`, the call phase, p50 in ms.

| guest | main | cand | cand / main | null \|d\| med / max | |
| --- | ---: | ---: | ---: | ---: | --- |
| py_entry | 1.457 | 1.012 | 0.695 | 0.064 / 0.245 | pass |
| qjs | 5.191 | 3.797 | 0.711 | 0.170 / 0.664 | pass |
| lua | 2.171 | 1.860 | 0.884 | 0.065 / 0.375 | pass |
| py | 12.775 | 8.451 | 0.653 | 0.445 / 1.510 | pass |

### Gate 3: whole request

`requestbench steady`, p50 in ms. Compiled must be no higher than main;
interpreted, which this change does not touch, within 1.03x.

| guest | compiled main | compiled cand | ratio | interpreted main | interpreted cand | ratio | |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| py_entry | 2.721 | 2.090 | 0.766 | 4.750 | 4.742 | 0.998 | pass |
| qjs | 6.620 | 4.763 | 0.758 | 11.540 | 11.559 | 0.997 | pass |
| lua | 3.015 | 2.687 | 0.884 | 6.865 | 6.924 | 1.009 | pass |
| py | 15.259 | 10.468 | 0.672 | 22.401 | 22.384 | 0.996 | pass |

### Gate 4: nothing given up

| what | main | cand | ratio | |
| --- | ---: | ---: | ---: | --- |
| `densitybench density`, instances: py_entry / qjs / lua / py | 455 / 1024 / 2048 / 124 | 455 / 1024 / 2048 / 124 | identical in all five rounds | pass |
| restore median, py | 707.7 us | 703.5 us | 1.004 | pass |
| restore median, qjs | 110.3 us | 111.4 us | 1.004 | pass |
| restore median, lua | 56.8 us | 57.0 us | 1.007 | pass |
| restore median, one-page module | 9.0 us | 8.7 us | 0.979 | pass |
| `realbench qjs`, interpreted | 12044 ms | 11257 ms | 0.950 | pass |

The realbench ratio is not a speedup: main ran slow in the first three rounds
and null, the same build, did not (null / main 0.991, |null - main| up to
1328 ms). The interpreter is the same code on both arms.

### Reported, not gated

| guest | BEAM instructions, main | cand | ratio | compile memory peak, main | cand |
| --- | ---: | ---: | ---: | ---: | ---: |
| py_entry | 3,052,154 | 1,321,749 | 0.433 | 3.6 GB | 1.9 GB |
| qjs | 5,539,020 | 2,383,768 | 0.430 | 7.4 GB | 2.1 GB |
| lua | 2,030,445 | 828,515 | 0.408 | 2.0 GB | 0.7 GB |
| py | 8,524,540 | 3,680,133 | 0.432 | 10.1 GB | 3.2 GB |

The memory peak is the largest `erlang:memory(total)` sampled every 100 ms
through the cold run, median of three.

| guest | call p95 main | cand | call p99 main | cand | request p95 main | cand | request p99 main | cand |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| py_entry | 2.07 | 1.20 | 2.80 | 1.39 | 2.94 | 2.48 | 3.37 | 2.83 |
| qjs | 6.51 | 4.44 | 6.89 | 5.09 | 8.65 | 5.75 | 9.30 | 6.65 |
| lua | 2.91 | 2.27 | 3.85 | 2.44 | 3.72 | 3.24 | 4.02 | 3.67 |
| py | 15.86 | 10.10 | 16.40 | 10.96 | 16.82 | 12.32 | 17.98 | 13.94 |

Compiled, in ms. Saturated, ten compiled workers each serving 200 requests
back to back, requests a second, two rounds, cells not redone because they
raise the load themselves:

| guest | main | cand | cand / main | null \|d\| med |
| --- | ---: | ---: | ---: | ---: |
| py_entry | 1908 | 2497 | 1.31 | 24 |
| qjs | 732 | 988 | 1.36 | 63 |
| lua | 1361 | 1495 | 1.10 | 37 |
| py | 447 | 586 | 1.31 | 15 |

### One entry or two

With the miss cheap, the second entry might not earn its three carried values.
The rule, fixed with the gates: one entry ships only if its call p50 is no
higher than two entries' on any guest beyond the null uncertainty, and its
cold compile is at least 10% lower on every guest.

| guest | call p50, one - cand | null \|d\| med | cold compile, one / cand | |
| --- | ---: | ---: | ---: | --- |
| py_entry | +0.024 ms | 0.064 ms | 0.907 | compile fails |
| qjs | -0.009 ms | 0.170 ms | 0.898 | pass |
| lua | +0.002 ms | 0.065 ms | 0.897 | pass |
| py | -0.639 ms | 0.445 ms | 0.914 | compile fails |

Two entries stay. One entry is no slower to call on any guest, and faster on
py, which is not what the diagnostic's V1 showed when the miss was inline; but
it compiles 8.6 to 10.3% faster, short of the 10% the rule asks on two guests.
Its code is 85 to 86% of cand's instructions.

Raw terms, logs, scripts, the one-entry patch and what each new test fails on:
`test/audit/raw/outline-miss/` (the generated BEAM files are not kept).

## One image for a pool

`pool-image`: `wasm_script_worker:prepare/2` loads or captures one image for a
pool, an image's function tables travel as one packed binary, and a worker's
artifact is loaded in a process of its own. Held to gates fixed in the plan
before anything was measured. Every gate passes; the one-page module's
`load_snapshot` needed ten rounds to settle.

### Arms and protocol

| arm | tree | what it is |
| --- | --- | --- |
| main | `bd8b7b6` | 0.9.2 |
| cand, first run | `fa9f742` | packed tables and `prepare/2` |
| cand, rerun | `e5826ab` | adds the artifact loader process (`a03fcf3`) and restore straight from packed words |
| cand, rerun2 | `61e4ef1` | adds the file decoder building packed tables directly |
| prev | `e5826ab` | rerun2's diagnostics only |
| null | `bd8b7b6` | main again, in its own tree, for the null comparison |

- Each arm in its own fresh VM at `+S 10:10`, from its own tree. The
  `densitybench` modes `pool`, `capture`, `copy` and `churn` are the ones
  committed with this record; `restorebench` and `requestbench` are
  unchanged from `main`.
- Guests: `py_entry`, `py`, `qjs`, `lua`, and for restore and load also
  `plain`, the one-page module (`test/fixtures/snapshot/reactor.wasm`).
- Five rounds, odd rounds main, cand, null and even rounds null, cand, main.
  A run starts at a one-minute load below 8 and is redone, up to three
  attempts, when the load at its end is 8 or more: 21 redone attempts across
  the 120 request runs, 1 in the 2,000-load `plain` set, none elsewhere.
  Churn runs raise the load themselves (end load median 8 to 79), so they
  are recorded and not redone.
- A VM's figure is the p50 of its samples. An arm's figure is the median of
  its five VMs. A ratio is the median of the five per-round ratios against
  main; null / main is the same for null.
- The compiled runs passed `code_cache_dir` as a relative path, which the
  runtime refuses, so every arm compiled from scratch at every start. That
  holds on all three arms alike.

The first run measured every gate. Gates 5 and 6 failed on it, the two fixes
went in, and the rerun measured gates 5 and 6 again. `load_snapshot` still
failed on QuickJS, `61e4ef1` went in, and rerun2 measured gate 5 again. Gates
1 to 4 were then run again on `61e4ef1`, the final code; see "Gates 1 to 4 on
the final code" below.

### Gate 1: one image per pool

`densitybench workers`, 50 busy workers. Cand starts them from one
`prepare/2`; main starts one, then the rest together. Identical in all five
rounds; null equals main.

| guest | distinct images, main | cand | charged to `max_snapshot_bytes`, main | cand | |
| --- | ---: | ---: | ---: | ---: | --- |
| py_entry | 50 | 1 | 416.4 MB | 8.3 MB | pass |
| py | 50 | 1 | 416.4 MB | 8.3 MB | pass |
| qjs | 50 | 1 | 19.7 MB | 0.39 MB | pass |
| lua | 50 | 1 | 9.8 MB | 0.20 MB | pass |

On cand the one image has 50 holders; on main each of the 50 has one.

### Gate 2: one capture

`densitybench capture`, 4 workers on an empty `snapshot_dir`. Identical
counts in all five rounds; null equals main.

| guest | captures, main | cand | images made, main | cand | files | wall, main | cand | |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| py_entry | 4 | 1 | 4 | 1 | 1 | 40.5 s | 16.4 s | pass |
| py | 4 | 1 | 4 | 1 | 1 | 40.3 s | 16.3 s | pass |
| qjs | 4 | 1 | 4 | 1 | 1 | 119 ms | 104 ms | pass |
| lua | 4 | 1 | 4 | 1 | 1 | 74 ms | 69 ms | pass |

### Gate 3: pool start no slower, at most 1.10x

`densitybench pool`, 10 workers on a filed image, from asking for the pool to
the last start returning, `prepare/2` included. Milliseconds, so qjs and lua
are at the clock's resolution.

| guest | main | cand | cand / main | null / main | |
| --- | ---: | ---: | ---: | ---: | --- |
| py_entry | 78 | 73 | 0.936 | 0.951 | pass |
| py | 73 | 74 | 1.041 | 0.986 | pass |
| qjs | 5 | 4 | 0.800 | 1.000 | pass |
| lua | 3 | 2 | 0.667 | 1.000 | pass |

### Gate 4: the copy is gone

`densitybench copy`: words a hand-off copies (`erts_debug:flat_size/1` of the
image a worker holds), and a spawn with the image in its closure, timed to
the child's first instruction, p50 of 200. CPython must fall by at least 90%
in words and to at most 0.10x in time.

| guest | words, main | cand | fall | spawn, main | cand | cand / main | |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| py_entry | 55,376 | 1,751 | 96.8% | 165.4 us | 5.0 us | 0.030 | pass |
| py | 55,372 | 1,747 | 96.8% | 174.3 us | 4.9 us | 0.028 | pass |
| qjs | 6,211 | 1,006 | 83.8% | 20.5 us | 3.7 us | 0.176 | reported |
| lua | 2,594 | 845 | 67.4% | 5.4 us | 1.9 us | 0.351 | reported |

`requestbench steady`, p50 in ms. py_entry compiled at most 0.95x; every other
cell within 1.03x.

| guest | compiled main | cand | ratio | interpreted main | cand | ratio | |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| py_entry | 2.258 | 1.833 | 0.809 | 4.973 | 4.524 | 0.910 | pass |
| py | 10.862 | 10.477 | 0.967 | 23.819 | 23.417 | 0.981 | pass |
| qjs | 5.030 | 5.043 | 1.003 | 11.883 | 11.801 | 0.992 | pass |
| lua | 2.834 | 2.800 | 0.985 | 7.033 | 6.998 | 0.994 | pass |

Saturated throughput, at least 0.97x: `densitybench churn` with no churner,
10 compiled workers, requests a second.

| guest | first run, cand / main | rerun, cand / main | null / main, rerun | |
| --- | ---: | ---: | ---: | --- |
| py_entry | 1.155 | 1.166 | 0.991 | pass |
| py | 1.037 | 1.005 | 1.003 | pass |
| qjs | 1.004 | 1.006 | 0.993 | pass |
| lua | 1.003 | 0.999 | 0.999 | pass |

### Gate 5: restore and load within 1.03x

`restorebench`, 200 restores and 20 loads a VM; ratios cand / main, null / main
in brackets.

| guest | restore, first | rerun | rerun2 | `load_snapshot`, first | rerun | rerun2 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| py | 1.195 | 0.779 | 0.839 | 1.012 | 0.989 | 0.910 |
| qjs | 1.346 | 0.843 | 0.827 | 1.059 | 1.064 | 0.821 |
| lua | 1.058 | 0.888 | 0.891 | 0.973 | 0.914 | 0.814 |
| plain | 0.984 | 1.005 | 0.993 | 1.005 | 1.069 (0.999) | 1.091 (1.024) |

At rerun2, in us: restore py 740 to 611, qjs 110 to 90, lua 57.6 to 51.0;
`load_snapshot` py 23,195 to 21,490, qjs 1,188 to 978, lua 315 to 259.

On the first run restoring a packed table unpacked it to a list and set each
slot in turn; `e5826ab` builds the table from the words at once. On the rerun
QuickJS's load still built every table as a list for `from_parts` to pack;
`61e4ef1` decodes the file's tables straight into packed words.

**`load_snapshot` of the one-page module passes on ten rounds.** Its 20 loads a
VM were too few for a 37 us figure: the null's spread reaches 23 us. Four more
sets:

| set | cand / main | null or prev / main |
| --- | ---: | ---: |
| 2,000 loads a VM, five rounds, `61e4ef1` | 1.036 | null 1.001 |
| 2,000 loads a VM, three rounds, main, prev and cand | 0.997 | prev 0.980 |
| per phase, 3,000 calls each, three rounds: the whole call | 42.08 us against 42.29 | null 41.50 |
| 2,000 loads a VM, **ten rounds**, `61e4ef1`, the gate's statistic | **1.010** | null 1.025 |

By phase, the median of three VMs in us, main against cand: reading the file
18.75 and 17.63, decoding it 1.416 and 1.250, `from_parts` 0.125 and 0.167
(null 0.167, the timer's step), the whole call 42.29 and 42.08. No phase is
slower beyond the null. The ten-round set, the same protocol with twice the
rounds (`raw/pool-image/plain-load-10/`), reads 1.010x against a null of
1.025x, and paired by round 1.022x against 1.027x: cand sits inside the null's
spread and under 1.03x. The 1.036x of five rounds was the spread of a 42 us
figure, and gate 5 passes.

### Gate 6: memory, steady and under churn

`densitybench churn`, 10 compiled workers each serving 1,000 (py) to 4,000
(lua) requests back to back, `erlang:memory(total)` sampled every 100 ms. The
churn columns start and stop a pool of one worker of another guest every
500 ms. Peak at most 1.05x main, and under churn the serving p99 at most
1.10x. Rerun, `e5826ab`:

| serving, churn | peak main | cand | ratio | null | p99 main | cand | ratio | |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| py_entry, none | 611 MB | 404 MB | 0.687 | 1.101 | 7.28 ms | 5.21 ms | 0.744 | pass |
| py, none | 603 MB | 456 MB | 0.743 | 1.000 | 23.36 ms | 23.09 ms | 0.991 | pass |
| qjs, none | 189 MB | 180 MB | 0.972 | 0.972 | 14.27 ms | 13.77 ms | 0.962 | pass |
| lua, none | 126 MB | 122 MB | 0.962 | 0.970 | 8.15 ms | 8.20 ms | 1.000 | pass |
| py_entry, lua | 942 MB | 958 MB | 0.972 | 1.042 | 7.65 ms | 5.09 ms | 0.650 | pass |
| py, lua | 706 MB | 581 MB | 0.812 | 0.974 | 24.00 ms | 23.42 ms | 1.008 | pass |
| qjs, lua | 326 MB | 311 MB | 0.932 | 0.963 | 14.73 ms | 14.60 ms | 1.002 | pass |
| lua, qjs | 920 MB | 933 MB | 1.034 | 1.037 | 8.82 ms | 8.87 ms | 1.003 | pass |

On the first run py with no churner peaked at 1.169x and lua under qjs churn
at 1.054x (null 0.988). The cause was the module file each idle worker kept
referenced, 30 MB for CPython; `a03fcf3` loads the artifact in a process of
its own.

### Gates 1 to 4 on the final code

The same protocol and gates, on `61e4ef1` against `bd8b7b6`, with the
harnesses' code cache directory made absolute (`9a4ae6d`): before it, a
relative directory was refused and every compiled arm recompiled on each
start. Each tree filled its cache in one unrecorded compiled run per guest.

| gate | py_entry | py | qjs | lua | |
| --- | ---: | ---: | ---: | ---: | --- |
| 1: distinct images, 50 workers, main / cand | 50 / 1 | 50 / 1 | 50 / 1 | 50 / 1 | pass |
| 2: captures, 4 workers, main / cand | 4 / 1 | 4 / 1 | 4 / 1 | 4 / 1 | pass |
| 2: capture wall, cand / main | 0.394 | 0.405 | 0.913 | 0.900 | pass |
| 3: pool start, cand / main (null) | 1.000 (1.012) | 1.014 (1.000), ten rounds | 0.667 | 0.333 | pass |
| 4: words a hand-off copies, fall | 96.8% | 96.8% | 83.8% | 67.4% | pass (CPython gated, the rest reported) |
| 4: spawn with the image, cand / main | 0.030 | 0.029 | 0.159 | 0.357 | pass (CPython gated, the rest reported) |
| requests, compiled p50, cand / main | 0.772 | 0.941 | 1.001 | 0.971 | pass |
| requests, interpreted p50, cand / main | 0.882 | 0.979 | 0.986, ten rounds | 1.008 | pass |

Gate 1 charges one image, 8.3 MB for CPython against 416.4 MB, in every round.
Two cells needed ten rounds. CPython's pool start read 1.111x on five, cand
higher in every round, while `py_entry`, which starts the same module, read
1.000x; on ten it reads 1.014x against a null of 1.000x, and 1.047x paired by
round against the null's 1.014x, a few percent consistent with the
artifact loader's process hop, inside the gate. QuickJS interpreted read
1.33x on five rounds with the null at 1.32x: every tree ran about 13 ms in
rounds 1 and 2 and about 18 ms in rounds 3 to 5, a bimodal set the protocol
discards; ten rounds read 0.986x against a null of 0.992x.

### Tests that can fail

Every new test was run with the line it guards reverted and failed;
`mutations.log` lists each mutant, the cases run and the failure.

Scripts, load logs and one `summary.txt` per cell: `test/audit/raw/pool-image/`.
Each summary holds every run's printed result with its sample lists reduced to
count, minimum, median and maximum; the per-sample files (111 MB) are not kept.
The first run is
at the top, `rerun/` and `rerun2/` hold the later sets, and `memory-diag/`,
`fix-option-gc/`, `restore-diag/`, `churn200-py_entry-none/`,
`rerun/load-diag/`, `rerun/fill-variants/` and `rerun2/plain-*` are the
diagnostics behind the fixes, `plain-load-10/` settles gate 5's last clause,
and `final/` holds gates 1 to 4 on the final code (`final/ten/` the ten-round
cells).

## Nothing outlives its owner: what the lifetime fixes cost (2026-11-11)

The lifetime fixes put a process or a message on three paths. Each was
measured against main (`2718828`), fresh VMs, interleaved, both orders, at a
one-minute load below 8, with the gates fixed before the runs.

| path | main | candidate | ratio | gate | result |
| --- | --- | --- | --- | --- | --- |
| `wasm_instance_worker:call/4`, finite timeout, us | 7.57 | 7.91 | 1.05x | 1.10x | pass |
| `wasm_wait:wait/4` that returns at once, us | 0.251 | 0.007 | 0.03x | 1.10x | pass |
| `wasm_wait:wait/4` that registers and parks, us | 0.457 | 0.470 | 1.03x | 1.10x | pass |
| QuickJS realbench, minimum ms, per-round ratio median | 284.3 | 281.1 | 1.008x | 1.03x | pass |
| CPython compiled request, p50 ms | 8.638 | 8.635 | 1.000x | 1.03x | pass |

Medians of six runs per side, except realbench (five rounds of three runs) and
the CPython request (five VMs).

The first versions failed. A guard process spawned for each `call/4` cost
1.39x (10.2 us against 7.3); one guard per worker, armed by a timer per call,
costs 1.05x. A cast to the engine on every wait cost 1.87x on a wait that
returns at once and 1.44x on one that parks; a wait that returns at once now
registers nothing, and a process tells the engine about itself once per
engine, which also makes the fast path cheaper than main's, which inserted and
deleted a row.

The harness's other rows are reported, not gated: `fib(30)` read 1.08x
(paired 1.039) and the rest between 0.97x and 1.06x. Nothing in these fixes is
on the execution path.

Scripts and logs: `test/audit/raw/lifetime/`.

## HTTP deadlines and limits: listener throughput (2026-11-11)

The listener now reads each request body to its end with a selective receive
and runs the guest in a bound child that holds the request's deadline.
Measured against main (`2718828`): wasmtime's hello-world serve component,
8 clients of 300 keep-alive requests each, median of three samples per VM, six
VMs per side, interleaved, both orders, at a one-minute load below 8.

| | main | candidate | ratio | gate |
| --- | --- | --- | --- | --- |
| requests a second | 591.5 | 587.2 | 1.007x in time | 1.03x |

Pass. The benchmark raises `max_module_loads_per_second`: every request
loads the component's cores again, because nothing holds them between
requests, and the default of 50 loads a second makes every tree answer 500
after about 12 requests in a second. That cap is on main, unchanged here.

Script and log: `test/audit/raw/http-limits/`.

## WASI 0.3: what the 0.2 paths and async calls cost (2026-11-11)

Measured against main (`bd8cf7d`), fresh VMs, interleaved, both orders, six
VMs per side, at a one-minute load below 8, with the gates fixed in the plan.

| path | main | candidate | ratio | gate | result |
| --- | --- | --- | --- | --- | --- |
| `call_async` on asyncval's `read-future`, us | 468.5 | 469.9 | 1.003x | 1.10x | pass |
| `call_async` on asyncval's `sum-stream` (100 bytes), us | 4436.7 | 4457.5 | 1.005x | 1.10x | pass |
| 0.2 listener, hello world, requests a second | 4690.9 | 4802.9 | 0.98x in time | 1.03x | pass |
| 0.2 `run_command`, wasmtime's `p2_cli_hello_stdout`, ms | 1.729 | 1.661 | 0.96x | 1.03x | pass |

Medians. The two faster rows are within the run's noise, not a gain.

The first run of the 0.2 paths failed both gates. The listener served
through `wasi_preview3`, which built the 0.2 and 0.3 hosts for every request:
1.22x in time (4029.9 requests a second against 4922.8). A listener now builds
its imports once, and a component that names no 0.3 interface gets the 0.2
host alone. `run_command` was 1.07x (1.629 ms against 1.517): resolving every
type an imported instance exports made the type space dearer, and the linker
walked it for every component; it now walks it only for a component with async
built-ins, the only reader.

Scripts and logs: `test/audit/raw/wasi3/`.

### Decode a component once per listener (2026-11-11)

`wasm_component:prepare/1` decodes, checks and parses a component once; the
listener prepares its component when it starts. A profile of the 0.2 hello
world served per request had component decoding and linking at the top
(`wasm_component_link` 19.9%, `wasm_leb128` 10.3%, `wasm_component_types`
8.4%).

| path | from bytes | prepared | ratio |
| --- | --- | --- | --- |
| 0.2 hello world, one request in a fresh process, us | 1135.8 | 733.5 | 0.65x |
| 0.3 hello world, one request in a fresh process, us | 5281.2 | 3940.7 | 0.75x |
| 0.2 listener, hello world, requests a second | 4948.4 | 6200.5 | 1.25x faster |

The first two rows: one VM, seven interleaved rounds of 200, medians
(`lprep.erl`). The listener row: four VMs per side against `5e1235b`, both
orders, medians (`prepare-listener.log`). The one-minute load was 40 to 48
throughout, above the protocol's 8, so these are relative figures only; every
prepared round beat every round from bytes.

`p3_sockets_tcp_streams` passes, in 430 s at a load of 40: its last case reads
2 MB a byte at a time through a debug build, once over IPv4 and once over IPv6,
all interpreted. It is past the sweep's 60 s bound, so the suite lists it as
slow and does not run it.

### Sharing without an option (2026-11-12)

`prepare/2` and the `prepared` option are gone: workers with the same
adapter, options and store key share one image through `wasm_worker_images`.
Gates 1 to 3 above, held fixed, against main (`35c982a`), which runs a pool
through `prepare/2`. Five rounds, odd rounds main first, each run in a fresh
VM at `+S 10:10`, started at a one-minute load below 8 (7.93 at most).

| guest | images, 50 workers, main / cand | charged, main / cand | captures and images, 4 on an empty store, main / cand | capture wall, main / cand | pool of 10 on a filed image, main / cand, ms | cand / main |
| --- | --- | --- | --- | --- | --- | --- |
| py_entry | 1 / 1 | 8.2 MB / 8.2 MB | 1 and 1 / 1 and 1 | 17.3 s / 17.1 s | 80 / 59 | 0.738 |
| py | 1 / 1 | 8.2 MB / 8.2 MB | 1 and 1 / 1 and 1 | 17.2 s / 17.2 s | 77 / 55 | 0.696 |
| qjs | 1 / 1 | 0.39 MB / 0.39 MB | 1 and 1 / 1 and 1 | 115 ms / 115 ms | 3 / 2 | 0.667 |
| lua | 1 / 1 | 0.20 MB / 0.20 MB | 1 and 1 / 1 and 1 | 75 ms / 76 ms | 2 / 1 | 0.500 |

Medians; counts identical in all five rounds. Every gate passes. The pool
start is faster because nothing is prepared first: on main the time includes
`prepare/2`. qjs and lua are at the clock's resolution. On main the image has
one more holder, the caller of `prepare/2`.

Script and log: `test/audit/raw/auto-share/`.

## What a module takes in the module cache (2026-11-13)

Sets the default for `max_resident_module_bytes`. Each module loaded once with
`wasm:load/1` into a running cache; the stored size is what the cache measures
when it stores the module (`erts_debug:size_shared/1` of the published entry),
read as the change in `wasm_module_cache:stats()`'s `bytes`.

| module | input | stored | stored / input |
| --- | ---: | ---: | ---: |
| `lua_reactor.wasm` | 0.6 MB | 7.0 MB | 12.1x |
| `qjs_reactor.wasm` | 1.4 MB | 25.2 MB | 19.6x |
| `qjs.wasm` | 1.8 MB | 35.9 MB | 20.4x |
| `py_reactor.wasm` | 30.9 MB | 118.5 MB | 4.0x |
| `python.wasm` | 26.3 MB | 181.6 MB | 7.2x |

The default budget, 2 GiB, holds eleven of the largest. The default
`max_module_bytes`, 64 MiB, is twice the largest input.

## WASI 0.3 serving: trailers, streamed responses, middleware (2026-11-14)

Measured against main (`cf67a00`), each sample a fresh VM at `+S 10:10`, six
rounds interleaved, both orders, each round started at a one-minute load below
8 (6.58 at most), with the gates fixed in the plan.

| path | main | candidate | ratio | gate | result |
| --- | --- | --- | --- | --- | --- |
| 0.2 `run_serve/4`, hello world, us a request | 733.5 | 730.0 | 0.995x | 1.03x | pass |
| 0.2 listener, hello world, requests a second | 6454.2 | 6363.3 | 1.014x in time | 1.03x | pass |
| 0.3 listener, hello world, requests a second | 1665.0 | 1721.6 | 0.967x in time | 1.03x | pass |

Medians. The faster 0.3 row is within the run's noise, not a gain.

Reported, not gated: wasmtime's echo handler answering a 4 MiB body over
HTTP/1.1, milliseconds from the end of the request.

| | main | candidate |
| --- | --- | --- |
| to the first byte of the response | 4334.0 | 10.4 |
| to its last byte | 4337.7 | 4096.7 |

On main the listener held the whole body before it sent anything; it now sends
the head when the handler returns it and each piece as the guest writes it.

Scripts and log: `test/audit/raw/wasi3-serving/`.

## A composed async call that waits (2026-11-14)

A waiter now looks for a ready pending task before it blocks, and a pending
task records its mode and an optional link to a caller's subtask. Measured
against main (`cefb336`), each sample a fresh VM at `+S 10:10`, six rounds
interleaved, both orders, each round started at a one-minute load below 8
(7.45 at most), with the gates fixed in the plan.

| path | main | candidate | ratio | gate | result |
| --- | --- | --- | --- | --- | --- |
| `call_async` on asyncval's `read-future`, us | 478.8 | 483.8 | 1.010x | 1.03x | pass |
| `call_async` on asyncval's `sum-stream` (100 bytes), us | 4798.1 | 4766.9 | 0.994x | 1.03x | pass |
| 0.3 listener, hello world, requests a second | 1665.0 | 1694.0 | 0.983x in time | 1.03x | pass |

Medians. The faster rows are within the run's noise, not a gain.

Scripts and log: `test/audit/raw/async-subtasks/`.

## A stackful async callee in a fiber (2026-11-14)

Every host-side core function a component's linker builds now checks one
process-dictionary key, which says whether it runs in a fiber, and a
realloc or destructor called from the host checks another. Measured against
main (`95bda38`), each sample a fresh VM at `+S 10:10`, six rounds
interleaved, both orders, each round started at a one-minute load below 8
(7.34 at most), with the gates fixed in the plan.

| path | main | candidate | ratio | gate | result |
| --- | --- | --- | --- | --- | --- |
| 0.2 `run_command`, `p2_cli_hello_stdout`, ms | 1.581 | 1.549 | 0.980x | 1.03x | pass |
| 0.2 `run_serve/4`, hello world, us a request | 778.1 | 769.0 | 0.988x | 1.03x | pass |
| `call_async` on asyncval's `read-future`, us | 486.0 | 489.4 | 1.007x | 1.03x | pass |
| `call_async` on asyncval's `sum-stream` (100 bytes), us | 4910.3 | 4841.5 | 0.986x | 1.03x | pass |
| 0.3 listener, hello world, requests a second | 1636.6 | 1699.3 | 0.963x in time | 1.03x | pass |

Medians. The faster rows are within the run's noise, not a gain.

Scripts and log: `test/audit/raw/stackful-fibers/`.

## An async export found by its declaration (2026-11-14)

An async call now finds its lift and callback in a map the linker built,
instead of scanning every core's exports by name. Measured against main
(`ceb141f`), each sample a fresh VM at `+S 10:10`, six rounds interleaved,
both orders, each round started at a one-minute load below 8 (7.98 at most),
with the gates fixed in the plan.

| path | main | candidate | ratio | gate | result |
| --- | --- | --- | --- | --- | --- |
| `call_async` on asyncval's `read-future`, us | 500.4 | 497.9 | 0.995x | 1.03x | pass |
| `call_async` on asyncval's `sum-stream` (100 bytes), us | 5170.9 | 5149.9 | 0.996x | 1.03x | pass |
| 0.3 listener, hello world, requests a second | 1610.9 | 1612.7 | 0.999x in time | 1.03x | pass |

Medians. Scripts and log: `test/audit/raw/async-targets/`.

## Interface functions called as declared (2026-11-14)

Every per-export table (core function, string encoding, realloc and
post-return, handle signature) now covers an interface's functions. The
single-core decision reads them too, and is now made once when a component
is prepared rather than for every instance. Measured against main (`6ffd85b`),
each sample a fresh VM at `+S 10:10`, six rounds interleaved, both orders,
each round started at a one-minute load below 8, with the gates fixed in the
plan.

| path | main | candidate | ratio | gate | result |
| --- | --- | --- | --- | --- | --- |
| 0.2 `run_command`, `p2_cli_hello_stdout`, ms | 1.573 | 1.552 | 0.987x | 1.03x | pass |
| 0.2 `run_serve/4`, hello world, us a request | 786.4 | 801.6 | 1.019x | 1.03x | pass |
| 0.2 listener, hello world, requests a second | 6535.5 | 6689.0 | 0.977x in time | 1.03x | pass |

Medians; one-minute load 7.07 to 7.28. `handle` now has a declared binding,
so each call goes through the realloc the lift names instead of the default
path: about 2% on `run_serve/4`, within the gate.

The first run failed one gate: `run_serve/4` at 1.033x (774.9 against 800.1
us), with the single-core decision read again for every instance and dearer
by about 7 us for a proxy component (29.6 against 36.7 us). Before that, a
first version that took every interface function into account sent each
proxy component (`run` in a shim core, `handle` in the main one) through the
full linker: 1.03x to 1.45x on `run_serve/4` in three quick pairs at a load
of 15. Only an interface function whose name the entry core also exports now
needs the linker.

Audit over the 149 wasmtime components (`p2`, `p3` and the serve programs):
the single-core decision is unchanged for every one, the 97 synchronous
interface functions resolve to the same core function as by name, and none
gains a post-return. Scripts, logs and the audit: `test/audit/raw/iface-declared/`.

### Cooperative threads and forwarding (2026-11-16)

Every async built-in now checks that its instance may leave (one dictionary
read), and a synchronous component call sets up what the async built-ins read
when the component binds one. Measured against main (`5ae5f0f`), each sample a
fresh VM at `+S 10:10`, five rounds interleaved, both orders, each round
started at a one-minute load below 8, minimum of each arm, with the gate fixed
in the plan. The same script was then run with main on both sides, to price
the measurement itself.

| path | main vs main | candidate run 1 | candidate run 2 | gate |
| --- | --- | --- | --- | --- |
| `call_async` on asyncval's `read-future` | 0.997x | 1.021x | 1.031x | 1.03x |
| `call_async` on asyncval's `sum-stream` (100 bytes) | 0.998x | 1.016x | 1.018x | 1.03x |
| `call/4` on `composed`'s `run` (recorded, not gated) | 1.046x | 1.233x | 1.012x | none |

Run 2 is the final code; run 1 set up every synchronous call, which cost a
small one about 0.1 us (0.416 against 0.513 us), so the setup now runs only
for a component that binds an async built-in. Run 2's `read-future` is past
the gate by 0.1%. Main against itself gives per-round ratios from 0.958 to
1.015 on `read-future` and 1.046x on the synchronous call, so a 3% gate is
finer than this measurement resolves; the check the candidate adds costs
9 ns a built-in call (11.9 against 2.8 ns in isolation), under 0.2% of a
480 us call. Accepted on that evidence. Load 5.96 to 7.88.

Scripts and logs: `test/audit/raw/cm-threads/` (`run.log` is run 2, `null.log`
main against itself; run 1's log was overwritten by run 2).

### Snapshots of component instances (2026-11-17)

A component worker request started from an image, against one that
instantiates the component cold, and the cold path and a core snapshot
restore against main (`6ba03a8`). Each sample a fresh VM at `+S 10:10`, five
rounds interleaved, both orders, each round started at a one-minute load
below 8 (7.13 to 7.89), minimum of each arm, with the gates fixed in the plan.
Main was run against itself first, with the same script.

| fixture, us a request | candidate, image | candidate, cold | main, cold | image / cold | gate |
| --- | --- | --- | --- | --- | --- |
| `statecore` (one core, a global) | 384.1 | 578.1 | 574.3 | 0.66x | 0.8x |
| `twocore` (two linked cores) | 373.5 | 735.2 | 759.7 | 0.51x | 0.8x |
| `realupper` (wasip2 command, stdio per request) | 2275.7 | 6723.6 | 6817.2 | 0.34x | 0.8x |

| path, candidate / main | ratio | main / main | gate |
| --- | --- | --- | --- |
| cold `statecore` | 1.007x | 0.990x | 1.03x |
| cold `twocore` | 0.968x | 0.991x | 1.03x |
| cold `realupper` | 0.986x | 0.999x | 1.03x |
| QuickJS reactor, a core image restored per request (12.541 against 12.322 ms) | 1.018x | 0.987x | 1.03x |

Every gate passes. The cold path compiles the component's cores again on every
request: a request's process releases them when it ends, and the module cache
evicts them. At its default of 50 loads a second the cache refuses a cold
worker past that rate, so both arms ran with `max_module_loads_per_second`
raised; a worker started from an image keeps its modules claimed and loads
nothing. Four `realupper` cold samples are missing (two of the candidate's
and one of main's in the gate run, one in the null run): the bench
adapter's cleanup deleted a table its runner had already taken with it, and
the reaper's log line took the sample's place in the output. The minimums are
over the samples present; the adapter now tolerates it.

Scripts and logs: `test/audit/raw/cm-snapshot/`.

## The six results behind the design, as the README gave them (2026-11-17)

These six paragraphs were the README's "Why it is built this way" section
until 2026-11-17, when the README was cut to one screen. They are kept here
word for word, so nothing the README cited is lost. The README gave the
numbers without the run behind them. Where a fuller record of a number
exists, it is named after the paragraph.

**Walking a nested list is faster than a flat instruction array.** We ran the
same program of 2.4 million instructions both ways. Walking a nested tree of
lists took 3.7 ns per instruction. A flat array of bytecode with a program
counter, the design every C interpreter uses, took 5.6 ns. In Erlang,
`element/2` with an index known only at run time checks its bounds each time.
Matching the head of a list is a pointer read, and the compiler turns it into
a jump table. WebAssembly control flow is structured: blocks nest, so the
interpreter needs no program counter at all.

Also in: the `wasm_exec` moduledoc.

**An Erlang float cannot be NaN or Infinity.** `0.0/0.0` raises `badarith`,
and `<<F:64/float>>` does not match those bit patterns. So the runtime stores
floats in a mixed form: an Erlang float when possible, a tuple or atom
otherwise. We measured a C NIF as an alternative, and it was *slower*. A NIF
that handles NaN must return the raw bit pattern, and each one is a big
integer allocated on the heap.

Also in: `docs/design-notes.md`, "Float representation, and why there is no
NIF" (f64 add, 1,000,000 operations: 8.9 ns hybrid Erlang, 13.1 ns NIF).

**A `v128` is a binary, not a 128-bit integer.** Binary syntax cuts each field
to its declared width, so the overflow of each lane is handled with no extra
work, and the vector is built in one allocation. `i32x4.add` took 11.8 ns, and
126 ns as an integer. `i8x16.add` took 14.6 ns, and 610 ns as an integer.

Also in: `test/audit/CONFORMANCE.md`, "SIMD: why a `v128` is a binary"
(200,000 iterations, minimum of five).

**Garbage-collected objects cannot use the BEAM garbage collector.** These
objects can change and can point to each other in cycles. The only mutable
container the BEAM collector traces holds integers. So the objects live in a
store that this runtime owns and collects itself. This is affordable only
because the interpreter keeps all execution state in plain data. Between two
calls, the operand stack is empty, so the runtime can list every root without
stack maps or safe points.

**The collector is generational, and the generations cost nothing to track.**
Object ids come from a counter and are never reused. So the objects created
since the last collection are exactly a range of ids, and the young
generation needs no bookkeeping. After a thousand allocations, a minor
collection takes 0.083 ms, whether a thousand or a hundred thousand objects
are alive. Tracing a hundred thousand objects takes 14.9 ms.

Also in: `docs/gc.md`, the table of major and minor collections by live set.

**`atomics` arrays make linear memory possible without native code.** A store
takes 6 ns. Rebuilding an immutable binary takes 1201 ns. Memory is a set of
`atomics` arrays sized to the memory, so growing it adds arrays and copies
nothing. A memory restored from a snapshot reads the image's pages where they
are, and copies a 4 KiB page only the first time the guest writes to it. So a
CPython restore takes 0.8 ms instead of 12.

Also in: the `wasm_memory` moduledoc (6.1 ns for a raw 64-bit `atomics`
store, 1201 ns for a 64 KiB binary rebuild), and "Restore against the 0.8
releases (from docs/snapshots.md)" below (CPython 12.0 ms against 0.79 ms).

## A benchmark that lied, and how it was caught (from the design notes)

Moved word for word from `docs/design-notes.md` on 2026-11-17, when the guides
stopped carrying measurement history; only the headings changed, and links to
other pages became file names. The source gave no date or commit.

To compare two versions (A and B) of the code, the benchmarks ran them in
turn, one after the other, in the same VM. This removes the effect of the
machine's load changing over time, so it was used for every A/B comparison
here. On a workload that uses a lot of memory, it reported that
superinstructions made the code **2x slower**, every time (0.49x across three
runs).

A control experiment found the cause. With *all fusions disabled*, both
versions ran exactly the same code, and the same harness still reported 0.38x.
So the harness was wrong, not the runtime. Switching between two instances
switches between two 1 MiB linear memories, and the CPU cache keeps losing its
contents. The same instance measured twice in a row ran in 1560 us, against
2200 us when switching.

Running in turn is right when the machine's load changes, and wrong when each
version uses a lot of its own memory. Those A/B comparisons now run each
version in its own VM, several times, and keep the minimum. Measured that way,
fusion is **1.14x faster** on the same workload, not 2x slower.

This is recorded because a benchmark that gives a stable, repeatable, wrong
number is more dangerous than a noisy one. Only the null experiment found it:
running the comparison with no real difference between the two sides.

## Where a call's time goes (from the design notes)

Moved word for word from `docs/design-notes.md` on 2026-11-17, when the guides
stopped carrying measurement history; only the headings changed, and links to
other pages became file names. The source gave no date or commit.

Decomposing `wasm:call/3` on a trivial exported function showed that execution
was the smallest part of it:

| stage | cost |
| --- | ---: |
| export name lookup | 26 ns |
| instance state read (ETS) | 105 ns |
| **interpreter execution** | **~45 ns** |
| instance state write-back (ETS) | 185 ns |

For a short call, most of the time went into copying the instance's mutable
state out of ETS and back in. These changes followed:

- **Skip the write-back when nothing changed.** A function that only reads
  threads the same `#mut{}` term straight through, so `=:=` is a pointer
  comparison and the ETS write disappears entirely. Most compute functions
  mutate no globals, tables or memory size.
- **Build the locals tuple in one pass.** `lists:split` then `lists:reverse`
  then `++ Defaults` walks the arguments three times and allocates three lists.
  Popping top-first into an accumulator seeded with the defaults produces the
  same tuple in one pass. Interleaved A/B over 7 rounds: **32.7 ns to 17.6 ns,
  1.86x**, consistent in every round.
- **Precompute the `{func, N}` control frame** at instantiation instead of
  allocating one per call.

### Removing the state read

That state read turned out to be term-copy cost, not table overhead: the same
`ets:lookup_element` returning an atom costs 30 ns, a big nested term 175 ns,
and the real Rust module's state 398 ns. Meanwhile a process dictionary read
costs 9 ns regardless of size, because it does not copy.

So each process caches the state it last saw together with a version counter
held in an `atomics` slot. A hit is an `atomics:get` plus a dictionary lookup;
any process's write bumps the counter and invalidates every other cache. That
coherence property is asserted in both directions by
`wasm_worker_SUITE:state_stays_coherent_across_processes/1`.

Interleaved A/B on the real Rust module: **398.5 ns to 18.8 ns, 21x**, stable
across all seven rounds (399-407 against 19-20).

### Superinstructions

Chosen from measured frequencies over ~25,000 instructions of real Rust and
clang output rather than from intuition. `local.get` alone is 28.3% of the
stream and `i32.const` a further 17.6%. The fused sequences are
`local.get,i32.const,i32.add` (address arithmetic), `local.get,i32.load`,
`local.get,local.get`, `local.get,i32.const`, and `i32.eqz,br_if`.

Only straight-line runs are fused. `br_if,local.get` is a frequent adjacency
but must never be merged, because the `local.get` runs only when the branch is
not taken.

Removes 23.9% of static instructions on the clang fixture; worth roughly
1.02x to 1.14x of wall clock depending on workload. Fusion can be disabled with
`wasm:instantiate(M, Imports, #{fuse => false})`, which is how it was measured
and how a suspected fusion bug would be isolated.

### Bulk memory, and where a NIF *is* justified

The float experiment found a NIF losing to pure Erlang. Bulk memory is the
opposite, and measuring it first found two defects worth fixing before any
native code:

| operation, 64 KiB | before | after | ceiling (`binary:copy`) |
| --- | ---: | ---: | ---: |
| `load_bytes` | 1437 us | **122 us** | 5.5 us |
| `memory.copy`, disjoint | 5424 us | **257 us** | 5.5 us |
| `memory.fill` | 145 us | 145 us | 5.5 us |

`memory.copy` was testing only `Dst =< Src` to decide whether it needed a
backward copy, so every high-to-low copy took the byte-at-a-time path even when
the ranges were disjoint. `load_bytes` was building 8192 small binaries and
joining them instead of accumulating into one.

Even after a 21x and an 11.8x fix, bulk memory is still 26x to 47x slower than
`memcpy`, and Erlang cannot close that gap: it must build the bytes from
64-bit atomic words one at a time. So here, unlike for floats, a native
backend would be worth having. If one is written, the memory-model property
test will check it with no extra work.

## The feature page's benchmarks (from docs/features.md)

Moved word for word from `docs/features.md` on 2026-11-17, when the guides
stopped carrying measurement history; only the headings changed, and links to
other pages became file names. The source gave no date or commit.
`docs/features.md`, "What it costs", keeps the summary.

Measured on Apple Silicon, OTP 29, with `rebar3 bench`. The numbers give an
idea of the costs. They are not exact results for comparing runtimes.

**On measurement conditions.** The machine had a load average of about 30,
and runs of the same code varied by up to 3 times. Read the absolute numbers
as an order of magnitude only. When the page claims that a *change* helped, it
was measured like this: both versions ran in turn in one VM for several
rounds, and the minimum of each version was kept. So changes in load affect
both versions equally. One run before and one run after, on a loaded machine,
proves nothing, and such numbers are not given here.

### Pipeline

| Operation | Cost |
| --- | ---: |
| decode | 6.3 us |
| validate | 5.6 us |
| compile (decode + validate) | 13.2 us |
| instantiate | 2.9 us |
| call round trip | 0.40 us |

Instantiation at 2.9 us is the important number for plugins and for one
instance per request. There, what matters is how cheaply the runtime creates
and discards an instance, more than how fast a long run goes.

### Execution

| Operation | Cost |
| --- | ---: |
| interpreter dispatch | 4.9 ns/instruction (206 M instr/s) |
| memory load i32, aligned | 18.2 ns |
| memory store i32, aligned | 48.2 ns |
| memory store i64, aligned | 32.7 ns |
| memory load i8, unaligned | 18.1 ns |
| `memory.fill` | 0.43 GB/s |

An i32 store costs more than an i64 store because `atomics` granularity is 64
bits, so a 32-bit write is a read-modify-write while an aligned 64-bit write is
a single operation.

**How much garbage collection support slowed down code that does not use
it.** Measured before the work and again after, minimum of three runs each:

| Path | Before | After |
| --- | ---: | ---: |
| interpreter dispatch | 4.9 ns/instr | 4.9 ns/instr |
| call round trip | 0.40 us | 0.40 us |
| instantiate | 3.07 us | **2.93 us** |
| memory load i32 | 16.8 ns | 18.2 ns |
| compile | 11.8 us | 13.2 us |

These measurements found three slowdowns. All three were fixed:

- **Dispatch had slowed 18%.** The new instructions were inserted early in the
  interpreter's clause list, so every common instruction was tested against
  forty new patterns first. Moving them after the common ones gave back the old
  speed exactly.
- **Instantiate had slowed 33%**, because the validation context is rebuilt per
  instance and canonicalising interns every recursive type group. Now the result
  for the last module is kept and reused, which is why it is *faster* than
  before. The first attempt used a cache with `phash2` of the module as key, and
  was even slower: hashing a large module costs more than the work it saved.
- **Memory access had slowed 15%**, because the page count moved behind an
  accessor. Inlining it, and keeping a plain record match for a private memory,
  removed most of the slowdown.

Two real costs remain. Memory access is 1.4 ns slower, because a memory can
now be shared. Compile is 1.4 us slower, because of canonicalisation: a
module's recursive type groups are stored once in a node-wide table, so that
the same type is equal in every module.

### Scheduler responsiveness

This result shows the difference from a runtime called through a NIF. An
unrelated Erlang process measures how long its own messages take to come
back, while WebAssembly infinite loops keep every scheduler busy.

The measurement is **compared with a control**: the same number of pure-Erlang
busy loops. A comparison with an idle node would only measure the cost of
fourteen busy schedulers, and wrongly report it as a property of this
runtime.

| Condition | p99 message latency |
| --- | ---: |
| idle | 1 us |
| 14 pure-Erlang busy loops (control) | 6-246 us |
| 14 WebAssembly infinite loops | 2-153 us standalone, 11.4 ms under Common Test |

Measured the same way, the two cases give similar numbers, and that is the
result: the interpreter gives up the scheduler like ordinary Erlang code. Every
dispatch step is an Erlang function call and therefore consumes a reduction, and
an infinite `loop` runs in **constant space** (986 words, flat, at 780M
reductions per second), so the heap does not grow and the garbage collector does
not pause it either. With a runtime called through a NIF, the process would not
answer at all until the call finished.

Two warnings. The results vary a lot: runs of the *same* case went from 2 us
to 1005 us. So one before-and-after pair can show any result, and an earlier
version of this section reported a 40 times slowdown that was one noisy
sample. Also, under Common Test the same measurement always reports 11.4 ms
for the WebAssembly case, while its Erlang control reports 6 us. Nobody knows
why yet, and the gap does not appear outside Common Test.
`scheduler_stays_responsive/1` now takes the minimum of several rounds per arm
and logs both, instead of comparing with an idle node using a limit so large
that it would hide a real 49 ms block.

## Path arm results (from bench/paths/README.md)

Moved word for word from `bench/paths/README.md` on 2026-11-17, when the guides
stopped carrying measurement history; only the headings changed, and links to
other pages became file names. Each block names its own commits where the
source did. The README keeps how to run each arm.

### Thresholds, and what they cost

A threshold chosen after seeing the result is not a threshold. These were set
before the resource model was written, in the plan that called for it, and the
measurement below is what it came out at.

| path | threshold | before | after | ratio |
| --- | --- | ---: | ---: | ---: |
| `memory.grow`, standalone | no more than 3x | 3320 ns | 8530 ns | 2.6x |
| `memory.grow`, exported | no more than 3x | 4670 ns | 8265 ns | 1.8x |
| `memory-new+free-1page` | none set | 2776 ns | 4154 ns | 1.5x |
| `call-fac-10` | untouched | 1414 ns | 1417 ns | 1.0x |
| `write_memory-64k` | untouched | 152.8 us | 154.8 us | 1.0x |

Creating, growing and releasing a memory became `wasm_keeper` transactions,
which is a synchronous round trip where there had been a lock-free counter
bump. About 3.8 us of the growth figure is that round trip. The rest of the
standalone arm is a second change in the same commit: a standalone memory is
now observable, so growing it publishes a chunk tuple as well as a size, which
an exported memory was already paying for and a standalone one was not.

Execution is untouched, which is the point of putting the transaction on the
lifecycle path and not on the access path. Missing the growth threshold would
have meant a lock per memory instead of a central process.

Those are the micro-arms. A real instantiate-and-destroy loop went the other
way, because the store used to keep every chunk tuple, table array and global
cell ever made. Ten thousand cycles of the 17-page Rust plugin, one live at a
time:

| | rows left in the store | live VM memory | us per instantiate |
| --- | ---: | ---: | ---: |
| before | 20,015 | 20.1 GB | 496 rising to 638 |
| after | 15 | 87 MB | 348 to 376, flat |

`pages_in_use` read 0 at both ends of both runs, which is what made this
invisible: the counter was right and the store was not. Instantiation got
faster because it stopped allocating on top of its own garbage.

#### Execution leases, against the threshold recorded before them

The gate was fixed at **no more than 10% on a call against a linked or shared
object store**, and written down before the mechanism existed. Four interleaved
passes, minimum of each, `e0fb152` against the leases:

| arm | before | after | change |
| --- | ---: | ---: | ---: |
| `gc-call-alloc-linked` | 542.5 ns | 564.1 ns | +4.0% |
| `gc-call-pure-linked` | 157.8 ns | 165.8 ns | +5.1% |
| `gc-call-alloc-unlinked` | 542.6 ns | 587.6 ns | +8.3% |
| `gc-call-pure-unlinked` | 144.4 ns | 165.6 ns | **+14.7%** |

The arm the gate names passes at +4.0%. A lease is two `atomics`
read-modify-writes, about 21 ns, taken once per outermost call, so it lands
hardest on the shortest call: `pure` allocates nothing and exists only to price
the mechanism.

**The unlinked arms were supposed not to move at all, and they do.** The plan
had an instance alone in its process take no lease. That is not sound, and the
reason is a case the plan did not consider: a heap becomes shared when a second
instance links to it, which can happen while a call on that heap is already
running. That call took no lease, nothing can observe it, and the new instance
is then free to collect underneath it. So a lease is taken whenever the store
exists at all. A module declaring no struct and no array type has no store and
pays one comparison.

The alternative the plan named for missing the gate, moving leases off the call
path and making collection owner-only, gives up collecting a shared store
altogether. 21 ns is the cheaper trade.

#### Keeping what a trap wrote

No threshold was set for this one. Every store mutation is recorded so the
invocation's catch can commit it, which is one process dictionary write per
mutation and one erase per top-level call. Four interleaved passes, minimum of
each, `f1bdedb` against the checkpoints, at a load average of 25 so read them
as indicative:

| arm | before | after | change |
| --- | ---: | ---: | ---: |
| `global.set-x1000` | 88.0 us | 96.8 us | +10.0% |
| `call-through-host-import` | 210.0 ns | 222.1 ns | +5.8% |
| `call-fac-10` | 1440.5 ns | 1432.0 ns | none |

About 8.8 ns per `global.set` and about 12 ns per top-level call. The
`global.set` arm does a thousand of them in one call and is the worst case on
purpose; `call-through-host-import` is a 210 ns call, which is why a fixed 12 ns
shows as 6% there and as nothing on a 1.4 us one.

The key those writes are made under is a bare reference rather than a
`{wasm_checkpoint, Id}` tuple. Building and hashing the tuple on every mutation
cost more than the write it was the key for: the same arm measured +20.3% that
way, against +10.0% now.

#### The invocation budget

The plan asked for one thing here: that the charged edge did not get slower.
Fuel is charged at every loop back edge and every call, and it stays an
immutable field read; the budget is touched only at boundaries. Three
interleaved passes, minimum of each, `7a8b31e` against the budget, at a load
average between 24 and 51 so treat them as indicative:

| arm | before | after | change |
| --- | ---: | ---: | ---: |
| `call-fac-10` | 1489.2 ns | 1473.1 ns | none |
| `global.set-x1000` | 97.7 us | 94.5 us | none |
| `call-through-host-import` | 225.0 ns | 263.8 ns | +17.2% |

The charged edge is unchanged, which was the requirement. What moved is the
host-call boundary: two process dictionary operations per outermost invocation
and three per host call, to publish the fuel a nested call continues from,
count the call, and adopt whatever came back. About 39 ns on a 225 ns round
trip through an import that does nothing. A host function that does real work,
which is every WASI call, is measured in microseconds.

#### Enforcing the page ceiling

A holder's total is kept as a running sum in the keeper rather than as an index
from holder to memories, because growth has to check every holder of the memory
being grown. Three interleaved passes, minimum of each, `36afdd0` against the
ceiling, at a load average of 6 to 10:

| arm | before | after | change |
| --- | ---: | ---: | ---: |
| `instantiate-fac` | 3438.5 ns | 3436.9 ns | none |
| `memory-new+free-1page` | 4455.1 ns | 4630.4 ns | +3.9% |

Instantiation is unchanged because a limits map without `max_memory_pages`
short-circuits before it reaches the keeper at all. What moved is creating and
releasing a memory, which now adds to and subtracts from a holder's total.

Recorded on an Apple M4 Pro, OTP 29, `a6be24d` against the resource model.

### Which fusion rules actually fire

A rule that never matches and a rule that matches and does not pay look
identical in a timing. `fusecount` tells them apart by walking the lowered IR
of an instance built with `fuse => true` against one built with `fuse =>
false`, so nothing is counted inside a timed run and the interpreter carries no
counters:

```sh
erlc -o bench/paths -pa _build/default/lib/wasm/ebin bench/paths/fusecount.erl
erl -noshell -pa _build/default/lib/wasm/ebin -pa bench/paths \
    -run fusecount main test/fixtures/lang/qjs.wasm
```

Add `show` after the path to print the IR, which is readable for a benchmark
loop and is not for anything else.

Over 560,000 instructions of QuickJS, every rule fires and fusion removes 22.1%
of dispatches; over the 46 KB Rust plugin, 24.1%. Over `bench/cross/loop.wat`,
which is what the cross-runtime arm times, only two of the nine fire:

| module | instructions | after fusion | removed |
| --- | ---: | ---: | ---: |
| `loop.wasm` | 24 | 18 | 25.0% |
| `plugin.wasm` | 13,931 | 10,569 | 24.1% |
| `qjs.wasm` | 559,987 | 435,991 | 22.1% |

**So the benchmark loop is not a sample of the rules.** Seven of the nine were
chosen from real clang and Rust output and the loop exercises none of them. A
fusion change has to be counted on a real module and timed on the loop, and the
two answer different questions.

#### What `fc183c1` actually did

`fc183c1` added four rules and measured -1.3%, and there was no way at the time
to say whether they had run. Counted against `54761de`, on the loop, exactly
one of the four fires: `lg_const_add_set` replaces the `lg_const_add`,
`local.set` pair the older rules left. The loop body goes from 16 dispatches
per iteration to 15.

| | dispatches per iteration | ns/iteration |
| --- | ---: | ---: |
| `54761de` | 16 | 111.6 |
| `fc183c1` | 15 | 108.8 |

**6.25% fewer dispatches bought 2.5% of the time**, consistently in that
direction across three interleaved passes but inside the run-to-run spread of
either arm. So the rules do fire, the change is a small real win rather than
the nothing it looked like, and dispatch count is worth about a third of its
face value on this loop. The rest of the time is in the operand traffic around
the dispatch, which is what a bounded top-of-stack cache is aimed at and what
another peephole rule is not.

### Compiling one function instead of interpreting it

`corespike` answers a feasibility question and no others: what would a
compiler get, if wasm IR were turned into Core Erlang and handed to the
compiler and JIT that are already here?

```sh
erlc -o bench/paths -pa _build/default/lib/wasm/ebin bench/paths/corespike.erl
erl -noshell -pa _build/default/lib/wasm/ebin -pa bench/paths -pa bench/cross \
    -run corespike main bench/cross/loop.wasm
```

It asserts the same checksum as the interpreter at five sizes before it reports
a time, because a faster answer to a different computation is not a result.
**2.59 ns/iteration against the interpreter's 60.5**, which is faster than
wasm3 and slower than V8.

It is in `bench/` and not `src/` on purpose. It loads one literal module name,
once, never unloads or purges, and covers only blocks, loops and the i32
arithmetic this loop uses; anything else raises `{unsupported, Instr}`. See
`test/audit/PERF.md` for the list of what a real compiler would have to handle
first.

### How much of a module a compiler could take

`corespike` reports 2.59 ns/iteration on a subset. `subset` says how much of a
real module has that shape, by walking the lowered IR of every function and
sorting each instruction into a category. A compiler supporting a set of
categories can take exactly the functions whose categories fit inside it, so
the table is a direct answer to "what does the next restriction buy".

```sh
erlc -o bench/paths -pa _build/default/lib/wasm/ebin bench/paths/subset.erl
erl -noshell -pa _build/default/lib/wasm/ebin -pa bench/paths \
    -run subset main test/fixtures/lang/qjs.wasm why
```

**The subset `corespike` covers is 0.5% of QuickJS by function and 0.02% by
instruction**, and 4.7% and 0.04% of the Rust plugin. Adding restrictions back,
by share of instructions:

| compiler supports | qjs funcs | qjs instrs | plugin funcs | plugin instrs |
| --- | ---: | ---: | ---: | ---: |
| i32, control, locals | 0.5% | 0.0% | 4.7% | 0.0% |
| + i64, div/rem | 1.1% | 0.0% | 4.7% | 0.0% |
| + memory | 8.2% | 2.4% | 16.0% | 22.7% |
| + globals, floats | 10.3% | 3.2% | 16.7% | 22.8% |
| + calls | 94.1% | 73.8% | 100% | 100% |

The remaining 5.9% of QuickJS is SIMD, and nothing in either module uses
tables, the GC types or atomics.

**So there is no cheap on-ramp.** A compiler that cannot call is worth nothing
on real code: leaf functions doing pure integer arithmetic are 107 instructions
out of 560,000. The compiled-to-interpreted boundary is not the last piece of
the project, it is the first, and the cost of crossing it in both directions is
what decides whether the rest is worth building. Memory is the second: it
alone takes the plugin from nothing to 22.7%.

Static counts weight every instruction equally, which a loop body is not. Read
the table as a ceiling on coverage, not as a share of run time.

### What a call costs, and what it would cost a compiled function

`subset` says the boundary is the first thing a back end needs. `callcost`
prices it, before any of it is written:

```sh
erlc -o bench/paths -pa _build/default/lib/wasm/ebin bench/paths/callcost.erl
erl -noshell -pa _build/default/lib/wasm/ebin -pa bench/paths -pa bench/cross \
    -run callcost main
```

Inside the interpreter a call is a trampoline: `enter/5` stashes the caller's
continuation in `#st.frames` and tail-calls `run/3`, so no Erlang frame is used
and no state is rebuilt. A compiled function cannot do that, because its
continuation is a Core Erlang frame. It has to make a nested invocation through
`wasm_exec:call/5`, which is what `foreign_call` already does for a call into
another instance, so the floor can be timed from Erlang with no compiler.

Three passes on a two-function module whose loops differ in exactly one thing,
whether the accumulator is incremented by a call or in line:

| | ns per call |
| --- | ---: |
| interpreted call, trampolined | 43.5 to 44.7 |
| nested invocation, the floor | 37.4 to 43.4 |

**They are the same, which was not the expected answer.** The nested path
rebuilds a state and publishes fuel on return, and it still comes out level,
because it skips the `call` dispatch and the operand-stack traffic the
trampoline pays instead.

So the boundary is about 40 ns and the compiled body it replaces runs about 25x
faster: `corespike`'s loop is 68 ns interpreted and 2.59 ns compiled. A
compiled function breaks even once its interpreted body would have cost more
than the boundary, which is about six instructions. QuickJS functions average
336. And a compiled function calling a compiled one is an ordinary Erlang call
at a couple of ns, which is 94% of the calls once the coverage above holds.

Three things this does not price, each of which only adds: the caller's own
state threaded into the crossing, the interpreter's side of an
interpreted-to-compiled call, and the try/catch a trap has to unwind through.

#### What the generator's limits have to be

`subset` also reports the shapes a code generator is bounded by, so the limits
come from the two real modules rather than from a guess. A generated control
continuation carries the frame's locals plus whatever operands are live across
its boundary, so its arity is bounded by params plus locals plus the operand
height the validator already recorded.

| | plugin max | plugin p99 | qjs max | qjs p99 |
| --- | ---: | ---: | ---: | ---: |
| params + locals | 15 | 12 | 63 | 30 |
| operand height | 8 | 7 | 12 | 10 |
| bound on continuation arity | 20 | 18 | **71** | 37 |
| control frames per function | 118 | 41 | **1016** | 165 |
| control nesting | 18 | 9 | **257** | 30 |
| compilable functions | 150 | | 1666 | |

**Arity is not the constraint it looked like.** The worst function in QuickJS
would generate a continuation of 71 arguments against the BEAM's limit of 255,
so a bound anywhere above about 128 costs no coverage at all. The decoder's
one-million-local ceiling and a `nparams =< 254` test are both theoretical.

What is real is the **atom pools**, since a Core function identifier has to be
an atom. One name per compiled function needs to cover 1666. One name per
control frame does *not* need to cover 1016: `letrec` scoping means sibling
frames can reuse a name, so what has to be covered is the nesting depth, 257.

## The tuning guide's measurements (from docs/tuning.md)

Moved word for word from `docs/tuning.md` on 2026-11-17, when the guides
stopped carrying measurement history; only the headings changed, and links to
other pages became file names. The source gave no dates, except where the text
names a release (0.4.3, 0.5.0, 0.7.0). Fuller records of most of these runs are
earlier in this file, under "Heap floors" and "Workers and pools" in the topic
index. "Above" and "below" in them refer to the old guide's sections, kept here
as headings.

### Find out where the time goes

**Do not use `erlang:statistics(garbage_collection)` for this.** It counts the
whole node. `bench/paths/allocwords.erl` exists because that counter showed no
change while the collections of one process fell 51x. That mistake cost an
afternoon of investigation in the wrong direction.

### Give the request runner a heap floor

A request runner keeps almost nothing on its own heap. The module is a cache
handle, the memories are `atomics` pages, and a restored image's contents are
reference-counted binaries. The collector sizes a heap from the data that is
still live. So it gives the runner the emulator's default of 233 words, and
then collects dozens of times during the request, while the guest allocates
hundreds of millions of words.

QuickJS, ten requests per floor, all settings in one emulator:

| floor, words | request, min | collections | time in collections |
| ---: | ---: | ---: | ---: |
| none | 56.0 ms | 98 | 35.0 ms |
| 50,000 | 48.1 ms | 71 | 29.6 ms |
| 100,000 | 45.8 ms | 67 | 25.9 ms |
| 130,000 | 22.4 ms | 49 | 3.0 ms |
| 200,000 | 21.1 ms | 34 | 2.9 ms |
| 400,000 | 21.3 ms | 25 | 3.0 ms |

The time drops suddenly at the knee, then stays flat. **A floor larger than
the knee starts to cost time again**, so a sweep must go past the knee and not
stop at the first improvement. CPython at 1,000,000, 2,000,000 and 4,000,000
words takes 124, 124 and 145 ms. The number of collections still falls (43,
then 29, then 19), but the time spent in them rises from 8.3 to 12.6 ms. When
a heap is much larger than its live data, each collection has more to scan.

**Find your own value.** The right value depends on the guest, not on this
runtime. The three guests measured here need values up to 5x apart:

| guest | no floor | its knee | time at the knee |
| --- | ---: | ---: | ---: |
| Lua | 30.0 ms | 200,000 words | 12.7 ms |
| QuickJS | 56.0 ms | 200,000 | 21.1 ms |
| CPython | 367.1 ms | 1,000,000 | 117.8 ms |

Sweep, take the knee, and stop. Two rules, learned from mistakes:

- **Include "no floor" in the sweep.** Without it, nothing in the run shows
  that the floors had any effect. One CPython sweep here came back flat for
  this reason and had to be thrown away.
- **Go past the knee.** Otherwise you cannot tell where the time stops
  falling, and you may pick a value that is already too large.

### Give a floor to any process that calls a busy guest

Added 2026-11-30. These numbers are wasm_storage's, not this repository's:
its redb guest (sha256 `4cac62e6...`) on erlang_wasm 0.14.0, full-quality
compiled tier, a 100,000-key database of 1 KiB values and a 16 MiB cache, on
the Mac mini, through `wasm_storage/benchmarks/wasm_redb_trace.erl` in `gc`
mode, which runs reads and commits in a process spawned with each heap
setting and counts its collections (`wasm_storage/benchmarks/results/`,
2026-11-29 and 2026-11-30).

| `min_heap_size` of the caller | random get | durable commit |
| --- | ---: | ---: |
| default, 233 words | 58.5 us | 2,182 to 2,344 us |
| 262,144 words | 46.0 us | 1,732 us |
| 1,048,576 words | 42.6 us | 1,740 us |

With the default, one durable commit ran 86 to 105 collections, a third of
them full sweeps. A larger `min_bin_vheap_size` changed nothing.

### Give the capture a floor as well

This is the same setting for the process that runs a snapshot capture. For a
guest that takes a long time to start, it helps more than anything else in
this guide. A CPython worker start, settings alternated, with `snapshot_dir`
unset so that every run really captures:

| capture floor | worker start |
| ---: | ---: |
| none | 91.3 to 94.8 s |
| 2,000,000 words | **17.4 s** |

The cause is the same as for the request floor: this process also keeps
little live data. The gain is larger because the work is longer. It applies
only when a capture happens. A worker that reads its image from `snapshot_dir`
does not capture, and neither does an adapter that declares no snapshot
capability.

No shipped adapter sets a capture floor by default. On 0.7.0, CPython with
2,000,000 words under the 16 M words of `wasm_python:limits/0` killed the
capture in three starts out of four. So set it only together with a larger
`max_heap_words`, as `docs/python.md` does.

### What the runtime already sizes for you

- `wasm:compile/1` sets its own heap floor at two words per input byte. That
  takes QuickJS from 244 ms to 55.

### When the start is slow, not the request

- `snapshot_dir` stores an initialized image on disk. It takes a CPython
  worker start from 104 s to 998 ms. See `docs/snapshots.md`.

Workers started with the same adapter and options share one image: one
capture, one image, one charge, whether they start one at a time or together.
So `max_snapshot_bytes` limits the number of different images on the node,
not the number of workers. "Run a pool from one image" in
`docs/worker.md` has the details. Four CPython workers with no
stored image started in 16 s on one capture, against 40 s when each captured
its own (`test/audit/PERF.md`, "One image for a pool").

### How it scales, and what it costs

Each runner that runs at the same time has its own floor. So the real question
is whether the floor still helps with many runners. It does, by the same
factor at every count. QuickJS, 25 requests per worker, on 14 cores about 70%
idle:

| workers | no floor | at 200,000 |
| ---: | ---: | ---: |
| 1 | 17.8 req/s | 44.4 |
| 2 | 34.3 | 89.8 |
| 4 | 65.1 | 159.7 |
| 8 | 107.6 | 255.2 |
| 14 | 126.1 | **300.4** |

CPython, 20 requests per worker, at a floor of 1,000,000 and about 60% idle:

| workers | no floor | at 1,000,000 |
| ---: | ---: | ---: |
| 1 | 2.4 req/s | 7.2 |
| 2 | 4.2 | 13.1 |
| 4 | 6.4 | 18.7 |
| 8 | 9.1 | 27.5 |
| 14 | 10.5 | **30.8** |

Peak process memory was measured at fourteen workers only: 204 MB without a
floor against 129 MB with one on QuickJS, and 556 MB against 398 MB on
CPython.

Two conclusions from both tables:

- **The floor gives the same speed-up at every worker count**: 2.4x on
  QuickJS and about 3x on CPython. It does not disappear under concurrency.
- **Throughput grows less than the worker count, with or without the floor**:
  7.1x without against 6.8x with on QuickJS, 4.4x against 4.3x on CPython. The
  floor raises the curve; it does not change its shape.

Do not read the top of these curves as a limit of the runtime. During these
runs only about 10 and 8 of the 14 cores were really free, and that is most of
why the curves flatten where they do. The comparison between floor and no
floor is still valid, because both settings ran on the same machine in the
same minute. An absolute scaling limit would not be.

**It uses less memory, not more.** You might expect the opposite, since every
runner reserves extra heap. Fourteen workers peak at 129 MB with the floor
against 204 MB without. This first comparison is even unfair to the floor, for
two reasons. The run with the floor finishes in 1164 ms against 2775, so it is
sampled fewer times. And it includes 34 MB of reserved heap that the other run
does not have. In a second run, with request counts chosen so both settings
take the same time (1156 ms against 1130), it is 122 MB against 195 to 210.
Without a floor, the garbage that piles up between collections is larger than
the heap a floor reserves.

To measure your own, use the `throughput` mode, and first read the warning in
`bench/paths/README.md`. Alternating runs protects a latency sweep from a busy
machine, but it cannot protect a scaling curve. A scaling curve needs a quiet
machine, and nothing can replace one.

### How much memory the floors hold

Read this before you size a node for many workers. A runner's floor exists
only while that runner runs a request, and a worker runs at most one request
at a time. Requests waiting in a queue hold nothing, and the runner's heap is
freed when the request ends. So the extra memory is at most the floor times
the number of **busy workers**. It does not grow with requests per second or
with the number of callers waiting.

Measured with ten workers, compiled tier except where noted, at 64 and 256
callers, floors on against off, two rounds:

| guest | throughput | extra `erlang:memory(total)`, mean |
| --- | ---: | ---: |
| Lua | +13 to 18% | 17 to 18 MB |
| QuickJS | +8 to 13% | 13 MB |
| CPython, 1,000,000 | +17 to 24% | 51 to 55 MB |
| CPython, 1,500,000 | +29 to 34% | 53 to 56 MB |
| Lua, interpreted | 2.1 to 2.2x | 14 to 16 MB |

The extra memory did not grow from 64 callers to 256. With the floors, the
share of CPU spent in garbage collection fell from about 9% to 1% on Lua, p99
latency fell, and allocator segment calls fell 2 to 4x.

To size a node, use Little's law: busy workers = requests per second x time
per request. The table below is calculated from the one above, not measured,
for 10,000 requests per second:

| guest | busy workers, off | on | held by the floors |
| --- | ---: | ---: | ---: |
| Lua | 96 | 83 | about 145 MB |
| QuickJS | 133 | 120 | about 155 MB |
| CPython, 1,500,000 | 346 | 265 | 1.4 to 1.5 GB |
| Lua, interpreted | 393 | 182 | about 280 MB |

The floors hold that memory. In exchange, the same rate needs 10 to 54% fewer
busy workers.

#### Why the operating system sees more than `erlang:memory`

Read this when, after you give runners a floor, the node's RSS (the memory the
operating system counts for it) is higher than `erlang:memory(total)`
explains. A floor of 200,000 words rounds up to a heap of 318,187 words, about
2.5 MB. That is above the single-block threshold of the process heap allocator
(`sbct`, 512 KB), so every runner heap with a floor gets a memory segment (a
carrier) of its own. When the runner exits, that carrier goes to the
emulator's segment cache, not back to the operating system. The cache keeps
up to 10 segments per allocator instance. Those pages count in RSS but not in
`erlang:memory`.

Ten workers, 64 callers, mean over two rounds:

| guest | floors off | floors on | floors on, `+MMmcs 0` |
| --- | ---: | ---: | ---: |
| Lua, RSS | 150 MB | 261 MB | 151 MB |
| QuickJS, RSS | 317 MB | 496 MB | 317 MB |

`+MMmcs 2` keeps a small cache. It removes most of Lua's difference (194 MB)
and part of QuickJS's (332 MB). Raising `+MHsbct` does not help: the heaps
then go into multiblock carriers, which are cached in the same way.

This flag works against the section "Keep freed memory segments" below. A
larger segment cache makes restores faster when many workers allocate at the
same time. A smaller one gives memory back sooner. The effect of `+MMmcs 0`
on throughput with floors is not measured yet: on this machine it changed by
less than the 30 to 60% that the rounds varied by. Choose it when RSS is your
limit, and measure your own pool.

For CPython, RSS is not a reliable measure here. On a machine short of memory,
the operating system compresses idle pages and removes them from RSS. Read
`footprint` (macOS) or the process's proportional set size instead. By
footprint, floors on with `+MMmcs 0` came to about 1,310 MB, against about
1,450 MB for floors off with the same flag. A heap that starts at its working
size does not leave old, outgrown heaps behind.

### Serve many callers from a pool

CPython reactor, 14 workers, 64 callers, compiled tier already warm, on a
14-core machine at a load average of 10 to 30:

| | requests a second | `file_server_2` queue, max / mean | reaper queue, max / mean |
| --- | ---: | ---: | ---: |
| 0.4.3 | 173 | 12 / 4.4 | 22 / 2.6 |
| 0.5.0 | 202 to 218 | 0 / 0 | 3 to 7 / under 0.1 |

The keeper and code-slot queues stay at 2 or below in both versions. In
alternating runs on the same machine, while other work loaded it, 0.4.3 gave
99 to 179 requests a second and 0.5.0 gave 167 to 211. The busier the disk,
the larger the difference, because a request no longer waits for the file
system calls of another request. `test/audit/PERF.md` has every run.

With those queues at 0 to 2, the remaining cost was CPU. At that time, a
restore wrote the image into memory one word at a time and allocated about
42 MB of pages, and then the guest ran. Today a restore shares the image and
copies only the pages a request writes (see "Every request shares the image"
below). On this machine, 10 of the 14 cores are performance cores, so 14
workers do not reach 14 times the rate of one request.

#### Restore the next instance ahead

The worker restores the next instance while it waits for a request. A request
that finds one ready does not wait for a restore. CPython, one request at a
time, a pause between requests, median of 60 in one emulator:

| phase | per request | `restore_ahead` |
| --- | ---: | ---: |
| deliver and restore | 14.8 ms | 0.04 ms |
| the guest's own call | 28.3 ms | 28.3 ms |
| whole request, first to last callback | 46.4 ms | 30.0 ms |

These figures were measured before images were shared. A CPython restore now
takes about 0.8 ms, so `restore_ahead` saves less than it did. A request still
pays for copying the pages it writes for the first time, during the call.

It needs idle time between a worker's requests. A pool that gives the next
request to the worker that just answered leaves it no idle time, so rotate
idle workers (first in, first out). At full load it adds no throughput: the
restore still runs, only earlier. Each idle worker holds one restored
instance.

#### Keep freed memory segments

New memory for a growing guest, and the arena (the instance's own memory)
that a restored memory copies its written pages into, are allocated new each
time. With many workers allocating at the same time, the operating system's
page mapping becomes a cost of its own. If the emulator keeps more freed
segments in its cache, that cost is halved:

```sh
erl +MMmcs 30 +MMamcbf 1000000 ...
```

| 43 chunks of 1 MiB, allocated and touched | alone | 14 at once |
| --- | ---: | ---: |
| default | 4.0 ms | 11.1 ms |
| `+MMmcs 30 +MMamcbf 1000000` | 2.4 ms | 5.2 ms |

On the pool above, the gain end to end was about 3%. That was measured when a
CPython restore still allocated all 43 chunks. A restore now allocates only
what the request writes, so expect less. The same cache also keeps freed
runner heaps, so with heap floors it raises RSS too: read "Why the operating
system sees more than `erlang:memory`" above before you raise it.

### Stop compiling the same Python on every request

The same agent request, a dispatch to a trivial `init`, compiled tier on, the
three workers alternating in one emulator, 40 requests each:

| path | the guest's call, median | minimum | whole request, median |
| --- | ---: | ---: | ---: |
| `handle()`, the 0.5.0 reactor | 59.1 ms | 46.8 ms | 88.4 ms |
| `handle()`, this reactor | 40.4 ms | 30.9 ms | 70.0 ms |
| `call()`, an `entry` | 2.1 ms | 1.8 ms | 19.9 ms |

The rest of a request, about 18 ms, is the restore and the kernel code around
it. `restore_ahead`, above, moves that out of the request. These runs were
taken while another job loaded the machine (load average 250 to 275), so
compare the differences, not the absolute times. `test/audit/PERF.md` has the
runs.

## Restore against the 0.8 releases (from docs/snapshots.md)

Moved word for word from `docs/snapshots.md` on 2026-11-17, when the guides
stopped carrying measurement history; only the headings changed, and links to
other pages became file names. The medians come from "Shared pages: the page
table against the mmap NIF" above.

Compared with the 0.8 releases, which copied the image into every restore
(medians from `test/audit/PERF.md`, "Shared pages"):

| guest | `wasm:restore/3`, 0.8 | now | first writes per request | instances under `page_limit` 4096, 0.8 | now |
| --- | ---: | ---: | ---: | ---: | ---: |
| CPython | 12.0 ms | 0.79 ms | 256 pages, 1.3 ms | 6 | 124 |
| QuickJS | 0.42 ms | 0.12 ms | 41 pages, 0.21 ms | 682 | 1024 |
| Lua | 0.17 ms | 0.06 ms | 12 pages, 0.06 ms | 1365 | 2048 |

The cost moves to memory access. Compiled code finds each page through a
lookup, so the guest time of a compiled request is 12% to 49% higher than
before. The whole request becomes between 8% faster and 19% slower, depending
on how much of it was the restore. A CPython worker with an `entry`, where the
restore was most of the request, went from 5.4 ms to 3.0 ms.

## A reactor request before shared restore (from docs/compiled-tier.md)

Moved word for word from `docs/compiled-tier.md` on 2026-11-17, when the guides
stopped carrying measurement history; only the headings changed, and links to
other pages became file names. These tables predate shared restore: a CPython
restore then took 12.0 ms, against 0.79 ms now.

A whole request, interpreted against compiled, with the heap floor on in both
cases. Medians of twelve paired runs:

| guest | interpreted | compiled |
| --- | ---: | ---: |
| Lua | 11.4 ms | **4.4 ms** |
| QuickJS | 20.4 ms | **6.9 ms** |
| CPython | 93.1 ms | **37.6 ms** |

With fourteen workers, requests per second rise by about three quarters.

**The rest of a request is not the guest's code.** The same requests, split
into steps, compiled:

| guest | accept the request | deliver and restore | run the guest | reply |
| --- | ---: | ---: | ---: | ---: |
| Lua | 1.18 ms | 0.26 ms | 2.35 ms | 0.03 ms |
| QuickJS | 1.42 ms | 0.56 ms | 4.38 ms | 0.06 ms |
| CPython | 1.99 ms | **13.5 ms** | 20.7 ms | 0.86 ms |

Compiling only speeds up "run the guest", by about 4 times for all three. The
difference between guests is the restore, which depends on the size of the
snapshot, and accepting the request, which costs 1.2 to 2.0 ms whatever the
guest. These steps were measured when a restore still copied the snapshot;
a restore now shares it instead, and a CPython restore takes 0.79 ms instead
of 12.0. `docs/snapshots.md` has the numbers.

## What adding the collector cost (from docs/gc.md)

Moved word for word from `docs/gc.md` on 2026-11-17, when the guides stopped
carrying measurement history; only the headings changed, and links to other
pages became file names. The source gave no date or commit. `docs/gc.md`, "What
the design costs", keeps the conclusion.

What the design above costs, measured with one benchmark per VM:

| path | before | after |
| --- | ---: | ---: |
| call round trip, no objects | 0.478 us | 0.433 us |
| instantiate, no GC types | 1.669 us | 1.587 us |
| **instantiate, GC types** | **2.672 us** | **5.053 us** |
| `struct.get` net of the call | 34.0 ns | 51.5 ns |
| `struct.new` | 164 ns | 215 ns |

Measurement, not reasoning, found two microseconds. Keeping the instance
registry in the engine's shared, named, write-concurrent table cost 2.2 us of
a 6.0 us instantiation; it is now a row in the heap's own objects table.
Registering the whole `#inst{}` cost another 1.9 us, because ETS copies on
insert; now only the four fields that a root scan reads are registered.

## Checking every lift, at no cost to preparation (2026-11-18)

**The question.** Lift validation read only a component's first type section,
and checked 9 of the 112 lifts in `test/fixtures/component/`. Checking all of
them means reading each lifted core's export types. Does it make
`wasm_component:prepare/1` slower? The gate, fixed before measuring: no
slower than 1.10x `main` on echo, asynclifts, ifaceexports and realupper.

**The first attempt failed it.** Reading each core's types through
`wasm_decode:module_unchecked/1` decodes the code section too. On realupper,
whose lifts `main` never checked, that cost 2.2 to 2.6 ms a prepare against
`main`'s 0.18 ms: 13 times slower. Two changes brought it back:

- `wasm_decode:interface_unchecked/1` decodes only the type, import, function
  and export sections, and skips the rest by size;
- `prepare/1` builds the type space once and passes it to the lift check, to
  `resource_info/3` and to `resource_dtors/1`, which had each built their own.

**The result.** Minimum of five batches of 200 cold prepares, per fixture,
five rounds alternating `main` at `7a11f21` and the branch's lift check. The
load average was between 79 and 83 (this box is shared), far above the
protocol's 8, so these are an upper bound on the noise, not a clean
measurement:

| fixture | main µs | branch µs | ratio |
| --- | ---: | ---: | ---: |
| echo | 465.97 | 17.27 | 0.04 |
| asynclifts | 22.62 | 22.03 | 0.97 |
| ifaceexports | 79.47 | 73.69 | 0.93 |
| realupper | 171.44 | 180.90 | 1.06 |

The gate passes. echo is 27 times faster: `main` decoded its 15 KB core in
full, for the one lift it did check, on every prepare.

**Raw.** `test/audit/raw/lift-validation/`: `bench.erl`, `gate.sh` and
`gate.log`.

## Preparing a component with one graph parse (2026-11-18)

**The question.** `wasm_component:prepare/1` parsed the component's graph six
times for echo and asynclifts and seven for ifaceexports and realupper:
`derive/2` once, and each of the readers it calls once more (counted with
`call_count` tracing). Parsing was 62% of realupper's prepare. Does parsing
once and handing the result to every reader pay, and does it leave
instantiating a prepared component alone?

**The gate, fixed before measuring.** Cold `prepare/1`: realupper at most
0.6x `main`, ifaceexports at most 0.75x, asynclifts at most 0.85x, echo at
most 1.03x. Instantiating a prepared component (with one call for echo): at
most 1.03x on each.

**The result.** `main` at `cae72d1` against the branch, five rounds in
alternating order, minimum of five batches each, run twice; `main` against
itself first. The load average was 30 to 33 (this box is shared), well above
the protocol's 8.

| fixture | prepare, run 1 | prepare, run 2 | instantiate, run 1 | instantiate, run 2 | null, instantiate |
| --- | ---: | ---: | ---: | ---: | ---: |
| echo | 0.66 | 0.64 | 1.05 | 1.01 | 1.01 |
| asynclifts | 0.65 | 0.65 | 0.98 | 1.05 | 1.09 |
| ifaceexports | 0.72 | 0.72 | 0.95 | 0.97 | 1.04 |
| realupper | 0.49 | 0.48 | 0.98 | 1.00 | 1.01 |

Preparation passes on every fixture in both runs: realupper's prepare went
from 168 µs to 82 µs.

Instantiation passes on two fixtures in both runs and fails 1.03x on one
fixture in each run, a different one each time: echo at 1.05 in the first,
asynclifts at 1.05 in the second. The null run, `main` against `main`,
measured 1.09 and 1.04 on the same path. The branch does not touch it: a
prepared component carries the same derived data as before, computed from
one parse instead of seven. Per-round ratios for asynclifts ran from 0.84 to
1.40. This setup cannot resolve 3% on instantiation at this load; the gate
is reported as it stands, not redefined.

**Raw.** `test/audit/raw/prepare-once/`: `bench.erl`, `gate.sh`, `gate.log`,
`gate2.log` and `null.log`.


## Parsing a large text module in linear time, and two queues (2026-11-19)

**The question.** `wasm_wat:module/1` took 25 ms for 1,250 small functions
and 5.1 s for 10,000: each doubling cost five to eight times as much.
Profiling with `tprof` put 87% of the time in the lexer, which handed the
rest of the source back as a new binary at the end of every word, copying it
once per token. The hex escapes in a string did the same. With the lexer
fixed, the build was still quadratic (1.2 s at 10,000, 23.7 s at 40,000)
because each definition was appended to its list and its index found by
recounting them. Do the two fixes make the parse linear, and does an
ordinary module parse no slower? Separately, the keeper's queue of waiting
growers and the cleanup manager's overflow were lists appended at their end.
Does a `queue` leave the usual case of one waiter alone?

**The gate, fixed before measuring.** A generated module of 10,000 small
exported functions parses in at most 0.5x `main`. Every `(module ...)` form
of the 255 `.wast` files the corpus case reads parses with
`wasm_wat:module_form/1` in at most 1.03x. One waiter is no slower than
1.03x: two processes growing one shared memory together, and
`max_cleanup_jobs + 1` cleanup jobs whose action returns at once. A
thousand waiters are measured, not gated, and a throughput claim needs a
result beyond the null run.

**The result.** `main` at `639df01` against the branch, five pairs of
launches in alternating order, the minimum of each launch's rounds, the
median of the five paired ratios. `main` against itself first, then the gate
twice. The load average was 38 to 71 (this box is shared), far above the
protocol's 8.

| workload | gate | null | run 1 | run 2 |
| --- | ---: | ---: | ---: | ---: |
| 10,000 functions | 0.5 | 0.99 | 0.054 | 0.056 |
| corpus | 1.03 | 1.05 | 0.97 | 0.95 |
| keeper, one waiter | 1.03 | 1.00 | 0.99 | 0.96 |
| manager, one waiter | 1.03 | 1.07 | 1.11 | 1.01 |
| keeper, 1,000 waiters | none | 1.11 | 0.91 | 0.95 |
| manager, 1,000 waiters | none | 0.95 | 1.03 | 1.02 |

The 10,000-function module went from 1.2 s to 65 ms. Doubling the functions
now doubles the time: 42 ms, 121 ms, 262 ms and 560 ms for 5,000 to 40,000.
The corpus passes in both runs.

One waiter passes for the keeper in both runs. The manager fails in the
first run at 1.11 and passes in the second at 1.01; its null run was 1.07,
with pairs from 0.95 to 1.45. One waiter adds one `queue:in/2` and one
`queue:out/1` to a path that starts a steward process, so the change is far
below what this setup resolves at this load. The gate is reported as it
stands, not redefined.

A thousand waiters show nothing beyond the null run for either queue, so no
throughput is claimed. What the queues remove is the cost of each arrival
growing with the length of the line.

**Raw.** `test/audit/raw/linear-builders/`: `bench.erl`, `gate.sh`,
`ratios.escript`, `null.log`, `gate.log` and `gate2.log`.

## Documented OTP APIs: what was replaced, and what is kept (2026-11-19)

**The question.** Three undocumented OTP calls were in the application:
`erts_debug:size_shared/1` charging a cached module against the cache's
budget, `erts_debug:flat_size/1` weighing functions to balance compile
shards, and eight `prim_file` calls in `wasi_path`, `wasi_fs` and
`wasm_worker_fs`. Can each be replaced by a documented call without losing
what it was there for?

**The cache: kept.** A cached module is the `{Module, Prep}` entry stored in
`persistent_term`, measured on three fixtures:

| fixture | `size_shared/1` | `external_size/1` | `flat_size/1` | real growth of `persistent_term` |
| --- | ---: | ---: | ---: | ---: |
| qjs | 37.6 MB | 33.2 MB | 110.8 MB | 37.7 MB |
| python | 190.4 MB | 164.7 MB | 557.0 MB | 190.5 MB |
| lua | 7.3 MB | 6.3 MB | 21.6 MB | 7.3 MB |

`persistent_term` keeps a term's sharing, so `size_shared/1` is the real
cost to within 0.3%. The documented `erlang:external_size/1` is 12 to 14%
low, which would let the budget under-count. The real growth of
`persistent_term` is documented too, but measured around a put it takes in
whatever else the node puts or erases in that time, and a CPython put takes
about half a second.

**Compile sharding: replaced.** The gate, fixed before measuring: the units
must be the same as today's. A split happens only under a forced
`compile_shards` or above 4,096 functions in a unit, so `split/2` was
patched in a scratch build to bin each unit both ways. The hot sets came from
one QuickJS and one CPython worker with `compile_shards` 2 and 4.

- With `erlang:external_size/1` the units differ in all four cases. The
  heaviest unit, in today's words, is 0.15 to 1.2% heavier.
- With a word count of the IR's tuples, lists, floats and integers, every
  function's weight is the same as `flat_size/1`'s. So are all four splits.
- The count takes 4 to 7 ms per unit against 1 to 2 ms, inside a compile
  that takes seconds.

CPython's whole module is not in the comparison because it is never split:
it defines 10,586 functions, and a compile over 8,192 is refused before
anything is lowered (`compiled-tier-internals.md`, "The compile limits").

**`prim_file`: kept.** None of the eight calls has a `raw` option in `file`,
so each would go through `file_server_2`, one process for the node. The
variant with `file` against `main`: `bench/paths/reqbench.erl` with the
CPython reactor, 14 workers, 64 callers, 10 s. Five pairs of launches in
alternating order, `main` against itself first. The load average was 33 to
187, far above the protocol's 8.

| run | median ratio, requests a second | range over five pairs | `file_server_2` queue at 64 callers |
| --- | ---: | --- | --- |
| null | 1.00 | 0.65 to 1.16 | max 0 |
| `file` against `main` | 0.99 | 0.79 to 1.17 | max 14 to 16, mean about 2, against 0 |

The rule fixed beforehand was: move to `file` within 1.10x. At this load the
null run alone spreads further than that, so throughput cannot decide it.
The queue can. The serialisation point that the record "Requests on a pool"
removed comes back with `file`. `prim_file` stays.

Both exceptions are listed, with their reasons, in `wasm_architecture_SUITE`
(`only_documented_otp_calls_are_made`), which fails on any other call into
`erts_debug`, `erts_internal` or a `prim_*` module.

**Raw.** `test/audit/raw/otp-apis/`: `splitprobe.erl` and `split-probe.patch`
(the scratch build), `split-external.log`, `split-words.log`, `reqgate.sh`,
`req-null.log` and `req-gate.log`.

## A host call from a thread: a key, not the instance (2026-11-19)

**The claim.** A host call made by an explicit thread
(`wasm_async:owner_side/1`) no longer sends the call's context, or the host
function, to the owner process. The owner keeps the function under a key and
rebuilds the context from its own copy of the instance.

**Why.** An explicit thread is a process. Its call's context holds the
`#inst{}` record and the instance state, and a lowered host function captures
the guest instance too, so sending either copied all of it, for every call.

**Measured.** The guest is the BEAM itself: Kettlecorn 0.1.0's `beam.wasm`
(5.6 MB, OTP 29.1.2, WASI 0.3, wasi-libc's cooperative threads), booting and
evaluating one expression. One launch each, instrumented in the thread, load
average 20 to 50. This is not the paired protocol: the effect is three orders
of magnitude, and there is no earlier build that boots this guest to pair
with.

| what | before | after |
| --- | ---: | ---: |
| size of the context sent, `erts_debug:flat_size/1` | 31,579,835 words (about 250 MB) | not sent |
| one call, thread to owner and back, mean of the first 200 | 0.37 to 0.39 s | not measured alone |
| host calls answered a second, sampled during boot | about 64 | about 300 |
| the boot and one expression | did not finish in 9.5 minutes | 89 to 108 s |

The same boot on wasmtime 50.0.1, compiled code cached, takes 0.11 s and
about 690 million units of fuel. After the change a sample of the scheduler
thread is about 90% in the interpreter and about 10% waiting for the owner.

**Not measured.** QuickJS and the request benchmarks: nothing they run makes
an explicit thread, and the change is on that path only. `wasm_exec` is not
touched.

**Raw.** Not kept: the probes were scratch files.

## Where the compiler's time goes on QuickJS's hot set (2026-11-21)

**The question.** Compiling QuickJS's hot set is the compiled tier's largest
cold cost, and `beam_ssa_opt` is most of it. Before changing the generator to
make it cheaper, find what inside the compile takes the time: which passes,
which sub-passes, and which generated functions.

**Arm.** `bench/paths/ssaprofile.erl`. `capture` runs the `realbench qjs on`
script and saves the first `compile:forms/2` input of the background compiler:
223 compiled functions, 255 definitions, 5,464,955 Core nodes, the same unit an
outside review of ab4e636 measured. Every later step compiles that saved term
with the tier's `full` options. One launch per step, `+S 10:10`, on a box at
load average 11 to 18, above the protocol's 8. These are shares inside one
compile and per-function ratios, not a comparison between builds, so no pairs
are needed; the absolute seconds are inflated by the load.

**By pass** (`passes`: the documented `time` option, which also times the
sub-passes through `compile:run_sub_passes/2`). The whole unit took 184 s.

| pass | s | share |
| --- | ---: | ---: |
| `beam_ssa_opt` | 104.6 | 57% |
| `beam_ssa_pre_codegen` | 13.0 | 7% |
| `core_lint_module` | 9.8 | 5% |
| `core_to_ssa` | 9.0 | 5% |
| `beam_validator_strong` | 8.8 | 5% |
| `beam_validator_weak` | 8.5 | 5% |
| `beam_ssa_codegen` | 7.3 | 4% |
| `beam_ssa_bool` | 4.7 | 3% |
| everything else | 18.3 | 10% |

`core_lint_module` and `sys_core_prepare` always run for `from_core`, and the
two validators always run (OTP `compile.erl`, `core_passes/1`): no option
removes them, only less code makes them cheaper.

**Inside `beam_ssa_opt`.**

| sub-pass | s | share of the pass |
| --- | ---: | ---: |
| `ssa_opt_alias` | 27.6 | 26% |
| `ssa_opt_type_start` | 21.6 | 21% |
| `ssa_opt_type_continue` | 10.7 | 10% |
| `ssa_opt_dead` | 9.7 | 9% |
| `ssa_opt_sink` | 8.4 | 8% |
| `ssa_opt_live` | 8.1 | 8% |
| the other 36 | 18.5 | 18% |

`tprof` `call_time` over the SSA modules (`tprof`) spreads the time thinly:
the costliest compiler function, `beam_ssa:rpo_1/4`, is 4.4% of it, and the
top ten are 23%. There is no single hot spot inside OTP to avoid.

**By generated function** (`perfun`: each function compiled alone, exported,
with every other function of the unit a stub that answers a value of unknown
type). The 255 compiles sum to **171 s**, against 184 s for the unit: the cost
is local to each function, not an interaction between them. The sub-pass split
summed over those compiles (`subpass`) matches the unit's: `ssa_opt_type_start`
26.6 s, `ssa_opt_alias` 23.5 s.

| generated | wasm function | Core nodes | compile s | share |
| --- | --- | ---: | ---: | ---: |
| `wasm_f_30` | 158, Rust `Runtime::run_with_context` | 694,096 | 28.6 | 16.8% |
| `wasm_f_0` | 45, `JS_CallInternal` | 732,590 | 28.4 | 16.6% |
| `wasm_f_1` | 46, `js_parse_statement_or_decl` | 455,722 | 15.2 | 8.9% |
| `wasm_f_2` | 47, `js_create_function` | 490,211 | 14.9 | 8.7% |
| `wasm_f_3` | 48, `js_parse_postfix_expr` | 221,983 | 7.0 | 4.1% |
| `invoke/6` | the unit's entry dispatcher | 11,405 | 4.4 | 2.5% |

The top two functions are a third of the compile, the top four half, the top
twenty three quarters. Over the 114 functions above 5,000 Core nodes, compile
time grows as size^0.95: about linear, at 27 to 41 us per Core node. The
dispatcher is the exception, at 382 us per node.

**What it means.**

- The compile is a few very large functions, each costing about what its size
  says. A cut in cold compile time has to make those functions smaller or not
  compile them; trimming one construct the generator emits everywhere is worth
  its share of Core nodes and no more (the `br_table` arms were 2.85%, recorded
  in `ATTEMPTS.md` as dropped).
- Three of the top five are QuickJS's parser and function setup, 37.1 s and
  21.7% of the compile. They run while a script is parsed, not while it runs.
  They are in the unit because the tier compiles every function that ran
  (`wasm_jit:unit/2`, `ran/1`). Choosing the set by how hot a function is,
  rather than by whether it ran, is the first change to measure next. A
  scratch run on CPython in September 2026, never committed and so a lead
  rather than a result, ranked functions by call entries plus loop back-edges
  and kept most of the benefit for a small part of the compile. The gates must
  cover warm `_start` as well as compile time, because a function left out
  costs a tier crossing on every call into it.
- The dispatcher's cost per node is ten times the rest. At 2.5% it is a small
  item, worth a look once the hot-set question is settled.

**Two instrument errors, caught before these numbers.** A first `perfun` used
stubs that cannot return, which lets the type pass delete everything after
each call; and with every caller stubbed, an unexported function is unused and
the compiler removed it before any SSA pass ran, so code generation summed to
0.011 s. Both were visible in the output and are fixed in the arm: stubs
answer `erlang:get/1`, the function under test is exported, and `perfun`
asserts it is in the compiled module.

**Raw.** `test/audit/raw/ssaprofile/`: `passes.txt`, `tprof.txt`,
`perfun.txt`, `perfun.terms`, `subpass-alone.txt`, `shape.txt` (7,702 BEAM
functions after lifting, median arity 30, 12.7 MB of code). The capture itself
is 87 MB and is not kept; `capture` rebuilds it.

## Leaving hand-picked functions out of QuickJS's compiled set (2026-11-23)

**The question.** The profile above found that half of QuickJS's cold compile
is four very large functions, and that today the tier compiles every function
that ran. Does leaving some of them interpreted save compile time without
costing warm `_start` time?

**What was compared.** Three sets, each on the same scratch build of b09fe23
whose only change is a filter in `wasm_jit:unit/2` that drops a fixed list of
function indices (`scratch-filter.patch`). The list is fixed before a run, so
nothing counts anything in a timed run, and with an empty list the build
compiles the same 223 functions as `main`.

- **Base**: the 223 functions that ran.
- **S1**: without 46 `js_parse_statement_or_decl`, 47 `js_create_function` and
  48 `js_parse_postfix_expr`, the parser and setup code: 21.7% of the isolated
  compiles above.
- **S2**: without 158, the Rust `Runtime::run_with_context` wrapper: 16.8%.

An interpreted trace of the same script gives their work: 158 has 1 call and
105 loop back-edges, 47 1 and 147, 46 5 and 3, 48 15 and 1, and
`JS_CallInternal` 3 calls and 540,016 back-edges.

**Per run**, each in a fresh VM: cold is the wall time from the end of the
first `_start` (where the tier asks for the compile) until `wasm_jit:await/2`
returns on a second instance; warm is the median of three timed `_start` runs,
each in a fresh process, which parse the script again every time. Every run
checked that the guest printed `864318946` and that 223, 220 or 222 functions
compiled, with none failed.

**Gates, written before the first run.** Cold at or below 0.85 (S1) and 0.90
(S2); warm `_start` at or below 1.03; both orderings; six pairs per ordering;
a null set (base against base) first, passing between 0.95 and 1.05; a run
counts only if load was below 8 when it started and when it ended.

**Load.** The first set of 72 runs checked load only before each pair, and 43
runs started or ended at 8 or above, leaving 13 valid pairs of 36. The 23
invalid pairs were rerun, both sides in their original order, with load
checked before and after every run; one null pair took seven attempts. The
result below is the 13 kept pairs and the 23 replacements: six load-valid
pairs per ordering for every arm.

The readings each run recorded, and that decided whether it counted, are the
**5-minute** load average (`selbench.erl` takes the second value `sysctl -n
vm.loadavg` prints). The drivers waited on the 1-minute average before
starting a run. A run that counted therefore had the 5-minute average below 8
at both ends; this paragraph was added after the record merged, when the
second harness to copy that reading showed which value it was.

| | cold, median paired ratio (F / R) | warm, median paired ratio (F / R) | verdict |
| --- | ---: | ---: | --- |
| null | 0.989 / 0.997 | 0.996 / 0.984 | passes |
| S1 | 0.771 / 0.767 | 1.072 / 1.059 | rejected |
| S2 | 0.827 / 0.842 | 1.020 / 1.011 | passes |

Per pair, S1's warm ratios were 1.033 to 1.102, all twelve above the limit;
S2's were 0.983 to 1.050. The base compiled in about 114 s and its warm
`_start` took about 225 ms.

**What it means.**

- **S1 is rejected as a group.** Leaving the parser and setup code out cuts the
  compile by 23% and costs 6 to 7% on every warm `_start`, because every run
  parses the script again and the parser then runs interpreted. This does not
  show that 47 or 48 alone is expensive to leave out.
- **S2 passes, on this workload.** Leaving the wrapper out cuts the compile by
  16 to 17% for a 1.1 to 2.0% warm slowdown, inside the 3% budget. It is a
  measured example, not a rule: nothing excludes it, and a selector has to
  find functions like it.
- **Calls and back-edges cannot tell the two apart.** The wrapper (1 call, 105
  back-edges) was cheap to leave out; 47 (1 call, 147) and 48 (15 calls, 1)
  were in the group that was not. And the wrapper runs on every request, so a
  function that recurs can still be worth leaving out. A selection rule needs
  a measure of the work a function does in its own body while interpreted,
  set against what it costs to compile.
- **Crossings.** Calls from compiled code into interpreted guest functions
  (`wasm_exec:call_out/7`, one untimed run per arm): none for the base, 19 a
  `_start` for S1, 1 for S2. The timed runs also count 287 (S1) and 724 (S2)
  reentries a `_start` from the interpreter back into compiled code, against
  none for the base. The timings price each reduced set; they do not split its
  cost into interpreted work and crossings.

**Raw.** `test/audit/raw/selection/`: `selbench.erl` (one run), `runsel.sh`
(the first set), `rerun.sh` and `rerun-one.sh` (the replacements),
`selgate.erl` (the gates), `time.terms`, `rerun.terms`, `discarded.terms`,
`cross.terms`, `gates-final.txt`, `scratch-filter.patch` and `BASE_SHA`.
`rerun-attempt1-aborted.log` is a first rerun that was stopped after four
discarded attempts at the first pair.

## Validating scalar instructions without the vector table (2026-11-23)

**Corrected the same day: the time saving below holds only when the validator
is called directly.** Through `wasm:compile/1`, which sets a heap floor
before decoding, validation is 3 to 4% faster on QuickJS and up to 3% on
CPython, which misses this change's 0.95 gate; the allocation saving stands.
See "One-byte immediates in the decoder loop, timed through `wasm:compile/1`".

**The claim, as first recorded.** Validating a binary module takes 18% less
time on QuickJS and 28% less on CPython, and allocates 9% and 6% fewer words,
with decoding unchanged.

**Why.** Every scalar binary operator, comparison and float unary operator
reached `numeric/1`'s last clause, missed the 219 clauses of
`wasm_validate_simd:type_of/1`, and then had its name turned into a character
list and compared as strings. On QuickJS that happened 86,870 times, on
CPython 242,852. Each of those 90 instructions now has its own clause with its
types written out, ahead of the vector table.

**Arm.** `bench/paths/compilephases.erl`. `time` decodes then validates the
guest in a fresh process per round and keeps the minimum of five rounds per
launch; `alloc` counts the words each whole phase allocates with `tprof`'s
`call_memory`, tracing only a wrapper that calls the phase in a position that
is not a tail call. Tracing `wasm_validate:module/1` itself charges nothing,
because it tail-calls its worker. Base b469b4f, change 7ce6d1b (the same
source as this commit before rebasing), each built from `git archive` in a
scratch directory.

**Gates, written before measuring.** Validation time at or below 0.95 on both
guests; decode time at or below 1.03; words allocated by validation at or
below 0.95. The median of the paired ratios per ordering, six pairs per
ordering, both orderings, a null set first passing between 0.95 and 1.05, no
bimodal side; a pair counts only if the 5-minute load average was below 8 at
the start and end of both its runs.

| guest | validation (F / R) | decode (F / R) | null, decode and validation (F; R) |
| --- | ---: | ---: | --- |
| QuickJS | 0.814 / 0.818 | 0.998 / 1.002 | 0.998, 0.982; 0.979, 1.012 |
| CPython | 0.722 / 0.718 | 0.998 / 0.986 | 0.994, 0.999; 0.999, 1.011 |

Base validation took about 121 ms (QuickJS) and 872 ms (CPython).

| words allocated by validation | base | change | ratio |
| --- | ---: | ---: | ---: |
| QuickJS | 20,114,906 | 18,263,624 | 0.908 |
| CPython | 84,250,793 | 79,139,459 | 0.939 |

The counts were the same in each of three runs per side. Decoding allocated
23,166,093 and 110,114,383 words on both sides.

**The first timing set did not count.** The arm records the 5-minute load
average and the driver waited on the 1-minute one; QuickJS runs are about two
seconds, so the driver launched as soon as the 1-minute average fell under 8
while the 5-minute one was still near 25, and every QuickJS pair was
discarded. CPython's pairs from that set are kept, all but one, which was
rerun. The driver now waits on the 5-minute average.

**Tests.** `wasm_validate_scalar_SUITE` builds three modules from bytes for
every opcode from 0x45 to 0xC4 (right types, a wrong operand, a wrong result)
and checks that a scalar instruction never consults the vector table. The
second case failed on main with three calls; a planted wrong signature for
`i32.add` made both fail.

**Raw.** `test/audit/raw/validator-scalar/`: `time-first.terms`,
`time-rerun.terms`, `discarded-first.terms`, `alloc.terms`, `gates.txt`,
`pa-run.sh`, `pa-rerun.sh`, `pagate.erl`, `before-fix.log`,
`planted-i32-add.log` and `BUILDS`.

## One-byte immediates in the decoder loop, timed through `wasm:compile/1` (2026-11-23)

**The claim.** `wasm:compile/1` takes 12% less time on QuickJS and 18% less on
CPython. Decoding takes 29 to 31% less time on QuickJS and 38 to 40% less on
CPython, and allocates 40 to 47% fewer words. Validation is no slower and the
peak heap is unchanged.

**Why.** Most immediates in a real binary are one byte, but each one still
cost a call to `wasm_leb128`, a `{Value, Rest}` tuple and, for an index, a call
through a function value. Counted while decoding (`step0-counts.terms`), seven
instructions each carried more than 5% of the one-byte reads on QuickJS or
CPython: `local.get` (36% on both), `i32.const` (16% and 10%), the memory
arguments of `i32.load` (8% and 22%) and `i32.store` (4% and 11%),
`local.tee`, `local.set` and `br_if`. The loop `wasm_decode_code:instrs/2` now
matches those seven with a one-byte immediate in its own clauses and pushes
the instruction directly. `i32.const` keeps its sign: bit 6 of the byte, as in
`wasm_leb128:s32/1`.

**The first version failed.** It put the same matches in the clauses of
`instr/2`, the per-opcode function. Decoding then allocated more, not less:
1.485 of the baseline on QuickJS and 1.376 on CPython, against a gate of
0.95. Split by function with `tprof`, `instr/2` went from about 6 words a call
to about 38, on every call and not only the seven fast ones; that cost twice
what the calls to `wasm_leb128` had. The raw output of that version was not
kept. In the loop's own match, decoding allocates 0.595 (QuickJS) and 0.529
(CPython) of the baseline; the same in each of three runs per side
(`direct-path/alloc.terms`).

**The first timing failed too, and the harness was wrong.** Timed by calling
the decoder and validator directly, decoding was 0.760 / 0.745 (QuickJS) and
0.664 / 0.668 (CPython), but validation on QuickJS was 1.691 / 1.657 against a
limit of 1.03. Validated in a fresh process, the module costs the same on both
sides (`valdiag.erl`); after a direct decode in the same process the old
decoder's garbage had left a large heap that made validation 38% faster, and
the new one does not. That path is not the one users take: `wasm:compile/1`
sets a heap floor of two words per input byte before decoding anything over
16 KiB, collects, and keeps it through validation (`with_room/2` in
`src/wasm.erl`). The whole-compile figures first drawn from that run were also
wrong, because they added decode and validation minima from different rounds.
The direct-path gate failure stands as recorded (`direct-path/gates.txt`).

**Arm, corrected.** `bench/paths/compilephases.erl` `time` now makes one
complete `wasm:compile/1` call per round in a fresh process, with the decode
and validation times taken from call and return timestamps inside that same
call, and keeps the round with the lowest total with its own phases. `peak`
records the largest heap, young plus old, the compiling process holds at any
collection during the call. Base 670ecb3, change this branch, each built from
`git archive` in a scratch directory.

**Gates, written before this measurement, thresholds unchanged.** Decode at or
below 0.95, validation at or below 1.03, peak heap at or below 1.03; the median
of the paired ratios per ordering; six pairs per ordering; a null set first
between 0.95 and 1.05; no bimodal side; the 5-minute load average below 8 at
both ends of every run.

| guest | total (F / R) | decode (F / R) | validation (F / R) | peak heap |
| --- | ---: | ---: | ---: | ---: |
| QuickJS | 0.877 / 0.883 | 0.694 / 0.714 | 0.921 / 0.942 | 1.000 |
| CPython | 0.821 / 0.813 | 0.617 / 0.600 | 0.925 / 0.953 | 1.000 |

The QuickJS null passed (total 1.005 / 0.977). The first CPython set's null
did not: its decode ratio in the reverse ordering was 1.096, outside the band,
so that set was discarded and run again (`public-path/time.terms` holds it);
the rerun's null passed (total 1.020 / 1.005) and its pairs are the CPython
row above. A baseline compile took about 170 ms (QuickJS) and 1.09 s
(CPython). Peak heaps were 10,487,663 and 134,652,998 words on both sides in
every run: the heap floor sets them.

**The scalar validator clauses, checked again on this path.** The section
"Validating scalar instructions without the vector table" measured the
validator called directly. Through `wasm:compile/1`, base b469b4f against
670ecb3, with that change's own gates:

| guest | validation (F / R), gate 0.95 | decode (F / R) | total (F / R) |
| --- | ---: | ---: | ---: |
| QuickJS | 0.962 / 0.972 | 1.014 / 1.020 | 0.979 / 0.997 |
| CPython | 0.968 / 0.995 | 0.997 / 0.987 | 0.999 / 1.014 |

Both nulls passed. On the public path that change saves 3 to 4% of validation
on QuickJS and up to 3% on CPython, which misses its 0.95 gate. Its saving
in allocated words stands; most of the time it saved when called directly was
collection that the heap floor already avoids.

**Tests.** `wasm_decode_immediates_SUITE` decodes each fast instruction with
the values at the edges of one byte, a two-byte value, a needlessly long
encoding and a truncated one, and compares each with what `wasm_leb128` gives
for the same bytes. It passes against `main`'s decoder as well, as it must; a
planted unsigned clause for `i32.const`, which reads 0x40 as 64, makes it
fail (`planted-unsigned-i32-const.log`).

**Raw.** `test/audit/raw/decoder-onebyte/`: `step0-counts.terms` and
`decprobe.erl` (the opcode counts), `decalloc.erl` and `decalloc-loop.txt`
(allocation by function), `valdiag.erl`, `direct-path/` (the failed direct
timing and the allocation counts), `public-path/` (the drivers, the gate
script, both CPython sets, the QuickJS set and the peak runs), `BUILDS`.
The re-check of the validator clauses is in
`test/audit/raw/validator-scalar/public-path/`.

## A 64 KiB translation-cache entry for memory with no image (2026-11-24)

**The claim.** A warm compiled QuickJS `_start` takes about 20% less time and
allocates 27% fewer words. Cold compile time, restored-memory requests and
the size of the generated code are unchanged within the gates.

**Why.** Compiled code reaches memory 0 through a cache of two entries, and
an entry covered 4 KiB. Only a memory restored from an image needs that: its
untouched pages are separate 4 KiB slots. Any other memory is growth chunks of
at least 64 KiB, so two 4 KiB pages of one chunk pushed each other out of the
first entry and every switch between them went through the miss function. Now
each function that touches memory 0 picks the block size once on entry, 64 KiB
when the memory has no image and 4 KiB when it has one. An entry keeps the
difference between a word's array index and its number from the start of
memory, which is the same for every word of a block, so a hit needs no mask,
and the miss functions take the block's shift as one more argument.

**Step 0, a scratch spike** (the shift changed to 16 in place, unrestored
QuickJS only, with a counter on the second entry's hit; `step0/`):

| warm QuickJS `_start` | 4 KiB entries | 64 KiB entries |
| --- | ---: | ---: |
| calls into the miss functions | 1,725,605 | 1,169,593 (-32.2%) |
| of which second-entry hits | 715,221 | 990,952 |
| of which the full lookup | 1,010,384 | 178,641 (-82%) |

The screen, written first, was at least 25% fewer calls.

**The first design was rejected.** It carried the shift and a mask as two
values bound on entry. Warm time passed (0.825 / 0.824), but the generated
module grew from 12,712,512 to 13,196,548 bytes (1.038, against a gate of
1.03) and cold compile in the reverse ordering was 1.054 (gate 1.03). The sum
of the arities of the compiled module's functions went from 269,583 to 283,589
and its instruction count from 2,316,900 to 2,396,841, which fits the two
values becoming arguments of the lifted continuations, though these runs do
not isolate that. Recorded in `ATTEMPTS.md`; raw in `two-argument/`. Six of
that set's pairs were first discarded by a driver bug (its crash check matched
the compile counters' `failed => 0` in every run); they were recovered by
applying the driver's own rule, the first attempt per pair with all four load
readings below 8 and no crash, to the saved records.

**The shift-only design.** Base 3f5df4c, change f792b53, each built from
`git archive` in a scratch directory. Gates written before measuring; the
median of the paired ratios per ordering; six pairs per ordering; a null set
first between 0.95 and 1.05; the 5-minute load average below 8 at both ends
of every timed run; the guest's output checked on every run.

| gate | forward | reverse | limit |
| --- | ---: | ---: | --- |
| generated module size | 1.004 | 1.004 | 1.03 (screen: 13,093,887 bytes) |
| miss-function calls, warm QuickJS | -32.2% | | at least 25% fewer |
| warm QuickJS `_start` | 0.806 | 0.790 | 0.97 |
| cold compile, trigger to publication | 1.005 | 1.020 | 1.03 |
| restored CPython request, `call` phase | 1.017 | 0.991 | 1.03 |
| words allocated per warm QuickJS `_start` | 0.729 (all six pairs 0.728 to 0.730) | | 1.03 |

- QuickJS (`tlbbench.erl`, `shift-only/`): base 233 ms warm and 119 s cold,
  change 185 ms and 120 s; 12,761,504 bytes against 12,712,512; null 1.002 /
  1.006 warm, 1.000 / 1.011 cold.
- Restored memory (`requestbench split py_entry compiled`, `restored/`): median
  `call` 962 us base, 960 us change; null 1.027 / 0.970. Two null pairs gave
  up after six attempts on load and were run again. An untimed run per side
  with every timed sample traced (`requestbench-verify.erl`) found all 200
  samples in generated code on both.
- Allocation (`alloc/`, `allocwords` with its `validate/0` passing): 16.4 M
  words base, 11.96 M change.

**Tests.** In `wasm_paged_memory_SUITE`: loads that alternate between two
4 KiB pages of one block in one call make one miss-function call (200 on
main); the second block of a 128 KiB chunk reads its own words; a shared
memory, a module with no memory, and the random boundary check on a plain
memory agree with the interpreter. A planted 64 KiB tag on memories with an
image fails `an_access_past_the_first_entry_agrees_with_the_interpreter`; a
planted 4 KiB mask in the first design failed the second-block and shared
cases. The random check on a plain memory passed with the planted mask: each
of its functions makes one access per call, so it never exercises a hit.

**Raw.** `test/audit/raw/tlb-64k/`: `step0/`, `two-argument/`, `shift-only/`,
`restored/`, `alloc/`, the harness `tlbbench.erl`, the gate script
`cgate.erl`, the planted-defect logs and `BUILDS`.

## A list of u32 across guest memory a block at a time (2026-11-24)

**The claim.** Passing a `list<u32>` to a component and back takes about a
twelfth of the time for a list of thousands of elements, and half the time for
16 elements.

**Why.** Lifting a list read each element with its own `wasm:read_memory/3`,
and lowering wrote each with its own `wasm:write_memory/3`: a 4,096-element
echo made 4,096 data reads, 4,096 writes and one read of the result's pointer
and length. A list of u32 now moves a block of at most 16,384 elements (64
KiB) per call, decoded and encoded with binary comprehensions in the same
little-endian form `load/3` and `store/4` use. Bounds and alignment are
checked before anything is read, as before. Other element types still go one
element at a time; they wait until a workload needs them.

**Arm.** `bench/paths/listbench.erl`: `time N ROUNDS` calls the vectors
fixture's `echo-list-u32` with an `N`-element list once per round in a fresh
process, checks the answer and keeps the lowest of five rounds per launch;
`count N` counts memory calls in one round trip. Base ccfd095, change 40d6641,
each built from `git archive` in a scratch directory.

**Gates, written before measuring.** 4,096 elements at or below 0.5; 16
elements at or below 1.03; 1,000,000 elements reported. The median of the
paired ratios per ordering, six pairs per ordering, a null set first between
0.95 and 1.05, the 5-minute load average below 8 at both ends of every run.

| elements | base | change | ratio (F / R) | gate |
| ---: | ---: | ---: | ---: | --- |
| 16 | 12 to 14 us | 5 to 7 us | 0.455 / 0.481 | 1.03 |
| 4,096 | 3.0 ms | 0.24 ms | 0.083 / 0.079 | 0.5 |
| 1,000,000 | 1.03 s | 80 ms | 0.078 / 0.079 | reported |

The nulls were 1.012 / 0.962, 1.013 / 0.991 and 0.989 / 1.006. A 4,096-element
echo now makes one data read and one write, of 16,384 bytes each
(`count-4096.terms`).

**Tests.** `wasm_component_vectors_SUITE`: an echo at lengths 0, 1, 16,383,
16,384, 16,385 and 40,000 comes back as it went in, and the list data crosses
memory in one read and one write per block. The second failed on main with 16
reads and 16 writes for 16 elements (`before-fix.log`); a planted block that
drops its last element made the first fail (`planted-short-block.log`).

**Raw.** `test/audit/raw/list-u32-bulk/`.

## memory.copy by words when it overlaps or is aligned differently (2026-11-26)

**The claim.** A 64 KiB `memory.copy` whose destination overlaps its source
from above takes about a fiftieth of the time it did when the two are aligned
alike, and one between two addresses aligned differently about a
twenty-fifth, in either direction. An aligned forward copy and a warm QuickJS
run are unchanged.

**Why.** `copy_fwd/4` moved whole words only when both addresses were
multiples of 8, and `copy_bwd/4`, which an overlap from above takes, moved one
byte at a time always, each byte a read-modify-write of its word. Step 1: an
overlap from above with both aligned alike copies its uneven top bytes, then
whole words from the top down, then its uneven bottom bytes. Step 2: a copy of
32 bytes or more between addresses aligned differently goes through blocks of
at most 4 KiB, each read whole (`collect/4`) and then written (`scatter/3`),
upward when the destination is below the source or clear of it and downward
when it overlaps from above. Shorter copies stay on the byte path.

**Arm.** `bench/paths/copybench.erl`: one 64 KiB copy in a three-page memory
holding a pattern, once per round in a fresh process, checked against the same
copy made on a binary; the lowest time of five rounds per launch and its
reductions. Warm QuickJS: the harness of the 64 KiB cache entry
(`tlbbench.erl`), which checks the guest's output and the compiled count on
every run. Each build from `git archive` in a scratch directory.

**Gates, written before measuring.** Step 1 alone first, against main:
backward same-alignment time at or below 0.25 and reductions at most twice the
aligned forward copy's; aligned forward copy and warm QuickJS at or below
1.03. Then both steps against main: each misaligned direction at or below 0.5
in time and at or below a quarter of today's reductions; aligned forward and
warm QuickJS at or below 1.03. The median of the paired ratios per ordering,
six pairs per ordering, a null set first between 0.95 and 1.05, the 5-minute
load average below 8 at both ends of every run.

**Step 1** (main f09a310 against 5389a7b, `stage1/`):

| 64 KiB copy | main | step 1 | ratio (F / R) | gate |
| --- | ---: | ---: | ---: | --- |
| backward, aligned alike: time | 5.4 ms | 0.117 ms | 0.022 / 0.022 | 0.25 |
| backward, aligned alike: reductions | 946,074 | 24,951 | 0.026 | twice the forward copy's |
| aligned forward: time | 118 us | 117 to 120 us | 0.984 / 1.004 | 1.03 |
| warm QuickJS `_start` | 191 ms | 192 ms | 1.006 / 0.977 | 1.03 |

**Both steps** (main against 3fff0b0, `stage2/`):

| 64 KiB copy | main | both | ratio (F / R) | gate |
| --- | ---: | ---: | ---: | --- |
| aligned differently, forward: time | 5.5 ms | 0.21 ms | 0.038 / 0.038 | 0.5 |
| aligned differently, forward: reductions | 946,099 | 29,640 | 0.031 | 0.25 |
| aligned differently, overlapping from above: time | 5.4 ms | 0.21 ms | 0.039 / 0.040 | 0.5 |
| aligned differently, overlapping from above: reductions | 946,089 | 29,607 | 0.031 | 0.25 |
| aligned forward: time | 116 to 118 us | 116 to 118 us | 1.009 / 1.026 | 1.03 |
| warm QuickJS `_start` | 192 ms | 192 ms | 0.999 / 1.011 | 1.03 |

Every null passed. One warm QuickJS pair of the second set gave up after six
attempts on load and was run again under the same rule (`rerun-f9.sh`).

**Tests.** `every_copy_alignment_agrees_with_a_binary` in
`wasm_paged_memory_SUITE`: every source and destination offset modulo 8, an
overlap from above, one from below and none, at 11 lengths around a word, a
4 KiB block and a 64 KiB chunk, on an ordinary and an image-backed memory,
each compared with the same copy on a binary. It passed on main, as it must. A
planted bottom-up word run and planted upward blocks on an overlap from above
each make it fail. Its first version filled memory with `image_bin/1`, which
is zeros or a 256-byte period over most of the range, and passed with the
planted block order; it now uses bytes that do not repeat.

**Raw.** `test/audit/raw/copy-words/`.

## The file NIF build skipped when nothing changed (2026-11-26)

**The claim.** On a `rebar3 compile` with nothing changed, the NIF build hook
takes about 36 ms instead of 211 ms, and starts neither `erl` nor the C
compiler.

**Why.** `scripts/build-nif.sh` ran on every compile, started an `erl` to find
the Erlang headers and ran the compiler, with no check whether anything had
changed. It now writes `priv/wasi_file_nif.stamp` beside the library: the
checksums of the source and of the script, the flags, the identity of `erl`
and of the compiler, the header directory with a checksum of its headers, and
the checksum of the library it produced. An unchanged build compares those
with what is there now, reading files only, and stops; anything that differs
takes the old path.

**Gates, written before measuring.** An unchanged build starts neither `erl`
from the hook nor the compiler, checked with logging wrappers first on the
path (`scripts/test-build-nif.sh`); the whole hook on an unchanged build,
median of six runs, under 50 ms.

| unchanged build, 6 runs | median | runs |
| --- | ---: | --- |
| main (661ddce) | 211 ms | 207 to 214 ms |
| this change | 36.2 ms | 34.6 to 39.5 ms |

Timed with `time.perf_counter` around the script, the 5-minute load average
at 6.2 to 6.3. The test script also checks that a changed flag, `erl`, source
or library builds again, and that two builds at once with different flags
leave a library and stamp that agree. It fails on main's script at its first
check, which finds no stamp (`on-main.log`).

**Raw.** `test/audit/raw/nif-stamp/`.

## WAT parsing with many type declarations (2026-11-26)

Increasing the number of declared types from 2,000 to 8,000 took 0.949 times
as many reductions per type. The parser collects the types newest first and
indexes each plain function signature by its first declaration. The revision
that first did this (`a6722c9`) passed the scaling gate but exceeded the
corpus time limit in the reverse ordering.

The revised parser records each signature while building its type. It skips
that work for modules without explicit type declarations. Anonymous
declarations only advance their index, and functions without named parameters
or locals reuse the module's name context. Recursive group members share the
tail of the group list that preceded them.

**Corpus timing.** Apple M4 Pro, OTP 29.1.2, original baseline `f09a310`.
Both sides used the same compiled `watbench main corpus 5`, the original
2,144 specification inputs and 96 suite inputs. Each launch used a fresh VM
and kept the lowest of five rounds. Twelve rounds alternated the ordering of
paired launches, with a baseline/baseline control in every round. Each table
entry is the median of six paired ratios. The real ratios must be at most
1.03, the nulls between 0.95 and 1.05, and neither side bimodal.

| corpus set | baseline first | candidate first |
| --- | ---: | ---: |
| original G | 1.016 | 1.058 |
| revised G | 0.984 | 0.977 |
| revised run's null | 0.989 | 0.973 |

All 24 pairs counted on their first attempt. The five-minute load at both
ends of every launch was 5.61 to 6.48. Neither side was bimodal. The timed
loop discards each parse result as it goes. The separate digest arm retains
the results and hashes their external term encoding in input order. All
2,240 parsed on both builds and produced the same SHA-256.

**Scaling.** `watbench main scale N` in a fresh VM measured 319.61 reductions
per type at 2,000 declarations and 303.42 at 8,000. The gate is at most 1.5
times the smaller module's reductions per type. The baseline measured 473.27
and 710.08 respectively.

**Allocation.** One untimed pass warmed the parser. The next pass measured
heap words with the calibrated per-process collection trace in `allocwords`.
A separate pass traced only `wasm_wat:module/1` with `tprof` call memory.
Both diagnostics found about 1.4% fewer words than the original G over the
same 2,240 inputs. Against the baseline the methods give different answers.

| corpus heap words | baseline | original G | revised G |
| --- | ---: | ---: | ---: |
| GC trace | 21,946,349 | 22,096,293 | 21,777,377 |
| entry call memory | 22,662,696 | 23,251,425 | 22,927,951 |

**Reproduce.** `bench/paths/watbench.erl` gives the commands for the corpus,
digest and scaling arms. For the allocation diagnostic, compile a separate
copy of `watbench` with `+export_all` to expose its corpus, and compile
`bench/paths/allocwords.erl` and `watalloc.erl` beside it. Use the same test
suite code path as the corpus arm and invoke `-s watalloc main`.

**Tests.** `wasm_wat_SUITE`: an implicit type use takes the first plain type
with its signature, never a `rec` member, and a new type after every declared
one; the index case passes on main as it must, and a planted "last match
wins" makes it fail (`planted-last-match-wins.log`). The scaling case compares
1,000 and 16,000 types against the 1.5 limit: at 2,000 and 8,000, where it
first compared, main measured 1.62 once and 1.50 another time, too close to
fail reliably; at the new sizes main measures 2.92 and fails
(`scaling-test-on-main.log`).

**Raw.** `test/audit/raw/wat-types/` contains every timing pair, the two
digests and scaling runs, the allocation diagnostic and its output.

## Encoding a module (2026-11-27)

What `wasm:encode/1` costs next to decoding the same bytes, on the QuickJS
module the benchmarks use and on the Rust module, `wasi_demo.wasm`. This is
the cost of a new function, not a comparison of two revisions, so there is no
gate and no null set; it is recorded so the next change to the encoder has a
number to compare with.

**Method.** Apple M4 Pro, OTP 29.1.2, at `541160d` with the encoder of the
next commit. `bench/paths/encodebench.erl`, twelve launches per module, each
in a fresh emulator, alternating which arm is timed first in each round
(`decode_first`, `encode_first`). Each launch times every arm five times, each
call in a fresh process, and keeps the lowest. A launch counted only if the
5-minute load average was below 8 at both ends; all 24 counted on their first
attempt, at loads of 7.66 to 7.99. The arms are `wasm_decode:module/1` on the
file's bytes, `wasm:encode/1` on the module `wasm:compile/1` gave, which
strips the validator's annotations first, and `wasm_encode:module/1` on the
decoded record. Each value is the median of the launches.

| module | ordering | decode | `wasm:encode/1` | encoder alone | encode / decode |
| --- | --- | ---: | ---: | ---: | ---: |
| QuickJS, 1,840,749 bytes | decode first | 161.4 ms | 146.7 ms | 148.8 ms | 0.908 |
| | encode first | 162.2 ms | 140.1 ms | 149.9 ms | 0.876 |
| | all twelve | 161.6 ms | 145.5 ms | 148.8 ms | 0.904 |
| `wasi_demo`, 122,596 bytes | decode first | 2.76 ms | 4.05 ms | 4.03 ms | 1.464 |
| | encode first | 2.81 ms | 4.07 ms | 4.01 ms | 1.443 |
| | all twelve | 2.79 ms | 4.05 ms | 4.02 ms | 1.456 |

The ratio column is the median of each launch's own ratio, not a ratio of
medians.

**What it says.** Encoding QuickJS takes about nine tenths of decoding it; the
Rust module takes about one and a half times. Why the smaller module costs
more per byte to encode was not measured. Stripping the validator's
annotations costs nothing measurable: `wasm:encode/1` on the validated module
and the encoder on the decoded record are within 3% of each other in both
orderings, in different directions.

**Bytes.** QuickJS encodes to exactly the bytes it was read from, all
1,840,749. `wasi_demo` encodes to 115,187 bytes, and the whole difference is
in its code section, 82,066 bytes down to 74,657: its toolchain wrote some of
the integers in function bodies at a fixed width, and the encoder writes each
in its shortest form. Every other section is the same size. The CPython
fixture goes from 26,267,204 bytes to 13,333,795: 12,923,243 of the
12,933,409 bytes it loses are the `.debug_*` sections the decoder does not
keep.

**Decode, for comparison.** These decode times are the decoder alone, without
the heap floor `wasm:compile/1` sets before it decodes a large module; "One-byte
immediates in the decoder loop, timed through `wasm:compile/1`" above has the
public call.

**Raw.** `test/audit/raw/encode/qjs.terms` and `wasi_demo.terms`, one record
per launch.

## A call into another instance that changes nothing in it (2026-11-28)

A call through a table into another instance ran the callee against that
instance's state and then stored the state back, whether or not the call had
changed it: an ETS insert and a version bump, and the bump made every other
process holding the callee reload its state on its next call. The outermost
call already skipped the store when nothing changed (`wasm:invoke_at/6`,
measured at 177 ns of a 386 ns call). `foreign_call/5`, for an interpreted
caller, and `indirect_out/9`, for a compiled one, now make the same check.

**Method.** Apple M4 Pro, OTP 29.1.3. Base `638f701` (`main`), change this
commit, each built from its own copy with the same `rebar.lock`; the two
differ only in `src/wasm_exec.erl`. `bench/paths/pathbench.erl` from this
branch for both, four arms: `call_foreign` and `call_foreign_compiled`, a
callee that only reads, reached through an imported table from an
interpreted and from a compiled caller (the compiled arm checks that
compiled code ran); `call` and `call_indirect`, calls within one instance,
as no-slowdown guards. Each launch is a fresh emulator that times its arm
five times and keeps the lowest. Six pairs per ordering, a null set (base
against base) first for each arm, and a launch counted only if the 5-minute
load average was below 8 at both ends: all did, at loads of 6.95 to 7.98,
one of them on its second attempt. The driver is
`test/audit/raw/cross-instance-writeback/pairs.py`.

**Gates, written before measuring.** Win: both crossing arms at or below
0.95, median of the paired ratios in each ordering. No slowdown: `call` and
`call_indirect` at or below 1.03.

| arm | null (base / base) | change / base | base | change |
| --- | --- | --- | ---: | ---: |
| `call_foreign` | 0.983 / 1.009 | **0.747 / 0.708** | 612 ns | 444 ns |
| `call_foreign_compiled` | 1.018 / 0.994 | **0.787 / 0.739** | 783 ns | 607 ns |
| `call` | 0.980 / 1.014 | 0.988 / 0.994 | 1,294 ns | 1,284 ns |
| `call_indirect` | 1.010 / 1.007 | 0.999 / 1.013 | 298 ns | 301 ns |

Ratios are the medians in the base-first and change-first orderings. Times
are the medians of each side's launches over both orderings.

**What it says.** A read-only call into another instance costs 25 to 29%
less from an interpreted caller and 21 to 26% less from a compiled one;
calls within one instance are unchanged. It does not remove the crossing:
a call through another instance's table still costs about one and a half
times a `call_indirect` within one from an interpreted caller, and twice
from a compiled one, because the callee's state is still read and a nested
invocation is still built. Not measured here: how often
other processes' reloads were saved, which depends on how many hold the
callee.

**Raw.** `test/audit/raw/cross-instance-writeback/pairs.json`, every pair
with its loads and attempts.

## Sharing lowered bodies between the processes that call one instance (2026-11-28)

A module over 256 functions is lowered a function at a time, on first call,
and each lowered body was kept in the dictionary of the process that lowered
it. One instance called from many long-lived processes, as unkernel's kernel
tasks call the kernel, was lowered again by every process, and every copy sat
on that process's heap, where each full collection copied it. At the unkernel
shell prompt (M2, below) 28,528 `wasm_instance:lower/2` calls had produced
2,605 distinct bodies, 17.1 MiB flat once each and 64.6 MiB across the 28
live tasks. Now, once a second process takes bodies from an instance of a
cached module, what they lower is published under at most 32 generations, new
`persistent_term` keys, and taken from there (`wasm_instance:body_of/2`).

**Before building: the M1 spike and M2.** Apple M4 Pro, OTP 29.1.3. M1
lowered every function eagerly (`?LAZY_THRESHOLD` raised in a scratch build),
which with unkernel keeping its instance in `persistent_term` makes all IR a
shared literal: the most sharing can give. Boot to the prompt went from 86 s
to 44 s without a task heap floor (stop rule: at or below 0.85; it was 0.51),
and from about 36 s to 28 to 30 s with a 32 MiB floor; the load rose to 17
mid-set, so the floor arm's base runs are recorded but not used for a gate.
M2 counted what each task held at the prompt: two bodies far larger than the
rest (the aarch64 decoder, 127,158 words flat, and the emulator's run loop,
79,747, each held by 4 tasks), 1,354 bodies held by one task, and 31 by all
27. Raw files: `m1-*.txt`, `ukm1.erl`, `m2-unkernel-prompt.txt`, `ukm2.erl`.

**Method for the gates.** A Mac mini, Apple M5 Pro (15 cores), 24 GB,
OTP 29.1.3, at a 5-minute load average of 1.37 to 2.22 throughout. Base
`93376f1` (`main`), change this branch, each built from its own `git
archive`. unkernel_beam `main` with `uk_vm` loading the kernel through
`wasm:load/1` on both sides, so its instance's module is the cache's
(`uk_vm-load.diff`), with and without the 32 MiB task heap floor
(`uk_vm-nofloor.diff`). Each run a fresh emulator (`ukg.erl`: boot to the
prompt, then the heaps, memory and counters below). The short form agreed
with the maintainer: three pairs per ordering, a null set first, a run counted
only if the load was below 8 at both ends; all were, on their first attempt.
Drivers `gates.py` and `gates-rerun.py`, raw `gates-mini.json` and
`gates-mini-rerun.json`.

**Gates, written before measuring.** Boot without a floor at or below 0.80;
boot with the floor and `pathbench inst_small` (the version array grows from
three slots to four) at or below 1.03; `sharedbench` with eight callers:
lowerings by callers 2 to 8 at most half of base; with one caller, at or
below 1.03.

| gate | null (base / base) | change / base | base | change |
| --- | --- | --- | ---: | ---: |
| unkernel boot, no floor | 0.988 / 1.031 | **0.532 / 0.539** | 68.2 s | 36.5 s |
| unkernel boot, 32 MiB floor | 1.007 / 0.984 | **0.801 / 0.799** | 24.7 s | 19.7 s |
| `sharedbench p8`, steady call | 1.000 / 0.992 | **0.311 / 0.332** | 718 us | 229 us |
| `pathbench inst_small` | 1.042 / 1.015 | 0.899 / 1.008 | 5,278 ns | 5,006 ns |
| `sharedbench p1`, steady call | 0.992 / 0.912, then 1.087 / 1.000 | 0.992 / 1.017, then 1.113 / 1.000 | 711, 719 us | 719, 724 us |

Ratios are the medians in the base-first and change-first orderings; times
are the medians of each side over both. The one-caller arm is
**inconclusive**: its null failed twice, because its steady time is bimodal,
near 655 or near 720 microseconds whichever side runs. Nothing it measures
can change: with one caller the instance never counts as shared, so the
lowerings (301), the heap (318,187 words) and the first call (4.67 against
4.64 ms) came out the same on both sides, and steady calls never reach the
code this changed.

**What the processes hold, at the prompt.** Medians over the change pairs.

| unkernel | `lower/2` calls | generations | task heaps | `persistent_term` | node |
| --- | ---: | ---: | ---: | ---: | ---: |
| no floor, base | 28,516 | 0 | 101 MiB | 556 MiB | 851 MiB |
| no floor, change | 5,203 | 19 | 42 MiB | 574 MiB | 800 MiB |
| 32 MiB floor, base | 28,216 | 0 | 1,098 MiB | 556 MiB | 1,858 MiB |
| 32 MiB floor, change | 5,096 | 18 | 977 MiB | 573 MiB | 1,735 MiB |

`sharedbench p8`: 2,408 lowerings to 813, those by callers 2 to 8 from 2,107
to 512, and callers 3 to 8 hold 28,690 words each against 318,187.

**What it says.** Sharing roughly halves the unkernel boot when tasks have
the default heap, and takes a fifth off it with the 32 MiB floor: the two
costs add up, the copied bodies and how often a small heap is collected, and
the floor removes only the second. It costs 17 to 18 MiB of `persistent_term`,
the distinct bodies reached, kept until the module is evicted. The 556 MiB
both sides hold there is not this change: loading through the cache keeps
the module there, and unkernel_beam keeps its own copy of the instance beside
it.

**Not measured, and why.** QuickJS `realbench` and the CPython request arms:
the interpreter's dispatch path is untouched, and an instance one process
calls does nothing new beyond one counter add on that process's first miss,
which the one-caller arm and `inst_small` price. Two known limits: a body a
process lowers while what it holds unpublished stays under the floor is not
published, so in `sharedbench` each caller after the second still lowers
about 35 small bodies; and a process that lowered before sharing began keeps
its copies until its next miss.

## 64-bit integers that fit a BEAM immediate (2026-11-28)

A report: i64 arithmetic about 2.3 times slower than i32, also for small
values, and 105 ns against 3 ns per loop iteration in generated code. Every
i64 result is wrapped to two's complement, and the wrap masks with 2^64 - 1
and folds with 2^63, literals past the 60 bits a BEAM immediate holds, so it
is bignum work however small the value. The interpreter wrapped every i64
result that way (`wasm_num:wrap_s64/1`). Generated code had an immediate test
for `i64.add` and `i64.sub` already (section "What the model found next"),
not for `i64.mul` and `i64.shl`.

**Method.** A Mac mini, Apple M5 Pro, OTP 29.1.3, 5-minute load average 0.6
to 1.6. `perinstr`, three pairs per ordering, a null set first, each side in
a fresh emulator. Base `ff16bb0` (this branch's tests and bench rows on
`main`'s code), change this branch. Raw files: `test/audit/raw/i64-small-values/`.
Gates written before each set; the medians below are paired ratios in the
two orderings, the nanoseconds are per snippet.

### The interpreter: return a value that fits as it is

`wasm_num:wrap_s64/1` returns a value inside the immediate range unchanged,
two comparisons against immediate bounds, and wraps anything else as before.

| row | null | ratio | before | after | gate |
| --- | --- | --- | ---: | ---: | --- |
| `i64.add` | 0.997 / 0.987 | **0.483 / 0.481** | 21.6 | 10.5 | at most 0.85 |
| `i64.shl`, small | 0.983 / 0.990 | **0.604 / 0.600** | 61.1 | 37.2 | at most 0.85 |
| `i64.mul`, small | 1.013 / 1.018 | 0.594 / 0.606 | 60.9 | 37.0 | reported |
| `i64.shl`, wide values | 0.989 / 0.953 | 0.559 / 0.596 | 74.5 | 43.4 | reported |
| `i32.add`, the control | 0.987 / 0.988 | 1.014 / 1.007 | 11.3 | 11.4 | at most 1.03 |

`i64.add` now costs what `i32.add` costs. Allocation does not move (19 to 112
words a snippet on both sides, except the wide `i64.shl`, 88 to 86): the
interpreter's own frames are what it allocates, and masking a small value
allocated nothing. The gain is time.

### Generated code: test a product or a shift only when nothing bounds it

**First try: an immediate test after every `i64.mul` and `i64.shl`**, as
`wrap_sum/2` does after an addition. Gates: both on small values at or below
0.50, the wide `i64.shl` at or below 1.03, `i32.add` at or below 1.03.

| row | null | ratio | before | after |
| --- | --- | --- | ---: | ---: |
| `i64.mul`, small | 0.933 / 1.000 | **1.432 / 1.455** | 0.45 | 0.64 |
| `i64.shl`, small | 1.065 / 1.064 | 0.870 / 0.979 | 0.48 | 0.46 |
| `i64.shl`, wide values | 1.065 / 0.989 | 0.293 / 0.286 | 23.3 | 6.9 |
| `i32.add`, the control | 1.000 / 1.000 | 1.000 / 1.000 | 0.44 | 0.44 |

Both small-value gates failed, and `i64.mul` got slower. In those rows the
operand is an `i64.extend_i32_u` of the loop counter, so the compiler's type
pass knows the product is between 0 and about 1.3 * 10^10 and the mask costs
it nothing: 0.45 ns, an addition's price. The test it was given instead is
`>= 2^59`, which cannot hold for that range but stays in the code, and the
join after it widens the type, so the addition that follows loses its range
too. The rows measured the case the compiler already handled. Values loaded
from memory, globals, parameters and calls are the ones it cannot bound, and
two rows were added for them, with gates written first: from memory at or
below 0.50, the counter rows at or below 1.5.

| row | null | ratio | before | after |
| --- | --- | --- | ---: | ---: |
| `i64.mul`, from memory | 1.016 / 1.017 | **0.181 / 0.177** | 23.9 | 4.3 |
| `i64.shl`, from memory | 0.989 / 1.010 | **0.369 / 0.365** | 24.1 | 8.9 |
| `i64.mul`, small | 0.978 / 0.976 | **1.366 / 1.652** | 0.45 | 0.67 |
| `i64.shl`, small | 1.135 / 1.020 | 0.808 / 0.882 | 0.50 | 0.43 |

The counter row failed again in one ordering, and the `i64.shl` small null
was out of band, so that row decides nothing.

**What is kept: the test only where the generator cannot bound the result.**
The generator records a bound for each `i64.extend_i32_u` result, 2^32 - 1,
and a constant is its own. A product whose operands' bounds multiply to an
immediate, or a constant shift of a bounded value that stays one, keeps the
plain mask, which the compiler removes; everything else gets the test
(`wasm_core:fits_immediate/4`). Both forms are right for every input, so a
bound that is too wide only picks the slower one. Same gates:

| row | null | ratio | before | after |
| --- | --- | --- | ---: | ---: |
| `i64.mul`, from memory | 0.980 / 1.023 | **0.175 / 0.181** | 23.9 | 4.3 |
| `i64.shl`, from memory | 1.010 / 1.010 | **0.376 / 0.377** | 23.9 | 9.0 |
| `i64.mul`, small | 1.000 / 1.022 | **0.902 / 1.023** | 0.45 | 0.44 |
| `i64.shl`, small | 0.941 / 0.977 | **0.955 / 1.082** | 0.47 | 0.48 |
| `i64.shl`, wide values | 0.997 / 0.996 | 0.306 / 0.308 | 23.0 | 7.0 |
| `i32.add`, the control | 1.000 / 1.000 | 1.000 / 1.000 | 0.44 | 0.44 |

**Memory.** `perinstr` in its `alloc` mode, words a snippet, two runs each,
identical: a product or a shift from memory allocated 2 words on the base
and allocates none, the wide `i64.shl` 3 and none; the bignums the mask built
are gone. Each tested `i64.mul` or `i64.shl` adds 37 bytes of generated code
(287 to 324 bytes a copy, `codesize.erl`); a bounded one is unchanged, 129.

### A real guest: the unkernel boot

The unkernel_beam kernel booted to its shell prompt, interpreted, with
`unkernel_beam` at `76f40a4`: as committed, with a 32 MiB heap for each
kernel task, and without that floor (the `nofloor` variant of the
shared-lowering gates). Base `main` (`6a13b14`), change this branch, the
same protocol and machine, load at most 2.0. Gates written first: null in
0.95 to 1.05, boot to prompt at or below 1.03. Collections and words
reclaimed are node-wide, from `erlang:statistics(garbage_collection)`,
reported and not gated.

| arm | null | ratio | before | after | collections | reclaimed |
| --- | --- | --- | ---: | ---: | --- | --- |
| as committed | 0.999 / 1.001 | **0.954 / 0.950** | 24.4 s | 23.3 s | 1.010 / 1.000 | 1.011 / 0.999 |
| no heap floor | 1.004 / 0.984 | **0.955 / 0.968** | 36.7 s | 35.2 s | 0.997 / 0.999 | 0.997 / 0.999 |

The boot is 3 to 5% faster and its garbage does not move: about 3,450
collections reclaiming 96 GiB with the floor, 200,000 reclaiming 97 GiB
without. The interpreter's frames are the garbage, as the `alloc` rows show,
so the gain is arithmetic time. Driver: `ukg2.erl`, gates
`unkernel-boot.py`, results `unkernel-boot.json` and `.txt`.

### A compiled guest: QuickJS

QuickJS's 223 hot functions, compiled, running `realbench`'s script. The
driver is `tlbbench` from the 64 KiB translation-cache section with the
fixture's path as an argument (`qjsbench.erl`). One run per VM gives cold
compile, from the end of the first `_start` to `wasm_jit:await/2` on the
second instance, then three warm `_start`, the generated module's size and
the tier's counts. The guest's output is checked on every run. Base `main`
(`6a13b14`), change this branch, the same protocol and machine, load at most
1.5. Gates written first: null in 0.95 to 1.05, and warm, cold and size each
at or below 1.03.

| measure | null | ratio | before | after | gate |
| --- | --- | --- | ---: | ---: | --- |
| warm `_start`, median of three | 0.993 / 0.999 | **0.979 / 0.978** | 147.7 ms | 144.6 ms | at most 1.03 |
| cold compile | 1.004 / 1.004 | **1.006 / 0.997** | 94.5 s | 95.2 s | at most 1.03 |
| generated module | 1.000 / 1.000 | **1.000 / 1.000** | 12,761,504 B | 12,764,144 B | at most 1.03 |

All pass. Warm `_start` is 2% faster. The tested products and shifts add
2,640 bytes, about 70 of them at 37 bytes each, and the compile does not
measurably change. Every run compiled 223 functions with none failed and
printed `864318946`. Gates `quickjs.py`, results `quickjs.json` and `.txt`.

**Not measured.** The CPython arms.

## Memory accesses answer a tuple at baseline (2026-11-29)

**What was wrong.** At `compile_quality => baseline` the OTP compiler runs
without the SSA optimiser (`no_ssa_opt`), and OTP 29 then lets an unused value
of a multi-value `let` overwrite a used one (`docs/compiled-tier-internals.md`).
A memory access answers its result and the translation cache, and orders them
so that no unused value follows a used one, as far as `cache_use/3` can tell.
It cannot always: falling off the end of an `if` counts as a use of the cache,
for a continuation that does not exist when the `if` ends the function. The
load before it then answered its result with six unused cache values after
it, and they overwrote it. Found compiling the unkernel kernel: its function
16719 loads a function pointer and calls through it in such an `if`, and the
call reached table slot 10, a cache word, instead.

**The fix.** At `baseline` every access answers one tuple; `full` keeps the
value lists, since the SSA optimiser removes an unused value before registers
are assigned. `ABI` 18, so a unit cached at `baseline` by 0.13.1 is not
loaded. The new shape in `wasm_paged_memory_SUITE`'s
`an_unused_access_result_never_clobbers_a_used_one` fails at `baseline` on
`main` and passes here.

**Measured.** A Mac mini, Apple M5 Pro, OTP 29.1.3, load at most 1.6. Base
`main` (`5b47d86`), change `9b725a9`. Raw files:
`test/audit/raw/baseline-tuple/`.

- `full` does not change. QuickJS's whole unit prints the same Core,
  360,568,062 bytes with one SHA-256, and its hot set compiles to the same
  12,764,144 bytes (`fix-qjs.txt`).
- At `baseline`, `perinstr` (`main baseline`, three launches per side, the
  median launch, `fix-perinstr.txt`), ns per snippet:

| row | base | change |
| --- | ---: | ---: |
| `i32.load` | 3.86 | 5.20 |
| `i32.store` | 9.50 | 11.64 |
| `i64.load` | 3.77 | 5.26 |
| `i64.store` | 4.54 | 6.17 |
| `f64.load` | 18.21 | 18.97 |
| `i32.add`, the control | 0.46 | 0.46 |

  The tuple costs 1.3 to 2.1 ns an access, at `baseline` only, which is what
  a worker with `compiled => true` runs.

## Functions that use a shared global compile (2026-11-29)

**What changed.** A mutable global that is imported or exported is a cell, an
ETS row another module can see, and the tier refused any function that read
or wrote one (`{unsupported, {global_get_ref, Idx}}`). Generated code now calls
`wasm_exec:global_ref_at/2` and `set_global_ref_at/3`, which do what the
interpreter does. `ABI` 19.

**Method.** A Mac mini, Apple M5 Pro, OTP 29.1.3, load at most 1.6. Base
`main` (`5b47d86`), change `6a0bd32`, each from `git archive`, before the
baseline fix in the section above, which changes only `baseline`; every row
here is at `full` or interpreted. Six pairs per
ordering, a null set first, a fresh VM per run, the 5-minute load below 8 at
both ends of every run. Gates written before measuring. Raw files:
`test/audit/raw/cell-globals/`.

**G1.1, the kernel's coverage** (`kcoverage.erl`, unkernel at `a392c071…`,
`wasm_core:can_compile/2` over every function's unfused IR):

| | functions compilable | IR words compilable | refusals |
| --- | --- | --- | --- |
| main | 11,605 of 18,217 (63.7%) | 4,714,730 of 14,760,987 (31.9%) | `global_get_ref` 6,609, `global_set_ref` 3 |
| change | 18,217 (100%) | 14,760,987 (100%) | none |

The gate was at least 99% of words and no cell refusal: passes.

**G1.2, no drift.** `wasm_jit:dump/1` of QuickJS's whole unit is 360,568,062
bytes on both sides with one SHA-256 (`quickjs-core.txt`). QuickJS imports and
exports no global, so this is a regression check, not a proof.

**G1.3 and G1.4, QuickJS compiled** (`qjsbench.erl` from
`raw/i64-small-values/`, gates `quickjs.py`):

| measure | null | ratio | base | change | gate |
| --- | --- | --- | ---: | ---: | --- |
| warm `_start`, median of three | 0.994 / 0.995 | **1.003 / 1.002** | 145.2 ms | 145.3 ms | at most 1.03 |
| cold compile | 0.995 / 1.002 | **0.995 / 1.006** | 95.0 s | 95.2 s | at most 1.03 |
| generated module | 1.000 / 1.000 | **equal** | 12,764,144 B | 12,764,144 B | equal |

Every run compiled 223 functions, none failed, and every output was
`864318946`. All pass.

**G1.5, the price of a cell** (`perinstr` `global` rows, three launches per
side and tier, `perinstr.txt`), ns per snippet, the median launch:

| row | base, tier on | base, interpreted | change, tier on | change, interpreted |
| --- | ---: | ---: | ---: | ---: |
| `global.get` + drop | 1.41 | 5.46 | 1.42 | 5.40 |
| `global.set` | 15.93 | 22.08 | 14.81 | 22.80 |
| cell `global.get` + drop | 31.63 | 31.22 | **26.57** | 30.96 |
| cell `global.set` | 52.90 | 53.59 | **45.51** | 52.95 |

On the base the cell rows run interpreted with the tier on, because the
function is refused. Compiled, a cell read costs 26.6 ns where a plain global
costs 1.4: the ETS lookup is the price, and compiling saves only the
dispatch around it. A guest that touches a cell on every call pays about
25 ns each time. That is the kernel's case: its stack pointer is a cell.

## Compiled code built ahead of time (2026-11-29)

**What changed.** `wasm:precompile/2` compiles a module's functions into a
unit file, from the module alone (`wasm_instance:compile_view/1`), and
`wasm:preload/1` loads it into the slot it was built for before any call,
held by the process that loaded it. A guest whose calls never return, which
the tier never asks to compile, then runs compiled code; a reactor worker on a
node that has never run the guest runs compiled code from request 1.

**Method.** A Mac mini, Apple M5 Pro, OTP 29.1.3, load at most 1.7. Base
`main` (`1c06df3`), change `fd8edec`, each from `git archive`; the commits
after it change documentation and tests only. A fresh VM per run, the
5-minute load below 8 at both ends of every timed run, gates written before
measuring. Raw files: `test/audit/raw/unit-files/`.

**Step 1b, the kernel** (scratch, `kernel-1b/`, before this was built: PR 1
and the baseline fix with `wasm_jit:compile/4` exported, `uk_vm` loading
through `wasm:load/1` with a hook before `_start`). The functions every task
had lowered at the prompt of one interpreted boot, 2,604 of them
(`unkernel.hot`), compiled at `baseline` into one unit in 115 s, peak 8.7 GB,
32.1 MB. Boot to prompt with that unit loaded from the code cache before
`_start`, against interpreted, six pairs per ordering, 32 MiB task floor on
both sides:

| | null | ratio | interpreted | compiled |
| --- | --- | --- | ---: | ---: |
| boot to prompt, load included | 1.022 / 1.002 | **0.392 / 0.396** | 17.6 s | 6.9 s |

The stop rule was at most 0.70. In every compiled boot 26 to 28 parked tasks
were in generated code. The first attempt trapped
(`indirect_call_type_mismatch`); bisecting the set named one function, 16719,
whose loaded function pointer `baseline` replaced by a cache word: the
"Memory accesses answer a tuple at baseline" section above, found here.

**G2.1, request 1 is compiled.** `workerbench aot`: `build` drives a compiled
reactor worker until its module is resident and writes a unit of
`wasm_jit:compiled_functions/1`; `boot`, in a fresh VM, preloads it and serves
one request.

| reactor | requests to residency, cold | functions | unit | preload | request 1 |
| --- | ---: | ---: | ---: | ---: | --- |
| Lua | 2,205 (14.3 s) | 224 | 4.5 MB | 89 ms | entered 1, reentered 5 |
| QuickJS | 4,486 (46.5 s) | 264 | 12.8 MB | 308 ms | entered 1 |
| CPython | 3,259 (64.1 s) | 897 | 19.3 MB | 600 ms | entered 1 |

Nothing was compiled on the booting node in any of the three. Passes.

**G2.2, a preload costs the load.** `boot`'s preload against `loadonly`, the
same unit decoded and given to `code:load_binary/3`, six pairs per ordering:
QuickJS **1.007 / 1.008** (308.6 ms against 310.4), CPython **1.002 / 1.007**
(599.2 ms against 601.9). The gate was at most 1.10. Passes.

**G2.3, the call path is untouched**, base against change, null first:

| measure | null | ratio | base | change |
| --- | --- | --- | ---: | ---: |
| `pathbench inst_small` | 1.026 / 0.997 | **1.004 / 1.011** | 5.19 us | 5.23 us |
| `pathbench call` (`call-fac-10`) | 1.000 / 0.997 | **0.992 / 1.003** | 776 ns | 766 ns |
| `realbench qjs off` | 1.001 / 0.999 | **1.005 / 1.003** | 9.90 s | 10.07 s |
| QuickJS compiled, warm `_start` | 1.002 / 0.996 | **1.003 / 0.998** | 145.9 ms | 145.4 ms |
| QuickJS compiled, cold compile | 1.009 / 0.995 | **0.996 / 0.996** | 94.6 s | 94.3 s |
| QuickJS compiled, generated module | 1.000 / 1.000 | **equal** | 12,764,144 B | 12,764,144 B |

All at or below 1.03, and every QuickJS run compiled 223 functions and
printed `864318946`. Passes.

## A memory that cannot grow is one array (2026-11-29)

**What changed.** A memory whose maximum is its size, when that size is a
power of two above 1 MiB, is one `atomics` array instead of chunks of 1 MiB
(`wasm_memory:single_chunk_shift/2`). Generated code that accesses memory 0
checks on entry whether the memory it was handed is such an array, when the
module imports memory 0 or defines it with a type that fixes its size, and
then takes the whole memory as the translation cache's block; any other
module's code is unchanged. `ABI` 20.

**Why.** A compiled unkernel boot (unkernel_beam `5dd1576`, its 260-function
unit at `full`) makes 41.7 million accesses to memory 0, and fewer than half
stayed on the inline path. Counted with a build that calls a counter at every
access (`memcount-patch.py`, `wasm_memcount.erl`, `ukmc.erl`; counts, not
times):

| outcome | share |
| --- | ---: |
| hit on the first entry, at the site | 47.3% |
| hit on the second entry, in the miss function | 28.2% |
| miss and refill | 24.4% |
| straddle, sent to the helper | 0.02% |

The same accesses replayed into simulated caches that survive calls missed
23.7% with two entries of 64 KiB, close to the 24.4% measured, so a cache
starting empty in each function costs almost nothing here: the guest works
across more blocks than two entries hold (4 entries 7.3%, 8 entries 1.9%; two
entries of 1 MiB 20.4%). The miss functions' own code was about 29% of the
kernel's samples in a profile of the same boot. Bignum words, a cost of the
same path, are smaller: 13% of 8-byte loads and 10% of 8-byte stores. The
kernel imports its memory with a type that can grow (170 to 65,536 pages) and
`uk_vm` hands it a fixed 128 MiB, which is why an imported memory 0 is read on
entry rather than decided from the type.

**Method.** A Mac mini, Apple M5 Pro, OTP 29.1.3, load at most 2.9. Base
0.14.0 (`f47af10`), change `ad1d7b8`, each from `git archive`. The kernel:
unkernel_beam `5dd1576` on Hex 0.14.0 against the same unkernel_beam on the
change through `_checkouts`, each unit built by its own erlang_wasm; the
compiled `wasm_memory` checked for `single_chunk_shift` on each side before
the first run. A fresh VM per run, six pairs per ordering, a null set first,
the 5-minute load below 8 at both ends. Gates written before measuring. Raw
files: `test/audit/raw/fixed-memory/`.

| gate | null | ratio | base | change | rule |
| --- | --- | --- | ---: | ---: | --- |
| K1 kernel compiled boot to prompt | 0.985 / 1.007 | **0.842 / 0.840** | 3.32 s | 2.78 s | at most 0.93 |
| K2 three programs after boot | 1.002 / 1.001 | **0.855 / 0.859** | 1.88 s | 1.61 s | at most 0.92 |
| K3 kernel interpreted boot | 1.012 / 0.997 | **0.989 / 0.990** | 21.8 s | 21.4 s | at most 1.03 |
| Q1 `realbench qjs off` | 1.005 / 1.003 | **0.995 / 0.984** | 10.33 s | 10.32 s | at most 1.03 |
| Q2 QuickJS compiled, warm | 1.001 / 0.994 | **1.009 / 0.994** | 151.6 ms | 151.7 ms | at most 1.03 |
| Q2 QuickJS compiled, cold | 1.005 / 1.002 | **0.997 / 1.004** | 98.5 s | 98.9 s | at most 1.03 |

QuickJS's generated Core is identical on both sides, 360,568,062 bytes with
the same SHA-256 (`test/audit/raw/cell-globals/qdump.erl`), and its module
is the same size on both, 12,764,144 bytes. The three programs are
`uname -s`, `sha256sum` of 16 KiB and a shell loop of 300 iterations
(`ukexec.erl`). All pass.

In the suites, a function reading three blocks of a 2 MiB memory a hundred
times called the miss function 300 times on 0.14.0 and once on the change,
for a memory the module defines and for one it imports
(`wasm_paged_memory_SUITE`).

## Exceptions that cross compiled frames, on the call path (2026-11-29)

An exception that left compiled frames was put back into the interpreter's
unwinding with the state from before the call, so what the compiled frames
and their callees had changed in the instance record was lost, and an
exception that left a compiled outermost export raised in the caller. The
fix keeps the state the exception carried and converts an uncaught one at the
outermost call, whichever tier ran it. Everything it adds runs only once
something has thrown: catch clauses in `wasm_exec:do_call/4`,
`interpreted_call/4`, `call_host/3`, `foreign_call/5` and `indirect_out/9`, a
checkpoint as an exception leaves an interpreted invocation, and a catch
clause in `wasm:invoke_at/6`, which no longer runs the interpreter through
`wasm_exec:call_toplevel/5`. `do_call/4` is on the dispatch path, so the
question is whether the paths that run when nothing throws moved. It also
closes one of the two gaps "`max_depth` did not survive a tier boundary"
left open: a call into another instance through a table now stores the
mutations the callee made before it threw.

**Method.** Base `cafcc30` (`main` after #177), change `a7896c4`, the head
of the branch with both fixes, each built by `git archive` into its own tree
with the same `rebar.lock`. Both trees run the same harness (`benchlib`,
`pathbench`), which the script checks by hash and records in
`manifest.json` with a hash of each tree's sources. Every run is a fresh
emulator on the Mac mini. Six pairs per ordering, base first and change
first, interleaved; a null set (base against base) before each arm; a run
counts only if the 5-minute load average was below 8 when it started and
when it ended. A run's value is the lowest of its five rounds. The driver is
`test/audit/raw/exceptions-tier/gates.py`; its `selftest` refuses a failed
run and a run at high load, and accepts a healthy one.

**The dispatch path, by its instructions.** `AGENTS.md` sends a change to
`do_call/4` through `realbench` on QuickJS, because three such changes cost
about 70% there while the synthetic loop saw nothing. Here the BEAM assembly
answers that question directly. `asm.py` builds `wasm_exec` and `wasm` from
both commits with `erlc -S` and compares them function by function, label
numbers and source lines taken out (`asm.txt`): `run/3` and `branch/3` are
the same, and `do_call/4` differs only in the call its exception handler
makes. A call that does not throw runs the instructions it ran before, so
`realbench` would time the same code twice, and it was dropped, with the
maintainer's agreement, before anything was measured. What does change on a
path that does not throw is a `try` in `indirect_out/9` and one stack slot
and one jump in `wasm:invoke_at/6`; `interpreted_call/4`, `call_host/3` and
`foreign_call/5` change only inside their handlers. The gates time those
calls.

**Gates, written before measuring.** Median of the paired ratios, change
over base, in each ordering; both must pass. Null: 0.95 to 1.05 and neither
side bimodal, rerun at most three times, then inconclusive.

| gate | arm | limit |
| --- | --- | --- |
| G3 | `pathbench call` (`call-fac-10`), the outermost call | at or below 1.03 |
| G4 | `pathbench call_host`, a call through a host import | at or below 1.03 |
| G5 | `pathbench call_foreign` and `call_foreign_compiled` | at or below 1.03 |

| arm | null (base / base) | change / base | base | change |
| --- | --- | --- | ---: | ---: |
| `pathbench call` | 0.994 / 1.007 | **0.999 / 0.993** | 809.8 ns | 808.3 ns |
| `pathbench call_host`, six pairs | 0.972 / 0.950 failed, then 1.017 / 0.955 | 1.053 / 1.022, failed | 283.2 ns | 294.7 ns |
| `pathbench call_host`, twelve pairs | 1.021 / 0.996 | **0.991 / 1.018** | 277.8 ns | 276.0 ns |
| `pathbench call_foreign` | 0.976 / 0.990 | **1.027 / 1.028** | 375.4 ns | 388.4 ns |
| `pathbench call_foreign_compiled` | 0.985 / 1.014 | **1.010 / 0.986** | 523.1 ns | 518.0 ns |

**What it says.** G3 and both G5 arms pass. G4 failed its first run in one
ordering, 1.053, while its own first null failed at 0.950 and single pairs
inside its nulls ranged from 0.888 to 1.138: at 280 ns a call, six pairs do
not resolve 3% on this arm, and the instructions on its path did not change.
A confirmation run was declared before it was made, with the maintainer's
agreement, and taken as final whichever way it went: the same trees, a null
first, twelve pairs per ordering, the same limit (`confirm_g4.py`). It
passes, 0.991 / 1.018. `call_foreign` at 1.027 / 1.028 is the closest to its
limit; the change there is the store of the callee's state, which runs in
the handler, and a `try` that `indirect_out/9` gained, which that arm does
not take.

The branch was rebased onto #178 after these runs. That merge changes only
`src/wasi/` and `include/wasi.hrl`, so `wasm_exec`, `wasm` and `wasm_jit`, the
modules timed here, are the same bytes in the measured commit and in the
pull request; `asm.txt` is taken from the pull request's own commits.

**Raw.** `test/audit/raw/exceptions-tier/`: `gates.py`, `confirm_g4.py`,
`asm.py` with `asm.txt`, `manifest.json`, `results.json` and
`confirm-g4.json` with every pair, its loads and attempts, and
`summary.txt`, what the first run printed.

## Checking a component call's arguments (2026-11-30)

`wasm_component:call/4` now checks every argument against its descriptor
before it lowers anything, and checks what a host function returns before it
goes back to the guest. The question is what that walk costs a call.

**Method.** Base `cafcc30` (`main` after #177); change, the commit that adds
the check, with `describe/1` below it on the branch. Each side built by
`git archive` (`run.sh`, base given as `BASE`), every run a fresh emulator
on the Mac mini, six pairs per ordering, base first and change first, a null
set (base against base) before each arm, a run counted only if the 5-minute
load average was below 8 at both ends. The arm is
`bench/paths/checkbench.erl`; the driver is
`test/audit/raw/component-check/gates.py`.

**Gates, written before measuring.** Median of the paired ratios, change
over base, in each ordering; both must pass. Null: 0.95 to 1.05, neither side
bimodal.

| gate | arm | limit |
| --- | --- | --- |
| G1 | `record`: `echo-point`, a record of two `s32`, both ways | at or below 1.03 |
| G2 | `host`: `read-add`, one host function whose `u32` result is checked | at or below 1.03 |
| G3 | `strings`: `echo-list-string`, 64 strings of 64 bytes | at or below 1.10 |
| G4 | `string`: `echo-string`, one string of 15 KiB | at or below 1.15 |

**First run, change `8f93fa0`.**

| arm | null | change / base | base | change |
| --- | --- | --- | ---: | ---: |
| `record` | 1.010 / 1.012 | 1.071 / 1.076, failed | 2,566 ns | 2,760 ns |
| `host` | 0.999 / 0.983 | 1.032 / 1.026, failed | 600 ns | 615 ns |
| `strings` | 0.995 / 0.998 | **0.993 / 0.982** | 916.6 us | 902.4 us |
| `string` | 1.022 / 1.009 | 1.204 / 1.211, failed | 37.5 us | 45.1 us |

**Where G1's 194 ns went.** Not into the check: `checkparts.erl`, the check
alone in a loop, gives 27.6 ns for that record, 4.7 ns for two `s32` and
16.4 ns for a 15-byte string. `checkbench record` on the commit below it,
`describe/1` alone, three launches each: base 2,555 to 2,637 ns,
`describe/1` 2,727 to 2,860 ns, both 2,754 to 2,864 ns. `describe/1` resolves
the type references in the signatures the runtime reads from the binary, and
the walk that finds resource handles in a call's arguments and result
(`wasm_component:walk/3`) went past a type reference at once but rebuilds a
record field by field. A signature with no `own` or `borrow` in it has
nothing for that walk to do, so it is now marked once at instantiation and a
call to it skips the walk.

**Second run, with that fix, change `d47ef26`.**

| arm | null | change / base | base | change |
| --- | --- | --- | ---: | ---: |
| `record` | 1.012 / 1.006 | **0.960 / 0.932** | 2,782 ns | 2,634 ns |
| `host` | 0.989 / 1.007 | **0.978 / 0.941** | 647 ns | 622 ns |
| `strings` | 0.996 / 1.002 | **0.995 / 0.990** | 902.8 us | 893.5 us |
| `string` | 0.998 / 1.013 | 1.182 / 1.175, failed | 37.3 us | 44.1 us |

**What it says.** G1, G2 and G3 pass. G4 fails: a 15 KiB string costs 6.7 us
more, which is one more pass of `unicode:characters_to_binary/3` over it,
about 0.45 ns a byte. The call already made one pass, on the result; it now
makes one on the argument too, before anything reaches the guest. That pass
is the check itself: a string that is not valid UTF-8 cannot be written in
the encoding a guest declares, and a guest that trusts its strings goes
wrong far from the call that broke it. The maintainer kept the check, and G4
stays failed here.

Both runs predate the branch's rebase onto #178, #179 and #180, which change
neither `wasm_component` nor `wasm_canon`.

**Raw.** `test/audit/raw/component-check/`: `gates.py`, `run.sh`,
`checkparts.erl`, and `run1/` and `run2/`, each with `manifest.txt`,
`gates.json` holding every pair, and `gates.txt`.

## Bulk copies between the host and linear memory (2026-11-30)

**The question.** wasm_storage measured `wasm:write_memory/3` of 4 KiB at
3.3 us and `wasm:read_memory/3` of 4 KiB at 6.1 us, about 1.5 ns a byte, and
about 1,040 steps of the bulk loops per redb get and 15,000 per durable
commit (`wasm_storage/benchmarks/results/20261129-trace.md`, 0.14.0, the Mac
mini). Every page redb reads or writes crosses one of the two calls. Which
of that can go faster with `atomics` memory and no native code?

**What the guest asks for.** `census.erl` records every bulk operation the
redb guest makes, by length and alignment, on a database of 3,000 keys with
a 512 KiB cache, so that gets miss it (0.74 page reads a get here, 0.86 in
wasm_storage's benchmark). Counts per operation, from `census.txt`:

| per get | calls | bytes | share |
| --- | ---: | ---: | ---: |
| `wasm:write_memory/3` of a 4 KiB page read from the file | 0.74 | 3,021 | 37% |
| `memory.fill` of a 4 KiB page with zeros, before that read | 0.74 | 3,021 | 37% |
| `memory.copy` of the 1000-byte value to an odd address | 1.00 | 1,000 | 12% |
| `wasm:read_memory/3` of the 1001-byte reply | 1.00 | 1,001 | 12% |

| per durable commit | calls | bytes | share |
| --- | ---: | ---: | ---: |
| `memory.copy`, source and destination aligned alike | 270 | 41,596 | 37% |
| `memory.fill` of 4 KiB pages, and of shorter ranges | 6.9 + 10 | 34,150 | 31% |
| `wasm:read_memory/3` of 4 KiB pages written to the file | 5.9 | 24,269 | 22% |
| `memory.copy`, aligned differently, mostly under 32 bytes | 87 | 9,645 | 8% |

Aligned alike means the two addresses differ by a multiple of 8, so a word of
one lines up with a word of the other. Of the bytes `memory.copy` moves, 98%
are aligned differently in a get and 19% in a commit, and many of the copies
aligned alike end part way into a word.

**Where the work is, counted.** `shape.erl` counts, for one operation, its
`atomics` calls and the heap words it allocates, on words that are small
integers and on words that are mostly bignums (2^59 and above). Counts, not
times: they say what each path does, not what it costs (`shape-base.txt`).

- A 4 KiB read makes one `atomics:get` a word, and every append of four words
  to its result built a new binary term: 659 heap words with small words,
  1,639 with bignums.
- A 4 KiB write, a 4 KiB fill and an aligned 4 KiB copy make one or two
  `atomics` calls a word and allocate nothing beyond the bignums themselves.
  They are at the floor this representation sets.
- A range that starts or ends part way into a word was read or written a
  byte at a time at that end: a read and a write of the whole word for each
  byte.
- A copy aligned differently read its source into a binary and wrote it back
  out, 800 heap words for 4 KiB of small words, and below 32 bytes went a
  byte at a time: three `atomics` calls a byte.

**What changed.**

1. A read appends its words in place. The compiler does that for a binary
   that starts empty in the caller and goes through nothing but appends
   (`private_append`); a zero run written as one integer segment of variable
   width had stopped it. A 4 KiB read now allocates 24 heap words with small
   words and 1,004 with bignums, the bignums `atomics:get` returns.
2. A word that a range covers only in part is read once and written once,
   with integer arithmetic that allocates nothing on small words. A read
   takes the words that cover the range and cuts the range out.
3. A copy aligned differently goes through blocks of whole words whatever its
   length, and every block but the last ends on a word of the destination.

The same counts on the change are in `shape-change.txt`.

**What was left, and why.**

- The loops of the aligned paths, one `atomics` call a word with a function
  call around it. Unrolling such a loop was measured in `ATTEMPTS.md`,
  "Eight words a clause, and an arena sized by the last restore": about 15%
  off the copy itself and not enough at the call. Not repeated.
- Merging the source words of a copy aligned differently with shifts, two
  `atomics` calls a word as for an aligned copy. Not built: a word at or
  above 2^59 is a bignum, and every shift and `bor` on one allocates. For
  text or hashes most words are. The binary path does the same merging in the
  bit syntax. Worth measuring only against the result below.
- Native code: `ATTEMPTS.md`, "Restored memory in an mmap region: B,
  deferred".

**Method.** Base `ed37535` (`main` after #181), change the `bulk-copy`
branch, each built from `git archive` by `setup.sh`, which asserts on the
BEAM each side runs. Every run a fresh emulator, six pairs per ordering, a
null set (base against base) first, a run counted only if the 5-minute load
average is below 8 at both ends; the driver is `gates.py`, whose acceptance
check (`gates.py --selftest`) accepts a healthy record and refuses a failed
run and a run at high load. The arms are `bulkbench.erl` (host copies and
compiled `memory.copy` and `memory.fill`, on bytes that do not repeat, so
most words are bignums), wasm_storage's `wasm_redb_trace.erl` in `engine`
mode, and `raw/i64-small-values/qjsbench.erl` for QuickJS.

**Gates, written before measuring.** Median of the paired ratios, change
over base, in each ordering; both must pass. Null: 0.95 to 1.05, neither
side bimodal.

| gate | arm | limit |
| --- | --- | --- |
| M1 | `wasm:read_memory/3`, 4 KiB | at or below 0.90 |
| M2 | `wasm:read_memory/3`, 64 B | at or below 1.03 |
| M3 | `wasm:read_memory/3`, 1001 B, the redb reply | at or below 0.90 |
| M4 | `wasm:write_memory/3`, 4 KiB | at or below 1.03 |
| M5 | `wasm:write_memory/3`, 64 B | at or below 1.03 |
| M6 | `memory.copy`, 4 KiB, aligned | at or below 1.03 |
| M7 | `memory.copy`, 4 KiB, aligned differently | at or below 0.90 |
| M8 | `memory.copy`, 1000 B to an odd address, the redb value | at or below 0.90 |
| M9 | `memory.copy`, 22 B, aligned differently | at or below 0.80 |
| M10 | `memory.fill`, 4 KiB | at or below 1.03 |
| M11 | `memory.fill`, 127 B at an odd address | at or below 0.90 |
| R1 | redb random get, one read transaction | at or below 1.03 |
| R2 | redb durable commit of one put | at or below 1.03 |
| Q1 | QuickJS compiled, warm `_start` | at or below 1.03 |

M4, M5, M6 and M10 make the same `atomics` calls on both sides. R1, R2 and
Q1 are whole workloads, where these paths are a small part: about 8 KB of
bulk traffic in a redb get of about 46 us, and 0.05% of a QuickJS run
(`What a bulk NIF would be worth, before building one`). Those gates are for
regressions.

**What was run.** All gates but Q1. Q1 was left out before anything was
measured, by the session that ran the gates: its arm compiles QuickJS cold
in every launch, about 80 minutes for the set, and the micro arms already
time each path the change touches; R1 and R2 are the whole workloads.

**Results.** Run 1 is the branch as first built (`db62971`, before it was
rebased onto 0.15.0). It failed M2, M5 and M7, so the next commit (`Take
whole words first in a host read or write`) puts the aligned whole-word case
first in a read and a write, where two range tests had gone ahead of it; run
2 had it with one more local call, run 3 without it. Only the change side
was rebuilt for runs 2 and 3, and only the micro arms were run again: R1 and
R2 had passed with room, and the commit only shortens the paths they take.
Change over base, ab / ba; times are run 3's medians for the micro arms and
run 1's for redb.

| gate | null | run 1 | run 2 | run 3 | base | change |
| --- | --- | --- | --- | --- | ---: | ---: |
| M1 read 4 KiB | 1.008 / 0.992 | **0.830 / 0.820** | **0.826 / 0.821** | **0.842 / 0.841** | 4,748 ns | 3,993 ns |
| M2 read 64 B | 1.001 / 0.982 | 1.003 / 1.037, failed | **1.018 / 1.002** | 1.000 / 1.040, failed | 169 ns | 172 ns |
| M3 read 1001 B | 1.009 / 0.979 | **0.869 / 0.876** | **0.879 / 0.878** | **0.872 / 0.879** | 1,314 ns | 1,142 ns |
| M4 write 4 KiB | 1.017 / 0.984 | **0.985 / 1.013** | **0.998 / 1.008** | **1.001 / 1.023** | 3,468 ns | 3,548 ns |
| M5 write 64 B | 0.990 / 1.007 | 1.003 / 1.042, failed | 0.988 / 1.038, failed | **1.007 / 1.001** | 117 ns | 116 ns |
| M6 copy 4 KiB aligned | 0.997 / 0.996 | **1.014 / 0.989** | **1.007 / 0.998** | **0.990 / 0.981** | 5,455 ns | 5,371 ns |
| M7 copy 4 KiB aligned differently | 1.002 / 0.993 | 0.902 / 0.878, failed | **0.875 / 0.896** | 0.878 / 0.914, failed | 8,966 ns | 8,027 ns |
| M8 copy 1000 B to an odd address | 1.007 / 0.993 | **0.770 / 0.767** | **0.769 / 0.770** | **0.774 / 0.791** | 2,910 ns | 2,270 ns |
| M9 copy 22 B aligned differently | 1.006 / 0.996 | **0.230 / 0.223** | **0.222 / 0.225** | **0.222 / 0.224** | 1,553 ns | 348 ns |
| M10 fill 4 KiB | 1.014 / 0.999 | **1.003 / 0.992** | **1.010 / 1.027** | **1.011 / 1.006** | 2,221 ns | 2,308 ns |
| M11 fill 127 B at an odd address | 1.017 / 0.976 | **0.461 / 0.470** | **0.459 / 0.459** | **0.461 / 0.461** | 307 ns | 141 ns |
| R1 redb random get | 1.005 / 0.999 | **0.980 / 0.973** | | | 58.6 us | 57.2 us |
| R2 redb durable commit | 1.003 / 1.005 | **0.964 / 0.970** | | | 2,447 us | 2,362 us |

The null column is run 1's; every null of runs 2 and 3 passed too.

**What it says.** M1, M3, M8, M9 and M11 pass in every run, and so do the
regression gates M4, M6 and M10 and the whole workloads R1 and R2: a redb
get and a durable commit are 2 to 4% faster in both orderings. M2, M5 and M7
pass in some runs and fail in others. Runs 2 and 3 run the same code for a
read and for a copy, and M2 went from 1.018 / 1.002 to 1.000 / 1.040 and M7
from 0.875 / 0.896 to 0.878 / 0.914 between them: at 120 to 170 ns a call
these arms move about 4% from one run of the same build to the next, more
than the 3% their limits resolve. M5's pairs in run 2 show the run that went
second faster by about 3% in both orderings, the null included. Read
together, a 64-byte read or write is within about 2% of the base, and a
4 KiB copy aligned differently 9 to 12% faster. The maintainer accepted the
change with M2, M5 and M7 recorded as failed in the runs where they failed,
and no further runs.

**In the suites.** In `wasm_paged_memory_SUITE`,
`a_read_appends_its_words_in_place` bounds a read's heap words (653 for a
4 KiB read on the base), and `a_bulk_operation_touches_each_word_once`
bounds the `atomics` calls of a bulk operation: on the
base a 22-byte write at offset 1 made 14 gets and 15 puts against at most 2
and 3, and a 13-byte copy aligned differently 26 and 13 against at most 4
and 2. `wasm_prop_SUITE:bulk_ops_match_model` and
`wasm_paged_memory_SUITE:every_bulk_alignment_agrees_with_a_binary` compare
every bulk path with a binary model.

**Raw.** `test/audit/raw/bulk-copy/`: `setup.sh`, `gates.py`,
`bulkbench.erl`, `census.erl` and `census.txt`, `shape.erl`,
`shape-base.txt` and `shape-change.txt`, `manifest.txt`, and
`gates-run1.json` to `gates-run3.json` with every pair and
`gates-run1.txt` to `gates-run3.txt`, what each run printed.

## Linking a component that embeds an interpreter (2026-11-30)

**The question.** The linker recorded where each lowered import came from in
a map keyed by the lowered function, a closure over the host function and
the guest instance. A map of more than 32 keys hashes its keys, and the hash
walks everything the closure holds, on every insert and every lookup, in one
BIF that does not yield. #187 made the record a list searched with
`lists:keyfind/3`. How large was the defect on a real component, and what
does linking cost now?

**Not a gate.** These numbers give the size of a defect. Each was taken once,
on the development machine at a load average of 10 to 14, not on the Mac
mini, and nothing is paired. Read them as orders of magnitude.

**The components.** One world, a calculator exporting
`add: func(a: s32, b: s32) -> s32`, built twice. Neither is in the
repository.

| component | built with | size | sha256 |
| --- | --- | ---: | --- |
| JavaScript | jco 1.42.0 with componentize-js 0.24.0 | 11,986,043 bytes | `2fc6a1e63a289f5b72abf7e2e9e31228a1d4b9a99b8dbab16e1ef7dcbd625c2f` |
| Python | componentize-py 0.25.1 | 18,320,057 bytes | `6e267eff9e82a17e5c95346a02d14a88ca4b88db6c00c75068f896b583c97f7e` |

**Results.** Each instance made with `wasm_component:instantiate/3`, then
`add(20, 22)`, which answered 42 every time.

| component | 0.15.0 | with #187 |
| --- | --- | --- |
| JavaScript, three instances in a row | 21,103, 19,350 and 18,768 ms | 2,966, 13 and 14 ms |
| Python, one instance | no answer after more than 30 minutes | 2,635 ms, then `add` in 17 ms |

The Python row on 0.15.0 is from the report behind #187: a native stack
sample of the stuck scheduler showed `make_internal_hash`, called from
`erts_maps_put`, for the whole 3 s sample, and killing the process took
effect only when the BIF returned. The same report measured an 18 MB Rust
component, a debug build, at about 4.4 s on both versions: a component whose
instance is small did not pay. On both versions the first JavaScript
instance took 2 to 3 s longer than the ones after it.

**In the suites.**
`wasm_component_link_SUITE:a_host_function_holding_a_large_term_links_as_fast`
links the `manylower` fixture, 40 lowered host functions, once with host
functions that hold a small term and once with host functions that hold a
128 MiB binary, and fails when the second takes 1,000 ms longer than the
first. On the same machine, at a load average of 4.6 to 6.9, with the linker
of 0.15.0 put back on `0d9d116`, it failed twice: 3,747 and 3,780 ms against
7 and 8 ms. With the fix, 0 ms, twice.

## A global nothing else can see, written in place (2026-11-30)

**What changed.** A mutable i32 or i64 global that no import or export can
reach, such as a Rust or C guest's stack pointer, was a value in `#mut{}`.
Each `global.set` of it built a new `#mut{}` and wrote it to the process
dictionary, the checkpoint a trap is settled from, in both tiers. It is now a
slot: a word of `#inst.version` from `?IX_GLOBALS` on, written with
`atomics:put/3`. Generated code reads it with `atomics:get/2` where it called
`wasm_exec:global_at/2`, and the interpreter reaches it through
`wasm_global:get/1` and `set/2`, the path a cell already took, so `run/3` is
unchanged. `ABI` 21. That is what run 1 measured; after it the interpreter
was given the word's index, in two clauses of `run/3`, and run 2 measured
that (see Results).

**Why.** wasm_storage's trace of the redb guest on 0.14.0
(`benchmarks/results/20261129-trace.md` there) counted
`wasm_exec:set_global_at/4` 28 times per random get and 1,700 times per
durable commit, while collection was 31% of a get's samples and 12% of a
commit's.

**Untimed counts, for understanding and not evidence.** Words allocated per
snippet, `perinstr` in `alloc` mode on this machine (exact counts, not
timings). The `global.set` snippet is `(global.set $g (local.get $i))`, two
instructions; `$g` is a mutable i32 nothing else sees.

| row | tier | base `3e8b4c7` | change |
| --- | --- | ---: | ---: |
| `global.set` | compiled, `full` | 15 | 0 |
| `global.set` | compiled, `baseline` | 15 | 0 |
| `global.set` | interpreted | 37 | 24 |
| `global.get` + drop | compiled | 0 | 0 |
| `global.get` + drop | interpreted | 24 | 24 |

What these do not say is time. A compiled read is now an `atomics:get/2`, a
BIF call, where it was a remote call that read a tuple element, so the read
can cost more while the write costs less; the gates price that on real code.

**Gates, written before measuring.** Median of the paired ratios, change over
base, in each ordering; both must pass. Six pairs per ordering, a null set
(base against base) first in 0.95..1.05 with neither side bimodal, rerun at
most three times and then inconclusive; a run counts only if the 5-minute
load average was below 8 when it started and when it ended.

| gate | arm | limit |
| --- | --- | --- |
| G1 | redb random get, `wasm_redb_trace engine` with `TRACE_OPS=5000`, `get_random_one_txn` us/op | a win at or below 0.98; at or below 1.03 in any case |
| G2 | redb durable commit, the same launch, `commit_1_put_immediate` us/op | a win at or below 0.98; at or below 1.03 in any case |
| G3 | QuickJS compiled, warm `_start`, `qjsunit warm` on a preloaded unit | at or below 1.03; nothing compiled on the node, output `864318946` |
| G4 | QuickJS cold compile, once a side in setup | recorded, not gated |
| G5 | QuickJS generated module size, the unit's module | at or below 1.01; 223 functions in the unit |
| G6 | `pathbench call` (`call-fac-10`) | at or below 1.03 |
| G7 | `pathbench inst_plugin`, a Rust module whose stack pointer is now a slot | at or below 1.03 |
| G8 | `pathbench global_set_compiled`; `pathbench sp_frame_compiled` | wins at or below 0.75 and 0.90; at or below 1.03 in any case |
| G9 | `pathbench global_set` and `sp_frame`; `realbench qjs` and `realbench plugin`, interpreted | at or below 1.03 |
| R1 | `perinstr` `global` rows, compiled and interpreted | recorded, not gated |

G3 to G5 first read the QuickJS cold path in every launch (`qjsbench
time`), about 80 minutes for the set; before anything was measured, the
maintainer agreed to time warm runs on a unit each side builds in setup from
one function set, and to run redb with 5,000 operations a launch instead of
20,000, both per-operation figures either way.

The change goes in only if every bound passes. A speed claim cites only a
win that passed. G1 and G2 may not resolve: the writes removed are a percent
or two of a get or a commit, and six pairs resolve about 3% on arms this
size; that would be reported as it is, not met by moving the gate.

**Method.** `test/audit/raw/global-set/gates.py`, which builds both trees
from `git archive`, compiles the change's harness (`benchlib`, `pathbench`,
`realbench`, `perinstr`, `qjsunit`) against each side so both run one
harness, links wasm_storage's apps beside each side's `wasm` for the redb
runs, and gives each side its own unit file and every redb launch the same
copy of the database. `selftest` checks its acceptance rules on made-up
records and passes; `check` runs every arm once per side and checks that it
parses, timing nothing. `setup` and `check` were run on the loaded
development machine to prove the plumbing, and every arm parses on both
sides; no value from them is kept. The runs below are the Mac mini's.

```sh
python3 -I test/audit/raw/global-set/gates.py selftest
python3 -I test/audit/raw/global-set/gates.py \
    setup REPO BASE CHANGE ROOT WS QJS
python3 -I test/audit/raw/global-set/gates.py check ROOT
python3 -I test/audit/raw/global-set/gates.py run ROOT
```

**Results.** Base `721cb31` (0.15.0), change `14d80bc` for run 1 and
`02c6210` for run 2, on the Mac mini, every launch a fresh emulator. Run 1
measured every arm and failed G9 on `realbench plugin`, an interpreted Rust
module, at 1.054 / 1.025: the interpreter reached a slot through the handle
in `#mut.globals`, a remote call to `wasm_global:get/1` and a match before
the `atomics:get`, and an interpreted Rust guest reads its stack pointer in
most functions. The next commit gives the interpreter the word's index, as
generated code has it. Run 2 rebuilt the change side at that commit and ran
again the arms the interpreter decides, G9 and R1's interpreted rows; the
commit leaves generated code as it was, so the compiled arms stand from run
1. Change over base, ab / ba; times are each arm's medians.

| gate | arm | null | change / base | base | change | verdict |
| --- | --- | --- | --- | ---: | ---: | --- |
| G1 | redb random get | 0.998 / 0.998 | **0.979 / 0.973** | 59.6 us | 58.2 us | a win |
| G2 | redb durable commit | 1.006 / 1.000 | **0.975 / 0.965** | 2,471 us | 2,395 us | a win |
| G3 | QuickJS warm `_start` | 1.003 / 1.001 | **0.991 / 0.989** | 80.0 ms | 79.4 ms | pass |
| G4 | QuickJS precompile of the same 223 functions | | | 85.6 s | 93.1 s | recorded, one build each |
| G5 | QuickJS unit's module | 1.000 / 1.000 | **1.000 / 1.000** | 12,765,492 B | 12,766,448 B | pass |
| G6 | `pathbench call` | 1.009 / 1.000 | **1.001 / 0.992** | 798 ns | 799 ns | pass |
| G7 | `pathbench inst_plugin` | 0.998 / 1.001 | **1.003 / 0.999** | 75.6 us | 75.5 us | pass |
| G8 | `global_set_compiled`, 1,000 sets | 1.013 / 1.038 | **0.300 / 0.286** | 18.4 us | 5.3 us | a win |
| G8 | `sp_frame_compiled`, 1,000 calls | 1.002 / 1.000 | **0.573 / 0.582** | 48.8 us | 28.3 us | a win |
| G9 | `global_set`, interpreted, run 2 | 1.007 / 1.000 | **0.753 / 0.747** | 49.3 us | 36.7 us | pass |
| G9 | `sp_frame`, interpreted, run 2 | 1.009 / 0.999 | **0.863 / 0.859** | 154.4 us | 133.1 us | pass |
| G9 | `realbench qjs`, interpreted, run 2 | 1.002 / 1.000 | **0.999 / 1.012** | 9.61 s | 9.73 s | pass |
| G9 | `realbench plugin`, interpreted, run 2 | 0.980 / 0.980 | **0.974 / 1.023** | 174.5 ms | 173.5 ms | pass |
| G9 | `realbench plugin`, run 1, before the interpreter's word | 1.006 / 0.988 | 1.054 / 1.025 | 172.0 ms | 173.5 ms | failed |

R1, `perinstr`, one instruction: compiled `global.get` of such a global 1.41
to 3.35 ns, `global.set` 14.75 to 3.82 ns; interpreted, in run 2,
`global.get` 5.44 to 8.02 ns, `global.set` 23.0 to 12.0 ns. A read is an
`atomics:get` now where it was a tuple element, and a write no longer
rebuilds `#mut{}` and writes the checkpoint.

**What it says.** Every bound passes, and G1, G2 and G8 are wins: a redb get
2% and a durable commit 3% faster in both orderings, a compiled `global.set`
3.4 times as fast. A read of such a global costs more than it did, 2 ns
compiled and 2.6 ns interpreted, and a guest that reads one far more often
than it writes it would see that; the stack pointers of the guests here are
written as often as they are read. G4 is one build a side, so its 9% says
nothing on its own; it is recorded, as the gates said it would be.

The branch was rebased onto `main` after these runs, past #185 to #189
(0.15.1): `wasm_memory`'s bulk paths, the component linker and
documentation, nothing on the path of a global.

**Raw.** `test/audit/raw/global-set/`: `gates.py`, `qjsunit.erl`,
`manifest.json` (with the QuickJS builds), `results-run1.json` and
`results-run2.json` with every pair, its loads and attempts, and
`summary-run1.txt` and `summary-run2.txt`, what each run printed.

## The second cache entry at the access (2026-11-30)

**The question.** Compiled code reaches memory 0 through a cache of two
entries, and until this change only the first entry's hit was generated at
the access; a hit on the second went through the miss function, which built
and returned the cache as a tuple. Counted on the redb guest with
`test/audit/raw/fixed-memory/memcount-patch.py` (main `3e8b4c7`, all 815
functions compiled): of 821 accesses per random get, 48.6% hit the first
entry at the site, 35.2% the second, 14.1% refilled; of 39,936 per durable
commit, 63.3%, 19.8% and 13.5%. QuickJS's `_start` sent 38.8% of its accesses
to the second entry.

**Two shapes, measured first.** On scratch branches from `fde2a8f`: B picks
the entry with two compares and makes one access under it; C keeps the
second entry's hit in a local function per access shape that answers the
result alone, so it allocates nothing. Mac mini, the gates below, base
`fde2a8f`, nulls 0.999 to 1.005:

| gate | B | C |
| --- | --- | --- |
| R1 redb random get | 0.860 / 0.862 | 0.851 / 0.854 |
| R2 redb durable commit | 0.957 / 0.964 | 0.953 / 0.950 |
| Q1 QuickJS warm `_start` | 0.740 / 0.744 | 0.750 / 0.755 |
| S1 module size, QuickJS / redb | 1.075 / 1.086 | 1.111 / 1.126, over 1.10 |
| C1 precompile, QuickJS / redb | 106 s / 594 s against 86 s / 516 s | 106 s / 610 s |

C failed S1; B is the change. On memory restored from an image, as a
reactor worker's is, the same B measured about 2% on Lua, QuickJS and CPython
requests: an untouched image page is read from the binary and never cached,
so those accesses miss whatever the cache holds.

**The change.** B at `full` quality. `baseline` keeps the first entry only:
picking an entry binds two values at once, and under `no_ssa_opt` an unused
value of such a binding can clobber a used one ("Values a multi-value `let`
must not leave unused" in `docs/compiled-tier-internals.md`). ABI 22.

**Gates, written before measuring the change.** A ratio is change over base;
six pairs per ordering, every run a fresh emulator, the 5-minute load below
8 at both ends; the median of the paired ratios in each ordering, both must
pass; a null set first in 0.95 to 1.05.

| gate | arm | limit |
| --- | --- | --- |
| R1 | redb random get, `wasm_redb_trace engine`, `TRACE_OPS=5000` | at or below 1.03; a win cited at or below 0.98 |
| R2 | redb durable commit, the same launch | at or below 1.03; a win cited at or below 0.98 |
| Q1 | QuickJS warm `_start` on a preloaded unit (`qjsunit warm`) | at or below 1.03 |
| S1 | generated module size, the QuickJS unit's and the redb unit's | at or below 1.10 |
| C1 | precompile time of QuickJS's set and redb's 815 functions | recorded, one build a tree |

**Results.** Base `5026947` (the head of #190, merged as is), change
`a76c636`, on the Mac mini, every run a fresh emulator; both sides compile
the same 223 QuickJS functions and redb's 815.

| gate | null | change / base | base | change | verdict |
| --- | --- | --- | ---: | ---: | --- |
| R1 redb random get | 1.000 / 1.006 | **0.850 / 0.861** | 51.0 us | 43.3 us | a win |
| R2 redb durable commit | 1.000 / 1.012 | **0.962 / 0.978** | 2,447 us | 2,379 us | a win |
| Q1 QuickJS warm `_start` | 0.997 / 1.011 | **0.744 / 0.745** | 82.3 ms | 61.2 ms | a win |
| S1 QuickJS unit's module | | **1.076** | 12,766,448 B | 13,739,952 B | pass |
| S1 redb unit | | **1.088** | 36,643,577 B | 39,855,397 B | pass |
| C1 QuickJS precompile, 223 functions | | 1.23 | 89.8 s | 110.6 s | recorded |
| C1 redb precompile, 815 functions | | 1.15 | 543 s | 625 s | recorded |

**What it says.** Every gate passes and R1, R2 and Q1 are wins in both
orderings: a redb get about 14% faster, a durable commit 2 to 4%, a warm
QuickJS run about 26%. The price is generated code about 8% larger and a
compile 15 to 23% longer, paid by the background tier and by a unit file's
build. The final code measured what the prototype did.

**In the suites.** `wasm_paged_memory_SUITE:two_regions_stay_at_the_access`
reads two words five blocks apart in a loop: the miss function is called
twice, for the first round's refills, where the base called it 200 times.

**Raw.** `test/audit/raw/second-entry/`: `gates.py`, `manifest.json` with
the builds, `results.json` with every pair, and `summary.txt`, what the run
printed.

## What pdp11_beam measured (2026-11-30)

[pdp11_beam](https://github.com/benoitc/pdp11_beam) runs SIMH's PDP-11
emulator, compiled to one WebAssembly module with wasi-sdk, and boots 2.11BSD
on it. The emulator is deterministic: a native build of the same sources
gives the console bytes and the cycle count that every run must reproduce, so
each run below was checked exact as well as timed. Its own record is that
repository's `test/audit/PERF.md`, with raw files under
`test/audit/raw/2026-11-30/`; this section copies what the guides cite. A Mac
mini, Apple M5 Pro, OTP 29.

**A memory that cannot grow.** The module linked with wasi-sdk's default, 10
pages that grow, against the same module linked with
`-Wl,--initial-memory=16777216 -Wl,--max-memory=16777216`, on erlang_wasm
0.15.1. The boot workload `w1` (boot, `ls /`, `halt`: 24,975,028 PDP-11
instructions), on its unit of all functions, with a 262,144-word heap floor;
five rounds, a fresh emulator per run, the order reversed every other round
(`fixed-w1`):

| memory | median | range |
| --- | ---: | --- |
| 10 pages that grow | 13.54 s | 13.36 to 13.63 s |
| 16 MiB that cannot grow | 11.88 s | 11.72 to 11.96 s |

The fixed memory took 0.86 to 0.89 of the time in every round. Cited by
`docs/guests.md` and `docs/tuning.md`.

**The background tier against a unit, window by window.** One run per mode
and version, a longer workload of 131.6 million PDP-11 instructions, the time
of each window of 5 million (`tier-windows.txt`). The machine is set up with
11 calls and then run in slices.

| | first window | second | every later window |
| --- | ---: | ---: | --- |
| unit of all functions, 0.15.1 | 2.40 s | 2.38 s | 2.12 to 2.57 s, mostly 2.33 |
| background tier, 0.15.1 | 18.94 s | 4.48 s | 2.16 to 3.24 s, mostly 2.94 |
| unit of all functions, 0.16.0 | 2.26 s | 2.27 s | 2.06 to 2.43 s, mostly 2.21 |
| background tier, 0.16.0 | 18.99 s | 6.70 s | 2.06 to 2.83 s, mostly 2.55 |

The tier's code is there after about 25 s and 10 million instructions, and
from then on the tier is about 26% slower than the unit on 0.15.1 and about
15% on 0.16.0. On 0.16.0 it compiled 231 functions and the process ran 269;
two of the module's 1,046 functions cannot compile (`try_table` and
`throw`). That the 38 left interpreted explain the gap is a reading of two
counters, not a measured cause. The workload is a ready gate for a tier that
grows its set: a fixed amount of work, runs within 1% of each other on a
quiet machine, and an exact answer to compare. Cited by
`docs/compiled-tier.md`.

## Lowered bodies on the heap of a lone guest (2026-12-01)

**What was wrong.** A process that is the only user of its instance, as a
database guest is for the node's life, kept every function body it lowered
on its own heap until the instance was destroyed, the bodies of functions
the tier had since compiled included, and every collection copied them. Only
a destroy, or a second process taking bodies from the same instance,
published them as `persistent_term` literals. Reported from wasm_storage,
whose SQLite guest answered one point select in 37 in 1.8 ms.

**The change**, three commits: a process lets go of the bodies of the
functions its instance's compiled code holds, the first time it caches its
entry into that code; any process publishes what it lowered once past
`?SHARED_IR_FLOOR_BYTES`, under the generation rules and cap, and every
instance of the module looks in the generations; a destroy after the first
one publishes what no set or generation holds as a new generation, past the
same floor.

**Method.** A Mac mini, Apple M5 Pro, OTP 29.1.3. Base `main` (`020b98a`),
change `e7196df` (the same code as the branch rebased on `076376c`, which
changed only CI and documentation), each from `git archive`. wasm_storage's
harnesses from a copy of its working tree, with `wasm` from each build first
on the path. A fresh VM per run, the order alternated, the 5-minute load
below 8 at both ends; it stayed under 1.8. Gates written before measuring
(`gates.py`). Raw files: `test/audit/raw/lone-process-bodies/`.

**SQLite** (`wasm_sqlite_trace`: 100,000 rows loaded, the background tier
waited for, 5000 point selects measured, 262,144-word heap floor), three runs
per side, base, change, change, base, base, change:

| guest | side | heap after a collection | private bodies | p50 | p99 | over 1 ms |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| the guest that loaded the data | base | 833,026 to 999,631 words | 408 | 103 to 106 us | 1817 to 1834 us | 132 to 133 |
| the guest that loaded the data | change | 318,187 words | 26 | 100 to 103 us | 131 to 134 us | 0 |
| a new guest after that one closed | base | 318,187 words | 2 | 99 to 102 us | 131 to 144 us | 0 to 1 |
| a new guest after that one closed | change | 318,187 words | 2 | 99 to 102 us | 132 to 152 us | 0 |

S1, the loading guest on the change against 1.25 times the base's new guest
(p99 at most 174 us, at most 2 selects over 1 ms, heap at most 397,734
words): **passes** in all three runs. S2, the new guest's p99, change over
base: **0.950**, gate at most 1.05. The guest that loaded the data now runs
as a fresh one does: its heap is the floor, and of the 408 bodies it held
privately 26 remain, the functions it still interprets.

**Regressions**, a null set first, three pairs per ordering:

| gate | null | change / base | base | change | rule |
| --- | --- | --- | ---: | ---: | --- |
| R1 redb get, `get_random_one_txn` | 1.003 / 0.995 | **1.009 / 1.096** | 48.12 us | 48.52 us | at most 1.03 |
| R2 redb durable commit, `commit_1_put_immediate_3_calls` | 1.000 / 0.997 | **1.004 / 1.002** | 2391 us | 2398 us | at most 1.03 |
| Q1 `realbench qjs off` | 0.998 / 0.992 | **0.983 / 0.990** | 9995 ms | 9736 ms | at most 1.03 |

R2 and Q1 pass. **R1 fails as written in its second ordering**, and the pairs
say where: two base runs of that ordering took 44.25 and 44.48 us, a mode no
other run reached, while the change's six runs were 47.67 to 48.74 us, inside
the null set's 47.69 to 48.81. In this harness the guest runs a unit compiled
ahead of time, so the change has nearly nothing to let go of or publish
there. A confirmation of R1 alone (`r1confirm.py`), with the same builds and
rules, a null set and six pairs per ordering, gave null **1.000 / 1.011** and
change **1.003 / 0.997** (49.00 against 48.99 us), and none of its 48 runs,
base or change, fell under 46 us. The gate is not changed by it; both runs
are recorded here.

## TinyGo's scheduler on every call (2026-11-30)

**The question.** A TinyGo component built with TinyGo's default goroutine
scheduler answered a call in milliseconds, where the same export takes under
a microsecond without it. Is the time the runtime's, or the guest's?

**The guest's.** Every `//go:wasmexport` wrapper starts a goroutine for the
call and runs TinyGo's scheduler until it is done
(`$(tinygo env TINYGOROOT)/src/runtime/runtime_wasmentry.go`,
`wasmExportRun`). Over 10 calls of `add` on one instance, interpreted, the
interpreter's main step ran 3,077,470 times, about 300,000 a call, through
76,582 guest function calls, and `wasm_memory:load/3` and `store/4` ran
545,075 times; with every import of
`wasi_preview2:command/1` wrapped and counted, no host import was called
(`profile.txt`). The runtime spends the time running the scheduler's own
code, and the compiled tier is the lever it has.

**Measured.** A Mac mini, Apple M5 Pro, OTP 29.1.3, erlang_wasm `main`
(`020b98a`), load at most 0.8. Two builds of `test/fixtures/tinygo/` with
TinyGo 0.44.0: the committed one (default scheduler, 28,012 bytes) and the
same with `-scheduler=none` (12,607 bytes). `tgbench` prepares the component
once, gives the median of 20 instantiations and the median of 20 batches of
50 calls to `add` on one instance; with `compile => true` it waits for the
tier first. Five rounds, a fresh VM per run, the three modes in turn.

| build and mode | instantiate | one call |
| --- | ---: | ---: |
| default scheduler, interpreted | 8.40 to 8.67 ms | 4.13 to 4.18 ms |
| default scheduler, compiled (61 functions) | 8.49 to 8.76 ms | 0.80 to 0.81 ms |
| `-scheduler=none`, interpreted | 0.18 to 0.20 ms | 0.42 to 0.46 us |

Compiling makes a call 5.2 times faster and leaves instantiation as it was,
since `_initialize` runs before any compile. Without the scheduler a call is
about 9,000 times cheaper than with it interpreted. `docs/guests.md` says to
build with `-scheduler=none` unless the guest starts goroutines; TinyGo
refuses to build a `go` statement then, with "attempted to start a goroutine
without a scheduler". Raw files: `test/audit/raw/tinygo-scheduler/`
(`tgbench.erl`, `run.sh`, `results.txt`, `profile.txt`).

## Snapshot images in a storage you choose (2026-12-01)

**The question.** Workers now keep their images by default, through a
storage behaviour, and a CPython image's key covers a digest of the standard
library (`wasm_python:lib_digest/1`). Does a worker start from a stored image
cost more than it did from `snapshot_dir`?

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3, load under 2.5. `base`
is `main` (`a8afd3d`) with `snapshot_dir` set, `null` a second copy of it, and
`change` this branch with nothing set, so the default directory. All three
built with the file NIF: a tree built with `WASM_NIF=off` does not capture
CPython at all (`the runtime did not come up`). One fresh emulator per run
(`storebench.erl`), six pairs per ordering, the ratio of medians within an
ordering, gates written first (`gates.md`) and not changed after.

| run | N0 null | G1 CPython start, gate 1.03 | G2 QuickJS start, gate 1.03 | R1 digest | R2 second start |
| --- | --- | --- | --- | ---: | --- |
| digest read in line | 0.999 / 0.976 | **1.073 / 1.050, fails** | 1.004 / 0.999 | 28 ms | 11.1 to 40.1 ms |
| digest beside the module load | 0.974 / 0.988 | **1.015 / 1.038, fails** | 1.000 / 1.001 | 21 ms | 11.2 to 33.5 ms |
| beside, and read in chunks of 16 files a process | 1.003 / 1.022 | 1.002 / 1.026, passes | 1.005 / 1.001 | 5 ms | 11.3 to 16.2 ms |
| the same, answers sent as messages: as shipped | 0.987 / 0.987 | 1.027 / 1.012, passes | 0.997 / 1.013 | 5 ms | 11.7 to 16.5 ms |

Ratios are `ab / ba`. A CPython start from a stored image is about 0.7 s
(715 ms in the first run, 774 ms in the last: the box moved between runs, so
compare within a row only), QuickJS about 0.13 to 0.15 s, against 85 s for a
CPython capture.

**Where the first failure came from.** The digest alone: with it replaced by a
constant, the start was 714.3 against 714.4 ms (1.016 / 0.983,
`diag.txt`). Base is bimodal, its starts clustering near 694 and 714 ms in
those runs, so a median of six moves by about 2.5% with the cluster it lands
in; comparing like clusters, the second row cost about 10 ms. The digest then
took 23 ms read by one process, 9 ms of it walking the tree and the rest one
file read at a time (`dig.erl`), while the module load it ran beside took
675 ms on a fresh node (`split.erl`), so the digest did not simply hide behind
it. Reading each directory in chunks of 16 files, each chunk in a process of
its own, brought it to 5 ms.

**What is left.** A second worker started on a node that holds the image and
has loaded the module pays the digest once more, 16 ms against 11, since the
artifact is loaded per worker and the digest goes with it. QuickJS has no
digest and its start does not move, so the storage dispatch and the private
default directory cost nothing measurable. Raw files:
`test/audit/raw/snapshot-storage/` (`gates.md`, `gates.py`, `storebench.erl`,
`results-first.txt`, `diag.txt`, `results-overlap.txt`, `results-chunks.txt`,
`results.txt` for the code as shipped, and the runs as JSON).

## Component images in files (2026-12-01)

**The question.** Component images can now be saved, loaded and filed by
workers, and the core image decoder was taken apart to share its frame, its
body and its value encoding with the component image file. Does reading a
core image cost more than it did, and what does a component worker gain from
a stored image?

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3. `base` is `main`
(`2574bbf`), `null` a second copy of it, `change` this branch; all built with
the file NIF. One fresh emulator per run (`loadbench.erl`), which loads the
module and reads the same image file nine times with `wasm:load_snapshot/2`,
its value the median of the nine; six runs per ordering, the ratio of medians
within an ordering, gates written first (`gates.md`). The images are the ones
the snapshot storage gates filed: CPython's, 2.7 MB, and QuickJS's, 102 KB.

| run | N0 null | G1 CPython image, gate 1.03 | G2 QuickJS image, gate 1.03 |
| --- | --- | --- | --- |
| first, sections started at load 2.5 to 2.7 | 1.000 / 1.002 | 0.995 / 0.995 | 0.958 / 0.937 |
| second, first section at 1.85, later ones 2.6 to 3.1 | 1.001 / 1.005 | 1.004 / 0.977 | 0.929 / 0.949 |
| third, each section started under 2.5, as the gates require | 0.996 / 0.996 | **1.006 / 0.993, passes** | **0.944 / 0.940, passes** |

Ratios are `ab / ba`. The runs themselves raise the load, so the third waits
for it to fall under 2.5 before each section; all three agree. Reading
CPython's image takes 11.6 ms either way. QuickJS's read about 6% faster on
the change in every run; that is not investigated and not claimed as a gain.

**A component worker's start**, reported rather than gated: the first
`start_link/2` in a fresh emulator on the change build, median of six, with
no storage (it captures) against a storage an earlier run filed (it reads and
captures nothing).

| component | captured | from storage |
| --- | ---: | ---: |
| `realupper`, a Rust WASI command, 67 KB | 36.9 ms | 28.6 ms |
| `forwardref`, two hand-written cores | 26.0 ms | 23.1 ms |

These components initialise in a few milliseconds, so most of either number
is the emulator and the worker starting; the saving is a component whose
initialisation is long. Raw files: `test/audit/raw/component-images/`
(`gates.md`, `gates.py`, `loadbench.erl`, `results-load27.txt`,
`results-load31.txt`, `results.txt` for the third run, and the runs as JSON).

## The shape of a core image, checked when it is read (2026-12-01)

**The question.** Reading a core image now checks that its globals and tables
are as many as the module defines and each table within its limits, the
check a component part already had. Does reading a core image cost more?

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3. `base` is `main`
(`e0ed91a`, 0.17.0), `null` a second copy of it, `change` this branch
(`51c837c`); all built with the file NIF, and only `change`'s
`wasm_snapshot.beam` lacks `part_shape_ok`. #203's `loadbench.erl` and images,
unchanged: one fresh emulator per run reads the same file nine times with
`wasm:load_snapshot/2`, its value the median; six runs per ordering, the ratio
of medians within an ordering, gates written first (`gates.md`). Every section
started under load 2.5.

| gate | measure | ab / ba | base | change | pass |
| --- | --- | --- | ---: | ---: | --- |
| N0 | CPython image, null against base | 1.006 / 0.990 | 10.77 ms | 10.79 ms | readable |
| G1 | CPython image, 2.7 MB | 1.004 / 1.001 | 10.79 ms | 10.78 ms | **at most 1.03, passes** |
| G2 | QuickJS image, 102 KB | 0.997 / 0.975 | 0.58 ms | 0.57 ms | **at most 1.03, passes** |

**What it says.** The check costs nothing that a read can show: it counts two
short lists and reads each table's size, beside a decode of megabytes. Raw
files: `test/audit/raw/core-image-shape/` (`gates.md`, `gates.py`,
`loadbench.erl`, `results.txt`, `raw.json`).

## A call into another instance, entering its compiled code (2026-12-01)

**The question.** Both crossings into another instance, the interpreter's
`call_indirect` (`wasm_exec:foreign_call/5`) and generated code's
(`wasm_exec:indirect_out/9`), now go through `wasm_exec:cross/6`, which
enters the callee's compiled code when it has some. `run/3`, `branch/3` and
`do_call/4` are unchanged. Does the interpreter get slower, does a crossing
into a callee that does not compile pay for the new check, and what does
entering a compiled callee cost?

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3. `base` is `main`
(`82edece`), `null` a second copy of it, `change` the `jit-blocks` branch at
step 1 (`e4a5c5e`); all from `git archive`, built with the file NIF, and only
`change`'s `wasm_jit.beam` holds `cross_into`. A fresh emulator per run, five
runs per ordering, the ratio of medians within an ordering, gates written
first (`gates-step1.md`); each section started under load 2.5.
`bench/paths/crossbench.erl` calls slot 0 of a table 100,000 times from a loop
in one instance, slot 0 holding `inc(X) -> X + 1` of another.

| gate | measure | ab / ba | base | change | pass |
| --- | --- | --- | ---: | ---: | --- |
| N0 | QuickJS `realbench`, null against base | 0.997 / 0.982 | 9,914 ms | 9,850 ms | readable |
| G1 | QuickJS `realbench`, interpreted | 0.992 / 1.009 | 9,976 ms | 9,930 ms | **at most 1.03, passes** |
| G2a | `crossbench interp`, neither instance compiles | 0.997 / 1.021 | 24.08 ms | 24.15 ms | **at most 1.03, passes** |
| G2b | `crossbench compiled`, the caller compiled, the callee not | 0.992 / 1.017 | 24.12 ms | 23.78 ms | **at most 1.03, passes** |

**R1, reported:** on the change, the same loop with both instances compiled
takes 31.86 ms against 23.68 ms with the callee interpreted, median of five:
**1.345 times as long, 82 ns more per crossing.** For a callee whose whole
body is one addition, entering its compiled code costs more than interpreting
it: the crossing takes a call lease, reads the slot's row to check its
generation (a module without a content hash), and calls the unit's `invoke/6`
by name. A block a guest's JIT makes runs for microseconds per entry, so this
is under 1% there; it is a cost worth caching away only if small callees turn
out to matter. Raw files: `test/audit/raw/jit-blocks/` (`gates-step1.md`,
`gates-step1.py`, `results-step1.txt`, `raw-step1.json`).

## Where a guest JIT block's compile goes (2026-12-01)

**The question.** unkernel_beam's kernel runs kwemu, an aarch64 emulator with a
JIT of its own: for a hot block of guest code it hands the host a small wasm
module (one function, `env.memory` and `env.table` imported), the host
instantiates it and puts it in the kernel's table. With steps 1 and 2 of
`jit-blocks` such a block is compiled by the tier and entered from the
kernel's compiled code. A block's compile took about 0.7 s on 0.16, where
kwemu expects milliseconds. Where does it go?

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3, the `jit-blocks` branch
at step 2 (`c498348`) built with the file NIF. `bench/paths/blockcompile.erl`
compiles one module once per fresh emulator, through the public path
(`wasm:compile/1`, then `wasm:instantiate/3` with `compile => true,
compile_after => 0, compile_quality => baseline`, then until the instance has
its slot), after one untimed compile of another module. Each stage's call and
return are traced with timestamps in every process. The modules are the 174
blocks kwemu made in one run of each workload below on `main` (captured by
tracing `wasm:compile/1`; not committed, being translations of a distribution's
binaries), and `blockcompile`'s own fixture. 162 compiled; the other 12 hold
more locals than the generator takes (`{limit, too_many_locals}` from
`wasm_core:can_compile/2`) and stay interpreted. Load 1.4 to 1.5.

| stage, summed over the 162 blocks | time | share |
| --- | ---: | ---: |
| `compile:forms/2`, the OTP compiler | 151.3 s | 98.6% |
| `wasm_core:forms/10`, Core Erlang | 0.73 s | 0.5% |
| `code:load_binary/3` | 0.61 s | 0.4% |
| `wasm:compile/1`, decode and validation | 0.08 s | 0.1% |
| `wasm_jit:unit/2`, lowering | 0.04 s | 0.0% |
| instantiation, the claim, publishing, adopting | 0.06 s | 0.0% |
| all of it | 153.4 s | |

| workload | blocks | wasm | compile, summed | median | largest |
| --- | ---: | ---: | ---: | ---: | ---: |
| sha | 12 | 72 KB | 8.4 s | 0.28 s | 2.6 s |
| sort | 78 | 510 KB | 67.1 s | 0.34 s | 5.0 s |
| loop | 72 | 616 KB | 77.9 s | 0.56 s | 4.3 s |

| block size | blocks | median Core nodes | median compile | per KB of wasm |
| --- | ---: | ---: | ---: | ---: |
| under 1 KB | 38 | 10,017 | 51 ms | 97 ms |
| 1 to 2 KB | 22 | 21,002 | 158 ms | 116 ms |
| 2 to 4 KB | 24 | 40,639 | 317 ms | 123 ms |
| 4 to 8 KB | 29 | 80,410 | 680 ms | 135 ms |
| 8 to 16 KB | 23 | 159,815 | 1,466 ms | 137 ms |
| 16 to 64 KB | 26 | 266,560 | 2,901 ms | 131 ms |

**What it says.** The OTP compiler is the whole cost, and it is close to
linear in the generated code: about 130 ms per KB of wasm, about 9 us per Core
node. The trace adds nothing a run can show (untraced over traced, 13
modules: median 0.996). Compiled at `full` the 5.6 KB block takes 0.71 s
against 0.47 s at `baseline`. No one pass of the compiler dominates (the
OTP compiler's `time` option on that block, locally: `beam_ssa_pre_codegen`
0.14 s, the two `beam_validator` passes 0.17 s, `beam_ssa_codegen` 0.09 s,
`core_to_ssa` 0.08 s, `core_lint` 0.05 s). The generated code is what to cut:
that block's one function is about 15,000 lines of Core, half of it 284
four-clause cases that wrap a 64-bit result, a third of it the inline memory
cache of its 88 loads and stores threaded through every branch.

**End to end.** unkernel_beam's `jit-per-machine` branch (`ae777fc`) built
against each tree through `_checkouts`, its kernel unit made by that tree's
`wasm-units.escript`; one `exec` of each workload after the boot, one fresh
node each (`ukjitab.erl`):

| workload | without the JIT | JIT, `main` | JIT, steps 1 and 2 | blocks the tier compiled |
| --- | ---: | ---: | ---: | --- |
| `head -c 1048576 /dev/zero \| sha256sum` | 24.7 s | 28.6 s | **7.5 s** | 12 of 12 |
| `seq 20000 \| sort -r \| tail -n 1` | 60.8 s | 184.5 s | 111.3 s | 78 of 85 |
| shell `while` loop, 10,000 turns | 41.4 s | 123.7 s | 116.0 s | 74 of 78 |

(The "without the JIT" column is the step 2 tree's; `main`'s was 23.8, 58.6
and 40.0 s.) sha now runs 3.3 times faster with the JIT than without it. sort
and loop gain on `main` but still lose to running without the JIT. Raw files:
`test/audit/raw/jit-blocks/` (`stages-step2.txt`, `stagetable.erl`,
`workloads-main.txt`, `workloads-step2.txt`, `ukjitab.erl`, `runs.sh`,
`after-s2.sh`).

## Continuations that carry only the locals they write (2026-12-02)

**The question.** The section above found the OTP compiler to be the whole of
a block's compile, close to linear in the generated Core. Counting that Core's
nodes on the 5.6 KB block (53,519 of them) put most of it in the
continuations: the generator makes each `block`, `loop` and `if` a local fun,
and each took every local of the function as an argument, so its 220 applies
averaged 49 arguments and its 77 funs 69 parameters. Step 3 passes a
continuation only the locals its construct writes; the others are closed
over. A function's locals are bounded by those it references rather than
those it declares, and an `i64.shr_u` by a constant from 1 to 63 is no longer
wrapped. Generated code changes shape, so the unit ABI moves from 22 to 23.
Does a block's compile halve, and what does it cost compiled code?

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3. `base` is the branch
before step 3 (`de5fb95`), `null` a second copy of it, `change` the branch
with step 3 (`0736202`); all from `git archive`, built with the file NIF, and
one `blockcompile.beam`, built from the change, for every arm. A fresh
emulator per run, five runs per ordering, the ratio of medians within an
ordering, gates written first (`gates-step3.md`); each section started under
load 2.5, the runs between 1.0 and 2.6.

| gate | measure | ab / ba | base | change | pass |
| --- | --- | --- | ---: | ---: | --- |
| N0 | `blockcompile` fixture compile, null against base | 1.004 / 1.004 | 406.6 ms | 408.2 ms | readable |
| G1 | the fixture's compile | 0.355 / 0.373 | 407.2 ms | 147.3 ms | **at most 0.5, passes** |
| G2 | the compiled fixture's `f`, 20,000 calls | 0.522 / 0.525 | 64.13 ms | 33.55 ms | **at most 1.03, passes** |
| G3 | QuickJS `realbench`, compiled | 0.937 / 0.937 | 152.95 ms | 143.25 ms | **at most 1.03, passes** |

**R1, reported:** the 174 blocks of the step 2 capture, each compiled once on
each build. Base compiles 162 of them, the change all 174: the 12 that held
more locals than the generator took now compile.

| workload | blocks both compile | base | change | ratio | median | largest | newly compiled |
| --- | ---: | ---: | ---: | ---: | --- | --- | --- |
| sha | 12 | 8.4 s | 4.8 s | 0.571 | 296 to 185 ms | 2.6 to 1.3 s | none |
| sort | 78 | 67.6 s | 38.6 s | 0.570 | 356 to 224 ms | 5.1 to 3.1 s | 7, 7.0 s |
| loop | 72 | 79.1 s | 43.9 s | 0.556 | 629 to 368 ms | 4.4 to 2.3 s | 5, 27.3 s |
| all | 162 | 155.1 s | 87.3 s | 0.563 | | | 12, 34.3 s |

The fixture's compile falls further than the real blocks' (0.36 against
0.56). Two of loop's newly compiled blocks take 11.3 and 11.9 s.

**R2, reported: end to end.** unkernel_beam's `jit-per-machine` (`ae777fc`)
built against the change through `_checkouts`, its kernel unit made by the
change's `wasm-units.escript` (329 functions, ABI 23); one `exec` of each
workload after the boot, one fresh node each (`ukjitab.erl`):

| workload | without the JIT, step 2 | JIT, step 2 | without the JIT, step 3 | JIT, step 3 | blocks the tier compiled |
| --- | ---: | ---: | ---: | ---: | --- |
| sha | 24.7 s | 7.5 s | 20.5 s | **6.7 s** | 12 of 12 |
| sort | 60.8 s | 111.3 s | 51.2 s | 104.4 s | 85 of 85 |
| loop | 41.4 s | 116.0 s | 34.3 s | 108.6 s | 77 of 77 |

Without the JIT every workload is 16 to 17% faster: the kernel's own unit is
generated code too. With it, sha runs 3.1 times faster than without; sort and
loop still take 2.0 and 3.2 times as long.

**Where sort and loop lose.** A third run of each with the JIT counts calls
(`ukjitab main jit W count`; a count run compiles a few blocks fewer):

| workload | blocks live at the end | crossings | into a slot | entered compiled code | interpreted calls | asks from a crossing |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| sha | 9 | 276,102 | 206,000 | 206,000 | 95,572 | 10 |
| sort | 54 | 7,580,519 | 7,303,822 | 3,989,906 | 3,772,743 | 74 |
| loop | 68 | 7,618,669 | 7,481,465 | 1,554,769 | 6,158,279 | 74 |

In sha every crossing that finds its callee holding a slot enters compiled
code. In sort 45% of those crossings still run interpreted, and in loop 79%.

Which crossings those are, from a run of sha and loop on the development
machine that splits them (`ukjitab_split.erl`, counts only, at load 9 to 17;
`split-step3.txt`). The kernel is compiled with a content hash and kwemu's
blocks without one, so the two lease their slots in different ways, and
generated code that cannot run a function answers `not_compiled`, which hands
the interpreter the slot's module:

| workload | into a slot | leased as a block | invoked the kernel's unit | interpreted calls handed a slot's module |
| --- | ---: | ---: | ---: | ---: |
| sha | 217,962 | 217,962 | 0 | 27,415 |
| loop | 7,502,412 | 7,502,412 | 0 | 99,431 |

Every crossing goes from the kernel into a block; kwemu's blocks never call
back into the kernel. The calls handed a slot's module, most of them into
functions of the kernel its unit leaves out (it compiles 329 of 15,312), are
far too few to account for loop's 5.9 million interpreted crossings even if
all of them were crossings. So the crossings that found a slot and ran
interpreted found it holding another module: their block had compiled, lost its slot to a
later block, and interprets at every crossing from then on. There are 16
slots and the kernel's unit holds one; sha keeps 9 blocks alive, sort 54 and
loop 68. Raw files: `test/audit/raw/jit-blocks/` (`gates-step3.md`,
`gates-step3.py`, `step3.sh`, `results-step3.txt`, `raw-step3.json`,
`workloads-step3.txt`, `ukjitab.erl`, `ukjitab_split.erl`,
`split-step3.txt`).

## Continuations lifted by the generator (2026-12-02)

**The question.** The OTP compiler lifted each continuation out of its
function and named it after the function, the continuation's arity and a
counter, `'-wasm_f_0/7-wasm_k_5/9-23-'`. Each such name is an atom the node
keeps for ever, and the guest's code decides all of them. Compiling the 174
blocks of the step 2 capture one after another in one node, after one compile
that loads the compiler, added 10,736 atoms, and the count was still climbing
by about 25 a block at the end. The generator now makes each continuation a
function of the module itself, named by a frame name and an arity. Does that
cost compile time or run time?

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3. `base` is the branch
before the change (`ffa1351`), `null` a second copy of it. Gates were written
first (`gates-lift.md`), with a fresh emulator per run and five runs per
ordering. It took three runs:

- **First run, change `2e3f3bc`.** The null read 1.063 / 1.000, so the timing
  gates of that run are unreadable.
- **Second run.** The null was readable (0.998 / 1.005), but G2 failed in one
  ordering, 1.066 / 1.000. The change handed a continuation the values it reads
  from outside *before* its own arguments, where the compiler had appended
  them after.
- **Third run, change `65e6939`:** the same change with the outside values
  after the arguments, as committed in `59e5357`.

| gate | measure | ab / ba | base | change | pass |
| --- | --- | --- | ---: | ---: | --- |
| N0 | `blockcompile` fixture compile, null against base | 0.996 / 0.990 | 143.5 ms | 143.1 ms | readable |
| G1 | the fixture's compile | 0.724 / 0.696 | 143.3 ms | 104.0 ms | **at most 1.03, passes** |
| G2 | the compiled fixture's `f`, 20,000 calls | 1.003 / 1.004 | 32.8 ms | 32.9 ms | **at most 1.03, passes** |
| G3 | QuickJS `realbench`, compiled | 0.996 / 1.003 | 142.4 ms | 142.5 ms | **at most 1.03, passes** |
| G4 | atoms over the 174 blocks, on the change | | 10,736 | 1 | **at most 10, passes** |
| R1 | every block compiled once on each build | | 124.2 s | 88.4 s | 0.712, reported |

**What it says.** The generated code runs as it did, and compiling it takes
0.70 to 0.72 of the time, now that the compiler has nothing to lift. Raw files:
`test/audit/raw/jit-blocks/` (`gates-lift.md`, `gates-lift.py`, `lift.sh`,
`atomgrowth.erl`, `results-lift.txt`, `raw-lift.json`,
`results-lift-again.txt`, `raw-lift-again.json`, `results-lift-reorder.txt`,
`raw-lift-reorder.json`).

## Slots for a guest JIT's blocks (2026-12-02)

**The question.** With every block compiled, sort and loop still lost to
running without the JIT. Between 45% and 79% of crossings that found their
block's slot ran interpreted, because the block had lost its slot to a later
one. There were sixteen slots, the kernel's unit held one, and 54 to 68 blocks
stayed alive. A slot is given to another module only when no process holds it,
but a compile in the background lets go of its slot when the compiler exits.
So a live instance's code could be replaced whenever nothing was running in it,
and the instance then interpreted for good.

Step 4 changes four things:
- 240 more slots that only a small module can take: compiled whole, with at
  most 40,000 words of lowered code;
- a claim takes a free slot before one whose code nobody runs;
- an instance that finds another module's code in its slot forgets it and
  compiles again;
- a key's slot is found by two lookups rather than a walk over the rows.

**What a loaded block costs.** The same 174 blocks on `main` (`8c6aeca`), in
batches of twelve per node after a compile that loads the compiler. The growth
of `erlang:memory(code)` from before each block's compile to after its slot is
published is 235 KB at the median and 65.9 MB for all 174. By lowered code:

| a module's lowered code | blocks | largest loaded code |
| --- | ---: | ---: |
| at most 10,000 words | 98 | 403 KB |
| at most 20,000 words | 127 | 631 KB |
| at most 40,000 words | 150 | 1.1 MB |
| at most 80,000 words | 174 | 2.4 MB |

At 40,000 words, sha has 1 block over the bound, sort 10 and loop 13; those
take general slots. The 240 small slots hold at most about 270 MB together.

**Measured.** The Mac mini. `base` is `main` (`8c6aeca`), `null` a second copy,
`change` the branch at `383ae9a`; the generated code reorder of `59e5357`
came after and is measured in the section above. Gates were written first
(`gates-step4.md`).

| gate | measure | ab / ba | base | change | pass |
| --- | --- | --- | ---: | ---: | --- |
| N0 | QuickJS `realbench`, compiled, null against base | 0.999 / 0.997 | 138.6 ms | 138.3 ms | readable |
| G1 | the same, change against base | 0.993 / 1.000 | 138.3 ms | 137.6 ms | **at most 1.03, passes** |
| G2 | `crossbench both`: a compiled caller into a compiled callee | 0.908 / 0.913 | 34.3 ms | 31.6 ms | **at most 1.03, passes** |
| G3 | `crossbench compiled`: a compiled caller into an interpreted callee | 0.982 / 0.993 | 23.2 ms | 23.0 ms | **at most 1.03, passes** |

**End to end.** unkernel_beam `jit-per-machine` (`ae777fc`) against each
build, with each build's kernel unit. One `exec` of each workload after the
boot, one fresh node each:

| workload | without the JIT, main | JIT, main | without the JIT, step 4 | JIT, step 4 | code memory with the JIT, main / step 4 |
| --- | ---: | ---: | ---: | ---: | --- |
| sha | 19.3 s | 6.8 s | 18.2 s | **4.5 s** | 38 / 39 MB |
| sort | 44.8 s | 101.2 s | 45.1 s | **45.1 s** | 43 / 64 MB |
| loop | 31.6 s | 109.3 s | 30.2 s | **39.4 s** | 43 / 70 MB |

The node holds 34 MB of code without the JIT. A counting run of each on step
4:

| workload | crossings | into a slot | entered compiled code |
| --- | ---: | ---: | ---: |
| sha | 276,224 | 222,489 | 222,489 |
| sort | 8,300,257 | 7,945,041 | 7,935,963 |
| loop | 7,277,255 | 7,084,122 | 7,084,122 |

**What it says.** Every crossing that finds its block's slot now enters
compiled code. On main, 45% of them in sort and 79% in loop ran interpreted.
The JIT now makes sha four times faster than running without it, and sort
breaks even. Loop still takes 1.31 times as long. Its blocks cost about 50 s
of compiling, which is step 3's 71 s at the 0.71 measured in the section
above, spread over the sixteen compilers. And 3% of its crossings find their
block without a slot yet. Raw files:
`test/audit/raw/jit-blocks/` (`gates-step4.md`, `gates-step4.py`, `step4.sh`,
`results-step4.txt`, `raw-step4.json`, `workloads-step4-base.txt`,
`workloads-step4-change.txt`, `blockmem.erl`, `blockmem-main.txt`,
`irwords.erl`, `irwords-main.txt`, `ukjitab.erl`).

## What a module's function bodies cost to hold (2026-12-01)

**The question.** A module keeps its code as Erlang terms at every stage: the
decoded instructions, then the validated form with a stack height on every
instruction, then each process's lowered bodies. What does that cost for a
large module, in memory, in the module cache, and when loading,
instantiating, calling a function the first time and serving requests? This
is the record a change to how bodies are kept is held against.

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3, `main` at `82edece`
built with the file NIF, every run a fresh emulator, load under 2.5 at the
start of each section. `bench/paths/modulesize.erl`'s modes, for
`lua_reactor.wasm`, `qjs_reactor.wasm`, `python.wasm` and unkernel_beam's
kernel; `workerbench`'s `steady` mode for requests, the harness of "Where a
QuickJS request actually goes"; unkernel_beam `main` (`5266625`) on this
build, its unit built by it. A size is `erts_debug:size_shared/1` plus the
off-heap binaries the term refers to, each counted once; medians of ten runs
unless a row says otherwise.

| module | functions | file | code section | decoded bodies | validated bodies | module after `wasm:compile/1` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `lua_reactor` | 621 | 606 KB | 239 KB | 4.4 MB | 7.0 MB | 7.2 MB |
| `qjs_reactor` | 1,178 | 1.35 MB | 912 KB | 16.0 MB | 25.8 MB | 26.1 MB |
| `python` | 11,448 | 26.3 MB | 6.16 MB | 120.4 MB | 182.4 MB | 194.1 MB |
| kernel | 15,312 | 12.7 MB | 6.98 MB | 127.0 MB | 210.4 MB | 218.3 MB |

**A body takes about 18 times its bytes decoded and 30 validated.** The
validated form wraps every instruction in a tuple with its height, which
nothing reads after validation: lowering strips it.

| module | `wasm:load/1` | `persistent_term` growth | instantiate from the handle | put the instance in `persistent_term` | and its growth |
| --- | ---: | ---: | ---: | ---: | ---: |
| `lua_reactor` | 36.0 ms | 7.3 MB | 3.6 ms | 5.9 ms | 14.4 MB |
| `qjs_reactor` | 127.8 ms | 26.5 MB | 3.8 ms | 21.5 ms | 52.4 MB |
| `python` | 1,053 ms | 190.5 MB | 24.7 ms | 143 ms | 370.9 MB |
| kernel | 1,468 ms | 217.8 MB | 16.1 ms | 180 ms | 429.6 MB |

**The cache copies all of it, and a put of an instance copies it again.**
The kernel's cached module is 218 MB of literals, and putting an instance of
it in `persistent_term`, as unkernel_beam does, adds 430 MB and takes 180
ms: the instance's functions refer to the cached bodies, and a put copies
what it is given, literals included, without their sharing. With the literal
area at its default 1 GiB, five CPython-sized modules fill it.

| module | every function's first call, default heap | with a 1M-word heap floor |
| --- | ---: | ---: |
| `lua_reactor` | 6.3 ms | 3.6 ms |
| `qjs_reactor` | 22.2 ms | 12.6 ms |
| `python` | 136.0 ms | 75.8 ms |
| kernel | 163.1 ms | 95.2 ms |

**A first call lowers its body from the validated terms**, in about 5 to 11
microseconds for a typical function at the default heap (`modulesize main
first`: the module from the cache, the instance a literal, each function in a
fresh process, medians of three). The floor shows what the collections in a
fresh process add.

| request | compiled | metered |
| --- | ---: | ---: |
| QuickJS (`workerbench steady qjs_reactor latency 200 200000`) | 4.09 ms | 9.89 ms |
| CPython (`workerbench steady py_reactor latency 40 1000000`) | 8.44 ms | 18.98 ms |

Medians of six runs each, the compiled arm after the tier has compiled the guest.

**unkernel_beam boots to its prompt in 3.21 s** (median of five: 3.30, 3.21,
3.19, 3.96, 3.19 s), on its `main` of `5266625`, one machine a node.

Raw files: `test/audit/raw/compact-bodies/raw.json` and `raw-r1.json`, the
rows whose build is `base`.

## Function bodies kept as bytes (2026-12-02)

**The question.** A module of more than 256 functions decoded from bytes now
keeps each body as a sub-binary of one copy of its code section, and lowers a
body from those bytes, in one pass, on its first call. Does a cached module
shrink to a few times its code, does loading get faster, do requests stay
where they were, and what does a first call cost now? Measured against "What
a module's function bodies cost to hold" above, with the gates written first
(`test/audit/raw/compact-bodies/gates.md`).

**Measured.** On the Mac mini, with `base` `main` (`82edece`), `null` a
second copy of it and `change` this branch's lowering from bytes (`630c16b`),
each from `git archive`, built with the file NIF; the load average under 2.5
at the start of each section; five runs per ordering, three for requests,
the ratio of medians within an ordering, `ab` base first and `ba` change
first.

| gate | measure | ab / ba | base | change | verdict |
| --- | --- | --- | ---: | ---: | --- |
| N0 | kernel load, null against base | 1.000 / 0.995 | 1,565 ms | 1,561 ms | readable |
| N1 | QuickJS request, compiled and metered, null against base | 1.000 / 1.001, 1.001 / 1.004 | 4.12, 9.93 ms | 4.11, 9.91 ms | readable |
| N2 | first calls, null against base: lua | 0.997 / 1.006 | 315 us | 318 us | readable |
| | qjs | 0.991 / 1.000 | 954 us | 950 us | readable |
| | python | 1.007 / 1.021 | 1,473 us | 1,492 us | readable |
| | kernel | 1.018 / 1.004 | 1,811 us | 1,841 us | readable |
| G1 | cached module, at most 3 times the code section | | | lua 2.55, qjs 1.88, python 3.51, kernel 2.97 times | **fails for CPython** as written; passes without data segments, as the maintainer reads it |
| G2 | the kernel's `persistent_term` growth, at most 64 MiB | | 217.8 MB | 8.1 MB | passes |
| G3 | load, at most 0.95: lua | 0.681 / 0.637 | 41.5 ms | 26.9 ms | passes |
| | qjs | 0.457 / 0.466 | 142.7 ms | 66.7 ms | passes |
| | python | 0.360 / 0.362 | 1,115 ms | 403 ms | passes |
| | kernel | 0.381 / 0.378 | 1,549 ms | 589 ms | passes |
| G4 | QuickJS request, at most 1.03: compiled | 1.010 / 1.004 | 4.09 ms | 4.12 ms | passes |
| | metered | 1.007 / 1.004 | 9.91 ms | 9.94 ms | passes |
| G5 | CPython request, at most 1.03: compiled | 1.001 / 0.994 | 8.42 ms | 8.43 ms | passes |
| | metered | 1.001 / 1.006 | 18.91 ms | 18.97 ms | passes |
| G6 | first calls, at most 1.0: lua | 0.829 / 0.840 | 317 us | 264 us | passes |
| | qjs | 0.720 / 0.710 | 950 us | 699 us | passes |
| | python | 0.841 / 0.846 | 1,498 us | 1,267 us | passes |
| | kernel | 0.741 / 0.742 | 1,831 us | 1,356 us | passes |

**Loading takes 36% to 47% of the time for the three large guests and 64%
to 68% for lua**: the cache's `put` copies about a twentieth of what it did.
Requests stay where they were.

**What a large module holds now.**

| module | code section | `persistent_term` growth | off-heap binaries it refers to | together | times the code |
| --- | ---: | ---: | ---: | ---: | ---: |
| `lua_reactor` | 239 KB | 342 KB | 268 KB | 610 KB | 2.55 |
| `qjs_reactor` | 912 KB | 705 KB | 1,014 KB | 1.72 MB | 1.88 |
| `python` | 6.16 MB | 8.85 MB | 12.76 MB | 21.6 MB | 3.51 |
| kernel | 6.98 MB | 8.11 MB | 12.65 MB | 20.8 MB | 2.97 |

On base each of them was about 30 times its code (the section above), all
of it in `persistent_term`.

**What is left beside the code** (`wasm:compile/1`'s module, and the instance
template `wasm_instance:prep/1` the cache keeps with it):

| module | module terms | instance template | data segments | custom sections |
| --- | ---: | ---: | ---: | ---: |
| `python` | 6.01 MB | 2.91 MB | 6.60 MB | none kept |
| kernel | 3.55 MB | 4.67 MB | 1.57 MB | 4.10 MB |

**CPython is 3.1 MB over three times its code**, and its data segments
alone are 6.6 MB: without them it would hold 2.4 times its code. **The kernel
is 0.2 MB under**, with 4.1 MB of custom sections the decoder keeps
(`unkernel.kernel.smp.kwpatch` 2.1 MB, `unkernel.initrd` 1.6 MB, `name` 0.3
MB) and a 4.7 MB instance template. The gate counts all of it and is kept as
written: it fails for CPython. The maintainer decided on 2026-12-02 that data
segments do not count toward the goal, since they are copied into memory when
an instance is made and are not code; without them every module holds at
most three times its code.

**The first run kept a side table** of the validator's stack heights beside
each body, a byte or more per instruction, 43% to 51% of the code. Nothing
read it: lowering strips the heights and nothing else used them. With it, G1
failed for lua (3.15 times its code), CPython (4.04) and the kernel (3.59),
and every other gate passed as here. It was dropped; a large body's heights
are had by validating that body again. That run is
`test/audit/raw/compact-bodies/results-side-table.txt`.

**G6 and R1: a first call costs about a fifth less than on main.** G6 is
`modulesize main lower`: 21 functions picked across each module by body
size, each lowered five times in a fresh process at the default heap, the
medians summed. R1 is every function's first call through the cache, the
instance a literal, each function in a fresh process (`modulesize main
first`), medians of three per build, alternated:

| module | functions | default heap, base / change | ratio | 1M-word floor, base / change | ratio |
| --- | ---: | --- | ---: | --- | ---: |
| `lua_reactor` | 621 | 6.5 / 5.4 ms | 0.84 | 3.8 / 2.9 ms | 0.78 |
| `qjs_reactor` | 1,178 | 22.4 / 19.0 ms | 0.85 | 12.5 / 9.7 ms | 0.78 |
| `python` | 11,448 | 139.5 / 119.3 ms | 0.85 | 78.6 / 59.1 ms | 0.75 |
| kernel | 15,312 | 171.8 / 136.4 ms | 0.79 | 98.1 / 72.8 ms | 0.74 |

A cached module's lowered bodies are published, so this is paid once a
function on a node, not once a process.

**How a first call got there.** Twice before, a first call cost about twice
what it costs on main:

- The first run read each instruction through a step of the decoder that
  handed the rest of the binary back: R1 was 1.80 to 1.99 at the default
  heap (`results.txt`).
- The second folded over the bytes in the decoder, handing each instruction
  to the lowering as a term: G6 was 1.77 to 2.06 and failed
  (`results-fold.txt`). On the kernel at the default heap, on the local
  machine, it lowered every function in 177 ms against main's 116 ms, 83
  against 46 ms without collection, with 25,557 minor collections against
  17,142 (`cbprof-kernel-base.txt`, `cbprof-kernel-change.txt`).

On main the decoded instructions are literals of the module cache, so
lowering one mostly answers that literal and builds nothing a collection
copies. The fold built each instruction on the heap and then lowered it into
another term. Lowering now reads the instructions bodies are mostly made of
straight into their lowered form: an immediate under 128, and a load or store
with its natural alignment and a one-byte offset, answer a literal from a
table, and a `local.get` is fused with what follows it by reading ahead in
the bytes, so no fused instruction is built and then rebuilt longer. The
others are decoded one at a time and lowered as before. On the kernel, on
the local machine at load 10 to 46 and so only indicative, it lowers every
function in 114 ms against main's 145 ms, 38 against 58 ms without
collection, with 15,654 minor collections against 17,134
(`cbprof-kernel-direct-base.txt`, `cbprof-kernel-direct-change.txt`).

**The measure changed between the runs.** The first two runs' `modulesize
main lower` carried the instance in each process's closure, which copied it
onto that process's heap; on base the instance holds every validated body,
so base's processes started with a heap large enough never to collect, and
the first run reported 3.1 to 8.2 times. Each process now reads the instance
as a `persistent_term` literal and starts at the default heap on both
builds. R1 never carried the instance and did not change.

**R2.** Instantiating from a handle: 0.980 / 0.958 for lua, 0.988 / 1.001
for qjs, 1.028 / 1.013 for CPython, 1.006 / 0.992 for the kernel. Putting the
instance in `persistent_term`:

| module | base | change | growth on base | on the change |
| --- | ---: | ---: | ---: | ---: |
| `lua_reactor` | 6.4 ms | 0.17 ms | 14.4 MB | 0.44 MB |
| `qjs_reactor` | 23.1 ms | 0.31 ms | 52.4 MB | 0.93 MB |
| `python` | 152 ms | 2.5 ms | 370.9 MB | 8.2 MB |
| kernel | 191 ms | 3.2 ms | 429.6 MB | 10.7 MB |

**R3.** unkernel_beam `d593fe2` (`origin/main`, several machines a node),
its unit built by each build:

- the boot to the prompt, medians of five, alternated: 3.20 s on base (3.19
  to 3.22 s) and 2.67 s on the change (2.65 to 3.16 s);
- machines one node boots, each running `true`: on base the fifth aborts the
  node (`literal_alloc: Cannot allocate 216760648 bytes of memory (of type
  "literal")`) after four; on the change eight come up and the ninth's boot
  answers `{error, page_limit}`, the node's linear memory budget (16,384
  pages, 1 GiB, by default) at 128 MiB a machine: a value, where base's
  node died. The harness stops at the first error, so the node it ran in
  ends there too.

This run first took R3 on `5266625`, unkernel_beam's local `main`, which
boots one machine a node: the boot was 3.19 s on base and 3.17 s on the
change (2.60 to 3.32 s), and a second machine's boot answered
`already_started` on both builds, so that count says nothing
(`results-direct.txt`). R3 was taken again on `d593fe2`, as in the runs
before (`cbr3.sh`, `cbr3.py`, `results-direct-r3.txt`).

Raw files: `test/audit/raw/compact-bodies/`: this run's `setup.sh`,
`cbgo.sh`, `cbrun-direct.py`, `cb_uk.erl`, `results-direct.txt` and
`raw-direct.json`, R3 again in `cbr3.sh`, `cbr3.py`,
`results-direct-r3.txt` and `raw-direct-r3.json`, and the local profiles
`cbprof.erl`, `cbprof-kernel-direct-base.txt` and
`cbprof-kernel-direct-change.txt`; the gates in `gates.md`; the runs before
it: the fold's `cbrun-fold.py`,
`results-fold.txt`, `raw-fold.json`, `cbprof-kernel-base.txt` and
`cbprof-kernel-change.txt`, the first lowering's `cbrun.py`, `results.txt`
and `raw-bytes.json`, and the side table's `cbrun-side-table.py`,
`results-side-table.txt`, `r1.py`, `results-r1.txt`, `raw.json` and
`raw-r1.json`.

## A loop's outside values in one tuple (2026-12-02)

**The question.** Profiling a SQLite point select on the compiled tier found
continuations to be 38% of the scheduler thread's samples. Moving values was a
quarter of the time spent in generated code. The parser's main continuation
passed 53 arguments at each of its 281 call sites, and an `atomics` call
between two calls clobbers the registers, so the values go through the stack.
Inside a loop, the values a continuation reads from outside the loop never
change, yet every call passed them again. Does handing them over as one tuple,
built where the loop is entered and read with `element/2`, make compiled code
faster?

**Screened first.** The Mac mini; base `main` `45e7f21`; three pairs per
ordering unless said; SQLite is `sqlitebench time` (lowest round mean,
µs per query), QuickJS is `realbench main qjs on`. Paired change/base
medians:

| variant | SQLite | QuickJS |
| --- | --- | --- |
| a per-iteration tuple as well, for a loop whose inner continuations need 16 or more of its starting values (P2, six pairs per ordering, gated) | 1.019 / 1.016 | 0.905 / 0.901 |
| the same, each value taken out of the tuple once on entry (C) | 1.006 / 1.017 | 0.909 / 0.907 |
| the outside values' tuple only (A, this change) | 0.995 / 1.007 | 0.912 / 0.893 |

The QuickJS gain comes from the outside values. The per-iteration tuple costs
SQLite more than the arguments it saves: an iteration builds it, and the
values it holds are read with `element/2`. A variant building the
per-iteration tuple from 32 values only (B) ran on the second host, the
MacBook Pro M2, and is unreadable: most pairs started above the load bar
(`screens/macbook/`).

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3. `base` is `main`
(`45e7f21`), `null` a second copy, `change` the `loop-env` branch; gates in
`gates.md`, written before the runs; a fresh emulator per run, the load under
2.5 at the start of each.

| gate | measure | ab / ba | base | change | pass |
| --- | --- | --- | ---: | ---: | --- |
| N0 | QuickJS, null against base | 1.010 / 0.993 | 53.15 ms | 53.15 ms | readable |
| G1 | QuickJS, compiled | 0.907 / 0.902 | 53.0 ms | 47.9 ms | **at most 0.95, passes** |
| G2 | SQLite point select | 0.988 / 0.994 | 101.9 µs | 101.0 µs | **at most 1.03, passes** |
| G3 | SQLite hot set's compile | 1.012 / 1.027 | 235 s | 242 s | **at most 1.10, passes** |
| G4 | the compiled fixture's `f` | 0.994 / 1.007 | 33.3 ms | 33.5 ms | **at most 1.03, passes** |

**R1, reported.** Per SQLite query, 2,097 continuation calls on both. Their
mean arity goes from 31.5 to 28.2, so about 66,100 arguments become about
59,100. The calls at arity 50 or more go from 687 to 301 (`r1/`).

**What it says.** Compiled QuickJS is about 9% faster, and SQLite, whose
parser loop's arguments mostly change on every iteration, is unchanged. Most
of SQLite's continuation arguments are values a loop rewrites, so this change
does not reach them. Raw files: `test/audit/raw/loop-env/` (`gates.md`,
`gates/`, `screens/`, `r1/`, `loopenv.sh`, `pairs.sh`, `rbpairs.sh`,
`bcpairs.sh`, `pairs.py`).

## Peak memory during a binary module load

On `main` at `9079075` (the 0.18.0 tree), decoding retained every
function's instruction tree until validation. The loader's heap floor also
grew by two words per byte of input, including the kernel's initrd.

For binaries defining more than 256 functions, the loader checks the syntax
of one body at a time and keeps only its bytes. It checks for data indices
while the instructions are live if the module has no data-count section.
The validator reads those bytes one body at a time. The public decoder
still returns the decoded instructions. Binary compilation requests at most
1,048,576 words for its heap floor. Text compilation keeps its old floor.

**Gates set before measuring.** Kernel cold peak RSS at most 0.50 of base.
Kernel and QuickJS cold and uncached repeat load times at most 1.03 of base
in each ordering. Six pairs per ordering, a fresh OS process per side. The
null against base passed on its first set. For cold and repeat times its
median paired ratios ranged from 0.991 to 1.004. Five-minute load averages
were 0.88 to 2.12 on the Mac mini, Apple M5 Pro, macOS 27.0.1, OTP 29.1.3.

Read the input and start the application before timing `wasm:load/1` with
`timer:tc/3`. Cold runs stop after their first load. The OS reports the
whole emulator's peak resident bytes through `wait4`. A separate warm run
loads the bytes from the same Erlang process, times a resident hit,
releases both claims, verifies eviction, and times another load. Its RSS
is the high-water mark over all three calls. No forced collections between
calls. Times and RSS below are medians, in ms and MiB.

| Module | Build | Cold ms | Cold MiB | Hit ms | Reload ms | Warm MiB |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Linux kernel | 0.18.0 | 499.4 | 1,357 | 3.76 | 541.9 | 2,384 |
| Linux kernel | Drop trees | 374.7 | 1,884 | 3.74 | 361.3 | 1,931 |
| Linux kernel | Cap heap | 1,264.6 | 821 | 3.74 | 1,903.0 | 867 |
| Linux kernel | Both | 349.8 | 176 | 3.77 | 483.8 | 213 |
| QuickJS | 0.18.0 | 94.9 | 263 | 0.57 | 53.1 | 331 |
| QuickJS | Drop trees | 67.7 | 370 | 0.56 | 54.1 | 374 |
| QuickJS | Cap heap | 97.8 | 193 | 0.57 | 150.2 | 242 |
| QuickJS | Both | 57.0 | 104 | 0.57 | 40.3 | 103 |
| CPython reactor | 0.18.0 | 251.4 | 1,002 | 9.11 | 174.0 | 1,441 |
| CPython reactor | Drop trees | 202.9 | 1,175 | 9.10 | 178.7 | 1,728 |
| CPython reactor | Cap heap | 465.1 | 485 | 9.12 | 837.4 | 591 |
| CPython reactor | Both | 166.8 | 158 | 9.10 | 151.0 | 168 |

Each variant had its own paired baseline. The baseline displayed is the
one paired with the combination. Median paired ratios for the combination,
base first / change first, were:

| Module | Cold time | Cold RSS | Reload time | Warm RSS |
| --- | ---: | ---: | ---: | ---: |
| Linux kernel | 0.699 / 0.700 | 0.130 / 0.129 | 0.894 / 0.893 | 0.089 / 0.090 |
| QuickJS | 0.600 / 0.599 | 0.395 / 0.394 | 0.759 / 0.761 | 0.311 / 0.314 |
| CPython reactor | 0.666 / 0.663 | 0.158 / 0.158 | 0.868 / 0.869 | 0.115 / 0.118 |

Only the combination passed every gate. Dropping trees alone increased cold
peak RSS on all three fixtures. The cap alone slowed uncached reloads on all
three. Resident cache hits still hash every input byte and differed from
base by less than 0.01 ms in the combination.

The kernel (12,692,003 bytes) and QuickJS (1,840,749 bytes) both declare a
data count. The CPython reactor (30,935,478 bytes) exercises the missing
section path. The first combination decoded its bodies a third time to
look for a data index. Although its cold load improved, its uncached reload
regressed from 174.1 to 186.1 ms, ratios 1.067 / 1.071. Collecting that
information during syntax checking brought the reload to 151.0 ms.
`python-null.tsv` and `python-both.tsv` record the first implementation.

The kernel was unkernel `0.3.0-261130-3ef745b`, SHA-256
`a0a4efd7c0d321fab7fb1d287659550586fc7aad0cd41c645fe0e3f090ba12ab`.

From the repository root, with the three fixtures available:

```sh
out=$(mktemp -d)
raw=test/audit/raw/load-peak
kernel=/Users/benoitc/Projects/unkernel_beam/priv/unkernel.wasm
qjs=test/fixtures/lang/qjs.wasm
python=test/fixtures/lang/py_reactor.wasm
sh "$raw/build.sh" "$out"
for variant in null body cap both
do
    python3 "$raw/pairs.py" "$out" "$variant" \
        kernel="$kernel" qjs="$qjs" python="$python" > "$out/$variant.tsv"
done
```

All pairs, including each side's absolute times, peak RSS in bytes, order
and load averages, are in `test/audit/raw/load-peak/`. The Linux guest
also booted interpreted with the changed runtime. In the base image
`uname -s` returned `Linux` and exited with status 0.

## Restoring a component's references to sibling functions

A component image restores each core's own tables before every core exists.
Once they all exist, it can install references to their functions. Each
installation used to publish the entire table to ETS. The new code collects
those slots by table and publishes each affected table once. The existing
bulk operations already do this for a core's own captured entries,
including packed and relocated function references, and for element
segment initialization.

**Gates set before measuring.** One store per affected table in the sibling
phase. For a tool call on the Python calculator, median paired time at most
0.75 of base using an image and at most 1.03 using a fresh instance, in both
orderings. The base was `570effe`, the change built in a separate checkout.
Mac mini, Apple M5 Pro, OTP 29.1.3, five-minute load average 3.84 to 5.20.
The baseline against itself passed the first null set. The ratios were
0.991 / 1.028 fresh and 1.008 / 1.012 restored.

The componentize-py 0.25.1 calculator was 18,320,057 bytes, SHA-256
`6e267eff9e82a17e5c95346a02d14a88ca4b88db6c00c75068f896b583c97f7e`.
`wasm_tools` at `d86ecdc` loads it first for fresh instances and then
with `snapshot => true`. Time the public call to `multiply(6, 7)`, checking
that every call returns 42. Each row uses six pairs per ordering and a
fresh emulator per side. Each launch warms up once and takes the median of
the next nine calls in each mode. Loading and capturing are outside the
timed call.

| Call | Base median | Change median | Change/base, base first / change first |
| --- | ---: | ---: | ---: |
| Fresh instance | 88.7 ms | 87.6 ms | 0.997 / 0.992 |
| Restored image | 326.6 ms | 72.4 ms | 0.220 / 0.221 |

In a separate traced launch, a restored call went from 5,756 calls to
`wasm_table:set/3` to two calls to `set_many/2`. Total calls to
`wasm_engine:table_put/2` fell by the same 5,754, from 7,065 to 1,311.
That total includes the whole tool call and shared global cell writes.

The regression fixture has two tables, each with two sibling slots. A full
restore went from eight table writes to six. Four create the tables and
lay their initial contents. The remaining two lay the sibling slots. Calls
through all four restored slots and an intervening local slot check the
values.

The individual pairs, trace counts, and drivers are in
`test/audit/raw/restore-table-writes/`. To reproduce, set `TOOLS` to a
compiled erlang_wasm_tools checkout and `CALCULATOR` to the absolute path
of the Python component. From the changed runtime's repository root:

```sh
out=$(mktemp -d)
raw="$PWD/test/audit/raw/restore-table-writes"
mkdir -p "$out/base" "$out/lib" "$out/change"
git archive 570effe | tar -xf - -C "$out/base"
(cd "$out/base" && rebar3 compile)
rebar3 compile
for app in h1 h2 wasm
do
    ln -s "$out/base/_build/default/lib/$app" "$out/lib/$app"
done
ln -s "$TOOLS/_build/default/lib/wasm_tools" "$out/lib/wasm_tools"
cp _build/default/lib/wasm/ebin/wasm_snapshot.beam "$out/change/"
cp _build/default/lib/wasm/ebin/wasm_table.beam "$out/change/"
erlc -o "$out" "$raw/restore_bench.erl" "$raw/restore_counts.erl"
(cd "$out" && python3 "$raw/pairs.py" "$CALCULATOR" > pairs.tsv)
```

## Eight-word stores into guest memory

A host callback writing an aligned SQLite page into guest memory went through
one Erlang loop call per eight bytes on `6021c70` (0.18.1). Matching eight
words at once still does one `atomics:put/3` per word. It reduces the time
spent matching and looping on runs of at least 64 bytes.

Mac mini, Apple M5 Pro, macOS arm64, OTP 29. Each side ran in its own warm
VM. Six paired trials alternated which side ran first. For the copy probe
each trial measured five batches of 2,000 writes through
`wasm:write_memory/3` and took the median after 150 warm-up writes.

| Bytes per write | Before, µs | After, µs |
| ---: | ---: | ---: |
| 4,096 | 2.95 | 2.55 |
| 8,192 | 5.84 | 5.11 |
| 16,384 | 11.68 | 10.26 |

The table shows medians across the six trials. For 16 KiB, the median paired
time ratios in the two orderings were 0.884 and 0.882. On the same compiled
SQLite 3.54.1 guest, no SQL workload reached the predeclared 5% improvement
in both orderings. Batched insert ratios were 0.984 and 0.982, and point
select ratios were 0.994 and 0.999. The reason to keep the change is the
measured host-to-guest write cost. The earlier CPython result is recorded in
`ATTEMPTS.md`, under "Eight words a clause".

[Individual copy and SQL measurements](raw/eight-word-stores/sqlite.csv)

A second run isolated the 16 KiB write in a fresh VM for each arm. The gate
was a paired median at or below 0.95 in both orderings. Six pairs per
ordering compared the baseline to itself first (0.983 and 0.994), then the
candidate to the baseline (0.899 and 0.899). The five-minute load average
was below 8 at both ends of each run.

[Fresh-VM pairs in execution order](raw/eight-word-stores/fresh-vms.csv)

## Dynamic indirect calls into guest-generated blocks (0.18.1)

Main and 0.18.1 were both `6021c70` at the start. In the Alpine apk sampler,
table resolution appeared in guest execution. On the synthetic kernel/block
round trip, 20 calls from the kernel to a block and 20 calls back to a
helper did 80 checked resolutions on that revision. Dynamic generated
dispatch looked up the target to decide whether to enter a local function,
discarded a foreign target, then resolved and type-checked the slot again.
Passing the checked callee to the existing crossing reduced the count to 40.
Each new instruction still reads its table. There is no target cache.
ABI 25 rebuilds old units. See [measurements and commands](raw/guest-crossing/README.md).

On an M4 Pro, OTP 29.1.3, the median time per 20,000 round trips moved from
15.80 to 12.93 ms at baseline quality and from 15.96 to 12.80 ms at full
quality. Paired change/base medians in AB and BA order were 0.817/0.823 and
0.810/0.806 respectively. Peak emulator RSS stayed within the 3% gate.
These are synthetic execution measurements. Four complete Alpine boots on
the M5 Pro verified shell, sort, OpenSSL AES-GCM and SHA-256, apk update and
installation of jq. The shell and sort timings changed direction across
orderings. The guest runs do not establish an application-wide speedup.

The same paired fixture on the M5 Pro took 14.36 to 11.98 ms at baseline
quality and 14.74 to 11.74 ms at full. Baseline quality passed the warm,
compile-wait and RSS gates. Full quality missed two gates: compile wait
was 1.078 in AB order, and peak RSS was 1.032 in BA order. A separate
trace placed most of the additional compiler time in OTP compile:forms.
[Mini comparison](raw/guest-crossing/mini-change.txt),
[phase trace](raw/guest-crossing/mini-full-phases.txt).

## Foreign indirect tail transfers (independent experiment against 0.18.1)

A call to a foreign return_call_indirect formerly made an ordinary nested
call, then returned. At max_depth 4 the million-hop control exhausted in
all three tiers. The experiment transfers control at the original depth
and releases each hop's lease before the next. Generated code can return
one transfer to the crossing loop. An ordinary local caller still receives
the function's regular result shape.

On the M5 Pro, one million alternating transfers completed in all tiers.
Baseline and full each counted 1,000,001 compiled entries. For 100,000
versus one million hops the sampled process memory was 88,848 bytes at
both lengths in the interpreter and 143,416 bytes at both lengths in
generated code. Maximum sampled stack was 98 words interpreted and at
most 145 words compiled. Checkpoint, handler, replacement, fuel and
mixed-tier cases are in wasm_tailcall_SUITE. The timing comparison is
synthetic; there is no guest chaining recommendation.
[Commands and measurements](raw/guest-tail/README.md).

The final QuickJS interpreter control on the M5 Pro passed its null and
no-slowdown gates. Across six pairs per ordering, the largest median
change/base ratio among the three realbench rounds was 1.012 in AB and
0.999 in BA. [Null](raw/guest-tail/null-final-1.txt) and
[comparison](raw/guest-tail/change-final.txt).

On the combined branch, the M5 Pro booted Linux with a kernel that emits
calls between translated blocks. The guest verified shell, sort, AES-GCM
and SHA-256 with chaining on and off. The diagnostic counted 800,797
foreign block-to-block tail transfers with chaining on and zero with it
off. [Kernel and counter details](raw/guest-tail/README.md#combined-runtime-on-a-linux-guest).

## Sharing a small module's lowered functions

An embedder that runs each request in a fresh process used to translate a
small cached module to interpreter instructions again on every request.
On an M5 Pro Mac mini with OTP 29.1.3, the cache now pays that cost once
at load for the default fused instructions. Each instance still owns its
imports and state. Unfused instances keep their process-local cache.

| Fresh-process request, µs | Merged main (24b49d5) | Prepared at load | Paired ratios AB / BA |
| --- | ---: | ---: | ---: |
| 25 core functions | 20.46 | 5.25 | 0.256 / 0.256 |
| 200 core functions | 113.81 | 5.58 | 0.049 / 0.049 |
| wasm_tools calculator add | 190.46 | 98.00 | 0.514 / 0.513 |
| wasm_tools data_transform normalize | 666.76 | 188.10 | 0.281 / 0.286 |

Each core request spawns a process, instantiates, calls and destroys.
The component rows use wasm_tools 0.3.0's public call. Each fresh VM took
the median of 2,000 requests after 300 warm-ups. Each row summarizes
twelve pairs, six in each order. Five-minute load ranged from 0.71 to
1.31, including repeat controls. The calculator baseline had a second
timing cluster near 209 µs in all three control sets. Its row is an
observation. Both core fixtures and data_transform passed the timing gates.

| Core functions | Cold load, µs before / after | First request, µs before / after | Cache bytes before / after |
| ---: | ---: | ---: | ---: |
| 25 | 316.56 / 347.77 | 36.94 / 15.69 | 46,368 / 63,992 |
| 200 | 891.02 / 1,078.27 | 138.19 / 16.81 | 364,168 / 504,992 |

Loading and keeping a module that is never called costs more. Including
the first request, the median added cost was recovered within two further
requests in both orderings. The cache's byte budget includes the table.
Publication on first use also sped up warm requests, but its first
25-function request took 214 µs and it retained a second copy of shared
source in a separate literal. It missed the ten-request payback gate.
[Protocol, raw data, alternative and commands](raw/small-module-ir/README.md).

## A continuation that takes only live locals (2026-12-05)

**The question.** A continuation took every local its block, loop or `if`
writes. unkernel_beam's kernel has an instruction loop of 80 locals,
`kw_run`, and each of its joins passed 75 to 80 values, through the stack,
since every `atomics` call in between clobbers the registers: 54.3% of its
340,729 BEAM instructions were moves. A backward liveness pass over its IR
counted a median of 28 locals live after a memory access. `carries/1` now
gives each construct the written locals that are live where its
continuation starts, a loop one list for its head and one for what follows
it, and the call depth is closed over. Does that pay on the kernel, and
does it cost anything where functions are small?

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3; G3 on a MacBook Pro,
Apple M2. `base` is `main` (`c02915c`, 0.19.0), `null` a second copy of it.
Gates were written first (`raw/live-locals/gates.md`). A fresh emulator per
run, orderings interleaved, the 5-minute load 1.2 to 2.5 on the mini and
2.5 to 4.5 on the second host.

| gate | measure | first / second ordering | base | change | pass |
| --- | --- | --- | ---: | ---: | --- |
| N0 | QuickJS `realbench`, compiled, null against base | 1.002 / 0.992 | 47.35 ms | 47.20 ms | readable |
| G1 | QuickJS `realbench`, compiled | 0.892 / 0.903 | 47.2 ms | 42.2 ms | **at most 1.03, passes** |
| G2 | SQLite point select, hot set from each arm's code cache | 0.977 / 0.964 | 101.1 µs | 98.1 µs | **at most 1.03, passes** |
| G3 | SQLite hot set's compile, no cache, second host | 0.862 / 0.868 | 344.9 s | 298.1 s | **at most 1.10, passes** |
| G4 | the compiled fixture's `f` | 1.003 / 0.985 | 33.4 ms | 33.3 ms | **at most 1.03, passes** |
| G5 | the kernel's 329-function unit file | | 16,321,989 bytes | 14,727,021 bytes | **not larger, passes** |
| U1 | the kernel's offline apk lookup, later lookups, three pairs | 0.764 (0.752 to 0.778) | 35.5 to 37.1 s | 27.3 to 27.9 s | **at least 15% faster, passes** |

R1, `kw_run` alone: the median continuation arity went from 78 to 27, its
BEAM instructions from 340,729 to 250,461, and the share of moves among
them from 54.3% to 39.6%. The fixture's compile, not gated, took 0.961 /
0.965 of the time. The first lookup of a run, which also loads the index,
went from 40.0 to 41.7 s to 31.9 to 32.5 s.

**What it says.** A function with many locals passes a third of what it
did and runs a quarter faster; QuickJS, whose functions are small, gains a
tenth, and nothing got slower. The compile is faster too, because there is
less to compile. Raw files: `raw/live-locals/` (`gates.md`, `results.txt`,
`sweeps/`).

## i64 operations that keep a small value small (2026-12-05)

**The question.** `wrap(64, _)` and `uns(64, _)` mask with literals of 64
bits, past the 60 of a BEAM immediate, so an operation that uses one is
bignum work however small its value. Five places used one where the value
is already in range or a mask of 59 bits does: a load of 1, 2 or 4 bytes
into an i64, a product or shift known to fit an immediate, the four
unsigned i64 comparisons, and `i64.shr_u` by a constant of 5 or more. With
them gone, how much of the 30.5% of the kernel's apk lookup that the
big-integer helpers took was the generator's own doing?

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3; G3 on a MacBook Pro,
Apple M2. `base` is the change before it (`perf/live-continuation-locals`).
Gates were written first (`raw/i64-small/gates.md`); G1 to G3 share their
sweeps with that change's gates. A fresh emulator per run, the 5-minute
load 1.3 to 2.0 on the mini.

| gate | measure | first / second ordering | base | change | pass |
| --- | --- | --- | ---: | ---: | --- |
| G1 | QuickJS `realbench`, compiled | 0.924 / 0.913 | 42.2 ms | 38.85 ms | **at most 1.03, passes** |
| G2 | SQLite point select | 0.983 / 0.994 | 98.1 µs | 97.1 µs | **at most 1.03, passes** |
| G3 | SQLite hot set's compile, second host | 0.995 / 1.008 | 298.1 s | 298.6 s | **at most 1.05, passes** |
| P1 | `perinstr`, each of the five on a value that fits 60 bits | see below | | | **faster in every run: not met as written** |
| P2 | `perinstr`, `i64.shr_u` by 1 and by a variable count, the signed comparisons | every range overlaps | | | **within 5%, passes** |
| R1 | the kernel's offline apk lookup, later lookups, three pairs | 0.817 (0.803 to 0.835) | 28.1 to 28.7 s | 22.9 to 23.5 s | reported |

P1, nanoseconds a snippet, lowest to highest of three emulators a side:

| snippet | base | change | |
| --- | ---: | ---: | --- |
| `i64.load8_u`, summed | 17.66 to 17.79 | 4.34 to 4.41 | faster in every run |
| `i64.load32_u`, summed | 17.72 to 17.81 | 4.41 to 4.45 | faster in every run |
| `i64.load32_s`, summed | 24.66 to 25.16 | 4.58 to 4.66 | faster in every run |
| `i64.mul`, small | 0.67 to 0.70 | 0.39 to 0.58 | faster in every run |
| `i64.shl`, small | 0.50 to 0.59 | 0.47 to 0.57 | overlaps |
| `i64.lt_u`, small | 0.44 | 0.44 | the same |
| `i64.lt_u`, a value read from memory | 10.41 to 10.52 | 4.18 to 4.20 | faster in every run |
| `i64.ge_u`, a value read from memory | 10.55 to 10.67 | 4.08 to 4.11 | faster in every run |
| `i64.shr_u` by 47, small | 8.08 to 8.18 | 0.92 to 1.27 | faster in every run |
| `i64.shr_u` by 47, a value read from memory | 10.23 to 10.69 | 3.96 | faster in every run |
| `i64.lt_u`, `i64.ge_u`, high bit set, constants | 0.30 to 0.36 | 0.43 to 0.44 | slower in every run, by 0.1 ns |

The gate asked for every one of the five to be faster in every run, and
two rows are not. `i64.shl` on a small constant overlaps: the compiler had
already folded most of it. The unsigned comparisons of two constants are
the same or 0.1 ns slower, because a comparison of constants was folded
before and a branch on the sign is not. On a value the compiler cannot see,
which is what a guest compares, they are 2.5 times faster. The rows from
memory were added after the first read for that reason, and were not what
the gate named.

R1: the big-integer helpers' share of a native sample of a later lookup
went from 36.3% to 29.7%, and generated code's from 43.5% to 53.8%.

**What it says.** The kernel's lookup is 18% faster and QuickJS 8%, with
no cost to compile time. What is left in the helpers is arithmetic on
values that do not fit 60 bits. Raw files: `raw/i64-small/` (`gates.md`,
`results.txt`, `jobs/`).

## A memory whose bytes a NIF holds (2026-12-05)

**The question.** A memory is `atomics` arrays of 64-bit words. A word at
or past 2^59 is a bignum on the BEAM, so a guest that works on 64-bit
values pays big-integer arithmetic on its accesses, and compiled code
carries six values of translation cache for memory 0 through every join.
After the two changes above, unkernel_beam's offline apk lookup still had
31% of its time in the big-integer helpers. The `native` kind keeps a
memory's bytes in a region the optional `wasm_mem_nif` library maps, where
a load or a store is one call. A NIF call costs more than an `atomics`
call. Does a guest of 64-bit values win anyway, and does a guest that does
not ask for the kind pay anything?

**Go or no-go, before wiring.** `bench/paths/nifmem.erl`, the Mac mini,
three fresh emulators, nanoseconds an access with the loop's 0.7 in:

| access | `atomics`, small words | `atomics`, high-bit words | NIF |
| --- | ---: | ---: | ---: |
| a call that does nothing | 4.2 (`get`) | | 4.8 to 5.1 |
| i32 load | 4.3 to 4.4 | 11.5 to 11.6 | 7.4 to 7.8 |
| i8 load | 4.5 | 11.4 to 11.5 | 7.3 |
| i32 store | 8.4 | 32 | 7.6 to 8.0 |
| i8 store | 8.7 | 47 | 7.8 to 8.0 |

As expected: a loss on a load of a small word, a win on every store and on
any word with its high bits set. Raising on out of bounds against answering
`oob`, and reading the size with acquire against relaxed order, made no
difference that could be measured. It went ahead on that.

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3. Gates were set with
the request for the kind (`raw/native-memory/gates.md`). A fresh emulator
per run, orderings interleaved, the 5-minute load 1.2 to 1.8.

| gate | measure | first / second ordering | base | change | pass |
| --- | --- | --- | ---: | ---: | --- |
| U | the kernel's lookup, later lookups, a native guest memory against an ordinary one, same tree and stage, three pairs | 0.903 (0.902 to 0.905) | 22.5 to 22.8 s | 20.3 to 20.6 s | **at least 10% faster: 9.7%, fails** |
| H | big-integer helpers, share of a native sample | | 30.8% | 24.2% | **lower, passes** |
| M | peak resident size, the 512 MiB guest | | 1,146 to 1,171 MB | 594 to 599 MB | **not higher, passes** |
| Q | QuickJS on an ordinary memory, compiled, this branch against the one before | 0.992 / 0.977 | 39.3 ms | 39.0 ms | **at most 1.03, passes** |
| Q | the same, interpreted | 1.002 / 1.006 | 1,248 ms | 1,255 ms | **at most 1.03, passes** |
| S | SQLite's point select on an ordinary memory | 1.009 / 1.009 | 96.3 µs | 97.8 µs | **at most 1.03, passes** |

The first lookup of a run went from 27.0 to 27.4 s to 23.3 to 23.6 s. The
kernel's unit for a native memory is 6,639,002 bytes against 14,680,590:
no cache carried, and no inline word arithmetic at each access. In the
sample of the native run, 32% of the time is the machinery of the NIF
calls themselves, which is what the next entry goes after.

U asked for 10% and the kind gives 9.7%. It is reported as failed and was
not moved; the maintainer took the kind for what it gives with half the
memory. The 32-bit `atomics` slots built to be compared with it were 14%
slower than the default on the same lookup (`ATTEMPTS.md`, "32-bit slots as
an opt-in kind").

**What it says.** For a guest of 64-bit values with a large memory the
native kind is a tenth faster and half the size. A guest that does not ask
for it pays nothing that can be measured. A guest of small 32-bit values
should not ask: its loads would cost more. Raw files:
`raw/native-memory/` (`gates.md`, `results.txt`, `jobs/`).
## Two i64 loads in one call (2026-12-05)

**The question.** On a `native` memory a load or a store is one call of
`wasm_mem_nif`. A call costs about 6.6 ns whatever it reads, 4.1 of them
the call itself (`bench/paths/nifmem.erl`), and a native sample of
unkernel_beam's offline apk lookup has 32% of its time in that machinery.
One lookup makes 1,197 million calls, 64% of them `ld64s`. Does making two
loads with one call pay, and how many loads can be paired?

**Counted first.** A measurement copy of the generator marked the second
load of every pair one call could take: two `i64.load`s with no memory
access, call, control or trapping instruction between them, no global
written, and the first result not taken before the second load. 132.5
million marks in a lookup, 11.1% of the calls. Two loads in a row with only
arithmetic between, the looser count made first, would have promised
twice that: in `kw_run` 47% of the `i64.load`s are in such a pair and 23% in
one that qualifies, because the first result is usually used first.
`raw/load-pair/counts/` has the counts and what was left out for coming
under 2% (`ATTEMPTS.md`, "Fewer calls of the memory library").

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3. Gates were written
before any code (`raw/load-pair/gates.md`). They name as base the native
memory with a change to continuations merged in, because the two were
built together. That change is proposed apart, as a follow-up, so the
lookup was measured again on the native memory alone, which is what this
change stands on: both are below. A fresh emulator per run, three pairs an
ordering, the 5-minute load 1.2 to 1.6.

| gate | measure | first / second ordering | base | change | pass |
| --- | --- | --- | ---: | ---: | --- |
| B-U | the kernel's lookup, later lookups, on the native memory alone | 0.972 / 0.966 | 20.94 s | 20.35 s | **at most 0.985, passes** |
| | the same on the base the gate names | 0.973 / 0.974 | 20.43 s | 19.87 s | passes there too |
| B-R | calls of `wasm_mem_nif` in a later lookup, on the base the gate names | | 1,195.7 million | 1,063.0 million | **11.1% fewer; at least 10%, passes** |
| B-C | QuickJS's hot-set unit for an ordinary memory, 223 functions | | 11,430,896 bytes | the same bytes with the ABI number held equal | **passes, see below** |
| B-S | AddressSanitizer and UndefinedBehaviorSanitizer over the suites that reach the call | | | no report | ThreadSanitizer runs in CI only |
| B-T | both tiers against the interpreter at each boundary, eight deliberate faults each caught first | | | all agree | **passes** |
| End | the native memory with both changes against it alone | 0.958 / 0.954 | 20.81 s | 19.87 s | **at most 0.95, fails** |

`ld64s_2` was called 132.5 million times in the lookup, the number the
marking predicted. B-C as written asked for the same bytes; the unit holds
the ABI number, which this change moves, so the bytes differ in that number
and nowhere else: built with the number held at the base's, the unit is
byte for byte the base's.

The end gate was set for the two changes together. The change to
continuations gave 0.986 / 0.981 where its own gate asked for 0.97, and the
two together miss 0.95 by under half a point. It is reported as failed and
was not moved.

**What it says.** One call in nine goes, and the lookup takes 3% less.
What is left of the calls is single loads and stores whose order is fixed
by what lies between them. Raw files: `raw/load-pair/` (`gates.md`,
`results.txt`, `uk.py`, `jobs/`, `counts/`).

## A continuation put where its one call is (2026-12-05)

**The question.** The code after a block, a loop or an `if` is a function of
the module, and every way out of the construct calls it with the values
that are live. Entering one that calls into memory costs a frame of its own
with every live value saved again: with 25 values live, 4.0 ns more than
the same code in line (`bench/paths/nifmem.erl`, "join after an if"). One
later lookup of unkernel_beam's offline apk search enters a continuation
839 million times, and 255 million of those entries, 30.5%, are of one with
a single call in Core. `lift/1` now puts the body of such a continuation
where its call is. The estimate was 0.8 s of a 20.4 s lookup. Does it give
that, and what does it cost to compile?

**The setting.** A function the OTP compiler is handed costs it more than
in proportion to its size, so the pass has a cap on a continuation and a
budget for a function, in Core nodes. Three settings were measured on the
compile gates alone, before any run-time number was read
(`raw/single-site/gates.md` has the grid and the choice):

| gate | none | wide: 2,048 and 8,192 | narrow: 512 and 2,048 |
| --- | --- | --- | --- |
| A-G3, QuickJS's hot set (base 106.1 s) | 1.065 / 1.070, fails | 1.015 / 1.014 | 1.004 / 1.010 |
| A-G3, SQLite's hot set, second host (base 298.9 s) | 1.045 / 1.039 | 0.989 / 0.975 | 0.990 / 0.980 |
| A-G4, the fixture's compile, second run, null 0.997 / 1.003 | 1.001 / 0.996 | 1.001 / 1.000 | 1.006 / 1.004 |
| A-G6, peak resident size, the kernel's unit build | 1.009 / 1.008 | 1.018 / 1.015 | 0.981 / 1.018 |
| A-G6, the same, QuickJS's hot set | 0.957 / 0.973 | 0.970 / 0.986 | 0.964 / 0.982 |

`wide` is the least limited setting that passes, and is what ships. A-G4's
first run, five pairs an ordering and no null, read 0.991 / 1.126 for it:
the fixture's Core is the same on every arm and its compile time has two
modes, base included, so it was measured again with a null and fifteen
pairs.

**Measured, at the wide setting.** The Mac mini, Apple M5 Pro, OTP 29.1.3.
`base` is `perf/i64-small-values` for QuickJS and SQLite, and the native
memory (`mem/native-bytes`) for the kernel, the change merged in. A fresh
emulator per run, the 5-minute load 1.3 to 1.8.

| gate | measure | first / second ordering | base | change | pass |
| --- | --- | --- | ---: | ---: | --- |
| N0 | QuickJS `realbench`, compiled, null against base | 1.003 / 1.010 | 38.85 ms | 39.15 ms | readable |
| A-U (the claim) | the kernel's lookup on a native memory, later lookups, three pairs an ordering | 0.986 / 0.981 | 20.81 s | 20.43 s | **at most 0.97: fails** |
| A-R | continuation entries in a later lookup | | 836.9 million | 727.7 million | **13.0% fewer; at least 20%: fails** |
| A-G1 | QuickJS `realbench`, compiled | 0.997 / 0.985 | 38.85 ms | 38.50 ms | **at most 1.03, passes** |
| A-G2 | SQLite's point select | 0.980 / 0.977 | 97.05 µs | 94.81 µs | **at most 1.03, passes** |
| A-G5 | the kernel's 329-function unit, ordinary memory | 0.968 | 14,680,589 bytes | 14,207,713 bytes | **at most 1.02, passes** |

**The claim is not met.** The gates asked for 3% on the kernel's lookup and
a fifth of the entries gone; the change gives 1.4 to 1.9% and an eighth.
Neither mark was moved. The estimate held for each entry that went: 109
million entries at about 3 ns is the 0.33 s measured. What it did not
foresee is the cap. At the wide setting 3,067 of the kernel's 3,516
continuations with one call are put in place, 87% of them, and they carry
43% of those entries: the ones entered most are the large ones the cap
leaves functions. With no limit 3,426 are put in place, and QuickJS's hot
set then takes 6.5 to 7% longer to compile, which A-G3 does not allow.

**What it says.** A small gain everywhere it was measured, about 2% on the
kernel and on SQLite and up to 1.5% on QuickJS, a kernel unit 3% smaller,
SQLite's hot set compiled 1 to 2.5% sooner and QuickJS's 1.5% later. It was
kept on that, as its own change, with the claim it was built on reported as
missed. Getting the rest needs a way to put a large continuation in place
without the compiler paying for the size of the function it lands in. Raw
files: `raw/single-site/` (`gates.md`, `results.txt`, `sweeps/`).

## A guest thread's process

A component guest built with cooperative threads runs each thread in a
process of its own, and that process starts with a copy of the guest's core
instances. A copy between processes keeps no sharing. Some functions in the
cores' tables held a whole instance, so each of them copied it again: on
beam.wasm, 70,316 words of instances flattened to 234 million, and each of
its seven threads started with a 137,319,567-word heap. The functions now
name the instance by id, and a thread also takes the heap floor and ceiling
of the process that runs the guest.

One beam.wasm boot to its first `-eval` per fresh emulator, on the M5 Pro
Mac mini with OTP 29.1.3, five-minute load 1.2 to 2.6, three rounds with the
order rotated:

| build | floor of the caller, words | boot, s | thread heap at start, words | node peak |
| --- | ---: | --- | ---: | ---: |
| main (`66f00b8`) | none | 53.5, 53.5, 50.5 | 137,319,567 | 11.7 to 15.7 GB |
| instances named by id | none | 54.4, 54.0, 53.5 | 196,650 | 189 MB |
| and the caller's floor | 4,000,000 | 19.5, 19.6, 19.6 | 4,298,223 | 515 to 517 MB |

Without a floor the boot takes about as long as on main: paired ratios
1.017, 1.008 and 1.059, median 1.017, against a gate of 1.03. The same
comparison on 0.19.0's code (`c02915c`) failed that gate at 1.039: the copy
had given each thread a heap large enough that it seldom collected, and with
the realloc closures fixed alone, threads started at 12.8 million words and
the boot sat between the two. A floor is what makes it fast: give a threaded
guest's caller one, see `docs/tuning.md`.
[Protocol, raw data and commands](raw/guest-threads/README.md).

## Which functions any process ran

`wasm_jit:executed_functions/1` reads a record each cached module keeps of
the functions any process has lowered, one `atomics` slot per function,
set the first time a process lowers one. It adds a `persistent_term` read
and, at most once per function, an `atomics` write to the path that lowers a
function on its first call in a process, which a fresh-process request
takes for every function it runs. For beam.wasm's 11,284 functions the
record is 90 KB beside the cached module.

Gates written before measuring, each at most 1.02 on the median of the
paired ratios in each ordering, after a null set in 0.95 to 1.05: base
`65a8a67` against change `4c3e571` (the same code rebased as `673399e`),
the M5 Pro Mac mini, OTP 29.1.3, load 1.4 to 1.8, a fresh VM per run, six
pairs per ordering.

| gate | null | change / base | base | change |
| --- | --- | --- | ---: | ---: |
| R1 `requestbench steady qjs interp`, median request | 1.001 / 1.003 | **1.005 / 1.005** | 9.32 ms | 9.35 ms |
| R2 `requestbench steady py interp`, median request | 0.998 / 0.998 | **1.001 / 1.002** | 17.34 ms | 17.36 ms |
| S1 SQLite, a new guest's p99 (`wasm_sqlite_trace`) | 0.992 / 0.988 | **1.008 / 0.988** | 128.5 us | 127.0 us |
| Q1 `realbench qjs off`, median of its rounds | 1.004 / 0.979 | **0.995 / 0.950** | 1273 ms | 1263 ms |

All four pass. Q1 is bimodal on this machine, about 1240 or 1340 ms on
either build: its first null set failed at 1.059 in one ordering and the
second passed. Every Q1 run of the change set, in order, base first then
change first, in ms:

| ordering | first | second |
| --- | --- | --- |
| base, change | 1261.5, 1413.1, 1230.4, 1269.1, 1251.7, 1253.4 | 1348.7, 1344.8, 1351.1, 1229.0, 1239.0, 1253.3 |
| change, base | 1255.8, 1350.0, 1245.4, 1252.7, 1270.6, 1350.1 | 1277.7, 1798.9, 1360.9, 1366.3, 1260.5, 1340.5 |

Five of the twelve runs of each side fell in the slower mode.
[Driver, gates and every pair](raw/executed-functions/README.md).

## A native memory under QuickJS and SQLite (2026-12-08)

**The question.** The memory and tuning pages told the reader that a guest
of 32-bit values, such as QuickJS or SQLite, gains nothing from a `native`
memory: a call into the library costs more than an access to a small word.
That was reasoned from single accesses ("A memory whose bytes a NIF holds"),
never measured on either guest. A screen for another question measured the
opposite. Does it hold under the protocol?

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3, `main` at bcddb7d.
Gates were written before measuring (`raw/native-32bit/gates.md`). Each
guest's hot-set unit was built once for each kind with `wasm:precompile/2`
(QuickJS: the 223 functions realbench's tier compiles; SQLite: the 382 the
bench's tier compiles) and preloaded in every run. A fresh emulator per run,
six pairs per ordering, a null set of the default kind against itself
first, the 5-minute load 0.98 to 1.44. A ratio is native over default.

| gate | measure | null | first / second ordering | default | native | pass |
| --- | --- | --- | --- | ---: | ---: | --- |
| N-Q | QuickJS realbench's script, compiled, minimum of 20 `_start`s | 1.002 / 0.997 | 0.697 / 0.699 | 41.3 ms | 28.8 ms | **at most 0.95, passes** |
| N-S | wasm_sqlite point select, minimum of five rounds of 5,000 | 1.000 / 1.006 | 0.661 / 0.663 | 74.2 us | 49.2 us | **at most 0.95, passes** |
| N-I | QuickJS realbench's script, interpreted, minimum of three | 0.991 / 0.990 | 0.450 / 0.450 | 2.95 s | 1.33 s | reported, no mark |

Every pair of every set is in `raw/native-32bit/results.txt`; the twelve
pairs of N-Q fall between 0.690 and 0.708, those of N-S between 0.657 and
0.672. The interpreted runs had no heap floor, where realbench gives one
and measures the default kind at about 1.25 s, so N-I says how the two
kinds collect without a floor and not what an embedder with one sees. The
pages claim only the compiled results.

**What it says.** For both guests the reasoning was wrong: compiled from a
unit built for the kind, QuickJS takes 0.70 of the time and SQLite 0.66 of
it on a `native` memory. `docs/memory.md` and `docs/tuning.md` now say so.
Not measured here: resident memory, and any other 32-bit guest. Raw files:
`raw/native-32bit/` (`gates.md`, `results.txt`, `jobs/`).

## A memory the module fixes, reached without the cache (2026-12-08)

**The question.** Compiled code reaches memory 0 of the default kind
through a translation cache of six values, two entries of a block, its
array and where it starts, and every continuation carries the six. A memory
whose layout cannot change is one array for its whole life: its type fixes
its size ("A memory that cannot grow is one array"), or the module keeps it
to itself, starts within one chunk and never grows it. For such a memory
the cache only adds work: the six values on every jump, a tag compare on
every access, and a miss on the first access of every call. What does
reaching it without the cache give, and what does it cost?

**What changed.** For such a memory, decided when the unit is built
(`wasm_jit`, `single_chunk/1`; the module's bodies are read for
`memory.grow` only when the memory is private and small), a function binds
the array and how far it reaches once on entry, and each access is one
bounds test against that. What the array does not cover, a restored
memory's image, pages grown during the call, an access out of bounds, goes
to an out-of-line function per shape of access that reads an image in
place, as the miss functions do. A first version sent those accesses to
`wasm_exec` instead: a restored instance's untouched-page reads then left
generated code 672 times where they leave it 180, and that version was not
kept. Units for any other memory are unchanged. `ABI` 33.

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3. Gates were written
before measuring (`raw/fixed-memory-no-cache/gates.md`). `base` is `main`
at 530f9b8, `change` this branch with the ABI number held at the base's. A
fresh emulator per run, six pairs per ordering, a null set first, the
5-minute load 1.24 to 1.46. A ratio is change over base.

| gate | measure | null | first / second ordering | base | change | pass |
| --- | --- | --- | --- | ---: | ---: | --- |
| F-U | `gap.erl` sieve, compiled, per element | 1.004 / 1.004 | 0.797 / 0.781 | 51.8 ns | 40.6 ns | **at most 0.95, passes** |
| F-R | `gap.erl` rmw, compiled, per byte | 0.996 / 1.004 | 0.970 / 0.972 | 58.5 ns | 56.6 ns | **at most 1.03, passes** |
| F-P | pdp11_beam's W1 (boot, `ls /`, halt) from its unit, each run equal to the reference | 1.003 / 0.992 | 0.793 / 0.804 | 10.55 s | 8.39 s | **at most 1.03, passes** |
| F-W | QuickJS, SQLite, the kernel and a CPython subset, both qualities | | | | the same bytes | **passes** |
| F-S | unit bytes: pdp11_beam, sieve, rmw | | 0.645, 0.781, 0.782 | 9.93 MB (pdp11) | 6.41 MB | **at most 1.02, passes** |
| F-C | `wasm:precompile/2` of pdp11_beam's unit, three pairs an ordering | | 0.621 / 0.619 | 71.4 s | 44.3 s | **at most 1.03, passes** |
| F-H | peak resident size of those runs | | 0.757 / 0.796 | 6,315 MB | 4,780 to 5,239 MB | **at most 1.03, passes** |
| F-T | every access against the interpreter at both qualities, at the end of memory, out of bounds, across a word, over a restored image of one and two pages, on a memory that grows during and between calls; five deliberate faults, each caught by its own case first | | | | all agree | **passes** |

**What it says.** A guest whose memory is fixed runs a fifth faster from
code that compiles in two thirds of the time into two thirds of the bytes:
pdp11_beam's boot, an emulator with a 16 MiB memory, went from 10.55 to
8.39 s. Toolchains export the memory they give a program, so QuickJS,
SQLite, CPython and the kernel build the same units as before and gain
nothing. Raw files: `raw/fixed-memory-no-cache/` (`gates.md`,
`results.txt`, `jobs/`, and `screen/` for the counts that chose it).

## A unit built from what requests run, on SQLite (2026-12-09)

**The question.** A unit built from `wasm_jit:executed_functions/1` holds
every function that ran since the module was loaded. For wasm_sqlite that
is opening the database, creating the table and filling it as well as the
point selects a worker then serves: 382 functions. Built only from the
functions the selects enter, is the unit cheaper to build and as fast to
serve?

**The sets.** The 382 come from the 0.21.0 screen ("Types and calls in
generated code: the 0.21.0 screen" in `ATTEMPTS.md`), which also counted
the entries of every compiled function over 5,000 point selects. 266 of
the 382 were never entered there, 43.7% of the unit's instructions: they
are setup. The other 116 are the request set.

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3, on the screen's tree
(erlang_wasm 0.21.0 with wasm_storage), default memory, quality `full`.
Gates were written before the first run (`raw/inferred-profiles/step2b/
gates.md`). Each run is a fresh emulator; the 5-minute load stayed between
1.4 and 1.9. A warm launch preloads one unit, opens, fills 10,000 rows,
runs 5,000 selects untimed, then five rounds of 5,000; its figure is its
fastest round. A ratio is the request set over the full set.

| gate | measure | first / second ordering | full | request set | pass |
| --- | --- | --- | ---: | ---: | --- |
| null | the full unit against itself, three pairs an ordering | 0.994 / 1.007 | | | **within 0.98 to 1.02, passes** |
| C2b | `wasm:precompile/2`, two pairs an ordering | 0.526 / 0.522 | 197 to 200 s | 103 to 104 s | **at most 0.70, passes** |
| W2b | a point select, three pairs an ordering | 1.007 / 0.998 | 73.5 to 75.2 us | 74.4 to 75.3 us | **at most 1.02, passes** |
| | unit bytes | 0.563 | 20.6 MB | 11.6 MB | |

**What it says.** For a worker whose requests run a small part of what its
setup runs, a unit built from the requests builds in half the time into a
little over half the bytes and serves them as fast. The saving is the share
of the unit's code that only setup enters, not the share of functions:
the 116 functions hold 56.3% of the instructions, and the bytes and the
build time follow that.

Setup then runs partly interpreted. Over a whole launch (open, fill,
10,000 selects) the request set counted 31,621 entries back into compiled
code from the interpreter against 20,005 for the full set; the extra ones
were not split between setup and selects, and the timed rounds put the
request set within 1% of the full set. What runs once per worker is
cheap to leave out; what runs on every request is not, as QuickJS's
parser showed ("Leaving hand-picked functions out of QuickJS's compiled
set").

Not a change to the runtime: nothing records which functions a request
enters today. Raw files: `raw/inferred-profiles/step2b/` (`gates.md`,
`drive.sh`, `build.escript`, `drive.log`, `results.txt`, `counts.txt`,
`full.hot`, `req.hot`).

## Recording only what requests run: `wasm_jit:mark/1` (2026-12-09)

**The question.** The previous entry built SQLite's request set by hand,
from counts. Can the runtime record it, so an embedder marks the end of
setup and asks what ran after, at no cost to a call?

**The change.** The module's record of what ran gets one more slot, the
mark, starting at 1. A function's slot holds the newest mark it ran under,
written the first time a process lowers it, as before.
`wasm_jit:mark/1` moves the mark, and `executed_functions/2` with
`#{since => Mark}` lists the slots at that mark or newer. A worker that
keeps one instance has already called its request functions during setup,
so at its next outermost interpreted call after a mark, it sets aside the
bodies it holds. Its next call of each one takes the body back and records
it, without lowering it again or queuing it for publishing.
`wasm_exec` is not touched. The check sits in `wasm:invoke_at/6`: one
comparison of an instance field with `undefined` for a module that keeps
no record.

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3. Gates were written
before each run (`raw/inferred-profiles/step3a/gates.md`). Each timed run
is a fresh emulator, base and change interleaved in both orderings.

| gate | measure | result | pass |
| --- | --- | --- | --- |
| S3a | wasm_sqlite, tier off: open, fill 10,000 rows, 5,000 selects, mark, 5,000 selects; the set since the mark against the previous entry's 116 | equal, nothing missing, nothing extra, on the scratch tree and on the PR tree | **passes** |
| S3a control | the same with the set-aside switched off | nothing recorded since the mark | **fails, as it must** |
| P3a | shared-body generations and bytes queued for publishing, at the mark and after the selects | unchanged: 4 generations, the same 103 bodies (540 KB) pending | **passes** |
| F3a | QuickJS, a fresh instance per run: functions since load, and since a mark after the first run | 223 and 223 | reported |
| Q3a | an interpreted point select, change over base, three pairs an ordering, PR tree | null 1.006 / 1.005; 1.002 / 1.006, about 900 us | **at most 1.02, passes** |
| K3a | `wasm:call/3` of a one-function module, about 165 ns, fifteen pairs an ordering, fastest of 20 rounds a launch | null 0.985 / 0.976; change 1.014 / 0.998 | **null outside 0.99 to 1.01: below resolution** |

**What it says.** The mark gives the request set exactly, for a worker
that keeps one instance as well as for one that takes a fresh instance per
request. For QuickJS run fresh each time, it does not shrink the list:
every run repeats its whole startup. On the smallest call, launches spread
by about 15% and the null could not be held within 1%, with three pairs and
then with fifteen. So that cost is below what this instrument resolves.
The gates said in advance that the decision then rests on the code: one
field compared with `undefined`.

Raw files: `raw/inferred-profiles/step3a/` (`gates.md`, the escripts and
drivers, `results.txt`, and every log).

## Appending on OTP 29.2 (2026-12-09)

**The question.** OTP 29.2's compiler (10.0.9) disables its
destructive-update pass, for a security fix (OTP-20589, CVE-2026-133560).
Two loops here relied on it to append to a binary in place:
`wasm_memory:collect_run/4`, which builds what `load_bytes/3` returns, and
`wasm_snapshot_file:packed/4`, which packs a funcref table as it is
decoded. Two suites bounded their heap words and failed on 29.2 in CI.
What does 29.2 cost, is either loop worth rewriting, and what should the
suites bound instead?

**Arm.** `raw/otp-29.2-append/`: `measure.erl` counts heap words, the most
words live after any collection, and the bytes of the binaries a call
leaves on its process; `timing.erl` times the calls. The maintainer's
laptop, OTP 29.1.3 and 29.2, at a 5-minute load of 8 to 11. The counts
do not depend on load; the timings are one launch each, best of seven
rounds, unpaired, so read them as sizes, not as a gate.

| | 29.1.3 | 29.2 |
| --- | ---: | ---: |
| 4 KiB read, heap words (suite count) | 18 | 653 |
| 64 KiB read, heap words | 18 | 10,253 |
| 4 KiB read, bytes of binaries made | 5,056 | 5,056 |
| 20,000-slot decode, heap words | 1,400 | 101,395 |
| 20,000-slot decode, most words live | 660 | 653 |
| 4 KiB read | 2.8 to 2.9 us | 3.5 to 3.6 us |
| 64 KiB read | 41 to 43 us | 49 to 50 us |
| 20,000-slot decode | 249 to 256 us | 323 to 343 us |

**Rewrites tried on 29.2.** Eight words per append (with the pass turned
off on 29.1.3) was no faster than four: 3.5 and 50 to 52 us. Sixteen was
slower: 3.7 and 57 us. A binary comprehension per run was slower still,
4.2 and 76 us, and builds the list it walks. Both loops stay as they are:
the append is still amortised, since the binary grows where it is, and
each step leaves only a few words of garbage that dies at once.

**The suites now bound what the regressions cost, not what the pass
saved.** A read must make binaries under four times its length and heap
terms under a quarter of a word a byte; a read built by prepending, which
copies the run at every step, made 1,058,528 bytes and 4,102 words for 4
KiB, and each bound fails on it alone. A decode must keep under a quarter
of a word a slot live at every collection; one that builds the list first
kept 80,061 words live for 20,000 slots. Both suites pass on 29.1.3 and
29.2 with beams from each OTP's compiler, and fail on both broken builds
on both.

Raw files: `raw/otp-29.2-append/` (`README.md`, `results.txt`, the two
scripts and the patch of each variant).

Both loops were rewritten later, measured in "Reads built by a
comprehension (2026-12-12)".

## A CPython reactor unit built since a mark (2026-12-09)

**The question.** `wasm_jit:mark/1` leaves a guest's setup out of the list
`wasm:precompile/2` builds from. For `py_reactor.wasm` the setup is
CPython's start, which a worker runs once, in the capture, and never again.
How much smaller and quicker to build is a unit of what requests run since
a mark taken after the capture, and are requests as fast on it as on a unit
of everything that ran since the module was loaded?

**What runs** (`raw/inferred-profiles/cpython-mark/counts.txt`). With the
tier off, three requests of each shape: a `main(c)` adding one, and one that
imports `json` and groups and serialises 200 dictionaries. The module has
10,586 functions, 10,585 of which the tier can compile, and 4.5 MB of code.

| set | through `handle()` | with a fixed entry |
| --- | --- | --- |
| since load: the capture and the requests | 2,301 functions, 32.6% of the code | 2,305, 32.6% |
| since a mark after the capture | 1,000, 15.5% | 313, 5.6% |
| run by requests and not by the capture | 41 | 11 |

A worker's own compile already leaves the capture out:
`wasm_jit:wanted/2` asks `wasm_instance:executed/1`, which reads the
calling process's record only, and the capture runs in a process of its
own while each request restores a fresh runner. The mark matters for a
unit built ahead of time.

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3, `main` at 58c9548.
Gates were written before the run (`raw/inferred-profiles/cpython-mark/gates.md`).
Every run is a fresh emulator, started at a 5-minute load under 4.5 and
ended under 8; the load stayed between 1.3 and 1.8 and no pair was redone.
A timed run preloads the unit, starts a `wasm_python` worker with the tier
on, makes 20 requests, then times 50: its number is their median.

| gate | measure | result | pass |
| --- | --- | --- | --- |
| B-T, `handle()` | build time, since-mark list over since-load list, one build per ordering | 157.0 s / 367.6 s = 0.427, 157.7 s / 350.7 s = 0.450 | **at most 0.60, passes** |
| B-T, entry | the same | 53.1 s / 361.1 s = 0.147, 52.6 s / 357.9 s = 0.147 | **at most 0.30, passes** |
| B-S | unit bytes | 19.5 / 35.8 MB = 0.546; 7.3 / 35.8 MB = 0.203 | reported |
| B-H | peak resident size of the build | `handle()`: since load 12.6 and 15.6 GB, since mark 15.5 and 14.5 GB; entry: 16.0 and 15.8 GB against 5.0 and 5.0 GB | reported |
| W-N, `handle()` | a 15 ms request, the since-load unit against itself | 0.997 / 1.013 | **0.98 to 1.02, passes** |
| W-N, entry | a 6.7 ms request, the same | 1.015 / 0.998 | **0.98 to 1.02, passes** |
| W-H | the `handle()` request, since-mark unit over since-load unit | 0.977 / 0.977 (14.5 against 14.9 ms) | **at most 1.02, passes** |
| W-E | the entry request, the same | 0.963 / 0.959 (6.4 against 6.7 ms) | **at most 1.02, passes** |
| W-X | a `handle()` request using `re`, not among those recorded | 1.033 / 1.031 (18.0 against 17.4 ms) | reported |
| C-1 | `wasm_jit:counts()` over the 50 timed requests of every run | `entered` 50, `compiled`, `refused`, `failed` and `crashed` 0, in all 60 runs | **passes** |
| C-2 | functions recorded during the timed requests, so run interpreted | W-H and W-E 0 on both units; W-X 134 on the since-mark unit, 3 on the since-load unit | reported |

**What it says.** Built from what requests run, a CPython reactor unit
takes 43 to 45% of the time to build through `handle()` and 15% with a
fixed entry, is half and a fifth the size, and its requests are 2 to 4%
faster. The peak memory of a build falls only with a fixed entry: through
`handle()` the largest functions, which requests run too, set it, and the
since-load builds themselves moved between 12.6 and 16.0 GB. A request
outside what was recorded runs that code interpreted: the `re` request ran
134 functions interpreted, with 248,400 crossings into compiled code against
145,350, and took 3% longer.

Raw files: `raw/inferred-profiles/cpython-mark/` (`gates.md`, `counts.txt`,
the four lists in `sets/`, `pycount.erl` and `report.escript` for the
counts, `build.escript`, `timed.escript`, `drive.sh` and `report.py` for
the run, and `a2/` with every build and run).


## The native engine, ahead of the compiled tier

**The question.** An instance made with `execution => native` runs its code
in a C engine in the memory library, from bytecode `wasm_vm_lower` writes once
per module. Is it worth keeping: does it leave the default path alone, lower
a large module quickly, run well ahead of the interpreter, keep up with the
compiled tier, and leave a scheduler to other processes?

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3. The gates were written
before any timed run (`raw/track2-cp3/gates.md`) and are the same for both
rounds. The base is `main` at 517cae2, for G3-R only. Every run is a fresh
emulator, started at a 5-minute load under 4.5 and ended under 8; no run of
either round was redone. Six pairs in each ordering, alternating; a ratio is
the median of the paired ratios in one ordering; every gate's null, the
baseline against itself, was run first. Engine runs assert the engine was
entered and the module loaded into it whole; compiled runs preload a unit
built from the recorded hot list.

**Round 1, at 36f7c48: the stop rule.** G3-R, G3-L and G3-P passed, and
SQLite's G3-I (0.18). QuickJS's G3-I did not (0.98), and G3-C failed on all
three: QuickJS 42.8, SQLite 1.52, CPython 1.08. Two causes. QuickJS's
interpreter loop and 116 other functions held a v128 and ran interpreted.
And the lowering wrote a move for every `local.get` and a word for every
constant: one iteration of the `loop` kernel was 21 engine instructions at
about 0.56 ns each, and a SQLite select made no exit to Erlang at all, so
the time was the engine's own.

**Round 2, at defce712.** The lowering keeps an operand in the local it was
read from, or as a constant, until it must be written; a comparison and the
branch on it are one instruction; integer operations take a constant as an
immediate; a `local.set` makes the instruction before it write the local.
The `loop` kernel is 7 instructions an iteration. The 33 integer SIMD
operations QuickJS uses run in the engine, so its only functions left to
Erlang are its 45 host functions (SQLite: 11 of 1,416, CPython: 43 of
10,629).

| gate | measure | result, base first / change first | pass |
| --- | --- | --- | --- |
| G3-R | realbench `qjs` with no opt-in, change over base | 0.992 / 1.004 (pairs 0.987 to 1.025) | **at most 1.02, passes** |
| G3-L | lowering and loading all of `py_reactor.wasm`, three emulators | 0.56, 0.55, 0.55 s; 222, 221, 216 MB | **at most 15 s and 2 GB, passes** |
| G3-I | engine over interpreter: SQLite, QuickJS | 0.101 / 0.100; 0.015 / 0.015 | **at most 0.25, passes** |
| G3-C | engine over compiled: QuickJS, SQLite, CPython | 0.676 / 0.680; 0.827 / 0.825; 0.690 / 0.692 | **at most 1.00 on two, 1.20 on the third: all three at most 1.00, passes** |
| G3-P | a ticker's p99 gap with an engine loop on one scheduler, three runs | 271, 271, 271 µs; longest 3.0 to 3.5 ms | **at most 2 ms, passes** |

Nulls: G3-R 0.995 / 0.991; interpreter against itself 1.001 / 0.997
(QuickJS), 0.991 / 1.008 (SQLite); compiled against itself 0.995 / 0.999,
0.999 / 1.002, 1.001 / 0.999.

| workload, median of 12 runs | engine | interpreter | compiled |
| --- | --- | --- | --- |
| QuickJS, realbench's script, best of N fresh `_start`s | 20.4 ms | 1,334 ms | 30.3 ms |
| SQLite, 5,000 point selects, best round | 42.7 µs a select | 424.5 µs | 51.7 µs |
| CPython, fixed-entry request, median of 50 | 1,811 µs | | 2,628 µs |

CPython's first answer, from loading the module: 1.45 to 1.47 s on the
engine, lowering included; 7.4 s on the compiled side with its unit already
built, and the unit took 16.2 s to build.

The gap kernels, ns a unit, best of three launches:

| kernel | engine | compiled | interpreter | Erlang | round 1 engine |
| --- | --- | --- | --- | --- | --- |
| loop | 3.54 | 1.34 | 58.19 | 1.44 | 11.78 |
| fib | 6.40 | 0.99 | 70.01 | 0.98 | 10.44 |
| brtable | 3.33 | 1.00 | 101.75 | 0.67 | 10.79 |
| indirect | 9.29 | 3.06 | 123.10 | 1.75 | 17.32 |
| sieve | 11.82 | 39.31 | 349.01 | 15.71 | 31.67 |
| mandel | 21.55 | 56.66 | 241.18 | 18.26 | 32.89 |
| rmw | 5.03 | 47.17 | 157.89 | 8.43 | 13.78 |
| fnv | 3.79 | 45.15 | 144.49 | 22.86 | 8.92 |
| xorshift | 5.63 | 109.58 | 283.44 | 59.34 | 13.64 |

Where a SQLite select's time goes now, from an opcode-counting build of the
engine made for this and not kept
(`raw/track2-cp3/results-cp3b/sqlite-opcode-profile.txt`): 12,373 engine
instructions a select, most in SQLite's bytecode interpreter,
function 192. The pairs that could still fuse are an immediate add before a
load or store (565 a select), a constant stored (364) and a move before a
return (149), together 9% of the instructions.

**What it says.** The engine is ahead of the compiled tier on all three
guests, with no compile to wait for, and the default path is unchanged.
Calls are where it is weakest: `fib`, mostly calls, is 6.5 times the
compiled tier's time, where loads, stores and bit operations are faster than
compiled code. A long engine call gives its scheduler back every 250 µs,
so a ticker on the same scheduler sees a p99 gap of 271 µs.

Raw files: `raw/track2-cp3/` (`gates.md`, the scripts in `jobs/`,
`results-cp3/` for round 1 with `diag/`, the select that showed no exits, and
`results-cp3b/` for round 2: every run of every set, the lowering, ticker,
first-request and gap runs, the unit builds' logs and `report.txt`, the
paired ratios).

## Native restore and script workers on the engine (2026-12-12)

**The question.** A snapshot image can now be restored into a native
memory, and so into an instance the native engine runs, and
`wasm_script_worker` takes `execution => native`. A native restore copies
the image's 4 KiB pages that hold data into a region of the instance's own
where a default restore shares them. Is a restored CPython worker faster on
the engine than on the compiled tier with a unit preloaded, the fastest
configuration before, once the longer restore is paid in every request? And
how much sooner does it give its first answer?

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3, the change at
f7625384 and, for R-B only, `main` at 7c8783f5. The gates were written
before any timed run (`raw/native-restore/gates.md`). Every run is a fresh
emulator, started at a 5-minute load under 4.5 and ended under 8; the load
stayed between 1.42 and 2.68 and no pair was redone. Pairs alternate the two
orderings, six of each for the gates and their nulls, three for the rest;
a ratio is the median of the paired ratios in one ordering, change over
base. Every null ran before its gate and passed on its first attempt.

The arms are `wasm_python` workers on `py_reactor.wasm` with
`wasm_python:limits()`, `max_heap_words` 33,554,432 and the 2,000,000-word
capture floor. **W** is the compiled tier, `compile => true` with
`fuel => infinity`, with the unit of what requests run since a mark
preloaded ("A CPython reactor unit built since a mark"). **N** is
`execution => native`. **NC** is `memory => native` with W's tier and a
unit built for a native memory 0. A warm run starts its worker from an
image filed once, makes 20 requests, then times 50: its number is their
median. A cold run starts with no image filed and is timed from loading the
module to the first answer. Every run proves what it ran over its timed
requests: W and NC entered generated code on all 50 and compiled nothing,
N started the engine on all 50, N and NC made a native memory for each, and
no warm start captured.

| gate | measure | W | N | N/W, base first / change first | pass |
| --- | --- | ---: | ---: | --- | --- |
| G-H | a warm request through `handle()` | 14.3 ms | 6.34 ms | 0.441 / 0.445 | **at most 1.00, passes** |
| G-L | a warm request with a fixed entry | 6.39 ms | 3.14 ms | 0.491 / 0.495 | **at most 1.05, passes** |
| G-F | from loading the module to the first answer, no image filed | 31.5 s | 1.83 s | 0.058 / 0.058 | **at most 0.50, passes** |

Nulls, each arm against itself: `handle()` W 1.005 / 0.999, N 1.003 /
1.003; fixed entry W 1.002 / 1.001, N 0.999 / 0.996; cold W 0.998 / 0.998,
N 1.002 / 1.000. Single slow runs, none making a side bimodal: one W
fixed-entry run at 8.2 ms against about 6.4, in a null and in G-L, one N at
3.4 ms against about 3.15 in its null and one at 4.1 ms in G-L, and one W
cold run at 37.0 s in its null and one at 32.9 s
in G-F, against about 31.5.

G-F's phases, a median run: W loads the module in 0.17 s, preloads its unit
in 0.69 s, captures in 30.6 s, interpreted, since a capture runs without the
tier, and answers in 21.5 ms; N loads in 0.17 s, captures in the engine in
1.65 s, lowering included, and answers in 11.2 ms.

| reported | measure | result |
| --- | --- | --- |
| R-A | the fixed-entry request with `restore_ahead => true`, each request sent once the next instance is waiting, N/W | 0.388 / 0.392 (2.42 against 6.20 ms) |
| G-R | `wasm:restore/3` alone, median of 20 | W 219 to 240 µs, N 833 to 854 µs; `wasm:destroy/1` 4 to 9 µs for both |
| G-R | eight restored instances held at once, per instance | W: 2 pages charged, resident size within noise (-0.26 to 0.04 MB); N: 640 pages charged, 4.5 to 8.5 MB resident |
| R-B | W's restore alone, this tree over `main` | 0.973 / 1.014 |
| NC | NC over W | `handle()` 0.598 / 0.592 (8.5 against 14.4 ms); fixed entry 0.649 / 0.627 (4.1 against 6.4 ms) |
| F-0 | N with `runner_min_heap_words => 0` over N with the adapter's 1,000,000 | 1.219 / 1.227 (7.8 against 6.36 ms) |
| QJS | `qjs_reactor.wasm` and `reactorlib`'s request, N over W with a unit of what its requests run since a mark | warm 0.519 / 0.514 (1.45 against 2.80 ms); first answer 0.503 / 0.509 (231 against 455 ms, of which W's unit preload is 0.30 s) |

**What it says.** On the engine a restored CPython worker answers in 44%
of the compiled tier's time through `handle()` and 49% with a fixed entry,
with no unit to build, and gives its first answer 17 times sooner: the
interpreter's start runs in the engine in 1.65 s where the compiled tier's
worker runs it interpreted in 30.6 s. QuickJS answers in half the time.
The restore costs 0.84 ms instead of 0.23, which the requests absorb and
`restore_ahead` takes out of them. The trade is memory: each live native
instance is charged all 640 of the image's pages and holds 4.5 to 8.5 MB
of its own, where a default one is charged 2 pages and shares the image.
The resident size per native instance moved between about 4.5 and 8 MB
from one run to another, for a reason not looked into. The default path
is unchanged (R-B), and the request heap floor still matters on the engine
(F-0). The compiled tier on a native memory sits between the two.

Raw files: `raw/native-restore/` (`gates.md`, `nr.escript` for one run,
`setup.sh`, `drive.sh` and `report.py`, and `results/` with every pair in
`timed.tsv`, `report.txt`, the setup and progress logs and the QuickJS
list). The units were built on the mini by `setup.sh` and are not kept.

## WASI file streams, typed listings and preview 1 writes (2026-12-12)

**The question.** Three changes to how WASI reaches files. A 0.3 file
stream, and a 0.2 one on the fallback backend, read the whole file when the
stream was made; it now reads a chunk each time the guest finds it empty. A
0.2 or 0.3 directory listing stated every entry for its type; on the native
backend the type now comes with the listing. Preview 1 read or wrote each
iovec on its own and asked the size of the file before each append; buffers
that touch are now one access, and a native append is one call. Does the
stream read only what the guest reads, and reach the end no slower? Is a
listing faster, and the fallback's unchanged? Are the writes faster?

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3, `main` at 15dad4fc
against the branch at bafaea54. Both trees are built in the test profile,
which defines `TEST` for this application only, so the 0.3 module exports
its two imports to the harness; the base gets the same three-line export
block and nothing else. The gates were written before any timed run
(`raw/wasi-fs-io/gates.md`). Every run is a fresh emulator, started at a
5-minute load under 4.5 and ended under 8; the load stayed between 0.83 and
1.48 and no pair was redone. One run measures a family of numbers, each the
median of its timed rounds; six pairs per ordering, a ratio is the median of
the paired ratios, change over base. Each family's null, the base against
itself, ran before its gates and passed on its first attempt: stream 0.988
to 1.016, listing 0.992 to 1.005, preview 1 0.957 to 1.024.

| gate | measure | base | change | ratio, base first / change first | pass |
| --- | --- | ---: | ---: | --- | --- |
| S-0 | reads before the first read, both backends | 65 | 0 in every run | | **= 0, passes** |
| S-P | reads for a 64-byte read and a drop, both backends | 65 | 1 in every run | | **1, passes** |
| S-T | a 4 MiB file through `read-via-stream` to its end, native | 1.15 to 1.60 ms | 0.58 to 0.60 ms | 0.498 / 0.502 | **at most 1.03, passes** |
| S-T | the same, fallback | 1.18 to 1.57 ms | 0.57 to 0.75 ms | 0.491 / 0.494 | **at most 1.03, passes** |
| D-N | 0.2 listing of 500 entries, native | 1.68 to 1.72 ms, 500 stats | 0.14 ms, 0 stats | 0.083 / 0.083 | **at most 0.25, passes** |
| D-3 | 0.3 listing, drained, native | 1.70 to 1.74 ms | 0.20 to 0.21 ms | 0.120 / 0.120 | **at most 0.25, passes** |
| D-F | 0.2 listing, fallback | 16.5 to 17.2 ms | 16.6 to 17.4 ms | 1.005 / 0.998 | **at most 1.03, passes** |
| W1 | `fd_write` of 4 KiB from one buffer, native | 10.0 to 12.1 µs | 7.2 to 8.3 µs | 0.635 / 0.636 | **at most 1.03, passes** |
| W4 | the same over 4 touching buffers | 7.5 to 14.8 µs | 7.3 to 7.8 µs | 0.957 / 0.959 | **at most 0.95, missed** |
| W16 | the same over 16 touching buffers | 8.5 to 16.4 µs | 7.6 to 8.4 µs | 0.910 / 0.899 | **at most 0.80, missed** |
| A | appending `fd_write` of 4 KiB, native | 18.1 to 18.5 µs | 9.6 to 9.9 µs | 0.534 / 0.541 | **at most 0.85, passes** |
| A-F | the same, fallback | 18.9 to 20.7 µs | 11.5 to 12.1 µs | 0.614 / 0.592 | **at most 1.03, passes** |

Reported, no gate: the first 64 KiB of the stream came in 14 to 31 µs
against 1.13 to 1.56 ms (0.014 / 0.015), and `fd_read` of 4 KiB into 16
touching buffers took 0.903 / 0.910 of the time. One base run was slow in
one pair of G-P1 (14.8 and 16.4 µs for W4 and W16), and one in the P1 null;
neither moved a median.

**Why W4 and W16 missed.** The gates assumed each buffer cost the base about
1.5 µs on its own, so that merging 16 reads into one would save most of a
write. It costs about 0.08 µs: the base's W16 is 1 µs above its W4, for 12
more buffers. A 4 KiB `fd_write` on the change takes 7.2 µs, of which about
3.5 µs is reading the 512 words of guest memory and 2.5 µs the write on a
dirty scheduler (measured alone), and neither depends on how many buffers
there were. What did depend on them was found while checking the harness,
before any timed run: the binary `wasm:read_memory/3` answers is still open
for appending, with room past its end, and handed to the file NIF as it is,
the write took about 3 µs longer. Measured in one emulator: reading 4 KiB in
one piece and writing it took 10.3 µs, reading four pieces and joining them
8.2 µs, reading one piece and copying it before the write 6.6 µs. The base
paid this only on a single buffer, since joining several made a fresh
binary. The change copies a single piece before the write, which is why a
single-buffer write and an append are a third to a half faster, while
merging touching buffers saves only their 0.08 µs each: 4 and 10%.

**What it says.** A file stream now costs nothing until it is read and
reads only what the guest takes: the first chunk is about 70 times sooner, and
the whole file comes in half the time on both backends. A native listing is
12 times faster at 0.2 and 8 times at 0.3, and the fallback's is unchanged.
An append is about half the time on both backends, and a write from one
buffer two thirds. Writes over several touching buffers gain 4 to 10%,
short of the gates set for them, for the reason above.

Raw files: `raw/wasi-fs-io/` (`gates.md`, `wfs.escript` for one run,
`setup.sh`, `drive.sh` and `report.py`, and `results/` with every pair in
`timed.tsv`, `report.txt` and the progress log).

## Reads built by a comprehension (2026-12-12)

**The question.** OTP 29.2 removed the compiler pass that appended to a
binary in place ("Appending on OTP 29.2"), so the loop behind
`wasm_memory:load_bytes/3` and the one that packs a snapshot's funcref
table, `wasm_snapshot_file:packed/4`, built a binary term at every append:
653 heap words for a 4 KiB read, 101,365 for a 20,000-slot decode as
`call_memory` counts it. A binary
comprehension is appended to in place by the code the compiler generates
for it, not by the pass that was removed: `erlc -S` shows `private_append`
in its helper on 29.1.3 and on 29.2, and its binary is allocated at its
final size. Can the reads and the decode get back what 29.2 took, at no
cost on 29.1?

**What changed.** A read of 512 bytes or more builds each run with a
comprehension over a literal of 16-bit word offsets, four words a step,
from the group of four at or below the run's first word to the one at or
above its end, and cuts it to the run: it may read up to three words more at
each end, six at most, and returns a binary of exactly its size. Several
runs are joined with `iolist_to_binary/1`. Shorter reads keep the
four-word append loop: on the maintainer's laptop the comprehension's setup
made 20 to 256-byte reads 12 to 60% slower on 29.1.3, and drew level only
at 512 bytes. Two other ways with the one to three words past a multiple of
four were tried there and dropped: reading them exactly and joining them to
the rest cost 1.02 to 1.07 on 29.1.3, and appending them to the
comprehension's binary left it with its own size again in room. The decode
holds up to three entries in arguments and appends four at a time.

**Measured.** The Mac mini, Apple M5 Pro, `main` at 2bd255db against the
branch at cc4ff213, with the gates written before any run
(`raw/otp-29.2-private-append/gates.md`). The mini has only OTP 29.1.3, so
the 29.2 arm builds both trees with
`ERL_COMPILER_OPTIONS='[no_ssa_opt_destructive_update]'`, which turns off
the pass 29.2 removed. `erlc -S` gives the same code that OTP 29.2 gives for
the loops measured, and both sides' heap counts are the ones OTP 29.2
itself gives on the laptop: 653, 10,253 and 101,365 words for the base, 30,
30 and 26,365 for the change. `setup.sh` checked every build's beams before
the runs, and CI runs the suites on OTP 29.2. The 29.1 arm is 29.1.3 as
installed. Every run is a fresh emulator, started at a 5-minute load under
4.5 and ended under 8; the load stayed between 0.97 and 1.55 and no pair was
redone. A number is the median of 15 rounds; six pairs per ordering, and a
ratio is the median of the paired ratios, change over base, base first /
change first. The 29.2 null passed on its first attempt (0.954 to 1.021);
the 29.1 null failed its first, with four reads at 0.913 to 0.950 in one
ordering, and passed its second (0.954 to 1.028).

| gate | measure | 29.2 code: base | change | ratio | limit | 29.1.3: ratio | limit |
| --- | --- | ---: | ---: | --- | --- | --- | --- |
| R-S | 20-byte read | 93 to 102 ns | 93 to 102 ns | 1.023 / 1.015 | **1.03, passes** | 0.982 / 0.956 | **1.02, passes** |
| R-S | 100-byte read | 148 to 161 ns | 151 to 168 ns | 1.021 / 1.040 | **1.03, missed** | 0.989 / 0.982 | **1.02, passes** |
| R-S | 256-byte read | 253 to 274 ns | 256 to 280 ns | 1.035 / 1.012 | **1.03, missed** | 1.021 / 1.003 | **1.02, missed** |
| R-4K | 4 KiB read | 3.35 to 3.63 µs | 2.46 to 2.52 µs | 0.723 / 0.706 | **0.80, passes** | 0.980 / 0.957 | **1.02, passes** |
| R-64K | 64 KiB read | 49.8 to 55.1 µs | 36.9 to 38.0 µs | 0.729 / 0.724 | **0.85, passes** | 1.005 / 1.005 | **1.02, passes** |
| R-U | 4,097 bytes at 3 | 3.39 to 3.62 µs | 2.48 to 2.56 µs | 0.712 / 0.708 | **0.85, passes** | 0.988 / 0.967 | **1.02, passes** |
| R-M | 192 KiB across a chunk boundary | 151 to 165 µs | 114 to 117 µs | 0.745 / 0.737 | **0.85, passes** | 1.035 / 1.033 | **1.12, passes** |
| R-I | 4 KiB of an image page | 118 to 133 ns | 120 to 125 ns | 0.939 / 0.957 | **1.03, passes** | 0.791 / 0.790 | **1.02, passes** |
| R-P | 4 KiB of a private page | 3.05 to 3.34 µs | 2.48 to 2.59 µs | 0.803 / 0.786 | **0.90, passes** | 0.964 / 0.959 | **1.02, passes** |
| D-20 | decode of 20,000 slots | 318 to 324 µs | 217 to 220 µs | 0.682 / 0.680 | **0.85, passes** | 0.904 / 0.901 | **1.02, passes** |

Counts in every change run of the 29.2 arm: 30 heap words for the 4 KiB and
the 64 KiB read (limit 64), 26,365 for the decode (limit 40,000); 18, 18 and
1,370 for the base on 29.1.3, and 30, 30 and 1,370 for the change. A
4,010-byte read at 27, which covers 502 words, makes 508 `atomics:get`
calls on the change.

**Why R-S missed.** A read under 512 bytes runs the same loop as before;
the change adds one local call, `words/3` choosing the path before
`words/4`. A diagnostic run after the gates, not a gate
(`results/diag-report.txt`), measured the same trees again and a build with
`words/3` inlined. On the 29.2 arm the same trees gave 1.008 / 1.034 for
100 bytes and 1.005 / 1.010 for 256, and with the call inlined 0.992 /
0.987 and 0.982 / 0.983: the call costs about 1 to 3% of those reads. The
20-byte read stayed at 1.02 to 1.03 either way (1.011 / 1.037, then 1.032 /
1.019), and on 29.1.3 both builds stayed between 0.94 and 1.02. At 90 to 270
ns a call that is about what the instrument resolves: the null put the
100-byte read at 0.959 / 0.967 with the same tree on both sides, and
identical trees moved by up to 2.5 points between runs. The code is kept as
measured.

**What it says.** On OTP 29.2's code, a read of 4 KiB or more takes 0.71
to 0.80 of the time it did, allocates 30 heap words where it allocated 653
at 4 KiB and 10,253 at 64 KiB, and returns a binary of its own size where
the loop's had a quarter more room. A
20,000-slot table decodes in 0.68 of the time with a quarter of the
allocation. On 29.1.3 reads of 4 KiB and more are level or faster, an image
page 0.79, the decode 0.90, and a 192 KiB read across a chunk boundary
3.5% slower, the cost of joining its parts. Reads under 512 bytes are up to
4% slower, the gate they missed above.

**The suites.** `wasm_paged_memory_SUITE:a_read_grows_its_binary_without_copying_it`
now bounds a read of 4 KiB or more at under 64 heap words and at most 64
bytes of binaries beyond its length. It fails `main` on both releases (5,056
bytes on 29.1.3, 653 words on 29.2), a run built by prepending, and a plain
one-word append loop (4,336 bytes, 2,575 words). Cover, which this project
turns on for every `rebar3 ct`, compiles with line coverage, and that builds
each step of a comprehension as a binary of its own, six heap words for each
32 bytes; the case therefore runs its reads on a peer node that loads the
module as built. `a_bulk_operation_touches_each_word_once` has a long read
bounded at the words it covers plus six, which a read of one more group of
four fails. `wasm_snapshot_SUITE:a_packed_table_allocates_under_two_words_a_slot`
fails `main` on OTP 29.2 at 101,365 words; up to 29.1 the decode allocates
1,370 words either way, so only 29.2 can fail it.

Raw files: `raw/otp-29.2-private-append/` (`README.md`, `gates.md`,
`otp292.escript` for one run, `check.escript`, `setup.sh`, `drive.sh` and
`report.py`, and `results/` with every pair of the gate run and of the
diagnostic run).

## NIF safety (2026-12-13)

**The question.** Seven fixes to the two NIFs and the engine. A short read
handed the guest bytes no read wrote when its binary could not be shrunk;
signed values were read through conversions C11 leaves to the
implementation; a path walk could leave its preopen through a `..` while the
tree moved; a directory listing held a dirty I/O thread for the whole
directory; guest bytes were moved with plain `memcpy`, `memmove` and
`memset`, a data race in C11 when another process uses the same memory; the
engine kept a normal scheduler through work it never timed; and the release
of a large memory held Linux's mapping lock for all of it. Does each fix do
what it claims, and what does it cost?

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3, `main` at ee340c20
against the branch at 83071f95. Linux numbers come from an `erlang:29`
container on the same machine (aarch64). The gates were written before any
timed run (`raw/nif-safety/gates.md`). Every run is a fresh emulator,
started at a 5-minute load under 4.5 and ended under 8; the load stayed
between 1.13 and 1.94 and no run was redone. Six pairs per ordering, a
ratio is the median of the paired ratios, change over base. Every null,
base against base, ran first and passed on its first attempt, except four
memory kernels named below.

| gate | measure | base | change | ratio, base first / change first | pass |
| --- | --- | ---: | ---: | --- | --- |
| N-SQ | SQLite point select on the engine | 42.1 to 42.4 µs | 42.1 to 42.7 µs | 1.004 / 0.997 | **at most 1.03, passes** |
| N-QJ | QuickJS on the engine | 19.5 to 20.5 ms | 20.4 to 21.6 ms | 1.035 / 1.056 | **at most 1.03, missed** |
| N-PY | CPython request on the engine | 1.69 to 2.14 ms | 1.73 to 2.18 ms | 1.025 / 1.032 | **at most 1.03, missed** |
| N-R | realbench `qjs`, the interpreter | 1.22 to 1.26 s | 1.23 to 1.34 s | 1.002 / 0.993 | **at most 1.02, passes** |
| K-AL | aligned `ld32`, `ld64`, `st32`, `st64` in the engine | | | 0.986 to 1.033 | **at most 1.05, passes** |
| K-UN | the same one byte or three off | | | 1.023 to 1.097 | **at most 1.50, passes** |
| K-FC | fill and copy, 4 KiB to 16 MiB, engine and NIF | | | 1.41 to 3.20 | **at most 1.25, missed** |
| K-MS | copy between ranges aligned differently, 4 KiB to 16 MiB | | | 1.47 to 2.48 | **at most 1.50, missed** but at 16 MiB in the engine |
| K-SH | two and four processes copying in one memory | | | 1.561 to 1.598 | **at most 1.10, missed** |
| K-RL | a gigabyte given back | 6.4 to 6.9 ms | 7.9 to 8.6 ms | 1.237 / 1.231 | **at most 1.10, missed** |

Inconclusive, their nulls missed [0.95, 1.05]: the engine's `copy` at
64 KiB (null 1.199 changing first), `copy_mis` at 4 KiB (1.099) and 64 KiB
(1.295), and the NIF's `copy_mis` at 64 bytes (1.058 / 0.945).

Per size, change over base, base first / change first:

| kernel | 4 KiB | 64 KiB | 1 MiB | 16 MiB |
| --- | --- | --- | --- | --- |
| engine `fill` | 1.62 / 1.64 | 1.89 / 1.89 | 3.19 / 3.20 | 2.16 / 1.78 |
| engine `copy` | 1.44 / 1.41 | inconclusive | 2.54 / 2.58 | 1.51 / 1.50 |
| engine `copy_mis` | inconclusive | inconclusive | 2.45 / 2.48 | 1.47 / 1.49 |
| NIF `fill` | 1.67 / 1.65 | 1.98 / 1.98 | 3.12 / 3.00 | 2.40 / 2.43 |
| NIF `copy` | 1.51 / 1.51 | 2.05 / 2.04 | 2.46 / 2.48 | 1.55 / 1.55 |
| NIF `copy_mis` | 1.73 / 1.72 | 2.16 / 2.16 | 2.42 / 2.26 | 1.54 / 1.53 |

Reported, no gate: at 64 bytes a fill costs 1.00 to 1.04, a copy 1.07 to
1.12 and a copy between ranges aligned differently 1.87 to 1.94 in the
engine; one process copying in a memory costs 1.56 / 1.57.

**Why the bulk gates missed.** A relaxed atomic access is the plain load or
store instruction, but no compiler vectorises atomic accesses, or merges two
into a pair: the C library moves 32 bytes a store, the engine now 8. The
first version, a word per iteration with a buffer on the stack for ranges
aligned differently, took 3 to 4 times the C library's time at 4 KiB and
more, and 5 to 7 times between ranges aligned differently. The kept version
moves 64 bytes per iteration, and joins two aligned source words with
shifts for ranges aligned differently, in one pass. It is worst at 1 MiB,
which stays in the core's second-level cache, where 8-byte stores reach
about 37 GB/s against the library's 120. Keeping the C library's copies for
bulk, with only scalar accesses atomic, was weighed and turned down: a bulk
copy can then race only when an embedder uses one memory from two processes
at once, but that happens often enough to need defining. The release missed
by its slices: 64 calls to `mmap` for a gigabyte cost macOS 1.5 ms more,
against tens of milliseconds every faulting thread waited on Linux
(below).

**Why N-QJ and N-PY missed.** The cost is in the atomic accesses. Six runs
of each, rotated, medians: QuickJS took 20.55 ms on the base and 21.53 on
the branch, 20.53 on the branch with unaligned scalar accesses made by
`memcpy` again, and 21.09 with bulk ones made by the C library again.
QuickJS reads its bytecode's operands at every alignment, and an unaligned
load is now one or two aligned loads, a test on the address and shifts,
where `memcpy` was one unaligned load. CPython's 2% (1,777 against
1,812 µs) splits between the two (1,815 and 1,803), within the runs'
spread. A branch-free load, with
unaligned stores made a byte at a time, measured 3% faster on QuickJS and
1% slower on CPython in one A/B before the gates, and was not kept. The
scheduler fix costs nothing on the three guests, but a guest that is only
calls pays for its new branches in a call: `gap.erl`'s `fib` took 6.36 to
6.51 ns a call on the base, 6.74 to 6.99 on the atomic accesses and 7.17 to
7.31 on the branch, and `indirect` 9.3 to 9.4 against 9.7 to 9.9
(`raw/nif-safety/diag/attr/`).

**The first drive.** It ran on a8ecf90f and was stopped after its guest
sets (`raw/nif-safety/results-a8ecf90f/`): SQLite 1.027 / 1.022, QuickJS
1.048 / 1.021, CPython 1.122 / 1.140. CPython's median request, six runs of
each tree, rotated (`raw/nif-safety/diag/`):

| tree | median request |
| --- | --- |
| base | 1,709 to 1,752 µs |
| the signed reads, e5ff8bde | 1,722 to 1,780 µs |
| the directory listing, 9cd39fbe | 1,704 to 1,734 µs, one 2,092 |
| the atomic accesses, 3ce73885 | 1,767 to 1,791 µs |
| the scheduler fix, ddadc8dd | 1,927 to 1,954 µs |
| a8ecf90f | 1,934 to 1,966 µs |

Taken out of the scheduler fix one at a time, against 3ce73885 at 1,764 to
1,774 µs: the clock read twice at every run cost 6.7% (1,786 to 1,839 µs
without it), the longest path charged at calls and returns 3% (1,855 to
1,903 with only the locals charged), freeing the stacks at every call 1.5%
of the median (1,896 to 1,919 without it), and all three out 1,749 to
1,782. The kept fix reports the time to the run's last look at the clock,
charges a call only for the locals it zeroes and frees only stacks grown
past 4 MiB at the end; `ATTEMPTS.md` has why.

**The scheduler.** `unclocked_work_yields_promptly` on a `+S 1:1` peer,
three rounds, parent and branch interleaved; the ticker's p99 gap:

| guest | parent | branch |
| --- | --- | --- |
| a guest calling the host 100 times a call, about 170 µs between | 9,592 to 9,663 µs | 1,066 to 1,085 µs |
| a function of 65,000 locals calling itself in tail position | 2,646 to 2,666 µs | 457 to 463 µs |
| a recursion whose stack grows to about 48 MB | 197,382 to 208,772 µs | 13 µs |

The largest gap beside the growth guest stayed 10 to 12 ms on the branch.
A `long_schedule` monitor of 2 ms, on the same guest in a node of its own,
saw nothing on the branch in 3 s and 33 schedules of 120 to 200 ms on the
parent, so that gap is the peer's, not the engine's. The runaway loop and
the straight-line cases passed on both, the engine's ticker p99 271 µs.

**Files.** On the parent a `..` raced past the preopen in 762 of 3,000
lookups while another process renamed the directory above, and a path
whose links nested past eight was not refused as a loop. With `+SDio 1`
and 20,000 files, on the development machine, a stat beside a listing
waited 7,462 µs for an 8,312 µs listing; it waits 393 µs beside a
10,818 µs one. A short read whose shrink failed
answered 64 bytes, 59 of them never read; it answers `{error, enomem}`. The
cost, from `fsk.escript`, same pairs: an open of `f.txt` 1.056 / 1.054
(9.3 to 9.6 µs before), four components 1.072 / 1.078, through `..`
1.009 / 1.005; listing 20,000 names 1.185 / 1.188 (4.5 to 4.9 ms before)
and with types 1.151 / 1.138, the batches of 256 that let other file work
through.

**Releases on Linux.** `a_release_does_not_hold_up_mapping`, three runs:
on the parent a gigabyte took 21.2 to 26.3 ms to give back and a process
mapping memory beside it waited 19.9 to 25.1 ms at once; on the branch the
release took 25.5 to 26.5 ms and the longest wait was 1.2 to 5.9 ms. In C
(`remapt.c`), two gigabytes remapped at once kept a thread faulting pages
in waiting 40 to 51 ms, the whole remap; in slices of 4 to 64 MiB it waited
5 to 7 ms, and in slices of 256 MiB 12 to 18 ms, for the same total. macOS
showed no wait at any size.

**Measured, not changed.**

- `grow_stage` and `grow_unstage` run on a normal scheduler and map or
  unmap up to 4 GiB in one call. They map pages no guest touched: at most
  7 µs at 4 GiB on macOS and 1.6 µs on Linux, from 64 KiB up (`growt.erl`,
  `mmapt.c`).
- Freeing a 64 MiB stack: at most 7 µs on macOS (`freet.c`).
- A module's globals read in on the normal scheduler cost about 16 ns each
  at entry: 0.66 ms at 40,000. The engine reads them on a dirty scheduler
  past 4,096 now, but no ticker case could fail on the parent: at 100,000
  globals an entry stayed under 2 ms (no `long_schedule` report), and
  loading such a module is quadratic in its globals, minutes at 100,000.
- `enif_make_new_binary` cannot answer NULL: ERTS aborts on an allocation
  failure (`erts_alloc_enomem`). Every other allocation is checked.
- Every `errno` the file NIF reads is the first thing after the failing
  call, before any unlock, close or `enif` call.

**What it says.** Every fix does what it claims, and the tests written for
them fail on the parent, but for the signed reads, whose answers no compiler
this builds with got wrong. The engine's scheduler fix costs the three
guests nothing and keeps a ticker's p99 near 1 ms where the parent let it
reach milliseconds to 200 ms. The path walk costs an open 1 to 8%, and a
listing 14 to 19% for not starving other file work. Atomic accesses to guest
bytes cost QuickJS 3.5 to 5.6% and CPython 2.5 to 3.2%, SQLite nothing, and
bulk fills and copies 1.4 to 3.2 times the C library's time; that is what
defined behaviour for two processes on one memory costs without vectorised
atomic accesses.

Raw files: `raw/nif-safety/` (`gates.md`; `jobs/` with `setup.sh`,
`drive.sh`, `after.sh`, `checks.sh`, `report.py`, `memk.escript`,
`fsk.escript` and the Track 2 guest jobs; `results/` for 83071f95, with
`report.txt` and the scheduler and Linux runs in `after/`, and
`results-a8ecf90f/` for the first drive; `diag/` for the variants and their
runs; `probes/` for the C programs and scripts behind the release, growth
and scheduler numbers).

## Globals in linear time (2026-12-13)

**The question.** Three steps of loading and instantiating a module grew
with the square of its size. The validator checked each global's
initialiser against a fresh copy of the globals before it; instantiation
gave each initialiser every global before it read again into a new tuple,
and appended each global to a copy of the others; and it read every global
again for each active segment's offset. A module of n globals, which any
guest can send, cost n squared steps twice, and one of n globals and n
segments n squared more. Are the three linear now, and do modules of
ordinary size pay nothing for it?

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3, `main` at 6657213
against the branch at cb9b932. The gates were written before any timed run
(`raw/linear-globals/gates.md`). Every run is a fresh emulator, started at
a 5-minute load under 4.5 and ended under 8; the load stayed between 1.37
and 1.65 and no run was redone. Six pairs per ordering, a ratio is the
median of the paired ratios, change over base. The null, base against
itself, ran first and passed on its first attempt, every number 0.996 to
1.007.

| gate | measure | base | change | ratio, base first / change first | pass |
| --- | --- | ---: | ---: | --- | --- |
| G-V | validating CPython (`python.wasm`) | 544 to 569 ms | 542 to 570 ms | 1.001 / 0.996 | **at most 1.02, passes** |
| G-V | validating QuickJS (`qjs.wasm`) | 159 to 162 ms | 15.3 to 15.5 ms | 0.096 / 0.097 | **at most 1.02, passes** |
| G-I | instantiating CPython | 20.9 to 21.8 ms | 18.9 to 19.9 ms | 0.915 / 0.894 | **at most 1.02, passes** |
| G-I | instantiating QuickJS | 1.04 to 1.07 ms | 0.95 to 1.05 ms | 0.909 / 0.926 | **at most 1.02, passes** |

**QuickJS's validation is not ten times faster.** Each run validated
CPython before QuickJS in one emulator, and what CPython's rounds left on
the heap set how often QuickJS's validation collected: validated alone,
QuickJS took 18 to 19 ms on both sides, and after CPython 176 ms on the base
and 18 ms on the change, with 1.7 and 2.4 million words of heap behind them
(`probes/vorder.txt`). Both modules have one global, so the validator's
change cannot show in them; the gate says only that it costs them nothing.
Instantiating is a tenth faster for a reason the change does have: CPython
has 24,171 data segments and QuickJS 3,508, and each segment's offset read
the globals again.

Reported, no gate, three launches per side, decoding, validating and
instantiating a module of n globals each read from the one before, once
each:

| n | base: validate | base: instantiate | change: validate | change: instantiate |
| ---: | ---: | ---: | ---: | ---: |
| 10,000 | 299 to 306 ms | 417 to 427 ms | under 1 ms | 1 to 2 ms |
| 20,000 | 1.30 to 1.31 s | 1.93 to 1.97 s | 1 ms | 4 ms |
| 40,000 | 5.20 to 5.27 s | 7.12 to 7.37 s | 5 to 7 ms | 9 ms |
| 100,000 | | | 9 to 10 ms | 28 ms |
| 1,000,000 | | | 109 to 110 ms | 536 to 543 ms |

Decoding a million globals took 544 to 549 ms on the change; the base was
not run past 40,000, where its two steps already took 12.5 s.

In reductions, which a busy machine does not move (`wasm_scale_SUITE`,
`globals` group), doubling n from 2,000 to 4,000: validating 66,811 to
125,393 (x1.88), against 4,093,559 to 16,163,846 (x3.95) on the parent;
instantiating 83,602 to 160,199 (x1.92), against 14,326,885 to 57,081,767
(x3.98); and doubling n globals and n segments from 1,000 to 2,000,
instantiating 81,911 to 160,218 (x1.96), against 7,135,520 to 28,460,746
(x3.99). The suite asserts each ratio under 2.5.

**What it says.** Loading and instantiating are linear in a module's
globals and segments: 40,000 globals take 15 ms where they took 12.5 s, and
a million about 1.2 s with decoding. Modules of ordinary size pay nothing,
and instantiating one with many data segments, CPython or QuickJS, is a
tenth faster.

Raw files: `raw/linear-globals/` (`gates.md`; `jobs/` with `lgk.escript`
for one run, `setup.sh`, `drive.sh`, `checks.sh` and `report.py`;
`results/` with every run and `report.txt`; `probes/` for the runs that
explain QuickJS's validation).

## Building ahead of time in parallel units (2026-12-13)

**The question.** `wasm:precompile/2` built one unit on one scheduler, so a
large request took minutes: 164 s for CPython's `handle()` set. Split into
units compiled at once, which call each other directly in each function's
own convention rather than through `wasm_exec:shard_call/8`, how much faster
and leaner is the build, and do requests on the units run as fast as on one?

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3. The base is `main` at
35c78f14, one unit always; the change is the `parallel-sharded-compile`
branch at 1c602859, which splits a request past 100,000 IR words into up to
eight units, one for each scheduler at most. Gates were written before any
timed run (`raw/parallel-shards/gates.md`). A fresh emulator per run; 216
runs started under a 5-minute load of 4.5 and ended under 8 (1.27 to 2.61),
and none was redone. The sets are CPython's `handle()` since a mark (1,000
functions), QuickJS realbench's hot set (223) and SQLite's point-select set
(116); each became eight units.

| gate | measure | null | first / second ordering | base | change | pass |
| --- | --- | --- | --- | ---: | ---: | --- |
| P1-BT | `precompile/2`, CPython, two pairs an ordering | | 0.153 / 0.155 | 162.6 to 167.4 s | 24.6 to 26.4 s | **at most 0.40, passes** |
| P1-BT | the same, QuickJS | | 0.149 / 0.150 | 85.0 to 87.2 s | 12.7 to 13.4 s | **at most 0.40, passes** |
| P1-BT | the same, SQLite | | 0.214 / 0.217 | 106.0 to 107.3 s | 22.6 to 23.4 s | **at most 0.50, passes** |
| P1-RSS | peak resident size of CPython's build | | 0.550 / 0.573 | 10.05 to 10.15 GB | 5.40 to 5.79 GB | **at most 1.15, passes** |
| P1-W | QuickJS `_start` on the preloaded unit, eight units over one, minimum of 20 | 0.999 / 1.002 | 1.019 / 1.012 | 42.9 to 43.7 ms | 43.5 to 44.9 ms | **at most 1.03, passes** |
| P1-W | SQLite point select, fastest of five rounds of 5,000 | 1.005 / 1.000 | 1.046 / 1.039 | 75.2 to 76.5 us | 78.6 to 79.8 us | **at most 1.03, misses** |
| P1-W | CPython `handle()`, median of 50 | 0.996 / 0.998 | 1.044 / 1.041 | 14.58 to 15.01 ms | 15.27 to 15.49 ms | **at most 1.03, misses** |
| P1-A | heap words of a call-heavy run, four units over one, three runs | | 1.000 each | 902,833 to 902,835 | 902,853 to 902,859 | **at most 1.02, passes** |
| P1-R | realbench `qjs`, default options, change over base | 0.993 / 1.000 | 0.994 / 0.997 | 1,236 to 1,268 ms | 1,240 to 1,266 ms | **at most 1.02, passes** |
| | unit bytes, CPython, QuickJS, SQLite | | 0.990, 1.002, 0.989 | 19.5, 11.1, 11.6 MB | 19.3, 11.1, 11.4 MB | |

On the base the same call-heavy run allocated 4.66 times as much in four
units as in one (`wasm_jit_lifetime_SUITE`), each call between units building
an argument list, a result list and two tuples.

**Why P1-W misses, as far as it was found** (`raw/parallel-shards/
diagnosis/notes.txt`; three runs a setting, not under the gate protocol).
Exporting every function of one unit cost nothing. A remote call cost what a
local one does, in a tight loop (about 2 ns) and across 1,000 targets called
from 1,000 sites (6.2 to 6.8 ns against 6.8 to 7.9). Calls between units at
run time, counted on each unit's exports: about 235 a SQLite select and
66,000 a CPython request, the 25 most called taking 53 to 58% of them.
Placing callers beside their callees cut the static calls between units
from 269 to 132 of 319 on SQLite and from 3,133 to 1,156 of 3,642 on CPython,
and moved the run-time count by 1% or less. Stating that a peer returns a
`u32`, or that the state it hands back is a `#mut{}`, changed nothing. About
10 ns a crossing is left, and where it goes is not known; a profile of the
JIT's code on Linux is what would find it.

**What it says.** A large unit built ahead of time builds five to seven times
faster with about half the peak memory, and SQLite's and CPython's requests run
about 4% slower on it; QuickJS's 1 to 2%. The trade was kept by the
maintainer's decision, with P1-W recorded as missed.

**The slot pools.** Groups take general slots, so the general pool went
from 16 slots to 64 and the small pool from 240 to 192, 256 in all. The
small slots then hold at most about 220 MB of code together: 192 times
1,144,237 bytes, the largest loaded code of a block of at most 40,000
words in `raw/jit-blocks/blockmem-main.txt`, where the 240 held about
270 MB ("Slots for a guest JIT's blocks").

Raw files: `raw/parallel-shards/` (`gates.md`, `results.txt`, `runs.tgz`
with every run, `jobs/` with the setup, driver, build script and report,
and `diagnosis/` with the scripts and runs above).

## Writing a large single buffer without a copy (2026-12-13)

**The question.** A preview 1 write of one buffer copied what it read from
memory, because a read straight from memory used to be a binary still open
for appending, and handed to the file library as it was, a 4 KiB write took
about 3 us longer ("WASI file streams, typed listings and preview 1
writes"). Since "Reads built by a comprehension", a read of 512 bytes or more
from the default memory is built in one piece, and a native memory's read is
exact. Is the copy still needed for them?

**What a read is now.** On OTP 29.1.3 and 29.2 alike, a read of 512 bytes or
more from the default memory refers to at most 33 bytes past its end
(`binary:referenced_byte_size/1`), a 64-byte read to 192, and a native
memory's read to none. Written as it is against copied first, on the mini,
three runs: 4 KiB from the default memory 6.15 us against 6.27 (`prim_file`),
and the same within 0.2 us on the native backend and on OTP 29.2; 64 KiB from
a native memory 4.57 against 5.73 us. The 3 us is gone. So the write now
copies only a read that refers to more than 64 bytes past its end.

Under cover, which `rebar.config` turns on for `rebar3 ct`, a read of 60 KiB
from the default memory referred to 81,856 bytes, against 61,440 as built:
line coverage makes each step of the comprehension a binary of its own. The
case that holds the change (`wasi_p1_iovec_SUITE`,
`a_large_single_buffer_is_written_without_a_copy`) therefore writes on a
peer node, as `wasm_paged_memory_SUITE` reads on one.

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3. The base is `main` at
ec3ccc0f, which copies every single-buffer write; the change is the
`p1-compact-exact-reads` branch at 0b486422. Gates were written before any
timed run (`raw/compact-exact-reads/gates.md`). A fresh emulator per run;
each run times a guest calling `fd_write` 1,000 times with one buffer, on
the native file backend, three untimed rounds and the median of ten. 48 runs
started under a 5-minute load of 4.5 and ended under 8 (0.71 to 1.15), and
none was redone. Six pairs per ordering; a ratio is the median of the paired
ratios in one ordering, change over base.

| gate | measure | null | first / second ordering | base | change | pass |
| --- | --- | --- | --- | ---: | ---: | --- |
| P2-W64 | 64 KiB, native memory | 1.001 / 0.992 | 0.877 / 0.882 | 8.29 to 8.97 us | 7.32 to 7.47 us | **at most 0.95, passes** |
| P2-W64-D | 64 KiB, default memory | 0.996 / 1.013 | 0.984 / 0.992 | 67.7 to 69.0 us | 66.7 to 67.9 us | **at most 1.00, passes** |
| P2-W4 | 4 KiB, default memory | 0.987 / 1.007 | 1.012 / 0.996 | 7.17 to 7.74 us | 7.28 to 7.53 us | **at most 1.03, passes** |
| P2-W4 | 4 KiB, native memory | 0.992 / 1.009 | 0.965 / 0.964 | 3.52 to 3.73 us | 3.37 to 3.49 us | **at most 1.03, passes** |

Every null ran before its gate and passed on its first attempt. Single slow
runs, none making a side bimodal: one base run in a null at 14.5 us on the
default memory's 4 KiB and 9.5 us on the native one's, against about 7.2 and
3.6, and three of the 24 base runs in the nulls at about 11.8 us on 64 KiB
from a native memory, against 8.3 to 8.6; none in the gates' twelve base
runs, and the change's twelve stayed between 7.3 and 7.5 us.

**What it says.** Writing 64 KiB from a native memory takes about 12% less
time, since the copy was a fifth of it; from the default memory about 1%,
since reading the memory is nine tenths of it. A 4 KiB write is unchanged on
the default memory and about 3.5% faster on a native one. A short read with
room past its end is still copied.

Raw files: `raw/compact-exact-reads/` (`gates.md`, `results.txt`, `runs.tgz`
with every run, and `jobs/` with `p2.escript` for one run, `drive.sh` and
`report.py`).

## Bitmask and all_true without a list (2026-12-14)

**The question.** `i8x16.bitmask` and `i8x16.all_true` are what a guest
scans a buffer with, sixteen bytes a call, as a string search does. Both
built the vector's lanes as a list before looking at them. Matched in place,
what does a scan cost?

**What was found on the way.** Matching the lanes in a clause of
`wasm_simd:unary/2` still cost 13 words a call. That function's first
clauses match the vector as two 64-bit words, and the compiler starts that
match before it looks at the operation, so every operation reached further
down paid a match context and, for most vectors, a bignum or two. As
functions of their own, called from clauses put first, each costs only the
match of its vector, five words. The rest of `unary/2` still pays it, and is
left for another change.

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3. The base is `main` at
217a5f28; the change is the `simd-zero-alloc` branch at 3b7b2cc2. Gates
were written before any timed run (`raw/simd-zero-alloc/gates.md`). A fresh
emulator per run; 144 runs started under a 5-minute load of 4.5 and ended
under 8 (1.3 to 3.6), and none was redone. Six pairs per ordering; a ratio is
the median of the paired ratios in one ordering, change over base. A scan is
4,096 vectors of random bytes, 64 KiB, each passed to both operations: the
median of 50 timed scans after 20 untimed, and the heap words of one from
its collection trace. QuickJS is `realbench.erl qjs`, the minimum of three
runs a launch.

| gate | measure | null | first / second ordering | base | change | pass |
| --- | --- | --- | --- | ---: | ---: | --- |
| P3-A | heap words of one scan | 1.000 / 1.000 | 0.072 in every pair | 571,240 to 571,624 | 40,960 | **at most 0.40, passes** |
| P3-A | time of one scan | 1.006 / 1.000 | 0.043 / 0.043 | 1,195 to 1,209 us | 52 to 53 us | **at most 0.70, passes** |
| P3-R | QuickJS, interpreted | 0.997 / 0.997 | 0.980 / 0.986 | 1,296 to 1,323 ms | 1,266 to 1,334 ms | **at most 1.02, passes** |
| P3-R | QuickJS, compiled | 0.992 / 0.999 | 0.981 / 0.996 | 37.5 to 44.6 ms | 38.0 to 44.7 ms | **at most 1.02, passes** |

Every null ran before its gate and passed on its first attempt. Single slow
runs, none making a side bimodal: one base scan at 2,308 us in a null,
against about 1,200, and one interpreted QuickJS base launch at 1,521 ms in
a gate pair, against about 1,310. Compiled QuickJS varies from launch to
launch between 38 and 45 ms on both sides, so its single pairs range from
0.90 to 1.07 in the nulls and the gates alike; the medians are 0.98 to 1.00.

Per call, outside the gates: `i8x16.bitmask` allocated 85.8 words and
`i8x16.all_true` 53.8, against 5 each; `i8x16.splat`, built at once rather
than copied from one byte, 11 against 8.

**What it says.** A scan with `bitmask` and `all_true` runs 23 times faster
and allocates a fourteenth as much, and QuickJS, interpreted or compiled, is
as fast as it was.

Raw files: `raw/simd-zero-alloc/` (`gates.md`, `results.txt` with every
paired ratio, `runs.tgz` with every run, and `jobs/` with `scan.escript`,
`drive.sh` and `report.py`).

## Real programs on each engine (2026-12-14)

**The question.** QuickJS, CPython and SQLite are what the record measures
most. What do smaller libraries of the kind people embed cost, interpreted,
compiled, and compiled on a `native` memory 0: to build their compiled code,
to give a first answer, to run again, and to hold?

**The programs.** Built from pinned crates by
`scripts/build-realworld-fixtures.sh` (not checked in), run by
`bench/paths/realworld.erl`:

| program | built from | input | wasm bytes |
| --- | --- | --- | ---: |
| markdown | pulldown-cmark 0.13.6, its command | 20 KiB of Markdown | 493,117 |
| jaq | jaq 3.2.0, `--no-default-features` | 100 KiB of JSON, a select and map | 4,675,150 |
| blake3 | blake3 1.8.9, `bench/realworld/blake3` | 1 MiB | 89,558 |
| blake3-simd | the same with `wasm32_simd` and `+simd128` | 1 MiB | 104,455 |
| plugin | `test/fixtures/plugin/plugin.wasm` | one 20-byte record | 46,800 |

**Measured.** The Mac mini, Apple M5 Pro, OTP 29.1.3, the tree at 61829168,
the commit that recorded the gates (`raw/realworld/gates.md`); these figures
are reported, with no gate. A fresh emulator per run; 162 runs, this section's
and the next's, started under a 5-minute load of 4.5 and ended under 8 (1.46
to 3.17), and none was redone. Each program's compiled code is a unit of the
functions one run on its benchmark input executed, tier off: 151 for markdown,
461 for jaq, and every function of the other three, which have 256 or fewer
and for which `wasm_jit:executed_functions/1` lists nothing. The compiled
engines preload that unit and set `compile_after` past any run, and every run
of theirs proved it: generated code entered (26 or 52 times) and nothing
compiled. Each figure is the median of six runs.

- **build**: `wasm:precompile/2`, wall time, and the unit file's bytes;
- **cold**: from loading the module to the first answer, the unit preloaded;
- **warm**: the median of 20 runs after 5, each a fresh instance;
- **memory**: the emulator's resident size with 20 instances held, each having
  run once, less the size before, divided by 20. That is a **mean** over the
  20, where `gates.md` says a median: one resident size cannot be split per
  instance. Resident size rather than `erlang:memory/0`, because a `native`
  memory is the memory library's and the emulator's allocators never see it.

| program | engine | build | unit bytes | cold | warm | memory |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| markdown | interpreted | | | 172.9 ms | 166.9 ms | 3,048 KiB |
| | compiled | 9.22 s | 3,891,266 | 122.9 ms | 14.2 ms | 2,954 KiB |
| | native | 2.26 s | 1,227,478 | 66.6 ms | 7.8 ms | 746 KiB |
| jaq | interpreted | | | 3,369 ms | 2,505 ms | 5,363 KiB |
| | compiled | 26.00 s | 11,044,994 | 695.7 ms | 374.3 ms | 5,386 KiB |
| | native | 3.68 s | 3,575,522 | 348.9 ms | 169.3 ms | 3,630 KiB |
| blake3 | interpreted | | | 755.5 ms | 763.3 ms | 5,083 KiB |
| | compiled | 5.11 s | 1,501,956 | 123.5 ms | 64.3 ms | 3,732 KiB |
| | native | 1.42 s | 512,212 | 93.3 ms | 52.0 ms | 3,265 KiB |
| blake3-simd | interpreted | | | 861.4 ms | 850.7 ms | 5,006 KiB |
| | compiled | 5.43 s | 1,493,564 | 313.4 ms | 252.2 ms | 4,425 KiB |
| | native | 1.57 s | 551,832 | 284.3 ms | 238.8 ms | 2,847 KiB |
| plugin | interpreted | | | 23.6 ms | 0.10 ms | 2,044 KiB |
| | compiled | 5.50 s | 842,435 | 41.1 ms | 0.28 ms | 1,954 KiB |
| | native | 1.60 s | 277,095 | 31.2 ms | 0.23 ms | 230 KiB |

The six builds of each unit gave the same bytes every time. Single slow runs,
none making a side bimodal: markdown interpreted cold at 248 and 189 ms
against about 170, and warm at 190 ms against about 166; markdown native's
first run cold at 257 ms against 66; one jaq interpreted warm run at
2,661 ms against 2,505; one blake3-simd native warm run at 271 ms against
239; one blake3 compiled run at 128.8 / 68.7 ms against 123 / 64. The
plugin's fifth round was slow on all three engines at once (cold 27, 48 and
36 ms), which is the machine, not an engine.

**What it says.**

- Compiled code runs the four larger programs 3.4 to 11.9 times faster than
  the interpreter, and a `native` memory 1.06 to 2.2 times faster again.
- **SIMD BLAKE3 is four times slower than scalar BLAKE3 once compiled**
  (252 against 64 ms): its 128-bit lanes are emulated, and the scalar code
  is what to ship.
- A unit for a `native` memory is about a third of the bytes and builds 3.4
  to 7.1 times faster than one for the default memory.
- A `native` memory holds much less for a small guest: 230 KiB an instance
  for the plugin against 1,954, 746 against 2,954 for markdown.
- For a guest whose run takes a tenth of a millisecond, compiled code does
  not pay: the plugin runs in 0.10 ms interpreted and 0.28 ms compiled, and
  its cold start is longer by the unit's preload.

Raw files: `raw/realworld/` (`gates.md`, `results.txt` with every median and
range, `runs.tgz` with every run, the profiles and `fixtures.sha256`, and
`jobs/` with `drive.sh` and `report.py`).

## A CPython worker shipped ready (2026-12-14)

**The question.** A worker that finds no stored image captures one, and a
CPython capture runs the interpreter's start, interpreted: 31.5 s from
loading the module to the first answer (G-F in "Native restore and script
workers on the engine"). A release can carry what a capture and the tier
would make: the unit of what requests run since a mark and the image a
worker filed. How soon does a fresh node answer from them?

**Measured.** In the same driver as the section above. Built once:
`python-setup` set `snapshot_dir` to a directory of its own, preloaded
nothing, built the unit of
`raw/inferred-profiles/cpython-mark/sets/handle-mark.hot` (1,000 functions,
19,327,246 bytes), started one `wasm_python` worker with the compiled tier on
(`compile_after` past any run), the 2,000,000-word capture floor and
`max_heap_words` 33,554,432, sent one request, and stopped. The worker filed
one image. Then six runs of `python-run`, each a fresh emulator: set the same
`snapshot_dir`, start the application, preload the unit, start the same
worker, send one request; then 20 untimed requests and 50 timed. Each run
proved what it did: no call to `wasm_snapshot_store:store/3`, so nothing was
captured; generated code entered; nothing compiled.

| gate | measure | result | pass |
| --- | --- | --- | --- |
| P4-C | from the emulator being up to the first answer | 0.648 s (0.643 to 0.658) | **at most 1.5 s, passes** |

Reported beside it:

- the emulator's own start and stop, `erl -noshell -eval 'halt().'`, six
  runs: 0.07 s (one at 0.10), so from a fresh emulator to the first answer
  is at most about 0.72 s;
- the wall clock of a whole run, from outside: 1.69 to 1.74 s, which also
  holds the 70 further requests (about 0.96 s) and the stop;
- a request afterwards: 13.7 ms (13.7 to 13.8);
- a restore and the memory a request's instance holds of its own, not
  measured again: 219 to 240 µs, and 2 pages charged with the resident
  size within noise (G-R, "Native restore and script workers on the
  engine").

**What it says.** Shipping the unit and the image takes a fresh node from 31.5
s to under a second, and its first request runs compiled. The directory has to
pass the store's check: an absolute path with no `.` or `..` in it. The first
trial gave a relative one with `..`, the store refused it (`dot_component`)
and dropped the image without an error, and the next start captured.

Raw files: as the section above (`python-setup`, `runs/python-run-*`).

## A componentize-py component, first and later instances (2026-12-14)

**Not a gate.** A probe behind three figures in `docs/python.md`, taken on
the development machine at a load average of 27 to 37, nothing paired: read
it as an order of magnitude.

**The component.** `raw/realworld/componentize-py/`: `app.wit`, one export
`greet: func(name: string) -> string`, and `app.py`, built with
componentize-py 0.25.1 into 18,329,113 bytes; with `humanize` bundled
through `-p`, 18,654,929.

**Results**, `wasm_component:instantiate/2` on
`wasi_preview2:command(#{network => none})`, then `greet`:

| launch | first instance | its first call | later instances | their calls |
| --- | ---: | ---: | ---: | ---: |
| greeter (`probe.erl`) | 1,102 ms | 29 ms | | |
| with `humanize` (`probe.erl`) | 974 ms | 21 ms | | |
| greeter, three in one node (`repeat.erl`) | 708 ms | 17 ms | 51 and 59 ms | 5 ms each |

Restored from an image (`snapshotable => true`, `wasm_component:snapshot/2`
with `wasi_preview2:snapshot_hooks()`, then `restore/3` and the call), three
a launch: 84, 69 and 50 ms, and 56, 49 and 60 ms with `humanize`. With
`wasi_preview2:imports()` the instantiation answered
`{unresolved_import, {<<"wasi:cli/stderr@0.2.9">>, <<"get-stderr">>}}`, and
with `command(#{})`, sockets being opt-in, `wasi:sockets/udp@0.2.9`.

## Finding a slot in a pool sized at start (2026-12-15)

**The question.** `max_compiled_modules` sizes the slot pool when the
application starts, so the slot names are no longer a literal tuple and the
name-to-index function no longer a clause per name. What does entering
compiled code pay for that? `wasm_jit:cross_into/9`, once per call from
another instance, and `wasm_jit:compiled/3`, once per entry a process
caches, each turn a slot into a module name and its call counter.

**How.** The Mac mini, OTP 29.2, load average 0.4 to 0.9. Each arm in its
own emulator with its `wasm_code_slots.beam` first on the path; five pairs,
the order alternating; each figure the minimum of seven rounds of two
million calls over 1,024 random slots among the first 64. Scripts in
`raw/compile-slots/`: `entry.erl` for the arms, `lookups.erl` for the
parts (run under a scratch module name, the same code).

**A first design, rejected.** The pool as a map under `{wasm_code_slots,
pool}`, the two calls kept: `slot_module/1` went from 1.8 to 21 ns,
`lease_ref/1` from 17 to 41 ns, and the pair from 19 to 61 to 76 ns. The
parts, in one emulator: a `persistent_term` read with a tuple key 11.2 and
14.0 ns, with an atom key 4.3 and 4.3 ns, `map_get/2` over 256 names 6.9
and 7.6 ns, a call of a fun that does nothing 1.8 ns.

**What was kept.** The pool as one tuple under the atom key
`wasm_code_slots_pool`, holding the counters as well, and `slot_entry/1`,
which answers the name and the counter in one read. The callers already
hold the slot, and the slot is its counter's index.

| ns per call, 0.25.0 against this branch | pair 1 | pair 2 | pair 3 | pair 4 | pair 5 |
| --- | ---: | ---: | ---: | ---: | ---: |
| entry: `slot_module/1` + `lease_ref/1` | 19.26 | 19.33 | 19.35 | 22.58 | 19.60 |
| entry: `slot_entry/1` | 5.69 | 8.02 | 5.80 | 8.01 | 5.67 |
| `lease_ref/1`, 0.25.0 | 19.03 | 18.18 | 18.07 | 21.64 | 18.89 |
| `lease_ref/1`, branch | 17.98 | 22.70 | 17.71 | 23.10 | 17.84 |
| `slot_module/1`, 0.25.0 | 1.82 | 2.03 | 1.82 | 1.95 | 1.99 |
| `slot_module/1`, branch | 5.39 | 7.49 | 5.36 | 7.55 | 5.41 |

The entry is 11.3 to 14.6 ns cheaper in every pair. `lease_ref/1` is the
same within the spread (−3.0 to +4.6 ns). `slot_module/1` is 3.4 to 5.6 ns
dearer; nothing that enters compiled code calls it now, only the build of a
unit ahead of time and the tests. The branch's figures fall in two groups,
about 5.5 and about 7.5 ns, by whether it ran first or second in its pair.

## Wide arithmetic on the interpreter's path (2026-12-23)

**The question.** The four wide arithmetic instructions are run by new head
clauses of `wasm_exec:numeric_unary/2`, which every unary and conversion
instruction reaches through the generic atom clause of `run/3`, and they add
clauses to the decoder's `0xFC` table and the validator's `numeric/1`. Does
running a program that uses none of them, or compiling one, get slower?

**Gates, written before measuring.**

- **W1, the interpreter.** `realbench qjs` with the compiled tier off: the
  median of the paired ratios, this branch over its parent f38938b9, at or
  below 1.03 in each ordering.
- **W2, compiling.** `compilephases time qjs 5`, the total of the round with
  the lowest total: the same rule, at or below 1.03 in each ordering.
- Six pairs per ordering, each launch in a fresh emulator, on the Mac mini
  with the 5-minute load average below 8 at the start and end of each
  launch, after a null set of the parent against itself whose medians are
  within 0.95 and 1.05 in each ordering.

**How.** The Mac mini, OTP 29.1.3, load average 1.7 to 2.0. Three trees from
`git archive`: the parent twice, for the null sets, and this branch at
64a1e008, whose `src/` is the one merged; each launch a fresh emulator.
`realbench qjs` takes the fastest of its three runs in each launch;
`compilephases time qjs 5` the round with the lowest total. Scripts and every
launch in `raw/wide-arithmetic/` (`drive.sh`, `pairs.py`).

| set | ordering | median | min | max |
| --- | --- | ---: | ---: | ---: |
| null, realbench qjs | parent, parent | 1.0109 | 0.9902 | 1.0359 |
| null, realbench qjs | reversed | 1.0121 | 1.0057 | 1.0479 |
| W1, realbench qjs | parent, branch | 0.9982 | 0.9805 | 1.0182 |
| W1, realbench qjs | reversed | 1.0043 | 0.9887 | 1.0083 |
| null, compile qjs | parent, parent | 1.0041 | 0.9992 | 1.0268 |
| null, compile qjs | reversed | 0.9961 | 0.9740 | 1.0183 |
| W2, compile qjs | parent, branch | 0.9849 | 0.9692 | 1.0127 |
| W2, compile qjs | reversed | 0.9879 | 0.9741 | 1.0052 |

Both nulls pass and both gates pass. QuickJS ran in 1,190 to 1,255 ms on
either side, and compiled in 43.3 to 47.2 ms. The second copy of the parent
read about 1% slower than the first in the realbench null, although the code
is the same, so a difference of that size is the floor of this setup; W1 sits
inside it. W2's medians are below 1 in both orderings, by less than the
spread of its null, and are not read as a gain. The compiled tier is not
affected: it refuses the four instructions, so it never sees them.

## Reading compact imports (2026-12-25)

**The question.** The core decoder now reads the import section as groups,
the way the compact import section writes it. The component linker reads a
core module's import names through that decoder instead of a reader of its
own that skipped each import's type, and it does so in
`wasm_component:prepare/1` and, for every core of a component, in every
instantiation. Does compiling a module, or preparing and instantiating a
component, get slower? The interpreter is not touched.

**Gates, written before measuring.**

- **C1, compiling.** `compilephases time qjs 5`, the total of the round with
  the lowest total: the median of the paired ratios, this branch over its
  parent deb54028, at or below 1.03 in each ordering.
- **C2, instantiating.** `componentinst instantiate filewrite`, microseconds
  per `instantiate/3` and `destroy/1` of a three-core Rust WASI 0.2 command:
  the same rule.
- **C3, preparing.** `componentinst prepare filewrite`, microseconds per
  `prepare/1`: the same rule.
- Six pairs per ordering, each launch in a fresh emulator, on the Mac mini
  with the 5-minute load average below 8 at the start and end of each
  launch, after a null set of the parent against itself whose medians are
  within 0.95 and 1.05 in each ordering.

**How.** The Mac mini, OTP 29.1.3, load average 1.7 to 2.4. Three trees from
`git archive`: the parent twice, for the null sets, and this branch at
ad364eb8, whose `src/` is the one merged; `componentinst.erl` copied into the
parent's trees so both sides run the same arm; each launch a fresh emulator.
Scripts and every launch in `raw/compact-imports/` (`drive.sh`, `pairs.py`).

| set | ordering | median | min | max |
| --- | --- | ---: | ---: | ---: |
| null, compile qjs | parent, parent | 1.0009 | 0.9903 | 1.0709 |
| null, compile qjs | reversed | 1.0014 | 0.9940 | 1.0326 |
| C1, compile qjs | parent, branch | 1.0040 | 0.9887 | 1.0119 |
| C1, compile qjs | reversed | 0.9997 | 0.9718 | 1.0090 |
| null, instantiate filewrite | parent, parent | 0.9968 | 0.9559 | 1.0102 |
| null, instantiate filewrite | reversed | 1.0098 | 0.9668 | 1.0217 |
| C2, instantiate filewrite | parent, branch | 1.0100 | 0.9710 | 1.0443 |
| C2, instantiate filewrite | reversed | 0.9891 | 0.9599 | 1.0121 |
| null, prepare filewrite (second) | parent, parent | 0.9925 | 0.9789 | 0.9966 |
| null, prepare filewrite (second) | reversed | 0.9983 | 0.9365 | 1.0097 |
| C3, prepare filewrite (second) | parent, branch | 0.9943 | 0.9816 | 1.3985 |
| C3, prepare filewrite (second) | reversed | 1.0155 | 0.9844 | 1.0556 |

All three gates pass. QuickJS compiled in 42.6 to 46.9 ms, and `filewrite`
instantiated in 236 to 263 us and prepared in about 123 us on either side.

The first prepare null was discarded, as the protocol asks of a bimodal
side: two of its parent's launches took 177 us against about 124 for the
rest (ratios 0.708 and 0.701). Its gate read 1.0009 and 1.0002 with one
branch launch at 179 us. The second null has one mode and passes; its gate
again has one branch launch at 177.5 us (the 1.3985), which the medians do
not move. The slow mode came from the parent's tree twice and from the
branch's twice, out of 72 launches of the parent and 24 of the branch, too
few to tell whether it is more frequent on one side; both sets are in
`raw/compact-imports/`, the first as `*-prepare.1.out`.

## Serving proc_raise (2026-12-28)

**The question.** `proc_raise` joins the preview 1 import map, which
`wasi_preview1:imports/1` builds for every instance, and `handle/5` gains a
clause, which every preview 1 call goes through. Does building the imports
with an instance, or a host call, get slower? The interpreter is not touched.

**Gates, written before measuring.**

- **R1, instantiating.** `pathbench inst_plugin_imports`, nanoseconds per
  `wasi_preview1:imports/1`, `wasm:instantiate/2` and `destroy/1` of the
  plugin, the minimum of five rounds: the median of the paired ratios, this
  branch over its parent d4aca7ba, at or below 1.03 in each ordering.
- **R2, a host call.** `pathbench p1_call`, nanoseconds per call of an
  export that calls `sched_yield`, which does nothing, so what is timed is
  reaching the function's clause: the same rule.
- Six pairs per ordering, each launch in a fresh emulator, on the Mac mini
  with the 5-minute load average below 8 at the start and end of each
  launch, after a null set of the parent against itself whose medians are
  within 0.95 and 1.05 in each ordering.

**How.** The Mac mini, OTP 29.1.3, load average 1.0 to 1.7. Three trees from
`git archive`: the parent twice, for the null sets, and this branch at
44c6c549, whose `src/` is the one merged; this branch's `pathbench.erl`
copied into the parent's trees so both sides run the same arms; each launch
a fresh emulator. Scripts and every launch in `raw/proc-raise/`.

| set | ordering | median | min | max |
| --- | --- | ---: | ---: | ---: |
| null, R1 instantiate | parent, parent | 0.9999 | 0.9989 | 1.0042 |
| null, R1 instantiate | reversed | 1.0016 | 0.9995 | 1.0046 |
| R1 instantiate | parent, branch | 1.0020 | 0.9996 | 1.0042 |
| R1 instantiate | reversed | 1.0000 | 0.9861 | 1.0052 |
| null 1, R2 host call | parent, parent | 1.0764 | 0.8465 | 1.2027 |
| null 1, R2 host call | reversed | 1.0051 | 0.9834 | 1.1196 |
| null 2, R2 host call | parent, parent | 0.9933 | 0.8390 | 1.0394 |
| null 2, R2 host call | reversed | 0.9663 | 0.8527 | 1.0635 |
| null 3, R2 host call | parent, parent | 0.9218 | 0.8955 | 1.0789 |
| null 3, R2 host call | reversed | 0.9503 | 0.8700 | 1.2333 |

**R1 passes.** The plugin instantiated with its imports in 77.2 to 78.4 us on
either side, and the null spread is under half a percent.

**R2 is inconclusive.** Its null failed three times, which the protocol
counts as neither a win nor a loss. The call took 333 to 418 ns, and the
launches of one tree spread over that whole range in steps (about 335, 355
and 385 to 415 ns) whatever the order, so a pair's ratio moves by up to 20%
with nothing changed; a 3% gate cannot be read through that. One scheduler
(`+S 1:1`) made each call slower (535 to 574 ns) and still spread 7%, so the
steps are not the schedulers. The three gate sets that ran beside the nulls
read 1.0203 and 0.9608, 0.9720 and 0.9941, 0.9486 and 1.0339; they are in
`raw/proc-raise/` and not read as a result. What the change puts on this
path is one more clause of `wasi_preview1:handle/5`, whose first argument is
an atom matched against literal atoms.
