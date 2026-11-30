#!/usr/bin/env bash
# Rebuild test/fixtures/tinygo/calculator.component.wasm from calculator.go.
#
# Requires TinyGo 0.44.0 and wasm-tools on the PATH; TinyGo calls wasm-tools
# to make the component. The WASI WIT comes from TinyGo's own install, at the
# version its runtime imports.
#
# Dev-time only. The artefact is committed so wasm_tinygo_SUITE runs without
# TinyGo present.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/test/fixtures/tinygo"
want="0.44.0"
command -v tinygo >/dev/null || { echo "tinygo not found" >&2; exit 1; }
got="$(tinygo version | awk '{print $3}')"
[ "$got" = "$want" ] || { echo "tinygo $got, want $want" >&2; exit 1; }
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cp -R "$SRC/." "$tmp/"
mkdir -p "$tmp/wit/deps/cli"
cli="$(tinygo env TINYGOROOT)/lib/wasi-cli/wit"
cp -R "$cli/deps/." "$tmp/wit/deps/"
cp "$cli"/*.wit "$tmp/wit/deps/cli/"
rm -f "$tmp/wit/deps/cli/command.wit"
(cd "$tmp" && tinygo build -target=wasip2 -no-debug \
    --wit-package ./wit --wit-world calculator \
    -o "$SRC/calculator.component.wasm" .)
wasm-tools validate --features all "$SRC/calculator.component.wasm"
echo "built $(wc -c < "$SRC/calculator.component.wasm") bytes"
