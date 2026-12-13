#!/bin/bash
# CPython and QuickJS on base, change and the three variants, rotating the
# order each round. Not a gate: which part of the change costs the time.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
T=$HOME/bench-shared/nifsafe; J=$T/jobs; O=$T/diag/out; rm -rf $O; mkdir -p $O
load5() { sysctl -n vm.loadavg | awk "{print \$3}"; }
waitq() { while :; do awk -v l=$(load5) "BEGIN{exit !(l<4.5)}" && break; sleep 20; done; }
SIDES=(base change vA vB vC)
for arm in p q; do
for r in 1 2 3 4 5 6; do
  for k in 0 1 2 3 4; do
    s=${SIDES[$(( (k + r) % 5 ))]}
    waitq
    if [ $arm = p ]; then
      (cd $T/$s && ERL_LIBS=_build/default/lib escript $J/pylive.escript time engine x) > $O/$arm-$r-$s.txt 2>&1
    else
      (cd $T/$s && ERL_LIBS=_build/default/lib escript $J/qjs.escript time test/fixtures/lang/qjs.wasm engine x 3) > $O/$arm-$r-$s.txt 2>&1
    fi
  done
done
done
echo done > $O/done
