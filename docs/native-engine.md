# The native engine

The native engine runs a guest's code in C instead of in Erlang. It is off by
default, and nothing runs in it unless you ask for it, one instance at a
time. Read this page before you turn it on: it says what you gain, what you
trust, and what the engine refuses. To change the engine itself, read
[Changing the NIF](contributing/nif.md).

**Do you need it?** Yes if a guest does a lot of work per call and you trust
native code on your node. On the guests this repository measures, the engine
ran QuickJS about 65 times faster than the interpreter and SQLite 10 times
faster, and it beat the compiled tier on QuickJS, SQLite and CPython without
a compile step: CPython answered its first request after 1.5 s, against
16.2 s to build the compiled tier's unit and 7.4 s more to answer with it.
No if the guest is small or does little per call, or if every line of code
that runs your guests must be Erlang. The numbers are in `test/audit/PERF.md`,
"The native engine, ahead of the compiled tier".

## The words on this page

| word | what it means here |
| --- | --- |
| **engine** | C code in the memory library, `wasm_mem_nif`, that runs a guest function's instructions. |
| **lowering** | turning a module's functions into the engine's own instructions, its **bytecode**. It happens once per module. |
| **code object** | a module's bytecode, checked and loaded into the engine. It lives as long as the module's entry in the module cache. |
| **exit** | the engine stopping a call to let Erlang do something, such as call a host function, then carrying on. |

## Check that you have it

```erlang
true = wasm_vm:available().
```

It answers `false` when the memory library was not built, on a node without
a C compiler or one built with `WASM_NIF=off`, and when the library loaded
is not the one this version of the application expects. Without the library
`kind => native` and `memory => native` are refused too, not only
`execution => native`; everything else still works.

## Turn it on

Load the module through the module cache, then ask for the engine when you
instantiate:

```erlang
{ok, Mod} = wasm:load_file("guest.wasm"),
{ok, Inst} = wasm:instantiate(Mod, Imports, #{execution => native}),
{ok, Results} = wasm:call(Inst, ~"run", []).
```

The first call lowers the module and loads its code object. That took 0.55 s
and 221 MB for CPython, about 10,600 functions. Every later call, from this
instance or another of the same module, reuses it. The code object counts in
the module cache's byte budget and goes when the module leaves the cache.
When the budget has no room for it, the call runs interpreted, with the same
answer, and a later call tries again once there is room.

`execution => erlang`, the default, runs the instance as before.

The WASI runners and the workers take the same option and pass it on:
`wasi_preview2:run_command/3` and `run_serve/3`, their `wasi_preview3`
forms, `wasi_http_listener` in its `serve_opts`,
`wasm_instance_worker:start_link/2` and `wasm_script_worker:start_link/2`.
Preview 1's `wasi:run/2` does not take it. A component's core modules each
run natively, one that imports its memory
on the memory another made native. See
[WASI 0.2](wasi-0-2.md#run-a-command-component),
[Using workers](worker.md#run-the-guest-in-the-native-engine) and
[Run requests in the native engine](scripting.md#run-requests-in-the-native-engine).

## What changes for the instance

- **Memory 0 is a native memory.** The engine reads a guest's memory
  directly, so the instance gets the `native` kind for memory 0 without
  asking. Read [A native memory](memory.md#a-native-memory) for what that
  means.
- **The compiled tier does not run.** `compile => true` is ignored for this
  instance: the engine takes its place.
- **Fuel is exact.** The engine counts fuel where the interpreter counts it,
  so a call with a `fuel` limit runs out at the same instruction either way.
  The compiled tier cannot count fuel.
- **Limits hold.** `max_depth` stops a deep recursion at the same depth as
  the interpreter, and a trap is the same error value.
- **A long call shares its scheduler.** The engine gives the scheduler back
  every quarter of a millisecond, so other processes keep running and a
  call can be killed promptly. That holds for code with no loop and no call
  too: the engine checks its clock at least every few thousand instructions
  and after every large fill or copy, and counts a call by what the callee
  runs and the locals it clears. Before each call out to Erlang it tells the
  scheduler how long it ran. A stack that has to grow past 4 MiB grows on a
  dirty scheduler, and a module with more than 4,096 globals has them read
  in on one.
- **A call's stacks go when it ends.** The registers and frames of a call
  are freed when it returns or traps, not when Erlang collects it.
- **Some work still runs in Erlang.** Host functions, calls into other
  instances and functions that use an instruction the engine does not have
  run as before, through an exit. The engine has the WebAssembly 2.0
  instructions on numbers and an integer part of SIMD; a function with
  references, exceptions, GC types or other SIMD runs interpreted.

## Restore an image into it

An image restores into an instance the engine runs, whichever execution
captured it. Ask for the engine when you restore:

```erlang
{ok, Fresh} = wasm:restore(Image, FreshBindings, #{execution => native}),
{ok, Result} = wasm:call(Fresh, ~"handle", [Arg]),
ok = wasm:destroy(Fresh).
```

Memory 0 is then a native memory made from the image: a copy of the
image's 4 KiB pages that hold data, where a default restore shares them. So
the restore costs more, and each live instance holds memory of its own:

| a started CPython | default restore | native restore |
| --- | ---: | ---: |
| `wasm:restore/3` | 0.23 ms | 0.84 ms |
| pages charged to the node budget, per live instance | 2 | 640, the whole 40 MiB |
| memory of its own, per live instance | none until the guest writes | 4.5 to 8.5 MB from the start |

The requests that follow are still faster: a CPython worker answered in
about half the time of the compiled tier, restore included. The numbers are
in `test/audit/PERF.md`, "Native restore and script workers on the engine".
A `wasm_script_worker` does this for you; see
[Run requests in the native engine](scripting.md#run-requests-in-the-native-engine).

## When it is refused

`wasm:instantiate/3` and `wasm:restore/3` answer `{error, Error}`:

| you see | why | what to do |
| --- | --- | --- |
| kind `native_unavailable` | the engine is not built on this node | build the memory library, or leave `execution` out |
| kind `native_execution`, reason `uncached_module` | the module did not come from `wasm:load/1` or `wasm:load_file/1` | load it through the cache |
| reason `imported_memory` | memory 0 is imported and is not a `native` memory | create the memory with `kind => native` |
| reason `memory_kind` | another kind was asked for memory 0, in `memory_opts` (`#{0 => #{kind => words64}}`) or a script worker's `memory` | leave the kind out, or ask for `native` |
| reason `shared_memory` or `memory64` | the engine reads only an unshared 32-bit memory 0 | run the instance as `erlang` |

## Short notes

- **What you trust.** The engine is C code running your guest's code, so a
  defect in it could crash the node, which a defect in Erlang code cannot.
  The bytecode is checked before it runs, every memory access is checked
  against the memory's size in C, and CI runs the engine's suites under
  AddressSanitizer, UndefinedBehaviorSanitizer and ThreadSanitizer. Read
  [Design principles](design-principles.md#pure-erlang-not-a-binding).
- **No machine code is made.** The engine interprets its bytecode. It makes
  no executable memory, installs no signal handler and switches no stacks.
- **Guests that gain least.** Code that is mostly calls, such as a naive
  recursive Fibonacci, gains less than code that is mostly arithmetic and
  memory access.

## Read this next

[A native memory](memory.md#a-native-memory), then
[The compiled tier](compiled-tier.md) to compare.
