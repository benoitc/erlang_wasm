#!/bin/sh
# Interleaved fresh-emulator sweeps of the sqlitebench time arm over several
# wasm_storage trees. With CACHE set, each arm runs with its own code cache
# directory under it, so a launch loads the hot set it compiled before.
# usage: sqlsweep.sh OUTDIR NSWEEPS ROUNDS BIN LABEL=WS...
. $HOME/sqlp/scripts/lib.sh
OUT=$1; NP=$2; R=$3; BIN=$4; shift 4
mkdir -p $OUT
run() { # label ws idx
  waitq
  echo "load start $(sysctl -n vm.loadavg)" > $OUT/$3-$1.txt
  if [ -n "$CACHE" ]; then
    mkdir -p $CACHE/$1
    perl -e 'alarm shift; exec @ARGV' 900 erl -noshell \
      -pa $2/_build/test/lib/*/ebin -pa $2/_build/test/checkouts/*/ebin \
      -pa $2/_build/test/extras/benchmarks -pa $BIN \
      -wasm code_cache_dir "\"$CACHE/$1\"" \
      -run sqlitebench main time $HOME/sqlp/db $R >> $OUT/$3-$1.txt 2>&1
  else
    perl -e 'alarm shift; exec @ARGV' 900 erl -noshell \
      -pa $2/_build/test/lib/*/ebin -pa $2/_build/test/checkouts/*/ebin \
      -pa $2/_build/test/extras/benchmarks -pa $BIN \
      -run sqlitebench main time $HOME/sqlp/db $R >> $OUT/$3-$1.txt 2>&1
  fi
  echo "load end $(sysctl -n vm.loadavg)" >> $OUT/$3-$1.txt
}
i=1
while [ $i -le $NP ]; do
  for arm in $(order $i "$@"); do run ${arm%%=*} ${arm#*=} $i; done
  i=$((i+1))
done
echo finished > $OUT/done
