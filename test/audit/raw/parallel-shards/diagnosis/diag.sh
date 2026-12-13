#!/bin/zsh -l
# Diagnosis only: is the warm cost the exports or the calls between units?
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
B=~/rct/p1; U=$B/units; O=$B/out/diag; mkdir -p $O
rm -rf $B/diag && cp -R $B/change $B/diag && cp $B/wasm_core.erl $B/wasm_jit.erl $B/diag/src/
(cd $B/diag && rebar3 compile > $O/compile.log 2>&1) || { echo compile-failed > $O/done; exit 1; }
DL=$B/diag/_build/default/lib; L=$B/change/_build/default/lib
PY=$B/base/test/fixtures/lang/py_reactor.wasm
SQL=$B/ws-base/apps/wasm_sqlite/priv/wasm_sqlite.wasm
load5() { sysctl -n vm.loadavg | awk '{print $3}'; }
quiet() { while [ "$(awk -v l=$(load5) 'BEGIN{print (l < 4.5)}')" != 1 ]; do sleep 15; done; }
for w in sqlite cpython; do
  [ $w = sqlite ] && { M=$SQL; H=$B/sets/req.hot; } || { M=$PY; H=$B/sets/handle-mark.hot; }
  env WASM_DIAG_REACH=8 ERL_LIBS=$DL escript $B/tools/build.escript $M $H /tmp/diag-$w.unit auto > $O/reach-$w 2>&1
  quiet
  env WASM_DIAG_EXPORT_ALL=1 ERL_LIBS=$DL escript $B/tools/build.escript $M $H $U/$w-1x.unit 1 > $O/build-$w-1x 2>&1
done
for r in 1 2 3; do
  for n in one 1x; do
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
