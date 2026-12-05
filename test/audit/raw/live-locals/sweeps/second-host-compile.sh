#!/bin/sh
# On the second host: SQLite's hot set compiled cold, main, step 1 and step 1b,
# four sweeps of one round. Starts once the nifmem arm there has finished.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
S=$HOME/sqlp
cd $S
until [ -f out/nifmem/nifmem.done ]; do sleep 10; done
(cd ew-base4 && rebar3 compile > $S/out/build-ew-base4.log 2>&1)
for t in base4 live4 i644; do
  rsync -a --exclude _build --exclude _checkouts ws-main2/ ws-$t/
  mkdir -p ws-$t/_checkouts && ln -sfn $S/ew-$t ws-$t/_checkouts/wasm
  (cd ws-$t && rebar3 as test compile > $S/out/build-ws-$t.log 2>&1)
done
mkdir -p benchbin4 && cp benchbin3/*.erl benchbin4/ && (cd benchbin4 &&
  erlc -pa ../ew-base4/_build/default/lib/wasm/ebin sqlitebench.erl benchlib.erl)
sh scripts/sqlsweep.sh $S/out/q3-sqlc 4 1 $S/benchbin4 main=$S/ws-base4 step1=$S/ws-live4 step1b=$S/ws-i644
echo finished > out/m2-sqlc.done
