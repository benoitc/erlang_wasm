# The compiled tier

The compiled tier makes a guest run faster by turning its busiest functions
into BEAM code. It is off by default. Read this page before you turn it on:
it explains what it compiles, what it costs, and which limits apply. To
change the tier, read [Compiled tier internals](compiled-tier-internals.md).

**Do you need it?** Yes if a guest runs for a long time, like a language
interpreter: there it made QuickJS about 8 times faster. No for a small
plugin, where it changes nothing measurable. Measure your own module before
you decide.

## The words on this page

| word | what it means here |
| --- | --- |
| **interpreted** | the runtime reads the guest's instructions one by one and does what each says. Every instance starts like this. |
| **compiled** | the runtime has translated a guest function into BEAM code, which the Erlang VM runs directly. |
| **hot** | a module that has been called often enough to be worth compiling: 32 calls by default. |
| **hot set** | the functions a module actually ran. Only these are compiled. |
| **unit** | one generated BEAM module holding the compiled functions of one guest module. |
| **slot** | a place for one unit. A node has **256** unless you set `max_compiled_modules`: 64 that take any unit and 192 that take only a small one. |
| **code cache** | a directory where compiled units are saved, so a restart can reuse them instead of compiling again. |
| **word** | the Erlang VM's unit of process memory: 8 bytes on a 64-bit system. |

## Turn it on

Per instance:

```erlang
{ok, I} = wasm:instantiate(M, Imports, #{compile => true}).
```

The instance starts interpreted. After the module has been called
`compile_after` times (32 by default, counted for the module, not for each
instance), the runtime compiles its hot set in the background. The call that
triggered it does not wait. A later call finds the compiled code and runs it.

A function the compiler cannot handle stays interpreted. Compiled and
interpreted functions can call each other, so a partly compiled module still
works.

To wait for the compile, in a test or at warm-up:

```erlang
{ok, I} = wasm:instantiate(M, Imports, #{compile => true}),
ok = wasm_jit:await(I, 60000).
```

### A module that another instance calls

A function of this instance that another instance reaches through a table
or a function reference, such as a block a guest's own JIT made and put in
the guest's table, runs this instance's compiled code too. Those calls count
toward `compile_after` as direct calls do, so a module that nothing calls
directly still compiles. This
counting applies to a module that defines 256 functions or fewer; a larger one
is compiled only from its own direct calls, because it compiles what ran and a
call from outside sees only part of that.

For such a small module you can ask for the compile when you create the
instance, with `compile_after => 0`. The compile starts at once in the
background, and calls run interpreted until it lands:

```erlang
{ok, Block} = wasm:instantiate(M, Imports, #{compile => true,
                                            compile_after => 0}).
```

A call from another instance runs interpreted when it is metered (`fuel`), and
when this instance's `max_depth` is not the one the outermost call runs with:
give both instances the same limit.

To see what happened on the node:

```erlang
wasm_jit:counts().
%% #{compiled => N, entered => M, reentered => K, cached => C,
%%   refused => R, failed => F, crashed => X}
```

- `compiled`: functions compiled, and `cached`: compiles answered from the
  code cache on disk.
- `entered`: calls that ran compiled code from outside it: an outermost call,
  or a call from another instance through a table or a function reference.
- `reentered`: calls from an interpreted function into a compiled one. A
  partly compiled module enters compiled code at each such call, not only at
  the outermost one.
- `refused`, `failed` and `crashed`: compiles the runtime declined, that the
  OTP compiler rejected, and that died; `wasm_jit:diagnostics/0` says why.

## How the pieces fit

```text
  wasm:call/3,4, the outermost call only
        |
        v
  wasm_jit:entry/3 ---- compiled code loaded? ---yes---> run it
        | no
        v
  run interpreted (wasm_exec), remembering which functions ran
        |
        v
  wasm_jit:after_call/2       decides what to compile, and when
        |
        v
  wasm_code_cache:lookup      saved in code_cache_dir? -----yes----+
        | no                                                       |
        v                                                          |
  wasm_core                   guest functions to Core Erlang       |
        |                                                          |
        v                                                          |
  compile:forms/2             the OTP compiler makes a BEAM module |
        |                     and saves it in the cache            |
        v                                                          |
  wasm_code_slots             loaded into one of the slots <-------+
```

The compile runs in a separate process, so the caller never waits for it.

## Keep compiled code across restarts

Without a code cache, a node compiles everything again every time it starts.
For a reactor worker that means about 150 seconds and several thousand slow,
interpreted requests before the compiled code arrives. Turn the cache on
together with the tier.

Set it in your release configuration, so it applies before anything is
instantiated:

```erlang
%% sys.config
[{wasm, [{code_cache_dir, "/var/lib/my_release/wasm"}]}].
```

**Loading a file from this directory runs the code in it.** So the runtime
only uses a directory that nobody else can write to, and refuses any other.
The directory must be:

- an **absolute path**, with no `.` or `..`, owned by the user the node runs as;
- **not writable by group or others**, and neither is any directory above it.
  `0700` and `0750` are good choices; `0755` is fine if you own it;
- under directories that are **all owned by root or by you**. A parent owned by
  someone else can be changed by that person, even at `0755`;
- free of **symbolic links** anywhere on the path;
- inside **parents that already exist**. The runtime creates the last directory
  if it is missing, at `0700`, and nothing above it;
- **not under `/tmp`**, which fails the rules above on any normal system.

If the directory does not qualify, the runtime logs it once and works without
a cache. Nothing fails: you only lose the faster start.

**Why it is off by default.** A library cannot choose a safe place to store
code it will later run. Where your release keeps its state is your decision,
so the runtime asks you for it.

Each saved file carries a checksum, checked before loading, so a file damaged
by a crash or a bad disk is ignored and compiled again. A checksum does not
stop someone who can write to the directory: see [Security](security.md).

## What to do at startup

The cache saves the **compile**. It does not save the requests that run
interpreted before the compile starts, and it only helps when the node runs
the same functions as the run that filled it.

1. **Set an absolute, private, persistent `code_cache_dir`**, as above.
2. **Load the guest with `wasm:load/1`**, from its bytes or its text: the
   cache names a module by its bytes. A module from `wasm:compile/1` has no
   such name and is **never cached**.
3. **Run the same representative request at every start.** The cache key
   includes the set of functions that ran, so a different first request makes
   a different key.
4. **There is no supported way to wait until compiled code is ready** in a
   worker host; see the limitation below.
5. **Accept traffic knowing the first requests run interpreted**, or build
   the compiled code ahead of time, below, so that none do.

What it is worth on a reactor worker:

| guest | first start | next start, cache filled |
| --- | --- | --- |
| Lua | 47 s, 3,835 requests | **0.5 s, 44 requests** |
| QuickJS | 147 s, 6,412 requests | **1.5 s, 34 requests** |
| CPython | 319 s, 1,908 requests | **7.7 s, 33 requests** |

A *different* script gets nothing from that cache: it runs different
functions, so it pays the full first-start cost and saves a second entry.

**The readiness limitation.** `wasm_jit:await/2` waits on an instance, and a
worker destroys its instance after every request, so a worker host has nothing
to wait on. Waiting would help: on Lua it would mean 32 interpreted requests
instead of 3,835. A worker host that does not want to wait at all preloads the
compiled code at boot instead, and its first request runs compiled: see the
next section.

## Build compiled code ahead of time

A **unit file** is compiled code you build once, ship with your release and
load at boot. A node that has never run the guest then runs compiled code from
the first call. Use it when the first start matters, on a fresh or an
autoscaled node, and when the guest's calls never return, as a kernel's do:
the tier asks for a compile only when a call returns, so it never compiles
such a guest.

1. **Find the functions worth compiling.** For a guest the tier compiles,
   run your representative requests on a development node with the tier on,
   wait for the compile, and ask what it compiled:

   ```erlang
   {ok, Functions} = wasm_jit:compiled_functions(Handle).
   ```

   For a guest whose calls never return, run the same requests and ask what
   ran, in every process that ran it, threads of a component included:

   ```erlang
   {ok, Functions} = wasm_jit:executed_functions(Handle).
   ```

   The record starts when the module is loaded and holds every function any
   process called since. It is empty for a module of 256 functions or
   fewer, which prepares all of them at load. A module of up to 4,096
   functions can take `all`, which is the default.

   That record includes your guest's setup, such as opening a database or
   creating its tables, which never runs again once requests are served.
   To leave it out, mark the record once setup is done, run your requests,
   and ask what ran since the mark:

   ```erlang
   {ok, Mark} = wasm_jit:mark(Handle),
   %% ... run your representative requests, with the tier off ...
   {ok, Functions} = wasm_jit:executed_functions(Handle, #{since => Mark}).
   ```

   For SQLite point selects this gives a unit half the size, built in half
   the time, that serves selects as fast. For a CPython reactor, see
   [Python](python.md#build-compiled-code-for-requests-ahead-of-time).
   Record with the tier off: a function that runs compiled is not
   recorded. A worker that keeps one
   instance is recorded too, although it called its request functions
   during setup already.

2. **Build the unit file**, from a handle `wasm:load/1` gave you:

   ```erlang
   {ok, Unit, #{compiled := _, left_out := _}} =
       wasm:precompile(Handle, #{functions => Functions}),
   ok = file:write_file("priv/guest.wasm.unit", Unit).
   ```

3. **Load it at boot**, from your application's `start/2` or your top
   supervisor's `init/1`, before taking traffic. The calling process holds the
   compiled code while it lives:

   ```erlang
   ok = wasm:preload(filename:join(code:priv_dir(my_app), "guest.wasm.unit")).
   ```

   An instance of the module with `compile => true` then runs compiled code
   from its first call. Any reason the file cannot be used, listed in
   `wasm:preload/1`, is `{miss, Reason}` and never an error: the module
   interprets and the tier compiles it, as it would have without the file.

   A unit is found by the content of the module it was built from, not by
   a file name. One built from an earlier version of your module still
   loads, with `ok`, and is never used: the new module interprets until
   the tier compiles it. Build the unit again whenever the module changes.
   If `compiled` in `wasm_jit:counts()` rises once your calls start, the
   tier is compiling the module itself, because no unit of it is loaded.

To build at compile time instead, declare the modules in your application's
`.app.src` and add one hook to your `rebar.config`. The script writes
`<file>.unit` beside each module, leaves a current one alone, and
`wasm:preload_app/1` loads them all:

```erlang
{env, [{wasm_modules, [#{file => "priv/guest.wasm"},
                       #{file => "priv/kernel.wasm",
                         functions => "priv/kernel.hot",
                         quality => baseline}]}]}
```

```erlang
{post_hooks,
 [{compile, "escript \"$REBAR_DEPS_DIR/wasm/scripts/wasm-units.escript\""
            " \"$REBAR_DEPS_DIR/my_app\""}]}.
```

A `.hot` file holds one function index per line.

An entry builds the unit for the default kind of memory. For a module whose
first memory is [a native memory](memory.md#a-native-memory), add an entry
with `memory => native`: it writes `<file>.native.unit` beside the other, and
a module can have both.

```erlang
{env, [{wasm_modules, [#{file => "priv/kernel.wasm", functions => "priv/kernel.hot"},
                       #{file => "priv/kernel.wasm", functions => "priv/kernel.hot",
                         memory => native}]}]}
```

On a node without the memory library, the native unit is
`{miss, no_memory_library}` and the other loads as usual.

**For a component**, build the unit of its core module and run it with
`profile => plugin`. `wasm_component:decode/1` gives you the largest core
module's bytes as `core`; load those, build the unit, preload it, and pass
the profile to the runner, which gives it to every core module. The runner
loads the core through the same cache, so after a representative run on a
development node, `wasm_jit:executed_functions(Handle)` gives `Functions`:

```erlang
{ok, #{core := Core}} = wasm_component:decode(Component),
{ok, Handle} = wasm:load(Core),
{ok, Unit, _} = wasm:precompile(Handle, #{functions => Functions}),
ok = file:write_file("priv/guest.core.unit", Unit),
ok = wasm:preload("priv/guest.core.unit"),
{ok, #{exit_code := Code}} =
    wasi_preview3:run_command(Component, <<>>, #{profile => plugin}).
```

Do not pass `compile => true` to `run_command/3` or `run_serve/3`. There it
picks how the core modules are built, not whether the tier is on, and a core
built that way never uses a unit.

A thread the guest starts with `thread.new-indirect`, as wasi-libc's
cooperative threads do, runs in a process of its own. Its code enters the
unit as the caller's does.

Short notes:

- **A unit is built for one runtime**: the module's bytes, this version's
  generated code, the OTP release, the emulator, and the machine's word size
  and byte order. Build it with the release that ships it, and keep `.unit`
  files out of a Hex package. It does not name the operating system: a unit
  built on Linux loads on macOS, and an OS update does not make it miss.
- **A unit file is code.** Name it as you name your `.beam` files: loading
  one runs what is in it. Its checksum catches a damaged file, not a planted
  one.
- **A large request is built in parts.** When the request's lowered code
  passes about 100,000 words, about 20 s of compiling on one core,
  `wasm:precompile/2` splits it into up to eight parts, no more than the node
  has schedulers, and compiles them at once into one file. CPython's
  1,000-function request set built in 25 s instead of 164 s, with a peak of
  5.7 GB instead of 10.1 GB, and QuickJS's 223 functions in 13 s instead of
  86 s. Requests then run slower than on one unit, because the parts call
  each other from module to module: SQLite's point selects and CPython's
  `handle()` by about 4%, at most 4.6%, and QuickJS by 1 to 2%.
- **It takes a general slot for each part** while its loader lives, from the
  module's home slot on, always among the first 64, so the file loads on a
  node whatever its `max_compiled_modules`. Two modules built separately can
  want the same slot; the second is `{miss, slot_busy}` and compiles in the
  background. The build script picks slots with room for a whole module's
  parts.
- **Loading stalls other code loading** on the node for as long as it takes,
  about 0.1 s for Lua's unit and a few seconds for a large guest's.
- **A function outside the set stays interpreted** for as long as the unit is
  loaded, as with the tier's own compile.

## What gets compiled

**A function is compiled whole or not at all.** One unsupported instruction
anywhere in a function keeps the whole function interpreted. A language
runtime spends almost all its time in one or two functions, so the speed-up
jumps rather than grows: QuickJS ran at the same speed with 93% of its
functions compiled and **9 times faster at 100%**.

Check a module of your own:

```sh
erlc -o bench/paths -pa _build/default/lib/wasm/ebin bench/paths/coverage.erl
ERL_LIBS=_build/default/lib erl -noshell -pa bench/paths \
    -run coverage main your.wasm
```

It reports how many functions compile and, for each one that does not, the
first instruction that stopped it. Then it lists the largest functions, with
the index `wasm-tools print` shows, their size in IR words, their declared
locals and their verdict: one large function that stays interpreted can
matter more than every other line. What matters is reaching 100% for the
functions you actually run. The tool supplies WASI and a stub that traps for
any other function the module imports, so it loads any module that does not
import a memory, a table or a global.

The compiler handles: i32 and i64 arithmetic, including division and
remainder that trap, comparisons, conversions, locals, constants, blocks,
loops, branches (including `br_table`) and `select`, 32-bit memory loads and
stores, globals, direct and indirect calls, bulk memory (`memory.copy`, `fill`, `size`, `grow`, `init`,
`data.drop`), all float instructions and all SIMD instructions. It does not
handle exceptions, the garbage-collected types, or 64-bit memories.

**A module that uses exceptions is compiled in part.** A C or C++ guest built
with WebAssembly exceptions (for `setjmp`/`longjmp` or C++ `throw`) is an
example. The functions that hold `try_table`, `throw` or `throw_ref` stay
interpreted and the others can be compiled, so an exception often passes
through compiled functions between the `throw` and the `try_table` that
catches it. You can rely on it behaving as it does interpreted:

- The handler sees the instance as it was at the `throw`: its globals, the
  size of a memory that grew, and which data and element segments were
  dropped. Linear memory and tables are written in place, so their changes
  are kept too.
- An instance that the exception left, through an import or through a
  table, keeps what it changed before the `throw`.
- An exception that nothing catches is the same error value in both tiers,
  and the instance keeps what was done before it, as it does after a trap:

  ```erlang
  {error, #{class := trap, kind := uncaught_exception,
            ctx := #{values := Values}}} = wasm:call(I, ~"run", []).
  ```

- An exception still travels out of a function another module imports, or
  out of a host function, to a handler in the caller.

`wasm_exception_SUITE`'s `compiled_frames` group runs each of these in both
tiers and checks that the compiled run entered compiled code.

**Keep the function that catches small.** The function that holds the
`try_table` stays interpreted, and so does everything inlined into it. In C
that is the function that calls `setjmp`; in C++, the one with the `try`. Put
the hot loop in a function of its own, call it from there, and keep the
compiler from inlining it back:

```c
#include <setjmp.h>

struct machine { jmp_buf fault; unsigned pc, acc; };

static int run_loop(struct machine *m, int steps) __attribute__((noinline));

int run(struct machine *m, int steps) {
    if (setjmp(m->fault) != 0)
        return -1;                  /* a fault in the loop lands here */
    return run_loop(m, steps);
}

static int run_loop(struct machine *m, int steps) {
    while (steps-- > 0) {
        m->acc += m->pc++;          /* the work */
        if (m->acc == 0)
            longjmp(m->fault, 1);   /* a fault: back to run */
    }
    return (int)m->acc;
}
```

`noinline` stops clang's own inliner and nothing else. When Binaryen's
`wasm-opt` is on your `PATH`, clang's WebAssembly driver runs it on the linked
module, and `wasm-opt` inlines the loop back into the function that calls
`setjmp`. Nothing warns you: the one function that matters is then
interpreted for the life of the instance. It happened to pdp11_beam, whose
instruction loop became part of an 85,043-word function the tier refuses.
Link with `--no-wasm-opt`; it also makes the module independent of what is
installed:

```sh
$WASI_SDK/bin/clang --target=wasm32-wasip1 -O2 --no-wasm-opt \
    -mllvm -wasm-enable-sjlj -mllvm -wasm-use-legacy-eh=false \
    -o guest.wasm guest.c -lsetjmp
```

[Lua](lua.md) explains the two `-mllvm` flags. To see whether it happened,
run the coverage tool below on the module: a large function in its list of
the largest, refused for `try_table`, is the sign. The C file above, built
as a reactor that exports `run` with `wasm-opt` 133 on the `PATH`, gives one
767-word function refused for `try_table`; with `--no-wasm-opt` the loop is
a function of its own, 305 words, and compiles.

**A mutable global that is imported or exported costs more to use.** Another
module can see it, so it is stored as a shared cell instead of a plain value,
and compiled code reads and writes it through a table lookup: a read costs
about 25 ns where an immutable global, a plain value, costs under 2. A guest
that touches one on every call, such as a compiler's stack pointer, pays that
each time. If you control the module, leave a global unexported unless another
module needs it. A mutable i32 or i64 global that no other module sees, which
is where a Rust or C guest keeps its stack pointer, is written in place in the
instance, so changing it copies nothing.

**Only the hot set is compiled.** For QuickJS that is 223 of its 1,666
functions, about 23 seconds of one core in the background. The hot set is
taken once: a function that first runs after the compile stays interpreted.
The tier suits long-lived instances of modules you run again and again, and
helps less when the busy functions change over time.

**Set-up calls count.** `compile_after` counts every call into the module that
has the tier on, and the hot set is what the process making the call that
reaches the count has run until then. A module that defines 256 functions or
fewer is the exception: all of it compiles. For a reactor you drive yourself,
`_initialize`, an `init` export and each configuration call are calls like any
other, so the set is chosen from whatever the first few dozen calls ran,
set-up included. pdp11_beam makes 11 set-up calls and then runs its machine in
slices: the tier compiled 231 functions, the process went on to run 269, and
the other 38 stay interpreted for the life of the instance, two of them
because they cannot compile. Its compiled code arrived after about 25 seconds,
and later work ran about 15% slower than on a unit of all its functions
(`test/audit/PERF.md`, "What pdp11_beam measured"). For a guest like that,
[build a unit file](#build-compiled-code-ahead-of-time): it runs compiled from
the first call.

**A large hot set is split into two units.** One unit holds at most 4,096
functions, because each function needs a name and names come from a fixed
pool made at startup (nothing a guest supplies may become an atom). A hot set
of 4,097 to 8,192 functions is split into two units, automatically. Splitting
has two costs: a call from one unit into the other is slower than a call
inside a unit, and **a split module is never saved in the code cache**, so it
is compiled again on every start. Two units is the most the automatic split
makes, because a larger hot set is refused (below). The runtime never makes
more than four. CPython 3.12 runs 2,333 functions in one `_start`, which fits
in one unit: 1,105 seconds to compile the first time, two seconds on the next
start with the cache.

A hot set of **more than 8,192 functions is refused**: the module stays
interpreted, and the reason is recorded:

```text
1> wasm_jit:counts().
#{compiled => 0, entered => 0, reentered => 0, cached => 0,
  refused => 1, failed => 0, crashed => 0}
2> wasm_jit:diagnostics().
[{refused, {{sha256, <<...>>}, 3}, {limit, {too_many_functions, 9000}}}]
```

`counts/0` says how many compiles were refused; `diagnostics/0` keeps the
last few dozen reasons. To check ahead of time how many units a hot set needs,
call `wasm_jit:shard_count(NumberOfFunctions, Limits)`; to see how many units
an instance's module is loaded in, call `wasm_jit:shards(Instance)`.

## When compiled code is not used

**Every refusal falls back to interpreting**, and none of them is an error.
The runtime interprets when a function uses an unsupported instruction, when
every slot it may take is in use, when another process is already compiling
the same module, when the call has a fuel limit, when the compile fails, when
the compiler goes over its memory ceiling, or when the module was never
validated: a module record built without `wasm:compile/1` or `wasm:load/1`
always runs interpreted.

**A call with a fuel limit is always interpreted.** Fuel is counted at every
loop, and counting it inside compiled code would cost what compiling saved.
So a call made with a `fuel` limit runs interpreted even when the module is
compiled. This is per call: the same instance called without a fuel limit
uses its compiled code.

**To stop a call that runs too long, kill its process.** Compiled code has no
built-in deadline check, for the same reason. Killing a process in the middle
of compiled code is safe and leaves nothing broken behind:
`wasm_jit_lifetime_SUITE` tests it, along with a compiler killed mid-compile,
an instance destroyed while it compiles, and more modules than slots.

## The node-wide limit: slots for compiled code

A node has **256 slots** unless you set `max_compiled_modules`, in two pools,
and each loaded unit takes one:

- **64 general slots** take any unit. A large module compiled in parts takes
  one for each part, up to eight, so up to eight such modules have compiled
  code loaded at once, and more of those compiled in one piece.
- **192 small slots** take only a small unit: a module compiled whole, 256
  functions or fewer, whose lowered code is at most 40,000 words, about 1 MB
  of loaded code. A small unit fills these first and takes a general slot only
  when they are full. A guest that makes many small modules, such as a guest
  JIT's blocks, keeps them compiled without taking the large modules' slots.
  Together the small slots hold about 220 MB of code at most, an estimate:
  192 times the largest loaded code measured for a unit at that bound
  (`test/audit/PERF.md`, "Building ahead of time in parallel units"). A
  guest JIT's block is about 0.25 MB. More small slots can hold more, in
  proportion.
- **Any number of instances** can use that code: all instances of one module
  share its unit and its slot.
- A module that finds no slot is **not refused for good**: it runs
  interpreted, and is compiled on a later call once a slot is free.
- **A slot is given to another module** only when no call is running in its
  code and no process holds it, and a free slot is always taken first. The
  parts of one module go together, and only once no call is in any of them:
  a part's slot is never given away alone. A
  compile in the background lets go of its slot when it finishes; a process
  that compiled or adopted the code holds it until the instance is destroyed
  or the process exits. An instance whose code was replaced notices on its
  next call, and counts toward compiling again.
- A unit you preloaded holds its slots for as long as the process that
  loaded it lives, with or without an instance; a preload that finds one of
  its slots held by another module is `{miss, slot_busy}`.
- **At most 16 compiles run at once.** Each copies the instance it compiles,
  so the number does not grow with the small slots.

Each slot has a module name, `wasm_code_0` to `wasm_code_255` by default.
The runtime makes these names once, when the application first starts on the
node, from the number you set and from nothing a guest supplies. Generated
code never gets a new name, so a guest can never fill the node's atom table,
which is never cleaned.

### Raise the number of slots

Raise it when more modules want compiled code at once than the node has
slots: a guest JIT's blocks, or many guest modules each with its own unit.
The ones that find no slot run interpreted until a slot is free.

Set it in your release configuration, so it applies before the application
starts:

```erlang
%% sys.config
[{wasm, [{max_compiled_modules, 1024}]}].
```

- **From 64 to 8192.** A quarter of the slots, at least 64 and at most 1024,
  take any unit, and the rest take only a small one. At 64 every slot takes
  any unit. A value outside the range, or not a whole number, is logged once
  and the node uses 256.
- **Read once for the life of the node.** The slots are made the first time
  the application starts on the node, and stopping and starting the
  application keeps them; started again with another number, it logs a
  warning that names the number in force. To change it, restart the node.
- **Why only at startup.** Each slot is a module name, and a module name is
  an atom, which the node never frees. Making the names once, from a number
  you chose, keeps the atom count fixed however many modules a guest sends.
  The bound of 8192 keeps that fixed count small.
- **Unit files do not depend on it.** `wasm:precompile/2` builds every unit
  for one of the first 64 slots, which take any unit on every node. A unit
  file built on a node with 4096 slots preloads on one with 256, and the
  other way round.
- **The code cache is rebuilt once.** A unit saved in `code_cache_dir` is
  saved for the slot it was loaded in, and each module prefers a slot that
  depends on the size of the pools. From 260 slots the general pool grows,
  and any change from 256 resizes the small pool. After such a change, most
  saved units are not found, are compiled again in the background, and are
  saved for their new slots.

## Limit the memory one compile may use

The OTP compiler can use a lot of memory on a large guest: about 2.5 GB for
QuickJS's hot set, and 33 GB once for CPython's whole module. You can put a
**ceiling** on each compile:

```erlang
application:set_env(wasm, compile_max_heap_words, 250_000_000).  %% 2 GB
```

The value is in words (8 bytes each on a 64-bit system), so 250,000,000 words
is 2 GB. A compile that goes over it is stopped, the module stays
interpreted, and `wasm_jit:diagnostics/0` records
`{limit, {compile_memory, Words}}`. `wasm_jit:compile_limits/0` shows the
value in force; `max_heap_words => 0` means no ceiling.

**It is off by default** because no single number suits every guest. Measure
your own guest and set the ceiling a little above what it needs; see
"Sizing the ceiling" below.

What the ceiling does not cover:

- the first step of a compile, turning guest functions into Core Erlang,
  which happens before the compiler process starts;
- memory outside the compiler process's heap, such as the VM's allocators;
- the total of several compiles: up to 16 can run at once, each under its own
  ceiling. Use the budget below for that.

The VM checks the ceiling when it collects garbage, so a compile can go a
little over it between two collections.

A value that is not a whole number of words between `min_heap_size` and
`(1 bsl 59) - 1` is logged once and ignored; the tier keeps working.

## Limit the memory all compiles may use together

The ceiling limits one compile. Up to 16 compiles can run at once, so the
node could use 16 times the ceiling. The **budget** limits the
total:

```erlang
application:set_env(wasm, compile_budget_heap_words, 1_000_000_000).  %% 8 GB
```

The budget is also in words. **It works only together with a ceiling**: each
compile reserves its ceiling from the budget when it starts and gives it back
when it ends. Without a ceiling there is nothing to reserve, so a budget set
alone is ignored (reported as 0) and logged once.

How many compiles may run at once is the budget divided by the ceiling,
written `Budget div Ceiling` (whole-number division), but never fewer than 4
and never more than 16. With the two values above:

```text
1_000_000_000 div 250_000_000 = 4 compiles at once
```

`wasm_jit:compile_limits/0` shows the result as `max_concurrent_compilers`.

When a compile would go over the budget, it does not start: the module stays
interpreted and asks again on a later call. Compiles are not queued, because
a waiting compile would keep its input in memory, which is what the budget is
there to limit. A compile larger than the whole budget still runs when no
other compile is running, so a budget set too low slows compiling down
instead of stopping it.

The budget is a target, not a hard limit. Real memory use can be a little
higher: a stopped compile may still be finishing when the next one starts,
each compiler can go over its ceiling between collections, the process that
starts each compile is not counted (about 7% more on QuickJS), and the VM's
own allocators are outside it. Leave some room.

Both the ceiling and the budget are off by default.

**Sizing the ceiling.** Measure your own guest:

```sh
erlc -I _build/default/lib -o bench/paths bench/paths/compileheap.erl
erl -noshell -pa _build/default/lib/wasm/ebin -pa bench/paths \
    -run compileheap main your.wasm 3
```

The `worker MB` of the `child` line is the most one compile of that guest
used. Set the ceiling a little above it. You cannot predict it from the
module's size: on one guest it ranged from 4.95 to 6.77 KB per word of the
compiler's input, depending only on how it was measured.

## Choose a profile instead of setting each option

A `profile` sets the compile options for a kind of workload. Anything you set
yourself wins.

```erlang
{ok, I} = wasm:instantiate(M, Imports, #{profile => plugin}).
```

| | `plugin` | `script` |
| --- | --- | --- |
| for | a module called many times through an instance that lives long | a program run from start to end, usually an interpreter running a script |
| `compile` | `true` | `true` |
| `compile_quality` | `full` | `baseline` |
| `compile_after` | 32, the default | **1** |

`full` makes faster code; `baseline` compiles faster. On QuickJS, `full` ran
in 75.0 to 76.8 ms against 86.1 to 87.7 ms for `baseline`, but took 129.3
seconds to compile against 58.1. Those figures were measured before 0.16.0.
It made a warm QuickJS run about 26% faster at `full` and its compile 23%
slower, and the change behind that does not apply to `baseline`, so both
gaps are wider now, by amounts not yet measured. A plugin compiles once and
gains on every call after, so `full` is worth it. A script may run only a
few times, so the quicker compile wins unless it runs thousands of times.

`compile_after => 1` matters for scripts. A script is often a single call,
`_start`, so the default of 32 calls is never reached and nothing would ever
be compiled.

**Set `code_cache_dir` when you use `script`.** Otherwise the compile is paid
again at every start, and for a program that runs once per start that is a
loss: 58 seconds spent to save 1.9.

An unknown profile returns `{error, #{kind := unknown_profile}}`.

## What a reactor gets from it

A worker that restores a snapshot for each request makes a **new instance
every time**. A new instance looks for compiled code on its first call, so
each request uses the compiled code once it exists.

Compiling speeds up only the guest's own code, by about four times on Lua,
QuickJS and CPython. Accepting the request and restoring the snapshot cost the
same either way, so a whole request gains less. The tables, measured when a
restore still copied the snapshot, are in `test/audit/PERF.md`, section "A
reactor request before shared restore (from docs/compiled-tier.md)".

**Plan for the first start.** Compiled code arrives after a fixed amount of
compiling, and a reactor request is about ten times faster than a command, so
about ten times as many requests run interpreted before it: about 150 seconds
and several thousand requests on QuickJS. `code_cache_dir` is what makes the
next start immediate.

## What the cache key covers

A saved unit is used only if everything that could make it wrong is the same:
the module's content, the version of the generated-code format (the **ABI**),
the OTP release, the emulator type, the machine's word size and byte order,
the compile quality, the set of functions compiled, the slot it was built
for, and the kind of memory it was built for.

The machine is `<<"64-little">>` on the machines OTP's JIT runs on, and not
the operating system or its release: BEAM code does not depend on them, so a
unit file built on Linux loads on macOS with the same OTP release. You can
build a unit once and ship it to every platform.

Generated code reads memory 0 directly, so it is built for one way of holding
the bytes (`t:wasm_memory:kind/0`). The kind is part of what names a unit, in
the cache, in a unit file and among the units loaded on the node: an instance
only runs a unit built for the kind of its own memory 0, and the units of one
module for two kinds live side by side.

Two kinds of module are never saved:

- a module with no content hash, which means every module built from the text
  format;
- a module split into more than one unit. A split unit refers to the other
  units, and the key does not describe that link, so a saved one could be
  joined to the wrong partner. A guest large enough to split is compiled
  again on every start.

The cache keeps at most 512 MB and removes the oldest files first.
`wasm_code_cache:purge/0` empties it, and checks the directory first like any
other use, so it never deletes files somewhere else.

## What a memory access costs

Compiled code reads and writes the guest's memory through a small cache of
the two pages it used last, so most accesses skip the page table that a
restored memory uses. One load at address `A`, in page `P`:

```text
  the access, inline in the compiled function
    crosses two words? -------------yes---> wasm_exec:load_at, slow path
    P is the first cached page? ---yes---> read it, done
    P is the second cached page? --yes---> read it, done (at full only)
        | no
        v
  a helper function inside the compiled module
    P is the second cached page? --yes---> read it, swap the two
    outside the memory? ------------yes---> slow path, which traps
    above the snapshot's pages? ----yes---> memory added by growth
        |
        v
  the page table entry for P
    not written yet --------------> read the snapshot's page, not cached
    written ----------------------> read the private copy, cache it
```

A hit costs one comparison, or two on the second page. At the default
quality, `full`, the access itself tests both cached pages. At `baseline` it
tests the first only, and a hit on the second goes through the helper, which
swaps the two. A write to a page that was never written goes to the slow
path, which first makes a private copy of the page. [Memory](memory.md)
describes the page table, and
[Compiled tier internals](compiled-tier-internals.md#the-translation-cache)
the cache.

## Short notes

- `full` is the default quality. `baseline` skips one optimisation pass of the
  OTP compiler: it compiles about twice as fast and ran about 14% slower in a
  measurement made before 0.16.0, which made `full` faster still.
  Ask for `#{compile_quality => baseline}` when compile time matters more than
  run time.
- The tier is off by default on purpose: it made one real workload 8 times
  faster and another not faster at all.
- **A restored memory costs compiled code a lookup** when the two-page cache
  misses. A memory that was not restored pays one comparison.
- **A memory access compiles to its hits and a call.** The tests for the
  cached pages are at the access, and everything else is one call to a
  helper function in the module. Putting the whole lookup at every access
  instead made the code more than twice as big
  and the compile four times slower; `test/audit/PERF.md`, "The miss path out
  of line", has the numbers.
- **Generated code carries a format version, the ABI.** A release that
  changes the shape of generated code changes the ABI, and the changelog
  says so. What the tier cached on disk under an earlier release is then
  ignored and compiled again once, with nothing to set. A unit file you
  built with `wasm:precompile/2` is `{miss, abi}` at every boot until you
  build it again, or `{miss, format}` when the file's format changed too,
  and until then the module is interpreted and compiles in the background,
  so build your unit files again for such a release. The
  build hook that writes unit files at compile time rebuilds its own.
- **A call between compiled functions is a plain local call.** Only a call
  that can recurse checks the call depth, with one comparison. A function
  that only calls other arithmetic functions needs nothing of the instance,
  and a single result is returned as it is.
- **Compiled code holds an i32 unsigned.** Wrapping 32-bit arithmetic is
  then one `band`, as in hand-written Erlang. Values change back to the
  interpreter's signed form at every boundary, so you see no difference.
  [Compiled tier
  internals](compiled-tier-internals.md#how-compiled-code-holds-an-i32) has
  the details.
- **f64 arithmetic and table calls run inline.** f64 `add`, `sub`, `mul`,
  `div` and comparisons on ordinary floats are Erlang float operations, and a
  `call_indirect` to a function compiled alongside the caller is a local
  call; through a table that cannot change, the target is known when the
  code is compiled. [Compiled tier
  internals](compiled-tier-internals.md#how-a-call-through-a-table-finds-its-target)
  has the details.
- **Compiled code can go slightly past `max_depth`.** A chain of calls that
  cannot recurse is not counted, so a compiled call can go deeper than
  `max_depth` by at most the number of functions compiled together. A
  recursion is counted exactly, and a runaway one still traps. The trap from
  compiled code does not report the depth. [Compiled tier
  internals](compiled-tier-internals.md#how-a-compiled-function-calls-another)
  has the details.
- **`baseline` avoids an OTP compiler bug.** Without its optimisation pass,
  OTP 29.0.3 to at least 29.1.1 can overwrite a value it still needs in one
  rare code shape. The generator avoids that shape; [Compiled tier
  internals](compiled-tier-internals.md#values-a-multi-value-let-must-not-leave-unused)
  says what to check when you upgrade OTP.
- Every figure on this page comes from `test/audit/PERF.md`; what was tried
  and dropped is in `test/audit/ATTEMPTS.md`.

## Read this next

[Tuning](tuning.md): a process that calls a busy compiled guest needs a
heap floor, as [Give a floor to any process that calls a busy
guest](tuning.md#give-a-floor-to-any-process-that-calls-a-busy-guest)
shows. Before you change the tier itself, read
[Compiled tier internals](compiled-tier-internals.md), and
[Design notes](design-notes.md) for why it is built this way.
