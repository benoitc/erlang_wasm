#!/bin/sh
# The gates in test/audit/raw/loop-env/gates.md, on the mini.
export PATH=/opt/homebrew/bin:$PATH
S=$HOME/sqlp
until mkdir ~/bench.lock 2>/dev/null; do sleep 30; done
echo "erlang_wasm loop-env gates, $(date)" > ~/bench.lock/owner
cd $S
for t in null2 le; do (cd ew-$t && rebar3 compile > $S/out/build-ew-$t.log 2>&1); done
(cd ws-le && rebar3 as test compile > $S/out/build-ws-le.log 2>&1)
mkdir -p bench-le && erlc -o bench-le -pa ew-le/_build/default/lib/wasm/ebin ew-le/bench/paths/blockcompile.erl
sh scripts/rbpairs.sh $S/out/le-n0 10 $S/ew-main2 $S/ew-null2 $S/benchbin3
sh scripts/rbpairs.sh $S/out/le-g1 10 $S/ew-main2 $S/ew-le $S/benchbin3
sh scripts/pairs.sh $S/out/le-g2 12 6 $S/ws-main2 $S/ws-le $S/benchbin3 $S/benchbin3
sh scripts/bcpairs.sh $S/out/le-g4 10 $S/ew-main2 $S/ew-le $S/bench-le
echo finished > out/le.done
rm -rf ~/bench.lock
