#!/bin/sh
# Interleaved fresh-emulator sweeps of one command over several trees, each run
# under /usr/bin/time -l for its peak resident size.
# usage: cmdsweep.sh OUTDIR NSWEEPS BIN "ERL ARGS" LABEL=EW...
. $HOME/sqlp/scripts/lib.sh
OUT=$1; NP=$2; BIN=$3; ARGS=$4; shift 4
mkdir -p $OUT
run() { # label ew idx
  waitq
  (cd $2 && echo "load start $(sysctl -n vm.loadavg)" > $OUT/$3-$1.txt &&
   /usr/bin/time -l perl -e 'alarm shift; exec @ARGV' 2400 erl -noshell \
     -pa _build/default/lib/*/ebin -pa $BIN $ARGS >> $OUT/$3-$1.txt 2>&1;
   echo "load end $(sysctl -n vm.loadavg)" >> $OUT/$3-$1.txt)
}
i=1
while [ $i -le $NP ]; do
  for arm in $(order $i "$@"); do run ${arm%%=*} ${arm#*=} $i; done
  i=$((i+1))
done
echo finished > $OUT/done
