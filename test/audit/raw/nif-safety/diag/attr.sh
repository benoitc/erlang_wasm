#!/bin/bash
# Which part of the atomic accesses QuickJS and CPython pay for: the final
# tree with unaligned scalars by memcpy (vS) or bulk by the C library (vB).
# Not a gate. Waits for the drive and the runs after it.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
T=$HOME/bench-shared/nifsafe; J=$T/jobs; D=$T/diag; O=$D/attr; rm -rf $O; mkdir -p $O
until grep -q "after done" $T/out/after/resp.txt 2>/dev/null; do sleep 30; done
for v in vS vB; do
  rm -rf $T/$v && rsync -a --exclude _build --exclude "priv/*.so" $T/change/ $T/$v/
  cp $D/$v-mem.h $T/$v/c_src/wasm_mem.h
  (cd $T/$v && rebar3 compile >/dev/null 2>&1 && echo "built $v")
done
load5() { sysctl -n vm.loadavg | awk "{print \$3}"; }
waitq() { while :; do awk -v l=$(load5) "BEGIN{exit !(l<4.5)}" && break; sleep 20; done; }
SIDES=(base change vS vB)
L=_build/default/lib
for arm in q p; do
for r in 1 2 3 4 5 6; do
  for k in 0 1 2 3; do
    s=${SIDES[$(( (k + r) % 4 ))]}
    waitq
    case $arm in
      p) (cd $T/$s && ERL_LIBS=$L escript $J/pylive.escript time engine x) ;;
      q) (cd $T/$s && ERL_LIBS=$L escript $J/qjs.escript time test/fixtures/lang/qjs.wasm engine x 3) ;;
    esac > $O/$arm-$r-$s.txt 2>&1
  done
done
done
echo done > $O/done
# The call path: fib and indirect on base, change and the commit before the
# scheduler, three launches each, interleaved.
mkdir -p $O/gap
for t in base change c-3ce73885 c-9cd39fbe; do
  (cd $T/$t && erlc -o bench/paths -pa _build/default/lib/wasm/ebin bench/paths/allocwords.erl \
     bench/paths/gapref.erl bench/paths/gap.erl bench/paths/benchlib.erl)
done
for i in 1 2 3; do for k in fib indirect; do for t in base change c-3ce73885 c-9cd39fbe; do
  waitq; (cd $T/$t && erl -noshell -pa _build/default/lib/*/ebin -pa bench/paths -run gap main $k engine) >> $O/gap/$t.txt 2>&1
done; done; done
echo done > $O/done2
