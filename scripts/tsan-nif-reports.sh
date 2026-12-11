#!/usr/bin/env bash
# Which ThreadSanitizer reports are the NIFs' own, out of the thousands ERTS
# gives.
#
#   ./scripts/tsan-nif-reports.sh /tmp/tsan/report*
#
# Prints how many reports the files hold, then each report that is a NIF's,
# whole, and exits 1 if there is one.
#
# A report is a NIF's when one of its access stacks (the racing accesses, or
# the access a use-after-free names) reaches a `wasi_file_nif' or
# `wasm_mem_nif' frame before any frame of the emulator: a `beam.smp' frame or
# an `enif_' function. Frames of the sanitizer's own interceptors and of libc
# count as neither, so `memcpy', `free' or `munmap' called from NIF code still
# makes the report the NIF's. What it leaves out is a race inside the emulator
# that a NIF only led to: releasing the last reference to a resource runs
# ERTS's deliberate lock-free code under `enif_release_resource', and the NIF
# frame below it is the caller, not either of the accesses. The stacks that
# only give context (where a block was allocated, a mutex or a thread created)
# are never read.
set -euo pipefail
[ "$#" -gt 0 ] || { echo "usage: $0 REPORT_FILE..." >&2; exit 2; }

awk '
function finish() {
    if (!open) return
    open = 0
    if (nif) { nifs++; printf "%s", buf }
}
/WARNING: ThreadSanitizer/ {
    finish()
    open = 1; total++; buf = ""; nif = 0; stack = 0; decided = 1
    # Some kinds put their stack straight under the warning line.
    first = 1
}
{ if (open) buf = buf $0 "\n" }
open && /^ +#[0-9]+ / {
    if (first) { stack = 1; decided = 0; first = 0 }
    if (stack && !decided) {
        if ($0 ~ /wasi_file_nif|wasm_mem_nif/) { nif = 1; decided = 1 }
        else if ($0 ~ /beam\.smp|#[0-9]+ enif_/) decided = 1
    }
    next
}
open && /^ +((Previous )?([Aa]tomic )?([Rr]ead|[Ww]rite) of size)/ {
    stack = 1; decided = 0; first = 0; next
}
open && /^ *[^ #]/ && !/WARNING: ThreadSanitizer/ {
    # Any other header line opens a context stack, which is not read.
    stack = 0; first = 0
}
/^SUMMARY: ThreadSanitizer/ { finish() }
END {
    finish()
    printf "ThreadSanitizer reports: %d; the NIFs own: %d\n", total, nifs
    exit (nifs > 0 ? 1 : 0)
}
' "$@"
