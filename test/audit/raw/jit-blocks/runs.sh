#!/bin/sh
# usage: sh runs.sh TREE  (TREE under ~/ukjb, with uk/ built and its unit made)
# Each workload with and without the JIT, one fresh node each, capped; then
# one capture run per workload, writing kwemu's blocks to ~/ukjb/blocks/TREE-WORK.
T=$1
OUT=~/ukjb/$T/results.txt
cd ~/ukjb/$T/uk || exit 1
until grep -q '^exit' ~/ukjb/$T/unit.log; do sleep 10; done
echo "# unit: $(tail -1 ~/ukjb/$T/unit.log), $(ls -la priv/unkernel.wasm.unit)" >> $OUT
for w in sha sort loop; do
  for m in nojit jit; do
    echo "# $m $w $(date +%T) $(uptime)" >> $OUT
    perl -e 'alarm shift; exec @ARGV' 1800 zsh -lc \
      "erl -noshell -pa ~/ukjb -pa _build/default/lib/*/ebin -run ukjitab main $m $w" \
      > ~/ukjb/$T/run-$m-$w.log 2>&1
    echo "# exit $?" >> $OUT
    grep -E '^RESULT' ~/ukjb/$T/run-$m-$w.log >> $OUT
  done
done
for w in sha sort loop; do
  echo "# capture $w $(date +%T)" >> $OUT
  perl -e 'alarm shift; exec @ARGV' 1800 zsh -lc \
    "erl -noshell -pa ~/ukjb -pa _build/default/lib/*/ebin -run ukjitab main jit $w $HOME/ukjb/blocks/$T-$w" \
    > ~/ukjb/$T/capture-$w.log 2>&1
  echo "# exit $? blocks $(ls ~/ukjb/blocks/$T-$w 2>/dev/null | wc -l)" >> $OUT
done
echo "# done $(date +%T)" >> $OUT
