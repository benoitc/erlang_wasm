# Compiled tier internals

This page explains how the compiled tier is built. It is for you when you
change it, not when you use it. Read it before you change when a module is
compiled, what code is generated for a function, how a slot is reused or what
the code cache stores. To use the tier, read
[The compiled tier](compiled-tier.md). This page does not repeat it. Why
generated code checks a stamp, why module names are fixed and why only the
functions that ran are compiled is in [Design
notes](design-notes.md#generated-code-checks-a-stamp-and-does-not-hold-a-lease).

## The words on this page

| word | what it means here |
| --- | --- |
| **unit** | one generated BEAM module. It holds the compiled functions of one guest module, or of part of one. |
| **shard** | the code's word for one unit of a guest module that was split into several units. |
| **slot** | one of the places a unit can be loaded into, 256 unless `max_compiled_modules` says otherwise. Each slot has a fixed module name, `wasm_code_0` to `wasm_code_255` by default. The first 64 take any unit, the other 192 only a small one. |
| **slot** (of a global) | one word of an instance's counter array, `#inst.version`, that holds a mutable i32 or i64 global no other module can see. Not a place for a unit; see [How compiled code holds a global](#how-compiled-code-holds-a-global). |
| **key** | how the tier names a guest module: its content hash (or, for a module built from text, a reference) together with the ABI. |
| **generation** | a counter of a slot, increased each time the slot is reserved. |
| **stamp** | the value a unit is built for. A caller must give the same value to enter it. It is the module's content hash, or the slot generation for a module that has no hash. |
| **reservation** | a slot held by one compiler only, from the moment it claims the slot until it publishes the unit or gives up. |
| **publish** | make a loaded unit visible, so that calls can reach it. |
| **adopt** | an instance records that a slot holds the code of its module, and uses it from then on. |
| **lease** | a mark that says "this code is in use". An **instance lease** is held by each instance that may run the code. A **call lease** is held for the time of one call into it. |
| **purge** | remove the old code of a module name from the Erlang VM. The tier only uses `code:soft_purge/1`, which refuses while a process still runs that code. It never uses `code:purge/1`, which kills such a process. |
| **hot** | a guest module that has been called `compile_after` times (32 by default), counted for the module, not for each instance. |
| **hot set** | the functions a module actually ran. Only these are compiled. |
| **IR** | the instruction list `wasm_instance` makes from each guest function. The generator reads it. |
| **Core Erlang** | the intermediate language of the OTP compiler. The generator writes it, and `compile:forms/2` turns it into BEAM code. |
| **quality** | `full` or `baseline`: whether the OTP compiler runs its optimisation pass. |
| **ABI** | the version number of the shape of generated code, `ABI` in `wasm_jit`. It is part of every key. |

## The modules

The names are older than the guides, so they do not say what each module
does. Here is what each one decides:

| module | decides | read first |
| --- | --- | --- |
| `wasm_jit` | when a module gets compiled and how a call reaches the result. Policy only. It is not a JIT in the usual sense: it compiles the whole hot set in the background, not one function while it runs. | `entry/3`, `after_call/2`, then `compile/4` |
| `wasm_core` | what Core Erlang a function lowers to, which functions it will take at all, and the process the OTP compiler runs in. "Core" means Core Erlang: this module is the code generator, not the core of the runtime and not a Component Model core module. | `can_compile/2`, `forms/5`, `module/10` |
| `wasm_code_slots` | which of its module names, by default 256 in a general pool of 64 and a pool of 192 for small units, the result may load into, who still uses each one, and when that name may be reused. It also keeps the tier's tables: call counts, diagnostics, the compile budget. | its module doc, then `claim_loading/3` |
| `wasm_code_cache` | whether an artifact already exists on disk, and whether a directory is safe to keep artifacts in. | `key/6`, `lookup/1` |
| `wasm_jit_sup` | the processes that compile, so none of them is invisible. | its module doc |

`wasm_code_slots` and `wasm_jit_sup` run under `wasm_code_sup`, which is
`rest_for_one`: when the slot manager restarts, the compilers that reserved
its slots stop with it.

The compile runs in a supervised process that **owns** its slot reservation.
This is all that keeps the reservation safe: the reservation ends when its
owner ends. So a compiler that crashes or is killed loses only its work.

## How the slot pool is sized

You need this section if you change how many slots a node has, or how a
caller finds a slot's module.

`wasm_code_slots:ensure_table/0`, which `wasm_store`'s `init/1` calls before the
slot manager starts, makes the pool the first time it runs on the node:

- it reads `max_compiled_modules`, 256 unless set. A value that is not a
  whole number from 64 to 8192 is logged once and replaced by 256;
- the general pool is a quarter of it, at least 64 and at most 1024; the rest
  is the small pool;
- it makes the names `wasm_code_0` to `wasm_code_<N - 1>` with
  `list_to_atom/1`, from that range of integers only;
- it stores one tuple in `persistent_term` under the atom key
  `wasm_code_slots_pool`: the two sizes, the names as a list and as a tuple,
  a map from name to index, and the call counters.

**Why only once.** The names are atoms and the atom table is never cleaned.
Made once, from a number the operator chose and the range bounds, the set of
atoms the tier can make is known before any guest runs, which is what the
fixed list in the source used to promise. A later run of `ensure_table/0`,
after the manager or the application restarts, keeps the pool it finds:
code is still loaded under those names and the counters still count calls
into it. A new value needs a node restart. An application that starts again
asking another size, or none when the pool is not the default, is told so in
one warning, which names the size in force; a restarted manager says
nothing, because the slot table outlives it.

**The lookup on the way into compiled code.** `wasm_code_slots:slot_entry/1`
answers a slot's module and its counter in one `persistent_term` read, and
the slot is the counter's index. `wasm_jit`'s `cross_into/9` and
`compiled/3` use it. An atom key and a tuple are the cheap way to read the
pool: a first design, a map under a tuple key read twice, made this step
three to four times as slow as the fixed list it replaced
(`test/audit/PERF.md`, "Finding a slot in a pool sized at start").

**Unit files.** A unit built ahead of time names its slots, and is loaded on
other nodes. `wasm_jit:home_slot/2`, `wasm_jit`'s `build_unit/6` and
`scripts/wasm-units.escript` place units among the first
`wasm_code_slots:precompile_slots/0`, 64, which every pool's general slots
include, and `wasm_unit_file` holds no slot past 63. So a unit file loads on
any node whatever its pool.

## The life of a module in the tier

```text
  interpreted        every instance starts here
      |  each outermost call goes through wasm_jit:entry/3:
      |    is this module's code already in a slot? -> adopt it, go to
      |    "in a slot"; otherwise count the call for the module
      v
  hot                the count reached compile_after
      |  at the end of that call, wasm_jit:after_call/2 asks once;
      |  the ask stands for compile_retry_seconds, so the next hot
      |  calls do not ask again
      v
  sent               a new process under wasm_jit_sup receives the
      |              instance and the list of functions that ran
      v
  compiling          claim_loading: reserve a free slot, Token = {Name, Gen}
      |                no free slot, or another process compiles this
      |                module -> give up; the module stays interpreted
      |              more than 8,192 functions -> refused
      |              wasm_code_cache lookup -> found: use the file
      |              not found: take room in the budget, wasm_core
      |                writes Core Erlang, compile:forms/2 makes BEAM,
      |                the cache stores it
      v
  in a slot          code:load_binary into wasm_code_N, publish(Token),
      |              the instance takes an instance lease
      |  each call: take a call lease, call Name:invoke(..., Stamp)
      |    the unit compares Stamp with the one it was built for
      |      same      -> run the compiled code
      |      different -> {error, stale}: interpret this call, and
      |                   if the slot now holds another module's code,
      |                   forget it (lost/2): the next call adopts the
      |                   code again or counts toward a new compile
      v
  released           wasm:destroy/1 calls wasm_jit:release/1, which
      |              gives the instance lease back; a holder that dies
      |              gives its lease back through a monitor
      |  the code stays loaded, and a new instance can still adopt it
      v
  reused             another module may take the slot only when no
                     lease is left, its call counter can be made
                     exclusive, and code:soft_purge/1 succeeds, which
                     means no process still runs the old code
```

Every arrow that leaves the line ends in the interpreter, and none of them is
an error. `wasm_jit:counts/0` counts each outcome and
`wasm_jit:diagnostics/0` keeps the last reasons.

The stamp is what makes reuse safe. A call lease is given back in an `after`
block, and an `after` block does not run when a process is killed with
`kill`. So a lease can stay counted for ever, and the slot manager may repair
such a counter for a single unit, never for a group, whose units call each
other without the check (`wasm_code_slots`' module doc). A caller that chose
a slot just before it was refilled holds
the old stamp, and the new unit refuses it. That check is part of the call
itself, so no lease is needed for safety.

A module's key is its identity and the ABI, and validation gives every module
it passes an identity: the content hash for one loaded from bytes, a fresh
reference otherwise. A module that never went through validation, a decoded
or hand-made `#module{}` instantiated as it is, has none, so the tier leaves
it alone and it interprets: such modules would otherwise share the key
`{undefined, ABI}`, and one would run another's code.

`wasm_code_slots` prefers a module's own slot, computed from its key, when that
slot is free. A cached artifact names its slot in its BEAM file, so it can only
be loaded into the slot it was built for; this preference is what lets the
cache hit after a restart.

## The compile limits

- **One unit holds at most 4,096 functions**, the depth of the name pool in
  `wasm_core` (`wasm_core:limits/0`).
- **A request over 8,192 functions is refused** before anything is lowered,
  with `{too_many_functions, N}` (`MAX_COMPILE_FUNS` in `wasm_jit`), whatever
  `compile_whole` asks.
- **So the automatic split makes at most two units.**
  `wasm_jit:shard_count/2` asks for `ceil(N / 4096)` units.
- **Four units is a hard cap** (`MAX_SHARDS` in `wasm_jit`). Only a split
  forced with the `compile_shards` instance option reaches it.
- **Eight units for a build ahead of time** (`MAX_UNITS` in `wasm_jit`),
  split by the size of the request rather than its count.
- **Memory is bounded by the VM, not by a count.** `compile_max_heap_words`
  sets `max_heap_size` on the process that runs the OTP compiler, and
  `compile_budget_heap_words` limits the sum of those ceilings over the
  compiles that run at once. Both are off by default.
  `wasm_jit:compile_limits/0` shows the values in force.

Neither count promises that everything under it will compile. A unit of a
group is never saved in the code cache: the units name each other as
literals, and the key does not describe that link.

**`wasm:precompile/2` refuses more than 4,096 functions**, by counting before
anything is lowered, and splits a request whose lowered code passes 100,000
IR words into up to eight units, at most one for each scheduler
(`wasm_jit:precompile_shards/1`), compiled at once. A unit is built for a
slot: generated code carries its slot's module name, so a unit loads into
that slot or not at all. The head goes in the unit's home slot
(`wasm_jit:home_slot/2`, among the first 64, the same on every node) and the
others in the slots after it, also among the first 64. It is not
`wasm_code_slots:home/1`, where the tier's own compile prefers to load a
module: that one spreads over the whole general pool, and agrees only while
the general pool is 64. The file is
`wasm_unit_file`'s: the module's hash, `ABI`, the quality, the OTP release,
the emulator, the machine and a digest of the request, then each unit's slot,
function indexes and BEAM file, under a SHA-256 of all of it.
`wasm:preload/1` claims every slot with `wasm_code_slots:claim_slots/4`,
which takes them only when each is free or holds code nobody leases (a claim
that fails part of the way leaves the slots it took empty), loads
every unit, and publishes the group with the functions it holds
(`wasm_code_slots:publish_group/2`), which is what `compiled_functions/1`
reads.

## Read what it generated

If you change a lowering clause, look at the result rather than guessing:

```erlang
{ok, I} = wasm:instantiate(M, #{}, #{}),
io:format("~s~n", [wasm_jit:dump(I)]).       %% the whole unit
io:format("~s~n", [wasm_jit:dump(I, 12)]).   %% one function, by module index
```

`dump/1` builds the same unit the compiler builds and stops one step earlier, so
what you read is what would run. `wasm_core:module/6` calls
`wasm_core:forms/5` and compiles what it answers, and
`wasm_core_SUITE:the_core_you_can_read_is_the_core_that_is_compiled` holds the
two together.

## Three options that exist only for conformance

The defaults are what an embedder wants and are all wrong for a test that means
to check generated code, because each of them lets a test pass without any
generated code having run.

| option | what it changes |
| --- | --- |
| `compile_sync` | compile on the calling process, so the next call is already compiled |
| `compile_whole` | compile every eligible function, not only the ones that have run. Applies to background compiles as well as under `compile_sync`; an earlier version ignored it there without any error, and compiled only what had run |
| `compile_force` | raise on a compile error instead of interpreting |

`wasm_spec_SUITE:compiled_phase` sets all three and then asserts
`wasm_jit:counts/0` moved, because even with all three a refusal still
interprets. That phase is what found `i32.shr_u` answering 4294967295 where the
specification says -1.

`compile_whole` is not a setting for speed. Compiling every function of
QuickJS took 107 s in the first run that measured it, against 15.2 s for the
223-function hot set forced into four units with `compile_shards => 4`.
Specification modules have only a few functions each, so it is affordable
there and nowhere else.

**Nowhere else means nowhere else.** CPython 3.12 has 11,447 eligible
functions, although one request only *reaches* 971 of them. With
`compile_whole` it used 33 GB of memory on a 48 GB machine in eleven minutes,
produced nothing, and spent that time swapping to disk instead of compiling.
That run is why a request over 8,192 functions is now refused, as described in
[the compile limits](#the-compile-limits).

## The translation cache

Generated code reaches memory 0 through a cache of two entries, passed through
every continuation. In a restored memory, low addresses are found through a
page table, and reading the page table on every access is what made it slow.
Read `wasm_core`'s private `cached/9` before you change the code generated for
a memory access.

- An entry is a block number, the array that block lives in, and the
  difference between a word's index in that array and the word's number from
  the start of memory, which is the same for every word of the block. A
  block is 64 KiB on a memory with no image and 4 KiB on a restored one,
  where untouched pages sit in a table of 4 KiB slots. A function that
  accesses memory 0 picks the size once, when it is entered
  (`tag_bindings/4`); a memory never gains or loses an image, so the choice
  holds for the whole call. Only translations to an array are cached: a
  private slot or a growth chunk. An untouched image page is read from its
  binary and never cached.
- A memory that can never grow and is a power of two of bytes above 1 MiB is
  one array (`wasm_memory:single_chunk_shift/2`). When memory 0 is imported,
  generated code checks for it on entry, because the host chose its layout,
  and then the block is the whole memory: every access in bounds hits after
  the first, and one past the end falls in another block, misses, and meets
  the bounds test. Without it, a guest that works across more than two
  64 KiB blocks at a time misses on every one of them: a Linux kernel's
  emulator sent half its accesses to the miss function (`test/audit/PERF.md`,
  "A memory that cannot grow is one array").
- A memory 0 the module defines and that is one array for its whole life has
  no cache at all. That is one whose type fixes its size as above, or one the
  module keeps to itself (neither imported nor exported), that starts within
  one chunk (16 pages or fewer) and that no function of the module grows
  (`wasm_jit`, `single_chunk/1`). A function binds the array and how far it
  reaches once, on entry, and each access is one bounds test against that
  (`fixed_access/8`). What the array does not cover, a restored memory's
  image, pages grown during the call, an access out of bounds, goes to an
  out-of-line function for its shape of access, which reads an image in
  place as the miss functions do (`fixed_slow_fn/1`). Nothing is carried
  into a continuation for the memory but the array and the limit
  (`test/audit/PERF.md`, "A memory the module fixes, reached without the
  cache").
- A hit is one compare per entry, with no bounds test: a block that was in
  bounds stays in bounds, because a memory is a whole number of 64 KiB pages
  and never shrinks. Two entries, not one, because guests alternate between
  two pages often enough that one entry missed on nearly half their array
  accesses.
- A miss is the ordinary access, which puts its translation first when it ends
  on an array.
- Nothing invalidates an entry. A page table entry goes from 0 to a slot once
  and growth only appends chunks, so a cached translation is right whatever
  another holder does.

Only the hits are generated at the access itself. Each access site has three
parts: the test for an access that crosses a page boundary, with its call to
the helper; the hits; and an `apply` for every other case.

- At `full` quality the site compares the page against both entries, picks
  the matching entry's array and difference, and makes one load or store
  under them. A hit there leaves the entries in place. A guest that works
  across two regions at once sent a third of its accesses or more out of
  line for the second entry alone; testing both at the site made a redb get
  about 14% faster and QuickJS about a quarter, for about 8% more code and
  15 to 23% more compile time (`test/audit/PERF.md`, "The second cache entry
  at the access").
- At `baseline` the site compares against the first entry only, because
  picking an entry binds two values at once and `baseline` has the compiler
  defect described in the next section.
- At `full` too, one kind of load compares against the first entry only: a
  load whose cache some paths after it use and others do not. It answers a
  tuple, as every access does at `baseline`, and `cached/9` in `wasm_core`
  takes the one-entry site with the tuple, not with the quality. Such loads
  are few; how often they run, and whether they should test both entries,
  has not been measured.

The `apply` calls a function of the generated module. There is one such
function for each access shape the module uses, built by `wasm_core`'s
private `miss_fn/1`:

- It holds the second entry's hit, which swaps the two entries, the bounds
  test, the page table, the growth chunks, the read of an untouched image
  page and the call to the helper. At `full` an access that tests both
  entries reaches it only when neither holds its page, so its second-entry
  hit serves `baseline` and the loads above that test one.
- It takes the state, the address, the value for a store, the six cache
  values and the block's shift, and returns
  `{Result, P1, A1, B1, P2, A2, B2}` on every path.
- A shape is a direction, a width and a kind, twenty at most, and each has a
  literal name: `wasm_m_load_4_i32_u`, `wasm_m_store_8_int`. Nothing a guest
  supplies names one.

To see it, dump a module with one load and look for the `apply`:

```erlang
{ok, M} = wasm:compile({wat, ~"(module (memory 1)
  (func (export \"f\") (param i32) (result i32) local.get 0 i32.load))"}),
{ok, I} = wasm:instantiate(M, #{}, #{}),
io:format("~s~n", [wasm_jit:dump(I)]).
```

Keep the miss path in its own function, not at each access. The cache starts
empty in every function, so 31 to 50% of a real guest's accesses miss. The
miss path runs often; it is not a rare branch. When it was generated at every
access, generated code was 2.3 to 2.5 times as large, four times as slow to
compile and 1.1 to 1.5 times as slow to run.
`wasm_paged_memory_SUITE` has a case that fails if a site grows back, and
`test/audit/PERF.md`, "The miss path out of line", has the gates it was held
to. A cache of one entry was also measured. Calls were not slower, but it did
not save the 10% of compile time that the rule, written before measuring,
required. So the cache keeps two entries.

Some writes can publish arena chunks: a write from the host, a bulk or vector
instruction, or `wasm:write_memory/3`. They return an updated memory handle,
so the code after them reads the new pages directly instead of through the
helper.

## Values a multi-value `let` must not leave unused

An access returns its result and the cache after it. As a Core value list
that is seven values. As a tuple it is an allocation on every access, about
5 ns for each store. The out-of-line function always returns the tuple, and
the access site takes it apart into the list. A hit generated at the site
builds the list directly. The value list is used only
where it is safe, because of a defect in the OTP compiler. Under `no_ssa_opt`
(the `baseline` quality, which a worker's `compiled => true` asks for), a value
of a multi-value `let` that nothing uses can share a register with a value
that is used, because the compiler thinks it is live for zero instructions.
Where the paths join, the unused copy can overwrite the used one. Real guests
crashed on it: the instance state was replaced by a cache word.

So at `baseline` every access answers the tuple, which costs 1 to 2 ns an
access there. At `full` the SSA optimiser removes an unused value before
registers are assigned, and `wasm_core`'s private `answer/3` keeps the value
list, ordered so that no unused value comes after a used one. An ordering
alone was not enough at `baseline`: deciding which values are used missed an
`if` that ends the function, and a loaded pointer was replaced by a cache
word (`test/audit/PERF.md`, "Memory accesses answer a tuple at baseline").
The defect is present on OTP 29.0.3 through 29.1.3 and on OTP master as of
October 2026, and it is reported upstream. Check it again when you move to a
newer OTP, before you give `baseline` the value lists back.

## How a compiled function calls another

Inside one compiled unit, a call is a local Erlang call, and each function
is called one of three ways, decided for the whole unit when it is built:

| kind | when | called as |
| --- | --- | --- |
| pure | touches nothing and calls nothing | `f(Args)` |
| calls-only | touches no memory, global or table, and calls only pure or calls-only functions of the unit | `f(Left, Args)` |
| stateful | anything else | `f(Inst, Mut, Left, Args)`, which also returns the new `Mut` |

A function that reaches a stateful one, directly or through any chain of
calls, is stateful itself, because it must hand the callee the instance and
take its state back. So are a function that makes a `call_indirect` and one
that calls outside the unit (an import, or a function the compiler
refused). A set of functions that call each other is decided together: the
generator starts from every candidate and removes any that calls something
else, until nothing changes.

`Left` is the number of calls left before the depth limit. `invoke/6`
computes it once, when the call enters generated code: the instance's
`max_depth` minus the caller's depth.

Only a call that can recurse counts. The generator groups the unit's
functions into strongly connected components: functions that can reach each
other through direct calls. A call to a function of the caller's own group
(a call to itself included), a `call_indirect` and a call that leaves the
unit check `Left =< 1` against a literal and pass `Left - 1`. Past it,
`wasm_exec:depth_exhausted/0` raises the interpreter's error, without the
depth in its context. Any other call passes `Left` on unchanged, with no
test.

That still bounds the stack. An uncounted call goes from one group to a
different one, and the groups cannot call each other in a loop, so a stack
holds at most one uncounted frame per group. A compiled call can therefore go
deeper than `max_depth` by at most the number of functions in the unit. A
recursion is counted exactly. A function with one result returns the bare
value; `invoke/6` puts it back in the list callers outside generated code
expect.

`invoke/6` also tests that the depth and the limit are non-negative integers
before it dispatches. They always are, and saying so in a guard lets the
Erlang compiler's type pass carry the type of `Left` into every function of
the unit, so counting down and comparing compile without the generic number
checks.

A block, loop or `if` that is the last instruction of its body, and whose
exit takes exactly its results, gets no continuation function: its branches
go straight to that exit. A function such as `fib`, which ends with an `if`,
would otherwise make one extra local call on every invocation.

Any other block, loop or `if` becomes a continuation function. It takes the
memory state, the construct's results, and the locals the construct writes
that are read again from where the continuation starts, which `carries/1` in
`wasm_core` works out for the whole function before generating it:

- A local the construct does not write holds the same value at every exit as
  on the way in. The continuation reads it from the enclosing scope, and is
  handed it as an argument only if it uses it.
- A local the construct writes, and that is written again before it is read
  from there on, is dead. The continuation leaves it out.
- A loop has two continuations with different locals. Its head takes the ones
  a trip reads before writing them, and what follows the loop takes the ones
  read after it.

The call depth is never passed: no instruction changes it, so every
continuation reads the function's own.

Taking every local made each join of a guest JIT's block, with 70 locals,
pass 70 values, about a third of its generated code. Taking every written
one still made a guest's instruction loop of 80 locals pass 78, where about
28 were live. For the same reason a function is refused when it reads or
writes more locals than `?MAX_ARITY` allows, not when it declares more.

**A continuation may take a dead local and must take every live one.** A live
local left out reads the value it had before the construct, and nothing
fails. When you change `carries/1`, break it on purpose first:
`wasm_core_SUITE:a_local_read_after_a_construct_is_never_left_out` has a
function for each way it can leave one out, and must fail.

A continuation called from one place is not a function either. `lift/1` puts
its body where the call is, each parameter bound to its argument by a `let`
of one variable, before it lifts the rest. A block left by a single `br_if`
whose body then branches elsewhere, an `if` with an arm that never reaches
its end, and a loop left from one place are the common cases: three in ten
of the continuation entries of a guest's instruction loop. The order
instructions run in is unchanged. Three kinds stay functions: a loop head; a
continuation called from inside a loop it was defined outside of when its
own body holds a loop, which would otherwise join the outer loop's nest and
lose its tuple of outside values; and one over the size limits
(`?IN_PLACE_CAP` and `?IN_PLACE_BUDGET` in `wasm_core`), because the Erlang
compiler's cost grows faster than a function's size.

Inside a loop, the values a continuation reads from outside the loop are the
same on every iteration, yet every call passed them again. The outermost loop
of a nest takes them as one tuple, built where the loop is entered, and its
continuations read each with `element/2` where they use it (`wasm_core`,
"loop environments"). Values that change each iteration are still passed one
by one: a tuple of them built per iteration cost more than it saved.

The generator makes each continuation a function of the module itself, before
the Erlang compiler runs, and names it with a frame name and its arity. Left
to the compiler, a continuation is named after the function, its own arity and
a counter, and every such name is an atom the node keeps: the guest's code
decided them, so each new block a guest JIT made added about sixty atoms that
nothing bounded. `wasm_core_SUITE` compiles code of many shapes and checks the
atom count does not move.

### Calls between the units of a group

A module compiled in several units is a **group**, and a call from one unit
into another is a remote call in the callee's own convention, as a call
inside a unit is a local one. `wasm_core:analyze/1` decides every function's
convention and the call graph's components over the whole group before it
is split, so the units agree on both, and a recursion through two units
counts its depth as one inside a unit does. `wasm_core:group/4` gives each
unit its **peers**, the functions of the other units with their module,
position, convention and i32 forms, and the functions of its own that another
unit calls, which it exports beside `invoke/6`. A `call_indirect` whose
signature a peer has dispatches straight to it as well.

These calls skip the stamp check `invoke/6` makes, so the units of a group are
claimed, published and taken back together, never one at a time, and a group
is never repaired: `wasm_code_slots` has the contract, and
`wasm_jit_lifetime_SUITE` holds it.

A call between units costs what a call inside one does in a tight loop, and
allocates the same. On real guests it does not: SQLite's point selects and
CPython's `handle()` ran about 4% slower in eight units than in one, with about
235 calls between units a select and 66,000 a request. Exporting every
function of one unit, typing what a peer returns and placing callers beside
their callees did not change that; `test/audit/ATTEMPTS.md` has each.

## How compiled code holds an i32

The interpreter holds an i32 *signed*, between -2^31 and 2^31 - 1. Wrapping a
sum back into that range takes two comparisons and a branch. Compiled code
holds most i32 values *unsigned* instead, between 0 and 2^32 - 1, which is
how you would write 32-bit arithmetic in Erlang: wrapping is one `band`, and
the `band` also tells the Erlang compiler the value's range.

The generator calls the two forms `canon` (signed, the interpreter's) and
`u32` (unsigned). Which form a value is in is a property of the Core variable
that holds it; a literal is always `canon`.

| held `u32` | held `canon` |
| --- | --- |
| i32 locals and parameters | i64, f32, f64, v128 and references |
| i32 results of a function in the unit | signed i32 loads (`load8_s`, `load16_s`) |
| i32 parameters and results of a block, loop or `if` | anything a `wasm_exec` helper returns |
| results of inline i32 operations and unsigned i32 loads | |

A block's types come from the compiler's own IR: `wasm_instance:compiler_ir/2`
appends each frame's parameter and result types, which the interpreter's IR
does not carry.

Every boundary takes `canon`: `invoke/6`'s callers, the `wasm_exec` helpers,
globals, memory, calls to another shard, to the interpreter or to a host, and
SIMD lanes. A value changes form at most once on its way there:

- `canon` to `u32`: `V band 16#FFFFFFFF`.
- `u32` to `canon`: `V - 2^32` when `V >= 2^31`, otherwise `V`.

Operations work on `u32` directly: `add`, `sub`, `mul` and `shl` mask their
result, `and`, `or`, `xor` and `shr_u` need nothing, and a signed comparison
flips the top bit of both operands (`bxor 2^31`) and compares them unsigned.
Division, remainder, rotates and conversions go through `wasm_exec` in
`canon`, as before. A memory address is taken in `u32` as it is, and an i32
store writes either form, because every store masks to its width.

## How compiled code holds a global

Where a global's value lives is decided from the module alone, when the IR is
built (`ir_instr/2` in `wasm_instance`), and both tiers read it from the same
place:

| global | its value lives in | generated code reads and writes it with |
| --- | --- | --- |
| mutable, imported or exported | a **cell**, an ETS row other instances share | `wasm_exec:global_ref_at/2`, `set_global_ref_at/3` |
| mutable i32 or i64, neither imported nor exported | a **slot**, one word of `#inst.version` from `?IX_GLOBALS` on | `atomics:get/2`, `atomics:put/3`, inline |
| any other | `#mut.globals`, as a value | `wasm_exec:global_at/2`, `set_global_at/4` |

`#mut.globals` has an entry for every global: the value in the last row, a
handle to the cell or the slot in the other two. The interpreter reaches a
cell through its handle, with `wasm_global:get/1` and `set/2`. A slot it
reaches as generated code does: the instruction carries the word's index
(`global_get_slot` and `global_set_slot`), and `run/3` reads and writes the
word in `#inst.version`. Going through the handle cost an interpreted Rust
guest, which reads its stack pointer in most functions, up to 5%
(`test/audit/PERF.md`, "A global nothing else can see, written in place",
run 1).

What differs is the cost of a write. A trap does not undo the writes before
it, but `#mut{}` is threaded through execution and goes with the stack the
trap unwinds. So `set_global_at/4` builds a new `#mut{}` and also stores it in
the process dictionary under `#inst.ckpt`, the *checkpoint*: `settle/2` in
`wasm` reads it after a trap, the exception handling in `wasm_exec` after a
throw. A cell and a slot are written in place, as memory is, and need no
checkpoint: after a trap, inside a host function, in a nested call and at the
end of the call there is only one place to read. A Rust or C guest sets its
stack pointer on entry to and exit from most functions, which is why that
global is a slot.

Code that reads a value out of `#mut.globals` without running an instruction
(a snapshot capture, the collector's roots, a constant expression) calls
`wasm_global:value/1`, which sees through both handles. A restore writes the
image's values into the new instance's own cells and slots.

## f64 arithmetic inline

f64 `add`, `sub`, `mul`, `div` and the six comparisons are Erlang float
operations when both operands are floats of a size whose result cannot
overflow: below 2^1022 for a sum, below 2^511 for a product, a divisor of at
least 1.0. The BEAM raises `badarith` on overflow rather than answering
infinity, and these bounds keep that out of reach. Anything else, including
NaN and the infinities (atoms and tuples, never floats), calls `wasm_exec`.
On two such floats `wasm_num_float` computes the same thing, so the answer is
the same bit for bit; inside a function the floats also stay unboxed.

## How a call through a table finds its target

A `call_indirect` whose signature some function of the unit has goes through
a dispatcher local to the generated module, one per signature
(`wasm_i_<results>/<4 + params>`), shared by every site. A target in the unit
is a local call in its own convention; any other target crosses as before.

Where the target comes from depends on the table:

- **A static table** cannot change after instantiation: not imported or
  exported, no initialiser, never written by any instruction of the module,
  and filled only by active segments at constant offsets. Its contents are
  then a property of the module: validation records the candidates in
  `#ctx.table_candidates`, and the tier drops any a function writes
  (`static_tables/2` in `wasm_jit`), so the site reads the target from a
  literal holding, per slot, the unit function whose type is exactly the
  call's. Nothing is looked up or checked at run time.
- **Any other table** goes through `wasm_exec:indirect_index_checked/5`. It
  reads the table once and checks the exact type before the supertypes.

A slot the literal cannot settle (empty, another type, a subtype, a function
outside the unit) goes to
`wasm_exec:indirect_out/9`, which traps or calls exactly as the interpreter
does. A dynamic lookup that found a foreign instance passes the checked
callee to `wasm_exec:foreign_out/5`. It reads the slot once per call, so
the next call observes any intervening replacement.

A target in another instance runs in that instance's compiled code when it has
some, from generated code and from the interpreter alike:
`wasm_exec`'s private `cross/6` hands the call to `wasm_jit:crossing/8`,
which adopts a resident module for the callee if it has no slot yet, leases
the slot and calls its `invoke/6` at the caller's depth, so a recursion that
goes from one instance to the other and back is bounded where it is
interpreted. The callee interprets when it does not compile, when the
invocation is metered, or when its `max_depth` is not the invocation's,
because its generated code counts against its own. The callers keep what the
interpreted crossing does around it: the depth published for the callee, its
state written back if the call changed it, and an exception that leaves it
stored at its checkpoint.

A callee with no slot and nothing resident to adopt is counted toward
`compile_after` by `going_hot/3`, and asked for when the crossing returns,
but only when it is small enough to compile whole: a function body still
`{lazy, _}` means its module lowers on first run and records what ran per
process, which a crossing sees only part of. The ask is `held_ask/2`, which is
not given back when the compile finds no slot or nothing to do, as an outermost
ask is: crossings come far more often than outermost calls, and a full pool
would otherwise start a compiler on almost every one. `compile_after => 0`
makes the same held ask from `wasm:instantiate/3`, through
`wasm_jit:instantiated/1`.

## The record of what ran, and a mark

`wasm_jit:executed_functions/1` answers which functions any process has run
in a module since it was loaded, and `executed_functions/2` which since a
mark `wasm_jit:mark/1` took. Read this before you change how bodies are
lowered or released, because the record is kept on that path.

- **Where it is.** `wasm_instance`'s `ran_table/1` makes an `atomics` array when
  a module is cached, for a module of more than 256 functions only, since a
  smaller one lowers every body up front and has nothing to record. It sits
  in the module's cache entry, and every instance has it as `#inst.ran`.
  Its first slot is the current mark, starting at 1; each function's slot
  holds the mark it last ran under. A process's first call of a function,
  which lowers its body or takes one another process published, writes the
  current mark into the slot when it holds an older one (`ran/2`).
- **What a mark does.** `wasm_instance`'s `mark/1` adds one to the first slot
  and answers the new value; `executed_since/2` lists the functions whose
  slot is at least that value.
- **A process that ran before the mark.** It holds lowered bodies and would
  never lower them again, so nothing would record them. At its next
  outermost interpreted call after the mark moves, `wasm`'s `invoke_at/6` calls
  `wasm_instance`'s `mark_moved/2`, which sets those bodies aside. The next call
  of each takes its body back and records it, without lowering it again.
- **What it costs.** For a module with no record, one comparison of
  `#inst.ran` with `undefined` per outermost call; with the tier on,
  nothing is checked, since compiled code is not lowered and so not
  recorded.

`wasm_precompile_SUITE`'s `what_any_process_ran_is_the_hot_set` and
`what_ran_since_a_mark_leaves_setup_out` cover it; `test/audit/PERF.md`,
"Recording only what requests run: `wasm_jit:mark/1`", has the
measurements.

## A unit is for one kind of memory

`wasm_memory:kind/1` says how a memory holds its bytes, and `wasm_core`
generates the access to memory 0 for one kind. `wasm_instance` reads the kind
off memory 0 when it builds an instance and keeps it in the limits, as
`memory_kind`, unless it is `words64`. `wasm_jit`'s `key/1`, which is private, folds it into the
identity, `{{sha256, Hash}, Kind}`, so every lookup, lease, adoption and
compile is of the unit for that kind. A unit file carries it
(`wasm_unit_file`), and `wasm:precompile/2` takes it as `memory`.

The kind is in the identity and not a third element of the key because a
shard's key once had one, its number, and code that tells the two apart by
size would have taken one for the other.

A unit must never read a memory of another kind as its own. Code built for
`words64` tests every access against the handle's `pages`, and a handle of
another kind keeps that at 0, so the test fails and the access goes to
`wasm_exec`, which asks `wasm_memory`. Each kind keeps its size where only
its own code looks, for the same reason.

## Bump the ABI when generated code changes shape

`wasm_jit`'s `ABI` is part of every cache key, so a node never enters an
artifact built against a different memory handle or frame shape. Bump it in the
same commit as any change to what generated code reads, how many values a
continuation carries, or which helper it calls, and add a line to the history
above the define saying what an older artifact would do wrong. ABI 14 is the
two-entry cache; 13 belonged to the deferred mmap prototype and is skipped.
ABI 15 is the miss path out of line: an older artifact would still be right,
and the number moved so that its larger code is rebuilt and not loaded. ABI
16 is the call convention above and the unsigned i32: every function's
arity, return shape and i32 representation changed. ABI 23 is continuations
taking only the locals their construct writes, lifted by the generator under
pool names: an older artifact would still be right, and it is rebuilt for its
larger code and for the atoms loading its names would make. ABI 24 is a
loop's values from outside it handed to its continuations as one tuple: a 23
artifact would still be right, and it is rebuilt for the faster code. ABI 25
passes the checked callee across a foreign indirect call. ABI 27 is
continuations taking only the written locals that are live, with the call
depth closed over: a 26 artifact would still be right, and it is rebuilt for
the smaller and faster code. ABI 28 is i64 operations that no longer mask a
small value with a literal of 64 bits: a 27 artifact would still be right,
and it is rebuilt for the faster code. ABI 29 is a unit for a memory of the
`native` kind, whose accesses call the memory library: code for any other
memory is what 28 made, and the number moved with the new kind of unit. ABI
30 is two `i64.load`s on such a memory made with one call. ABI 31 is a
continuation with one call put where the call is: a 30 artifact would still
be right, and it is rebuilt for the faster code. ABI 32 is the memory handle
without a field no kind used: a 31 artifact for a native memory would read
the library's region from the wrong position. No release had 27 to 31. ABI
33 is a memory 0 that is one array for its whole life reached without the
translation cache: a 32 artifact would still be right, and it is rebuilt for
the faster code. ABI 34 is a group of units that call each other directly and
export what another unit calls: a 33 unit of a split compile exported nothing
but `invoke/6`.

Nothing derives the number, so nothing reminds you. Three other version
numbers are bumped by hand the same way, and each one answers a different
change:

| number | where | bump it when | an old file is |
| --- | --- | --- | --- |
| `ABI` | `wasm_jit` | generated code changes shape, as above | a cache miss, compiled again |
| `FORMAT` | `wasm_code_cache` | the frame around a cached artifact changes | a cache miss |
| `IMAGE_ABI` | `wasm_snapshot_file`, read with `wasm_snapshot_file:image_abi/0` | the value representation in a snapshot image, or its set of parts, changes | refused with `snapshot_abi_mismatch` |
| `FORMAT` | `wasm_snapshot_file`, read with `wasm_snapshot_file:format_version/0` | the file layout of a snapshot (its header or sections) changes | refused with `snapshot_format_unknown` |
| `FORMAT` | `wasm_unit_file` | the layout of a unit file built ahead of time changes | `{miss, format}`; an `ABI` that differs is `{miss, abi}` |

The snapshot numbers are not about generated code: an image holds guest
state, not compiled functions. They are here because the rule is the same. A
worker treats a refused image as "no image" and captures a new one.

## Where to add things

**An instruction the tier compiles.** Follow
[Adding an instruction](contributing/adding-an-instruction.md). The tier's
part is `wasm_core:supported/1` (which says it may be compiled) and, for an
inline form, the generator's clauses. An operation you add to
`wasm_core:ops/0` also needs its operand types in `wasm_core_prop_SUITE`;
`every_supported_operation_is_generated` fails until you add them.

**A helper that generated code calls.** Export it from `wasm_exec`, which is
the ABI between generated code and the runtime, and bump `ABI`.

**A new reason to refuse a compile.** Make it a value, `{limit, Why}` or
`{unsupported, Why}`, never an exception: `wasm_jit` counts either as a
refusal and the module stays interpreted. `wasm_jit:normalize_reason/1` must
keep it bounded, because `wasm_jit:diagnostics/0` stores it.

**A new compile setting.** Read it once per compile, as
`compile_max_heap_words` is read in `generate_1`, and report it in
`wasm_jit:compile_limits/0`. Document it in
[Configuration](configuration.md). An option says what the embedder knows (a
limit, a timeout); it never selects how code is generated.

**Something new in the cache key.** Add it to `wasm_code_cache:key/6`. An
artifact saved under the old key is then a miss, so no ABI bump is needed for
that alone.

**A new module name.** Do not. The slot names in `wasm_code_slots` come
from `max_compiled_modules` once per node, and the name pools in `wasm_core`
from literal bounds, so that the set of atoms the tier can make is fixed.
`wasm_core_SUITE`, `wasm_prop_SUITE` and `wasm_code_slots_SUITE` fail if it
moves.

## The tests

| suite | covers |
| --- | --- |
| `wasm_core_SUITE` | the name pools and the atom count, generated code against the interpreter, the call conventions, i32 forms, f64 and table calls, `dump/1` |
| `wasm_core_prop_SUITE` | generated programs over `wasm_core:ops/0`, compiled and interpreted, values and traps compared |
| `wasm_code_slots_SUITE` | leases, reuse, soft purge, a manager restart, the atom table with many modules, the pool sized from `max_compiled_modules` on a node of its own |
| `wasm_jit_lifetime_SUITE` | killed compilers and callers, destroyed instances, more modules than slots, the cache directory rules, profiles, the depth limit |
| `wasm_jit_bounds_SUITE` | splitting into units, the 8,192 refusal, the heap ceiling and the budget, the diagnostics ring |
| `wasm_spec_SUITE` | the specification suite through generated code, in `compiled_phase` and `unfused_compiled_phase` |
| `wasm_exception_SUITE`, `compiled_frames` group | exceptions that cross compiled frames, interpreted and compiled: the state the handler resumes from, uncaught exceptions, imports, tables and host functions in between |
| `wasm_trap_effects_SUITE`, `both_tiers` group | globals written before a trap, interpreted and compiled: two compiled frames, a call back in through a host function, an interpreted frame between compiled ones, and a function of another instance reached through a table |
| `wasm_paged_memory_SUITE` | compiled memory accesses over an image, the size of an access site, and which cache entries an access tests |
| `wasm_file_cache_SUITE` | the eviction that the code cache and the snapshot store share |
| `wasm_precompile_SUITE` | units built ahead of time and preloaded, every miss, the record of what ran and a mark |

Run them:

```sh
for s in wasm_core_SUITE wasm_core_prop_SUITE wasm_code_slots_SUITE \
         wasm_jit_lifetime_SUITE wasm_jit_bounds_SUITE \
         wasm_paged_memory_SUITE wasm_trap_effects_SUITE \
         wasm_file_cache_SUITE; do
    rebar3 ct --suite="test/$s" || break
done
```

Some `wasm_core_SUITE` cases need the QuickJS build and skip without it
(`scripts/fetch-qjs-fixture.sh`). A change on the call path also needs
`realbench` on QuickJS; see [Measuring](contributing/measuring.md).

## Read this next

[The compiled tier](compiled-tier.md) for the user's side,
[Memory](memory.md) for the page table that compiled accesses read, and
[Design notes](design-notes.md) for the reasons behind the stamp and the fixed
names.

## Indirect tail calls across instances

Generated ABI 26 includes the foreign-tail entry. A
function containing `return_call_indirect` has an ordinary entry and a
single-step entry. Both execute the same generated body. The ordinary
entry returns Wasm results to its caller. The single-step entry can return
the checked target, arguments and departing mutable state to a loop in
`wasm_exec`. Its slot lease ends before the next instance is entered.
A stamp mismatch, a function outside the unit, or a metered invocation can
take the corresponding interpreter step.

The loop keeps the depth of the replaced frame. Mutable state and
checkpoints belong to the instance which produced them. An ordinary call
beneath the chain keeps its continuation and handlers. The handler in a
frame replaced by a tail transfer ends with that frame. Measurements and
the table-replacement test are described in the
[foreign tail report](../test/audit/raw/guest-tail/README.md).
