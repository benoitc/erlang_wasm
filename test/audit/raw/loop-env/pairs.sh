#!/bin/sh
# Interleaved fresh-emulator pairs of the sqlitebench time arm on the mini.
# usage: pairs.sh OUTDIR NPAIRS ROUNDS A_WS B_WS [A_BIN B_BIN]
OUT=$1; NP=$2; R=$3; A=$4; B=$5
ABIN=${6:-$HOME/sqlp/benchbin}; BBIN=${7:-$ABIN}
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
run() { # ws bin label idx
  waitq
  perl -e 'alarm shift; exec @ARGV' 900 erl -noshell \
    -pa $1/_build/test/lib/*/ebin -pa $1/_build/test/checkouts/*/ebin \
    -pa $1/_build/test/extras/benchmarks -pa $2 \
    -run sqlitebench main time $HOME/sqlp/db $R > $OUT/$4-$3.txt 2>&1
}
i=1
while [ $i -le $NP ]; do
  if [ $((i % 2)) -eq 1 ]; then
    run $A $ABIN a $i; run $B $BBIN b $i
  else
    run $B $BBIN b $i; run $A $ABIN a $i
  fi
  i=$((i+1))
done
echo finished > $OUT/done
