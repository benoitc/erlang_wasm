#!/usr/bin/env bash
# Build wasmtime's native WASI 0.2 and 0.3 test programs (the p2_* and p3_* components)
# for the interop track (test/wasm_wasi2_p2_SUITE). These are wasmtime's own
# `test-programs`, authored against WASI 0.2 directly (no preview1 adapter), each
# a self-asserting command component: exit 0 on success, trap or non-zero on
# failure.
#
# They are NOT vendored: at ~7.6 MB each in wasmtime's debug profile they are far
# too large to commit, so like the upstream test suites (see `make suites`) they
# are built on demand and the suite skips when they are absent. This clones
# wasmtime at a pinned tag, lets its `test-programs-artifacts` crate compile and
# componentize every program (to wasm32-wasip1, then the command/reactor/proxy
# adapters via wit-component), then strips each command component (7.6 MB -> ~115
# KB) into test/fixtures/wasmtime-p2/.
#
# Needs rustup's wasm32-wasip1 target, cargo, and wasm-tools. The p2_cli_serve_*
# reactors go in a separate `-serve` dir (served through run_serve by
# wasm_wasi2_serve_SUITE, not run as commands); the p2_api_* and p2_tls_* proxy/tls
# programs are still left out.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"

tag="v48.0.1"
src="${WASMTIME_P2_SRC:-$here/.wasmtime-src}"
dest="$here/test/fixtures/wasmtime-p2"

command -v cargo >/dev/null      || { echo "cargo not found" >&2; exit 1; }
command -v wasm-tools >/dev/null || { echo "wasm-tools not found" >&2; exit 1; }
rustup target add wasm32-wasip1 >/dev/null 2>&1 || true

# A checkout left at another tag would build other programs than the ones
# this tag names, so it is checked, and moved when it is unchanged.
mkdir -p "$src"
"$here/scripts/checkout-pin.sh" "$src/wasmtime" \
    https://github.com/bytecodealliance/wasmtime.git "$tag"

cd "$src/wasmtime"
pkg="$(grep -m1 '^name' crates/test-programs/artifacts/Cargo.toml \
         | sed 's/.*= *"//; s/"//')"
echo "building $pkg (compiles + componentizes every test program)"
cargo build -p "$pkg"

out="$(find target -type d -path '*wasm32-wasip1*' -name debug \
         -exec test -e '{}/p2_random.component.wasm' ';' -print | head -1)"
[ -n "$out" ] || { echo "no componentized p2_* output found" >&2; exit 1; }

# Command programs (exit-0 oracles) go in $dest, driven by wasm_wasi2_p2_SUITE via
# run_command. The reactor serve programs export wasi:http/incoming-handler and are
# served, not run, so they go in a separate dir the command runner never globs;
# wasm_wasi2_serve_SUITE drives them through wasi_preview2:run_serve.
serve_dest="$dest-serve"
mkdir -p "$dest" "$serve_dest"
n=0
s=0
for f in "$out"/p2_*.component.wasm; do
  base="$(basename "$f")"
  case "$base" in
    p2_cli_serve_*)
      wasm-tools strip "$f" -o "$serve_dest/$base"
      s=$((s + 1))
      continue ;;
    p2_api_*|p2_tls_*) continue ;;  # proxy/tls: not yet driven
  esac
  wasm-tools strip "$f" -o "$dest/$base"
  n=$((n + 1))
done
echo "built $n command components into $dest ($(du -sh "$dest" | cut -f1))"

# wasmtime's wasi:config program, a command that reads the config store. It
# needs a grant, so wasm_wasi2_config_SUITE runs it, not the p2 runner, which
# takes only p2_* files.
wasm-tools strip "$out/config_get.component.wasm" \
    -o "$dest/config_get.component.wasm"
echo "built $s serve reactors into $serve_dest ($(du -sh "$serve_dest" | cut -f1))"

# The same build makes wasmtime's WASI 0.3 programs (p3_*), driven by
# wasm_wasi3_p3_SUITE. Commands, the outbound HTTP ones included, run through
# run_command; the handlers (p3_cli_serve_* and the p3_http_* services) are served.
dest3="$here/test/fixtures/wasmtime-p3"
serve3="$dest3-serve"
mkdir -p "$dest3" "$serve3"
n3=0
s3=0
for f in "$out"/p3_*.component.wasm; do
  base="$(basename "$f")"
  case "$base" in
    p3_cli_serve_*|p3_http_echo*|p3_http_middleware*|p3_http_proxy*|p3_http_forbidden_headers*)
      wasm-tools strip "$f" -o "$serve3/$base"
      s3=$((s3 + 1))
      continue ;;
    p3_api_*|p3_tls_*) continue ;;  # proxy/tls: not yet driven
  esac
  wasm-tools strip "$f" -o "$dest3/$base"
  n3=$((n3 + 1))
done
echo "built $n3 WASI 0.3 commands into $dest3, $s3 services into $serve3"

# The same build makes wasmtime's wasi-nn programs. The nn_wit_* ones import
# `wasi:nn` as a component does; wasm_wasi2_nn_wasmtime_SUITE runs them against
# a backend that runs no model. The nn_witx_* ones use the older core-module
# form of the interface, which this runtime does not serve.
destnn="$here/test/fixtures/wasmtime-nn"
mkdir -p "$destnn"
nnn=0
for f in "$out"/nn_wit_*.component.wasm; do
  wasm-tools strip "$f" -o "$destnn/$(basename "$f")"
  nnn=$((nnn + 1))
done
echo "built $nnn wasi-nn programs into $destnn"

# The middleware programs import wasi:http/handler; wasmtime's tests compose
# each with the echo handler before serving it, and so does this. `compose'
# names the dependency after the file, which must be kebab case.
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cp "$serve3/p3_http_echo.component.wasm" "$work/echo.wasm"
cp "$serve3/p3_http_middleware.component.wasm" "$work/middleware.wasm"
cp "$serve3/p3_http_middleware_with_chain.component.wasm" "$work/chain.wasm"
cat > "$work/chain.yml" <<'YML'
dependencies:
  local:local/chain-http:
    path: echo.wasm
instantiations:
  root:
    dependency: local:local/chain-http
    arguments:
      local:local/chain-http:
        instance: local:local/chain-http
        export: wasi:http/handler@0.3.0
YML
(cd "$work" &&
   wasm-tools compose middleware.wasm -d echo.wasm -o composed.wasm 2>/dev/null &&
   wasm-tools compose chain.wasm -c chain.yml -o chain-composed.wasm 2>/dev/null)
cp "$work/composed.wasm" "$serve3/p3_http_middleware_composed.component.wasm"
cp "$work/chain-composed.wasm" \
   "$serve3/p3_http_middleware_with_chain_composed.component.wasm"
echo "composed the two middleware programs with the echo handler into $serve3"
