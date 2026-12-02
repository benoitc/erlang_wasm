#!/bin/sh
# The lifting gates on the mini, under the bench lock: build the gate trees
# and run gates-lift.py. usage: sh lift.sh
R=$HOME/ukjb
until mkdir ~/bench.lock 2>/dev/null; do sleep 30; done
echo "jit-blocks: lifting gates" > ~/bench.lock/owner
cd $R/g4 || exit 1
for d in base null change; do
  (cd $d && zsh -lc "rebar3 compile" > ../build-$d.log 2>&1)
done
mkdir -p bench
zsh -lc "erlc -o bench -pa change/_build/default/lib/wasm/ebin change/bench/paths/blockcompile.erl change/test/audit/raw/jit-blocks/atomgrowth.erl"
python3 $R/g4/gates-lift.py $R/g4 $R/blocks > $R/g4/results-lift.txt 2> $R/g4/gates.err
rm -rf ~/bench.lock
