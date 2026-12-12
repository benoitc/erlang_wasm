#!/bin/bash
# On the mini, in ~/bench-shared/p292, with base.tgz (main at 2bd255db) and
# change.tgz (the branch at cc4ff213) beside it: unpack each twice, build one
# copy as OTP 29.1.3 compiles it and one with the pass OTP 29.2 removed
# turned off, and check every build's beams before any run (gates.md).
set -euo pipefail
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
D=$HOME/bench-shared/p292
cd "$D"
for s in base change; do
  for a in "" -292; do
    rm -rf $s$a && mkdir $s$a && tar -xzf $s.tgz -C $s$a
  done
done
for t in base change; do
  (cd $t && rebar3 as test compile >/dev/null 2>&1 && echo "built $t")
  (cd $t-292 && ERL_COMPILER_OPTIONS='[no_ssa_opt_destructive_update]' \
     rebar3 as test compile >/dev/null 2>&1 && echo "built $t-292")
done
check() { # tree expected-wasm_memory expected-wasm_snapshot_file
  local out
  out=$(ERL_LIBS=$D/$1/_build/test/lib escript $D/check.escript)
  echo "$1: $out" | tr '\n' ' '; echo
  [ "$out" = "$(printf 'wasm_memory: %s\nwasm_snapshot_file: %s' "$2" "$3")" ] \
    || { echo "UNEXPECTED BEAMS IN $1"; exit 1; }
}
check base "collect_run/4 collect_src/3" "packed/4"
check change '-run_bytes/3-lbc$^0/2-0-/4 collect_run/4 collect_src/3' \
  "packed/5 packed/6 packed/7"
check base-292 "" ""
check change-292 '-run_bytes/3-lbc$^0/2-0-/4' ""
rm -rf out timed.tsv redo.log progress.log && mkdir -p out
echo "setup done $(date)"
