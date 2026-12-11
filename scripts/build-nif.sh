#!/usr/bin/env bash
# Build the optional NIFs: `wasi_file_nif' and `wasm_mem_nif'.
#
# Optional on purpose. The file NIF closes a time-of-check-to-time-of-use
# window in WASI path resolution, and the runtime falls back to the pure
# Erlang resolver without it. The memory NIF keeps a linear memory's bytes in
# one mapping, and `wasm_mem_nif:available/0' says whether it is there. A
# missing C compiler must never fail the build, so this script reports and
# exits 0.
#
# Set WASM_NIF=off to build without them, whatever this machine has: the
# libraries and their stamps are removed, so the runtime uses the fallback.
#
# Set WASM_NIF_SANITIZE to build them under a sanitizer:
#
#   WASM_NIF_SANITIZE=address rebar3 compile
#   WASM_NIF_SANITIZE=thread  rebar3 compile
#
# That instruments the NIFs; it does not instrument the emulator, so the
# runtime has to be loaded into the process first. See "Run the NIFs under a
# sanitizer" in `docs/contributing/nif.md' for the two ways to arrange that.
#
# A build that would produce a library already in place is skipped without
# starting `erl' or the compiler: `priv/<library>.stamp' records what the
# last build of that library used, and the library it produced.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PRIV="$ROOT/priv"
LIBS="wasi_file_nif wasm_mem_nif"

# The C files each library is built from. The memory library carries the
# engine (`wasm_vm.c'): a resource type belongs to the library that opened it,
# so the engine can read a memory only from inside this one.
sources() {
    case "$1" in
        wasm_mem_nif) echo "wasm_mem_nif.c wasm_vm.c" ;;
        *) echo "$1.c" ;;
    esac
}

CC="${CC:-cc}"
# Extra compiler flags, such as -DWASM_NIF_STACK_CHECK for the check build.
EXTRA="${WASM_NIF_CFLAGS:-}"
OS="$(uname -s)"
# Strict C11, every warning an error. A strict standard hides the POSIX calls
# both libraries make (mmap's MAP_ANONYMOUS, madvise, the *at file calls), so
# each system's feature macro asks for them back.
case "$OS" in
    Linux) FEATURES="-D_DEFAULT_SOURCE" ;;
    Darwin) FEATURES="-D_DARWIN_C_SOURCE" ;;
    *) FEATURES="" ;;
esac
STD="-std=c11 -Wall -Wextra -Werror $FEATURES"
SAN=""
if [ -n "${WASM_NIF_SANITIZE:-}" ]; then
    SAN="-fsanitize=${WASM_NIF_SANITIZE} -fno-omit-frame-pointer -g -O1"
fi

if [ "${WASM_NIF:-}" = "off" ]; then
    for L in $LIBS; do rm -f "$PRIV/$L.so" "$PRIV/$L.stamp"; done
    echo "wasm: WASM_NIF=off; pure Erlang fallback in use"
    exit 0
fi

# A path with every symbolic link on it followed, without `readlink -f',
# which not every system has.
resolve() {
    p="$1"
    while [ -L "$p" ]; do
        l="$(readlink "$p")"
        case "$l" in /*) p="$l" ;; *) p="${p%/*}/$l" ;; esac
    done
    echo "$p"
}
# A file's identity: where it really is, its size and when it last changed.
# Few processes on purpose: this is what every unchanged build runs.
ident() { ls -lL "$(resolve "$1")"; }
sum() { cksum < "$1"; }

# What every library depends on beside its own source, one line each, for the
# header directory $1. That directory is the one the last build found by
# asking `erl', which is what lets an unchanged build skip starting `erl' at
# all: if `erl' itself or anything in that directory changed, a line differs
# and the build runs as before. Kept from one library to the next, so an
# unchanged build reads all of it once.
SHARED=""
SHARED_FOR=""
shared() {
    [ "$1" = "$SHARED_FOR" ] && return 0
    SHARED_FOR="$1"
    SHARED="script $(sum "$0")
flags $CC|$STD|$SAN|$EXTRA|$OS
erl $(ident "$(command -v erl)")
cc $(ident "$(command -v "$CC")")
inc $1 $(cat "$1"/*.h | cksum)"
}

# Everything library $1 depends on, after `shared' has run: each of its
# sources, and every header in `c_src', which any of them may include.
inputs() {
    for F in $(sources "$1"); do echo "src $F $(sum "$ROOT/c_src/$F")"; done
    for F in "$ROOT"/c_src/*.h; do
        [ -f "$F" ] && echo "hdr ${F##*/} $(sum "$F")"
    done
    echo "$SHARED"
}

# Library $1 is up to date when its stamp's inputs are today's and the library
# on disk is the one built with them. The second half is what two builds at
# once cannot fool: each writes its stamp after its library, so a library
# paired with the other build's stamp has the wrong checksum and the next
# build rebuilds.
fresh() {
    [ -f "$PRIV/$1.stamp" ] && [ -f "$PRIV/$1.so" ] || return 1
    OLD_INC="$(sed -n 's/^inc \([^ ]*\) .*/\1/p' "$PRIV/$1.stamp")"
    [ -n "$OLD_INC" ] && [ -d "$OLD_INC" ] || return 1
    shared "$OLD_INC"
    [ "$(inputs "$1"; echo "so $(sum "$PRIV/$1.so")")" \
      = "$(cat "$PRIV/$1.stamp")" ]
}

TODO=""
if command -v erl >/dev/null && command -v "$CC" >/dev/null; then
    for L in $LIBS; do fresh "$L" || TODO="$TODO $L"; done
    [ -n "$TODO" ] || exit 0
else
    TODO="$LIBS"
fi

command -v erl >/dev/null || { echo "wasm: no erl; skipping NIF"; exit 0; }
INC="$(erl -noshell -eval 'io:format("~s", [code:root_dir()]), halt().')"
INC="$(ls -d "$INC"/erts-*/include 2>/dev/null | head -1)"
[ -n "$INC" ] || { echo "wasm: no erts include dir; skipping NIF"; exit 0; }

command -v "$CC" >/dev/null || { echo "wasm: no C compiler; skipping NIF (pure Erlang fallback in use)"; exit 0; }

if [ -n "$SAN" ]; then
    echo "wasm: NIF instrumented with ${WASM_NIF_SANITIZE}"
fi

mkdir -p "$PRIV"
case "$OS" in
    Darwin) LDFLAGS="-dynamiclib -undefined dynamic_lookup" ;;
    *)      LDFLAGS="-shared" ;;
esac
shared "$INC"

# Built under a name of its own, then renamed into place. A rename is atomic,
# so a runtime loading the NIF while another build runs sees the old file or
# the new one, never one half-written, and two builds at once cannot mix
# their output. Each build keeps its own log for the same reason. The stamp
# goes in after the library, by rename too, and names the library it was
# written for by its checksum. One library that fails to build does not stop
# the other.
build() {
    OUT="$PRIV/$1.so"
    STAMP="$PRIV/$1.stamp"
    TMP="$OUT.$$.tmp"
    LOG="$(mktemp "${TMPDIR:-/tmp}/wasm_nif_build.XXXXXX")"
    SRCS=""
    for F in $(sources "$1"); do SRCS="$SRCS $ROOT/c_src/$F"; done
    # shellcheck disable=SC2086
    if "$CC" -O2 -fPIC $STD $SAN $EXTRA $LDFLAGS -I"$INC" -o "$TMP" \
            $SRCS -lm 2>"$LOG" \
            && mv -f "$TMP" "$OUT"; then
        echo "wasm: built $OUT"
        { inputs "$1"; echo "so $(sum "$OUT")"; } > "$STAMP.$$.tmp" \
            && mv -f "$STAMP.$$.tmp" "$STAMP"
    else
        echo "wasm: $1 build failed, using pure Erlang fallback:"
        sed 's/^/  /' "$LOG" | head -5
        rm -f "$STAMP"
    fi
    rm -f "$TMP" "$LOG" "$STAMP.$$.tmp"
}
for L in $TODO; do build "$L"; done
exit 0
