#!/bin/zsh -l
# Parallel precompile, checkpoint 2: the gates in raw/parallel-shards/gates.md.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
B=~/rct/p1; O=$B/out; R=$O/runs; U=$B/units; mkdir -p $R $U
QJS=$B/base/test/fixtures/lang/qjs.wasm
PY=$B/base/test/fixtures/lang/py_reactor.wasm
SQL=$B/ws-base/apps/wasm_sqlite/priv/wasm_sqlite.wasm
typeset -A WASM HOT
WASM=(cpython $PY qjs $QJS sqlite $SQL)
HOT=(cpython $B/sets/handle-mark.hot qjs $B/sets/qjs.hot sqlite $B/sets/req.hot)
load5() { sysctl -n vm.loadavg | awk '{print $3}'; }
quiet() { while [ "$(awk -v l=$(load5) 'BEGIN{print (l < 4.5)}')" != 1 ]; do
            sleep 15; done; }
log() { echo "$(date +%T) $*" >> $O/driver.log; }
# Stop a build past 21 GB resident: the mini has 24.
watch() {
  while kill -0 $1 2>/dev/null; do
    kb=$(ps -o rss= -p "$( (pgrep -P $1; pgrep -P "$(pgrep -P $1 | paste -sd, -)"; \
         echo $1) 2>/dev/null | paste -sd, -)" 2>/dev/null | awk '{s+=$1} END{print s+0}')
    [ "$kb" -gt 22020096 ] && { echo "KILLED rss_kb=$kb" >> $2; pkill -P $1; kill $1; }
    sleep 2
  done; }
# run OUT CMD...: at most six attempts, each started under 4.5 and kept if it
# ends under 8 and exits 0.
run() {
  local out=$1; shift
  for a in 1 2 3 4 5 6; do
    quiet; local l0=$(load5)
    "$@" > $out.tmp 2>&1 &
    local p=$!; watch $p $out.tmp & local w=$!
    wait $p; local rc=$?; kill $w 2>/dev/null; local l1=$(load5)
    echo "load $l0 $l1 rc $rc attempt $a" >> $out.tmp
    if [ $rc -eq 0 ] && awk -v b=$l1 'BEGIN{exit !(b < 8)}'; then
      mv $out.tmp $out; return 0; fi
    mv $out.tmp $out.fail$a; log "retry $out ($rc, $l1)"
  done; log "GAVE UP $out"; return 1; }
libs() { echo $B/$1/_build/default/lib; }
build() { # tree workload out shards
  /usr/bin/time -l env ERL_LIBS=$(libs $1) escript $B/tools/build.escript \
    ${WASM[$2]} ${HOT[$2]} $3 $4; }
qjs() { env ERL_LIBS=$(libs $1) escript $B/tools/qjs.escript time $QJS words64 $2 20; }
sqlite() { (cd $B/ws-$1 && ERL_LIBS=$PWD/_build/default/lib:$PWD/_build/default/checkouts \
            ERL_FLAGS="-pa $PWD/bench-ebin" escript $B/tools/sqlite.escript time \
            words64 $2 x 5); }
cpython() { (cd $B/py && env ERL_LIBS=$(libs $1) escript $B/tools/timed.escript \
             $2 handle real); }
realbench() { (cd $B/$1 && env ERL_LIBS=$B/$1/_build/default/lib erl -noshell \
               -pa bench/paths -run realbench main qjs); }

log "start $(sysctl -n vm.loadavg)"
# P1-BT and P1-RSS: two pairs an ordering, base (one unit) and change (auto).
for w in cpython qjs sqlite; do
  for p in 1 2; do
    run $R/bt-$w-AB$p-base build base $w $U/$w-base-AB$p.unit auto
    run $R/bt-$w-AB$p-change build change $w $U/$w-change-AB$p.unit auto
  done
  for p in 1 2; do
    run $R/bt-$w-BA$p-change build change $w $U/$w-change-BA$p.unit auto
    run $R/bt-$w-BA$p-base build base $w $U/$w-base-BA$p.unit auto
  done
  log "bt $w done"
done
# The units P1-W compares, untimed: the change's auto unit and one forced to
# one unit, and the IR words of each unit of the auto one.
for w in cpython qjs sqlite; do
  cp $U/$w-change-AB1.unit $U/$w-auto.unit
  run $O/one-$w build change $w $U/$w-one.unit 1
  env ERL_LIBS=$(libs change) escript $B/tools/build.escript words ${WASM[$w]} \
    $U/$w-auto.unit > $O/words-$w.txt 2>&1
done
log "units done"
# P1-W: null (one against one), then auto against one; six pairs an ordering.
for w in qjs sqlite cpython; do
  for p in 1 2 3 4 5 6; do
    run $R/wn-$w-AB$p-a $w change $U/$w-one.unit
    run $R/wn-$w-AB$p-b $w change $U/$w-one.unit
  done
  for p in 1 2 3 4 5 6; do
    run $R/wn-$w-BA$p-b $w change $U/$w-one.unit
    run $R/wn-$w-BA$p-a $w change $U/$w-one.unit
  done
  for p in 1 2 3 4 5 6; do
    run $R/w-$w-AB$p-one $w change $U/$w-one.unit
    run $R/w-$w-AB$p-auto $w change $U/$w-auto.unit
  done
  for p in 1 2 3 4 5 6; do
    run $R/w-$w-BA$p-auto $w change $U/$w-auto.unit
    run $R/w-$w-BA$p-one $w change $U/$w-one.unit
  done
  log "w $w done"
done
# P1-R: null (base against base), then change against base.
for p in 1 2 3 4 5 6; do
  run $R/rn-AB$p-a realbench base; run $R/rn-AB$p-b realbench base; done
for p in 1 2 3 4 5 6; do
  run $R/rn-BA$p-b realbench base; run $R/rn-BA$p-a realbench base; done
for p in 1 2 3 4 5 6; do
  run $R/r-AB$p-base realbench base; run $R/r-AB$p-change realbench change; done
for p in 1 2 3 4 5 6; do
  run $R/r-BA$p-change realbench change; run $R/r-BA$p-base realbench base; done
log "r done"
# P1-A: the allocation case, three times.
for i in 1 2 3; do
  (cd $B/change && rebar3 ct --suite test/wasm_jit_lifetime_SUITE \
     --case a_call_between_units_allocates_what_a_call_inside_one_does \
     > $O/alloc-$i.log 2>&1)
  f=$(ls -t $B/change/_build/test/logs/ct_run.*/lib.wasm.wasm_jit_lifetime_SUITE.logs/run.*/wasm_jit_lifetime_suite.a_call_between_units_allocates_what_a_call_inside_one_does.html | head -1)
  sed 's/<[^>]*>//g' $f | grep -E "units:|four over one" >> $O/alloc-$i.log
done
log "== end $(sysctl -n vm.loadavg)"
