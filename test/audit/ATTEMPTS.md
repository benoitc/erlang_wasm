# What was tried: kept, reverted and dropped

A record of the ideas tried on this runtime, what survived and what was
reverted, withdrawn or never built, with the numbers that decided each and,
where one exists, what would reopen it. It began with the Core Erlang tier and
`wasm_exec`, and now also covers allocation accounting, restore and recycling,
shared image pages and the worker request path. Read this before proposing an
optimisation, so you do not spend a day rediscovering something already
measured and thrown away. The numbers behind every claim here are in
`PERF.md`; this page is the index of decisions.

The first sections cover `391ea9a` through `cbe1ecb`; later sections name
their own branches and commits.

## What succeeded

**The tier itself.** WebAssembly lowered to Core Erlang, handed to
`compile:forms(_, [from_core, binary])`, loaded with `code:load_binary/3`, and
run alongside the interpreter. `bench/cross/loop.wasm` runs at **2.6
ns/iteration against the interpreter's 68.6**, and has held that across every
change since.

**Locals as Core variables and no run-time operand stack.** `local.set` is a new
binding rather than a tuple update; the operand stack is a compile-time list.
Control frames become Core functions and a branch becomes a tail call.

**Inlining the arithmetic.** Routing every operation through `wasm_exec:op2/3`
cost **12x**. The total operations are open-coded in Core with the wrap masks
inline; the partial ones (division, remainder, shifts) still route through
`wasm_exec` so that trapping behaviour has one implementation. 30.5
ns/iteration to 2.6.

**Direct calls**, taking coverage from 6% to 55% of QuickJS. A callee compiled
alongside the caller is a local apply, because BeamAsm compiles a remote call by
setting up an export entry in a register.

**Indirect calls**, 55% to 77%. `wasm_exec:indirect_target/5` is reused rather
than restated, so `undefined_element`, `uninitialized_element` and the type
mismatch stay one implementation.

**Bulk memory**, 77% to 83% of QuickJS and **100% of the Rust plugin**. The
interpreter's own clauses were rewritten to call the same helpers generated code
calls.

**Bounded atom pools.** Nothing derived from a module ever becomes an atom.
Module names come from a fixed pool of sixteen, function and frame names from
bounded pools, and `wasm_core_SUITE` asserts that naming every slot of every
pool creates no atoms.

**Four correctness and lifetime defects fixed**, including
`wasm_memory:copy/5` skipping its bounds check on a zero length.

**The instruments.** `bench/paths/subset.erl` (what a compiler could take),
`callcost.erl` (what the crossing costs), `coverage.erl` (what this compiler
does take, and what refuses the rest). Every one of them changed a plan.

## What failed and was reverted

**The leaf-function on-ramp.** The plan was to start with functions that do pure
integer arithmetic and make no calls. `subset.erl` priced it at **0.02% of
QuickJS by instruction**, 107 instructions out of 560,000. There is no cheap
on-ramp: a compiler that cannot call is worth nothing on real code. The
crossing became the first piece of work rather than the last.

**Parameter masking.** The one speculative optimisation in the plan. It
destroyed the sign: `i32.div_s(-10, 3)` answered 1431655762. Removed rather
than patched, because doing it correctly needs each parameter's declared width
and the generator does not carry it.

**Core variable names as tuples.** `{arg, 1}`, `{v, N}`, `{l, D, I}` all crash
`sys_core_fold`. Core variable names must be atoms or integers. Integers were
strictly better anyway: no atoms for variables at all.

**`frame_at/2`.** Strictly less list work, and it cost QuickJS **75%** (102.7 ms
to 181.8 across five interleaved pairs). Reverted. That was the third change to
the dispatch path that was obviously cheaper and measurably slower, which is why
`realbench` exists and why the synthetic loop is never the last word.

**Spinning call leases.** `wasm_code_slots:take/2` yielded until the exclusive
hold cleared. That terminates when the hold is one `soft_purge` and does not
when it is a whole compilation, so it deadlocked the suite. Made non-blocking,
answering `stale`. The test found a real design bug rather than a flaky test.

**Blocking on lifetime.** Code publication has to be atomic against a concurrent
compile of the same module. The first design let two processes reach it
together. Replaced with a slot transaction carrying a generation token:
`claim_loading/3` answers `{compile, Name, Token}` or `{resident, Name}` or
`loading`, and only the token holder may `publish/1`.

**Regenerating the spec manifest with `textwrap`.** It broke hyphenated atoms
(`skip-stack-guard-page` split across lines). Fixed with
`break_on_hyphens=False`, but the lesson is that generated Erlang source needs a
generator that knows it is Erlang.

**Dialyzer, twice.** The `compiler` application was not in the PLT, giving 46
false `Unknown function cerl:c_atom/1`. Then it caught a fabricated partial
`#st{}` built to fit `indirect_target/4`'s old signature, with `locals`, `fuel`
and `max_depth` undefined. The right fix was to change the signature.

**A function-to-module tuple in `#st.code`, for sharding.** To compile one wasm
module into several generated ones, the interpreter has to know which one holds
a given function. The obvious shape is a tuple indexed by function number, read
in `wasm_exec:do_call/4` instead of calling in to be told `{error,
not_compiled}` -- strictly less work on the path it replaced, and it removes a
cross-module call.

It cost **8% of a QuickJS run**, and the whole shape was built twice to find
out where: once with the tuple looked up in the process dictionary at the
crossing, once with it emitted as a literal into the generated code so there is
no lookup at all. Both measured the same 8%, so it is neither. Base-first and
head-first orderings both showed it, so it is not the running order either.
Generated code grew by 22 KB of 10.9 MB, so it is not size.

That leaves `do_call/4` itself, and this is the fourth time an extra call on
that path has cost far more than what it does: see the operand-cache entry
points, the threaded locals, and the `branch/3` traversal. The mechanism is
still unproven and `run/3`'s two hundred clauses are still the suspect.

**Reverted, and the design changed rather than the measurement.** Shards do not
need the interpreter to know where anything lives: shard 1's `invoke/6` can
call shard 2's by name, as a literal, when it is handed an index it does not
hold. The chain costs one call per miss *inside generated code*, and
`wasm_exec` is untouched. That is what to build.

**Chaining shards in generated code, instead of a tuple in the interpreter.**
After the tuple in `#st.code` cost 8%, the same problem was solved without
touching `wasm_exec` at all: each generated unit names the next as a literal and
hands over any index it does not hold. It works and it is tested, and one
mistake in it is worth keeping. The chain runs one way, so a crossing back into
the interpreter has to name the **head** of the chain rather than the unit it
left; naming itself meant a caller that re-entered in the middle could only
reach what was below it, and one call in five was silently interpreted.

The test for it had to be written three times. Identical answers prove nothing,
because a chain that does not chain falls back to the interpreter and answers
the same; asserting `entered` moved was what made it fail when the chain was
broken. Then the first version of that assertion was itself wrong, because
`compile_sync` builds at the *end* of an invocation and the call that triggers
it is interpreted.

**Still off by default.** It works on the calling process and fails through the
background compiler, two different ways, and neither reproduces from a harness
that skips the interpreted first instance. `PERF.md` has both.

## Numbers that were withdrawn

**The QuickJS benchmark arm never ran any JavaScript.** For its entire
existence it exited with `wasi_exit => 2`, a WASI usage error, and the result
was discarded rather than asserted. It was timing an argument-parsing failure
and calling it 300,000 JavaScript iterations. This build takes a file and
nothing else, so the script now goes through a preopened directory. The real
run was 24,920 ms against the 109 ms it used to report. As a deterministic
workload it still detected regressions, so what it caught was real; the label
was not.

**A 38.4 ms against 109.1 ms improvement**, measured with the tier on while
`wasm_jit:counts/0` said `entered => 0`. Unexplained, so never recorded.

**"1.33x faster with the compiled tier"** from `cbad77c`. That arm took
`best(2, ...)`, and the two runs were not draws from one distribution: repeating
QuickJS in one process is bimodal on collection time. The minimum landed on a
fast run for one arm and a slow one for the other. `realbench` now runs each
iteration in a fresh process and reports every run.

**Coverage predictions are systematically optimistic.** `call_indirect` was
predicted to take QuickJS to about 84% and took it to 76.6%, because
`memory.copy` refusals went 43 to 107 and `memory.fill` 0 to 31: they were
standing behind `call_indirect` in functions using both. The histogram counts
the *first* refusing instruction per function, so it is an ordering and not a
census. Do not predict the next number by summing rows.

## The four changes that made the tier pay, in order

Worth reading as a sequence, because each looked finished and was not.

**The boundary was a one-way door.** `wasm_jit:entry/3` ran only at depth zero
and `wasm_exec` never consulted the code slot, so the first refused function or
the first `call_indirect` dropped the whole program into the interpreter
permanently. Making it two-way took interpreted calls per QuickJS run from
23,069 to 1,013, and bought **nothing**.

**Floats.** 83% to 93% of functions. Bought nothing.

**SIMD.** 93% to 100%, and **9.0x**. One `v128.const` in the bytecode
interpreter had been keeping the hot function, and therefore the whole program,
out of compiled code.

**Compile economics.** 107 seconds inside the first call, to 22 seconds on
another process compiling only the 223 functions that ran. Nothing waits for it
now.

| | functions compiled | execution compiled | wall |
| --- | ---: | ---: | ---: |
| one-way boundary | 83% | ~0% | 1.0x |
| two-way boundary | 83% | ~1% | 1.0x |
| plus floats | 93% | ~1% | 1.0x |
| plus SIMD | **100%** | **100%** | **9.0x** |

**There is no partial credit.** One unsupported instruction anywhere in a hot
function keeps that whole function interpreted, and a language runtime's
execution concentrates in one or two functions. Finishing a subset is worth more
than growing it, and no static count can see that.

## Two defects the tests found

**A killed caller pinned its slot for ever.** A call lease is given back in an
`after`, which does not run for an untrappable kill, and killing a process is
how a runaway invocation is stopped here. Sixteen killed callers and nothing
could be compiled again for the life of the node. Found by
`wasm_jit_lifetime_SUITE` on its first run.

**And the obvious repair was unsound**, which `wasm_code_slots_SUITE` said
before it shipped. Treating `code:soft_purge/1` as the authority breaks the
window between taking a lease and entering the code, where reuse means running
the new module's function at the old module's index. `soft_purge` is also blind
to it twice over: it purges only code already marked old, so with nothing old it
answers `true` whoever is running. The fix was to stop excluding reuse and check
the slot generation inside the callee, which is atomic with the call in a way no
lease can be.

## What is failing now

**~~The tier buys nothing on QuickJS.~~** Fixed, in the four changes above. It is
8.4x, and the interpreter executes none of the program.

**~~The first QuickJS run in a node is 6.6x faster than every run after it.~~**
Solved, and it was not node-global. Repeating the workload in one process is
bimodal on collection time, about 1.7 s or about 13 s, against identical
reductions and byte-identical output. `msacc` settled it in one run by showing
collection rather than emulator time. A fresh process per run takes the spread
to 1.02x, and QuickJS actually runs in 1.6 to 1.8 s. Every 12-second figure
taken before this was an artefact. Still open: why it is bimodal, and why the
interpreter needs a 10-million-word heap for a workload whose live data is a
1.7 MB linear memory.

**The differential harness could pass without compiling its subject.** It
generated the module and compared it against the interpreter but never checked
that the exported function was in the generated unit, so a case the generator
quietly refused would have compared the interpreter against itself. Nothing was
slipping through, but that was luck. It asserts membership now.

**Shedding function bodies to shrink the heap.** The interpreter's process heap
peaks at 10 million words on QuickJS, and 25.5 MB of that is the decoded bodies
of the 1443 functions out of 1666 that are never called. Holding each body as a
slice of the module binary instead, and decoding it on first call, takes
`#module{}` from 35.4 MB to 0.9 MB. **It is a 10x regression**: 16.6 s against
1.6 s. The 35 MB was accidentally acting as a heap floor, and the real number is
that the interpreter allocates **1.4 billion words per run**, so collection cost
is set by heap size and not by live-set size. With `min_heap_size` at 4 million
words it is 2.3 to 2.6 s, better than the same heap without shedding. The work
is on the `lazy-bodies` branch; neither half ships alone.

**Closing over locals instead of passing them.** A control frame only needs a
local as a parameter if its body might reassign it; otherwise Core can close
over it. Correct, and it removes the scaling with local count entirely on the
synthetic loops: 15.6 nanoseconds an iteration at 120 locals down to 3.4, and a
256-arm dispatch loop from 10.2 to 4.9. **2.7% slower on QuickJS**, across five
interleaved pairs. It moves locals from a continuation's parameters to its free
variables, and a `letrec` with free variables is a closure: a frame entered once
amortises that away, a frame entered constantly pays it, and real compiler
output nests 257 deep. The fourth time the synthetic loop has disagreed with the
real module, and the first where the mechanism is understood.

**Raising `max_heap_size` to find a collection problem.** Three values, 1M, 4M
and 16M words, on the request runner, and none of them moved anything; the
conclusion drawn was that the runner's heap was not where the missing 26 ms of
a worker request went. It was, and this experiment could not have said so.
`max_heap_size` is a **ceiling**: the collector never sizes a heap from it, so
no value of it changes a collection count. The flag that matters is
`min_heap_size`, and with it the same request goes from 56.0 ms to 21.1 ms.
Recorded because the measurement looked clean, swept three values, and pointed
away from the answer.

**`+hms` standing in for a per-process floor.** The same finding was first
taken with the node-wide flag, which sizes the guardian, the reaper's children
and every other process in the emulator. It reproduces the effect and does not
measure the change that ships. Worth the distinction: `PERF.md` records a floor
set in place recovering a third of what the same floor set at `spawn_opt`
recovered, so where a heap floor is applied is a first-order question and the
two experiments are not interchangeable.

**A benchmark sweep with no control arm.** A CPython floor sweep over 400,000
to 4,000,000 words came back flat, 223 collections at every floor, including
the 400,000 that two other runs put at 97. It had no zero-floor arm in it, so
there was nothing in the run itself to say whether the floors were working at
all. A sweep of settings needs the off setting in it for the same reason a
comparison needs a null experiment.

**Looked for three times since, with the zero arm added, and not found.** The
three runs agree with each other to within 12% and give the ordinary curve at
every floor: 223 to 225 collections unfloored, then 97 to 99, 43, 29 and 19.
So the flat run stays what it was, a single unexplained result from a run that
could not check itself, and the entry stays as the reason to include a control
rather than as an open question. It is not worth a fourth run.

**A heap floor made a ceiling that had always been enough stop being enough.**
`capture_min_heap_words` at 2 M words with CPython's own
`py_reactor_adapter:limits/0`, whose `max_heap_words` is 16 M, kills the
capture about three times in four. The resolver's headroom check passes,
because that check is about the emulator rounding a floor up at *spawn*; what
kills it is that `max_heap_words` bounds the peak while a floor raises the
baseline the peak is measured from. Raising the ceiling to 32 M fixed it, three
runs for three.

Recorded for the failure's shape rather than its cause. It presented as
`killed` and nothing else, intermittently, after a ninety-second start, which
is close to the worst way a configuration error can arrive: the first three
attempts read as a flaky box and the fourth passed. `capture_elsewhere/2` now
answers `max_heap_words` and the floor in the error context when a capture dies
of `killed`, so the next person reads it instead of guessing.

**Three docs code blocks that had never been run.** `docs/javascript.md`,
`docs/lua.md` and `docs/python.md` each built a guest's source with
`~"one" "two"`, and adjacent sigils do not concatenate: it is a syntax error,
so all three examples failed to compile as printed. `<<"one" "two">>` is the
form that works and is what `wasm_wat_SUITE` already uses. Nothing catches
this, which is the point: the blocks were correct-looking prose for months.

**"The tier never engages on a reactor" was wrong, and the mistake was
measuring a background compile in requests instead of seconds.** The first
version of this entry reported `entered => 0` over 3000 requests through the
worker kernel and traced it to `compile/4` answering `retry` with no counter
and no diagnostic, which is true and is not the reason.

The reason is that **a reactor request is 21 ms against the command path's
~200**, so a given request count buys a tenth of the wall time, and the
compile of 264 QuickJS functions takes about 150 s whichever path asked for it.
3000 reactor requests is about two and a half minutes of *requests* but the
node exits when they finish. `the_tier_enters_a_compiled_worker` enters at
request 353 on the command path for the same reason in reverse: 353 requests
there is 76 s.

Every intermediate observation was real and every conclusion from it was
wrong:

| seen | read as | actually |
| --- | --- | --- |
| `compile/4` answers `retry` | the compile was lost | `claim_loading` said `loading`: the first compiler was still working |
| `counts/0` all zero, `diagnostics/0` empty | nothing happened | `retry` bumps no counter by design, and a compile in flight is not an outcome |
| a direct probe entered at request 70 | the kernel was at fault | the probe called `ready`, a trivial export, so it compiled almost nothing |

The last row is the one worth keeping. A probe written to isolate a component
has to run the *same work*, and `ready` against `handle` is not the same work
by two orders of magnitude. It made a 150-second compile look like a
one-second one and turned "slow" into "broken".

What made it visible in the end was dumping `wasm_code_slots`'s own table and
`supervisor:count_children(wasm_jit_sup)`: one slot `{loading, Key}` and one
live compiler says "in progress" where every counter says "nothing happened".
`workerbench`'s `tier` mode now waits on a **wall-clock** deadline, driving
requests while it waits, because the tier advances when calls happen.

**~~And the answer the corrected measurement gives is still no.~~** It was, and
for a reason that has since been fixed. The tier entered at request 3295 and
then 31 requests in 32 kept interpreting, because adoption was gated behind the
same `hot/2` counter that triggers compilation and a reactor builds a fresh
instance per request. `wasm_jit:maybe_adopt/3` now asks about residency first
and consults the threshold only when nothing is resident; `PERF.md` has the
three-guest measurement.

**Two ways of fixing it that were rejected before the one that shipped**, both
recorded because each is the obvious first idea:

- **`compile_after => 1` as the default.** It would have made adoption
  immediate by making the threshold trivial, and broken the other thing the
  threshold does: compilation would start from a single unrepresentative first
  request, so `wanted/2` would compile whatever that request happened to touch.
  It would also have re-checked residency, and with it `claim_loading/3`, on
  every call while a compile was still in flight. The two decisions had to be
  separated, not collapsed.
- **Adopting inside `wasm:restore/3`.** Tempting because restore already holds
  the module handle, and wrong because it pays a manager round trip for every
  instance including those that never make a call. `entry/3` reaches the same
  answer on the first call and charges only instances that do.

**And one measurement design that was rejected**: pricing the added residency
lookup off the prewarm population. Prewarm contains the background compiler,
and the two revisions do not even reach residency after the same number of
requests, so the samples are not comparable. A no-compilation control arm --
tier on, `compile_after` above every call the arm makes -- prices the lookup
and nothing else, and put it at 0.15%.

**A sharded compile cannot be cached without a bigger key, and is not.**
`wasm_code_cache:key/6` carries the module's identity, the ABI, the slot, the
quality, the function set and the stamp. A sharded artifact also embeds `Head`,
the module a crossing re-enters through, and `Elsewhere`, which says where the
other functions live, and the key describes neither. A cached shard could
therefore be adopted into a chain headed by a different module than the one
compiled into it, so `cached/6` only looks for a single-unit compile.

`no_shard_of_a_sharded_compile_is_cached` is what holds that, and it was itself
watched to fail on a parent where the *last* shard was cached: `build/8` passed
`tl(Mods) ++ [undefined]`, so the final shard had no `Next` and took the
cacheable branch.

It is a real warm-start cost and not only a safety note: a guest large enough
to split across units recompiles on every node start however warm the cache is.
Closing it means **extending the key to cover `Head` and `Elsewhere`**, which is
a change to what a cache entry means rather than a missing argument, and it
belongs with the cold-start work rather than with the directory's trust model.

**~~An image is unreadable on a node that has not interned `funcref`.~~**
Found, diagnosed and fixed. Recorded because the shape of it is general and the
symptom was silent.

Every `coldnode` arm for CPython exited on the harness's guard --
`{worker_captured_rather_than_loaded, 104035, 20000}` -- with a 2.6 MB image
for that exact configuration already filed where the worker was looking. Not
the key: it computes to exactly the filename on disk. The load refused:

```erlang
#{kind => snapshot_unknown_atom, class => malformed,
  msg  => <<"the image names an atom this node does not have">>,
  ctx  => #{name => <<"funcref">>}}
```

`wasm_snapshot_file` decodes atoms with `binary_to_existing_atom/2` so nothing
in a file can mint one, which is right. CPython's captured tables hold
`funcref`. And on a node that had just started the application that atom did
not exist -- `binary_to_existing_atom(<<"funcref">>, utf8)` raised `badarg`
straight after `application:ensure_all_started(wasm)`.

**So whether an image loaded depended on which modules the emulator happened to
have loaded**, because loading a module is what interns its literals and Erlang
loads lazily. Nothing about it was specific to CPython: any image whose tables
hold a `funcref` was exposed, and QuickJS and Lua loaded only because something
had interned it first. `lookup/2` turns every failure into a miss, by design,
so the whole thing presented as a silent hundred-second capture.

`own_atoms/0` now lists the six atoms an image's own values can contain, as
literals in that module, so they exist from the moment the decoder is loaded --
which is before it can decode anything. The set is exactly what
`wasm_snapshot:admissible/2` admits. An atom a *hook* kept still has to exist
already, because that one really does come from outside. Worker start:
**104,035 ms to 1,134 ms**.

**The test needed a node of its own, and the first version of it was vacuous.**
In the suite's node everything is loaded long before a case runs, so the
property cannot be asked there; `every_atom_an_image_holds_exists_once_the_
decoder_is_loaded` starts a `peer` with `standard_io` (a named peer wants
distribution, and the suite is `nonode@nohost`), loads only the decoder, and
checks each name. The first attempt read the list *from `own_atoms/0`*, so
deleting `funcref` from the fix deleted it from the test in the same motion and
the case went on passing. It carries its own literal list now, and asserts the
two agree.

## Open, and each a decision rather than a task

**~~The rest of the memory path.~~** Done. A load or a store is generated inline
for the ordinary case -- in bounds against this handle's own view, not
straddling a word -- and everything else still calls `wasm_exec`, which is
unchanged and remains the only path that can trap. It also required a *private*
memory for a while, which meant it never ran at all; see below. 43% off a store and a load, five interleaved pairs
agreeing in direction. The coupling is a header of field indices with a test
asserting they match the record, so adding a field fails a test rather than
reading the wrong word.

**Multiple shards per module.** Compilation is one shot: a function that first
runs after the module was built stays interpreted. Needs a function-index to
slot mapping that single-slot adoption does not have, and a phased workload to
measure, which does not exist as a fixture. Reopen with a guest of two phases
whose second phase spends real time in functions the first never reached.

**The interpreter's heap.** Repeating a real module in one process is bimodal on
collection time. A fresh process per invocation is reliably fast; shedding
function bodies plus a heap floor was the fastest measured and still alternates.
Which to adopt depends on how an embedder runs invocations, and the `lazy-bodies`
branch holds the shedding half.

**The artifact cache.** Where it lives, what evicts it, and what it trusts are
the questions, not the code. **What evicts it is now answered**: oldest first
past a total size, in `wasm_file_cache`, shared with the snapshot image store
which had no cap at all until that was lifted out. Where it lives and what it
trusts are still open.

**Turning the tier on by default.** Every gate item passes and the answer is
still no: 8.4x on a language runtime, flat on a plugin, and tens of seconds of a
core spent on a guess a default cannot make.

**Choosing the compiled set by how much work a function does.** The tier
compiles every function that ran. Leaving QuickJS's Rust wrapper out cut the
cold compile by 16 to 17% for a 1 to 2% warm slowdown; leaving its parser out
cost 6 to 7% (`PERF.md`, "Leaving hand-picked functions out of QuickJS's
compiled set"). Calls and loop back-edges cannot tell the two apart, so a rule
needs the work each function does in its own body while interpreted, set
against a cheap estimate of its compile cost such as body size. Gates already
written for it: the selector frozen before it is tested on request paths it
did not observe; cold compile at or below 0.90 on a declared target; warm
requests and interpreted execution with the profiling on at or below 1.03;
time from the first request to the first compiled response at or below 1.03.
Reopen with a counter of interpreted work per function whose cost on the
interpreted path is measured.

**Placing shards by call edges, and caching a shard set.** Four units compile
QuickJS 3.6 times faster and run about 16% slower, because calls between
units cost more (`PERF.md`, "Shards: 3.8x to compile, 1.5x to run"), and a
split compile is never cached (above). Reopen with a profile showing that the
calls a partition cuts take more than 5% of warm time; measure compile time
from the trigger to publication on the same functions on both sides.

**Finding a cached artifact before preparing the compile.** `wasm_jit:unit/2`
lowers every selected function to compiler input before `cached/6` looks up a
key that needs only the function numbers. Reopen if, on a confirmed cache
hit, that preparation is more than 10% of a restart's time to the first
compiled call. An earlier lookup must use exactly the function set the key
holds today.

## The memory path, measured against wasmtime and wasm3

**~~The compiled tier is 60x slower than wasmtime.~~** Not uniformly. Arithmetic
is 3.33 ns an iteration and a call 6.3 ns, both faster than wasm3 and 4.6x and
7x Cranelift. Memory was 125.9 ns a store-and-load against wasm3's 4.3, and it
was the whole gap.

**The inline memory path had never executed.** Its guard required a *private*
memory and `shared_mems/1` publishes anything imported or exported, which every
toolchain's memory is. Fixed, with the short-circuiting guard: 125.9 to 48.5 ns
traced, 29.0 clean. QuickJS 208 ms to 168.

**Hoisting the memory handle is worth 1.15 ns, not tens.** It was the standing
open item here. Hand-written Erlang with the handle and its fields bound once
outside the loop: 33.04 ns against 34.19 refetching per access. `element/2` on a
known tuple is about one instruction. Removed from the list rather than done.

**One `atomics` slot per i32 is blocked, not declined.** It would take the store
floor from 22.7 ns to 10.35 at 2x the footprint, and `update_word/4` CAS-loops
on a whole 64-bit element to make `i64.atomic.rmw` atomic. Two slots cannot do
that. The aligned splice took 6.3 of the 16 ns without the trade.

## Instantiation and the call boundary

**A module's functions were built once per instance.** `compile_fn/4` depends
only on the module and its cached validation context, and instantiation lowered
every body again: about 85% of it. One entry keyed on the module, the same cache
`wasm_validate:cached_context/1` keeps. 317 us to 75.

**The compiled entry was rebuilt on every call**, and its lease did an
`ets:lookup` to re-check a slot key that the stamp inside generated code already
covers. Cached per instance under a bare reference; the row lookup stays only
for a `reference()` identity, which needs the generation. 373 ns to 304.

**Bulk memory resolved the chunk per eight bytes.** 4 KB `memory.copy` 12.5 us
to 5.1, which is the two-`atomics`-per-word floor.

**Lazy chunk allocation is not available.** 68 us of the plugin's instantiation
is allocating chunks, but a memory handle is immutable inside `#mut{}` and
`store_at/6` answers `ok`: publishing a newly allocated chunk means threading a
new `#mut{}` out of every store, which gives back more than it buys, or reading
the ETS cell at 37 ns per access. Stores not touching `#mut{}` is what makes the
`Mut1 =:= Mut` skip worth 177 ns of a 386 ns call.

## Rules these attempts produced

Measure the coverage of a restriction before designing around lifting it.
`subset.erl` killed one plan outright and halved a pool bound in another.

Run `realbench` on QuickJS and the plugin for anything touching the dispatch
path. The synthetic loop has said nothing while a change cost 70% or 75% three
times.

Assert that a benchmark arm did the work. One that cannot fail will report a
number for a run that did not happen, and did, for as long as it existed.

Assert that generated code was entered. Every failure in this design falls back
to the interpreter, so a green run and a good number prove nothing on their own.
That is what `wasm_jit:counts/0` is for.

Run each iteration in a fresh process, and never take a minimum across runs.
Repeating in one process is bimodal by 7x on collection time alone.

A live set and an allocation rate are different problems and look identical from
the outside. Both show up as collection time. Measure words reclaimed per run
before deciding which one you have: 1.4 billion of them said the answer was
allocation, after a 35 MB live set had made a convincing case for the other.

Count what executes, not what exists and not what is entered. Coverage said 93%
while 1% of instructions ran, and function-entry counts said the opposite of the
truth because a function entered once that loops for a second looks like a
function entered once. `bench/paths/tiered.erl` counts dispatches.

Reach for `msacc` before theorising about a timing anomaly. It partitions the
time into collection, emulator, port and auxiliary work in a single run, and it
answered in one run a question that four hand-built experiments had got wrong.

Reuse the interpreter's implementation rather than restating it in the
generator. Every trap, bound and width then has one definition, and the
conformance suite checks both paths at once.

Check the load average first. This box swings between 4 and 84.

State which run in the emulator a number came from. The first wasm run in a
fresh emulator and the fourth are 2.4x apart on identical work, because the
first one pays 183 major collections where the others pay one. A fresh process
per iteration is not enough on its own; `benchlib:in_process/1' gives you that
and not this.

## Block accounting for bulk array operations

**Charging a whole chunk of a bulk operation with one `wrote/2' instead of one
per element.** Measured before designing it, and the measurement is why it did
not get designed. Removing the per-element charge *entirely* is worth exactly
**1.0 reduction an element** on all three arms (`array.fill' sparse and dense
6.0 to 5.0, `array.copy' 7.0 to 6.0) and nothing at all in reclaimed words. In
time that is `atomics:add_get' at **4.8 ns net** against the two ETS operations
beside it at about 36 ns each, so the counter is about 6% of an element.

That 1.0 is a ceiling, not a saving: a chunk scheme still has per-chunk work.
And the version that just calls `wrote(H, Words)' once per chunk is wrong three
ways, none of which the interval size fixes:

- **`Extra' is checked and never reserved.** `wasm_keeper:ceilings/6' says so
  itself. Two callers can have chunks approved against the same pre-write
  measurement and then both write them. Per-element charging bounds each
  unreserved approval at 12 words; a chunk raises it to the chunk.
- **A chunk overestimates a dense overwrite.** A fill over rows that already
  exist adds little or no ETS memory, and a chunk-sized `Extra' asks the keeper
  to refuse as though all of it were new. That is a false refusal the current
  path does not have, and the dense arm exists to keep it visible.
- **A chunk size does not place a reconcile.** `crossed/2' depends on the
  counter's phase, so a chunk no larger than the interval does not guarantee a
  crossing inside it. A block scheme has to say how it aligns to the counter,
  not only how big it is.

The only correct shape is a keeper reserve, commit and abort for prospective
heap words, which changes the keeper's protocol. It is worth 6% of a bulk
element, so it waits for a reason better than that.

Measure the null before designing the optimisation. Deleting the thing you
mean to make cheaper takes one edit and bounds the whole design's value.

**Avoiding `uns(64, _)` in `i64.shr_u` with a case on the shift count.** Two of
the three cases genuinely do not need the mask: a non-negative value shifts
arithmetically, and a negative one shifted by six or more is
`(A bsr Sh) + 2^(64-Sh)` exactly, with both the addend and the answer inside
the immediate range. It is correct -- 187 pairs across every boundary agree
with the interpreter, with generated code entered 187 times -- and it is **two
to three times slower** than the mask it replaces: shift by 1 went 30.16 to
63.73, shift by 47 went 0.61 to 1.15, and the signed control did not move.

The three-clause case is what costs it. `wrap(64, bsr(uns(64, A), Sh))` is
branch-free, and the SSA type pass evidently does better with it than with
anything guarded. That is the same lesson as `wrap_sum/2` read backwards: a
guard helps when it *tells* the compiler a range it could not infer, and hurts
when it hides one it could.

The measurement that justified trying was also wrong, which is the other half
of this entry. See below.

A per-instruction snippet measures nothing unless the optimiser cannot remove
it, and there are four separate ways it can. `perinstr` reported 0.00 for ten
new rows twice running -- `(drop ...)` is dead code, a loop-invariant operand
is hoisted out of the loop, forty independent `local.set $t` are thirty-nine
dead stores -- and then, worse, reported a *number* for a row that was still
loop-invariant: the counter was xored into bits 0 to 17 and the instruction
under test shifted them away. That version read 0.74 signed against 30.71
unsigned and the 43x was reported as a finding. The honest pair is 26.05
against 30.16.

Accumulate into the local you read, and vary a part of the operand the
instruction keeps. `run_case/3` flags anything under 0.05 ns, which catches the
first three failures and not the fourth; the fourth is caught only by reading
each unsigned row against its signed twin, which is why they are laid out in
pairs. Four rows already in that file trip the flag.

**Measuring lowering with the sizing instrument still in the window.** The
experiment that reported lowering at 39% of a QuickJS request had the isolation
right and the build wrong: the cold arm ran an instrumented `wasm_instance`
whose `body_of/2` called `erts_debug:size/1` on every lowered body, and the
pre-lowered arm ran the same call in its setup, where nothing is counted. The
difference between the arms was the instrument, not the runtime.

`erts_debug:size/1` allocates 172 words for every word of term it walks:
34,490,334 words a call on a 200,000-word list. On 725,535 words of retained IR
that is the whole 20.6 M the experiment attributed to lowering. Clean, lowering
is 764,533 words, 2.7%.

Nothing in the run looked wrong. Both arms produced the right reply, the
estimator validates to 0.0%, the pre-lowering demonstrably happened, and the
two numbers were 20 M apart. A subtraction between two arms is only as clean as
the code they *both* load: a module reached through `-pa` is part of the
measurement. `bench/paths/pyarms.erl` prints `code:which/1` for `wasm_exec`,
`wasm_instance` and `wasm_jit` on every arm, and reproduces both the wrong and
the right numbers by that path alone.

**`erlang:trace_pattern/3` on a module the emulator has not loaded matches
nothing.** It answers 0 rather than an error, and `trace_info/2` then reads
`undefined`, so a dispatch count comes back as a missing value instead of a
failure. `bench/paths/tiered.erl` never hit this because it warms the workload
first; anything that sets the pattern before the first call has to
`code:ensure_loaded/1` and match the 1 that `trace_pattern/3` returns.

**A trace pattern set on a module the emulator has not loaded, twice in one
session.** The second time it produced a whole wrong mechanism. Probing why a
compilation never happened, `erlang:trace_pattern({wasm_jit, compile, 4}, MS,
[local])` answered **0** because `wasm_jit` was not yet loaded, so `compile/4`
never appeared in the trace and the conclusion was "the worker never received
its work, so the ask dies with the process that raised it". That went into
`PERF.md` as a finding.

With `code:ensure_loaded/1` first and the pattern's return matched against 1,
the same arm shows `compile/4` entered and the compiler still running at 45
seconds. The real answer was that QuickJS takes 165 seconds to compile and the
watch had been given 60, and that CPython threw `{limit, too_many_functions}`.

Match the 1. `trace_pattern/3` returning 0 and `trace_info/2` reading
`undefined` are the same shape as a runtime that does nothing, and a trace that
matches nothing will confirm any story told about it.

**Pointing `compile_whole` at CPython.** With the name pool at 4096 the
four-unit ceiling is 16,384, so CPython's 11,447 eligible functions are no
longer refused and the compiler starts on all of them. It reached **33 GB
resident on a 48 GB box in eleven minutes**, with 66 MB of memory free, 0% CPU
because it was paging rather than compiling, and nothing published. Killed.

The ceiling bounds the *names* a unit may use. It says nothing about whether
`compile:forms/2` can build what is under it, and for a 25 MB guest it cannot.
`docs/compiled-tier.md` already called the option affordable only on
specification modules; this is the number behind that sentence.

Compiling what ran, which every default does, is 2,333 functions, 1,105 seconds
and a fraction of the memory.

**A `max_heap_size` fuse on the compiler.** The plan was to cap whatever runs
`compile:forms/2` so a guest nobody anticipated dies as a killed compiler rather
than as a paging node. Measured on QuickJS at one unit, the process `wasm_jit`
spawns peaks at **0.34 GB of heap** while the node reaches 6.19 GB: the work is
not there. `compile:forms/2` spawns a process of its own by default and runs
everything in it, and nothing we set reaches that child.

`no_spawn_compiler_process` moves the work into our process, where the cap can
see it -- 4.16 GB -- and costs **293 seconds against 167**, on the same box at
the same load. The child was never collecting: it allocates, returns the binary
and exits, and a dying process frees its heap for free. Living through the
allocation means paying for the collections.

A fuse that sees 0.34 GB of a 6 GB compile is not a fuse, and 75% of compile
time is too much to buy one. Neither shipped. What is left open is bounding
compile memory at all, and the obstacle is not the number: it is that the memory
is spent in a process only the OTP compiler can configure.

## Reusing a destroyed instance's memory for the next restore

**Handing the next restore the page chunks the last request's instance used,
zeroing only what that request wrote.** Not built, because the second half has
no cheap implementation. Measured on a CPython restore (42 MB of linear memory,
43 chunks of 1 MiB):

| | alone | 14 at once |
| --- | ---: | ---: |
| whole restore | 12 ms | 22 ms |
| allocating and first touching 43 fresh chunks | 4.0 to 4.4 ms | 11.1 ms |
| the same with `+MMmcs 30 +MMamcbf 1000000` | 2.4 ms | 5.2 ms |

eprof puts nearly all of the rest in `wasm_memory:scatter_run/3`, one
`atomics:put/3` per 64-bit word of the image's non-zero runs, 924k of them.
That part a reused chunk still has to do.

What a reused chunk also needs is every word the request wrote outside those
runs set back to zero, and nothing records which those are. Without a record
the only safe reset is all of it: 5.2M `atomics:put/3` calls, about 60 ms, five
times the allocation it would replace. A record means a write barrier, one
more operation on every guest store, on the path where three smaller changes
have cost about 70% on QuickJS. Guessing is not an option either way: a word a
reset misses is one tenant's data in the next tenant's memory.

What was done instead: `restore_ahead` takes the restore off the request's
path when the worker has idle time (14.8 ms of deliver and restore becomes
38 us), and `docs/tuning.md` gives the allocator setting that halves the
allocation under concurrency. A write barrier would be worth revisiting only
with a design that costs the store path nothing measurable on QuickJS.

**Reading the request's context from a host call instead of a staged file.**
Not built. With staging raw, the stage phase of a CPython request is 0.67 ms of
52, and a host call would change each adapter's guest side for that.

## Copy-on-write memory for restored images

**An instance whose memory is references to an image's immutable chunks, each
copied on its first write.** Not built. Built instead: the fallback the same
plan named, reusing the destroyed instance's chunks and rewriting only the ones
it wrote. Two things decided it.

The first is where a store finds its chunk. Generated code reads the memory
handle out of `#mut{}` on every access and never rebinds `#mut{}` on a store
(`wasm_core:access/7`). Copying a chunk on first write changes the chunk tuple,
so every store would have to be able to answer a new `#mut{}` and the code
after it would have to use that one: a structural change to the generator on
the path where three smaller changes have cost about 70% on QuickJS. The
interpreter, the bulk operations and host writes through a call's context
would all need the same.

The second is that it would not save what it promises. A CPython request writes
44 of the image's 640 chunks of 64 KiB. Copy-on-write copies those 44 during
the request, at one `atomics:get` and one `atomics:put` a word, about 3.5 ms;
the fallback rewrites the same 44 at the next restore, which `restore_ahead`
takes off the request's path. Both need a check on every store. So the cheap
restore copy-on-write offers is paid back, with interest, inside the request.

What the fallback costs is a mark per store, measured on a loop of `i32.store`
and `i64.store` in generated code (`bench/paths/storebench.erl`), interleaved,
minimum of nine:

| | ns per store |
| --- | ---: |
| before | 12.3 |
| a memory that does not track | 12.6 |
| a memory that tracks, `atomics:put` every store | 17.3 |
| a memory that tracks, `atomics:get` first | 16.7 |

The read-first version is what shipped. A memory only tracks when a restore
asked to recycle, so everything else pays the field test alone.

## Four slots for a word: 32-bit `atomics` slots for private memories

**Private memories storing 4 bytes per `atomics` slot instead of 8, so no slot
can hold a bignum; shared memories unchanged, because a 64-bit atomic
read-modify-write needs one slot.** Built as a spike against 0.7.0, not landed.
It passed the suites except the one that bounds a page's allocation, which is
the doubled storage it costs.

It did what it was for. QuickJS read no bignum words at all (648k per run
before), its collection share fell from 15.0% to 8.5%, and the byte
read-modify-write kernel went from 73 to 25 ns. Gates set before measuring,
against 0.7.0, five interleaved pairs, minimums:

| gate | result |
| --- | --- |
| QuickJS compiled at least 10% faster | 10.9% faster, pass |
| CPython request no more than 3% slower | 2.4% faster, pass |
| restore no more than 20% slower | +46% in a request, +65% alone: **fail** |

Every recycled restore re-laid 69 chunks of 64 KiB at one `atomics:put` a
slot, so halving the slot doubled the puts (508k to 1,016k). Re-gated on
top of 4 KiB recycling (below), the recycled restore came to +19.4% on
minimums with one pair of three at +20.9%, and a fresh restore stayed at +68%:
it lays the whole image, and twice the slots is twice the puts.

What a worker sees, CPython, the 32-bit build on 4 KiB recycling, three
interleaved rounds:

| | 0.7.0 | 32-bit slots |
| --- | ---: | ---: |
| one caller, p50 | 32.3 to 33.4 ms | 29.5 to 30.1 ms |
| first request of a new worker, p50 | reference | +16% |
| backing memory per worker | 45.6 MB | 91.1 MB |
| throughput, same memory budget (14 against 7 workers) | 202 to 231 req/s | 189 to 192 req/s |

Faster per worker, slower per megabyte, slower to start. It stays a possible
opt-in for memory-rich, long-lived, CPU-bound guests; as a default it fails a
gate set before it was measured. Landing it would also need the keeper to
charge a private page as two, which the spike did not do.

## Recycling at a finer grain

**Recycled restores re-lay 4 or 16 KiB chunks instead of 64 KiB.** A CPython
request dirties 69 chunks of 64 KiB (4.06 MB) but writes only 323 distinct
blocks of 4 KiB (1.3 MB), 170 of 16 KiB. Built as spikes, not landed.

Making the chunk smaller made the restore faster and multiplied the arrays: a
CPython memory is 10,240 of them at 4 KiB and 2,560 at 16 KiB, against 640,
and several costs follow the array count rather than the bytes. The first
spike's destroy took 0.75 ms instead of 0.07: rebuilding the kept-chunk tuple
(`clean_only/1`, 264 us), then a collection of its temporaries. The kept map
grew from 2,507 words to 40,651 and was copied through four processes per
request. Three fixes (a one-pass rebuild, the kept map sent runner to worker
and pulled by the next runner, the dirty array reused) took destroy back to 132
and 48 us. The gates, set before measuring, against 0.7.0:

| gate | 4 KiB | 16 KiB |
| --- | --- | --- |
| recycled restore faster | 6.0 to 3.5 ms, pass | -24%, pass |
| one caller, p50 no more than 1% slower | -4%, pass | -3%, pass |
| QuickJS flat | pass | pass |
| first request of a new worker, p50 no more than 3% slower | +10%, **fail** | +8%, **fail** |
| first request after `recycle_idle`, no more than 3% slower | inconclusive | inconclusive |
| memory per worker no more than 3% more | +12.9%, **fail** | +4.7%, **fail** |
| throughput under the same memory budget | unreadable on this box | unreadable |

A fresh restore allocates every array, and each `atomics` array costs about
292 bytes beyond its payload. The first-request and memory failures are the
array count, and no fix to the recycling path touches them.

**A throughput collapse that was the box.** With 12 workers and 64 callers
the fixed 4 KiB build ran below 0.7.0's slowest run in 6 of its 8 pool runs,
as low as 107 to 112 req/s. Worker queues stayed at 3 at most, callers never
saw `busy`, the pull took 0.30 to 0.47 ms and every restore recycled. A rerun
put the collapse on the build without the fixes instead: the same reductions
per request, done at 248M a second against 284 to 360M in the healthy runs,
and 0.7.0 had a bad round too. Twelve to fourteen busy workers on ten
performance cores, with `mediaanalysisd` at 235% CPU, is what it measured.
Pool numbers on this box need `+S 10:10` and at most ten workers, or rounds
discarded when their reductions a second fall well below the build's median.

## Repairing written blocks in place

**Keeping 64 KiB chunks, marking writes per 4 KiB block, and overwriting each
written block with the image's bytes instead of discarding its chunk.** Not
built. It would keep the array count, and so the first-request and memory
costs above, where 0.7.0 has them, for a restore estimated at 3.5 to 4 ms
against 6.

Declined on isolation. Today a written chunk is thrown away: the dirty half of
recycling is structural, and only the clean half rests on the marks. Repairing
in place moves the dirty half to bookkeeping too, so the guarantee becomes
"the marks were right and the repair was complete" rather than "that memory is
gone", and a request's bytes would stay in the node until the repair ran. About
5 to 7% of a CPython request was not judged worth that in a runtime whose case
is being plain Erlang.

## Compiled-tier gaps the guests do not need yet

**Inline f64 arithmetic, a cheaper call convention (an inline depth check,
bare results from functions that cannot change `#mut{}`), and `call_indirect`
resolved inside a unit.** Not built. Each closes a gap `bench/paths/gap.erl`
shows (4.1x, 6.4x, 30x against Erlang), and each is under 1% of a compiled
QuickJS run and of a CPython request: 1.3k float operations, 23k depth checks
and 5k indirect calls a QuickJS run. Worth building when a guest that spends
its time there turns up, and not before.

The call convention has since been built, together with an unsigned i32,
to bring compiled code level with plain Erlang rather than for a guest: see
PERF.md, "Compiled calls as cheap as plain Erlang". As predicted, QuickJS
and CPython moved by little (0.996x and 0.906x). Inline f64 arithmetic and
`call_indirect` inside a unit have since been built too: see PERF.md, "Typed
frames, unsigned loads, inline f64, local table calls".

## Loading cached compiled code at worker start

**A function-set manifest beside each code-cache artifact, read at worker start
to load the artifact before request 1.** Built and withdrawn. The code cache
stored a `.set` manifest naming the functions an artifact held, the part of
the key a new node cannot know; `wasm_jit:preload/2` read it, built the key
and loaded the artifact, and a `compiled => true` worker called it at start.
It went through an `async` mode that loaded after request 1 answered, a
`wait` mode, and a binding of the load to the last scheduler.

It worked: request 1 ran compiled on Lua, QuickJS and CPython. The first
worker on a node started 0.2, 1.0 and 2.7 s later, which is
`code:load_binary/3` of the artifact. `PERF.md` has the runs under "A
compiled worker's first request, with the code cache warm" and the two
sections after it; `bench/paths/firstreq.erl` is in the git history.

Withdrawn because it bought compiled code from request 1 instead of request 9
to 21, once per worker and node, for about 300 lines and a change to what a
worker start costs. The `async` form kept clear of requests only through
`process_flag(scheduler, N)`, which OTP does not document. If it returns, it
belongs to a build-and-boot lifecycle, where a release loads its compiled
code before it takes traffic, and not to the worker.

It returned there, 2026-11-29: `wasm:precompile/2` builds a unit file at build
time, and `wasm:preload/1` loads it at boot, called by the release and not by
the worker. `PERF.md`, "Compiled code built ahead of time", has the runs.

## Shared image pages: what was left out, and the constants

**Images for fresh instantiation, built from a module's data segments.** Not
built. A restored memory shares its image; a freshly instantiated one could
share an image of its data segments the same way. Segment offsets can read
imported globals and segments can target imported memories, so only a prefix
of constant, own-memory segments could be imaged, and the image would need an
owner and a budget tied to the module's lifetime rather than a snapshot's.
Every worker restores, so no guest needs it to benefit; worth building when a
host that instantiates per request turns up.

**One image per file rather than per worker.** Resolved on `pool-image`, not
by the store. A worker loads its image from the snapshot store itself, so
fifty workers on one file held fifty copies of its pages;
`bench/paths/densitybench.erl` reports that as image duplication. A store
handing out one loaded image per file would have been node-wide state, the
registry tried on the `shared-image` branch and reverted. Instead the
embedder holds the image: `wasm_script_worker:prepare/2` loads or captures it
once and every worker started with `prepared` takes its own hold on it
(`PERF.md`, "One image for a pool"). Fifty workers now hold one image. A
worker started without `prepared` still loads its own, as before.

**The constants**, each fixed and none an option:

- a page of 4 KiB, what one first write copies. The probe that motivated the
  change counted a CPython request writing about 200 such pages, against 64
  of 64 KiB, and a fault copies sixteen times less at 4 KiB.
- arena chunks of 64, 128, 256 and 512 KiB, then 1 MiB each: about four keeper
  transactions for 200 written pages, and at most one partly filled chunk
  charged ahead of its writes.
- a ceiling of 2^20 pages on one memory of a loaded file, which bounds the
  image's tuple at 8 MiB when `max_snapshot_bytes` is `infinity`.

## Restored memory in an mmap region: B, deferred

**Linear memory as an mmap region over the image, copied on write by the
kernel, through a NIF.** Built on `mmap-pages` at `435bace` and passed the
full ct. Not chosen: it lost the density clause of the rule written before the
arbitration (`PERF.md`, "Shared pages: the page table against the mmap NIF"),
and won every other one. A4 ships first; B is deferred, not merged in a
switched-off state.

At `page_limit` 4096 on macOS, B fit 83 CPython script instances against A4's
124, and 124 `py_entry` instances against 455: about 33 budget pages an
instance against about 9.

**The gap is the 16 KiB host page.** Charged pages per instance, by ledger
key (`test/audit/raw/shared-pages/density-breakdown/`):

| guest | system | backend | table | arena | growth | instances |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| py | macOS | paged | 2 | 31 | 0 | 124 |
| py | macOS | mmap | 2 | 47 | 0 | 83 |
| py_entry | macOS | paged | 2 | 7 | 0 | 455 |
| py_entry | macOS | mmap | 2 | 31 | 0 | 124 |
| py | Linux aarch64 | either | 2 | 31 | 0 | 124 |
| py_entry | Linux aarch64 | either | 2 | 7 | 0 | 455 |

- On Linux, with 4 KiB host pages, the two backends charge the same pages
  and fit the same instances.
- On macOS a `py_entry` request writes 70 host pages of 16 KiB, about 1120
  KiB, where paged copies 90 slots of 4 KiB, about 360 KiB. Credit bought in
  doubling chunks then rounds that up: 33 pages against 9.
- Charging exactly what was written would still leave macOS mmap at 0.94 of
  paged for py and 0.50 for `py_entry`. On Linux it would beat paged: 256
  against 124, and 682 against 455.
- The table pages and growth charging contribute nothing to the gap.

**When to look at B again.** Only if an improved A4 still leaves a material
bottleneck, and B then shows all of:

- a useful latency or throughput gain on real workloads;
- at least as many concurrent calls within the same physical memory budget;
- page-by-page charging and density verified on Linux;
- acceptable BEAM scheduler behaviour under load.

The A4 improvements to measure first are cheaper first-write copies, bounded
preparation during `restore_ahead`, and resolving a page once for a group of
accesses.

**realbench QuickJS cannot compare the two.** It reported B at 0.140 of A4,
1.72 s against 12.28. The runs do the same work: the same output, the same
minimum fuel (805062), reductions within 6% and the same words reclaimed. A4's
runs spend about 9.5 s of their 12 in collection on the dirty schedulers and
B's almost none, the bimodal collector mode `bench/paths/README.md` describes.
Spawned outside realbench's shape both take 1.8 s. Between a heap-backed and
an mmap-backed memory, check `msacc`, reductions and the output before reading
a realbench ratio as speed.

## Copying only a page's non-zero runs on a first write

**A first write to an image page copies its 4 KiB word by word into an
`atomics` slot. Skipping the words that are zero, since a fresh slot is
already zero, was measured and is slower.** Not built beyond the measurement.

The pages a request writes are mostly not zero. For CPython with an entry
(`py_entry`), 81% of the words of the pages it makes private are non-zero,
in about 37 separate runs per page. Copy time for one request's faulted
pages, us:

| guest | pages | copy every word | skip zero words | one split per run |
| --- | ---: | ---: | ---: | ---: |
| py_entry | 90 | 389 | 486 | 666 |
| py | 256 | 1103 | 1354 | 1995 |
| qjs | 41 | 148 | 140 | 208 |

- Testing a word costs more than the `atomics:put` it saves when four words
  in five are written anyway.
- Splitting the page into its runs and copying each costs a sub-binary and a
  call per run; at 37 runs a page that is the slowest of the three.
- Only qjs, whose pages are sparser, gains, and by 8 us a request.

Source: harness counter diffs from the A4 profiling session, on scratch builds
of `main` at 0.9.1. Making the copy itself cheaper did not help either; see the
next entry.

## Eight words a clause, and an arena sized by the last restore

**Two changes to a first write's cost, each correct and each tested, reverted
on gates fixed before measuring.** Branch `fault-copy` (`f9d3eb4`, `5b6d016`,
reverted by `c42e879` and `ef7efab`).

- **Eight words a clause in `wasm_memory:scatter_run/3`**, one binary match,
  eight `atomics:put` and one call per eight words, instead of one of each per
  word. A py_entry compiled call came out at **0.983x** of `main` (median of
  six per-round ratios, one round per ordering of main, this change and both)
  against the gate's 0.95x. A direct measure of what it can save: copying
  py_entry's 90 pages with `store_bytes/3` took 372 to 402 us on `main` and
  326 to 328 us with the change. The 512 puts a page are the cost, about 4 to
  5 us a page, not the matching and recursion around them; the profile that
  suggested half the per-word work could go counted calls, not time.
- **The first claim sized by the last restore's**: an `atomics` hint per
  image, written when a restored memory is released, read on its first claim
  to extend the arena in one keeper transaction instead of three. It added a
  median **11.9 us** to a py_entry call's saving against the 20 us its gate
  asked for, and lost 15 to 20 us in two of the six rounds. Together the two
  changes made **0.967x**, a real saving of about 3% that still missed the
  0.95x the gate asked for.

Nothing else moved: steady p50 within 0.969 to 1.013x for py, py_entry, qjs
and lua, compiled and interpreted; realbench qjs 0.998x; density identical.
So with 4 KiB pages of 64-bit words, a first write costs what its 512 puts
cost, and tuning the loop around them gains little. A different copy-on-write
unit, or making fewer copies, changes that arithmetic; neither was tried.
Raw records: `test/audit/raw/fault-copy/`.

## Preparing a request's write set while the worker is idle

**With `restore_ahead` on, the ahead runner learned which image pages
requests write and copied them into the next instance before the request
arrived. It made a paced CPython request 10.6% faster and a back-to-back one
up to 16% slower, and was reverted on the back-to-back gate. What failed is
this implementation's trade-off, not the mechanism.** Commit `3ec0153`,
reverted by `c37ed85`.

What it did: after each reply the runner read the restored memory's page
table, kept the last 8 samples, and took the pages written in at least 7 as
the set; after restoring the next instance it made each page of the set
private with `ensure_private/2`, stopping when a request was queued, when free
budget fell under twice the set, or on a refused copy. No option, no ABI
change.

Gates fixed before measuring, `main` (`4cba5fe`) against it, five rounds
alternating which arm went first, fresh VMs at `+S 10:10`, load 2.1 to 9.4
(one cell redone at 9.43):

| gate | result | per-round cand/main |
| --- | --- | --- |
| 1: paced (20 ms after each reply), py_entry compiled, p50 =< 0.90x | 0.894x, pass | 0.902 0.855 0.895 0.908 0.833 |
| 2: back to back, ahead on, every guest =< 1.03x | **fail** | py_entry compiled 1.046 (0.991 1.036 1.262 1.046 1.440); py_entry interp 1.042; py compiled 1.159 (1.055 1.037 1.159 1.190 1.179) |
| 3: ahead off, every guest =< 1.03x | pass, 0.979 to 1.013 | |
| 4: charged pages per worker, idle plus busy, =< 1.05x; density counts | pass, 1.000; counts identical | |
| 5: prepared pages the request never wrote =< 5% | pass, 0 to 0.52% | |

The other guests, paced: py compiled 0.939x, py interp 0.951x, py_entry
interp 0.939x, qjs 0.973x and 0.988x, lua 0.987x and 1.013x. Back to back
qjs and lua stayed within 0.966 to 0.988x and py interp at 0.995x.

Two things were learned that a next attempt needs:

- **A prepared page cannot be told apart from a written one by the page
  table**, so the set would never shrink. The sample counted a prepared page
  only if its bytes differed from the image. CPython writes about a fifth of
  its pages and leaves them as they were (reference counts up and back down),
  so those drop out of the sample whenever they are prepared and come back
  when they fault: py_entry's prepared set alternated between 41 and 90 of
  its 90 pages, 52 on average. Knowing that a request wrote a page needs the
  first write to be seen, for example a slot filled ahead but published by the
  fault, not a page made private ahead.
- **The work after the reply competes with the next request.** Back to back,
  the next request reaches the runner after several message hops, so the
  scan, the byte comparison and the first copies of the next preparation had
  started; py, which writes 255 pages, lost the most. The cost scales with the
  set, the gain only exists with idle time.

`densitybench workers` serves one warm request per worker, which is too few
to learn a set, so gate 4 as written could not see the change: with
`DENSITY_WARM=9` (a diagnostic added for this) py_entry moved 3 budget pages
from busy to idle (busy 7 to 4, idle 2 to 5) and the total stayed 9.
Raw records, scripts and the failing-before log of the six new tests:
`test/audit/raw/ahead-prepare/`.

## Caching image pages for loads

**Letting memory 0's translation cache also hold an untouched image page, so
a repeated load from it skips the page-table lookup. Not built: estimated
below the gates' 1.03x acceptance rule once made correct.**

- **It has to check the table on every hit.** A restored memory can be
  exported, and another process can call the instance or write its memory
  (`wasm:write_memory/3`) during a call; its first write faults the page
  through the shared table. The cache's correctness today rests on holding
  only array translations, which never go stale whatever another process does.
  An image entry would go stale exactly when another process privatises the
  page, and no point in the generated code regains control to notice. So a hit
  must re-read `atomics:get(Tab, Pg + 1) =:= 0`, which keeps the lookup's main
  cost and saves only the bounds test, the image-size compare and two
  `element/2` calls: about 5 to 10 ns a hit.
- **Fewer hits than the repeat counts suggest.** Image reads that repeat one of
  the last two image pages were 1,595 of 2,923 for py_entry and 6,072 of 6,654
  for qjs, but array accesses between them evict the two shared entries.
- **Estimate:** 10 to 50 us a request, about 1% of a compiled QuickJS request,
  under the 1.03x tolerance every gate here uses.

**The experiments above are rejected; A4's cost is not yet attributed.**
First writes are about 27% of a compiled py_entry call, 9% of a CPython script
call and 3% of a QuickJS call (`PERF.md`, the shared-pages call phases and
first-write costs), so most of the gap between 0.8 and A4 on py and qjs lies
elsewhere, and the only detailed engine profile predates shared pages. The
screening estimates here (resolving a page once for a group of accesses,
carrying the cache less, cheaper descriptors) are not an attribution. Still
open, behind a current measurement of where A4's time goes: the generator's
allocation and redundant work, the copy-on-write unit size, skipping the old
copy when a bulk write covers a whole page, an idle preparation that records
pages at fault time and starts only after observed idle, and sharing one loaded
image across workers.

## Refusing every call to an instance from before an application restart

`restart-state` branch, 2026-11-12. After `application:stop(wasm)` and a new
start, an instance made before the stop is no longer counted against the page
budget and has lost its wasm tables, but it went on running. The first fix
stamped each instance with the start of the application it was made under
(`wasm_app:current/0`) and refused a top-level `wasm:call/3` from an older
start with `runtime_stopped`.

**Reverted: it cost 29 ns a call.** A call of a function that returns a
constant went from 193 ns to 222 ns, 1.142x as the median of five interleaved
pairs, against a gate of 1.03x. QuickJS through `realbench` was unchanged
(0.998x). The time was in reading the generation: `wasm_app:current/0` 22.1 ns,
of which `persistent_term:get/1` with a tuple key 13.9 ns and `atomics:get/2`
6.4 ns.

**What replaced it.** No check on the call path. An old instance already could
not grow, because the keeper has no row for its memory. A read through its wasm
tables, shared globals or the cells of a restored memory now traps with
`runtime_stopped` (`wasm_engine:table_get/1`) instead of crashing with
`badarg`. An old instance that only uses its own memory still runs.

**What would reopen it.** A need to stop such an instance outright. The cheaper
form, the generation's `atomics` reference kept in `#inst{}` and one slot read
per call, measured about 5 ns in isolation, at the edge of the gate; it was not
built.

Script and log: `test/audit/raw/generation/`.

## Fewer `br_table` clauses in generated code

`ssa-profile` branch, 2026-11-21. The generator writes one `case` clause for
every entry of a `br_table`, and each clause is a full jump to its target
continuation, carrying every local and the cache. An outside review of ab4e636
found that 1,679 of the 4,422 entries in QuickJS's 223-function hot set go to
the default target, so leaving them to the catch-all clause looked like a cheap
cut in what `beam_ssa_opt` has to optimise.

**Dropped at screening, before any code.** The rule set before measuring was:
stop if those clauses are under 3% of the generated Core. Counted on the exact
unit the background compiler hands to `compile:forms/2`:

| What was counted | Core nodes | Share |
| --- | ---: | ---: |
| The whole unit (255 definitions) | 5,464,955 | 100% |
| All explicit `br_table` clauses (4,422, in 249 tables) | 155,875 | 2.85% |
| Clauses that go to the default (1,679) | 53,319 | 0.98% |

Every clause together is under the screen, so the two-level form (map each
index to a target number first, then one jump per distinct target) misses it
too.

This counts size, not compile time. **What would reopen it**: a profile that
attributes a real share of `beam_ssa_opt`'s time to these clauses. The
compiler-time profile in `PERF.md` ("Where the compiler's time goes on
QuickJS's hot set") is the first place to look.

Script and counts: `bench/paths/ssaprofile.erl` (`brtable`) and
`test/audit/raw/brtable/`.

## Leaving QuickJS's parser out of the compiled set

`selection-experiment` branch, 2026-11-23. QuickJS's parser and function setup
code (`js_parse_statement_or_decl`, `js_create_function`,
`js_parse_postfix_expr`) is 21.7% of the compile of its hot set and does
little work in a run: 21 calls and 151 loop back-edges between them.

**Rejected.** Leaving the three out cut the cold compile by 23% (median paired
ratio 0.771 / 0.767) and slowed every warm `_start` by 6 to 7% (1.072 / 1.059,
all twelve pairs above the 1.03 limit), because each run parses its script
again and the parser then runs interpreted. Leaving out the Rust wrapper
instead passed: 16 to 17% off the compile for a 1.1 to 2.0% warm slowdown.
`PERF.md`, "Leaving hand-picked functions out of QuickJS's compiled set", has
both.

This is a result for the three together; it does not show that any one of
them is expensive to leave out. **What would reopen it**: a selection rule
that measures interpreted work per function and ranks one of these as cheap,
checked by leaving that function out alone.

Raw: `test/audit/raw/selection/`.

## Carrying the block's shift and mask through memory 0's cache

`tlb-64k` branch, 2026-11-24. The first design of the 64 KiB cache entry bound
both the block's shift and its mask once on a function's entry and passed both
to the miss functions.

**Rejected.** It made a warm QuickJS `_start` 17.5% faster (0.825 / 0.824) but
failed two gates written before measuring: the generated module grew to 1.038
of the baseline (13,196,548 bytes against 12,712,512, limit 1.03), and cold
compile in the reverse ordering was 1.054 (limit 1.03). The compiled module's
arity sum went up by 14,006 and its instructions by 79,941, consistent with
the two values becoming arguments of the lifted continuations.

**What replaced it.** Only the shift is carried; an entry keeps the difference
between a word's array index and its number from the start of memory, so a hit
adds `A bsr 3` and needs no mask. That design passed every gate. `PERF.md`, "A
64 KiB translation-cache entry for memory with no image", has both.

Raw: `test/audit/raw/tlb-64k/two-argument/`.

## Other ways to share lowered bodies between processes

`shared-lowering` branch, 2026-11-28. Before generations (`wasm_instance`,
`body_of/2`), five other designs were weighed for an instance that several
processes call. None was built; each is recorded with what rules it out and
what would bring it back. The plan and its measurements: `PERF.md`, "Sharing
lowered bodies between the processes that call one instance".

- **A key per function, put at its first lowering.** Complete and immediate,
  but every key is erased at eviction and each erase is a scan of every heap
  on the node: thousands of scans for one large module, which breaks the
  bound the load rate limit exists to keep. **What would reopen it**: a way
  to release many literal areas in one scan.
- **Keys per instance, erased when it is destroyed.** Would share inline
  `compile/1` modules too, but component fibers make per-request instances
  multi-process, and `loader => compile` builds an inline module per runner,
  so it could mean scans on every request. **What would reopen it**: an
  inline workload that needs sharing and has no per-request instances.
- **One key, published when a second process appears.** Shares only what the
  first process had lowered by then; the kernel's emulator loop is lowered
  later, by another task. **What would reopen it**: nothing on its own; it is
  what generations do with a cap of one.
- **One key, replaced as it grows.** Each replacement releases the old area,
  so every process using it copies those bodies back onto its heap, which
  undoes the sharing each time. **What would reopen it**: nothing.
- **Lowering everything eagerly**, at instantiation or at load. Instantiation
  goes from 12 to 78 ms and 21.7 MB per instance on QuickJS, and a cached
  module's whole IR would sit in the literal area whether or not it runs; an
  option asking for it would be a tactic, not something the embedder knows.
  It was measured, as the upper bound, in the M1 spike (raw files under
  `test/audit/raw/shared-lowering/`). **What would reopen it**: a module whose
  instances always run most of it.

## An immediate test after every i64.mul and i64.shl in generated code

`wrap_sum/2` made `i64.add` cheap by testing its result against the
immediate range before masking. The same test after every `i64.mul` and
`i64.shl` made products of values loaded from memory 5.5 times faster, and
made `i64.mul` 37% to 65% slower where the compiler already knew the
operands' range (an `i64.extend_i32_u` of a counter): it removes the mask
itself there, and the test it is handed instead stays in the code and widens
the type after it. Kept only where the generator cannot bound the result
(`wasm_core:fits_immediate/4`); `PERF.md`, "64-bit integers that fit a BEAM
immediate", has both sets. **What would reopen it**: nothing; the bounded
form is the same test applied where it pays.

## A private global held in a compiled function's variables

**The stack pointer kept in a Core variable of the compiled function, written
back only where a trap or a host call could see it.** Not built. Built
instead: a slot of `#inst.version`, written in place (`PERF.md`, "A global
nothing else can see, written in place"). Four things decided it.

A trap can come from nearly any instruction between a Rust function's
prologue and its epilogue: a load or a store out of bounds, a division, a
call past the depth limit, a callee that traps. A value held in a variable
goes with the frame, so each of those would need a write-back before it,
which is the checkpoint again, in more places.

A `try` around each frame, writing the value back on the way out, cannot see
its last value: a Core handler sees only what was bound before the `try`. It
would also turn the tail calls that loops and branches are made of into
calls that grow the stack.

Threading the value through calls, as `#mut{}` is threaded, makes every
stateful function return one more value, a word more on every return,
whether or not the callee touches the global.

The process dictionary as its home during a call is two homes: an instance
moves between processes between calls, so the value would go back into
`#mut{}` at the end of every call and come out at the start, and a `put`
still allocates. The slot is one home, shared across processes as memory is,
and nothing has to be written back. **What would reopen it**: a guest whose
time goes to reading such a global rather than writing it, if a compiled
`atomics:get/2` costs it more than the tuple read it replaced (`PERF.md`,
the R1 rows).

## A side table of stack heights beside a body kept as bytes

**A large module's body kept as its bytes together with the validator's
stack heights, a byte or more per instruction.** Dropped from #210 on its
first run. The table was 43% to 51% of the code and nothing read it:
lowering strips the heights. With it, the gate on what a module holds failed
for lua (3.15 times its code), CPython (4.04) and the kernel (3.59). A body's
heights are had by validating that body again, with
`wasm_validate_code:function/3`. `PERF.md`, "Function bodies kept as bytes",
has the run.
**What would reopen it**: a reader of the heights on a hot path, which there
is none of.

## Other ways to lower a body from its bytes

**Reading each instruction through a decoder step that hands the rest of the
binary back, and folding over the bytes in the decoder with each instruction
handed to the lowering as a term.** Both dropped from #210: a function's first
call cost about twice what it costs on main (the first, 1.80 to 1.99 times;
the second, 1.77 to 2.06, failing its gate). On main the decoded
instructions are literals of the module cache, so lowering them builds
little a collection must copy; both ways built a term per instruction first.
Kept instead: `wasm_instance`'s `code/4` matches the bytes itself and turns each
instruction into its lowered form as it reads it, asking
`wasm_decode_code:next/1` only for what it does not match, and a first call
costs about a fifth less than on main. `PERF.md`, "Function bodies kept as
bytes". **What would reopen it**: nothing; the kept way builds less.

## A lifted continuation's outside values before its arguments

**The values a continuation reads from outside handed to it ahead of its own
arguments**, when the generator lifts continuations itself (#209). The
compiled fixture's run time failed its gate in one ordering, 1.066 / 1.000.
The OTP compiler, lifting them before, had appended those values after the
arguments, and the generator now does the same, which passed (1.003 /
1.004). `PERF.md`, "Continuations lifted by the generator". **What would
reopen it**: nothing; the order costs nothing to keep.

## A loop's changing values in one tuple per iteration

**Besides the tuple of values a loop reads from outside it, a second tuple of
the values it starts each iteration with, built at each iteration for a loop
whose inner continuations need 16 or more of them.** Dropped from #212: it
made SQLite slower (1.019 / 1.016) for no more on QuickJS than the outside
values alone gave (0.905 / 0.901 against 0.912 / 0.893). An iteration builds
the tuple and reads its values back with `element/2`, which costs more than
passing them. Taking each value out once on entry did not save it (1.006 /
1.017). `PERF.md`, "A loop's outside values in one tuple". **What would
reopen it**: a way to keep a loop's changing values in registers across the
`atomics` calls that clobber them.

## Reducing load memory by changing only the heap or the decoded bodies

On the Mac mini, capping the loader's heap floor at 1,048,576 words while
retaining all instruction trees made the kernel's cold load take 2.51 to
2.53 times as long and its uncached warm reload 3.51 to 3.52 times as long.
Dropping the trees with the old floor increased cold peak RSS from 1,358 to
1,884 MiB on the kernel and from 263 to 370 MiB on QuickJS. Keep the two
changes together. A workload where a larger floor also lowers peak RSS
would reopen the choice of floor. `PERF.md`, "Peak memory during a binary
module load", has both orderings and the combination.

## Publishing a small module's functions on first use

The first instance built the table for its fusion setting and published it
through the module cache's existing once-per-setting body publisher.
Fresh processes then used that table. On the M5 Pro the warm request with
25 functions took 6.08 µs, but the first request took 214 µs and the
module's persistent terms grew from 46,432 to 119,816 bytes after use.
Publishing the table separately copies source terms already held by the
module. The 25-function case needed 13.7 / 14.1 further requests to repay
the load and first request in AB / BA order, past the ten-request gate.
Preparing the fused table in the module's original cache entry uses one
publication, byte charge and eviction. Revisit first-use publication if
many small modules are loaded and rarely used, with a way to avoid the
duplicate source. [Measurements](raw/small-module-ir/README.md).

## 32-bit slots as an opt-in kind, beside the native one

`mem/words32`, 2026-12-05. The spike above, ported as a kind a memory asks
for: four bytes an `atomics` slot, so no slot is a bignum, unshared memories
only, the keeper charging a page as two. It was built to be compared with
the `native` kind on the workload both were for, unkernel_beam's offline apk
lookup (an aarch64 emulator, a 512 MiB guest memory that never grows), same
harness, three interleaved pairs against the default kind on the Mac mini:

| | default kind | 32-bit slots | native |
| --- | ---: | ---: | ---: |
| later lookups | 23.1 to 23.5 s | 26.2 to 26.9 s, 14% slower | 20.3 to 20.6 s, 10% faster |
| peak resident size | 1,146 to 1,175 MB | 1,675 to 1,708 MB | 594 to 599 MB |
| the kernel's unit | 14.68 MB | 13.33 MB | 6.64 MB |
| big-integer helpers, share of a sample | 30.1% | 24.4% | 24.2% |
| `atomics` calls, share of a sample | 9.8% | 13.2% | none |

**Not proposed.** It removes the same bignum work the native kind does, and
gives it back twice over: an i64 access is two slots, so the emulator, whose
accesses are 83% eight bytes wide, makes two `atomics` calls where it made
one, and the memory is twice the size. The guest it was measured on is the
worst case for it and the reason either kind was built.

**What would reopen it**: a guest of 32-bit values with packed high words
that cannot use a NIF. QuickJS gained 10.9% in the spike above. Counts and
logs: `raw/native-memory/results.txt`.
## Fewer calls of the memory library: three that were left out

`mem/load-pair`, 2026-12-05. On a `native` memory a load or a store is one
call of `wasm_mem_nif`, about 6.6 ns of which 4.1 are the call. One later
lookup of unkernel_beam's offline apk search makes 1,197 million, so each
way to make fewer was counted on the kernel's unit before any was built,
and priced with `bench/paths/nifmem.erl` on the Mac mini (25 values live
across the calls). The rule set first: build what is estimated at 2% or
more of the 20.4 s lookup. Two `i64.load`s in one call passed and is in
`PERF.md`. These did not.

| Candidate | Share of the calls it removes | Saved a call removed | Estimate |
| --- | ---: | ---: | ---: |
| Two `i64.store`s in one call, answering `ok`, `oob1` or `oob2` | 2.7% (32.4 million pairs) | 4.95 ns | 0.16 s, 0.8% |
| A load, an add and a store to one address in one call | at most 1.3% (a load directly followed by a store to its address, in trace windows; the add was not checked) | 6.3 ns | under 0.1 s, 0.5% |
| A narrow load's answer built with `enif_make_uint` or `enif_make_int` | none; 13% of the calls are narrow loads | 0.05 to 0.35 ns, inside the spread of five emulators | 0.03 s, 0.15% |

Reading the size with `memory_order_relaxed` instead of acquire was priced
too: 0.08 ns, nothing to take on an M5 Pro.

**What would reopen them**: a guest whose stores come in pairs far more
often than this one's (QuickJS and SQLite have 31% and 36% of their
`i32.store`s in such pairs statically, and neither runs on a `native`
memory today), or a memory call that gets cheap enough that the answer's
construction is what is left of it. Counts and the harness:
`raw/load-pair/`.
## A block or an `if` that answers its values instead of calling a continuation

`perf/single-site-continuations`, 2026-12-05. A block or an `if` whose
every way out is its end, or a branch to its own label from a place nothing
follows, could be an expression: a `case` that answers the live values as
a value list, bound by a `let`, with no continuation at all. It would have
to be `full` quality only, since a `let` of several values is what
`no_ssa_opt` gets wrong (`wasm_core`, `answer/3`).

**Dropped at screening, before any code.** Continuations were named by the
kind of their construct in a measurement copy of the generator, and their
entries counted over one later lookup of unkernel_beam's offline apk search
(839 million entries):

| Continuation | Share of entries |
| --- | ---: |
| of a block or `if` that could answer values | 1.9% |
| of those, an `if` with no branch in either arm | 0.05% |
| with one call site, of any kind | 30.5% |

LLVM writes a conditional as a block left by `br_if`, and the code after
the branch usually leaves by another label, so the construct cannot answer
values. No `if` in the kernel's hot set, QuickJS or SQLite is branched to by
its own label (28,000 counted), and of `kw_run`'s 156 lifted `if`s only 15
have arms with no branch out. At about 3 ns an entry, 1.9% of the entries
is 0.05 s of a 20.4 s lookup, under the 2% the screen asked for. Putting a
continuation with one call where the call is took the 30.5% instead.

**What would reopen it**: a guest whose time is in branch-free `if`s, which
a compiler that emits `if` and `select` freely would give. A third of the
lifted `if`s of QuickJS and SQLite are branch-free statically; their share
of entries was not counted.

## Types and calls in generated code: the 0.21.0 screen

2026-12-08. An outside review of `wasm_core` on 0.21.0, from the BEAM
assembly (`'S'`) and BeamAsm's ARM64 (`+JDdump`), proposed ten changes in
three families: types the compiler loses (A), a calling convention that
does not hand back `#mut{}` (B), and the remaining operations that cross
into `wasm_exec` (C). They were screened before any was built for real,
on the Mac mini, with the rule written first: build only what is estimated
at 2% or more of one workload (unkernel_beam's offline apk lookup on a
native memory, QuickJS realbench, SQLite's point select, each on both kinds
of memory), and drop anything that grows a unit by more than 2% or its
compile by more than 3%. One survived the screen and missed its own
gates once built: the next entry. These did not.

What each candidate's sites run, counted in a measurement copy of the
generator (one lookup, one QuickJS run, 5,000 selects; native memory):

| site | kernel | QuickJS | SQLite |
| --- | ---: | ---: | ---: |
| narrow native loads | 154 M | 1.28 M | 13.9 M |
| 8-byte native loads | 505 M | 0.52 M | 0.45 M |
| two `i64.load`s in one call | 133 M | 60 k | 5 k |
| unsigned 64-bit comparisons | 67 M | 152 k | 290 k |
| i64 add and subtract with their wrap | 1,072 M | 60 k | 515 k |
| `global.get` through `wasm_exec:global_at/2` | 0 | 0 | 0 |
| `op1`/`op2` from compiled code | 2.44 M | 0 | 105 k |
| `i32` load or store pairs one call could take | 0.88 M | 34 k | 1.16 M |
| stateful calls inside the unit | 2.97 M | 18 k | 1.03 M |
| continuation jumps that carry `#mut{}` | 804 M | 2.6 M | 9.0 M |

All of family A built together was screened, three pairs per ordering
against `main`, nulls first: SQLite native 0.944 / 0.967, the kernel native
0.992 / 0.995, QuickJS native 0.995 / 0.999 and on the default kind 1.001 /
1.015.

- **The range of a narrow native load, stated at every load.** It made the
  gain above and cut SQLite's machine code by 12%, but it repeated a
  guarded cold arm at every load: native units grew 2.7% (kernel) to 9.0%
  (SQLite) at `full` and up to 14.2% at `baseline`, which has no type pass
  to use it. Built instead: the range at `full` only, and the cold arm a
  function of the unit for each kind of load.
- **`is_integer` on 64-bit parameters at the interpreter's edge, on the
  cold arm of an 8-byte native load, on the two values of a paired load
  (as a guard, or as a value list at `full`, within 0.03% of each other in
  ARM64), and on what `op1`/`op2` answer.** Each types its own sites, but
  none of SQLite's reduction is theirs: the narrow-load range alone gives
  2,645,931 ARM64 instructions against 2,647,013 with everything and
  3,005,107 on `main`.
- **Unsigned 64-bit comparisons as guarded branches.** It removes every
  boolean-building `is_lt` from the kernel's unit (10,268 instructions),
  but 67 M of them a lookup sit inside the kernel's 0.992 / 0.995.
- **Wider bounds for i64 arithmetic** (sign extension, narrow loads,
  constant masks and shifts, additions of two bounded values). The kernel
  runs 1,072 M wrapped additions a lookup; with these in, it still measured
  0.992 / 0.995.
- **`global.get` as `element/2`.** No hot set reaches a global through
  `global_at/2`: their globals are slots or cells.
- **Family B: a function that does not change `#mut{}` returns its bare
  result.** It never changed on a native memory in any workload, but the
  tuple is built on 2.97 M calls of a 20 s lookup, about 15 ms, and a
  continuation still needs `#mut{}` for its cold arms and traps: closed
  over instead of carried, it is appended to the lifted function's
  arguments all the same, so no jump gets shorter. Stateful functions that
  write nothing are 0.4% of the kernel's stateful entries, 7.1% of
  QuickJS's, 5.8% of SQLite's.
- **Family C: `extend*_s`, rotations, `div`/`rem` and `clz`/`ctz` inline.**
  At about 30 ns a crossing: 0.4% of the kernel lookup, about 1% of a
  SQLite select, nothing on QuickJS.
- **Two `i32` loads or stores in one library call.** On SQLite native, 232
  pairs a select, about 1.15 us of 50.4 us (2.3%) at the 4.95 ns
  "Fewer calls of the memory library" priced, and close to nothing
  elsewhere; left out as borderline, since it needs new library entry
  points.

**What would reopen them**: a guest whose time is in 64-bit arithmetic on
values the generator can bound (the bounds and the comparisons); a way for
a cold arm to reach `#mut{}` without carrying it (family B); a guest whose
crossings or `i32` pairs pass 3% of its time (family C). Counts, sizes,
ARM64 counts, every pair and the measurement copies of the generator:
`raw/native-load-range/screen/`.

## A narrow native load that states its range

`native-load-ranges`, 2026-12-08. The one candidate of the screen above
that paid. On a `native` memory a load of one, two or four bytes answers
an integer of a range the generator knows, but generated code tests only
`is_integer`, so the compiler's type pass sees an integer of any size and
BeamAsm keeps the bignum and overflow checks of everything computed from
it. At `full` quality the load was made to state the range, in the value
on the fast arm and in a function of the unit per kind of load for the
cold arm, whose answer's type the compiler infers once; `baseline`, which
has no type pass, was left as it was. Gates were written before any run
(`raw/native-load-range/gates.md`); the Mac mini, OTP 29.1.3, fresh
emulators, six pairs per ordering, nulls first.

**Not built.** Two designs were measured, and each missed declared gates:

| gate | range in the guard | range by a mask | pass |
| --- | --- | --- | --- |
| A-U, SQLite's point select, native | 0.938 / 0.943 | 0.961 / 0.953 | at most 0.98 |
| A-Q, QuickJS realbench, native | 0.994 / 0.987 | 0.997 / 0.999 | at most 1.03 |
| A-K, the kernel's lookup, native | not finished | 0.994 / 0.985 | at most 1.03 |
| A-C, compile time, QuickJS / SQLite | **1.072 / 1.072, 1.106 / 1.119** | 0.979 / 0.985, 1.010 / 1.023 | at most 1.03 |
| A-H, compile peak RSS, SQLite | **0.884 / 1.181** | **1.106 / 1.273** | at most 1.03 |
| A-S, native unit bytes | 0.9998 to 1.012 | 0.960 to 0.989 | at most 1.02 |
| A-W, words64 and `baseline` units | byte for byte the base's | the same code | the same bytes |
| A-M, SQLite ARM64: `is_integer` / entry-weighted total | 0.046 / 0.740 | **1.00** / 0.841 | at most 0.2 / 0.92 |

In the guard (`is_integer(R), R >= Lo, R =< Hi`), each narrow load gave
every SSA pass two more branches: the generated Core grew 6.1% and the
compile 7 to 12%. By a mask (`R band Mask`, and for a signed load the same
between adding and taking away half the range) the range costs no branch,
the Core shrinks 2.5% and the compile is unchanged, but the load keeps its
`is_integer` test, which A-M's first half, written for the guard, asked to
see replaced. Its SQLite compile's peak resident size sat in the higher of
two modes in five runs of six against two of six for the base: a shift, not
explained. Every case of `wasm_core_SUITE` on a native memory agreed with
the interpreter at both qualities for both designs, and each caught a
range one too narrow.

**What would reopen it**: a gate set written for the mask design, with a
mechanism measure that fits it, and the cause of the SQLite compile's
memory shift found first. The code is
`raw/native-load-range/mask-variant.patch` (the guard design differs only
in the fast arm's clause); every pair and count is in
`raw/native-load-range/`.


## Five more ways to close the gap to Erlang, screened by count

2026-12-08, on `main` at 530f9b8, before anything was built. Six ideas for
bringing compiled wasm closer to the same work in Erlang were counted over
the hot sets of the kernel, QuickJS and SQLite on the default kind of
memory (one offline apk lookup, one realbench run, 5,000 point selects),
from the counts of "Types and calls in generated code: the 0.21.0 screen",
which still described `main`. One was built: `PERF.md`, "A memory the
module fixes, reached without the cache". These were not.

- **Inlining small functions that call nothing.** In the kernel, 95% of
  the 3.0 M calls a lookup reach functions of 7 instructions with one
  memory access, but none of them has a call site in the unit: they are
  reached through `call_indirect`, so there is nothing to inline. QuickJS
  makes 23,070 calls a run in all; SQLite 15 calls a select to functions of
  40 instructions or fewer. Under 1% everywhere.
- **Sharing one word between narrow loads, and one block between accesses
  from the same base.** In straight-line code, the kernel has 64 accesses
  on a base already accessed and none in the same word; QuickJS at most
  149,421 and 33,239 a run; SQLite at most 3,025 and 570 a select. Those
  are upper bounds, weighted by function entries as the 0.21.0 screen's
  were, which overcounted there; a marked count was not run.
- **Unboxed floats in a loop.** Only `gap.erl`'s mandelbrot kernel has
  them: ten float operations an inner iteration, each guarded by an
  `is_float` test and boxed. The guard stays: NaN and the infinities are not
  Erlang floats, so what the cold arm answers cannot be typed as one.
  QuickJS and CPython spend under 1% on floats.
- **Folding constants and copies before continuations are cut.** 783, 1,600
  and 3,964 candidate instructions in hot sets of 74,340, 146,096 and
  240,461; the OTP compiler folds the Core afterwards anyway. Under 1%.
- **Splitting an i64 into two 32-bit halves.** The kernel's function with
  the most accesses holds 9 i64 locals of 12: up to 9 more arguments on
  every jump, the direction that "Carrying the block's shift and mask
  through memory 0's cache" already lost on size and compile time.

**What would reopen them**: direct calls to small functions in a guest's
hot loop; a marked count showing shared words or blocks past 2% of a run;
a float-heavy guest; constants and copies in a continuation's carried
locals. Counts and the script: `raw/fixed-memory-no-cache/screen/`.

## Choosing the compiled set by counts or by sampled time

2026-12-08, before anything was built. Today a unit holds every function
that ran (`wasm_jit:executed_functions/1`), which compiles one-shot setup
code with the code requests run. Ranking functions by their work for
their size, and keeping the best under a size budget, was screened two
ways on QuickJS's 223-function set. Neither ranks the functions a run
cannot do without.

- **By count.** Entries of each function and of its loop and block
  continuations over one realbench run, from the 0.21.0 screen's counts,
  against its BEAM instructions. 99% of the counts are in 42 functions,
  22.1% of the code. The parser functions 46, 47 and 48 rank 221st, 155th
  and 186th, yet leaving the three out cost every warm `_start` 6 to 7%
  ("Leaving QuickJS's parser out of the compiled set"); the Rust wrapper,
  158, cheap to leave out, ranks 167th among them.
- **By sampled time.** The set compiled at baseline, 200 `_start` runs in
  fresh processes, each sampled about every 2 ms for the function it is
  in (9,499 samples). Gate, written first: 46, 47 and 48 each rank ahead
  of 158, with the same order in both halves of the runs. Failed: 46 and
  158 were never sampled, 47 and 48 had 5 and 4 samples and swapped order
  between the halves.

What Step 2a measured is compiled self-time: about 0.1 ms of a run for
the three parser functions together, under the sampling resolution of
about 2 ms. Leaving a function uncompiled costs instead its interpreted
self-time and the lowering of its body, which is what the 2026-11-23
record already asked a selection rule to measure. Crossings do not explain
the parser's cost: leaving out 158, which passed, made 725 crossings a
`_start` (1 call out, 724 entries back), more than the parser's 306 (19
and 287). And that record predates the later changes to lowering (bodies
shared between the processes of one instance, 2026-11-28; bodies kept as
bytes and lowered in one pass, 2026-12-02), so its 6 to 7% may not hold on
0.22.0. In the same counts, SQLite's 5,000 point selects never entered 266
of the 382 functions its unit holds; built without them, the unit was
cheaper and as fast (`PERF.md`, "A unit built from what requests run, on
SQLite").

**What would reopen it**: leaving the parser out again on 0.22.0, and if
it still costs 6 to 7%, measuring each function's interpreted self-time,
with its lowering, and ranking by that. Promoting functions that turn hot
after a unit is preloaded was not screened: a resident unit is adopted and
never extended (`wasm_jit:compile/4`), a unit names the next as a literal,
and counting hotness would be on the dispatch path. Counts, scripts and
samples: `raw/inferred-profiles/` (`checkpoint1/`, `step2a/`).

## A BEAM assembly back end in place of Core Erlang

2026-12-09, on OTP 29.1.3, before any generator was written. The idea:
emit BEAM assembly and compile it with `compile:forms(Asm, [from_asm,
binary])` instead of `from_core`. That skips `sys_core_fold` and every
SSA pass, lets a forward `block`, `if` or `br_table` be a jump inside one
function instead of a lifted continuation, and states the types
WebAssembly validation already knows as `{tr, Reg, Type}` annotations,
which BeamAsm reads from the module's Type chunk. The premise was that
`beam_validator` would refuse a wrong annotation at load, so a generator
bug would still be a refused module and never a crashed node.

**Stopped at the mechanics, before an emitter.** That premise is false.
`from_asm` runs only the weak validator, and it refuses an annotation
only when it contradicts what the validator already knows
(`beam_validator:unpack_typed_arg/2`). On a register it knows nothing
about, a parameter or anything a `call_ext` returns (every `atomics` and
`wasm_mem_nif` read), any annotation passes, and the JIT trusts it.
`X + 1` with `X` annotated as an integer from 0 to 255:

| argument | what happened |
| --- | --- |
| 5 | 6 |
| the atom `foo` | the emulator aborted (`tag_val_def` assertion) |
| `1 bsl 62` | the emulator segfaulted, exit status 139 |
| `2^59 - 1` | -576460752303423488, silently |
| 1.5 | 105, silently |

So a generator that annotates is native code by another name: a bug in it
takes the node down, which is what "Pure Erlang, not a binding" in
`docs/design-principles.md` rules out. Annotating only after a test or a
mask the generator emitted itself does not fix that, because nothing
checks that the test is there. Checking our own annotations would need
`beam_types`, which is not a documented OTP API.

Without annotations nothing is inferred instead. `+JDdump` shows that
BeamAsm does no type inference of its own at load: after `band
4294967295`, and after range guards loaded as one `is_int_in_range_fScc`,
the next `+` and `band` keep their small-operand and overflow checks and
their calls to the generic path. What is left without annotations is less
than the idea needed:

- **Arithmetic loses its types.** Erlang's own loop compiled to assembly
  and back ran 1.81 to 2.00 ns an iteration with its annotations and 2.27
  to 2.35 without them, about 20%. On `gap.erl`'s `loop` kernel the tier
  already runs at 1.44 to 1.47 ns against 1.54 to 1.72 for hand-written
  Erlang, so there is no room there for a slower code shape.
- **A loop's back edge cannot keep a frame.** A raw backward `jump` is
  never preempted: on `+S 1:1` the caller never ran again and only
  SIGKILL stopped the node. A `call_only` to a loop-header function is
  preempted and costs what the jump does (0.69 to 0.72 ns against 0.53 to
  0.71), but the validator wants the frame gone before it, so values kept
  in Y registers must travel as arguments again. Keeping the frame with a
  `call` to a function that does nothing, then a `jump`, is preempted too
  and costs 1.29 to 1.31 ns, about 0.6 ns more for every back edge.
- **The compile saves at most about 5x.** "Where the compiler's time goes
  on QuickJS's hot set" in `PERF.md` puts `beam_ssa_opt` at 57% of the
  compile, not most of it. Everything `from_asm` skips is about 80% of
  the 184 s, and `beam_validator_weak`, which it still runs, is 8.5 s of
  it alone.

**What would reopen it**: a documented OTP compiler entry point that
checks `{tr, ...}` annotations soundly, such as a validator that proves
each type it is given, or a documented way to hand the compiler SSA and
let its own type pass state the types. Scripts and every output:
`raw/from-asm/`.

## A narrow native load's range by `erlang:is_integer/3`

2026-12-09, on `main` at 302c66d. The range of a narrow native load is
worth 4 to 6% of SQLite's point select, and both designs of "A narrow
native load that states its range" lost it in compile time or peak RSS. OTP 29's guard BIF
`erlang:is_integer/3` states a range as one test: in SSA it is one
instruction, where `is_integer`, `>=` and `=<` were three joined by two
`and`s, and only code generation expands it, to the same three tests. It
looked like the guard design's type information without its branches.
Gates as before: unit at most 1.02, compile time and compile peak RSS at
most 1.03, on the Mac mini, nulls first, three pairs per ordering.

**Not built.** Two designs were tried, and each failed a gate on SQLite's
382-function hot set:

| | the cold arm a function of the unit | the cold arm inline, no local call |
| --- | --- | --- |
| unit bytes | 1.011 | **1.073** (1.068 with signed loads as they were) |
| compile time | **1.073 / 1.056** (QuickJS 1.030 / **1.032**) | not run |
| compile peak RSS | **1.212 / 1.228** (QuickJS null failed) | not run |
| `core_lint_module` | **0.89 s to 1.77 s** | 0.88 s, as the base |
| operands typed to a narrow range | 28,304 to 59,311 | 59,309 |

Both made the same code agree with the interpreter at both qualities, and
the suite caught a range one too narrow, signed and unsigned, in each.
`baseline` and `words64` units stayed byte for byte the base's.

- **A local call at every load is not free to compile.** The cold arm as
  a function of the unit put 16,054 local calls into SQLite's Core, one
  per narrow load. `core_lint` checks each called name with
  `ordsets:is_element/2` against everything defined where it is called,
  and a name, being a tuple, sorts after every variable, so each check
  walks the whole set: 202 M calls of `is_element/2` against 85 M,
  0.9 s. The SSA passes that work across local calls grew another 0.9 s:
  alias analysis 0.49 s, then `dead`, `type_continue` and `cse`. PR A's
  mask design had the same helper, which may be part of why its compile
  sat close to its gate.
- **The peak RSS is not the compiler's.** Compiled alone from the
  captured Core, both use 4.65 to 4.69 GB; through `wasm:precompile/2` the
  helper design used 0.85 GB more in every run. Where in the tier's path
  it goes was not found, and PR A's mask design had the same shift.
- **Inline, the cold arms cost the unit 7%.** A mask after the remote
  `load_at/5` at each of SQLite's narrow loads, and the guard on signed
  ones, grew the unit 330 KB. Leaving signed loads as they were saved
  only 23 KB of it.

**What would reopen it**: a way to state the cold arm's range that adds
neither a local call nor code at each site, such as a remote helper whose
answer the type pass knows; or the RSS shift found and gone, with a gate
on compile time that the helper design then passes. Every pair, the
patches, the pass times and the `core_lint` profile:
`raw/native-load-range/c3b/`.

## NIF safety: what was tried on the way

2026-12-13, branch `nif-safety`. Fixes to the two NIFs and the engine for
races, unbounded work on a normal scheduler and portability. Six
approaches were tried and replaced; the measurements that kept the rest
are in `PERF.md`, "NIF safety".

- **A signed shift spelled with XOR.** Shifting a negative value right is
  implementation-defined in C11 before C23, so the first portable `sar`
  flipped the sign bit, shifted, and flipped back. It cost 3 to 5
  instructions where the engine had one, under both Clang and GCC. The
  kept form converts to signed and shifts, behind a `_Static_assert` that
  the compiler shifts the sign in, which every compiler this builds with
  does: no instruction changed under Clang on arm64, and GCC's total is the
  same. A sign extension through the 64-bit helper and back cost 3
  instructions for a 32-bit result; `sext32` takes one.
- **A path walk's state on the heap.** The walk that checks `..` against
  the directories it came down through first kept them in 64 KiB allocated
  for each resolution: opening `f.txt` went from 13 to 19 µs. It keeps 64
  inline now and allocates only past that depth.
- **Globals in the responsiveness case.** A guest of a million globals,
  meant to hold the parent's scheduler as it read them in, did not load in
  15 minutes: loading and instantiating a module are quadratic in its
  globals (on a busy machine, 10,000 took 1.7 s and 100,000 four
  minutes). At 20,000, and at 10,000 with 200 calls out, the parent kept
  the ticker under 30 µs at p99, because each call into Erlang between
  them gave the scheduler up.
  The case does not have it; `many_globals_match_the_interpreter` covers
  the dirty path instead.
- **Atomic bulk accesses, a word at a time.** Moving a guest's bytes with
  relaxed atomic accesses in place of `memset` and `memmove` first used a
  plain loop of eight-byte words, and a buffer on the stack for a copy
  between ranges aligned differently. No compiler vectorises atomic
  accesses or unrolls a loop of them, so fills and copies of 4 KiB and
  more took 3 to 4 times as long as the C library's, and copies between
  ranges aligned differently 5 to 7 times. Keeping the C library's copies
  for bulk, with only scalar accesses atomic, was weighed and turned down:
  a bulk copy can then race only when an embedder uses one memory from two
  processes at once, but that happens often enough. The kept version moves
  64 bytes per iteration, joins two aligned source words with shifts for a
  copy between ranges aligned differently, in one pass, and moves 16 bytes
  or fewer with at most two loads and two stores: 1.5 to 3 times the C
  library's time at 4 KiB and more, against 3 to 7.
- **The engine's call accounting, first version.** The scheduler fix
  first read the clock at the start and end of every run to tell the
  scheduler its time, charged each call the longest path its callee runs
  between checkpoints as well as the locals it zeroes, charged each return
  the caller's, and freed a call's stacks when it ended. CPython's median
  request went from 1,767 to 1,935 µs on the mini. Taken out one at a time
  (`raw/nif-safety/diag/`): the two clock reads cost 6.7%, because each of
  CPython's thousands of exits to Erlang is a run of its own; the longest
  path charged at calls and returns 3%, because it made the engine look at
  its clock at almost every call into CPython's large interpreter function;
  and freeing the stacks at every call 1.5% of the median. Without all
  three it was 1,763 µs, the time before the commit. The kept version
  reports the time to the run's last look at the clock, which the loop
  reads anyway; charges a call only for the locals it zeroes, which cost
  nothing measurable; and frees at the end only stacks grown past 4 MiB.
  The longest-path charge was for a callee running thousands of words
  straight in a loop, which no failing case showed, and is a remaining
  risk in `PERF.md`.
- **Zeroing 200,000 locals.** The zeroing guest of the responsiveness case
  first had 200,000 locals, which is past the 65,535 registers a frame can
  have, so the function was interpreted and the case tested nothing of the
  engine's. It has 65,000.

**What would reopen the globals case**: loading and instantiation made
linear in the number of globals, so a module of a million loads in
seconds; on the parent such a guest would then hold a scheduler about
16 ms at each entry.

## An optional C execution engine inside the memory library

Built in #252 to #254 (2026-12-10 to 2026-12-12), hardened in #257, removed
before 0.24.0, which it never shipped in. The archive tag
`archive/wasm-vm-c-engine` points at `426c025`, the last `main` that had it,
with every suite that tested it green under ThreadSanitizer.

**What it was.** `execution => native` ran an instance's code in an
interpreter written in C, inside the memory library: `wasm_vm_lower` lowered
a module's validated functions to a register bytecode once per module,
`c_src/wasm_vm.c` checked that bytecode and ran it against a native memory
0, and anything it did not run (a host call, another instance, references,
exceptions, GC types, most of SIMD) went through the interpreter and came
back. It counted fuel and depth exactly as the interpreter does, gave its
scheduler back every 250 µs, and its suites compared every answer, trap and
NaN with the interpreter's.

**What it measured.** Ahead of the compiled tier on all three guests with no
compile to wait for (`PERF.md`, "The native engine, ahead of the compiled
tier", and `raw/track2-cp3/`): QuickJS about 65 times and SQLite 10 times
the interpreter's speed, and CPython answered its first request after
1.5 s, against 16.2 s to build the compiled tier's unit and 7.4 s more. A
CPython request took 6.3 ms through `handle()` and 3.1 ms with a fixed
entry, against 14.3 and 6.4 on the compiled tier ("Native restore and
script workers on the engine"). It was weakest on calls: `fib` took 6.5
times the compiled tier's time.

**Why it was dropped.**

- **It more than doubled the C.** `c_src/` went from 2,166 lines to 5,374,
  where the runtime's promise is Erlang with two small optional NIFs.
- **It pulled the scheduler and ThreadSanitizer into every change.** #252
  failed CI twice and ThreadSanitizer four times before it was green; #257
  needed the engine's time reported to the scheduler, stacks grown on a
  dirty scheduler and every hop between threads ordered for the sanitizer,
  and the first version of that cost CPython 9.5% ("NIF safety").
- **It could not run the guests that need it most.** A shared memory was
  refused, so threaded guests such as `unkernel` and `beam.wasm` never ran in
  it.
- **It stayed an interpreter.** The decision put it 10 to 25 times behind
  code compiled ahead of time to native instructions, and a native memory
  under the compiled tier (`memory => native`, which stays) already gave
  CPython 70 to 73% of its warm gain: 8.5 ms through `handle()` and 4.1 ms
  with a fixed entry, against the engine's 6.3 and 3.1 and the default's
  14.4 and 6.4.

**What would reopen it**: not inside this runtime, which stays Erlang with
the file and memory NIFs at their smallest. Compiling a guest ahead of time
from WebAssembly to C and on to a NIF, for guests bundled and fixed at build
time, belongs in a companion repository of its own, where it can be judged
against that code and not against an interpreter.

## The warm cost of calls between units, and what did not remove it

**What it was.** `wasm:precompile/2` now builds a large request in up to
eight units compiled at once, which call each other directly in each
function's own convention. SQLite's point selects and CPython's `handle()`
ran about 4% slower on eight units than on one, against a gate of 1.03
(`PERF.md`, "Building ahead of time in parallel units"). Each of these was
tried to bring it under, on top of that tree, three runs a setting
(`raw/parallel-shards/diagnosis/`), and none did:

- **Not exporting what other units call.** One unit with every function
  exported ran as fast as the ordinary one, so the exports, and the
  argument types the compiler gives up for them, are not the cost. Routing
  table calls through one entry per signature was therefore not built.
- **Placing callers beside their callees.** Laying functions out in the order
  a depth-first walk of the direct calls meets them and cutting that line by
  size, then moving each to the unit holding most of its neighbours, cut the
  static calls between units from 269 to 132 of 319 on SQLite and from 3,133
  to 1,156 of 3,642 on CPython. Calls between units at run time moved by 1%
  or less (236 to 234 a select, 66,609 to 65,329 a request), and the warm
  cost stayed between 2.5% and 5%.
- **Telling the compiler what a peer returns.** Guards stating that an i32
  result is `u32`, and a pattern stating the exact `#mut{}` shape of the
  state a stateful peer hands back, changed nothing measurable.

A remote call costs what a local one does in BeamAsm, in a tight loop and
across 1,000 targets, so the call is not the cost either; about 10 ns a
crossing is unexplained.

**What would reopen it**: a profile of the JIT's code on Linux, `perf` with
the emulator's perf maps, on one unit against eight, showing where those
nanoseconds go; or a placement from run-time call counts between functions,
which nothing records today, once such a profile says the crossings
themselves are the cost.
