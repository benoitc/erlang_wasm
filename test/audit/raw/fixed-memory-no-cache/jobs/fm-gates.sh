#!/bin/bash
# Gates of perf/fixed-memory-no-cache (raw/fixed-memory/gates.md).
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
B=$HOME/bench-shared/bsa; O=$B/out/fm; mkdir -p $O/units $O/compile
U=$B/tools/unitbuild-all.escript
lib() { echo $B/$1/_build/default/lib; }
echo "== start $(date) $(sysctl -n vm.loadavg)"
waitq() { while :; do l=$(sysctl -n vm.loadavg | awk '{print $3}')
  awk -v l=$l 'BEGIN{exit !(l<4.5)}' && break; sleep 20; done; }
# ---- F-W and F-S: units
build() { # side name wasm hot kind quality
  ERL_LIBS=$(lib $1) escript $U $3 $4 $5 $6 $O/units/$1-$2-$5-$6.unit > $O/units/$1-$2-$5-$6.log 2>&1
}
for side in base fm; do
  for q in full baseline; do
    build $side qjs $O/../qjs.wasm $O/../qjs.hot words64 $q
    build $side sqlite $B/ws/_build/default/lib/wasm_sqlite/priv/wasm_sqlite.wasm $O/../sqlite-words64/sqlite.hot words64 $q
    build $side kernel $B/uk/priv/unkernel.wasm $B/uk/priv/unkernel.hot words64 $q
    build $side py $B/py_reactor.wasm $B/py300.hot words64 $q
  done
  build $side pdp11 $B/pdp11/priv/pdp11.wasm all words64 full
done
echo "-- F-W / F-S"
for f in $O/units/base-*.unit; do
  c=${f/base-/fm-}; n=$(basename $f .unit)
  if cmp -s $f $c; then s=same; else s=differs; fi
  echo "${n#base-}: base $(stat -f %z $f) change $(stat -f %z $c) $s"
done
for t in base fm; do
  mkdir -p $B/gapbench-$t
  erlc +export_all -o $B/gapbench-$t -pa $B/$t/_build/default/lib/wasm/ebin \
    $B/$t/bench/paths/benchlib.erl $B/$t/bench/paths/allocwords.erl \
    $B/$t/bench/paths/gapref.erl $B/$t/bench/paths/gap.erl 2>/dev/null
  erl -noshell -pa $(lib $t)/*/ebin -pa $B/gapbench-$t -eval '
    {ok, _} = application:ensure_all_started(wasm),
    [begin {W, _, _, _, _} = gap:kernel(K), {ok, H} = wasm:load({wat, W}),
           {ok, Un, _} = wasm:precompile(H, #{}),
           io:format("gap ~s '$t' ~b~n", [K, byte_size(Un)]) end || K <- [sieve, rmw]],
    halt().' 2>&1 | grep "^gap"
done
# ---- F-C / F-H: pdp11 compile, three pairs per ordering
for i in 1 2 3 4 5 6; do
  if [ $((i % 2)) -eq 1 ]; then order="base fm"; else order="fm base"; fi
  for side in $order; do
    waitq
    /usr/bin/time -l env ERL_LIBS=$(lib $side) escript $U $B/pdp11/priv/pdp11.wasm all words64 full /tmp/fm-compile.unit > $O/compile/$i-$side.txt 2>&1
  done
done
echo "compile done $(date)"
# ---- timed: gap sieve, rmw, pdp11 W1; six pairs per ordering, null first
run() { # side workload out
  waitq
  case $2 in
    sieve|rmw) erl -noshell -pa $(lib $1)/*/ebin -pa $B/gapbench-$1 -run gap main $2 compiled ;;
    pdp11) cp $O/units/$1-pdp11-words64-full.unit $B/pdp11/priv/pdp11.wasm.unit &&
           (cd $B/pdp11 && erl -noshell +sbwt none -pa _build/test/lib/*/ebin \
              -pa _build/test/checkouts/*/ebin -pa _build/test/lib/pdp11_beam/test \
              -run pdp11_workload main w1 unit 262144) ;;
  esac > $3 2>&1
  echo "loadend $(sysctl -n vm.loadavg)" >> $3
}
for w in sieve rmw pdp11; do
  for set in null fm; do
    change=fm; [ $set = null ] && change=base
    D=$O/t/$w-$set; mkdir -p $D
    for i in $(seq 1 12); do
      if [ $((i % 2)) -eq 1 ]; then run base $w $D/$i-base.txt; run $change $w $D/$i-change.txt
      else run $change $w $D/$i-change.txt; run base $w $D/$i-base.txt; fi
    done
    echo "$w $set done $(date)"
  done
done
echo "== end $(date) $(sysctl -n vm.loadavg)"
