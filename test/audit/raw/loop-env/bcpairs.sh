#!/bin/sh
# Interleaved fresh-emulator pairs of blockcompile fixture run.
# usage: bcpairs.sh OUTDIR NPAIRS A_EW B_EW BIN
OUT=$1; NP=$2; A=$3; B=$4; BIN=$5
export PATH=/opt/homebrew/bin:$PATH
mkdir -p $OUT
waitq() {
  while :; do
    L=$(sysctl -n vm.loadavg | awk '{print $3}')
    awk -v l=$L 'BEGIN{exit !(l<2.5)}' && break
    echo "$(date) waiting, load $L" >> $OUT/wait.log
    sleep 20
  done
}
run() { # ew label idx
  waitq
  (cd $1 && echo "load start $(sysctl -n vm.loadavg)" > $OUT/$3-$2.txt &&
   perl -e 'alarm shift; exec @ARGV' 1200 erl -noshell \
     -pa _build/default/lib/*/ebin -pa $BIN -run blockcompile main fixture baseline run \
     >> $OUT/$3-$2.txt 2>&1 &&
   echo "load end $(sysctl -n vm.loadavg)" >> $OUT/$3-$2.txt)
}
i=1
while [ $i -le $NP ]; do
  if [ $((i % 2)) -eq 1 ]; then run $A a $i; run $B b $i
  else run $B b $i; run $A a $i; fi
  i=$((i+1))
done
echo finished > $OUT/done
