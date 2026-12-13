# The NIFs

The C in the project is two optional NIFs in `c_src/`, one of which carries
the optional native engine, and it is where a memory error would be
invisible from Erlang. This page is for you if you are changing `c_src/`: it
says which file holds what, how the C is built, how to run it under a
sanitizer and what a sanitizer can and cannot find. The checks every change
passes are in [Contributing](../../CONTRIBUTING.md).

| library | what it is | its suite |
| --- | --- | --- |
| `wasi_file_nif` | file access that closes the time-of-check-to-time-of-use window in WASI path resolution described in [WASI preview 1](../wasi.md#check-which-backend-you-have), a directory listed with each entry's type, and an append in one call | `wasi_nif_SUITE`, `wasi_dir_entries_SUITE`, `wasi_p1_iovec_SUITE` and `wasi_file_stream_SUITE`, and `wasi_SUITE` on the native backend |
| `wasm_mem_nif` | the bytes of a linear memory in one reserved mapping, bounds-checked in C. `wasm_memory` keeps a memory of the `native` kind in it, and `wasm_keeper` publishes its growth and retires it | `wasm_native_memory_SUITE`, and `wasm_native_kind_SUITE` through the runtime |
| the engine, in `wasm_mem_nif` | runs an instance made with `execution => native`: loads the bytecode `wasm_vm_lower` writes, checks it, and interprets it against a native memory, as [The native engine](../native-engine.md) describes | `wasm_vm_SUITE`, `wasm_vm_prop_SUITE`, and the native phase of `wasm_spec_SUITE` |

Each library is built on its own, and the runtime works without either.

## Which file holds what

| file | what is in it |
| --- | --- |
| `wasi_file_nif.c` | the file NIF, a library of its own |
| `wasm_mem_nif.c` | the memory NIF and the library's table of functions, the engine's included |
| `wasm_mem.h` | a memory as both halves of the library read it: its mapping, its size, the bounds check and the loads and stores |
| `wasm_vm.h` | the bytecode: each operand kind the loader checks, the limits, and every opcode as one X-macro list, so its number, its operands and its place in the dispatch table cannot disagree |
| `wasm_vm.c` | the engine: the loader and its verifier, the interpreter, and the continuation a call leaves when it stops for Erlang |

To add an instruction to the engine, add it to `VM_OPS` in `wasm_vm.h`, its
handler in `wasm_vm.c`, and the same name and operands to `ops/0` in
`wasm_vm_lower`; `wasm_vm_SUITE` fails until the two tables agree. An
instruction that can take long, as a bulk fill does, counts its work with
`TICK` before it starts. The loader refuses a function in which some path
runs more than `VM_POLL_WORDS` words between checkpoints (a call, a return,
a taken back-edge, a `POLL`), and the lowering writes a `POLL` before one
could, so straight-line code still reads the clock. A
difference against the interpreter is what the engine's suites look for, so
add a case to `wasm_vm_SUITE` that runs the instruction both ways. The
mutation case (`WASM_VM_MUTANTS`, 10,000 by default) changes words of real
bytecode at random, and the loader must refuse or run every one.

## How the C is built

Both libraries are strict C11 with every warning an error:
`-std=c11 -Wall -Wextra -Werror`, plus the system's feature macro for the
POSIX calls they make. The engine links `-lm`. Nothing else: no other
library, no code generated at run time, no signal handler.

The engine dispatches with computed goto where the compiler has it, and a
plain `switch` everywhere else. Build the `switch` on purpose to test it:

```sh
WASM_NIF_CFLAGS=-DWASM_VM_SWITCH rebar3 compile
rebar3 ct --suite=test/wasm_vm_SUITE,test/wasm_vm_prop_SUITE
```

## When a library is rebuilt

`rebar3 compile` runs `scripts/build-nif.sh` every time, and the script skips
the build of a library when nothing it depends on has changed. When that is
true of both, it starts neither `erl` nor the compiler. Each library has a
stamp, `priv/wasi_file_nif.stamp` and `priv/wasm_mem_nif.stamp`, which records
what its last build used (the source, the script, the flags, `erl`, the
compiler and the Erlang headers) and the checksum of the library it produced.
Anything that differs builds that library again, and so does a missing or
replaced library, or a missing stamp. A change to one source builds only its
library.

To force a build, delete a library or its stamp:

```sh
rm -f priv/wasm_mem_nif.stamp
rebar3 compile
```

`scripts/test-build-nif.sh` checks the stamps on a copy of the build in a
scratch directory: an unchanged build starts nothing, and a changed flag,
`erl`, source or library builds again. The NIF job in CI runs it.

## Build without them

The runtime works without the NIFs, so there is always a build with no native
code. Ask for it whatever the machine has:

```sh
WASM_NIF=off rebar3 compile
```

The script removes both libraries and their stamps. `wasi_fs:backend()` then
answers `fallback` and `wasm_mem_nif:available()` answers `false`. A build
without a C compiler gets the same, with a line that says so. The hook in
`rebar.config` runs the script only on the systems that have a POSIX shell
(Linux, macOS, Solaris and the BSDs), so a build on Windows never starts it
and always uses the fallback.

## Run the NIFs under a sanitizer

```sh
./scripts/sanitize.sh                      # the NIF and engine suites
./scripts/sanitize.sh test/wasi_SUITE      # any suite
WASM_SANITIZER=undefined ./scripts/sanitize.sh
WASM_VM_MUTANTS=100000 ./scripts/sanitize.sh
```

That builds both NIFs with AddressSanitizer, or with the sanitizer
`WASM_SANITIZER` names, inside a Linux container and runs the suites against
them. A sanitizer has to be in the process before anything it
watches, and Linux is where you can arrange that without rebuilding the
emulator: `LD_PRELOAD` survives the exec from `erl` to the emulator there.

To do it by hand, or in an image of your own:

```sh
export WASM_NIF_SANITIZE=address   # kept set: `rebar3 ct` recompiles
rebar3 compile
S=test/wasi_nif_SUITE,test/wasm_native_memory_SUITE,test/wasm_vm_SUITE
LD_PRELOAD=$(gcc -print-file-name=libasan.so) \
  ASAN_OPTIONS=detect_stack_use_after_return=1:detect_leaks=0:abort_on_error=1 \
  rebar3 ct --suite=$S
```

UndefinedBehaviorSanitizer needs nothing preloaded, so it also runs on macOS.
Pass it through `WASM_NIF_CFLAGS`, and make it abort so a report fails the
run:

```sh
WASM_NIF_CFLAGS="-fsanitize=undefined -fno-sanitize-recover=undefined" \
  rebar3 ct --suite=test/wasm_native_memory_SUITE,test/wasm_vm_SUITE
```

## Run the check build

A pointer left into a stack frame that has returned is the one defect the
sanitizer above cannot see in the file NIF. Such a name is only read by the
system call it is passed to, and a sanitizer does not watch system calls.
Whether the stale bytes still read right depends on the compiler and on what
ran in between, so the plain suites pass on one machine and fail on another.

The check build makes it fail every time. It overwrites the stack a path
resolution has just returned from, before the name is used. It is built
unoptimised and not inlined, so each function keeps its own frame:

```sh
export WASM_NIF_CFLAGS="-DWASM_NIF_STACK_CHECK -DWASM_NIF_FAULTS"
WASM_NIF_CFLAGS="$WASM_NIF_CFLAGS -O0 -fno-inline"
export WASM_NIF_FAULTS=1
rebar3 compile
S=test/wasi_nif_SUITE,test/wasi_SUITE,test/wasi_file_stream_SUITE
rebar3 ct --suite=$S,test/wasi_dir_entries_SUITE,test/wasi_p1_iovec_SUITE
```

`-DWASM_NIF_FAULTS` adds what no other build has: a way for a case to make
an allocation fail that nothing else can, such as the shrink of a short
read's binary. A case that needs it skips on any other build, unless
`WASM_NIF_FAULTS=1` is set, which makes it fail instead.

CI runs it in the job "NIF checks", with the suites under AddressSanitizer
and UndefinedBehaviorSanitizer and the engine's on the `switch` build.

## What each sanitizer will and will not find

**AddressSanitizer will not find every defect a NIF can have.** It watches
memory. Closing a descriptor while another thread reads it is not a memory
error: the read succeeds, against whatever file the kernel handed that number
to next. ThreadSanitizer is what sees that one, because the race is on the
descriptor field itself. It is also what watches the memory NIF's own state,
the size and the lock around growth and release, while several processes use
one memory, and the guest's bytes themselves. Two processes may race on
those, and WebAssembly lets such an access tear, but C11 does not let a plain
load or store race anything: every access to a guest's bytes is therefore a
relaxed atomic one, in `c_src/wasm_mem.h`, and a plain `memcpy` on them is a
race the sanitizer reports.

**ThreadSanitizer cannot be preloaded.** Unlike AddressSanitizer it needs the
whole program instrumented, and preloading it into a stock emulator segfaults
it outright rather than reporting anything. You need an emulator built with
it. CI's "NIF under ThreadSanitizer" job (`.github/workflows/tsan.yml`) does
the following on Linux, weekly and whenever the NIF changes, and you can run
the same steps by hand.

Build only the emulator, at the OTP version you run:

```sh
git clone --depth 1 --branch OTP-29.1.2 https://github.com/erlang/otp
cd otp && export ERL_TOP=$PWD
./otp_build configure CFLAGS="-fsanitize=thread -fPIE -O1 -g" \
  LDFLAGS="-fsanitize=thread"
make -C erts/lib_src opt
make -C erts/emulator opt
```

Copy `bin/<arch>/beam.smp` over the `beam.smp` of an installed OTP of the
same version. Then build the NIFs instrumented and run their suites:

```sh
sudo sysctl -w vm.mmap_rnd_bits=28
export ERL_FLAGS="+Mea min"
export TSAN_OPTIONS="detect_deadlocks=0 halt_on_error=0 exitcode=0 log_path=/tmp/tsan/report"
S=test/wasi_nif_SUITE,test/wasi_SUITE,test/wasm_native_memory_SUITE
S=$S,test/wasm_vm_SUITE,test/wasm_vm_prop_SUITE
S=$S,test/wasi_file_stream_SUITE,test/wasi_dir_entries_SUITE
S=$S,test/wasi_p1_iovec_SUITE
WASM_NIF_SANITIZE=thread rebar3 ct --suite=$S
./scripts/tsan-nif-reports.sh /tmp/tsan/report*
```

Each setting is there for a reason:

- `vm.mmap_rnd_bits=28`: with the kernel's default address randomisation,
  ThreadSanitizer cannot map its shadow memory.
- `detect_deadlocks=0`: the lock-order detector tracks at most 64 held
  locks. ERTS holds more, and the detector's failed check hangs the emulator.
- `+Mea min`: ERTS's own allocators hand a freed block to another thread
  with atomics ThreadSanitizer cannot see. Without this, a new file handle in
  a recycled block is reported as racing the old handle's destructor.

A resource's destructor runs after the last call that used it, ordered by a
reference count in those same atomics. So each destructor takes the
resource's lock once, or loads its state with acquire as the engine's does,
and the sanitizer sees that order too. The engine also stores a call's state
with release whenever it hands the call to another scheduler, a dirty one or
back, since ERTS orders those two halves the same invisible way.

Expect noise even then. ERTS's atomics are inline assembly, so its deliberate
lock-free code is reported by the thousand. `scripts/tsan-nif-reports.sh`
prints the reports that are the NIFs' own, and the CI job fails on those and
nothing else. A report is a NIF's when one of its racing stacks reaches a
`wasi_file_nif` or `wasm_mem_nif` frame before any frame of the emulator
(`beam.smp`, or an `enif_` function). So a race in NIF code is caught, and so
is one in `memcpy`, `free` or `munmap` called from it, since the
sanitizer's own and libc's frames count as neither.

What it leaves out is a race inside the emulator that a NIF only led to. When
a NIF releases the last reference to a resource, as the native engine does
when a continuation drops its hold on a memory, ERTS schedules the destructor
with its own lock-free queues, and ThreadSanitizer reports those under
`enif_release_resource` with the NIF's frame further down. The stacks that
give only context, such as where a block was allocated, are not read.

Before you change that rule, plant a race and watch it caught: a plain
global counter written by every engine run is reported at the top of the
NIF's stack, and the same run without it reports nothing as the NIFs'.

**Neither of them replaces the test.** `wasi_nif_SUITE` reproduces the
close-against-read race with no sanitizer at all, by asserting that no read
ever returns a byte belonging to another file. That is the cheaper check, it is
wired into `rebar3 ct`, and it is the one that caught the defect. Sanitizers
are for what a test cannot phrase.

## Short notes

- On macOS AddressSanitizer and ThreadSanitizer do not work natively.
  `DYLD_INSERT_LIBRARIES` is stripped when the `erl` launcher execs the
  emulator, so an instrumented library gets you `Interceptors are not
  working`: the runtime arrived through `dlopen`, after the fact. Use the
  container.
- Leak detection is off in the script on purpose. The emulator holds
  allocations for its whole life by design, so it reports pages of them and
  none of them are the NIF.
- `WASM_SANITIZE_IMAGE` picks a different base image if you need a particular
  OTP version.

## Read this next

[Testing](testing.md), for the suites and fixtures, or
[WASI preview 1](../wasi.md#check-which-backend-you-have) for what the NIF
protects.
