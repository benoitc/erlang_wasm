#!/bin/sh
# After the step 1 gates: build the step 2 tree (s2) and its unit, time the
# compile stages of the fixture and of every captured block, then run the
# three workloads with and without the JIT.
R=$HOME/ukjb
until grep -q '^done' $R/g1/results-step1.txt 2>/dev/null; do sleep 20; done
cd $R/s2/uk || exit 1
mkdir -p _checkouts && ln -sfn $R/s2/ew _checkouts/wasm
zsh -lc "rebar3 compile" > $R/s2/build.log 2>&1
[ -e _build/default/lib/wasm ] || ln -s ../checkouts/wasm _build/default/lib/wasm
zsh -lc "escript $R/s2/ew/scripts/wasm-units.escript _build/default/lib/unkernel_beam" > $R/s2/unit.log 2>&1
echo "exit $?" >> $R/s2/unit.log
mkdir -p $R/s2/bench
zsh -lc "erlc -o $R/s2/bench -pa _build/default/lib/wasm/ebin $R/s2/blockcompile.erl"
LIBS=$R/s2/uk/_build/default/lib
one() {
  zsh -lc "ERL_LIBS=$LIBS erl -noshell -pa $R/s2/bench -run blockcompile main $1 $2 $3" 2>&1 \
    | tr -d '\n' | sed 's/  */ /g'
  echo
}
OUT=$R/s2/stages.txt
echo "# start $(uptime)" > $OUT
for f in fixture $R/blocks/base-sha/*.wasm $R/blocks/base-sort/*.wasm $R/blocks/base-loop/*.wasm; do
  one $f baseline traced >> $OUT
done
echo "# untraced $(uptime)" >> $OUT
for f in fixture $(ls $R/blocks/base-sha/*.wasm); do
  one $f baseline untraced >> $OUT
done
echo "# full $(uptime)" >> $OUT
one fixture full traced >> $OUT
one $R/blocks/base-sha/block-0000.wasm full traced >> $OUT
echo "# done $(uptime)" >> $OUT
# The workloads.
E=$R/s2/results.txt
for w in sha sort loop; do
  for m in nojit jit; do
    echo "# $m $w $(date +%T) $(uptime)" >> $E
    perl -e 'alarm shift; exec @ARGV' 1800 zsh -lc \
      "erl -noshell -pa $R -pa _build/default/lib/*/ebin -run ukjitab main $m $w" \
      > $R/s2/run-$m-$w.log 2>&1
    echo "# exit $?" >> $E
    grep -E '^RESULT' $R/s2/run-$m-$w.log >> $E
  done
done
echo "# done $(date +%T)" >> $E
