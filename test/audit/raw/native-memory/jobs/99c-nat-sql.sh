# SQLite's point select on an ordinary memory, before and after the native
# kind, each arm loading its hot set from its own code cache: one sweep to
# fill the caches, then twelve sweeps of six rounds.
. $HOME/sqlp/scripts/lib.sh
cd $S
rsync -a --exclude _build --exclude _checkouts ws-main2/ ws-nat5/
mkdir -p ws-nat5/_checkouts && ln -sfn $S/ew-nat5 ws-nat5/_checkouts/wasm
(cd ws-nat5 && rebar3 as test compile > $S/out/build-ws-nat5.log 2>&1)
mkdir -p $S/cache6 && chmod 700 $S/cache6
export CACHE=$S/cache6
sh scripts/sqlsweep.sh $S/out/nat-sqlfill 1 1 $S/benchbin5 base=$S/ws-i644 change=$S/ws-nat5
sh scripts/sqlsweep.sh $S/out/nat-sql 12 6 $S/benchbin5 base=$S/ws-i644 change=$S/ws-nat5
