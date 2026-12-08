#!/bin/bash
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
# Step 2: every Track A variant's unit, captured Core and 'S' counts.
B=$HOME/bench-shared/bsa
O=$B/out/s2
[ -n "$1" ] || exit 2
mkdir -p $O
export ERL_LIBS=$B/proto/_build/default/lib
A1=T1,T2a,T2b,T2c,T2d
A1v=T1,T2a,T2b,T2cv,T2d
A2=$A1,T3a,T3b,T3c
variants_native="none: A1:$A1 A2:$A2"
variants_words64="none: A1:$A1 A2:$A2"
wasm_of() { case $1 in kernel) echo $B/uk/priv/unkernel.wasm;; qjs) echo $B/out/qjs.wasm;;
  sqlite) echo $B/ws/_build/default/lib/wasm_sqlite/priv/wasm_sqlite.wasm;; esac; }
hot_of() { case $1 in kernel) echo $B/uk/priv/unkernel.hot;; qjs) echo $B/out/qjs.hot;;
  sqlite) echo $B/out/sqlite-$2/sqlite.hot;; esac; }
echo "== start $(date) $(sysctl -n vm.loadavg)"
w=$1
{
  for k in native words64; do
    eval "vs=\$variants_$k"
    for v in $vs; do
      name=${v%%:*}; items=${v#*:}
      D=$O/$w-$k-$name; mkdir -p $D
      [ -f $D/baseline/unit.bin ] && continue
      for q in full baseline; do
        case "$q:$name" in baseline:none|baseline:A1|baseline:A1v|baseline:A2|full:*) ;; *) continue;; esac
        BSA_ITEMS=$items escript $B/tools/capture.escript $(wasm_of $w) $(hot_of $w $k) $k $q $D/$q > $D/$q.log 2>&1
        escript $B/tools/scope.escript $D/$q/core-1.bin $D/$q/scope.term $q >> $D/$q.log 2>&1
        case $name in none|A1|A2) ;; *) rm -f $D/$q/core-*.bin;; esac
        if [ "$name:$q" = none:full ]; then
          cmp -s $D/full/unit.bin $B/out/$w-$k/unit.bin && echo "$w $k none: SAME AS BASE" || echo "$w $k none: DIFFERS FROM BASE"
        fi
        echo "$w $k $name $q [$items]: $(head -1 $D/$q.log) | $(tail -1 $D/$q.log)"
      done
    done
  done
}
echo "== end $(date) $(sysctl -n vm.loadavg)"
