#!/bin/sh
# Step 3 on the mini, under the bench lock: build the gate trees, run the
# gates, then build the change against unkernel_beam with its unit (ABI 23)
# and run the three workloads with and without the JIT, then the counting
# runs. usage: sh step3.sh
R=$HOME/ukjb
until mkdir ~/bench.lock 2>/dev/null; do sleep 30; done
echo "jit-blocks: step 3 gates, workloads and counts" > ~/bench.lock/owner
cd $R/g3 || exit 1
for d in base null change; do
  (cd $d && zsh -lc "rebar3 compile" > ../build-$d.log 2>&1)
done
mkdir -p bench
zsh -lc "erlc -o bench -pa change/_build/default/lib/wasm/ebin change/bench/paths/blockcompile.erl"
python3 $R/g3/gates-step3.py $R/g3 $R/blocks > $R/g3/results-step3.txt 2> $R/g3/gates.err
# The workloads on the change.
cd $R/s3/uk || exit 1
mkdir -p _checkouts && ln -sfn $R/g3/change _checkouts/wasm
zsh -lc "rebar3 compile" > $R/s3/build.log 2>&1
[ -e _build/default/lib/wasm ] || ln -s ../checkouts/wasm _build/default/lib/wasm
zsh -lc "escript $R/g3/change/scripts/wasm-units.escript _build/default/lib/unkernel_beam" > $R/s3/unit.log 2>&1
echo "exit $?" >> $R/s3/unit.log
E=$R/s3/results.txt
for w in sha sort loop; do
  for m in nojit jit; do
    echo "# $m $w $(date +%T) $(uptime)" >> $E
    perl -e 'alarm shift; exec @ARGV' 1800 zsh -lc \
      "erl -noshell -pa $R -pa _build/default/lib/*/ebin -run ukjitab main $m $w" \
      > $R/s3/run-$m-$w.log 2>&1
    echo "# exit $?" >> $E
    grep -E '^RESULT' $R/s3/run-$m-$w.log >> $E
  done
done
for w in sort loop sha; do
  echo "# count $w $(date +%T) $(uptime)" >> $E
  perl -e 'alarm shift; exec @ARGV' 1800 zsh -lc \
    "erl -noshell -pa $R -pa _build/default/lib/*/ebin -run ukjitab main jit $w count" \
    > $R/s3/count-$w.log 2>&1
  echo "# exit $?" >> $E
  grep -E '^(RESULT|COUNTS|DIAG)' $R/s3/count-$w.log >> $E
done
echo "# done $(date +%T)" >> $E
rm -rf ~/bench.lock
