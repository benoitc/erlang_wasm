#!/bin/sh
# Bulk copy gates: build both erlang_wasm trees from `git archive', check
# which wasm_memory each runs, prepare the redb harness's directories, then
# run the gates. Run it on a quiet machine, from an erlang_wasm checkout that
# has both commits.
#
#   test/audit/raw/bulk-copy/setup.sh ROOT BASE CHANGE QJS_WASM WASM_STORAGE \
#       [BENCH...]
#
# ROOT is an empty scratch directory. BASE is the parent commit, CHANGE the
# branch tip. QJS_WASM is test/fixtures/lang/qjs.wasm (sha256 b8451261...).
# WASM_STORAGE is a wasm_storage checkout built with `rebar3 as test
# compile`, whose redb guest and benchmarks/wasm_redb_trace.erl the redb
# gates run. Preparing each redb directory compiles the guest ahead of time,
# about ten minutes, and builds a 142 MB database; nothing timed is kept
# from it. BENCH names the sets to run, `micro', `redb' and `qjs', all three
# when none is given.
set -e
R="$1"; BASE="$2"; CHANGE="$3"; QJS="$4"; WS="$5"
shift 5
H=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$R/bb"
: > "$R/manifest.txt"
for t in base change; do
  sha=$BASE; [ "$t" = change ] && sha=$CHANGE
  rm -rf "$R/ew-$t" && mkdir -p "$R/ew-$t"
  git archive "$sha" | tar -x -C "$R/ew-$t"
  (cd "$R/ew-$t" && rebar3 compile > "$R/build-$t.log" 2>&1)
  echo "ew-$t $(git rev-parse "$sha")" >> "$R/manifest.txt"
done

# Assert on the BEAM each side runs, not on the commit's name: the change's
# wasm_memory splices partial words (splice/4), the base's does not.
for t in base change; do
  n=$(erl -noshell -pa "$R/ew-$t/_build/default/lib/wasm/ebin" -eval '
        io:format("~p", [length([F || {splice, 4} = F
                                  <- wasm_memory:module_info(functions)])]),
        halt().')
  md5=$(md5 -q "$R/ew-$t/_build/default/lib/wasm/ebin/wasm_memory.beam")
  echo "ew-$t wasm_memory.beam md5 $md5, splice/4 $n" >> "$R/manifest.txt"
  want=0; [ "$t" = change ] && want=1
  [ "$n" = "$want" ] || { echo "ew-$t runs the wrong wasm_memory"; exit 1; }
done
echo "qjs $(shasum -a 256 "$QJS")" >> "$R/manifest.txt"
echo "wasm_storage $(git -C "$WS" rev-parse HEAD)" >> "$R/manifest.txt"
echo "redb guest $(shasum -a 256 "$WS/apps/wasm_redb/priv/wasm_redb.wasm")" \
  >> "$R/manifest.txt"

erlc -o "$R/bb" "$H/bulkbench.erl"
erlc -I "$R/ew-change/include" -o "$R/bb" \
  "$H/../i64-small-values/qjsbench.erl"

# The redb harness with each side's wasm ahead of wasm_storage's own.
for t in base change; do
  L="$R/lib-$t"; rm -rf "$L" && mkdir -p "$L"
  for a in wasm h1 h2; do ln -s "$R/ew-$t/_build/default/lib/$a" "$L/$a"; done
  for a in wasm_redb wasm_storage wasm_sqlite; do
    ln -s "$WS/_build/test/lib/$a" "$L/$a"
  done
  ERL_LIBS="$L" erl -noshell -pa "$WS/_build/test/extras/benchmarks" \
    -run wasm_redb_trace main "$R/redb-$t" engine > "$R/redb-prepare-$t.log" 2>&1
done

# Every arm on each side once, untimed, before anything is measured.
for t in base change; do
  (cd "$R/ew-$t" && erl -noshell -pa _build/default/lib/*/ebin -pa "$R/bb" \
     -run bulkbench main "$t" check) >> "$R/manifest.txt"
done
python3 -I "$H/gates.py" --selftest >> "$R/manifest.txt"

python3 -I "$H/gates.py" "$R" "$QJS" "$WS" "$R/gates.json" "$@" \
  > "$R/gates.txt" 2>&1
echo "all done" >> "$R/gates.txt"
