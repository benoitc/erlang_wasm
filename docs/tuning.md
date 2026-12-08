# Tuning

This guide is for when a call into a guest takes much longer than the
guest's own work: a worker host whose requests are slow, a pool that answers
fewer requests than its size predicts, or a process of yours that calls a
busy compiled guest. It says what you can tune, when each setting helps,
which way to move it, and how to measure the result on your own host. Most
of the time the cause is garbage collection in the process that runs the
guest, and a heap floor fixes it: a worker option for the process the
kernel starts for each request, a spawn option for a process of yours.

**Do you need this?** Yes, when a call costs much more than the same work
measured alone. No, until something is measurably slow. If you call a guest
from your own process rather than through a worker, start with [Give a floor
to any process that calls a busy
guest](#give-a-floor-to-any-process-that-calls-a-busy-guest).

The numbers behind this page are in `test/audit/PERF.md`, section "The
tuning guide's measurements (from docs/tuning.md)", and in the sections of
that file it names.

## The words on this page

| word | what it means here |
| --- | --- |
| **worker** | a process that runs guest requests one at a time; here, `wasm_script_worker`. See [Hosting scripting languages](scripting.md). |
| **runner** | the process the worker starts to run one request. |
| **capture** | the step at worker start that runs the guest's initialisation and saves the result as an image ([Snapshots](snapshots.md)). |
| **word** | the Erlang VM's unit of process memory: 8 bytes on a 64-bit system. |
| **heap floor** | the size a process heap starts at (`min_heap_size`). The heap can still grow above it. |
| **knee** | in a sweep, the smallest value after which the time stops falling. |

## Find out where the time goes

Do this before you change any setting. The tools below are modules in this
repository's `bench/paths/`, not part of the installed application, so run
them from a checkout. Build the test profile once, then compile the tool:

```sh
rebar3 as test compile
erlc -o bench/paths -pa _build/test/lib/wasm/ebin bench/paths/allocwords.erl
erlc -o bench/paths -pa _build/test/lib/wasm/ebin \
     -pa _build/test/lib/wasm/examples bench/paths/workerbench.erl
```

To see one process's own allocation and collection time, and the floor a
process actually got:

<!-- check: modules allocwords -->
```erlang
allocwords:measure(fun() -> wasm_script_worker:run(W, Req) end).
erlang:process_info(Pid, garbage_collection).
```

Do not use `erlang:statistics(garbage_collection)`: it counts the whole node
and hides what one process does.

To compare settings, run them in one emulator, alternating, with the order
reversed every second round. `workerbench`'s `floors` mode does that. The
reactor guests are built fixtures; [Fixtures](contributing/fixtures.md) says
how to get them:

```sh
erl -noshell -pa _build/test/lib/wasm/ebin -pa _build/test/lib/wasm/examples \
    -pa bench/paths -run workerbench main floors qjs_reactor metered 10 0 100000 200000
```

Check the load average first, take minimums, and never compare a number
from one run with a number from another. Run the same setting against
itself first: if the two halves differ by more than a few per cent, the
machine is too busy to measure on. [Measuring](contributing/measuring.md) has
the whole protocol.

## How a heap floor works

A heap floor is the `min_heap_size` the kernel gives a process when it
starts it. There are two options, one for each process:

| option | process | started |
| --- | --- | --- |
| `runner_min_heap_words` | the request runner | once per request |
| `capture_min_heap_words` | the snapshot capture | once, at `start_link/2` |

Both processes keep almost nothing live on their own heap, so the collector
starts them at 233 words and then collects dozens or thousands of times while
the guest allocates. A floor makes the heap start at the size the work needs.

- **Put both options next to `root`, not inside `limits`.** A floor is not a
  maximum. A floor written inside the limits map is ignored, with no warning.
- **The emulator rounds the floor up** to a heap-size class: 200,000 words
  becomes 318,187, about 2.4 MiB more heap for each runner running at once.
- **The floor must fit under `max_heap_words`**, with room for that rounding
  and for the work. A floor that does not fit is dropped with a warning; the
  warning says `(the adapter's default)` when the value came from the
  adapter. A Lua or QuickJS default does not fit only under 400,000 words of
  `max_heap_words`; CPython's, under 2,000,000 interpreted and 3,000,000
  compiled. A floor that fits but leaves too little room kills the process
  with an error naming `max_heap_words` and the floor, so raise the two
  together.
- `wasm_script_worker:runner_heap_words/2` tells you what a pair of options
  and limits gives, without starting a worker. Merge the adapter's
  `defaults/1` under your options first.

## Give the request runner a heap floor

The shipped adapters already set one: 200,000 words for `wasm_lua` and
`wasm_javascript`, and for `wasm_python` 1,500,000 on the compiled tier and
1,000,000 on the interpreter. Pass the option to change it, or `0` to turn it
off:

<!-- check: modules my_adapter -->
```erlang
wasm_script_worker:start_link(my_adapter, #{root => scratch,
                                            runner_min_heap_words => 200_000}).
```

To find the value for your guest, sweep it:

1. Include `0` (no floor) in the sweep, or nothing shows the floor did
   anything.
2. Go past the knee. Above it, time rises again, because each collection has
   a larger heap to scan.
3. Take the knee and stop.

On the guests measured here, the knee took Lua from 30 ms to 13, QuickJS from
56 to 21, and CPython from 367 to 118.

## Give the capture a floor as well

<!-- check: modules my_adapter -->
```erlang
wasm_script_worker:start_link(my_adapter, #{root => scratch,
                                       capture_min_heap_words => 2_000_000}).
```

Use it for a guest that takes a long time to start: it took a CPython start
from about 92 s to 17 s. It applies only when a capture really happens, not
to a worker that reads its image from storage. No shipped adapter sets
one, because it needs a larger `max_heap_words` too, as [Python](python.md)
shows.

## Give a floor to any process that calls a busy guest

A heap floor is not only for script workers. Any process of yours that calls
a compiled guest doing real work, a storage engine for example, has the same
problem as the runner: it keeps little on its own heap, so the collector
gives it 233 words and then collects over and over while the guest runs.
Start that process with a floor, and make the instance inside it:

```erlang
Pid = spawn_opt(fun() ->
                        Mod = persistent_term:get({my_app, store}),
                        {ok, Inst} = wasm:instantiate(Mod, #{}),
                        serve(Inst)
                end,
                [{min_heap_size, 262_144}]).
```

Do not make the instance first and capture it in the fun. An instance
carries its module's function bodies, so the capture copies all of them into
the new process, and the instance still belongs to the process that made
it: when that one exits, its pages are freed ([Know who owns the
instance](embedding.md#know-who-owns-the-instance)). The module is kept in
`persistent_term`, as [Load modules once, at
startup](embedding.md#load-modules-once-at-startup) shows.

For a process that is already running, `process_flag(min_heap_size, Words)`
sets the floor from its next collection on.

On a redb database guest, run by a storage engine and measured in the
process that calls it (`test/audit/PERF.md`, "Give a floor to any process
that calls a busy guest", has the source):

| floor of the caller, words | random get | durable commit |
| ---: | ---: | ---: |
| none (233) | 58.5 us | 2,182 to 2,344 us |
| 262,144 | 46.0 us | 1,732 us |
| 1,048,576 | 42.6 us | 1,740 us |

Without a floor, one durable commit ran 86 to 105 collections, a third of
them full sweeps. A larger `min_bin_vheap_size` changed nothing, so what the
guest leaves behind is ordinary terms, not binaries. Sweep the floor as for
the runner: include none, go past the knee, take the knee.

Some processes that call a guest are started by the runtime, not by you,
and you cannot give them a floor yet: the process of a
`wasm_instance_worker`, the process of a `wasm_actor`, and the process
`wasi_http_listener` starts for each request. Only the script workers take
one, `runner_min_heap_words`. Whether these three collect as the caller
above did has not been measured.

A guest's own threads, and the stackful tasks of a component called by
another, also run in processes the runtime starts. Each takes the heap
floor and the heap ceiling of the process running the guest call: a floor
you give that process applies to every thread, and the `max_heap_words` of a
worker bounds its threads too. A guest that runs N threads at once holds
about N times the floor.

For a threaded guest, give the process that runs it a floor. beam.wasm,
OTP's emulator built with cooperative threads, booted in 51 to 54 s with
no floor and in 20 s with a floor of 4,000,000 words, holding about 520 MB
in all. The measurements are in `test/audit/PERF.md`, section "A guest
thread's process":

```erlang
Self = self(),
spawn_opt(fun() ->
                  Self ! {run, wasi_preview3:run_command(Component, <<>>, #{})}
          end,
          [{min_heap_size, 4_000_000}]).
```

## Leave the emulator's heap flags alone

| setting | default | what it is |
| --- | ---: | --- |
| `+hms Size` | 233 words | initial heap for **every** process |
| `+hmbs Size` | 46,422 words | binary virtual heap, which also triggers collections |
| `+hmax Size` | 0, meaning off | default maximum heap |
| `+hmaxib` | `false` | whether shared binaries count toward the maximum |

`+hms` sets the heap of every process in your release, not only the runner's;
`runner_min_heap_words` is the same idea for the one process that needs it.
`+hmbs` is part of the cause: the collector computes it from the live data
too, so a runner that keeps nothing goes over it all the time. Linear memory
is outside the process heap, so no heap limit sees it. Read one process's
values with `erlang:process_info(Pid, garbage_collection)`, and the node's
with `erlang:system_info(min_heap_size)`, which returns the tuple
`{min_heap_size, 233}`.

For inputs of 16 KiB or more, `wasm:compile/1` requests a temporary heap
floor of two words per input byte, capped at 1,048,576 words for binary
modules. The process that owns an instance applies
`max_heap_words` at `spawn_opt` ([Worker internals](worker-internals.md)), and
`compile_max_heap_words` bounds a compiler ([the compiled
tier](compiled-tier.md)).

## When the start is slow, not the request

- A worker keeps its initialized image, in your user's cache by default. It
  takes a CPython worker start from 104 s to about 1 s. See
  [Snapshots](snapshots.md#keep-images-across-restarts).
- `code_cache_dir` keeps generated code across restarts. See [the compiled
  tier](compiled-tier.md).

Workers with the same adapter and options share one image, so
`max_snapshot_bytes` limits the number of different images on the node, not
the number of workers. [Run a pool from one
image](scripting.md#run-a-pool-from-one-image) has the details.

A script worker restores its image for every request: the restored memory
reads the image's pages where they are and copies only the 4 KiB pages a
request writes, so a node holds one copy of each image however many requests
run. There is nothing to set.

## When the guest's own work is slow

A guest that runs compiled and works across much of its memory, such as an
emulator or a database, is faster when that memory cannot grow: its maximum
equals its size, a power of two from 2 MiB to 4 GiB. The runtime then keeps
it in one piece, and compiled code reaches all of it on its fast path.
Toolchains give a memory that grows unless you say otherwise. [Give the guest
a memory that cannot
grow](guests.md#give-the-guest-a-memory-that-cannot-grow) has the link flags
for C and Rust and how to check a module.

The PDP-11 emulator of pdp11_beam ran its boot workload in 0.86 to 0.89 of
the time with only that change (`test/audit/PERF.md`, "What pdp11_beam
measured"). It costs memory: each instance holds the whole memory, zeroed,
from the start.

A guest that works on 64-bit values, such as an emulator of a 64-bit
processor, has a second choice: [a native memory](memory.md#a-native-memory),
which you ask for when you create the memory. The aarch64 emulator in
unkernel_beam's kernel ran a package lookup about 10% faster on one, in half
the resident memory. Its bounds are checked by C code, so read what it trades
first. Guests of 32-bit values gain as well: QuickJS ran a script in 0.70 of
the time and SQLite answered a point select in 0.66 of it, compiled from a
unit built for that kind.

## Size a node for many workers

A runner's floor exists only while it runs a request, so the extra memory is
at most the floor times the number of busy workers. Use Little's law: busy
workers = requests per second x time per request. The floor gives the same
speed-up at every worker count, and on the guests measured here a node used
less memory with it, because less garbage piles up between collections.

If the node's RSS is higher than `erlang:memory(total)` explains: a floored
heap gets a memory segment of its own, and the emulator caches freed
segments. `+MMmcs 0` gives them back to the operating system. It works against
`+MMmcs 30` below, which makes restores faster under load, so choose it when
RSS is your limit, and measure your own pool.

## Serve many callers from a pool

Measure a pool with `reqbench`, another tool in `bench/paths/`. It drives a
pool from many callers and samples the queues of the node-wide processes a
request can wait on. A queue whose maximum stays at 0 or 1 is not a
bottleneck; one that grows is:

```sh
erlc -o bench/paths -pa _build/test/lib/wasm/ebin bench/paths/reqbench.erl
REQBENCH_WARM=240 erl -noshell -pa _build/test/lib/wasm/ebin -pa bench/paths \
    -run reqbench main py 14 64 10 ""
```

To restore the next instance while the worker waits, so a request does not
wait for its restore:

<!-- check: modules my_adapter -->
```erlang
wasm_script_worker:start_link(my_adapter, #{root => scratch,
                                            restore_ahead => true}).
```

It needs idle time between a worker's requests, so give each request to the
idle worker that has waited longest (first in, first out). At full load it
adds no throughput, and each idle worker holds one restored instance. A
restore now takes about 0.8 ms on CPython, so it saves less than it once did.

When many workers allocate memory at the same time, a larger segment cache
halves the cost of new memory:

```sh
erl +MMmcs 30 +MMamcbf 1000000 ...
```

Expect a few per cent end to end at most. It also keeps freed runner heaps,
so with heap floors it raises RSS: read the section above first.

## Stop compiling the same Python on every request

If a CPython worker always runs the same code and only the context changes,
give that code to the worker as `entry` instead of sending it as `source`. It
then runs once, at the capture, and each request calls a function already in
the image: the guest's call went from about 40 ms to 2 ms.
[Python](python.md) shows how.

## What this project has not measured

There is no measurement in this project for allocator flags other than the
segment cache above, scheduler binding (`+sbt`), scheduler counts, or dirty
schedulers, so this page gives no advice about them. If you measure any of
them, add the numbers to `test/audit/PERF.md`.

## Read this next

[Snapshots](snapshots.md), then [The compiled tier](compiled-tier.md).
