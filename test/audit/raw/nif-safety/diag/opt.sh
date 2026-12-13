#!/bin/bash
# Unrolled atomic bulk accesses against base and the first candidate. Not a
# gate.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
T=$HOME/bench-shared/nifsafe; J=$T/jobs; D=$T/diag; O=$D/opt; rm -rf $O; mkdir -p $O
v=opt
rm -rf $T/$v && rsync -a --exclude _build --exclude "priv/*.so" $T/cand/ $T/$v/
cp $D/opt-mem.h $T/$v/c_src/wasm_mem.h
(cd $T/$v && rebar3 compile >/dev/null 2>&1 && echo "built $v")
rm -rf $T/ws-$v && rsync -a --exclude _build/default/checkouts $T/ws-change/ $T/ws-$v/
rm -f $T/ws-$v/_checkouts/wasm && ln -s $T/$v $T/ws-$v/_checkouts/wasm
(cd $T/ws-$v && rebar3 compile >/dev/null 2>&1 && echo "built ws-$v")
load5() { sysctl -n vm.loadavg | awk "{print \$3}"; }
waitq() { while :; do awk -v l=$(load5) "BEGIN{exit !(l<4.5)}" && break; sleep 20; done; }
L=_build/default/lib
for r in 1 2; do for s in base cand opt; do
  waitq; (cd $T/$s && ERL_LIBS=$L escript $J/memk.escript) > $O/memk-$r-$s.txt 2>&1
done; done
SIDES=(base opt)
for arm in q p s; do
for r in 1 2 3 4 5 6; do
  for k in 0 1; do
    s=${SIDES[$(( (k + r) % 2 ))]}
    waitq
    case $arm in
      p) (cd $T/$s && ERL_LIBS=$L escript $J/pylive.escript time engine x) ;;
      q) (cd $T/$s && ERL_LIBS=$L escript $J/qjs.escript time test/fixtures/lang/qjs.wasm engine x 3) ;;
      s) (cd $T/ws-$s && ERL_LIBS=$PWD/$L:$PWD/_build/default/checkouts ERL_FLAGS="-pa $PWD/bench-ebin" \
            escript $J/sqlite.escript time engine x 5) ;;
    esac > $O/$arm-$r-$s.txt 2>&1
  done
done
done
echo done > $O/done
