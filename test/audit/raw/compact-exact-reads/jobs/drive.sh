#!/bin/zsh -l
# PR 2 checkpoint 2: the gates in raw/compact-exact-reads/gates.md.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
B=~/rct/p2g; O=$B/out; R=$O/runs; mkdir -p $R $B/scratch
for t in base change; do
  rm -rf $B/$t; mkdir -p $B/$t; tar xzf $B/$t.tgz -C $B/$t
  (cd $B/$t && rebar3 compile > $O/$t-compile.log 2>&1) ||
    { echo "$t FAILED" >> $O/driver.log; exit 1; }
done
load5() { sysctl -n vm.loadavg | awk '{print $3}'; }
quiet() {
  while [ "$(awk -v l=$(load5) 'BEGIN{print (l < 4.5)}')" != 1 ]; do
    sleep 15
  done; }
log() { echo "$(date +%T) $*" >> $O/driver.log; }
run() { # out tree
  for a in 1 2 3 4 5 6; do
    quiet; local l0=$(load5)
    env ERL_LIBS=$B/$2/_build/default/lib escript $B/p2.escript $B/scratch \
      > $1.tmp 2>&1
    local rc=$?; local l1=$(load5)
    echo "load $l0 $l1 rc $rc attempt $a" >> $1.tmp
    if [ $rc -eq 0 ] && awk -v b=$l1 'BEGIN{exit !(b < 8)}'; then
      mv $1.tmp $1; return 0
    fi
    mv $1.tmp $1.fail$a; log "retry $1"
  done; log "GAVE UP $1"; return 1; }
log "start $(sysctl -n vm.loadavg)"
for p in 1 2 3 4 5 6; do
  run $R/n-AB$p-a base; run $R/n-AB$p-b base; done
for p in 1 2 3 4 5 6; do
  run $R/n-BA$p-b base; run $R/n-BA$p-a base; done
log "null done"
for p in 1 2 3 4 5 6; do
  run $R/g-AB$p-base base; run $R/g-AB$p-change change; done
for p in 1 2 3 4 5 6; do
  run $R/g-BA$p-change change; run $R/g-BA$p-base base; done
log "== end $(sysctl -n vm.loadavg)"
