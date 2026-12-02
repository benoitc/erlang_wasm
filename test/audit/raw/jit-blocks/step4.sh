#!/bin/sh
# Step 4 on the mini, under the bench lock: the gate trees and gates-step4.py,
# then the three workloads on base and change, each tree built against its own
# erlang_wasm with its own kernel unit, then the counting runs on change.
# usage: sh step4.sh
R=$HOME/ukjb
until mkdir ~/bench.lock 2>/dev/null; do sleep 30; done
echo "jit-blocks: step 4 gates and workloads" > ~/bench.lock/owner
cd $R/g5 || exit 1
for d in base null change; do
  (cd $d && zsh -lc "rebar3 compile" > ../build-$d.log 2>&1)
done
mkdir -p bench
zsh -lc "erlc -o bench -pa change/_build/default/lib/wasm/ebin change/bench/paths/crossbench.erl"
python3 $R/g5/gates-step4.py $R/g5 > $R/g5/results-step4.txt 2> $R/g5/gates.err
zsh -lc "erlc -o $R change/test/audit/raw/jit-blocks/ukjitab.erl"
for t in base change; do
  cd $R/s5$t/uk || exit 1
  mkdir -p _checkouts && ln -sfn $R/g5/$t _checkouts/wasm
  zsh -lc "rebar3 compile" > $R/s5$t/build.log 2>&1
  [ -e _build/default/lib/wasm ] || ln -s ../checkouts/wasm _build/default/lib/wasm
  zsh -lc "escript $R/g5/$t/scripts/wasm-units.escript _build/default/lib/unkernel_beam" > $R/s5$t/unit.log 2>&1
  E=$R/s5$t/results.txt
  for w in sha sort loop; do
    for m in nojit jit; do
      echo "# $m $w $(date +%T) $(uptime)" >> $E
      perl -e 'alarm shift; exec @ARGV' 1800 zsh -lc \
        "erl -noshell -pa $R -pa _build/default/lib/*/ebin -run ukjitab main $m $w" \
        > $R/s5$t/run-$m-$w.log 2>&1
      echo "# exit $?" >> $E
      grep -E '^RESULT' $R/s5$t/run-$m-$w.log >> $E
    done
  done
done
cd $R/s5change/uk
E=$R/s5change/results.txt
for w in sort loop sha; do
  echo "# count $w $(date +%T) $(uptime)" >> $E
  perl -e 'alarm shift; exec @ARGV' 1800 zsh -lc \
    "erl -noshell -pa $R -pa _build/default/lib/*/ebin -run ukjitab main jit $w count" \
    > $R/s5change/count-$w.log 2>&1
  echo "# exit $?" >> $E
  grep -E '^(RESULT|COUNTS)' $R/s5change/count-$w.log >> $E
done
echo "# done $(date +%T)" >> $E
rm -rf ~/bench.lock
