#!/bin/sh
# Run in the repo root, with the change checked out and a fresh output dir.
set -eu
out=$1
raw=test/audit/raw/load-peak
base=9079075
rebar3 compile
mkdir -p "$out/base/wasm/ebin" "$out/base/src" "$out/body/ebin" \
         "$out/cap/ebin" "$out/both/ebin"
cp -R _build/default/lib/wasm/ebin/. "$out/base/wasm/ebin"
ln -s "$PWD/priv" "$out/base/wasm/priv"
for mod in wasm wasm_decode
do
    git show "$base:src/$mod.erl" > "$out/base/src/$mod.erl"
    cp "_build/default/lib/wasm/ebin/$mod.beam" "$out/both/ebin"
done
erlc +debug_info -I include -o "$out/base/wasm/ebin" "$out"/base/src/*.erl

# Each standalone build overrides only the BEAM files its change touches.
sed 's/min(byte_size(Bin) \* 2, 1_048_576)/byte_size(Bin) * 2/' \
    src/wasm.erl > "$out/body/wasm.erl"
erlc +debug_info -I include -o "$out/body/ebin" "$out/body/wasm.erl"
cp "$out/both/ebin/wasm_decode.beam" "$out/body/ebin"
sed 's/min_heap_size, Bytes \* 2/min_heap_size, min(Bytes * 2, 1048576)/' \
    "$out/base/src/wasm.erl" > "$out/cap/wasm.erl"
erlc +debug_info -I include -o "$out/cap/ebin" "$out/cap/wasm.erl"
erlc -o "$out" "$raw/load_peak.erl"
