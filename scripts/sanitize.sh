#!/usr/bin/env bash
# Run suites with the NIFs under AddressSanitizer, or another sanitizer, in a
# Linux container.
#
#   ./scripts/sanitize.sh                      # the NIF and engine suites
#   ./scripts/sanitize.sh test/wasi_SUITE      # any suites, comma-separated
#   WASM_SANITIZER=undefined ./scripts/sanitize.sh   # the undefined one
#
# A container rather than the host because a sanitizer has to be in the process
# before anything it watches, and only Linux lets you arrange that without
# rebuilding the emulator: LD_PRELOAD survives the exec from `erl` to the
# emulator there, and on macOS it does not.
#
# ThreadSanitizer is not offered here. Preloading it segfaults the emulator,
# because unlike AddressSanitizer it needs the whole program instrumented. That
# means an emulator built with it, which is a much longer road; see the
# sanitizer section of `docs/wasi.md`.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NIF_SUITES=test/wasi_nif_SUITE,test/wasm_native_memory_SUITE
NIF_SUITES=$NIF_SUITES,test/wasi_file_stream_SUITE,test/wasi_dir_entries_SUITE
NIF_SUITES=$NIF_SUITES,test/wasi_p1_iovec_SUITE
ENGINE_SUITES=test/wasm_vm_SUITE,test/wasm_vm_prop_SUITE
SUITE="${1:-$NIF_SUITES,$ENGINE_SUITES}"
SAN="${WASM_SANITIZER:-address}"
IMAGE="${WASM_SANITIZE_IMAGE:-erlang:29}"

command -v docker >/dev/null || { echo "sanitize: docker not found"; exit 1; }

# Copied in rather than mounted: the build is a different architecture and a
# different object format from whatever is in the host's `_build`.
docker run --rm -e SAN="$SAN" -e WASM_VM_MUTANTS \
  -v "$ROOT":/src:ro -w /w "$IMAGE" bash -lc '
  set -e
  mkdir -p /w && cp -a /src/. /w/ && cd /w
  rm -rf _build priv/*.so priv/*.dSYM
  # Kept for the test run as well: `rebar3 ct` recompiles, and without it
  # the NIFs would be rebuilt uninstrumented.
  export WASM_NIF_SANITIZE=$SAN
  rebar3 compile >/dev/null
  if [ "$SAN" = undefined ]; then
    export LD_PRELOAD=$(gcc -print-file-name=libubsan.so)
    export UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1
  else
    export LD_PRELOAD=$(gcc -print-file-name=libasan.so)
  fi
  # Leak detection is off: the emulator holds allocations for its whole life by
  # design, so it reports pages of them and none are the NIFs. Use-after-return
  # detection is off by default, and a stack buffer used after its function
  # returned is a defect the file NIF has had.
  export ASAN_OPTIONS=detect_stack_use_after_return=1:detect_leaks=0:abort_on_error=1
  rebar3 ct --suite='"$SUITE"'
'
