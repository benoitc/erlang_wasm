# SQLite's point select with each arm's hot set loaded from its own code cache:
# one sweep to fill the caches, then twelve sweeps of six rounds.
. $HOME/sqlp/scripts/lib.sh
cd $S
rm -rf $S/cache4 && mkdir -p $S/cache4 && chmod 700 $S/cache4
export CACHE=$S/cache4
sh scripts/sqlsweep.sh $S/out/q3-sqlfill 1 1 $S/benchbin4 main=$S/ws-base4 step1=$S/ws-live4 step1b=$S/ws-i644
sh scripts/sqlsweep.sh $S/out/q3-sql 12 6 $S/benchbin4 main=$S/ws-base4 step1=$S/ws-live4 step1b=$S/ws-i644
