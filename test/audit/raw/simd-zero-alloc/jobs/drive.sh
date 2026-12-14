#!/bin/zsh -l
# PR 3 checkpoint 2: the gates in raw/simd-zero-alloc/gates.md.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
B=~/rct/p3g; O=$B/out; R=$O/runs; mkdir -p $R
for t in base change; do
  rm -rf $B/$t; mkdir -p $B/$t; tar xzf $B/$t.tgz -C $B/$t
  tar xzf ~/rct/ns-final-fix.tgz -C $B/$t
  (cd $B/$t && rebar3 compile > $O/$t-compile.log 2>&1 &&
     erlc -o bench/paths -pa _build/default/lib/wasm/ebin \
       bench/paths/benchlib.erl bench/paths/realbench.erl) ||
    { echo "$t FAILED" >> $O/driver.log; exit 1; }
done
load5() { sysctl -n vm.loadavg | awk '{print $3}'; }
quiet() {
  while [ "$(awk -v l=$(load5) 'BEGIN{print (l < 4.5)}')" != 1 ]; do
    sleep 15
  done; }
log() { echo "$(date +%T) $*" >> $O/driver.log; }
scan() { env ERL_LIBS=$B/$1/_build/default/lib escript $B/scan.escript; }
qjs() {
  (cd $B/$1 && env ERL_LIBS=$B/$1/_build/default/lib erl -noshell \
     -pa bench/paths -run realbench main qjs $2); }
run() { # out cmd...
  local out=$1; shift
  for a in 1 2 3 4 5 6; do
    quiet; local l0=$(load5)
    "$@" > $out.tmp 2>&1
    local rc=$?; local l1=$(load5)
    echo "load $l0 $l1 rc $rc attempt $a" >> $out.tmp
    if [ $rc -eq 0 ] && awk -v b=$l1 'BEGIN{exit !(b < 8)}'; then
      mv $out.tmp $out; return 0
    fi
    mv $out.tmp $out.fail$a; log "retry $out"
  done; log "GAVE UP $out"; return 1; }
# pairs FAMILY A-CMD... -- B-CMD...: a null of A against A, then B against A.
pairs() {
  local f=$1 m=$2
  for p in 1 2 3 4 5 6; do
    run $R/$f-n-AB$p-a $m base; run $R/$f-n-AB$p-b $m base; done
  for p in 1 2 3 4 5 6; do
    run $R/$f-n-BA$p-b $m base; run $R/$f-n-BA$p-a $m base; done
  for p in 1 2 3 4 5 6; do
    run $R/$f-g-AB$p-base $m base; run $R/$f-g-AB$p-change $m change; done
  for p in 1 2 3 4 5 6; do
    run $R/$f-g-BA$p-change $m change; run $R/$f-g-BA$p-base $m base; done
  log "$f done"
}
scan_t() { scan $1; }
qoff() { qjs $1 off; }
qon() { qjs $1 on; }
log "start $(sysctl -n vm.loadavg)"
pairs scan scan_t
pairs qoff qoff
pairs qon qon
log "== end $(sysctl -n vm.loadavg)"
