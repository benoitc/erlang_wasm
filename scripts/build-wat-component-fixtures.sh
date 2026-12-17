#!/usr/bin/env bash
# Build the hand-written component fixtures listed below from their component
# text: test/fixtures/component/<dir>/<name>.wat becomes
# test/fixtures/component/<name>.component.wasm, committed beside the others.
# The other directories there with .wat files are built by their own suites.
# It also converts wasmtime's test scripts for the component threading
# built-ins into test/fixtures/component/wast-threading/: one JSON command list
# per script and a binary per component, read by wasm_component_wast_SUITE.
# They come from the wasmtime checkout scripts/build-wasmtime-p2.sh makes, at
# the tag it pins.
# Needs wasm-tools.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
dir="$here/test/fixtures/component"
for src in asyncabi/asyncabi wasi3keys/wasi3keys wasi3keys/asyncping \
           asynctasks/asynctasks composedasync/composedasync \
           ifaceexports/ifaceexports asynclifts/asynclifts \
           composedfunc/composedfunc threadleft/threadleft \
           forwardref/forwardref restore-tables/restore-tables resinit/resinit \
           stdioinit/stdioinit latedtor/latedtor \
           syncrun/syncrun coopthreads/coopthreads choosepath/choosepath \
           tworesinit/tworesinit samecore/samecore \
           composedpaths/composedpaths maptype/maptype attrs/attrs \
           attrs/attrslinked attrs/attrsid; do
  out="$dir/$(basename "$src").component.wasm"
  wasm-tools parse "$dir/$src.wat" -o "$out"
  wasm-tools validate --features all "$out"
done

# Maps that break the map rules, for wasm_component_map_SUITE. Not validated:
# the specification refuses them, wasm-tools 1.256 does not yet.
for bad in badkey badvalue; do
  wasm-tools parse "$dir/maptype/$bad.wat" -o "$dir/maptype_$bad.component.wasm"
done
# Names whose `implements' the specification refuses, for
# wasm_component_attrs_SUITE. Not validated: they are invalid on purpose.
for bad in badfunc badiface; do
  wasm-tools parse "$dir/attrs/$bad.wat" -o "$dir/attrs_$bad.component.wasm"
done
# The forwards: written with placeholder built-ins, then rewritten. The
# validator does not know the forwards yet, so this one is not validated.
# Deliberately invalid: a lift whose declared type does not match its core
# function, which wasm-tools validate refuses as it should. Parsed only.
wasm-tools parse "$dir/latelift/latelift.wat" -o "$dir/latelift.component.wasm"

wasm-tools parse "$dir/asyncforward/asyncforward.wat" -o "$dir/asyncforward.component.wasm"
"$here/scripts/forward-opcodes.escript" "$dir/asyncforward.component.wasm"

# The actor fixture: a core module in text and the world it implements, made
# a component the way a guest toolchain does, by embedding the world and
# wrapping the core.
tmp="$(mktemp -d)"
wasm-tools component embed "$dir/actor/actor.wit" --world fixture \
  "$dir/actor/actor.wat" -o "$tmp/actor.core.wasm"
wasm-tools component new "$tmp/actor.core.wasm" -o "$dir/actor.component.wasm"
wasm-tools validate --features all "$dir/actor.component.wasm"

# The reactorinit fixture, made the same way: the core exports `_initialize',
# so `component new' adds the core whose start function calls it.
wasm-tools component embed "$dir/reactorinit/reactorinit.wit" --world fixture \
  "$dir/reactorinit/reactorinit.wat" -o "$tmp/reactorinit.core.wasm"
wasm-tools component new "$tmp/reactorinit.core.wasm" \
  -o "$dir/reactorinit.component.wasm"
wasm-tools validate --features all "$dir/reactorinit.component.wasm"

# The configget fixture: a core that imports wasi:config/store, against the
# world in configget/wit, whose deps hold wasmtime 48's copy of the interface.
wasm-tools component embed "$dir/configget/wit" --world fixture \
  "$dir/configget/configget.wat" -o "$tmp/configget.core.wasm"
wasm-tools component new "$tmp/configget.core.wasm" \
  -o "$dir/configget.component.wasm"
wasm-tools validate --features all "$dir/configget.component.wasm"
rm -rf "$tmp"

tag="$(sed -n 's/^tag="\(.*\)"$/\1/p' "$here/scripts/build-wasmtime-p2.sh")"
wasmtime="${WASMTIME_P2_SRC:-$here/.wasmtime-src}/wasmtime"
test "$(git -C "$wasmtime" describe --tags)" = "$tag"
scripts="$wasmtime/tests/misc_testsuite/component-model-threading"
wast="$dir/wast-threading"
rm -rf "$wast"
mkdir -p "$wast"
for src in "$scripts"/*.wast; do
  name="$(basename "$src" .wast)"
  wasm-tools json-from-wast "$src" -o "$wast/$name.json" --wasm-dir "$wast"
  # The source path is the builder's; keep only the script's name.
  sed -i.bak "s|\"source_filename\": \"[^\"]*\"|\"source_filename\": \"$name.wast\"|" \
    "$wast/$name.json"
  rm "$wast/$name.json.bak"
done
