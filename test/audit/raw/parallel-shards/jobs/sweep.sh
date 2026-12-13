#!/bin/zsh -l
# Diagnosis only, no gate: warm SQLite and CPython by number of units.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
B=~/rct/p1; U=$B/units; O=$B/out/sweep; mkdir -p $O
L=$B/change/_build/default/lib
PY=$B/base/test/fixtures/lang/py_reactor.wasm
SQL=$B/ws-base/apps/wasm_sqlite/priv/wasm_sqlite.wasm
load5() { sysctl -n vm.loadavg | awk '{print $3}'; }
quiet() { while [ "$(awk -v l=$(load5) 'BEGIN{print (l < 4.5)}')" != 1 ]; do sleep 15; done; }
for n in 2 4; do
  env ERL_LIBS=$L escript $B/tools/build.escript $SQL $B/sets/req.hot $U/sqlite-$n.unit $n > $O/build-sqlite-$n 2>&1
  env ERL_LIBS=$L escript $B/tools/build.escript $PY $B/sets/handle-mark.hot $U/cpython-$n.unit $n > $O/build-cpython-$n 2>&1
done
for r in 1 2 3; do
  for n in one 2 4 auto; do
    quiet
    (cd $B/ws-change && ERL_LIBS=$PWD/_build/default/lib:$PWD/_build/default/checkouts \
      ERL_FLAGS="-pa $PWD/bench-ebin" escript $B/tools/sqlite.escript time words64 \
      $U/sqlite-$n.unit x 5) > $O/sqlite-$n-$r 2>&1
    quiet
    (cd $B/py && env ERL_LIBS=$L escript $B/tools/timed.escript $U/cpython-$n.unit \
      handle real) > $O/cpython-$n-$r 2>&1
  done
done
env ERL_LIBS=$L erl -noshell -eval '
  [begin
     {ok, B} = file:read_file(F),
     {ok, #{units := Us}} = wasm_unit_file:decode(B),
     Ex = [begin {ok, {_, [{exports, E}]}} = beam_lib:chunks(Bm, [exports]),
                 length(E) - 3 end || #{beam := Bm} <- Us],
     io:format("~s exports per unit ~w~n", [filename:basename(F), Ex])
   end || F <- filelib:wildcard("'$U'/*-auto.unit")], halt().' > $O/exports 2>&1
echo done > $O/done
