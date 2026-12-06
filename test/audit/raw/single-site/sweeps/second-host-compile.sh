#!/bin/sh
# On the second host: SQLite's hot set compiled cold by base and by the three
# settings of the cap grid, four sweeps of one round.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
S=$HOME/sqlp
cd $S
build() { # tree options
  (cd ew-$1 && ERL_COMPILER_OPTIONS="$2" rebar3 compile > $S/out/build-ew-$1.log 2>&1)
  rsync -a --exclude _build --exclude _checkouts ws-main2/ ws-$1/
  mkdir -p ws-$1/_checkouts && ln -sfn $S/ew-$1 ws-$1/_checkouts/wasm
  (cd ws-$1 && ERL_COMPILER_OPTIONS="$2" rebar3 as test compile > $S/out/build-ws-$1.log 2>&1)
}
build ss0 '[]'
build ssw "[{d,'IN_PLACE_CAP',2048},{d,'IN_PLACE_BUDGET',8192}]"
build ssn "[{d,'IN_PLACE_CAP',512},{d,'IN_PLACE_BUDGET',2048}]"
for t in ss0 ssw ssn; do
  erl -noshell -pa ws-$t/_build/test/checkouts/wasm/ebin -eval \
    'io:format("~s ~p~n", [code:which(wasm_core), [O || {d, _, _} = O <- proplists:get_value(options, wasm_core:module_info(compile))]]), halt().'
done > out/ss-builds.txt 2>&1
sh scripts/sqlsweep.sh $S/out/ss-sqlc 4 1 $S/benchbin4 base=$S/ws-i644 none=$S/ws-ss0 wide=$S/ws-ssw narrow=$S/ws-ssn
echo finished > out/ss-sqlc.done
