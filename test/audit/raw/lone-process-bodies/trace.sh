#!/bin/sh
# One run of wasm_storage's SQLite trace against one erlang_wasm build.
#   trace.sh base|change OUT
export PATH=/opt/homebrew/bin:$PATH
R="$HOME/bench-shared/lone"; side="$1"; out="$2"
EW="$R/ew-$side/_build/default/lib"
cd "$R/ws" || exit 1
P=""
for d in _build/test/lib/*/ebin; do
  case "$d" in */lib/wasm/ebin) ;; *) P="$P -pa $d" ;; esac
done
for d in "$EW"/*/ebin; do P="$P -pa $d"; done
rm -rf "$R/db-$side"
erl -noshell $P -pa _build/test/extras/benchmarks -run wasm_sqlite_trace main "$R/db-$side" > "$out" 2>&1
