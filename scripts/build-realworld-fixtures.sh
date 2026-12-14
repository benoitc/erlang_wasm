#!/usr/bin/env bash
# Build the real-world fixtures `bench/paths/realworld.erl' runs, into
# test/fixtures/realworld/, which git ignores.
#
#   markdown.wasm     pulldown-cmark 0.13.6's command (MIT): Markdown on
#                     standard input, HTML on standard output
#   jaq.wasm          jaq 3.2.0's command (MIT), without its C allocator: a
#                     JSON query, the filter as an argument
#   blake3.wasm       BLAKE3 1.8.9 (CC0-1.0 or Apache-2.0) of standard input,
#   blake3-simd.wasm  from bench/realworld/blake3/, scalar and with 128-bit
#                     SIMD
#
# Each is built from crates.io at a pinned version with its own lock file
# (`--locked'), so the same source gives the same program. Needs Rust with
#   rustup target add wasm32-wasip1
# and wasm-tools to strip the result. A few minutes; not run by CI.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/test/fixtures/realworld"
[ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"
command -v cargo >/dev/null || { echo "cargo not found" >&2; exit 1; }
command -v wasm-tools >/dev/null || { echo "wasm-tools not found" >&2; exit 1; }
mkdir -p "$OUT"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

install() { # crate version bin name [cargo flags]
    local crate=$1 version=$2 bin=$3 name=$4
    shift 4
    cargo install --quiet --root "$WORK/$name" --target wasm32-wasip1 \
        --locked "$@" "$crate@$version"
    wasm-tools strip "$WORK/$name/bin/$bin.wasm" -o "$OUT/$name.wasm"
}

install pulldown-cmark 0.13.6 pulldown-cmark markdown
install jaq 3.2.0 jaq jaq --no-default-features

B3="$ROOT/bench/realworld/blake3"
( cd "$B3"
  cargo build --quiet --release --locked --target wasm32-wasip1 \
      --target-dir "$WORK/b3"
  wasm-tools strip "$WORK/b3/wasm32-wasip1/release/realworld-blake3.wasm" \
      -o "$OUT/blake3.wasm"
  RUSTFLAGS="-C target-feature=+simd128" \
      cargo build --quiet --release --locked --target wasm32-wasip1 \
      --features simd --target-dir "$WORK/b3simd"
  wasm-tools strip \
      "$WORK/b3simd/wasm32-wasip1/release/realworld-blake3.wasm" \
      -o "$OUT/blake3-simd.wasm" )

for f in "$OUT"/*.wasm; do
    printf '%-18s %9d bytes\n' "$(basename "$f")" "$(wc -c < "$f")"
done
