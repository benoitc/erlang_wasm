# Changelog

## Unreleased

- **Two adapter conformance kit cases no longer fail on a slow machine.**
  The cleanup capacity case and the repeated requests case checked that the
  cleanup journal was empty as soon as the reservations were gone, but a
  journal record is removed a moment after its reservation, so a slow
  machine still showed it. They now wait for the journal as they wait for
  the reservations.
- **WASI preview 1's `proc_raise` is served.** A module that imports it was
  refused because the import was missing; that was the one preview 1
  function not provided. It now links, and every signal it raises answers
  "not supported" and lets the module carry on.
- **The compact import section.** A module can list several imports of one
  module in one entry, each with its own type or all sharing one, in the
  binary format and as `(import "m" (item "a") (item "b") (func))` in the
  text format. Such a module was refused as malformed. A component's core
  module can use it too, and the linker now also reads a core module that
  imports a tag, a 64-bit memory or a shared memory, where it used to stop
  with an internal error.
- **Wide arithmetic.** Modules can use the four instructions of the wide
  arithmetic proposal: `i64.add128` and `i64.sub128`, which add and subtract
  128-bit values held as two `i64`, and `i64.mul_wide_s` and
  `i64.mul_wide_u`, which give the full product of two `i64`. Such a module
  was refused before. The interpreter runs them; a function that uses one is
  not compiled by the compiled tier and stays interpreted.
- **The Component Model's own tests run with the other test suites.**
  They are written by the people who write the specification, and 549 of
  their 1,548 commands pass. The rest show what is missing: a full
  component validator, linking of nested components that import from each
  other, several async behaviours, and two wrong results: two core
  instances of one module share their state, and signed integers reach the
  guest as unsigned. [Features and conformance](docs/features.md) lists
  them.
- **WASI 0.3's HTTP checks what the specification asks.** A header value
  with a control character other than tab is refused, and so are the
  `proxy-authenticate` and `proxy-authorization` headers, at 0.2 too. A
  request's path and authority follow RFC 3986: a user name in the
  authority is accepted, a path that is not absolute is refused, and an
  empty path is `/`. A method or scheme given by name, such as `GET` or
  `https`, reads back as itself. A response status outside 100 to 599 is
  refused, and a request's options cannot be changed once it has them.
  A request with no path is sent to `/`. A response's trailers now reach
  the guest, and a request whose trailers fail is not sent. A request's
  own trailers are still not sent: the HTTP/1.1 client cannot send them
  yet.
- **The WASI 0.2 and 0.3 filesystems answer as the specification says.**
  The official WASI 0.3 tests found eleven places where a call answered the
  wrong error code or the wrong flags, in the code both versions share. An
  empty path is now no-entry, not invalid; a path call through a file is
  not-directory; a path that leaves its directory is not-permitted; advice on
  a directory is bad-descriptor; a directory can be opened to be changed,
  and reports the flags it was opened with; a file created with no flags is
  read and write; and a size past what a file can hold is file-too-large
  rather than a trap, in preview 1 too. A guest that relied on the old
  answers sees the new ones.
- **A WASI 0.3 program built with Rust runs its real entry point.** Such a
  program exports two `run` functions, the 0.3 one that holds the program
  and a 0.2 one that does nothing. `run_command` called the 0.2 one, so the
  program stopped at once with a trap. It now calls the 0.3 one, as
  wasmtime does.
- **You can follow a command while it runs.** `run_command` takes `stdout`
  and `stderr` functions, called with each write as it happens, and stdin
  can be a function that is asked for input when the program reads, for a
  0.2 or a 0.3 component.
- **The official WASI 0.3 tests run with the other test suites.** 54 of the
  55 pass; the last one needs request trailers in the HTTP/1.1 client.
- **Components can name an import by what it implements.** WASI 0.3.1 and
  later require reading the `implements`, `version-suffix` and
  `external-id` attributes on import and export names; a component that
  used them could not be loaded. An import such as
  `(import "primary" (implements "wasi:keyvalue/store") ...)` is served by
  its own name in your imports map first, then by the interface, so you
  can serve two imports of one interface apart or alike. `describe/1`
  reports the attributes.
- **Components can use the `map<K, V>` type.** WASI 0.3.1 and later require
  it. A map arrives in Erlang as a list of `{Key, Value}` pairs, in the order
  sent and with any duplicate keys kept, and you can pass either such a list
  or an Erlang map. A map whose key is a float or a list, or whose value
  holds a resource handle, a stream or a future, is refused when the
  component is read.
- **`ref.test` and `ref.cast` now recognise a caught exception.** Asked
  whether an exception reference is an `exn`, `ref.test` answered no and
  `ref.cast` trapped. The official test that checks this was in the test
  suite checkout but never run; every test file there is now either run or
  named out of scope with its reason.
- **The adapter conformance kit's cleanup deadline case no longer fails on
  a slow machine.** It checks that a job's deadline stops slow cleanup
  actions before any of them finishes, and each action now takes long
  enough that a deadline enforced a little late still stops it. 0.26.0
  fixed the other side of this case and left this one with too small a
  margin.

## 0.26.0

This release lets you choose how many compiled modules a node keeps loaded
at once: a new setting, `max_compiled_modules`, sets the number of slots
for them anywhere from 64 to 8192, where it was always 256. It also makes
two cases of the adapter conformance kit reliable on slow machines. Nothing
needs to change in your code: the default stays 256, and unit files and
saved images from 0.25.0 keep working.

### New

- **You can give a node more slots for compiled code.** A node held at most
  256 compiled modules at once, and a guest that made more, such as a guest
  JIT, ran the rest interpreted. Set `max_compiled_modules`, from 64 to 8192,
  before the application starts; the default stays 256. The number is read
  once for the life of the node, so a change needs a node restart: an
  application started again with another value logs a warning and keeps the
  slots it has. A value out of range is logged and replaced by 256. Unit
  files work on every node whatever its setting. After you change it,
  compiled code saved in `code_cache_dir` is mostly compiled and saved again
  once.

### Fixed

- **Two cases of the adapter conformance kit no longer fail on a slow
  machine.** The case that checks cleanup capacity now waits for the
  requests it cancels to be cleaned up before it ends, and the case that
  checks the cleanup deadline gives the adapter's cleanup enough time to
  run.

## 0.25.0

This release builds compiled code for large modules several times faster,
lets a unit file built on one machine load on any other with the same OTP
release, writes large buffers to files without copying them first, and
makes two vector operations that scan buffers much cheaper. It also
measures five real programs on each engine and shows how to ship a CPython
worker that answers its first request within a second. Unit files must be
built again, because the format of compiled code changed; saved snapshot
images from 0.24.0 keep working.
[Upgrade
instructions](https://github.com/benoitc/erlang_wasm/blob/0.25.0/docs/upgrading.md#0250).

### New

- **A unit file built on one machine now loads on others.** A unit file
  recorded the platform name OTP was built with, which names the operating
  system and, on macOS, its release, so a unit built on Linux, or on one Mac,
  was refused on the next Mac although its code was the same. It now records
  only what the code depends on, the word size and the byte order, so a
  unit built once loads on any machine with the same OTP release. Like
  every unit file from before this release, one that names the platform
  must be built again.
- **A CPython worker can answer within a second on a fresh node.** The
  Python guide now shows how to ship two files with your release: the
  compiled code your requests run, and the saved state of a started
  interpreter. A fresh node then answers its first request in about 0.65 s,
  instead of 31.5 s when it has to start the interpreter itself. This uses
  settings that already existed; nothing in the runtime changed.
- **The Python guide shows both ways to compile Python.** Build your own
  application and its pure-Python packages into one component with
  componentize-py, with no C toolchain, or build CPython itself to run code
  your users send. The guide also lists what the CPython build needs and
  shows how to add your own pure-Python packages to it.
- **Five real programs are measured on each engine.** A Markdown renderer, a
  JSON query tool, the BLAKE3 hash with and without SIMD, and a small plugin
  now have build, start, run and memory figures. Compiled code ran the four
  larger ones 3 to 12 times faster than the interpreter. BLAKE3's SIMD build
  ran four times slower than its plain build once compiled, so ship the
  plain one.

### Faster

- **Large modules build ahead of time several times faster, and with less
  memory.** `wasm:precompile/2` splits a large request into up to eight
  parts, compiled at the same time and kept in one unit file. CPython's
  request set built in 25 s instead of 164 s, with a peak of 5.7 GB of
  memory instead of 10.1 GB; QuickJS's in 13 s instead of 86 s, and
  SQLite's in 23 s instead of 107 s. Requests run slower on a unit built in
  parts than on one built whole: about 4% for SQLite and CPython, at most
  4.6%, and 1 to 2% for QuickJS. Unit files must be built again.
- **Writing one large buffer to a file no longer copies it first.** A
  preview 1 write of a single buffer copied the bytes it read from the
  program's memory before writing them. A buffer of 512 bytes or more, and
  any buffer in native memory, is now written as it is: a 64 KiB write from
  native memory takes about 12% less time, and one from the default memory
  about 1%, since reading the memory is most of it.
- **Two vector operations that scan buffers no longer build lists.**
  `i8x16.bitmask` and `i8x16.all_true`, which a program uses to search 16
  bytes at a time, turned each vector into a list of its lanes before looking
  at them. They now read the bits in place: a scan of 64 KiB with both takes
  52 µs instead of 1.2 ms and allocates a fourteenth of the memory. The
  other lane widths read the bits in place too.

### Fixed

- **The build hook no longer fails your build on a module it cannot
  compile.** The script that writes unit files at compile time is meant to
  report such a module, skip it and go on. It crashed instead, which stopped
  the build it ran in. It now reports the module, builds the others and
  exits successfully.

## 0.24.0

This release makes CPython requests faster when you choose native memory,
makes file access from WebAssembly programs faster and safer, and fixes
modules with many globals that loaded very slowly. Nothing has to be
rebuilt: compiled units and saved snapshots from 0.23.0 work as they are.
[Upgrade
instructions](https://github.com/benoitc/erlang_wasm/blob/0.24.0/docs/upgrading.md#0240).

### New

- **Snapshots can be restored into native memory.** Native memory is the
  optional mode where a program's memory is held by the memory library, in
  C, instead of on the Erlang heap. You can now restore any saved snapshot
  into it with the `memory_opts` option. Each restored copy holds its own
  memory, about 4.5 to 8.5 MB for CPython, and counts in full against the
  node's page budget.
- **Script workers can use native memory.** Set `memory => native` on a
  script worker. With compiled code, a CPython request took 8.5 ms instead
  of 14.4, or 4.1 ms instead of 6.4 with a fixed entry point. A worker
  given a kind of memory it does not support refuses to start.

### Faster

- **Reading a file as a stream.** With WASI 0.3, and with WASI 0.2 when
  the native file backend is not built, the whole file used to be read when
  the stream was opened. Now it is read piece by piece, as the program asks
  for it: the first bytes arrive in microseconds instead of over a
  millisecond, and reading a 4 MiB file to its end takes half the time.
- **Listing a directory.** With the native file backend, a listing no
  longer looks up each entry separately: 500 entries list 8 to 12 times
  faster. A long listing is read in batches, so other file operations no
  longer wait for all of it.
- **Writing to files (WASI preview 1).** An append takes half to three
  fifths of the time, and with the native file backend a write from one
  buffer takes two thirds. With that backend an append is also a single
  step, so two appends through the same open file can no longer overwrite
  each other.
- **Memory reads on OTP 29.2.** The slowdown on OTP 29.2 that 0.23.0
  warned about is gone. Reading 4 KiB or more from a program's memory takes
  about three quarters of the time it did on 0.23.0, and loading a
  snapshot's tables two thirds. Reads under 512 bytes are 2 to 4% slower.
  On OTP 29.1 little changes.
- **Loading a module with many globals.** The load time grew with the
  square of the number of globals, so a hostile module could take minutes
  to load. A module with 40,000 globals took 12.5 s and now takes 15 ms.
  Creating a CPython or QuickJS instance is about 10% faster too.

### Fixed

- **A program could reach files outside the folder it was given.** With
  the native file backend, if another process renamed a folder while the
  program was following a `..` in a path, the program could end up outside
  its folder. A `..` is now refused unless it goes back the way the path
  came. A path may also follow at most eight symbolic links in total.
- **A short file read could hand the program stray bytes.** With the
  native file backend, it now fails with an error instead.
- **Freeing a large native memory paused the node on Linux.** Freeing a
  gigabyte at once stopped every scheduler that needed memory for about
  25 ms. Memory is now freed 16 MiB at a time.
- **Two processes using one native memory at the same time was unsafe.**
  In C, two processes using the same bytes at the same time is undefined
  behaviour. Every access is now atomic, which makes it safe. The cost:
  in native memory, filling or copying 4 KiB or more takes 1.4 to 3.2
  times as long. The default memory is not affected.

## 0.23.0

Compiled code built ahead of time can now leave out what a guest runs only
while it starts: a unit for SQLite point selects or for a CPython reactor
is half the size or smaller and builds in about half the time or less, and its
requests are as fast or faster. On OTP 29.2 two paths are slower, because
of a change in OTP, with nothing to change on your side. Nothing has to be
rebuilt. [Upgrade
instructions](https://github.com/benoitc/erlang_wasm/blob/0.23.0/docs/upgrading.md#0230).

- **A unit can be built from what requests run, without the setup.**
  `wasm_jit:mark/1` starts a new window in the record of what ran, and
  `wasm_jit:executed_functions/2` lists what ran since. Functions that only
  run during setup, such as opening a database, are left out of the unit:
  for SQLite point selects the unit is half the size and builds in half the
  time, and selects are as fast. A CPython reactor's unit is half the size
  through `handle()` and a fifth with a fixed entry, and builds in under
  half the time.
- **OTP 29.2 runs a little slower on two paths.** OTP 29.2 turned off, for
  a security fix, the compiler optimisation that grew a binary in place.
  On it, reading a guest's memory into a binary is a fifth to a quarter
  slower, and decoding a snapshot's function tables about a quarter slower.
  Nothing needs changing, and the cost still grows only with the size.

## 0.22.0

Compiled code reaches a memory that can never change shape directly, which
makes a guest such as pdp11_beam boot a fifth faster and compile in two
thirds of the time; unit files must be built again. Three ways a worker
node could stop doing work without saying so are fixed, and the advice on
which guests gain from a native memory is corrected. [Upgrade
instructions](https://github.com/benoitc/erlang_wasm/blob/0.22.0/docs/upgrading.md#0220).

- **Compiled code reaches a fixed memory faster.** When a module's memory
  can never change shape, because its type fixes its size or because the
  module keeps it to itself and never grows it, compiled code now reaches
  it directly instead of through a cache of recent pages. pdp11_beam boots
  20% faster, and its compiled code builds in two thirds of the time.
  Modules that export their memory, as toolchains' output does, are
  unchanged. Unit files built by 0.21.0 are refused and must be built
  again.
- **A worker's reaper no longer hangs when a journal writer dies.** A writer
  that died during a write left the reaper waiting for ever, and with it
  every request that needed cleanup. The write now fails, the reaper
  restarts under its supervisor, and the next request is served.
- **`reaper_options` values are checked.** A value a setting cannot take,
  such as `max_cleanup_jobs => 0`, now refuses the start instead of
  stalling cleanup later.
- **A worker's start no longer waits for ever on its adapter.** Loading the
  guest is bounded by the new `artifact_timeout` option, 30 seconds unless
  you set it.
- **The advice on a native memory was wrong for 32-bit guests.** The
  pages said QuickJS and SQLite gain nothing from it. Measured, compiled
  QuickJS takes 0.70 of the time and SQLite's point select 0.66 of it, so
  such guests can ask for it like any other.

## 0.21.0

A component guest built with cooperative threads, such as OTP's emulator,
now holds a small fraction of the memory it did, and can run compiled. Its
threads no longer copy the guest's modules and they take the heap limits
of the process that runs it; the WASI runners pass the compiled tier's
options and the kind of memory to the guest; and a new function gives the
hot list such a guest needs. Nothing has to be rebuilt: unit files and
images from 0.20.0 load as they are. Options that were ignored now take
effect. [Upgrade instructions](https://github.com/benoitc/erlang_wasm/blob/0.21.0/docs/upgrading.md#0210).

- **Guest threads no longer copy the guest.** A thread started with a copy
  of the guest's modules that had lost all its internal sharing: for
  beam.wasm, about a gigabyte per thread, and 12 to 16 GB for one boot.
  Threads now start with about 1.5 MB, and that boot holds about 190 MB.
  [Measurements](https://github.com/benoitc/erlang_wasm/blob/0.21.0/test/audit/PERF.md#a-guest-threads-process).
- **Guest threads take the caller's heap limits.** A component guest's
  threads, and the stackful tasks of a component called by another, ran
  with no heap ceiling, even inside a worker that set `max_heap_words`,
  and could not be given a heap floor. They now take the heap floor and
  ceiling of the process running the guest call. Give that process a floor
  for a threaded guest: beam.wasm boots in 20 s with one instead of about
  53 s.
- **A WASI command can run compiled.** `run_command/3` and `run_serve/3`,
  0.2 and 0.3, did not pass the compiled tier's options to the guest's
  modules. They now take `profile`, `compile_quality` and `compile_after`.
  With a unit file preloaded and `profile => plugin`, a command whose run
  never returns, such as a language runtime that boots and then waits, runs
  compiled from its first instruction.
- **A WASI command can use a native memory.** The same runners take
  `memory`, `words64` or `native`, as `wasm:precompile/2` does. A kind the
  runtime does not have is an error, and `native` is still refused for a
  shared memory.
- **Which functions any process ran.** `wasm_jit:executed_functions/1`
  says which functions of a loaded module any process has run, threads of
  a component included. Before, only the process that asked could be asked
  about, so a guest that runs in threads, or in a process you cannot reach,
  could not give the hot list a unit file needs. Pass the list to
  `wasm:precompile/2`.
  [Measurements](https://github.com/benoitc/erlang_wasm/blob/0.21.0/test/audit/PERF.md#which-functions-any-process-ran).

## 0.20.0

Compiled code is faster on large functions and on 64-bit values: a guest
that is an emulator ran a workload in under two thirds of the time. A linear
memory can now keep its bytes in an optional native library, for guests of
that kind. **Rebuild any precompiled unit files you ship.** The
generated-code ABI is now 32 and the unit file format changed.
[Upgrade instructions](https://github.com/benoitc/erlang_wasm/blob/0.20.0/docs/upgrading.md#0200).

- **Compiled code passes fewer values between the parts of a function.** A
  block, loop or `if` handed what follows it every local it writes. It now
  hands over only the ones that are read again, and code reached from one
  place only runs in line where it is reached. Large functions with many
  locals, such as an interpreter's main loop, get smaller and faster code.
  On the Mac mini the instruction loop of an aarch64 emulator ran a package
  lookup in 0.76 of the time and QuickJS a script in 0.90.
  [Measurements](https://github.com/benoitc/erlang_wasm/blob/0.20.0/test/audit/PERF.md#a-continuation-that-takes-only-live-locals-2026-12-05).
- **64-bit values that are small stay cheap in compiled code.** Unsigned
  comparisons of 64-bit integers, unsigned shifts right by a constant of 5
  or more, and loads of 1, 2 or 4 bytes into a 64-bit value no longer go
  through big-integer arithmetic when the values fit 60 bits. The same
  lookup took 0.82 of the time again, and QuickJS 0.92.
  [Measurements](https://github.com/benoitc/erlang_wasm/blob/0.20.0/test/audit/PERF.md#i64-operations-that-keep-a-small-value-small-2026-12-05).
- **A linear memory can keep its bytes in an optional native library.**
  Create it with `kind => native`. A guest that works on 64-bit values ran
  that lookup about 10% faster on one, and 3% more with two loads made in
  one call, in half the memory. No memory uses the library unless you ask,
  and the runtime still builds and runs without a C compiler. For such a
  memory the bounds check is C code: read
  [A native memory](https://github.com/benoitc/erlang_wasm/blob/0.20.0/docs/memory.md#a-native-memory) before using it for
  guests you do not trust.
- **A unit file says which kind of memory it was built for.**
  `wasm:precompile/2` takes `memory`, and the build hook writes
  `<file>.native.unit` for an entry that asks for it.

## 0.19.0

Small cached modules now prepare their functions once for use across
requests. Modules that call each other through a shared table do less work
per call, and a chain of indirect tail calls can cross instances at the
same call depth. **Rebuild any precompiled unit files you ship.** The
generated-code ABI is now 26. [Upgrade instructions](https://github.com/benoitc/erlang_wasm/blob/0.19.0/docs/upgrading.md#0190).

- **Small cached modules.** For up to 256 defined functions, `wasm:load/1`
  prepares the default fused instructions once. Each new process can
  instantiate the module without repeating that work. On the M5 Pro Mac
  mini, a 200-function request went from 114 to 5.6 µs. Its cold load
  rose from 0.89 to 1.08 ms and its cache entry from 364 to 505 KB.
  [Small-module measurements](https://github.com/benoitc/erlang_wasm/blob/0.19.0/test/audit/PERF.md#sharing-a-small-modules-lowered-functions).
- **Calls between instances.** Compiled indirect calls reuse the target
  they just checked. Each new call still reads the table, so replacing a
  function takes effect on the next call. On the Mac mini, 20,000
  round trips at baseline compiler quality went from 14.36 to 11.98 ms.
  Full quality also ran faster once warm, with higher compile wait and
  peak RSS in some runs. [Indirect-call measurements](https://github.com/benoitc/erlang_wasm/blob/0.19.0/test/audit/PERF.md#dynamic-indirect-calls-into-guest-generated-blocks-0181).
- **Indirect tail calls.** A `return_call_indirect` into another
  instance releases the caller's frame and its handlers. One million
  alternating calls completed with `max_depth` set to four, both
  interpreted and compiled. [Tail-call measurements](https://github.com/benoitc/erlang_wasm/blob/0.19.0/test/audit/PERF.md#foreign-indirect-tail-transfers-independent-experiment-against-0181).
- **Writes into guest memory.** `wasm:write_memory/3` copies eight words
  per loop iteration on aligned runs of at least 64 bytes. A 16 KiB
  write on the Mac mini went from 11.68 to 10.26 µs. The SQLite
  workloads stayed below the 5% improvement threshold. [Memory-write measurements](https://github.com/benoitc/erlang_wasm/blob/0.19.0/test/audit/PERF.md#eight-word-stores-into-guest-memory).

## 0.18.1

Large binary modules use less memory during loading, and component images
with tables that reference functions in other cores restore faster.

- **Binary module loading.** When a binary defines more than 256 functions,
  `wasm:load/1` and `wasm:compile/1` check syntax and validate one body
  at a time. Binary compilation also caps its requested minimum process
  heap at 1,048,576 words. On an M5 Pro Mac mini, a cold load of the
  12.7 MB Linux kernel went from 1,357 to 176 MiB peak RSS and from 499
  to 350 ms. The public decoder still returns decoded instructions, and
  malformed and invalid modules keep their error classifications.
  [Load measurements](https://github.com/benoitc/erlang_wasm/blob/0.18.1/test/audit/PERF.md#peak-memory-during-a-binary-module-load).
- **Component image restore.** Restore writes each affected table once
  when reconnecting function references across cores. Previously it copied
  the whole table for each reference. On the Python calculator component,
  a call using a restored image went from 327 to 72 ms.
  [Restore measurements](https://github.com/benoitc/erlang_wasm/blob/0.18.1/test/audit/PERF.md#restoring-a-components-references-to-sibling-functions).
- **Module cache tests.** The concurrent-load tests now control when a
  module is published so they reliably exercise callers waiting for it.

Applications can keep their existing compiled units and snapshot images.

## 0.18.0

A guest that runs its own JIT, such as an emulator, now keeps the blocks it
makes compiled and calls them compiled, and a module only called from
another instance gets compiled. A large module takes a fraction of the
memory it took and loads faster, and compiled code runs faster. Also fixed:
compiled code no longer adds atoms that depend on the guest's code, a node
no longer aborts when the module cache fills its literal area, and on Linux
a UDP socket talks from the right address after it reconnects. Compiled
code cached by 0.17.0 is compiled again and unit files must be built again;
core and component images stay valid. The module cache now holds at most
half the node's literal area, 512 MiB on a node started without `+MIscs`,
and code that reads `#func.body` reads a new form. The upgrading page has
what to change.

### Changes

- **New: a module only called from another instance gets compiled.** A
  module nothing called directly was never compiled, however often it ran.
  For a module of 256 functions or fewer, calls from another instance now
  count toward `compile_after`, so it compiles like one called directly,
  and `compile_after => 0` compiles it as soon as it is instantiated.
- **Fixed: compiled code added atoms that depended on the guest's code.**
  Each function the compiled tier compiled left behind atoms named after the
  shape of its code, and a node never frees an atom. Compiling many different
  modules, or a guest that keeps making code as a guest JIT does (about sixty
  atoms for each block), grew the atom table without bound until the node
  could stop. Compiled code now takes its names from a fixed set.
- **Fixed: a module that was never validated could run another module's
  compiled code.** Every module built without `wasm:compile/1` or
  `wasm:load/1`, from a decoded or hand-made module record, looked the same
  to the compiled tier, so the second one compiled could run the first one's
  code. Such a module now always runs interpreted.
- **Fixed: loading more modules than the node's literal area holds aborted
  the node.** Cached modules live in the literal area, 1 GiB unless the node
  is started with `+MIscs`, and the cache allowed 2 GiB, so a node loading
  large modules wrote a crash dump and stopped. The cache now holds at most
  half of that area and refuses a load that would not fit with
  `module_cache_full`. Start the node with a larger `+MIscs` to cache more.
- **Fixed: an image file whose globals or tables are not its module's
  failed only when restored.** Such a file, which only a hand-made or
  damaged one can be, loaded, and its restore failed with `internal`. It is
  now refused when it is loaded, with `snapshot_wrong_shape`, so a worker
  treats it as no image and captures.
- **Fixed: on Linux, a UDP socket kept the local address of its first
  peer.** A guest socket that talked to the loopback address and then
  connected over IPv6 to a peer on the network went on sending from the
  loopback address, and reported it as its local address, so the peer could
  not answer. A disconnected socket also lost its port and stopped hearing
  what was sent to it. Each connect now takes the local address of the route
  to its peer and keeps the port, and a connect that fails leaves the socket
  with the peer it had.
- **Faster: a call into another instance runs its compiled code.** A
  function reached through a table or a function reference from another
  instance, such as a block a guest's own JIT made and placed in the guest's
  table, always ran interpreted, even when its module was compiled, and so
  did a call back into the caller. Such a call now runs the callee's
  compiled code at the caller's depth, unless the call is metered or the
  callee's `max_depth` differs from the outermost call's.
  `wasm_jit:counts()` counts it as `entered`.
- **Faster: a guest that makes many small modules keeps them compiled.** At
  most 16 modules could have compiled code at once, and each new one took the
  slot of one nobody was running at that moment, which then ran interpreted
  for good. Small modules, compiled whole and of modest size like a guest
  JIT's blocks, now have 240 slots of their own; a free slot is used before
  any module's code is replaced; and a module whose code was replaced compiles
  again. An emulator guest with its JIT on now runs a sort in 45 s instead of
  101 s, a loop in 39 s instead of 109 s and a hash in 4.5 s instead of
  6.8 s. At most 16 compiles still run
  at once, and each small module's code is bounded in size, so the small
  slots hold about 270 MB at most by estimate.
- **Faster: compiling is quicker and compiled code runs faster.** The
  compiled tier generates less code for each block, loop and branch, so a
  small module compiles in a little over half the time (0.56 times as long
  for the blocks a guest JIT makes), and the code it makes runs faster
  (QuickJS 6%, a tight loop about twice as fast). A function that declares
  many locals but uses few of them, which was left to the interpreter, now
  compiles.
- **Faster: a large module takes a fraction of the memory it took.** A
  module of more than 256 functions decoded from bytes now keeps its function
  bodies as their bytes, instead of a tree of terms about thirty times their
  size, and reads each body from its bytes on its first call. That is what
  `wasm:load/1` puts in the module cache: CPython's module went from 194 MB
  in the cache to 22 MB, and loading it takes 36% of the time it took.
  Putting an instance of such a module in `persistent_term` is about sixty
  times faster, and a function's first call takes about a fifth less time
  than it did. Code that reads `#func.body` through `wasm.hrl` reads a new
  form; `docs/upgrading.md` says what to call instead.
- **Faster: compiled loops pass fewer values.** A loop's compiled code passed
  every value it reads from outside the loop again at every step. Those values
  now travel together, so compiled QuickJS runs about 9% faster, and SQLite
  is unchanged.

## 0.17.0

Workers now keep their snapshot images between restarts by default, and a
component's image can be kept too. A worker's image goes to a directory under
your user's cache that only you can read: set `snapshot_storage` to `none` to
keep nothing, or name a storage of your own. A `snapshot_dir` you set must now
be writable only by the node's user, or it is not used. Also new: a host for
`wasi:config/store`, guides for building guests with TinyGo and with Go, and
a faster long-lived guest. Compiled code, unit files and core images from
0.16.0 stay valid; a CPython worker captures once after you upgrade, because
its image is now filed by what its library holds. The upgrading page has what
to change.

### Changes

- **New: component images survive a restart.** A component image lived only
  in the node that captured it. It can now be saved to a file or kept in a
  snapshot storage, and a worker files one as it files a core image, so a
  restarted component worker restores instead of initialising again.
  Loading checks the image against the component you name, core by core, and
  `wasm_component:instantiation_paths/2` says which cores a set of imports
  builds. A worker whose image was captured on other paths than its imports
  choose now captures a fresh one before serving.
- **New: workers keep their snapshot images by default, and you choose
  where.** A worker's image of a started guest was kept between restarts only
  when `snapshot_dir` was set. It is now kept by default, as files in a
  directory under your user's cache that nobody else can read, so a CPython
  worker restarts in about a second instead of a hundred. Set
  `snapshot_storage` to `none` to keep nothing, or to a module of your own to
  keep images in a database or an object store: `wasm:encode_snapshot/1` and
  `wasm:decode_snapshot/2` give and read an image's bytes. A `snapshot_dir`
  you set must now be writable only by the node's user, or it is not used.
- **New: a host for `wasi:config/store`.** A component that reads its
  configuration through `wasi:config` loads now: give the values with the
  `config` option of `wasi_preview2:command/1`, `run_command/3` or
  `run_serve/3`, as a map of keys to values. A key you leave out reads as
  absent, and without the option such a component is refused as before. It
  serves version `0.2.0-rc.1`, which Wassette's `get-weather-js` and
  `github-js` examples import. The standard snapshot hooks declare it, so
  such a component can be captured, and a restored instance answers from the
  grant it is restored with.
- **New: `WASM_NIF=off` builds without the optional file NIF**, whatever
  the machine has, and the runtime then uses its pure Erlang file resolver.
  The step that builds the NIF, a POSIX shell script, now runs only on
  Linux, macOS, Solaris and the BSDs.
- **New: how to build a component with Go's own toolchain.** The guide to
  producing guests shows the build: a `wasip1` reactor with
  `//go:wasmexport` exports, made a component with wasmtime's preview 1
  reactor adapter. Such a component runs, and a suite now checks it against
  wasmtime's answers.
- **New: how to build a guest with TinyGo, and what its scheduler costs.**
  TinyGo's default goroutine scheduler runs on every call to an export: a
  call takes about 4 ms interpreted and 0.8 ms compiled, against under a
  microsecond when the guest is built with `-scheduler=none`. The guide to
  producing guests shows the build and says when to drop the scheduler.
- **New: how to give a guest the memory compiled code reaches fastest.** A
  memory that cannot grow, of a power of two from 2 MiB to 4 GiB, is kept in
  one piece, but toolchains give a memory that grows. The guide to producing
  guests now gives the link flags for C, C++ and Rust, how to check a module,
  and what it costs; an emulator linked this way ran in 0.86 to 0.89 of the
  time. Its C examples now use `--target=wasm32-wasip1`, which wasi-sdk 34
  requires.
- **Fixed: a component restored with imports that build it differently
  failed inside the runtime.** A restore whose imports would build the
  component's cores on another path, or that lack a grant the capture had,
  is now refused with `snapshot_wrong_shape` or `unresolved_import`.
- **Fixed: a CPython worker could restore an image of an older standard
  library.** Its image was filed under the adapter's version alone, so a
  library rebuilt at the same path restored the image of the old one. What the
  library holds is now part of the key, and the first start after you upgrade
  captures once.
- **Fixed: image files were readable by every user, and two nodes saving to
  one directory could write the same temporary file.** An image can hold what
  the guest read while it started. Image files are now readable by their owner
  only, and every save writes a temporary file of its own.
- **Fixed: a component whose guest sets itself up in `_initialize` ran
  without that set-up.** A toolchain that makes a component from a reactor
  module calls the module's `_initialize` from a small core of its own when
  the component is instantiated. The runtime did not build that core when
  every export came from the main one, so the set-up never ran, and a
  component built by TinyGo, whose runtime starts there, failed on every
  call. The set-up now runs in every instance, and a TinyGo 0.44 component
  answers as it does in wasmtime.
- **Faster: a long-lived guest that is the only user of its instance.** Such
  a guest, a database for example, kept every function body it prepared on
  its own heap, and each garbage collection copied them: one SQLite query in
  37 took 1.8 ms instead of 0.1 ms. It now shares them with the module's other
  instances and lets go of those that run compiled, and the slowest query in
  a hundred takes 0.13 ms.
- **The compiled tier's guide says what set-up calls do.** The calls that set
  up a reactor, such as `_initialize` and `init`, count toward
  `compile_after`, and the tier chooses what to compile once, from what has
  run by then. A guest that runs other functions later keeps them
  interpreted for the life of the instance; the guide says to build a unit
  file for such a guest.
- **The compiled tier's guide tells C and C++ authors how to keep a guest
  that uses `setjmp` or `try` compiled.** The function that catches stays
  interpreted, so keep it small and call the hot loop from it. Link with
  `--no-wasm-opt`: when Binaryen's `wasm-opt` is installed, clang runs it,
  and it can inline the loop back into that function without a message.
- **`bench/paths/coverage.erl` reads any module and names the large
  functions.** It used to fail on a module with host imports of its own; it
  now gives each a stub. It also lists the largest functions with their
  index, size, locals and whether they compile, which is how you find the
  one function that stays interpreted. The command in the guide is fixed:
  it now puts the runtime's dependencies on the path.
- **The component guide says how long core modules stay loaded.**
  Destroying a component instance does not unload its core modules: they
  stay loaded for the process that instantiated it until that process exits,
  so the next instance finds them. `wasm_component:destroy/1` and the guide
  say so, and point to `hold/1` for a server that instantiates in short-lived
  processes.

## 0.16.0

Two speed-ups and a fix, with nothing to change in your code. At the default
compile quality, compiled code that works across two regions of a guest's
memory, as a database or a JavaScript engine does, is faster: a redb lookup
by about 14% and a warm QuickJS run by about 26%. A Rust or C guest, which
moves its stack pointer on most calls, is a little faster: 2 to 3% on redb.
An instance called through a table now keeps the integer globals it set
before a trap. Compiled code cached by an earlier version is compiled again.
A unit file you built with `wasm:precompile/2` is not loaded until you build
it again; the build hook that writes unit files at compile time rebuilds its
own.

### Changes

- **Fixed: an instance called through a table forgot a global it set before
  a trap.** When one instance called a function of another through a table
  and that function trapped, the other instance's next call found the global
  as it was before. It now keeps the value when the global is a 32- or
  64-bit integer the module keeps to itself, such as a stack pointer. A
  global of another type, a memory it grew and a segment it dropped are
  still lost in that case.
- **Faster: a guest that moves its stack pointer.** A Rust or C guest keeps
  its stack pointer in a global that no other module sees, and changes it on
  entry to and exit from most functions: a lookup in a redb database guest
  changes it dozens of times, a durable commit well over a thousand.
  Changing such a global, any mutable 32- or 64-bit integer global a module
  neither imports nor exports, now costs less. In compiled code it is more
  than three times as fast, and a redb lookup is about 2% faster and a
  durable commit about 3%.
- **Faster: compiled code that works across two regions of memory.** A
  guest that moves between two regions of its memory, as a database or a
  JavaScript engine does, runs faster compiled at the default quality,
  `full`: a redb lookup by about 14%, a durable commit by 2 to 4%, and a
  warm QuickJS run by about 26%. Compiling takes 15 to 23% longer and the
  compiled code is about 8% larger. At `compile_quality => baseline`, which
  `profile => script` and a script worker's `compiled => true` use, the
  speed does not change.

## 0.15.1

A fix and a speed-up, with nothing to change in your code. A component that
embeds an interpreter, such as one built with componentize-py or
componentize-js, now links in seconds: the Python one never finished
linking, and the JavaScript one took about 20 s for every instance. Copies
between your code and a guest's memory, and a guest's own copies and fills,
are faster, which makes a database guest 2 to 4% faster. The tuning guide
now shows how to give a heap floor to a process of yours that calls a busy
guest.

### Changes

- **New in the guides: a heap floor for any process that calls a busy
  guest.** [Tuning](docs/tuning.md) spoke only of script workers. A process
  of yours that calls a compiled guest doing real work, a storage engine for
  example, collects its heap over and over while the guest runs. On a redb
  database guest, a floor of 262,144 words made a random get about 21%
  faster and a durable commit 21 to 26% faster. The guide shows how to set
  one, and which processes the runtime starts cannot take one yet.
- **Fixed: linking a component that embeds an interpreter could take
  minutes, or never end.** A Python component from componentize-py or a
  JavaScript one from componentize-js spent its time linking its imports
  rather than running: the Python one never finished, and the JavaScript
  one took 19 to 21 s for every instance. A deadline could not stop it,
  because the time went into one step the runtime cannot interrupt. The
  Python one now instantiates in about 2.6 s, and the JavaScript one in
  about 3 s the first time and 13 to 14 ms each time after.
- **Faster: copies between your code and a guest's memory, and inside
  it.** `wasm:read_memory/3` of a 4 KiB page is about 17% faster. In a
  guest, a 1000-byte copy to an odd address is about 23% faster, a 22-byte
  one about 4.5 times as fast, and a 127-byte fill at an odd address about
  twice as fast. A redb get and a durable commit are 2 to 4% faster. A guest
  sees the same memory as before.

## 0.15.0

You can read a component's exports and imports, with their types, without
running it, and a call now refuses an argument that does not fit its type
instead of changing it. HTTP can be granted by host name alone. A guest's
sync now makes its writes durable, so a database built for WASI keeps the
transactions it committed through a power loss. A guest that uses
exceptions gives the same answers once compiled, compiled code on a memory
of fixed size runs faster, and an error says when the memory limit caused
it. The runtime now requires erlang_h1 0.14 and h2 0.19.1, and compiled code
cached by an earlier version is compiled again.

### Changes

- **New: describe a component.** `wasm_component:describe/1` lists every
  export and import of a component with the types of its functions,
  parameter names included, read from the bytes without running the
  component. You no longer have to write each signature you pass to
  `call/4` by hand: take it from the description.
- **New: read a component's custom sections.**
  `wasm_component:custom_sections/1` lists the custom sections at the top of
  a component, such as `producers`, `component-name` and `package-docs`,
  with their bytes as they are. They were skipped and out of reach.
- **New: grant HTTP by host name.** `wasi_preview2:command/1` and the 0.3
  host take an `http` grant, used by `wasi:http` alone: the host resolves the
  names a component's requests ask for, and the component gets no sockets and
  no name lookups from it. Before, reaching a host by name took
  `resolve => allow` in the `network` grant, which also let the component
  resolve any name through `wasi:sockets`. An `http_authorize` hook decides
  each request by host name before any lookup, and by address after, so you
  can allow `api.example.com` and refuse private addresses. Without `http`,
  nothing changes.
- **New: a guest can sync a directory**, in preview 1, 0.2 and 0.3. A
  database needs it to make a file it created, renamed or removed survive a
  power loss. Without the NIF the guest is told this is not supported.
- **New: an error says when it follows the memory limit.** When
  `max_memory_pages` refuses a guest's `memory.grow`, a Rust or C guest
  usually aborts, and the call failed with the same `unreachable` trap as any
  crash. The error of that call now carries `memory_limit` in its `ctx`,
  with the limit and the size the guest asked for, so you can tell a guest
  that ran out of memory from one that crashed. The class and kind of the
  error do not change.
- **Changed: arguments that do not fit their type are refused.** `call/4`,
  `call_async/4` and `start_async/4` changed a value that did not fit
  without saying so: 256 passed as a `u8` reached the guest as 0, a negative
  `u32` wrapped around, and a char or a string that was not valid Unicode
  went in as it was. A call now checks every argument first, and one that
  does not fit is an error that says which argument, and where inside it, was
  wrong; the guest does not run. A value a host function returns is checked
  the same way. `wasm_component:check/2` runs the check alone. The check
  costs a few tens of nanoseconds at most on small arguments, and a 15 KiB
  string argument makes the call about 18% slower, because the string is
  read once more. This changes what you get back: see
  [Upgrading](docs/upgrading.md).
- **Changed: the sync open flags are refused.** `DSYNC`, `RSYNC` and `SYNC`
  in preview 1, and `file-integrity-sync`, `data-integrity-sync` and
  `requested-write-sync` in 0.2 and 0.3, were accepted and reported back
  while every write went on as before. The guest now gets `ENOTSUP` or
  `unsupported`, as on wasmtime, and should sync instead. See
  [Upgrading](docs/upgrading.md).
- **Changed: on macOS a guest's sync also flushes the drive's cache.** With
  the NIF, `fd_sync`, `fd_datasync`, `sync` and `sync-data` now wait until
  the drive has written its cache, as on wasmtime, so the data survives a
  power loss. Without the NIF a sync keeps writes in order but does not flush
  that cache.
- **Changed: erlang_h1 0.14 and h2 0.19.1.** The runtime now requires
  `erlang_h1` 0.14 and `h2` 0.19.1, where it required 0.11 and 0.18. A
  project that pins either library itself must move to these versions.
- **Fixed: `fd_sync` and `fd_datasync` did nothing.** They answered success
  without syncing, so a database in a preview 1 guest believed its commits
  were on disk when they were not. They now sync the file, and answer
  `EBADF` for a descriptor that is not open and `ENOTCAPABLE` for one without
  the right. A read-only preopen does not give that right.
- **Fixed: a sync the filesystem cannot make was reported as done.** On a
  regular file or a directory the guest now gets the error. A pipe or a
  device still syncs without complaint, since it has nothing to sync.
- **Fixed: a long write to a 0.2 file stream lost data.** A
  `blocking-write-and-flush` of more than 1 MiB wrote the first MiB and
  reported success. Every byte is written now, or the write fails.
- **Fixed: `fd_allocate` did not reserve space.** It only grew the file, so
  a later write into the range could still fail for want of space. The space
  is reserved now, and a filesystem that cannot reserve it says so.
- **Fixed: `fd_advise` accepted any descriptor.** It answered success for a
  descriptor that was closed or never opened. It now answers `EBADF` for a
  descriptor that is not an open file, and `ENOTCAPABLE` for one without the
  right. The host still takes no action on the advice itself.
- **Fixed: two values that could not be passed to a component.** An
  `option`, `result` or variant argument whose type holds a float in one
  case, passed in a case without it, such as `none` for an `option<f64>`,
  was refused or crashed the call; and `flags` with more than 32 names were
  passed in the wrong form. Both now reach the guest as the Component Model
  lays them out.
- **Fixed: a guest that uses exceptions could answer differently once
  compiled.** A module that uses WebAssembly exceptions, such as a C or C++
  guest built with them for `setjmp`/`longjmp` or C++ `throw`, runs partly
  compiled, because the functions that throw or catch stay interpreted.
  When an exception passed through compiled functions before it was caught,
  the handler lost what those functions had changed: a global such as a C
  stack pointer, a memory that grew, a dropped segment. When nothing caught
  it and the export was compiled, `wasm:call/3` raised instead of returning
  the `uncaught_exception` error. Both now behave as they do interpreted, so
  the guest gives the same answers once the tier compiles it, minutes into a
  run, as on its first call. When the exception left another instance,
  called through a table, that instance also keeps what it changed before
  the throw.
- **Fixed: a server closing its connection killed the guest's process.** An
  outbound HTTP/1.1 request whose server closed the connection after its
  response, as any server answering `connection: close` does, sent the
  process running the guest an exit signal: a process that does not trap
  exits died, during the call or just after it, and one that does found the
  connection's messages left in its mailbox. With `erlang_h1` 0.14 the
  process survives, the runtime now leaves its mailbox clean, and the
  connection still closes when the process dies.
- **Fixed: an HTTP/2 request left messages in the guest's mailbox.** With
  `http_transport => wasi_http_h2`, every outbound request left two messages
  from its connection in the mailbox of the process running the guest, one
  when the connection opened and one when it closed, so a guest that made
  many requests collected them for as long as it ran. They are taken out
  now, as the HTTP/1.1 transport already did.
- **Faster: compiled code on a memory that cannot grow.** A memory whose
  maximum is its size, when that size is a power of two above 1 MiB, is now
  held in one piece, and compiled code reaches any part of it without leaving
  its fast path. Before, compiled code that worked across many parts of a
  memory at once, like the emulator in a Linux kernel compiled to
  WebAssembly, took a slower path on about half of its memory accesses. That
  kernel now runs its programs about 14% faster and reaches its shell prompt
  in 2.8 s instead of 3.3 s. Compiled code cached by an earlier version is
  compiled again, and unit files built by an earlier version must be built
  again.

## 0.14.0

Compiled code you build ahead of time. A unit file shipped with your
release is loaded at boot, so a node runs compiled code from its first call,
and a guest whose calls never return runs compiled at all. Functions that use
a shared global now compile, and compiled code at baseline quality no longer
computes wrong values. Compiled code cached by an earlier version is compiled
again.

### Changes

- **New: compiled code built ahead of time.** `wasm:precompile/2` compiles a
  module's functions into a unit file you ship with your release, and
  `wasm:preload/1`, called at boot, loads it before the module's first call.
  A node that has never run the guest then runs compiled code from its first
  request instead of after thousands of interpreted ones, and a guest whose
  calls never return, which the tier never compiled, runs compiled at all.
  `wasm_jit:compiled_functions/1` and `executed/1` say which functions to
  build, and `scripts/wasm-units.escript` builds units at compile time for the
  modules your application lists under `wasm_modules`, for
  `wasm:preload_app/1` to load. A file that does not fit the running node is
  skipped, and the module compiles in the background as before. A unit file is
  built for one version of this runtime, OTP release and machine: build it
  again when you upgrade.
- **Compiled: functions that use a shared global.** A function that read or
  wrote a mutable global another module can see, because it is imported or
  exported, never compiled and stayed interpreted. It compiles now. A Linux
  kernel compiled to WebAssembly exports its stack pointer, which kept two
  thirds of its code out of the compiled tier; all of it can compile now.
  Compiled code from an earlier version is not reused and is compiled again.
- **Fixed: compiled code at `compile_quality => baseline` could compute wrong
  values.** A function that loaded a value from memory and then used it in an
  `if` that ended the function could see the value replaced by another, so a
  call through a loaded pointer could reach the wrong function or trap. A
  worker started with `compiled => true` compiles at this quality. Compiled
  code cached by an earlier version is compiled again. Memory accesses at
  this quality cost about 1 to 2 ns more; the default `full` is unchanged.
- **Fixed: `wasm_jit:counts/0` could show compiled code running before it
  showed it compiled.** The compiler counted a unit's functions after making
  it available, so a caller of `wasm_jit:await/2` on a busy node could run the
  compiled code and still read `compiled => 0`.

## 0.13.1

Faster, with no new function and no change in behaviour. Processes that call
one instance share what it prepares, a call into another instance stores its
state only when the call changed it, and 64-bit arithmetic on small values no
longer does large-number arithmetic.

### Changes

- **Faster: a call into another instance that only reads it.** When one
  instance called a function of another through a table, the other
  instance's state was stored again after every call, even when the call
  changed nothing, and every other process using that instance then had to
  reload it. It is stored only when the call changed it now, which makes
  such a call about a quarter cheaper.
- **Faster: processes that call one instance share what it prepares.** In a
  module with more than 256 functions, each function is prepared the first
  time a process calls it, and every process kept its own copy. When several
  processes called one instance, as a kernel's tasks or a component's threads
  do, each prepared everything again and carried a copy that its garbage
  collections kept copying. When the module came from `wasm:load/1`, they now
  prepare each function once between them and share it: a Linux kernel
  compiled to WebAssembly, whose tasks are such processes, boots to its shell
  in about half the time, or a fifth faster when its tasks already start with
  a large heap. The shared code stays until the module leaves the cache, and
  it comes on top of `max_resident_module_bytes`, which counts each module as
  it is stored.
- **Faster: 64-bit integer arithmetic on small values.** Bringing a 64-bit
  result back into range always did large-number arithmetic, however small
  the value, so the interpreter's 64-bit operations cost about twice their
  32-bit ones. A value already in range is now kept as it is: a 64-bit
  addition costs what a 32-bit one does. In compiled code, a 64-bit multiply
  or left shift of a value loaded from memory, or of anything else whose size
  is not known in advance, is about five and three times faster.

## 0.13.0

Adds an encoder: a module written as text or built in Erlang can be written
out as `.wasm` bytes, and text loads with the same handle as its binary. One
fix: a module that leaves out a data count section it needs is refused.

### Changes

- **New: encode a module to the binary format.** `wasm:encode/1` writes a
  module as `.wasm` bytes. It takes text as `{wat, Source}`, a module you
  compiled or built in Erlang, or a handle from `wasm:load/1`, so you can
  turn text into a `.wasm` file without a toolchain, or hand a module you
  changed to another engine. The same module always gives the same bytes. A
  later release that changed those bytes would change the SHA-256 of every
  module encoded with it, and so break anything that names modules by their
  digest; it will be announced as a breaking change.
- **New: load the text format.** `wasm:load/1` and `wasm:load/2` take
  `{wat, Source}`, and `wasm:load_file/1` reads a `.wat` file as text; both
  encode it before loading. A module loaded from text and the same module
  loaded from its `.wasm` share one cache entry and one handle. Until now
  text could only be compiled, and each compile gave it a new identity that
  nothing shared.
- **Fixed: a module could leave out its data count section in two cases.**
  The binary format requires the data count section whenever code names a
  data segment, and a module is malformed without it. The check looked
  inside every kind of block but `try_table`, and did not count the garbage
  collection instructions `array.new_data` and `array.init_data`, so a module
  that named a data segment only in those ways was read. It is refused now,
  as it is elsewhere.

## 0.12.0

Adds actors: a component run as a supervised OTP process that keeps its state
and handles typed messages one at a time. One fix: a component that uses types
from a WIT interface can now be prepared before it is instantiated.

### Changes

- **New: actors.** `wasm_actor` runs a component as an OTP process that
  handles typed messages one at a time and keeps its state between them. You
  start one with `wasm_actor:start_link/2` under your own supervisor, giving
  it the message type and where the guest's posts go, and send to it with
  `wasm_actor:send/2`. A successful send means the message is in the actor's
  queue: one sender's messages are handled in the order sent, and the queue
  is bounded, so a send answers `{error, full}` when it is at its capacity and
  `{error, closed}` when no actor is there. A handler can post to any actor,
  itself included, without waiting for it. A trap stops the actor with
  `{handle_failed, Error}` and frees its instance, and a supervisor restarts
  it with fresh state. Actors need the `wasm` application running. Nothing
  that existed before changes. See [Actors](docs/actors.md).
- **Fixed: a component that uses types from a WIT interface could not be
  prepared.** A world that brings in an interface's types with `use`, as
  most do, is built with type imports the host has nothing to supply for.
  `wasm_component:prepare/1` refused them as an unsupported import, though
  instantiating the same bytes directly worked. You can now prepare such a
  component once and instantiate it many times, which is what a supervisor
  restarting an actor does.

## 0.11.2

A performance release: compiling a binary module, compiled memory access,
`list<u32>` across a component, overlapping or misaligned `memory.copy` and
WAT type declarations are faster. One fix: a misaligned list from a component
is refused whichever way it is passed.

### Changes

- **Faster: rebuilding the project when the C code has not changed.** For
  contributors: `rebar3 compile` no longer starts an extra Erlang VM and the C
  compiler for the optional file NIF when nothing it depends on has changed.
- **Faster: `memory.copy` that overlaps or is not aligned.** A copy whose
  destination overlaps its source from above, or whose two addresses are
  aligned differently, went one byte at a time. It now moves whole words or
  blocks, and a 64 KiB copy of either kind took a twenty-fifth to a fiftieth
  of the time in the benchmark. Other copies are unchanged.
- **Faster: passing a list of 32-bit integers to and from a component.** A
  `list<u32>` now crosses the guest's memory in large blocks instead of one
  element at a time. In the benchmark, a round trip of 4,096 values took about
  a twelfth of the time and one of 16 values about half. Other list types are
  unchanged.
- **Faster: parsing a text module with many type declarations.** Parsing
  slowed down with the square of the number of `(type ...)` declarations, so a
  module of thousands of them took far longer than its size suggests. It now
  grows in proportion, and ordinary modules parse as fast as before.
- **Fixed: a misaligned list from a component was accepted.** A list a
  component passed as a pointer and a length was read even when the pointer
  was not aligned to its elements, though the same list reached through memory
  was refused. Both are refused now, with an `unaligned` trap, as the
  Canonical ABI requires.
- **Faster: compiled code that reads and writes linear memory.** On a memory
  that was not restored from a snapshot, a warm compiled QuickJS run took
  about 20% less time and allocated 27% fewer heap words in the benchmark.
  Restored memories and compile times are unchanged. Compiled code cached by
  an earlier version is compiled again once.
- **Faster: compiling a binary module.** In the public-path benchmark,
  `wasm:compile/1` took about 12% less time on QuickJS and 18% less on
  CPython. Decoding allocated 40 to 47% fewer heap words. The largest heap
  observed at garbage collection completion was unchanged on both guests.

## 0.11.1

Documentation only: a page that runs a model through `wasi:nn`.

### Changes

- **New example: "Run a model from a component".** The page loads a small
  backend, grants a model to a component, shows the answer, and shows what
  happens when the model is not granted. Every step on it is run by the
  test suite. The backend, `examples/nn_upper.erl` in the repository, is
  there to copy when you connect your own engine.

## 0.11.0

A component can ask the host to run a machine-learning model, through
`wasi:nn` and a backend you supply. WASI 0.3 components built with
wasi-libc's cooperative threads run.

### Changes

- **New: `wasi:nn`.** A component can ask the host to run a machine-learning
  model. Pass an `nn` option naming a backend module and the models the guest
  may load; without it nothing changes. The runtime ships no inference
  engine: a backend is a module of yours that implements the `wasi_nn`
  behaviour, for a language model or for a tensor model such as ONNX. A
  guest loads the models you name; it brings a model of its own only in a
  format you list in `encodings`. The host holds at most 16 MiB of tensors
  for one process unless `max_tensor_bytes` says otherwise. The interface is
  a release candidate upstream, so this part of the API may change with it.
  See the wasi-nn guide.
- **Fixed: a WASI 0.3 component built with wasi-libc's cooperative threads
  did not run.** Such a program starts every thread through the Component
  Model's thread built-ins and keeps each thread's stack pointer in a context
  slot. Its `run` could not be called, its blocking calls into the host read
  their arguments from the wrong place, its threads shared one stack pointer,
  and a thread that waited stopped every other thread. These now work as the
  Component Model specifies. A host call made from such a thread also no
  longer copies the whole instance to the process that owns it.

## 0.10.2

Every lift of a component is type-checked now, and a destructor declared in a
later type section runs. `wasm:validate/1` takes a module loaded with
`wasm:load/1`. Preparing a component and parsing a large text module are
faster.

### Changes

- **Fixed: parsing a large text module was slow.** Parsing a `.wat` module took
  time that grew with the square of its size: 10,000 small functions took more
  than a second, and a long data string written in escapes slowed down the
  same way. It grows linearly now, and those 10,000 functions parse in about
  65 ms. Ordinary modules parse as fast as before.
- **Fixed: three cases of the adapter conformance kit failed now and then.**
  The cases that restart the reaper did so as soon as a request was reserved,
  before it had handed its cleanup state over, so on a busy machine the
  hand-over found no reaper and the request ended early. They now wait for the
  request to have started. An adapter's own suite running the kit could fail
  the same way.
- **Preparing a component is faster.** `wasm_component:prepare/1` read the
  component's wiring six or seven times, once for each thing it derives from
  it; it reads it once now. Preparing takes about half the time it did for a
  WASI command, and a third less for a small component. Instantiating a
  prepared component is unchanged.
- **Fixed: most of a component's lifts were not type-checked.** A lift is a
  component function implemented by a core function, and its declared type
  must match that core function's. The check read only the first of a
  component's type sections and missed every type after an earlier section,
  so in the components this project tests 103 of 112 lifts went unchecked,
  and a component lifting a core function with the wrong type was accepted.
  Every lift is checked now, and preparing a component costs no more than
  before; for one with a large core it is many times faster, because the core
  is no longer decoded in full to read its exports' types.
- **Fixed: a resource destructor declared in a later type section never ran.**
  Dropping a handle of such a resource left its cleanup undone. Destructors are
  found wherever the component declares them now.
- **Fixed: `wasm:validate/1` refused a module loaded with `wasm:load/1`.** It
  answered `malformed` for the handle `load/1` returns. It validates the module
  the handle names now, and answers `module_not_loaded` for a handle the node no
  longer holds.
- **A test of the WAT reader had never run.** It is part of every run now, and
  the test suites fail when one of their cases is left out of every list.

## 0.10.1

A security fix for WASI 0.2 and 0.3 file paths, and the test suites a
contributor fetches are now always the pinned ones.

### Security

- **Fixed: a WASI 0.2 or 0.3 path with a NUL byte acted on a shorter name.**
  Only opening a file refused a path containing a NUL byte. Creating a
  directory, removing, renaming or linking a file, making a symbolic link,
  reading or changing a file's details all acted on the part of the name
  before the NUL, so a guest asking for `made` followed by a NUL and more
  created `made`. It stayed inside the directories the guest was granted.
  Such a path is now refused as invalid in every WASI version, and the
  native file backend refuses one as well. WASI preview 1 was not affected.

### Changes

- **The upstream test suites are always the pinned ones.** The scripts that
  fetch the specification suites and wasmtime's test programs used an
  existing checkout without looking at its commit, so a local conformance
  run could test a different suite than the one this project declares, and
  changing a pin did nothing to a checkout you already had. Now a checkout
  at another commit is moved to the pin, and the script stops if you
  changed files in it.

## 0.10.0

WASI 0.3 commands and HTTP handlers run, beside WASI 0.2 in the same
component. The async Component Model ABI is complete, components can run
cooperative threads, and a component instance can be snapshotted and
restored once per request. The HTTP listener serves HTTP/2 and bounds every
request. A pool of script workers shares one image, and compiled calls and
32-bit arithmetic are much faster. Some defaults are stricter: read
[Upgrading](docs/upgrading.md) before you move to this release.

### Security

- **Fixed: the file NIF used a name after the buffer holding it was gone.**
  When a WASI program asked about a file through a symbolic link and asked to
  follow it, the native file backend resolved the link into a buffer that no
  longer existed when the file was then looked up. Depending on the machine,
  the lookup used the right name, a wrong one, or failed. It stayed inside the
  directory the program was granted, but which file it touched there was not
  certain. Only the native backend was affected, not the pure Erlang one.
- **Fixed: a NIF build running beside another could leave it unloadable.**
  The build wrote the library in place, so two builds at once could leave a
  file the runtime could not load, and it would silently fall back to the
  pure Erlang file backend. The library is now built aside and moved into
  place in one step.

### Changes

- **The documentation has one front door.** Start here tells you which module
  and which page fit what you have, and which modules are supported API; the
  internal ones are grouped apart on the documentation site. New pages map
  every module to its tests, list every setting with its default, explain
  the design principles, and say what to change when you upgrade, one
  release at a time. Measurement history moved out of the guides into the
  project's record.
- **The refusal of a shared-everything thread built-in names it.** A
  component that uses `thread.spawn-ref`, `thread.spawn-indirect` or
  `thread.available-parallelism` is still refused when it is linked, and the
  error now says which one. They stay unsupported until an engine runs them
  and the toolchain writes them as the specification does; the features page
  says why.
- **Component instances can be snapshotted.** A component, or a composed one,
  can be initialised once, captured with `wasm_component:snapshot/2` and
  restored for each request with `wasm_component:restore/3`, instead of being
  instantiated again every time. A worker does this for a component adapter
  that asks for it. The stdio streams and preopened directories a WASI guest
  took during init come back on each request's own stdin, stdout and
  directories. An import nobody declared, or a host resource that cannot be
  made again, such as an open file or a socket, refuses the capture.
- **Fixed: a failed instantiation left a table behind.** An instantiation
  refused part way, for example by a memory limit, kept the table holding its
  state for as long as the calling process lived.

- **Components can use cooperative threads.** A component can start threads
  of its own and switch between them, suspend, yield and resume them, with or
  without cancellation, as the Component Model specifies. A component that
  uses shared-everything threads is still refused when it links, now with an
  error that names the built-in.
- **Components can forward a stream or a future** into another with
  `stream.forward` and `future.forward`.
- **A stackful component call can be cancelled.** The callee is asked to
  cancel and reports it when it is ready, instead of being stopped. Its yield
  now also lets the caller run.
- **Fixed: a nested component could not import a single function.** A
  composition could only wire whole interfaces into a component.
- **Fixed: some async exports were refused when they linked.** A callback
  export whose function returns nothing, or a stackful export that returns a
  value, failed the type check.
- **Fixed: a trap in a `realloc` or a `post-return` was reported as an
  internal error.** The call now fails with the trap itself.

- **h2 updated to 0.18.0.** A graceful HTTP/2 shutdown now lets the requests
  already accepted finish before the connection closes, instead of cutting
  their responses off.
- **The locked dependencies are checked for known vulnerabilities.** On every
  pull request and every week, each package in `rebar.lock` is looked up at its
  locked version in the OSV database and on hex.pm. A published advisory or a
  retired release fails the check. Run it yourself with
  `scripts/audit-deps.sh`.
- **The file NIF runs under ThreadSanitizer.** CI builds OTP with
  ThreadSanitizer and runs the file suites on it, weekly and whenever the NIF
  changes.
- **The feature page says what the conformance figure covers:** the
  WebAssembly 3.0 core test suite, not every proposal.
- **Fixed: a UDP socket could not be reconnected on Linux.** A WASI program
  that connected a UDP socket to one address, then to another that the first
  source address cannot reach (from loopback to a public address), got
  `invalid-argument` on Linux. macOS picks a new source, Linux keeps the first.
  The old association is now dissolved and the connect tried again, as
  wasmtime does, and disconnecting a socket now also tells the system.
- **wasmtime's own WASI 0.2 and 0.3 test programs now run in CI.** They are
  built from wasmtime at a pinned tag and cached, and the job fails rather
  than skips when they are missing.
- **Fixed: a component's interface functions are called as it declares them.**
  A function an exported interface holds (`wasi:http/incoming-handler#handle`)
  was found by a core function of that very name, and called without what its
  component declared for it. Its cleanup function never ran, so a function
  returning a string or a list leaked guest memory on every call. A function
  declared as UTF-16 or Latin-1 had its strings read as UTF-8, and one whose
  core function had another name was not found. All of that now comes from the
  component's declaration, as it already did for functions exported on their
  own.
- **Fixed: an async export is called as the component declares it.** The
  runtime found an async export's core function and its callback by the names
  toolchains give them, not by what the component's lift declares. A
  component that named them otherwise could not be called, and one whose
  callback had another name ran down the wrong path.
- **A stackful async component can wait for its caller.** A component whose
  async export has no callback runs its whole call on one stack. Called from
  another component, it waited on the caller's stack, so it could never see
  what the caller did next and the call failed with `async_deadlock`. It now
  gets a process of its own for that call. A second call into it while it
  waits starts once the first returns, instead of running on the same
  memory.
- **A composed component's async call can wait.** When a component called
  another component's async export and that one waited for something before
  returning, the caller was held inside the call. If it waited for something
  the caller did next, the call failed with `async_deadlock`. The call now
  goes on in the background, as the Component Model specifies, and the caller
  is told when it returns.
- **Composed components can call each other's async exports.** A component
  composed with another could only call its synchronous functions, so a WASI
  0.3 HTTP middleware composed with the handler it forwards to did not
  instantiate. Async calls between composed components now work, with the
  streams and futures they pass shared between them. As the Component Model
  requires, a component that reads and writes the same stream or future of
  non-numeric elements now traps.
- **Fixed: stream and future types were read the wrong way round** in a
  component's type section, and an async function type or a type an
  interface takes from the enclosing component was not read at all.
- **The HTTP listener streams WASI 0.3 responses.** It read a 0.3 handler's
  whole response body before sending anything, so the client waited for the
  end and the host held the whole body, up to `http_max_body_bytes`. The
  status and headers now go out as soon as the handler returns them, and the
  body as the guest writes it. A client that reads slowly makes the guest
  wait. Without a `content-length` from the guest, an HTTP/1.1 client now
  gets the body chunked where it got a `content-length`.
- **The HTTP listener serves HTTP/2 requests.** With `transport => h2`, every
  request waited for a body that never arrived and was answered 408 once
  `request_timeout` passed. HTTP/2 requests are now served, and the guest no
  longer sees the HTTP/2 pseudo-headers (`:path`, `:scheme` and the like)
  among the request's headers.
- **WASI 0.3 handlers get and send trailers.** Header fields sent after the
  body were dropped both ways. A request's `trailers` now reach the handler,
  and a handler that sets response trailers gets them to the client, through
  the listener over HTTP/1.1 and HTTP/2. `wasi_preview3:run_serve/3,4`
  answer `{ok, Status, Headers, Body, Trailers}` for such a response; one
  without trailers still answers the 4-tuple.
- **Now uses h1 0.11.0 and h2 0.17.0.** With h1 0.10.0, a response ending with
  trailers kept the connection open when the client had asked to close it,
  and left one entry behind per request on a kept-alive connection.
- **You can refuse file access without the native file backend.** When the
  optional file NIF does not build or load, WASI file access falls back to
  pure Erlang, which checks a path and opens it in two steps, so a symlink
  swapped in between can lead outside the grant. Nothing told you, and nothing
  let you refuse it. With the new `require_native_fs` setting on, the
  fallback grants no directory at all, and the refusal is logged once.
- **Report a vulnerability privately.** The security guide used to say to open
  an issue, which is public. `SECURITY.md` now says how to report one through
  the repository's Security tab, privately, and what counts as one.
- **The module cache now has a memory budget.** It limited how many modules
  it held, 256, but not how much memory they took, and 256 large modules can
  take more than a node has. Once the modules it holds reach
  `max_resident_module_bytes`, 2 GiB unless you set it, a new load is refused
  with `module_cache_full` until some are unloaded.
- **A module's size is now limited.** Nothing bounded the size of a module
  given to `wasm:compile/1` or `wasm:load/1`: it was read, hashed and decoded
  in full whatever its size. A module larger than `max_module_bytes`, 64 MiB
  unless you set it, is now refused with `module_too_large` before any of
  that.
- **The HTTP listener now listens on this machine only, unless you say
  otherwise.** `wasi_http_listener:start/1` listened on every network
  interface while `address/1` reported `127.0.0.1`, so a listener started for
  local use was reachable from the network. It now listens on `127.0.0.1` by
  default and reports the address it really uses. To accept connections from
  other machines, pass `ip => {0, 0, 0, 0}`.
- **A guest can no longer make the host hold an HTTP body of any size.** A
  body a WASI component wrote without declaring `content-length` was kept in
  host memory with no limit, outside the component's own memory limits. Every
  HTTP body the host holds is now limited by `http_max_body_bytes`, 8 MiB
  unless you set it: a request a guest sends, a response a 0.2 handler
  writes, and a 0.3 handler's response.
- **A WASI program waiting on several timers now wakes for the first one
  only.** `poll_oneoff` reported every timer as fired once the shortest was
  due, so a program using a long timer as a timeout timed out at once. It now
  reports only the timers whose time has come, never wakes before a timer is
  due (a delay used to be rounded down to whole milliseconds), and waits the
  full time for a timer longer than a minute, where it used to stop after one
  minute.
- **Ending an async task no longer leaves messages in your mailbox.** When a
  task ended, the processes feeding its streams were stopped without waiting,
  and a message one of them was still sending could arrive afterwards and stay
  in the calling process's mailbox for good. A long-lived process calling
  async exports collected hundreds. The task now waits for them to stop first.
- **A module whose start function never returns no longer keeps a worker
  spinning.** `wasm_instance_worker` ran the start function with no deadline,
  so a module that looped there kept the worker busy for good, even after
  every caller had given up. The start now has a deadline: `timeout` in the
  worker's `limits`, or `worker_timeout`, five seconds unless you set it.
- **An instance made before the application stopped now says so.** After
  `application:stop(wasm)` and a new start, a call through such an instance's
  wasm tables or shared globals crashed with a bare `badarg`, because they
  went with the application. It now traps with `runtime_stopped`. The
  instance already could not grow, since its memory is no longer counted. If
  you stop and start `wasm`, make your instances again after the start.
- **A thread killed while waiting no longer leaves its entry behind after an
  engine restart.** A thread parked in `memory.atomic.wait` when the engine
  restarted, and killed afterwards, left its entry in the waiter table for
  good.
- **WASI 0.3 commands run.** `wasi_preview3:run_command/3` runs a component
  built for WASI 0.3 that uses `wasi:cli`, `wasi:clocks` and `wasi:random`:
  stdio through streams, async sleeps, the environment and exit codes. It runs
  0.2 commands too, and serves `wasi:filesystem`, `wasi:sockets` and `wasi:http`
  at 0.3 over the same mounts, network grant and HTTP transport.
  `wasi_preview3:run_serve/3` and the HTTP listener serve a 0.3 `wasi:http`
  handler as well as a 0.2 one. Middleware, a handler that imports another, is
  not supported yet.
  `resource_limit` now also bounds how many async calls a guest has waiting
  at once. A TCP connection stays open while its send or receive stream does,
  even after the guest drops the socket itself, as Rust guests do.
- **Prepare a component once for many instances.** `wasm_component:prepare/1`
  decodes, checks and parses a component once; pass what it returns wherever
  you pass the bytes. The HTTP listener does this when it starts, so a
  request no longer decodes the component again.
- **An async task can keep running after it returns its result.** Call it with
  `wasm_component:start_async/4`, which returns as soon as the task has a
  result. Read a returned stream with `wasm_async:host_read/3` while the guest
  writes it, and run what is left with `wasm_component:pump/2`. Several tasks
  can run in one instance. A host import can now give the guest a stream or a
  future of its own. `call_async/4` is unchanged.
- **A WASI 0.3 import no longer binds a WASI 0.2 function.** Versions were
  removed when matching imports to host functions, so `wasi:cli/stdout@0.3.0`
  reached the 0.2 `stdout`, whose functions differ. A 0.3 import now looks for a
  host key ending in `@0.3` and nothing else, so 0.2 and 0.3 hosts can serve one
  component side by side. 0.2 keys are unchanged.
- **Async host imports work on every component.** One with a single core module
  used to refuse an `{async_import, ...}` host function at instantiation.
- **The HTTP listener no longer fails after about 12 requests a second.** Each
  request loaded the component's core modules again, because nothing kept
  them loaded between requests, and those loads counted against the module
  cache's limit of 50 a second: past it, every request was answered 500. The
  listener now loads them once when it starts. `wasm_component:hold/1` does the
  same for your own server.
- **HTTP requests from a guest now have a real deadline and a size limit.**
  The 30-second deadline restarted with every chunk of the response, so a
  server trickling bytes could keep a request open for ever; it now counts
  from the start of the request. `between-bytes-timeout` is applied, HTTP/2
  requests apply the connect and first-byte timeouts too, and a response
  body over 8 MiB fails with `HTTP-response-body-size`. Set the limit with
  `max_body_bytes`, or `http_max_body_bytes` on the runners.
- **The HTTP listener bounds every request.** A request body is read to its
  end within `request_timeout` (60 s by default), chunked or not: a chunked
  body used to reach the guest empty, and a stalled one reached it truncated.
  A body that does not arrive in time is answered 408, one over
  `max_body_bytes` (8 MiB) is answered 413, and a guest still running at the
  deadline is stopped and answered 504.
- **Execution limits reach the guest.** `fuel`, `max_depth`,
  `max_memory_pages`, `max_heap_words` and `max_host_calls` passed to
  `wasi_preview2:run_serve/3` or `run_command/3`, or in a listener's
  `serve_opts`, were ignored. They now apply, as `resource_limit` does.
- **Nothing the runtime starts outlives the process responsible for it.**
  Several helpers ran work in a child whose time limit lived in the process
  that started it, so killing that process left the work running with nothing
  to stop it: an async stream producer, a cleanup callback, an image capture
  whose `init()` never returned, and an artifact load. Each now dies with its
  owner. `wasm_instance_worker:call/4` also kills a worker that runs past its
  timeout even when the caller has died.
- **Killed processes no longer leave memory behind.** A process killed while
  loading a module could leave the module cached with nobody holding it,
  counted against `max_resident_modules` for the life of the node; one killed
  while waiting in `memory.atomic.wait` left its entry in the waiter table.
  Both are now removed.
- **The async component ABI is complete.** Streams and futures carry any
  element type, not only bytes; reads and writes can be cancelled; subtasks
  can be cancelled and dropped; error contexts keep their message; backpressure
  and `thread.yield` work; and an async export without a callback (the stackful
  form) runs instead of being refused. A guest that breaks the rules now traps
  where it used to get a quiet wrong answer: a second read of a future,
  cancelling a copy that is not pending, dropping a running subtask or an
  unwritten future. A stream between two ends of a component holds at most
  1024 elements, where it used to grow without limit. A wait no longer gives
  up after five seconds, and a wait nothing can end traps at once. While an
  instance holds backpressure, `call_async` returns
  `{error, async_backpressure}`.
- **An async task no longer takes your process's monitor messages.** Ending
  an async component call removed every `'DOWN'` message from the calling
  process's mailbox, including those of monitors the caller had set up
  itself.
- **Compiled calls and 32-bit arithmetic are much faster.** A call between
  compiled functions is now a plain local call, and 32-bit integer
  arithmetic compiles the way you would write it in Erlang. Recursive
  `fib(30)` runs 4.7 times faster and is level with Wasmtime; an arithmetic
  loop runs at the speed of plain Erlang. QuickJS and CPython guests are as
  fast as before or a little faster, and the compiled code is 6% smaller.
  Compiled code saved by an earlier release is compiled again once.
- **Compiled f64 arithmetic and calls through a table are faster.** f64
  addition, subtraction, multiplication, division and comparisons on ordinary
  numbers run inline: a floating-point loop is twice as fast. A call through
  a table to a function compiled alongside the caller is now a local call,
  and through a table that cannot change it needs no lookup at all:
  recursive `fib(30)` through a table went from 211 ms to 7.8 ms. 32-bit
  loads and block results also avoid needless conversions, and a QuickJS run
  is about 12% faster.
- **In compiled code, `max_depth` counts only calls that can recurse.** A
  chain of calls that cannot recurse is not counted, so compiled code can go
  deeper than `max_depth` by at most the number of functions compiled
  together. A runaway recursion still traps. A depth trap raised by compiled
  code no longer reports the depth.

- **An array of `v128` can be built from a data segment.** `array.new_data`
  and `array.init_data` on an array whose elements are vectors failed; they
  now read sixteen bytes per element, as the GC specification's latest tests
  require.
- **A pool of workers shares one image.** Workers started with the same
  adapter and the same options now hold one image instead of a copy each:
  one capture on a missing image, even when they start together, and one
  charge to `max_snapshot_bytes`. You set nothing for it. "Run a pool from one
  image" in `docs/scripting.md` shows a supervised pool.
- **A table of functions travels as one binary.** An image's table holding
  only `null` and the module's own functions is packed at capture and at load,
  so handing an image to a request's runner copies a reference instead of the
  table. The snapshot file format is unchanged.
- **A malformed table in a snapshot file is `snapshot_corrupt`.** That is a
  table that decodes to neither a list nor whole 32-bit words.
- **An idle worker no longer keeps its module file.** `Adapter:artifact/1`
  runs in a short-lived process that hands its module claims to the worker,
  so the file it read (30 MB for CPython) is freed when that process exits.
  An adapter whose artifact holds a process-owned resource, such as an ETS
  table, must return values instead. `wasm_module_cache:claims/1` lists what
  a process holds.

- **A `wasi:http` request to a host name is checked against the addresses the
  name resolves to.** Before, a name was checked as if it were `127.0.0.1` and
  then connected to by name, so a grant for a loopback port admitted any host
  on that port. A name now also needs `resolve => allow` in the grant, as
  socket name lookups already did. Literal addresses are unchanged.

## 0.9.2

Compiled code is smaller, compiles faster and runs faster. Nothing to set; the
code cache is rebuilt once.

- **Compiled code is less than half the size and compiles four times faster.**
  A memory access in generated code now keeps one compare inline and calls a
  shared function for the rest, where 0.9.0 and 0.9.1 repeated the whole page
  lookup at every access. A cold compile of the hot set takes about a quarter
  of the time: CPython 104 s against 415 s, QuickJS 69 s against 271 s, Lua
  23 s against 102 s. Peak memory during the compile is 28 to 51% of what it
  was.
- **Compiled requests are faster.** A compiled script request's p50 is 12 to
  33% lower: CPython 10.5 ms against 15.3 ms, QuickJS 4.8 ms against 6.6 ms,
  Lua 2.7 ms against 3.0 ms, CPython with an `entry` 2.1 ms against 2.7 ms.
  Interpreted requests, restore time and how many instances fit in a page
  budget are unchanged.
- **Generated code is ABI 15.** A code cache written by an earlier release is
  ignored and rebuilt on the first compile. Nothing to set.

## 0.9.1

Component resource handles the host holds are checked, and components run
without the `wasm` application. One breaking change: a host-held handle is now
an index, not the guest's representation.

- **Breaking: a resource handle the host holds is a small index.**
  `wasm_component:call/4` hands back an `own` as an index into the instance's
  handle table, starting at 1, instead of the guest's representation, and checks
  every handle it is given against the export's signature. A handle that was
  dropped, dropped twice, never handed out, or is of another resource type
  answers a `resource_not_live` or `resource_wrong_type` trap, and the guest is
  not called. `drop_resource/3` answers the destructor's result or that trap
  instead of always `ok`. Drop any code that treats a handle as the guest's
  representation.
- **Components run without the `wasm` application.**
  `wasm_component:instantiate/2,3` compiles inline when the module cache is not
  running, instead of answering `cache_unavailable`. With the application
  started nothing changes.

## 0.9.0

A restore shares its snapshot's image instead of copying it, script requests
are faster by default, a worker can run compiled with one option, a loaded
module no longer keeps its whole input file in memory, and the CPython reactor
ships stripped with its standard library precompiled. Workers built on
`py_reactor.wasm` need the new build. Drop `recycle` from `wasm:restore/3` calls
and `recycle_idle` from worker options; both are now ignored.

- **Restored memory shares its image.** A restore no longer copies the
  image: the memory reads the image's pages in place and copies a 4 KiB page
  on its first write. A restore costs a page table and a request the pages it
  writes: a CPython restore is 0.79 ms instead of 12.0, and a node holds 124
  CPython instances under `page_limit` 4096 instead of 6. Loading a snapshot
  file costs what it did.
- **Restore recycling is removed.** `wasm:restore/3` no longer takes `recycle`,
  and the worker option `recycle_idle` is gone. Nothing replaces them: every
  restore now shares the image.
- **Compiled code reaches restored memory through a translation cache.** A
  compiled request's guest time is 12% to 49% higher than with a copied image;
  whether the whole request is faster depends on how much of it the restore
  was (a CPython request with an `entry`: 5.4 ms to 3.0 ms; a compiled QuickJS
  script request: 6.5 ms to 7.7 ms). Generated code is ABI 14, so the compiled
  tier's disk cache is rebuilt once.
- **The node page budget counts allocated pages.** A restored memory charges
  its page table and the pages it writes; any memory charges its growth in
  whole chunks, so a three-page memory counts four. `max_memory_pages` still
  bounds the size a guest sees.
- **A write can now be refused for want of budget**, with `exhaustion` /
  `memory_limit`, leaving every byte as it was. A restore that cannot be
  afforded is refused the same way; it used to surface as `malformed` /
  `internal`.
- **The snapshot budget charges whole pages**: 64 KiB for each page that holds
  data and 8 bytes per page of address space, held while the image or any
  memory restored from it remains.
- **A snapshot file is checked against its module before it is built.** One
  with runs out of order or overlapping, or memories outside the module's
  limits, is refused by name; one over the budget, or mapping more than 2^20
  pages in one memory, is refused as `exhaustion` / `snapshot_budget`.
- **Default heap floors.** A new optional adapter callback, `defaults/1`, is
  given the worker's resolved limits and answers `runner_min_heap_words` and
  `capture_min_heap_words` when the caller did not set them. `wasm_lua` and
  `wasm_javascript` default the runner floor to 200,000 words; `wasm_python`
  to 1,500,000 on the compiled tier (`compile => true`, `fuel => infinity`)
  and 1,000,000 otherwise. Pass the option to change it, or `0` to turn it
  off. A floor is held only while a request executes; `docs/tuning.md` has
  what it costs a pool and how `+MMmcs` affects RSS. No adapter sets a
  capture floor.
- **Lowered code is shared per module.** A module loaded through the module
  cache publishes its validation context, function table and the function
  bodies requests reach, once per node, so a request in a fresh runner no
  longer lowers them again. Nothing to set.
- **New worker option `compiled`.** `compiled => true` sets `fuel =>
  infinity`, `compile => true`, `compile_after => 1` and `compile_quality =>
  baseline` under your own `limits`. With a finite `fuel` the start fails with
  `{bad_option, compiled, #{fuel => N}}`; that combination used to interpret
  without a word. Metered stays the default.
- **`wasm:restore/3` expands `profile`** as `wasm:instantiate/3` does. A
  restored instance under `profile => script` used to keep the default compile
  threshold of 32.
- **A decoded module owns its bytes.** Data segments, names and the custom
  sections it keeps are copied out of the input, and `.debug_*` sections are
  dropped, so the input binary is freed when the caller lets go of it. A
  module used to pin the whole file: 31 MB for the CPython reactor.
- **Fixed:** the per-process function cache ignored `fuse`, so an unfused
  instance could hand its bodies to a fused one in the same process.
- `bench/paths/` gains `gap.erl`, `guestprof.erl`, `lowbench.erl` and
  `retainbench.erl`; reqbench's QuickJS and Lua arms now run at infinite fuel,
  and so reach the compiled tier.
- **`scripts/build-python-reactor.sh` strips the DWARF** with
  `wasm-opt --strip-debug`: 7.4 MB instead of 30.9, at the same request
  speed. The build now needs binaryen's `wasm-opt`, or `WASM_OPT` set to it.
- **The standard library ships precompiled**, as unchecked hash-based `.pyc`
  files compiled by the build's own host interpreter. A module a request
  imports that is not in the image loads instead of compiling from source.
  Editing a `.py` under the library has no effect until you rebuild it.
- **The reactor freezes its image out of the cyclic collector.** `init()`, and
  an entry's capture, end with `gc.collect()` and `gc.freeze()`, so a request
  no longer pays for a collection over objects every request shares. Objects
  from the image are never collected and `gc.get_objects()` does not list
  them. See `docs/python.md`.

## 0.8.2

Component resource handling is completed: ownership moves correctly across a
composed call, destructors run, and misuse is caught.

- **Resource ownership moves across a composed call.** When one component hands a
  resource to another, the handle moves with it: a lent resource is reachable in
  the callee only for that call, an owned one passes over, and a returned one
  passes back. A resource is live in one component at a time, so using one that
  was handed away traps.
- **Destructors run on drop.** Dropping the handle that owns a resource runs the
  resource's destructor, exactly once.
- **Wrong-type handles trap.** Reading a handle as a resource type other than its
  own traps instead of returning a representation.
- **A Component Model resource guide and example.** `docs/components.md` spells
  out the resource rules, with a runnable walk-through in
  `docs/examples/use-a-component-resource.md`.

## 0.8.1

A component's own resource handles are tracked per instance, so misusing one is
caught instead of silently ignored.

- **Resource handle liveness.** A component that hands out a resource (a handle
  to something it owns, like a counter or an open file) now has each instance
  track its live handles. Dropping one twice, or using one after dropping it,
  fails cleanly rather than passing silently. Handles that belong to the host (a
  WASI stream or socket) and resources passed between composed components are
  unaffected.
- **A Component Model guide.** `docs/components.md` covers running and composing
  components, and the typed signatures `wasm_component:call/4` takes.

## 0.8.0

The synchronous WebAssembly Component Model and WASI 0.2 (preview 2). A component
binary decodes, instantiates and runs against a preview-2 host, composed
components wire together, and the Canonical ABI marshals values both ways.
`wasm_component` and `wasi_preview2` are the entry points; nothing new to
configure.

- **Run a component.** `wasm_component:instantiate/1,2,3` and
  `wasm_component:call/4` decode a component, instantiate its core modules and
  call an export through the Canonical ABI, lifting and lowering `list`,
  `record`, `tuple`, `variant`, `enum`, `result`, `option`, `flags`, `string`
  and the numeric, `char` and `bool` types. Strings marshal as utf8, utf16 or
  latin1+utf16 per the lift's declared encoding.
- **Composition.** A `wac`-composed component whose nested components import and
  export each other's interfaces instantiates and runs: values cross the
  boundary by copy, each side keeping its own memory.
- **Resources.** `own` and `borrow` handles cross the host boundary, and the
  guest and host resource tables are torn down on destroy.
- **WASI 0.2 host (`wasi_preview2`).** cli, clocks, random, filesystem, sockets
  and http, with the io streams and poll. `wasi_preview2:command/1` runs a
  command component and `run_serve/3` an incoming-handler component.
- **Conformance hardening.** A `canon lift` whose core function has the wrong
  type is rejected at instantiate, and an export resolves to the core its lift
  names rather than the largest by size. A declared realloc and post-return are
  honoured and a trapping post-return fails the call; a by-memory value at an
  unaligned pointer traps; a core-less component instantiates. The wasi-io
  output stream enforces its write permit and stays closed once closed, and a
  blocking read waits for data instead of reporting a false end-of-stream.

## 0.7.0

A script worker recycles its restores whether or not it restores ahead, with
the memory it keeps between requests counted and bounded.

- **Every script worker recycles its restores**, not only one with
  `restore_ahead`. A worker keeps the memory its last request's instance left
  and the next restore rewrites only the chunks that request wrote: a CPython
  pool without `restore_ahead` answers about 1.4x the requests. The kept
  memory counts in the node's page budget.
- **New worker option `recycle_idle`**, milliseconds an idle worker keeps that
  memory (default `30_000`). `0` keeps none.

## 0.6.0

A CPython worker can run code set once at capture instead of compiling a source
on every request, and a worker restoring ahead rewrites only the memory the last
request wrote. Workers built on `py_reactor.wasm` need the new build.

- **New `wasm_python` option `entry`.** Python source the capture runs once;
  it hands `worker.set_entry` a callable, and a request with no `source` calls
  it with the context. Nothing is compiled or imported per request: the
  guest's call went from 40 ms to 2 ms for the same request. A request with a
  `source` still runs it. See `docs/python.md`.
- **The CPython reactor defines its request runner once**, in `init()`, so
  `handle()` no longer compiles it per request.
- **A restore can recycle the last instance's memory.** `wasm:restore/3`
  takes `recycle => true`: the destroyed instance of the same image in the same
  process gives the next restore its memory, and only the 64 KiB chunks it
  wrote are rewritten. A CPython restore goes from 12 ms to 3.9 ms, and a
  `restore_ahead` worker, which recycles on its own, answers about 1.7x the
  requests it did. A memory restored this way marks each chunk it writes,
  about 4 ns a store in generated code; everything else pays a field test.
  Generated code is ABI 5, so the compiled tier's disk cache is rebuilt once.
- **A restore no longer evaluates the element segments** the image
  overwrites.
- **The context reaches the CPython reactor through a `worker.context`
  import.** The reactor imports `worker.context` and `worker.context_size`,
  so an adapter of your own over `py_reactor.wasm` has to bind both; images
  of the previous build are not restored (version `py-reactor-2`).

## 0.5.0

Requests on a pool of script workers no longer wait on one another in
node-wide processes. Nothing in your code changes. One new worker option.

- **New worker option `restore_ahead`.** With a captured image, the worker
  restores the next request's instance while it waits, so a request starts at
  the guest's own work: a CPython request's deliver and restore goes from
  15 ms to 38 us when an instance is waiting. Every request still gets a
  fresh instance. It holds one instance's memory per idle worker, needs
  imports that are all functions, and helps only when workers have idle time
  between requests; see `docs/tuning.md`.
- **File operations on the request path are raw.** Staging, mounts, request
  directories, cleanup and WASI path resolution no longer go through
  `file_server_2`, which a request called about 34 times.
- **The reaper does no file I/O of its own.** Journal records are written by
  writer processes and are no longer synced; a start removes every request
  directory no record names, which covers a record lost to a host crash.
  `DOWN` handling is O(1) and the operator view (`cleanup_stats/0`,
  `cleanup_requests/0`) is refreshed at most every 50 ms.
- **Fewer keeper and code-slot calls per instance**: four keeper calls where
  there were six, and two code-slot calls where there were seven for a module
  compiled as one unit.
- **`wasm_jit:counts/0`'s `entered` and `reentered`** are counted per
  scheduler, without a shared word on the call path.

## 0.4.3

Packaging and clock fixes. Nothing in your code changes, and there is nothing
new to set. If you install from hex.pm and use the command adapters, this is
the first version that works.

- **The hex package now ships `priv/script_v1`.** The `files` list in
  `wasm.app.src` replaces the plugin's default and had left `priv/` out, so
  0.4.1 and 0.4.2 on hex.pm have no `boot.py` or `boot.js` and
  `wasm_python_command` and `wasm_javascript_command` fail at start unless
  erlang_wasm comes from a git checkout. This release carries the files.
- **`scripts/build-python-reactor.sh` can be run again.** A second run found
  `python.wasm` up to date, got make's "is up to date" line instead of the
  link command, and failed in `sh`. The link line now comes from
  `scripts/python-link-line.sh`, which asks make with `-W Programs/python.o`
  and refuses anything that is not the link command.
- **The WASI monotonic clock counts from node start.** It handed the guest
  BEAM's own monotonic time, which is negative, and as a u64 that wrapped to
  about 1.8e19: `time.monotonic()` in the Python reactor raised
  `OverflowError`, and asyncio, `perf_counter` and timeouts went with it. It
  is now nanoseconds since the node started, never negative and never
  decreasing. Nothing to set.
- **A clock id that is not a clock here says so.** `clock_time_get` and
  `clock_res_get` answered `ENOTCAPABLE` to every id but the two clocks,
  which told a guest asking for CPU time that the host had withheld it. The
  CPU time ids now answer `ENOTSUP` and an id outside the four the
  specification defines answers `EINVAL`. A clock that exists and was not
  granted still answers `ENOTCAPABLE`.
- **`poll_oneoff` honours an absolute deadline.** A clock subscription with
  the ABSTIME flag set was dropped from the wait, so the call returned at
  once and `clock_nanosleep(TIMER_ABSTIME)` did not sleep. It now waits
  until that clock reads the deadline.

## 0.4.2

Security and liveness fixes from a guest-reachable audit of 0.4.1. Fix forward,
no separate advisory. Nothing in your code changes; the new settings below all
have safe defaults.

- **WASI path resolution no longer escapes a preopen.** A symlink whose target
  climbed out of the preopen (`link -> .`, then `path_open("link/../secret")`)
  read outside it; `fstatat` and `utimensat` with FOLLOW resolved the last
  component in the kernel; and `fd_readdir` could be walked without a bound. It
  now streams with a persistent handle and an opaque cursor, bounded by
  `readdir_batch_bytes`.
- **A cyclic supertype no longer hangs validation.** `wasm_types:is_subtype/4`
  looped forever on a recursive type because it kept no visited set; a self- or
  forward-referencing supertype is now rejected.
- **A hostile snapshot image is refused, not restored.** Restore reapplies the
  module-eligibility rules capture used, bounds the decode
  (`max_snapshot_inflated_bytes`, `max_snapshot_decode_nodes`), and encodes
  losslessly or refuses.
- **The snapshot byte counter cannot be raced.** A legacy counter is seeded
  behind a version marker and read through a `trusted | legacy | missing`
  accessor, so a restored image cannot start accounting from a forged value.
- **A cancelled or timed-out request no longer stalls five seconds.** The
  guardian stopped re-waiting a runner `DOWN` it had already consumed.
- **A slow or dead cleanup reaper no longer stalls the request deadline.** A
  per-request cleanup steward carries cleanup to the reaper without blocking the
  guardian, a node-wide cleanup manager bounds it and serves the operator view
  even while the reaper is busy, and a request survives a reaper restart with its
  cleanup state intact. New settings, all defaulted:
  `max_cleanup_operations_per_request`, `max_cleanup_jobs`, `cleanup_queue_len`,
  `cleanup_timeout`, `cleanup_job_deadline`, `max_cleanup_actions`.

## 0.4.1

Documentation only; no code change beyond one module doc.

- Every figure in `README.md` and `docs/` now cites a run in
  `test/audit/PERF.md`. Nineteen were stale, mixed two runs, or had no
  measurement at all: the specification gate (65,481 assertions over 256
  suites), the WASI syscall count (45), the tier's per-guest numbers, the cost
  of accepting a request, and the compile and instantiate costs of the
  committed fixtures.
- The CPython guide quotes the current reactor numbers: 88 ms a request, and
  91 to 95 s for a capturing `start_link/2`.

## 0.4.0

**The workers ship with the application.** Running JavaScript, Python or Lua
now needs the dependency and a runtime artifact, and nothing copied from
`examples/`. Nothing breaks: the new modules take names no 0.3 example used,
so code you copied keeps working. [Upgrading from 0.3](docs/upgrading.md)
maps each copied module to its installed one.

- `wasm_script_worker` is the worker kernel; `run/3` takes a source and a
  context. `wasm_worker_adapter` is the behaviour an adapter implements.
- The adapters are `wasm_javascript`, `wasm_javascript_command`,
  `wasm_python`, `wasm_python_command` and `wasm_lua`.
- `wasm_instance_worker` is the 0.3 `examples/wasm_worker.erl`, with the same
  calls.
- The application starts the reaper. Set `scratch_roots` so a restarted node
  cleans up what a crashed one left, and `reaper_options` for the cleanup
  limits. `wasm_script_worker:cleanup_stats/0` and `cleanup_requests/0` show
  what it holds.
- The guides open with what you want to do, and ten example pages run as
  written. Every code block in `README.md`, `docs/` and the module docs is
  checked on every test run, and `getting-started.md` runs as pasted.

## 0.3.0

This release is about running other people's code: safely, and fast enough to
be worth doing.

Three parts, meant to be used together.

- A **worker** runs one untrusted request at a time, in its own process, with
  its own deadline and its own limits.
- **Snapshots** let a language like Python start once, when the worker starts,
  instead of starting again on every request.
- The **compiled tier** now works for a worker like that. It did not before.

Together they take a CPython request from about a minute to 35 ms.

### Run untrusted code, one request at a time

`script_worker` is the worker. It knows about modules, imports, deadlines and
output limits. It knows nothing about WASI, or JSON, or what your guest calls
its entry point. That part is an **adapter**: one module per language.

```erlang
{ok, _} = worker_reaper:start_link(#{scratch => "/var/tmp/w"}),
{ok, W} = script_worker:start_link(my_adapter, #{root => scratch}),
{ok, R} = script_worker:run(W, Request).
```

Three languages come with adapters already. `js_worker` and `python_worker`
take a function written by whoever is sending the request. Lua is
`lua_reactor_adapter`.

Every language needs its own limits, and an adapter will never raise one for
you. Python will not even start until you raise several of them. The Python
guide lists them.

Read next: [workers](docs/worker.md) to run one,
[the adapter contract](docs/worker-contract.md) to write one, and
[JavaScript](docs/javascript.md), [Python](docs/python.md) or
[Lua](docs/lua.md) for a language.

Smaller things: `max_output_bytes` now accepts separate bounds for stdout and
stderr. `t:wasm:extern/0` names the type `extern/2` returns.

### Start an interpreter once, not once per request

Starting CPython takes about a minute and a half. Doing that per request is not
an option, and keeping one interpreter alive across requests leaks one caller's
state into the next.

So capture it once, and give every request a fresh copy:

```erlang
{ok, Image} = wasm:snapshot(Init),
{ok, Fresh} = wasm:restore(Image, FreshImports, #{}).
```

The copy is genuinely fresh. Globals, memory and tables come from the image,
but the imports are the ones you pass in now, so one request cannot reach
another's files or sockets.

The instance you capture has to be created with `snapshotable => true`, and a
restore refuses an image that does not match the module it is handed.
`wasm:save_snapshot/2` and `load_snapshot/2` put an image on disk.
`max_snapshot_bytes` caps what one node keeps in memory.

Read next: [snapshots](docs/snapshots.md).

### Compiling hot code, and why it helps now

Turn it on with `compile => true` and `fuel => infinity`. Those two go
together: leaving a fuel limit in place quietly keeps you on the interpreter.
Point `code_cache_dir` at a directory you own, and a restart reuses what was
compiled last time. That is minutes of work turned into seconds.

What changed:

- **A fresh instance uses compiled code immediately.** It used to wait for a
  function to be called 32 times. A worker that builds a new instance per
  request almost never got there, so 31 requests in 32 ran interpreted next to
  compiled code that was sitting right there.
- **Restoring a snapshot is three times faster.** It used to write out the
  module's initial data and then blank it again, even though the image was
  about to overwrite all of it. A CPython request went from 64 ms to 35 ms.
- **A compile can be given a memory cap, and can be interrupted.**
  `compile_max_heap_words` caps a single compile. `compile_budget_heap_words`
  caps the whole machine: divide it by the cap and that is how many compiles
  run at once. A guest that does not get a slot keeps interpreting and tries
  again later. Both are off unless you turn them on.
- **The compiled-code cache is checked, not trusted.** It verifies the
  directory and every file it reads, and quietly recompiles if anything looks
  wrong. It will not read through a symlink or out of a world-writable
  directory.

Read next: [the compiled tier](docs/compiled-tier.md).

### If requests are slower than you expect, set a heap floor

A restored instance holds almost nothing on the Erlang heap, so the runtime
gives its process a tiny one and then collects garbage hundreds of times during
a single call.

`runner_min_heap_words` fixes it. The right value depends on the guest:
200,000 for QuickJS and Lua, 1,000,000 for CPython. Going higher than that
makes things worse, not better. `capture_min_heap_words` does the same for the
snapshot.

Read next: [tuning](docs/tuning.md).

### Breaking

`script_worker` used to be the QuickJS worker. It is called `qjs_worker` now
and behaves exactly as it did. The old name now belongs to the
language-neutral worker described above.

## 0.2.2

Documentation only. No code changed.

### Documentation

A guide for talking to a guest while it runs, [Streams](docs/streams.md). You
need it when the module you are running is a server rather than a function: a
script with its own read loop, a language runtime answering one request at a
time, or a program whose output you want as it is produced.

There is no new API for this, which is the point of the page. A `stdin`
capability may be a fun and a fun is allowed to block, so `fd_read` waits until
you answer; a `stdout` capability may be a pid, which receives
`{wasi_output, RunnerPid, Bytes}` per write. Both were one table cell each in
the WASI guide, so the recipe was not findable. The WASI and Workers guides now
point at it, and it states the two things that bite: the fun blocks the process
running the call, so the process feeding the guest has to be a different one,
and it needs an `after` or a guest parked on a read holds a worker for ever.

The README says that the project is developed with strong AI assistance, and
what that process is: humans lead the architecture, semantics, testing and
benchmarking, generated code is a proposal rather than evidence, and changes
are validated against the specification suite, real toolchain output and
repeatable benchmarks.

## 0.2.1

### Changed

`array.copy` and `array.fill` do less work per element. Over ten thousand
elements, a copied element costs 7.0 reductions where it cost 19.9, and a
filled one 6.0 where it cost 7.8.

`array.copy` built three lists per copy and read the array's length from the
object table once per element, re-answering what the range check had already
answered. The loop lives in `wasm_heap` now, beside the accounting it has to go
through: it reads the source array's default once rather than per element, and
decides an overlapping copy by direction instead of taking a snapshot of the
source. A partial `array.fill` counts down rather than walking a list of the
indices it is about to use.

Behaviour does not change, including the rule that an overlapping `array.copy`
behaves as though an intermediate copy were taken.

## 0.2.0

### Changed

The supervision tree is one supervisor per subsystem. Five servers under one
`intensity => 5, period => 10` shared a budget, so losing the module cache
repeatedly could take the engine, the keeper and the code slots with it, and
the tables went too. Each subsystem now has its own supervisor and its own
`10 in 60`, and `wasm_store` owns the long-lived tables.

A wrong-typed call argument answers `{link, argument_type}` where it used to
answer `{malformed, internal}`. `malformed` is the decode class and an argument
is not a decode concern; the kind is new, the class has changed, and anything
matching on the old pair needs updating.

- **`max_memory_pages` now covers garbage-collected objects as well as linear
  memory.** A workload under a tight ceiling that allocates structs or arrays
  can be refused where it was not. The node page budget widens the same way, so
  `memory.grow` can return -1 because a guest filled the object store. Both were
  unbounded before: a guest filling a twenty-million element array took 1.8 GB
  with `max_heap_words` set, `process_flag(max_heap_size, ...)` set on the
  process running it, and `pages_in_use` reading zero throughout, because a
  struct or an array is a row in ETS and ETS is not process heap.

  `max_heap_words` is documented as what it always was: a ceiling on terms on
  the *caller's own heap*, applied by the caller. It never covered guest memory
  of either kind, and no longer reads as though it might.

### Fixed

- **A store of few large objects was never collected.** Every rule in
  `wasm_heap` counted objects: `major_due/1` compared a row count against a
  floor of 4096, so a workload replacing one large array per call never got a
  major collection, and a minor one leaves the old generation alone by design.
  Four rounds of a fifty thousand element array left all four, sixteen
  megabytes, with one reachable. Both `major_due/1` and `should_collect/1` now
  read bytes as well as rows, with a `gc_min_major_pages` floor. A workload that
  allocates heavily and keeps nothing does about 14% more work and stops
  leaking; one with a stable live set is unaffected.

- **`atomic.fence` was rejected as invalid.** The decoder and the interpreter
  both knew it and the validator had no clause, so every module carrying a
  fence failed to load. The specification suite does not exercise it.
- **A tree death leaked the node page budget permanently.** The counter lives
  in `persistent_term` and outlives the supervision tree; the registry that
  says who holds those pages does not. Pages charged when the tree died could
  never be released, and it accumulated across application restarts.
  `wasm_keeper` now reconciles the two when it starts.
- **A limits map that could not mean what it said was ignored.**
  `#{max_depth => lots}` failed open, because every integer sorts before every
  atom, so a guest could recurse a million frames under a ceiling the embedder
  believed it had set. `wasm_limits:validate/1` existed and nothing called it.
- **The compiled tier computed on ill-typed arguments.** `wasm_exec` checks
  arity and the tier never reaches it, so the same call answered differently
  depending on whether the function was hot; and a float passed for an `i32`
  was rejected by the interpreter and had `i32.add` run on it by the tier.
  Both are checked once now, before either engine is chosen.

## 0.1.1

`wasm:compile/1` takes the text format:

```erlang
{ok, M} = wasm:compile({wat, ~"(module (func (export \"f\") (result i32) i32.const 7))"}).
```

`load/1` still takes the binary format only: the cache is keyed on a content
hash, and a module built from text takes a fresh identity every time.

### Fixed

Seven lifecycle defects found by an audit of the previous release.

- A reader killed inside `wasm_heap:lease/1` or `unlease/2` stranded a count
  nothing could give back, and the object store never collected again.
- A keeper restart dropped every per-instance memory ceiling, so an instance
  created with `max_memory_pages` grew past it.
- A process calling instances it does not destroy kept one table array and one
  compiled entry per instance, without bound.
- `sock_send_to` leaked a socket when the send failed, and another when the
  guest's output pointer was out of bounds.
- `atomic.wait` reported a wakeup that never happened when the notifier died
  between claiming a waiter and sending to it.
- `wasm_engine`'s per-instance limits table had no callers and is gone.

## 0.1.0

First public release. The versions before it were developed in a private
repository and are not published; this is the whole runtime as one release.

The Hex package is `erlang_wasm`; the OTP application inside it is `wasm`.

```erlang
{deps, [{wasm, {pkg, erlang_wasm}}]}.
```

### What it does

A WebAssembly runtime written in Erlang/OTP. Decoding, validation,
instantiation, execution, linear memory and WASI preview 1 are implemented in
Erlang. The only native code is an optional file NIF that closes a
time-of-check-to-time-of-use window in WASI path resolution, and the runtime
falls back to a pure Erlang resolver when it is absent.

### Proposals

WebAssembly 1.0 core, bulk memory, reference types, multi-value, multiple
memories, memory64, SIMD, relaxed SIMD, tail calls, typed function references,
exception handling, garbage collection, threads and shared memories, sign
extension, and saturating float-to-int conversion.

Both formats are read: the binary format, and the text format as `.wat` modules
and `.wast` scripts.

### WASI

Forty-four preview 1 syscalls. Directories and sockets are granted by naming
what may be reached, with nothing reachable by default. See `docs/wasi.md` and
`docs/security.md`.

### The compiled tier

Hot functions are lowered to Core Erlang, compiled and loaded into a fixed pool
of sixteen pre-interned module names, so no atom is ever derived from a guest's
bytes. Off by default; see `docs/compiled-tier.md` for when it pays and when it
does not.

### Errors and limits

Nothing raises. A malformed binary, an ill-typed module, a trap and a resource
limit all come back as `{error, Error}` carrying a class, a machine-readable
kind, the specification's message text and context. Memory pages, tables and
globals are held by holder tokens whose owning process's death releases them,
so a killed worker cannot leak a page.

### Conformance

64,774 core specification assertions across 215 suites, with an empty skip
baseline, and 65,481 of them replayed through generated code. Seventy-two of
the 72 wasi-testsuite cases pass with the NIF, 68 without it. Neither suite is
vendored; `docs/features.md` says how to clone them.
