# A-G2: SQLite's point select with each arm's hot set loaded from its own code
# cache: one sweep to fill the caches, then twelve sweeps of six rounds.
. $HOME/sqlp/scripts/lib.sh
cd $S
CHANGE=${CHANGE:-ssw}
rsync -a --exclude _build --exclude _checkouts ws-main2/ ws-$CHANGE/
mkdir -p ws-$CHANGE/_checkouts && ln -sfn $S/ew-$CHANGE ws-$CHANGE/_checkouts/wasm
(cd ws-$CHANGE && rebar3 as test compile > $S/out/build-ws-$CHANGE.log 2>&1)
rm -rf $S/cache5 && mkdir -p $S/cache5 && chmod 700 $S/cache5
export CACHE=$S/cache5
sh scripts/sqlsweep.sh $S/out/ss-sqlfill 1 1 $S/benchbin5 base=$S/ws-i644 change=$S/ws-$CHANGE
sh scripts/sqlsweep.sh $S/out/ss-sql 12 6 $S/benchbin5 base=$S/ws-i644 change=$S/ws-$CHANGE
