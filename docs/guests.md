# Producing a guest module

This page shows you how to build a module that this runtime can run, and how
to choose between the two forms a guest can take. Read it before you write a
plugin, an extension point, or anything else where somebody else writes the
logic.

## Choose a form

WebAssembly cannot run JavaScript or Python source by itself: an interpreter
must read it. So you have two options. You compile the logic to WebAssembly
ahead of time. Or you put an interpreter inside the module and give it the
source code at run time.

```text
OPTION A - compile to wasm                OPTION B - interpret inside wasm

  logic written in Rust, C, TinyGo          logic written in JavaScript
          │                                         │
     compiled once                          sent as text, per request
          ▼                                         ▼
  ┌───────────────────┐                   ┌───────────────────────────┐
  │ plugin.wasm 46 KB │                   │ qjs.wasm 1.8 MB           │
  └───────────────────┘                   │   interpreting the script │
          ▲                               └───────────────────────────┘
   erlang_wasm interprets                            ▲
   the plugin directly                   erlang_wasm interprets QuickJS,
                                         which interprets the script

  ONE level of interpretation            TWO levels, stacked
```

The cost of each option, measured on our test machine with a small Rust
plugin and with QuickJS:

| | compiled (the Rust plugin) | interpreted (a script on QuickJS) |
| --- | ---: | ---: |
| module | 46 KB | 1.8 MB |
| compile, once | 1.6 ms | 310 ms |
| instantiate, per request | 540 us | 3.2 ms |
| a trivial request | under 1 ms | 238 ms |

Most of the plugin's 540 us is spent filling with zeros the linear memory
that Rust's `std` declares. A module that declares one page instantiates in
about 2.6 us. QuickJS instantiates in only 3.2 ms because the runtime prepares
each function body for the interpreter (it "lowers" it) only when the function
is first called. Bodies that are never called are never lowered.

Choose A when the logic changes only when you deploy. Choose B when it must
change between deploys, or when the people who write it will not compile
anything. Both get the same capabilities and the same limits. They differ in
cost, and in who writes the code.

## Build with Rust, which needs nothing else

`rustup` installs the sysroot (the standard library built for the target),
so this is the shortest way to get a module:

```sh
rustup target add wasm32-wasip1
```

Build a **command** when the program has a `main` and runs once. The runtime
starts it through its `_start` export:

```sh
rustc --target wasm32-wasip1 -O -o hello.wasm hello.rs
```

Build a **reactor** when you want a plugin: it has no `main`, it exports
functions, and it keeps its state between calls.

```rust
static mut BUF: [u8; 4096] = [0; 4096];

#[no_mangle]
pub extern "C" fn buffer() -> u32 { &raw const BUF as u32 }

#[no_mangle]
pub extern "C" fn normalise(len: u32) -> i32 { /* ... */ 0 }
```

```sh
rustc --target wasm32-wasip1 -O --crate-type=cdylib -o plugin.wasm plugin.rs
wasm-tools strip plugin.wasm -o plugin.wasm
```

Strip the module, and check which library code your functions bring in.
`scripts/build-plugin-fixture.sh` builds the plugin measured above. Using
`str::to_lowercase` instead of `to_ascii_lowercase` made it grow from 46 KB to
2 MB, because the Unicode case tables were included.

## Build with C or C++, which needs a sysroot

Apple clang, and the clang of most Linux distributions, cannot build for
`wasm32-wasip1`, because they have no sysroot for it. Install
[wasi-sdk](https://github.com/WebAssembly/wasi-sdk) and use its clang:

```sh
$WASI_SDK/bin/clang --target=wasm32-wasip1 -O2 -o plugin.wasm plugin.c
```

wasi-sdk 34 no longer links for the older name, `--target=wasm32-wasi`: it
warns that the name is deprecated and cannot find `crt1.o`.

Without a sysroot you can still build freestanding modules, which have no
standard library and no WASI at all:

```sh
clang --target=wasm32 -O2 -nostdlib -Wl,--no-entry -Wl,--export-dynamic \
      -o real.wasm real.c
```

`scripts/build-native-fixture.sh` does this. It is enough for code that only
computes over linear memory.

## Build with TinyGo

TinyGo builds a component for WASI 0.2 directly. Write each export with
`//go:wasmexport`, describe them in a WIT world, and build against it:

```sh
tinygo build -target=wasip2 -scheduler=none \
    --wit-package ./wit --wit-world calculator -o calculator.wasm .
```

`test/fixtures/tinygo/` is a complete example, and
`scripts/build-tinygo-fixture.sh` builds it with TinyGo 0.44.0. TinyGo sets
up its runtime in `_initialize`, which the component runs when it is
instantiated.

**Choose the scheduler.** By default TinyGo includes a goroutine scheduler,
and each call to an export starts a goroutine and runs the scheduler until it
is done: about 300,000 steps of the interpreter on every call, none of them
in your code. In this runtime that costs a call about 4.1 ms interpreted and
0.8 ms compiled,
where the same export built with `-scheduler=none` takes under half a
microsecond, and a new instance takes 8.5 ms instead of 0.2 ms
(`test/audit/PERF.md`, "TinyGo's scheduler on every call"). Build with
`-scheduler=none` unless your guest starts goroutines; if it does, TinyGo
refuses to build it with "attempted to start a goroutine without a
scheduler", so you cannot get this wrong silently. A guest that needs
goroutines keeps the default and should run compiled.

## Build with Go

Go 1.24 and later build a reactor for `wasip1` with exports written as
`//go:wasmexport`. A WIT world and wasmtime's preview 1 reactor adapter make
it a component:

```sh
GOOS=wasip1 GOARCH=wasm go build -buildmode=c-shared -o core.wasm .
wasm-tools component embed wit --world calculator core.wasm -o embedded.wasm
wasm-tools component new embedded.wasm \
    --adapt wasi_snapshot_preview1=wasi_snapshot_preview1.reactor.wasm \
    -o calculator.wasm
```

`test/fixtures/go/` is a complete example, with exports written by hand, and
`scripts/build-go-fixture.sh` builds it with Go 1.27.3 and the adapter of
wasmtime 48.0.1, committed in `test/fixtures/component/`. Go sets up its
runtime in `_initialize`, which the component runs when it is instantiated.
The component holds Go's whole runtime, about 1.9 MB for two functions.

`wit-bindgen go` generates the exports for richer types than integers, but
its output imports a Go module from the network, and this project does not
check it.

## Give the guest a memory that cannot grow

Compiled code reaches a guest's memory faster when that memory can never
grow. Compiled code remembers the last two blocks of 64 KiB it used, and an
access anywhere else takes a slower path. A memory that cannot grow is kept in
one piece, and compiled code then reaches every byte of it with one bounds
test and nothing to remember. Do this for a guest you run compiled that works
across much of its memory: an emulator, a database, a language runtime.
Toolchains do not do it for you: wasi-sdk gives a C program the pages its data
and stack need, two pages of 64 KiB for an empty one, and lets it grow; Rust
starts at 17.

The rule: memory 0 has a maximum equal to its size, and that size is a power
of two from 2 MiB to 4 GiB. Set both at link time. For C or C++, 16 MiB:

```sh
$WASI_SDK/bin/clang --target=wasm32-wasip1 -O2 \
    -Wl,--initial-memory=16777216 -Wl,--max-memory=16777216 \
    -o guest.wasm guest.c
```

For Rust, the same two flags go to the linker:

```sh
rustc --target wasm32-wasip1 -O \
    -C link-arg=--initial-memory=16777216 -C link-arg=--max-memory=16777216 \
    -o guest.wasm guest.rs
M=16777216
RUSTFLAGS="-C link-arg=--initial-memory=$M -C link-arg=--max-memory=$M" \
    cargo build --release --target wasm32-wasip1
```

To keep them with the project, put the same list under `rustflags` in a
`[target.wasm32-wasip1]` table of `.cargo/config.toml`.

Check what you built. The memory line shows two equal numbers, in pages of
64 KiB:

```sh
wasm-tools print guest.wasm | grep '(memory ('
```

```text
  (memory (;0;) 256 256)
```

One number, or two different ones, means the memory can grow and keeps the
ordinary layout.

- **The whole memory exists from the start.** Each instance holds all of it,
  zeroed, from the moment it is created, including the parts the guest never
  touches. Choose what the guest needs, not the most it could ever use.
- **The guest cannot have more.** `memory.grow` fails, so `malloc` returns
  `NULL` in C, and Rust stops with an allocation error. Leave room.
- **A size that is not a power of two**, such as 24 MiB, works, but keeps the
  ordinary layout. Both flags take a multiple of 64 KiB; `wasm-ld` refuses
  any other number.
- **An instance restored from a snapshot** does not get it: its memory reads
  the snapshot's pages, as [Snapshots](snapshots.md) describes.
- **What it gave.** The PDP-11 emulator of
  [pdp11_beam](https://github.com/benoitc/pdp11_beam), compiled, ran its
  2.11BSD boot workload in 0.86 to 0.89 of the time, 11.88 s instead of 13.54
  s, with nothing changed but these two flags. A Linux kernel whose host gives
  it a memory that cannot grow booted in 0.84 of the time when the runtime
  began to keep such a memory in one piece. Both are in `test/audit/PERF.md`:
  "What pdp11_beam measured" and "A memory that cannot grow is one array".
  [The compiled tier's internals](compiled-tier-internals.md) explain why.

## Build with threads

To *run* a module that uses shared memories, you need **no external
library**. The runtime implements the threads proposal itself. Each thread
(an "agent" in the specification) is an Erlang process, and all of them use
one shared memory. See the threads section of [features.md](features.md).

To *compile* such a module, you need something more. The guest needs atomic
instructions and a shared memory, so you need a sysroot that supports
threads:

```sh
rustup target add wasm32-wasip1-threads     # needs wasi-sdk for the sysroot
# or, for C:
$WASI_SDK/bin/clang --target=wasm32-wasip1-threads -matomics -mbulk-memory ...
```

People often confuse the two. To be clear: *running* a threaded module needs
nothing outside this application.

## What the runtime will accept

The runtime accepts every proposal listed as complete in
[features.md](features.md). That is the whole core specification, plus SIMD,
relaxed SIMD, threads, garbage collection, tail calls, typed function
references, exception handling and memory64. If a module uses anything else,
validation refuses it and names the proposal.

A module with more than 256 functions is prepared in steps: each function body
is lowered the first time it is called, not at instantiation. So you pay only
for the part of the module that runs. Several processes calling one instance
of a module from `wasm:load/1` lower each body once between them. You build
the module the same way.

## Run what you built

Both forms run on workers that are installed with the application, so you
copy no code.

A compiled module (the first form) runs on `wasm_instance_worker`: one
instance in its own process, with limits and a deadline that kills it.

```erlang
{ok, Mod} = wasm:load_file("plugin.wasm"),
Opts = #{imports => Imports, limits => wasm_limits:untrusted()},
{ok, W} = wasm_instance_worker:start_link(Mod, Opts),
{ok, Results} = wasm_instance_worker:call(W, ~"handle", Args, 500),
ok = wasm_instance_worker:stop(W).
```

[Using workers](worker.md) explains each option. Grant only the imports the
module needs: a Rust plugin built for `wasm32-wasip1` needs four WASI
functions from its standard library.

An interpreter (the second form) runs on `wasm_script_worker`, with an
adapter for its language: `wasm_javascript`, `wasm_python` or `wasm_lua`.
Each request sends source code and gets its own fresh instance.
[Hosting scripting languages](scripting.md) shows how to start one.

## Read this next

- [Using workers](worker.md): running a compiled module under limits, and
  the path of a request
- [Hosting scripting languages](scripting.md): running scripts with
  `wasm_script_worker`
- [WASI preview 1](wasi.md): the capabilities you can grant a module
- [Security](security.md): what those limits do and do not cover
