#!/usr/bin/env bash
# Checks the NIF build's stamps on a copy of the build in a scratch directory,
# so the project's own `priv/' is never touched. Exits non-zero on the first
# check that fails.
#
#   scripts/test-build-nif.sh
#
# `erl' and `cc' are wrapped by scripts first on the path that log each call,
# which is how "nothing was started" is checked rather than assumed.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wasm_nif_stamp.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/tree/scripts" "$WORK/tree/c_src" "$WORK/bin" "$WORK/bin2"
cp "$ROOT/scripts/build-nif.sh" "$WORK/tree/scripts/"
LIBS="wasi_file_nif wasm_mem_nif"
cp "$ROOT"/c_src/*.c "$ROOT"/c_src/*.h "$WORK/tree/c_src/"
BUILD="$WORK/tree/scripts/build-nif.sh"
SRC="$WORK/tree/c_src"
PRIV="$WORK/tree/priv"
CALLS="$WORK/calls"

wrap() { # dir name real
    printf '#!/bin/sh\necho "%s" >> "%s"\nexec "%s" "$@"\n' "$2" "$CALLS" "$3" > "$1/$2"
    chmod +x "$1/$2"
}
wrap "$WORK/bin" erl "$(command -v erl)"
wrap "$WORK/bin" cc "$(command -v cc)"
PATH="$WORK/bin:$PATH"; export PATH
unset WASM_NIF WASM_NIF_CFLAGS WASM_NIF_SANITIZE CC || true

fail() { echo "FAIL: $*"; exit 1; }
build() { : > "$CALLS"; "$BUILD" > "$WORK/out" 2>&1; }
built() { grep -q "wasm: built .*/$1\.so\$" "$WORK/out"; } # library
both() { built wasi_file_nif && built wasm_mem_nif; }
any() { grep -q "wasm: built" "$WORK/out"; }
started() { grep -c "^$1\$" "$CALLS" || true; }
consistent() {
    for L in $LIBS; do
        [ "$(tail -1 "$PRIV/$L.stamp")" = "so $(cksum < "$PRIV/$L.so")" ] \
            || return 1
    done
}

# A first build builds and stamps both libraries.
build; both || fail "first build did not build both libraries"
consistent || fail "a stamp does not name its library"

# The same build again starts neither erl nor the compiler.
build; any && fail "an unchanged build rebuilt"
[ "$(started erl)" = 0 ] || fail "an unchanged build started erl"
[ "$(started cc)" = 0 ] || fail "an unchanged build started the compiler"
echo "ok: an unchanged build starts neither erl nor the compiler"

# A different flag rebuilds.
WASM_NIF_CFLAGS=-DWASM_NIF_STAMP_TEST build; both || fail "a new flag did not rebuild"
echo "ok: a changed flag rebuilds"

# A different erl first on the path rebuilds.
build; both || fail "dropping the flag did not rebuild"
wrap "$WORK/bin2" erl "$(command -v erl)"
PATH="$WORK/bin2:$PATH" build; both || fail "a different erl did not rebuild"
echo "ok: a different erl rebuilds"

# A changed source rebuilds its library and not the other.
build; both || fail "the first erl again did not rebuild"
echo "/* stamp test */" >> "$SRC/wasi_file_nif.c"
build; built wasi_file_nif || fail "a changed source did not rebuild"
built wasm_mem_nif && fail "a changed source rebuilt the other library"
echo "/* stamp test */" >> "$SRC/wasm_mem_nif.c"
build; built wasm_mem_nif || fail "a changed source did not rebuild"
built wasi_file_nif && fail "a changed source rebuilt the other library"
[ "$(started cc)" = 1 ] || fail "one changed source started the compiler twice"
echo "/* stamp test */" >> "$SRC/wasm_vm.c"
build; built wasm_mem_nif || fail "a changed engine source did not rebuild"
built wasi_file_nif && fail "a changed engine source rebuilt the file library"
echo "ok: a changed source rebuilds its library alone"

# A library replaced behind the stamp's back rebuilds.
build; any && fail "an unchanged build rebuilt"
printf 'x' >> "$PRIV/wasm_mem_nif.so"
build; built wasm_mem_nif || fail "a changed library did not rebuild"
built wasi_file_nif && fail "a changed library rebuilt the other one"
echo "ok: a library that is not the stamped one rebuilds"

# Two builds at once with different flags, then a third with the first's: it
# finds libraries and stamps that agree, or it rebuilds; either way it ends
# with pairs that agree.
for i in 1 2 3; do
    ( WASM_NIF_CFLAGS=-DA "$BUILD" > /dev/null 2>&1 ) &
    ( WASM_NIF_CFLAGS=-DB "$BUILD" > /dev/null 2>&1 ) &
    wait
    WASM_NIF_CFLAGS=-DA build
    consistent || fail "after concurrent builds a stamp names another library"
    for L in $LIBS; do
        grep -q "^flags cc|.*|-DA|" "$PRIV/$L.stamp" \
            || fail "after concurrent builds a stamp has the other's flags"
    done
done
echo "ok: concurrent builds leave libraries and stamps that agree"

# WASM_NIF=off removes the libraries that are there, starts neither erl nor
# the compiler, and says so; the next build without it builds again.
for L in $LIBS; do [ -f "$PRIV/$L.so" ] || fail "no $L before the switch"; done
WASM_NIF=off build
for L in $LIBS; do
    [ ! -e "$PRIV/$L.so" ] && [ ! -e "$PRIV/$L.stamp" ] || fail "WASM_NIF=off left $L or its stamp"
done
any && fail "WASM_NIF=off built"
grep -q "WASM_NIF=off" "$WORK/out" || fail "WASM_NIF=off did not say so"
[ "$(started erl)" = 0 ] && [ "$(started cc)" = 0 ] || fail "WASM_NIF=off started erl or the compiler"
build; both || fail "a build after WASM_NIF=off did not build"
echo "ok: WASM_NIF=off builds without the NIFs"

# A library that does not compile is reported and not stamped, the build
# still succeeds, and the other library is built all the same.
WASM_NIF=off build
echo "#error stamp test" >> "$SRC/wasi_file_nif.c"
build || fail "a library that does not compile failed the build"
grep -q "wasi_file_nif build failed" "$WORK/out" || fail "a failed build did not say so"
[ ! -e "$PRIV/wasi_file_nif.so" ] && [ ! -e "$PRIV/wasi_file_nif.stamp" ] || fail "a failed build left a library or a stamp"
built wasm_mem_nif || fail "a failed library stopped the other one"
echo "ok: one library failing to build does not stop the other"
