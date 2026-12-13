#!/bin/bash
# One tree at each engine commit of the branch, then CPython rotated over
# base, them and the change. Not a gate: where the cost came in.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
T=$HOME/bench-shared/nifsafe; J=$T/jobs; D=$T/diag; O=$D/bisect; rm -rf $O; mkdir -p $O
B=$HOME/bench-shared/bsa; P=$HOME/bench-shared/t2cp3/py_reactor_lib.tgz
for c in e5ff8bde 9cd39fbe 3ce73885 ddadc8dd; do
  rm -rf $T/c-$c && mkdir $T/c-$c && tar -xzf $D/c-$c.tgz -C $T/c-$c
  mkdir -p $T/c-$c/test/fixtures/lang
  cp $B/out/qjs.wasm $B/py_reactor.wasm $T/c-$c/test/fixtures/lang/
  tar -xzf $P -C $T/c-$c/test/fixtures/lang/
  (cd $T/c-$c && rebar3 compile >/dev/null 2>&1 && echo "built $c")
done
load5() { sysctl -n vm.loadavg | awk "{print \$3}"; }
waitq() { while :; do awk -v l=$(load5) "BEGIN{exit !(l<4.5)}" && break; sleep 20; done; }
SIDES=(base c-e5ff8bde c-9cd39fbe c-3ce73885 c-ddadc8dd change)
for r in 1 2 3 4 5 6; do
  for k in 0 1 2 3 4 5; do
    s=${SIDES[$(( (k + r) % 6 ))]}
    waitq
    (cd $T/$s && ERL_LIBS=_build/default/lib escript $J/pylive.escript time engine x) > $O/p-$r-$s.txt 2>&1
  done
done
echo done > $O/done
