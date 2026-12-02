#!/bin/sh
# R3 again on unkernel_beam d593fe2 (uk3.tar), under the bench lock:
#   nohup sh cbr3.sh > cbr3.log 2>&1 &
C=$HOME/cbench
cd $C || exit 1
for t in base change; do
  rm -rf $C/uk-$t && mkdir -p $C/uk-$t && tar -x -C $C/uk-$t -f $C/uk3.tar
  cp $C/fix/unkernel.wasm $C/fix/alpine.erofs $C/fix/unkernel.version $C/uk-$t/priv/
  mkdir -p $C/uk-$t/_checkouts && ln -sfn $C/$t $C/uk-$t/_checkouts/wasm
  (cd $C/uk-$t && zsh -lc "rebar3 compile" > $C/build-uk3-$t.log 2>&1) || { echo "uk $t failed"; exit 1; }
  [ -e $C/uk-$t/_build/default/lib/wasm ] || ln -s ../checkouts/wasm $C/uk-$t/_build/default/lib/wasm
  (cd $C/uk-$t && zsh -lc "escript $C/$t/scripts/wasm-units.escript _build/default/lib/unkernel_beam" >> $C/build-uk3-$t.log 2>&1) || { echo "unit $t failed"; exit 1; }
  (cd $C/uk-$t && zsh -lc "erlc -o . $C/cb_uk.erl") || exit 1
  echo "uk-$t unit $(ls -la $C/uk-$t/priv/unkernel.wasm.unit | awk '{print $5}')"
done
perl -e 'alarm shift; exec @ARGV' 3600 python3 cbr3.py > results-direct-r3.txt 2>&1
echo "run exit $?"
