#!/bin/zsh -l
# Diagnosis only: placement by calls, cut calls and a 3-run warm check.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
B=~/rct/p1; U=$B/units; O=$B/out/place; rm -rf $O; mkdir -p $O
for t in change2 diag2; do
  rm -rf $B/$t; mkdir -p $B/$t; tar xzf $B/change2.tgz -C $B/$t; tar xzf ~/rct/ns-final-fix.tgz -C $B/$t
done
cp $B/diag2_wasm_jit.erl $B/diag2/src/wasm_jit.erl
for t in change2 diag2; do (cd $B/$t && rebar3 compile > $O/$t-compile.log 2>&1) || { echo fail > $O/done; exit 1; }; done
L=$B/change2/_build/default/lib; DL=$B/diag2/_build/default/lib
PY=$B/base/test/fixtures/lang/py_reactor.wasm
SQL=$B/ws-base/apps/wasm_sqlite/priv/wasm_sqlite.wasm
load5() { sysctl -n vm.loadavg | awk '{print $3}'; }
quiet() { while [ "$(awk -v l=$(load5) 'BEGIN{print (l < 4.5)}')" != 1 ]; do sleep 15; done; }
for w in sqlite cpython; do
  [ $w = sqlite ] && { M=$SQL; H=$B/sets/req.hot; } || { M=$PY; H=$B/sets/handle-mark.hot; }
  env WASM_DIAG_CUT=1 ERL_LIBS=$DL escript $B/tools/build.escript $M $H /tmp/cut-$w.unit auto > $O/cut-$w 2>&1
  quiet
  env ERL_LIBS=$L escript $B/tools/build.escript $M $H $U/$w-auto2.unit auto > $O/build-$w 2>&1
done
for r in 1 2 3; do
  for n in one auto2; do
    quiet
    (cd $B/ws-change && ERL_LIBS=$PWD/_build/default/lib:$PWD/_build/default/checkouts \
      ERL_FLAGS="-pa $PWD/bench-ebin" escript $B/tools/sqlite.escript time words64 \
      $U/sqlite-$n.unit x 5) > $O/sqlite-$n-$r 2>&1
    quiet
    (cd $B/py && env ERL_LIBS=$L escript $B/tools/timed.escript $U/cpython-$n.unit \
      handle real) > $O/cpython-$n-$r 2>&1
  done
done
echo done > $O/done
