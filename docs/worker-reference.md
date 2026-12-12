# Worker configuration

This page lists every setting the workers take, with its default and what
it limits. Look here when a guide names a setting, and before you go to
production: you can only change a default that you know about.

Words used below: the **guardian** is the process that owns one request's
deadline and files; the **reaper** is the one process per node that cleans
up after requests; an **image** is a saved copy of a guest after start-up,
which each request restores. [Worker internals](worker-internals.md)
describes them.

## Per request, in the `limits` map

The `limits` map you pass to `wasm_script_worker:start_link/2` is merged
over `wasm_limits:untrusted/0`. So every limit of that preset still applies,
unless you change it:

| setting | default | what it limits |
| --- | ---: | --- |
| `timeout` | 5 s | one request, wall clock, enforced by the guardian |
| `max_output_bytes` | 1 MiB | stdout and stderr, each separately; also accepts `#{stdout := N, stderr := M}` |
| `max_result_bytes` | 1 MiB | the dedicated result channel |
| `max_combined_bytes` | 1 MiB | stdout **and** the result together, on `script_v1.combined`, where they share one descriptor |
| `max_request_bytes` | 1 MiB | the source plus the encoded context |
| `max_staged_bytes` | 8 MiB | everything the adapter stages, across all mounts |
| `max_staged_files` | 64 | how many files it stages |

An interpreter needs several of these raised. Raise them yourself: an
adapter never raises one for you. [Python](python.md) lists the four that
CPython needs, with the measured values.

`max_heap_words` in a limits map is applied by the process that owns the
instance, when it starts the request's runner (the process that runs the
request). A direct `wasm:call/3` does not apply it, even if you pass the
key. A component guest's threads, and the stackful tasks of a component
called by another, run in processes of their own that take the runner's
heap floor and ceiling, so the same limit bounds each of them.

## Per worker, in the options map

| setting | default | what it controls |
| --- | ---: | --- |
| `root` | `scratch` | which of the reaper's roots the worker's request directories go under |
| `trusted` | `false` | whether a `mode => write` mount is allowed at all |
| `artifact_timeout` | 30 s | loading the guest's module and files with the adapter's `artifact/1`, at `start_link/2`. A load that has not finished by then is stopped and the start fails with a `timeout` worker error. `infinity` waits for ever |
| `capture_timeout` | 60 s | one snapshot capture and its hooks, at `start_link/2`, and nothing before it. CPython needs about 90 s and so must raise it |
| `runner_min_heap_words` | the adapter's | a heap floor for each request's runner: 200,000 words for `wasm_lua` and `wasm_javascript`, 1,500,000 for `wasm_python` on the compiled tier and 1,000,000 on the interpreter, none for an adapter without `defaults/1`. `0` turns it off; see [How a heap floor works](tuning.md#how-a-heap-floor-works) |
| `capture_min_heap_words` | the adapter's | the same, for the process that captures the snapshot. No shipped adapter sets one; see [How a heap floor works](tuning.md#how-a-heap-floor-works) |
| `restore_ahead` | `false` | restore the next request's instance while the worker waits; see [Restore the next instance ahead](scripting.md#restore-the-next-instance-ahead). Needs a snapshot capability and imports that are all functions. Each idle worker holds one restored instance: its page table (a list of the image's pages it reads), not a copy of the image. On a native memory, with `execution` or `memory` set to `native`, it is a copy |
| `compiled` | `false` | `true` runs requests in the compiled tier: it sets `fuel => infinity`, `compile => true`, `compile_after => 1` and `compile_quality => baseline` under your own `limits`. Only the deadline stops a runaway; see [Hosting scripting languages](scripting.md) |
| `execution` | `erlang` | `native` runs the capture and every request in the native engine, on a native memory 0; it wins over an `execution` in `limits`. Each live instance is then a copy of the image's pages that hold data, charged all its pages; see [Run requests in the native engine](scripting.md#run-requests-in-the-native-engine) |
| `memory` | `words64` | the kind of memory 0 for the capture and every request. `native` gives each request's instance a copy of the image's pages that hold data, charged all its pages, under the interpreter or the compiled tier |

`start_link/2,3` refuses to start in these cases:

- a `root` the reaper does not have: `{error, {unknown_root, Root, Known}}`;
- `compiled => true` with a finite `fuel` in `limits`:
  `{error, {bad_option, compiled, #{fuel => N}}}`;
- `compiled => true` with `execution => native`, given at the top or in
  `limits`: `{error, {bad_option, compiled, #{execution => native}}}`;
- an `execution` other than `erlang` or `native`:
  `{error, {bad_option, execution, Value}}`;
- a `memory` other than `words64` or `native`:
  `{error, {bad_option, memory, Value}}`, and `memory => words64` with
  `execution => native`:
  `{error, {bad_option, memory, #{execution => native}}}`;
- `execution => native` on a node without the engine: a runtime worker
  error whose context holds the `native_unavailable` error;

### One image for a pool

Workers started with the same adapter and equal options share one image: a
worker whose artifact gives the same store key as a live worker's holds that
worker's image instead of loading or capturing its own. Workers that start
while the first one loads or captures wait for it, at most `capture_timeout`
and 30 seconds, then capture their own. The image is freed with the last
worker that holds it. See [Run a pool from one
image](scripting.md#run-a-pool-from-one-image).

## Per node, for the reaper

The reaper cleans up after each request, once the request has been
answered. Configure it in the `wasm` application environment:

| setting | default | what it controls |
| --- | ---: | --- |
| `scratch_roots` | unset | the directories for request files, as `#{RootId => Dir}`. If set, the reaper starts with the application and cleans up what a crashed node left. If unset, it uses a directory that only this node uses, removed at a clean shutdown. Only one node may use each directory |
| `reaper_options` | `#{}` | the settings below, as a map; an unknown key, or a value outside what the setting takes, refuses the start |

Inside `reaper_options`:

| setting | default | what it limits |
| --- | ---: | --- |
| `max_cleanup_jobs` | 8 | cleanup jobs running at once |
| `cleanup_queue_len` | 256 | jobs waiting. With `max_cleanup_jobs`, this sets how many requests the reaper accepts (**admission**) |
| `cleanup_retries` | 3 | attempts after the first failure |
| `cleanup_backoff` | 1 s, 4 s, 16 s | between those attempts |
| `cleanup_timeout` | 30 s | **one callback**, not one job |
| `cleanup_job_deadline` | 120 s | the whole job, every callback and action together |
| `max_cleanup_actions` | 64 | actions an adapter may register per request |
| `max_cleanup_operations_per_request` | 256 | cleanup operations (register, withdraw, transfer) one request may run |

Every count and time is an integer. `cleanup_queue_len` and
`cleanup_retries` may be 0; every other count and time must be at least 1;
`cleanup_backoff` is a list of at least one time, each 0 or more. Anything
else refuses the reaper's start with `{bad_reaper_option, Key, Value}`.
`max_cleanup_jobs` and `cleanup_queue_len` also size the cleanup manager,
which runs on every node, so a bad value of either refuses the `wasm`
application's start even with no `scratch_roots`: `max_cleanup_jobs => 0`,
accepted before, made every bounded cleanup action wait for ever.

The last three are separate limits on purpose. Without them, a job with
eight actions and a `cleanup/1` could use nine callback timeouts, and an
adapter stuck in a loop could register actions until the reaper ran out of
memory.

When the reaper holds `max_cleanup_jobs + cleanup_queue_len` requests,
`submit` returns `{error, #{kind => cleanup_saturated}}`. You can retry it
later. This is better than a leak you cannot see.
`wasm_script_worker:cleanup_stats/0` shows how close you are to the limit.

## Node-wide

The other settings of the `wasm` application environment, such as
`worker_timeout`, `snapshot_storage`, `snapshot_dir` and its limits,
`code_cache_dir` and `page_limit`, are in
[Configuration](configuration.md#the-application-environment), each with its
default and the page that explains it.

## Read this next

[Tuning](tuning.md).
