#!/bin/sh
# Interleaved fresh-emulator sweeps of blockcompile's compiled fixture.
# usage: bcsweep.sh OUTDIR NSWEEPS BIN LABEL=EW...
. $HOME/sqlp/scripts/lib.sh
OUT=$1; NP=$2; BIN=$3; shift 3
mkdir -p $OUT
run() { # label ew idx
  waitq
  (cd $2 && echo "load start $(sysctl -n vm.loadavg)" > $OUT/$3-$1.txt &&
   perl -e 'alarm shift; exec @ARGV' 1200 erl -noshell \
     -pa _build/default/lib/*/ebin -pa $BIN -run blockcompile main fixture baseline run \
     >> $OUT/$3-$1.txt 2>&1;
   echo "load end $(sysctl -n vm.loadavg)" >> $OUT/$3-$1.txt)
}
i=1
while [ $i -le $NP ]; do
  for arm in $(order $i "$@"); do run ${arm%%=*} ${arm#*=} $i; done
  i=$((i+1))
done
echo finished > $OUT/done
