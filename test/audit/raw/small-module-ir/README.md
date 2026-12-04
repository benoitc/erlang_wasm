# Small modules in fresh request processes

Apple M5 Pro Mac mini (Mac17,16), macOS 27.0.1 (26A434), OTP 29.1.3,
four schedulers. The parent was 24b49d5. The loader, imports and module
cache are real. Two synthetic modules have 25 and 200 defined functions
with 16 additions each. The single exported function returns its input.
The Rust calculator and data_transform fixtures ran through wasm_tools
v0.3.0 (102c91a), using its own fresh-process request boundary. The
fixture SHA-256 digests begin d229d0a3e917 and 32ea34b13a85 respectively.

[Measurement record](../../PERF.md#sharing-a-small-modules-lowered-functions),
[gates](gates.md), [individual launches](pairs.jsonl). Each launch takes
the median of 2,000 calls after 300 warm-ups. Cold load and first request
use medians of 31 cache misses after three warm-ups. The node stays up
while a module is repeatedly unloaded and loaded. The load measurement
therefore includes any effects of a preceding eviction. A component call
checks the returned sum or normalized name. Each core request verifies
its answer and destroys its instance before replying.

Raw times are nanoseconds. The cache reports the module's charge (`bytes`)
and serialized size of separately published bodies (`ir`). `loaded` and
`used` are increases in node-wide persistent_term memory in bytes after
load and after use. This counts actual allocation for separate keys too.
The final resident sizes were invariant across launches.

## Choosing the representation

| 25 / 200 functions | Publish at load | Publish on first use |
| --- | ---: | ---: |
| Warm request, µs | 5.25 / 5.58 | 6.08 / 5.58 |
| First request, µs | 15.69 / 16.81 | 213.67 / 410.04 |
| Persistent-term bytes after use | 64,056 / 505,056 | 119,816 / 950,016 |

The first-use prototype passes a publication callback with the cached
context. The first instance publishes its function table through the
existing once-per-fusion-setting publisher. This keeps unused modules
smaller but writes an extra key. Source and validation terms can share
inside one persistent term. References to the same terms are copied
when the table is published separately. This prototype's additional
bytes also sit outside the main module budget. The selected design
publishes the fused table in the original, budgeted module entry.

`base` compares the parent to itself. `eager` and `first` compare the
two prototypes to the parent. `final` repeats the selected design with
the offline compiler's deferred view preserved. The final change in
cold load time was 1.067 / 1.138 for 25 functions and 1.219 / 1.208 for
200 in AB / BA order. Load plus first request paid back in at most 1.42
subsequent requests across those four median comparisons. The first-use
prototype took 13.70 / 14.09 subsequent requests on the smaller fixture.

## Baseline controls and verification

All three base/base controls met the paired ratio limits for each warm
request. The calculator had a second, smaller cluster around 208 to
211 µs alongside its usual 189 to 193 µs. It persisted across all
three sets. The measuring protocol consequently leaves the calculator
speed comparison inconclusive. The two core fixtures and data_transform
passed their controls. The largest five-minute load average in the repeat
controls was 1.31. All baseline samples, including one data_transform
outlier above 1 ms, are retained in the raw rows.

The freshness regression counted two calls to wasm_instance:ir/2 on the
parent when the third process instantiated a one-function module. The
final code counted zero, with the private function cache empty. The
unfused control checked the actual instructions, and an inline module
proved the trace could detect lowering. The final Mac mini run passed all
116 cases in the module cache, annotation, precompile and JIT lifetime
suites. An earlier run under the shared temporary directory failed six
disk-cache assertions. Running with the same code and a private log
directory under the user's home passed all six.

## Reproduce

Use separate built parent and feature checkouts. Point TOOLS at a built
wasm_tools 0.3.0 checkout with the Rust fixtures. Run from a new directory.
The shared runtime directory contains the parent release. The other
directories override only the modules that differ from that release.

```sh
RAW="$FEATURE/test/audit/raw/small-module-ir"
mkdir -p runtime base final drivers wasm_tools/ebin fixtures first src
for app in h1 h2 wasm; do
    ln -s "$BASE/_build/default/lib/$app" "runtime/$app"
done
cp "$BASE/_build/default/lib/wasm/ebin/wasm_instance.beam" base/
cp "$FEATURE/_build/default/lib/wasm/ebin/wasm_instance.beam" final/
cp "$TOOLS/_build/default/lib/wasm_tools/ebin/"* wasm_tools/ebin/
cp "$TOOLS/test/fixtures/component/calculator.component.wasm" fixtures/
cp "$TOOLS/test/fixtures/component/data_transform.component.wasm" fixtures/
erlc -o drivers "$RAW/smallir.erl" "$BASE/test/support/wasm_asm.erl"
cp "$BASE/src/wasm_instance.erl" "$BASE/src/wasm_module_cache.erl" src/
git apply --unidiff-zero "$RAW/first-use.diff"
erlc +debug_info -I "$BASE/include" -o first src/*.erl
python3 "$RAW/pairs.py" base final first > pairs.jsonl
python3 "$RAW/summary.py" pairs.jsonl
```

[Fresh-process driver](smallir.erl), [paired runner](pairs.py),
[summary](summary.py), [first-use prototype against the parent](first-use.diff).
