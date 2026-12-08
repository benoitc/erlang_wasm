#!/bin/bash
# Step 3 screen: WORKLOAD SET (null | A2 | A1), three pairs per ordering.
# A run is a fresh emulator; it starts only when the 5-minute load is under
# 4.5, and records the load at both ends.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
B=$HOME/bench-shared/bsa; O=$B/out
w=$1; set=$2
R=$O/s3${TAG}/$w-$set; mkdir -p $R
case $w in
  kernel) base=$O/kernel-native/unit.bin; s2=$O/s2/kernel-native; wk=kernel-native ;;
  qjs)    base=$O/qjs-words64/unit.bin;  s2=$O/s2/qjs-words64; wk=qjs-words64 ;;
  qjsn)   base=$O/qjs-native/unit.bin;   s2=$O/s2/qjs-native; wk=qjs-native ;;
  sqlite) base=$O/sqlite-native/unit.bin; s2=$O/s2/sqlite-native; wk=sqlite-native ;;
esac
case $set in null) change=$base ;; prA) change=$O/prA/units/change-$wk-full.unit ;; *) change=$s2-$set/full/unit.bin ;; esac
[ -f $base ] && [ -f $change ] || { echo "missing unit"; exit 1; }
waitq() {
  while :; do
    l=$(sysctl -n vm.loadavg | awk '{print $3}')
    awk -v l=$l 'BEGIN{exit !(l<4.5)}' && break
    sleep 20
  done
}
run() { # arm unit outfile
  waitq
  case $w in
    kernel) (cd $B/uk && cp $2 priv/unkernel.wasm.native.unit &&
             escript ../tools/time_kernel.escript native $O/APKINDEX.tar.gz) ;;
    qjs) ERL_LIBS=$B/base/_build/default/lib \
           escript $B/tools/qjs.escript time $O/qjs.wasm words64 $2 20 ;;
    qjsn) ERL_LIBS=$B/base/_build/default/lib \
           escript $B/tools/qjs.escript time $O/qjs.wasm native $2 20 ;;
    sqlite) (cd $B/ws && ERL_LIBS=$PWD/_build/default/lib:$PWD/_build/default/checkouts \
             ERL_FLAGS="-pa $PWD/bench-ebin" \
             escript ../tools/sqlite.escript time native $2 x 5) ;;
  esac > $3 2>&1
}
for i in $(seq 1 ${PAIRS:-6}); do
  if [ $((i % 2)) -eq 1 ]; then
    run base $base $R/$i-base.txt; run change $change $R/$i-change.txt
  else
    run change $change $R/$i-change.txt; run base $base $R/$i-base.txt
  fi
  echo "pair $i done $(date)"
done
