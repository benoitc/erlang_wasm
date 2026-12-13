#!/bin/bash
# Parts of the scheduler commit taken out one at a time, CPython rotated
# over them, the commit before it and the change. Not a gate.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
T=$HOME/bench-shared/nifsafe; J=$T/jobs; D=$T/diag; O=$D/sub; rm -rf $O; mkdir -p $O
for v in vD vE vH vI; do
  rm -rf $T/$v && rsync -a --exclude _build --exclude "priv/*.so" $T/change/ $T/$v/
  cp $D/vm-$v.c $T/$v/c_src/wasm_vm.c
  (cd $T/$v && rebar3 compile >/dev/null 2>&1 && echo "built $v")
done
load5() { sysctl -n vm.loadavg | awk "{print \$3}"; }
waitq() { while :; do awk -v l=$(load5) "BEGIN{exit !(l<4.5)}" && break; sleep 20; done; }
SIDES=(c-3ce73885 vD vE vH vI change)
for r in 1 2 3 4 5 6; do
  for k in 0 1 2 3 4 5; do
    s=${SIDES[$(( (k + r) % 6 ))]}
    waitq
    (cd $T/$s && ERL_LIBS=_build/default/lib escript $J/pylive.escript time engine x) > $O/p-$r-$s.txt 2>&1
  done
done
echo done > $O/done
