# Native restore and script workers: gates

Written before any timed run, on 2026-12-12, and not moved after.

## What is measured

A restored `wasm_python` reactor worker, `py_reactor.wasm` (sha256
`a4dcd239...3564`), on the Mac mini, on the `native-restore` tree at
`f7625384`. The default path is also timed against `main` at `7c8783f5`
(R-B only).

The arms, all one `wasm_script_worker` each, with `capture_timeout` 600 s,
`capture_min_heap_words` 2,000,000 and `wasm_python:limits()` with
`max_heap_words` 33,554,432:

| arm | what it is |
| --- | --- |
| W | today's best: the default memory kind and the compiled tier, `compile => true`, `fuel => infinity`, with a unit preloaded that was built on this tree from the since-mark list of `raw/inferred-profiles/cpython-mark/sets/` (`handle-mark.hot`, `entry-mark.hot`) |
| N | `execution => native`, the same limits without `compile` |
| NC | `memory => native` with W's limits and a unit built from the same list for a native memory 0 |

Every arm uses the adapter's own runner floor (1,500,000 words for W and NC,
1,000,000 for N) except F-0.

The requests are those of the earlier CPython unit measurement
(`raw/inferred-profiles/cpython-mark/timed.escript`): through `handle()`, a
source that imports `json` and groups and serialises 200 dictionaries; with
a fixed entry, the same work in a function set at capture.

## How a run is made

- One fresh emulator per run, `escript nr.escript ...`.
- **warm**: the worker starts from an image filed once in setup (asserted:
  the image file is not rewritten, so the start was a read). 20 requests,
  then 50 timed with `timer:tc` around `wasm_script_worker:run/2`; the number
  is their median. With `restore_ahead => true` each timed request waits,
  untimed, until the ahead runner holds its instance.
- **cold**: an empty snapshot directory. Timed from before
  `wasm:load_file/1` to the first answer: the module load, W's and NC's unit
  preload, `start_link/2` (the capture, lowering for N), the first `handle()`
  request. Asserted: one image filed.
- **restore**: the worker's own image, capability and limits, read once with
  `sys:get_state/1`; in a process with the runner's heap floor, 5 untimed then
  20 timed `wasm:restore/3`, each followed by `wasm:destroy/1` timed apart;
  then 8 restored instances held at once, with the node's pages and the
  emulator's resident size read before and after.
- **Proof, every warm and cold run**, over the timed requests: W and NC enter
  generated code on every request (`wasm_jit:counts()` `entered` at least
  50) and compile nothing (`compiled` 0); N starts the engine on every
  request (`wasm_mem_nif:vm_start/8` at least 50) and enters no generated
  code; N and NC make a native memory for every request
  (`wasm_mem_nif:new/2` at least 50), W none; W starts the engine 0 times.
  Every answer is checked against the first one. A run that fails its proof
  is not a sample and stops the set.

## The protocol

`docs/contributing/measuring.md`. A run counts if the 5-minute load average
was under 4.5 when it started and under 8 when it ended; otherwise its pair
is redone, at most six times. Pairs alternate the two orderings (base first,
change first), six of each unless said otherwise. A pair's ratio is the
change's number over the base's; a set's result in an ordering is the median
of its six paired ratios. Each gate's nulls run before it. A null passes
when its median is within [0.95, 1.05] in each ordering and neither side is
bimodal; a set whose null fails is run again, at most three times, and three
failures make the gate inconclusive.

## Gates

| gate | measure | base, change | pass |
| --- | --- | --- | --- |
| null | warm `handle()` | W, W and N, N | each within [0.95, 1.05], both orderings |
| null | warm fixed entry | W, W and N, N | each within [0.95, 1.05], both orderings |
| null | cold to first answer | W, W and N, N | each within [0.95, 1.05], both orderings |
| G-H | warm `handle()` request | W, N | at most 1.00 in both orderings |
| G-L | warm fixed-entry request | W, N | at most 1.05 in both orderings |
| G-F | cold start to first answer | W, N | at most 0.50 in both orderings |

## Reported, no gate

| id | measure | base, change | pairs |
| --- | --- | --- | --- |
| R-A | warm fixed-entry request with `restore_ahead => true` | W, N | 6 per ordering |
| G-R | restore alone and destroy, median of 20; node pages and resident size per held instance | W, N | 3 per ordering |
| R-B | restore alone on the default kind, `main` over this tree | W on `7c8783f5`, W on `f7625384` | 3 per ordering |
| NC | warm `handle()` and fixed-entry requests | W, NC | 3 per ordering |
| F-0 | warm `handle()` with `runner_min_heap_words => 0` | N, N with 0 | 3 per ordering |
| QJS | `qjs_reactor.wasm` (copied to the mini from the maintainer's fixtures), the stock `reactorlib` request: warm, and cold to first answer | W with a unit of what its requests run since a mark, N | 3 per ordering |
