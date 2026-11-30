#!/usr/bin/env bash
# Build test/fixtures/go/calculator.component.wasm with Go's own toolchain: a
# wasip1 reactor (-buildmode=c-shared) whose exports are written with
# //go:wasmexport, its world embedded by wasm-tools, and wasmtime 48.0.1's
# preview 1 reactor adapter making it a WASI 0.2 component.
#
# Requires Go 1.27.3 and wasm-tools on the PATH. The artefact is not
# committed: Go's runtime makes it about 1.9 MB. CI's Integration job builds
# it, and wasm_go_SUITE skips without it elsewhere.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/test/fixtures/go"
ADAPTER="$ROOT/test/fixtures/component/wasi_snapshot_preview1.reactor.wasm"
ADAPTER_SHA256="0baeb0a94aa242dba0403ef5656d6fe7ac7daf78db99e887a76d3a056bcbe4df"
want="go1.27.3"
command -v go >/dev/null || { echo "go not found" >&2; exit 1; }
got="$(go env GOVERSION)"
[ "$got" = "$want" ] || { echo "$got, want $want" >&2; exit 1; }
if command -v shasum >/dev/null 2>&1; then
    sum="$(shasum -a 256 "$ADAPTER" | cut -d' ' -f1)"
else
    sum="$(sha256sum "$ADAPTER" | cut -d' ' -f1)"
fi
[ "$sum" = "$ADAPTER_SHA256" ] || { echo "the reactor adapter is not the pinned one" >&2; exit 1; }
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
(cd "$SRC" && GOOS=wasip1 GOARCH=wasm go build -trimpath -buildvcs=false \
    -buildmode=c-shared -o "$tmp/core.wasm" .)
wasm-tools component embed "$SRC/wit" --world calculator "$tmp/core.wasm" \
    -o "$tmp/embedded.wasm"
wasm-tools component new "$tmp/embedded.wasm" \
    --adapt "wasi_snapshot_preview1=$ADAPTER" -o "$SRC/calculator.component.wasm"
wasm-tools validate --features all "$SRC/calculator.component.wasm"
echo "built $(wc -c < "$SRC/calculator.component.wasm") bytes"
