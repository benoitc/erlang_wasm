# Upgrading

This page tells you what to change in your code when you move to a newer
release. Read it before each upgrade. The [changelog](../CHANGELOG.md) lists
everything that changed; this page lists only the changes that can break your
code, and what to write instead. Releases are newest first. A release that is
not on this page needs no change in your code.

## 0.25.0

**Build your unit files again.** The generated-code ABI is now 34 (it was
33) and the unit file has a new format, 3 (it was 2): a unit file built by
0.24.0 is `{miss, format}`, and the module interprets until the tier
compiles it. Build them again with `wasm:precompile/2` or the build script,
which rebuilds its own. What the tier saved under `code_cache_dir` is
ignored and compiled again once, with nothing to set.

**Images keep working.** Core and component images saved by 0.24.0, and
the images a script worker filed in its directory, restore with nothing
rebuilt, into a default or a native memory: the image format did not
change.

**A unit file no longer names the operating system.** It records the
machine's word size and byte order, `<<"64-little">>`, where it recorded the
platform name OTP was built with. A unit built on Linux loads on macOS with
the same OTP release, so you can build one and ship it to every platform.

**A large module's unit takes several slots.** A request whose compiled
code is large is built in up to eight parts, each loaded into a general slot
of its own, from the module's home slot on. The general slots went from 16
to 64: a module of four parts or fewer fits as many times as before, and
eight modules of eight parts fill them. A preload that finds one of its
slots held by another module is `{miss, slot_busy}`, as it was for one slot.
Requests run about 4% slower on parts than on one unit, at most 4.6%
(`test/audit/PERF.md`, "Building ahead of time in parallel units").

**A group of parts is never repaired.** A call into compiled code holds a
count on its slot, and a process killed with `exit(Pid, kill)` while inside
it never gives that count back. A single unit's slot is taken back once no
old code runs in it, as before. A group's never is: it stays loaded for its
own module for the life of the node, and another module that wants its
slots interprets instead.

The defaults do not change.

## 0.24.0

**Nothing has to be rebuilt when upgrading from 0.23.0.** The
generated-code ABI is still 33: a unit file built by 0.23.0 loads and runs
from the first call, and core and component images saved by 0.23.0
restore. The defaults do not change.

**A native memory can hold a restored image and a script worker's
requests.** `wasm:restore/3` takes
`memory_opts => #{0 => #{kind => native}}`, and `wasm_script_worker` takes
`memory => native`. Nothing changes until you ask for it. A script worker
now answers `{error, {bad_option, memory, Kind}}` for a kind of memory it
does not have, before it loads its guest. [Run requests on a native
memory](scripting.md#run-requests-on-a-native-memory).

**The 0.23.0 note about OTP 29.2 no longer holds.** Reading a guest's
memory and decoding a snapshot's function tables no longer depend on the
compiler optimisation OTP 29.2 turned off.

**Two WASI path shapes are refused on the native file backend.** A `..`
that does not lead back to the directory the path came down through is
refused with `ENOTCAPABLE`, as a path that leaves its preopen is. And a
path may follow eight symbolic links in all, however they nest, where each
nested link used to get eight more; past that a guest gets `ELOOP`.

**Large fills and copies in a native memory take longer.** Every access to
a native memory is atomic now, so two processes may use one memory at
once. Fills and copies of 4 KiB and more take 1.4 to 3.2 times as long.
Memories of the default kind are not affected.

## 0.23.0

**Nothing has to be rebuilt when upgrading from 0.22.0.** The
generated-code ABI is still 33: a unit file built by 0.22.0 loads and runs
from the first call, and core and component images saved by 0.22.0
restore. Nothing changes what running code does.

**Two functions are new.** `wasm_jit:mark/1` and
`wasm_jit:executed_functions/2` let you build a unit from what requests
run, without what a guest runs while it starts. Nothing changes until you
call them. [Build compiled code ahead of
time](compiled-tier.md#build-compiled-code-ahead-of-time).

**On OTP 29.2, two paths are slower.** OTP 29.2 turned off, for a
security fix, the compiler optimisation that grew a binary in place.
Reading a guest's memory into a binary is a fifth to a quarter slower
there, and decoding a snapshot's function tables about a quarter slower.
Nothing needs changing.

## 0.22.0

**Build your unit files again.** The generated-code ABI is now 33. A unit
file built by 0.21.0 is refused with `{miss, abi}` and the module runs
interpreted, without an error, until you build its unit again with
`wasm:precompile/2`. A build hook that writes units at compile time
rebuilds its own. [Build compiled code ahead of
time](compiled-tier.md#build-compiled-code-ahead-of-time).

**A `reaper_options` value a setting cannot take refuses the start.** Only
unknown keys were refused; a value such as `max_cleanup_jobs => 0` was
taken and stalled cleanup later. Every value is now checked when the reaper
starts, and `max_cleanup_jobs` and `cleanup_queue_len` when the `wasm`
application starts, even with no `scratch_roots`: a bad one fails the start
with `{bad_reaper_option, Key, Value}`. Fix the value.
[Worker configuration](worker-reference.md#per-node-for-the-reaper).

**A script worker's start fails if its adapter does not load the guest in
30 seconds.** `start_link/2` waited for ever on `Adapter:artifact/1`. It now
waits 30 seconds, stops the load and fails with a `timeout` worker error.
Every shipped adapter loads in under a second; an adapter of your own that
needs longer sets `artifact_timeout`, or `infinity` to wait as before.

## 0.21.0

**Nothing has to be rebuilt when upgrading from 0.20.0.** Unit files and
images from 0.20.0 load as they are. Three things change what running code
does.

**A runner's tier options now act.** `profile`, `compile_quality` and
`compile_after` given to `run_command/3` or `run_serve/3` went nowhere; they
now reach the guest's modules. If you pass them, expect what they ask for:
`profile => script` compiles a short command in the background after its
first run, and `profile => plugin` turns the tier on. Remove them if you do
not want that. `compile => true` still only picks how the modules are
built. [Run a command component](wasi-0-2.md#run-a-command-component).

**A runner refuses a `memory` value it does not know.** It ignored any
`memory` key. It now takes `words64` or `native` and answers anything else
with `{error, #{kind := bad_memory}}` before it builds anything.

**A guest's threads are bounded by the worker's `max_heap_words`.** A
component guest's threads and the stackful tasks of a component called by
another had no heap ceiling; they now take the heap floor and ceiling of
the process running the guest call. A thread that goes past the ceiling is
killed and the call returns `{error, _}`. If a threaded guest's threads did
work that needed more, raise `max_heap_words`. They also start far smaller
than before, since they no longer copy the guest's modules.
[Give a floor to any process that calls a busy guest](tuning.md#give-a-floor-to-any-process-that-calls-a-busy-guest).

## 0.20.0

**Rebuild precompiled unit files when upgrading from 0.19.0.** The
generated-code ABI changed from 26 to 32, and the unit file format changed.
A unit built by 0.19.0 loads as `{miss, format}`: the module then runs
interpreted until the tier compiles it. The build hook rebuilds the
units your application declares. If you build units yourself, run
`wasm:precompile/2` again and ship the new output.
[Build compiled code ahead of time](compiled-tier.md#build-compiled-code-ahead-of-time).

The compiled tier rebuilds its own disk-cache entries on demand. Core and
component snapshot images from 0.19.0 remain compatible.

## 0.19.0

**Rebuild precompiled unit files when upgrading from 0.18.x.** If your
application ships a `.wasm.unit` file, regenerate it with 0.19.0 before
packaging the application. The generated-code ABI changed from 24 to 26.
The build hook rebuilds the units your application declares. If you build
units manually, rerun `wasm:precompile/2` and ship the new output.
[Build compiled code ahead of time](compiled-tier.md#build-compiled-code-ahead-of-time).

When `wasm:preload/1` reads an old unit, it returns `{miss, abi}`.
Applications that match on `ok` at boot need the rebuilt unit at that
point. The compiled tier rebuilds its own disk-cache entries on demand.
Core and component snapshot images from 0.18.1 remain compatible.

If you run near `max_resident_module_bytes`, check the `bytes` field of
`wasm_module_cache:stats/0` after loading your usual modules. The cache
now counts the prepared functions of modules with up to 256 defined
functions. A node at its byte limit can refuse the next module load.

## 0.18.0

**Function bodies.**

| what changed | what to change |
| --- | --- |
| a module decoded from bytes with more than 256 functions keeps each body in `#func.body` as `{code, Bytes}`, the bytes of the body, instead of `{validated, Annotated}`. Decoded but not yet validated, a body of such a module is `{decoded, Bytes, Instructions}`. Smaller modules, and a module compiled from text with `wasm:compile({wat, Source})`, keep the forms they had. `wasm:load({wat, Source})` encodes the text and decodes the bytes, so its module is one decoded from bytes | if you read `#func.body` through `wasm.hrl`, call `wasm_validate:body/1` on the `#func{}`: it answers the body's instructions whatever form it is in. For the stack heights, validate that body again with `wasm_validate_code:function/3`, which takes any form |

**Module cache.**

| what changed | what to change |
| --- | --- |
| the cache holds at most half the node's literal area, 512 MiB on a node started without `+MIscs`, whatever `max_resident_module_bytes` says (2 GiB by default). A load past it answers `{error, {module_cache_full, Bytes}}`. It used to be accepted up to 2 GiB, and a node whose literal area filled wrote a crash dump and stopped | start the node with a larger literal area, `+MIscs <MB>`: with `+MIscs 4096` the cache can hold its 2 GiB |

**Compiled tier.**

| what changed | what to change |
| --- | --- |
| generated code changed shape (ABI 24). What the tier cached on disk under 0.17.0 is compiled again once, and a unit file built by 0.17.0 is `{miss, abi}`: the module interprets until the tier compiles it | build your unit files again with this release; the build hook that writes them at compile time rebuilds its own |
| a module record you build yourself, without `wasm:compile/1` or `wasm:load/1`, always runs interpreted. It could run another such module's compiled code | build the module through `wasm:compile/1` or `wasm:load/1` to keep it compiled |
| `compile_after => 0` compiles a module of 256 functions or fewer when it is instantiated, in the background. It used to compile it at the end of its first call | nothing, for a module you call; set `compile_after` to 1 or more if you instantiate many such modules you never call, so they take no compiler and no slot |
| `wasm_jit:counts()` counts a call from another instance into compiled code as `entered`, as it counts an outermost call | if you read `entered` as outermost calls only, expect it to rise with calls through tables too |

## 0.17.0

**Snapshot images.**

| what changed | what to change |
| --- | --- |
| workers keep their images between restarts by default, as files in `images` under your user's cache directory, `filename:basedir(user_cache, "erlang_wasm")`. They used to keep nothing unless `snapshot_dir` was set | nothing, to start faster after a restart; set `snapshot_storage` to `none` to keep nothing, as before |
| a `snapshot_dir` you set is checked before it is used, as `code_cache_dir` is: it must be owned by the node's user and writable by nobody else, and so must every directory above it. One that fails is not used, with one warning, and workers capture. It used to be created as needed and used whatever its permissions, so a directory under `/tmp`, which everyone can write, worked | name a directory only the node's user can write, such as one under its home |
| your own test runs keep images too, in your user's cache, and so does every node a suite starts: a peer reads no `sys.config` | set `snapshot_storage` to `none` in the configuration your tests run with, and give it to each node they start, as this repository's `test/sys.config` and its suites' peers do |

**Components.**

| what changed | what to change |
| --- | --- |
| `wasm_component:restore/3` with imports that build the component's cores on another path than the image was captured on, that lack a grant the capture had, or that build another module in a core's place, answered `internal`. It now answers `snapshot_wrong_shape`, `{unresolved_import, Key}` as instantiating does, or `snapshot_wrong_module` | match those instead of `internal`; [Keep a component image in a file](snapshots.md#keep-a-component-image-in-a-file) says when each comes |

## 0.15.0

**Components.**

| what changed | what to change |
| --- | --- |
| `wasm_component:call/4`, `call_async/4` and `start_async/4` check each argument against its descriptor first, and refuse one that does not fit with `{error, #{class := invalid, kind := bad_argument}}`. An integer out of the range of its width used to be cut to that width (256 as a `u8` reached the guest as 0), and a char or a string went in unchecked | pass values in their type's range, chars that are Unicode scalar values and strings of valid UTF-8; to find which argument was wrong, read `path` in the error's `ctx` |
| a variant, enum or flag name the type does not declare is `bad_argument`. It used to be a trap with kind `unknown_case` | match `bad_argument` instead of `unknown_case` |
| an argument of the wrong Erlang type, such as an atom for a `u32`, is `bad_argument`. It used to be `malformed` / `internal` | match `bad_argument` |
| a value a host function returns to the guest is checked the same way, and one that does not fit traps the call with kind `host_error`. It used to be cut to its width, or lowered as it was | return values that fit the result type of your host function: a `u32` from 0 to `16#FFFFFFFF`, a valid UTF-8 binary for a `string` |

**WASI files.** Your Erlang code needs no change for these, but a guest
you run sees different answers.
[Make writes durable](wasi.md#make-writes-durable) has what each call does
now.

| what changed | what to change |
| --- | --- |
| the sync open flags are refused: `DSYNC`, `RSYNC` and `SYNC` in `path_open` and `fd_fdstat_set_flags` answer `ENOTSUP`, and `file-integrity-sync`, `data-integrity-sync` and `requested-write-sync` in `open-at` answer `unsupported` in 0.2 and 0.3. They used to be accepted while every write went on as before | build the guest to open its files without these flags, and to call `fd_sync`, `fd_datasync`, `sync` or `sync-data` after the writes that must survive a power loss |
| `fd_sync` and `fd_datasync` answer `EBADF` for a descriptor that is not open and `ENOTCAPABLE` for one without the `FD_SYNC` or `FD_DATASYNC` right, and a `read` preopen gives neither right. They used to answer `ESUCCESS` and sync nothing | grant a directory with `write` when the guest syncs files in it |
| a sync the filesystem cannot make answers its error. It used to answer `ESUCCESS` | nothing, unless the guest treats every failed sync as fatal: then run it on a filesystem that can sync |
| without the NIF, a sync of a directory answers `ENOTSUP`, or `unsupported` in 0.2 and 0.3. It used to answer success and sync nothing | build the NIF if a guest syncs directories and must not fail; see [The file NIF](contributing/nif.md) |
| `fd_advise` answers `EBADF` for a descriptor that is not an open file and `ENOTCAPABLE` for one without the `FD_ADVISE` right. It used to answer `ESUCCESS` for any descriptor | nothing, for a guest that gives advice only on files it opened |

**Dependencies.**

| what changed | what to change |
| --- | --- |
| the runtime requires `erlang_h1` 0.14 and `h2` 0.19.1, where it required 0.11 and 0.18 | if your project pins either itself, move it to `~> 0.14.0` and `~> 0.19.1` |

## 0.10.0

**Network and HTTP.**

| what changed | what to change |
| --- | --- |
| `wasi_http_listener:start/1` listens on `127.0.0.1` unless you say otherwise. It used to listen on every interface | to accept connections from other machines, add `ip => {0, 0, 0, 0}` to its options |
| the listener answers 408 to a request body that takes more than `request_timeout` (60 s), 413 to one over `max_body_bytes` (8 MiB), and 504 when the guest is still running at the deadline | pass larger `request_timeout` or `max_body_bytes` values to `wasi_http_listener:start/1` if your requests need them |
| every HTTP body the host holds is limited to 8 MiB, and a larger response a guest receives fails with `HTTP-response-body-size` | pass `http_max_body_bytes` to `wasi_preview2:command/1` and the other runners if your bodies are larger |
| a `wasi:http` request to a host name is checked against the addresses the name resolves to | add `resolve => allow` to the network grant of a guest that calls hosts by name |
| `fuel`, `max_depth`, `max_memory_pages`, `max_heap_words` and `max_host_calls` passed to `wasi_preview2:run_serve/3`, `run_command/3` or a listener's `serve_opts` now apply. They were ignored | check that the values you pass are large enough for your guest |
| `wasi_preview3:run_serve/3,4` answers `{ok, Status, Headers, Body, Trailers}` for a response that has trailers | add a clause for the 5-tuple; a response without trailers still gives the 4-tuple |

**Modules and the application.**

| what changed | what to change |
| --- | --- |
| a module larger than `max_module_bytes` (64 MiB) is refused with `module_too_large` | set `{wasm, [{max_module_bytes, Bytes}]}` if you load larger modules |
| the module cache holds at most `max_resident_module_bytes` (2 GiB); past it a new load answers `{error, {module_cache_full, Bytes}}` | unload modules you no longer use, or raise `max_resident_module_bytes` |
| after `application:stop(wasm)` and a new start, an instance made before the stop traps with `runtime_stopped` | make your instances again after the application starts |
| `wasm_instance_worker` runs the module's start function with a deadline: `timeout` in the worker's `limits`, or `worker_timeout` (5 s) | for a module whose start takes longer, set `limits => (wasm_limits:untrusted())#{timeout => Ms}` |
| in compiled code, a `call_stack_exhausted` trap has no `depth` in its `ctx` | match on the kind, not on `depth` |

**Components and adapters.**

| what changed | what to change |
| --- | --- |
| a WASI 0.3 import only binds a host key that ends in `@0.3`. It used to fall back to the 0.2 function of the same name | serve a 0.3 component with `wasi_preview3`, or name your own host keys with `@0.3`, such as `wasi:cli/stdout@0.3` |
| `wasm_component:call_async/4` answers `{error, async_backpressure}` while the instance holds backpressure | handle that answer, for example by calling again later |
| an adapter's `artifact/1` runs in a short-lived process, which exits after it returns | return values from `artifact/1`, not resources tied to that process, such as an ETS table or a link |

## 0.9.1

| what changed | what to change |
| --- | --- |
| `wasm_component:call/4` hands back an `own` resource as a small index into the instance's handle table, starting at 1. It used to be the guest's own representation | treat a handle as an opaque value: pass it back to the component, never read it as the guest's data |
| a handle that was dropped, never handed out, or is of another resource type answers a `resource_not_live` or `resource_wrong_type` trap | pass each handle only to the functions of its own resource type, and only while it is live |
| `wasm_component:drop_resource/3` answers the destructor's result: `ok`, or the trap it raised. It used to answer `ok` always | match `{error, _}` as well as `ok` |

## 0.9.0

| what changed | what to change |
| --- | --- |
| `wasm:restore/3` no longer takes `recycle`, and the worker option `recycle_idle` is gone. Both are ignored | remove them: `wasm:restore(Image, Bindings, #{recycle => true})` becomes `wasm:restore(Image, Bindings, #{})` |
| a restore or a memory write that the node page budget cannot afford is refused with `exhaustion` / `memory_limit`. A restore used to fail with `malformed` / `internal` | match the new class and kind |
| the node page budget counts the pages a memory has allocated, in whole chunks: a three-page memory counts four | if you were close to `wasm_engine:set_page_limit/1`, raise the limit |
| workers built on `py_reactor.wasm` need the new build | rebuild it with `scripts/build-python-reactor.sh`, which now needs binaryen's `wasm-opt`, or `WASM_OPT` set to it |
| the CPython standard library ships precompiled | after you edit a `.py` file of the library, rebuild the reactor |

## 0.6.0

| what changed | what to change |
| --- | --- |
| workers built on `py_reactor.wasm` need the new build | rebuild it with `scripts/build-python-reactor.sh` |
| the CPython reactor imports `worker.context` and `worker.context_size` | an adapter of your own over `py_reactor.wasm` must bind both imports |
| images of the previous reactor build are not restored | nothing: the worker captures a new image the first time |

## From 0.3 to 0.4

This section is for you if you copied modules from `examples/` in 0.3: the
worker, the worker kernel, the reaper or a language adapter (the
[glossary](concepts.md#glossary) defines each one). In 0.4 those modules are
part of the application, with `wasm_` names. Nothing you copied breaks: no
new module has the same name as a module in the 0.3 `examples/`, so your
copies still compile and run. Moving to the installed modules is optional,
and you can move one module at a time.

### Pick your case

| you copied | do this |
| --- | --- |
| `wasm_worker.erl`, unchanged | switch the calls to `wasm_instance_worker`, below, and delete your copy |
| `wasm_worker.erl`, changed | keep it, or move to `wasm_instance_worker` if its options now cover your change |
| the kernel: `script_worker`, `worker_reaper`, `script_v1`, `worker_error`, an adapter | switch with the table below when you are ready |

### Switch the simple worker

`wasm_instance_worker` has exactly the calls of the 0.3 example:
`start_link/1,2`, `call/3,4`, `stop/1` and `info/1`, with the same options and
the same return values. So you only rename the calls:

```sh
perl -pi -e 's/\bwasm_worker:/wasm_instance_worker:/g' $(grep -rlw wasm_worker src)
```

Then delete `src/wasm_worker.erl`. If your copy was renamed, as
`getting-started.md` used to suggest, put your module's name in place of
`wasm_worker` in that command.

### Switch the kernel

| 0.3, copied | 0.4, installed |
| --- | --- |
| `worker_reaper:start_link(#{scratch => Dir})` in your supervision tree | remove it: the application runs the reaper. To keep recovery across node restarts, set `{wasm, [{scratch_roots, #{scratch => Dir}}]}` |
| `worker_reaper:start_link(Roots, Settings)` | `{wasm, [{scratch_roots, Roots}, {reaper_options, Settings}]}` |
| `script_worker:start_link(Adapter, #{root => scratch, ...})` | `wasm_script_worker:start_link(Adapter, #{...})`; `root` defaults to `scratch` |
| `js_worker:run(W, Src, Ctx)`, `python_worker:run(W, Src, Ctx)` | `wasm_script_worker:run(W, Src, Ctx)` |
| `qjs_adapter`, `qjs_reactor_adapter` | `wasm_javascript_command`, `wasm_javascript` |
| `py_adapter`, `py_reactor_adapter` | `wasm_python_command`, `wasm_python` |
| `lua_reactor_adapter` | `wasm_lua` |
| `-behaviour(script_worker)` in your own adapter | `-behaviour(wasm_worker_adapter)`; the callbacks are unchanged |
| `worker_error:runtime(E)` and the other constructors | `wasm_worker_error:runtime(E)` |
| `worker_reaper:stats/0`, `requests/0` | `wasm_script_worker:cleanup_stats/0`, `cleanup_requests/0` |

Limits and option keys are otherwise unchanged. The script profile the shipped
adapters speak (one source, a JSON context, `main(context)`, a JSON result; not
the compile `profile` option) is still called `script_v1`, and the boot scripts
are still in `priv/script_v1/`, so a guest built for 0.3 needs nothing.

### Where scratch files go now

Without `scratch_roots`, the reaper keeps request files in a directory that
only this node uses, under the user cache directory. It removes that
directory when the node stops cleanly. If the node crashes, the next start
does not clean that directory, because the next start uses a new one. Set
`scratch_roots` in production. When a node restarts, it finds and cleans what
a crashed node left in the configured root. Only one node at a time may use a
configured root.

### Delete what you replaced

Remove the copies you no longer use, run your tests, and check that nothing
still names them:

```sh
grep -rlwE 'script_worker|worker_reaper|script_v1|qjs_adapter|py_adapter' src
```

## Read this next

The [changelog](../CHANGELOG.md).
