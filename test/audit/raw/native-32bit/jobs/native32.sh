#!/bin/bash
# PR B: native against the default kind under QuickJS and SQLite.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
B=$HOME/bench-shared/bsa; O=$B/out; R=$O/n32
waitq() { while :; do l=$(sysctl -n vm.loadavg | awk '{print $3}')
  awk -v l=$l 'BEGIN{exit !(l<4.5)}' && break; sleep 20; done; }
run() { # arm kind outfile
  waitq
  case $1 in
    q) ERL_LIBS=$B/base/_build/default/lib escript $B/tools/qjs.escript time $O/qjs.wasm $2 $O/qjs-$2/unit.bin 20 ;;
    i) ERL_LIBS=$B/base/_build/default/lib escript $B/tools/qjs.escript timei $O/qjs.wasm $2 3 ;;
    s) (cd $B/ws && ERL_LIBS=$PWD/_build/default/lib:$PWD/_build/default/checkouts \
         ERL_FLAGS="-pa $PWD/bench-ebin" escript ../tools/sqlite.escript time $2 $O/sqlite-$2/unit.bin x 5) ;;
  esac > $3 2>&1
}
for a in q s i; do
  for set in null native; do
    D=$R/$a-$set; mkdir -p $D
    change=native; [ $set = null ] && change=words64
    for i in $(seq 1 12); do
      if [ $((i % 2)) -eq 1 ]; then run $a words64 $D/$i-base.txt; run $a $change $D/$i-change.txt
      else run $a $change $D/$i-change.txt; run $a words64 $D/$i-base.txt; fi
    done
    echo "$a $set done $(date)"
  done
done
echo "== end $(date)"
