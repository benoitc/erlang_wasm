#!/bin/bash
# On the mini: every set, in order, nulls first. Raw output under out/.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
T=$HOME/bench-shared/nifsafe; O=$T/out; J=$T/jobs
load5() { sysctl -n vm.loadavg | awk '{print $3}'; }
waitq() { while :; do awk -v l=$(load5) 'BEGIN{exit !(l<4.5)}' && break; sleep 20; done; }
# One run: wait for a quiet machine, run, and redo (six times at most) if the
# run failed or the load was 8 or more when it ended.
run() { # arm side out
  local a
  for a in 1 2 3 4 5 6; do
    waitq
    { echo "load start $(load5)"; one "$1" "$2"; } > "$3" 2>&1
    local ok=$? end=$(load5)
    echo "load end $end" >> "$3"
    awk -v l=$end 'BEGIN{exit !(l<8)}' && [ $ok -eq 0 ] && return 0
    mv "$3" "$3.redo$a"
  done
  return 1
}
one() {
  local L=_build/default/lib
  case $1 in
    r) (cd $T/$2 && erl -noshell -pa $L/*/ebin -pa bench/paths -run realbench main qjs) ;;
    q) (cd $T/$2 && ERL_LIBS=$L escript $J/qjs.escript time test/fixtures/lang/qjs.wasm engine x 3) ;;
    s) (cd $T/ws-$2 && ERL_LIBS=$PWD/$L:$PWD/_build/default/checkouts \
          ERL_FLAGS="-pa $PWD/bench-ebin" escript $J/sqlite.escript time engine x 5) ;;
    p) (cd $T/$2 && ERL_LIBS=$L escript $J/pylive.escript time engine x) ;;
    m) (cd $T/$2 && ERL_LIBS=$L escript $J/memk.escript) ;;
    f) (cd $T/$2 && ERL_LIBS=$L escript $J/fsk.escript $T/fsdir) ;;
  esac
}
# A set: six pairs in each ordering, alternating.
set_of() { # name arm base_side change_side
  local D=$O/$1; mkdir -p $D
  for i in $(seq 1 12); do
    if [ $((i % 2)) -eq 1 ]; then run $2 $3 $D/$i-base.txt; run $2 $4 $D/$i-change.txt
    else run $2 $4 $D/$i-change.txt; run $2 $3 $D/$i-base.txt; fi
  done
  echo "$1 done $(date)"
}
for s in base change; do (cd $T/$s && erlc -o bench/paths -pa _build/default/lib/wasm/ebin bench/paths/realbench.erl bench/paths/benchlib.erl); done
echo "== start $(date)"
set_of s-null s base base; set_of s s base change
set_of q-null q base base; set_of q q base change
set_of p-null p base base; set_of p p base change
set_of r-null r base base; set_of r r base change
set_of m-null m base base; set_of m m base change
set_of f f base change
for s in base change; do
  (cd $T/$s && erlc -o bench/paths -pa _build/default/lib/wasm/ebin bench/paths/allocwords.erl \
     bench/paths/gapref.erl bench/paths/gap.erl bench/paths/benchlib.erl)
done
mkdir -p $O/gap
for i in 1 2 3; do
  for k in loop fib sieve rmw mandel fnv xorshift indirect brtable; do
    for s in base change; do
      waitq; (cd $T/$s && erl -noshell -pa _build/default/lib/*/ebin -pa bench/paths \
                -run gap main $k engine) >> $O/gap/$s-$i.txt 2>&1
    done
  done
done
echo "== end $(date)"
