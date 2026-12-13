#!/bin/zsh -l
# Diagnosis only: the #mut{} pattern on peer returns, by-size placement.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
B=~/rct/p1; U=$B/units; O=$B/out/mutpat; rm -rf $O; mkdir -p $O
rm -rf $B/change4; mkdir -p $B/change4; tar xzf $B/change4.tgz -C $B/change4; tar xzf ~/rct/ns-final-fix.tgz -C $B/change4
cp $B/diag3_wasm_jit.erl $B/change4/src/wasm_jit.erl
(cd $B/change4 && rebar3 compile > $O/compile.log 2>&1) || { echo fail > $O/done; exit 1; }
L=$B/change4/_build/default/lib
PY=$B/base/test/fixtures/lang/py_reactor.wasm
SQL=$B/ws-base/apps/wasm_sqlite/priv/wasm_sqlite.wasm
load5() { sysctl -n vm.loadavg | awk '{print $3}'; }
quiet() { while [ "$(awk -v l=$(load5) 'BEGIN{print (l < 4.5)}')" != 1 ]; do sleep 15; done; }
for w in sqlite cpython; do
  [ $w = sqlite ] && { M=$SQL; H=$B/sets/req.hot; } || { M=$PY; H=$B/sets/handle-mark.hot; }
  cp $U/$w-auto.unit $U/$w-size.unit
  env WASM_DIAG_BYSIZE=1 ERL_LIBS=$L escript $B/tools/build.escript $M $H $U/$w-mut.unit auto > $O/build-$w-mut 2>&1
done
for r in 1 2 3; do
  for n in one size mut; do
    quiet
    (cd $B/ws-change && ERL_LIBS=$PWD/_build/default/lib:$PWD/_build/default/checkouts \
      ERL_FLAGS="-pa $PWD/bench-ebin" escript $B/tools/sqlite.escript time words64 \
      $U/sqlite-$n.unit x 5) > $O/sqlite-$n-$r 2>&1
    quiet
    (cd $B/py && env ERL_LIBS=$B/change/_build/default/lib escript $B/tools/timed.escript \
      $U/cpython-$n.unit handle real) > $O/cpython-$n-$r 2>&1
  done
done
echo done > $O/done
