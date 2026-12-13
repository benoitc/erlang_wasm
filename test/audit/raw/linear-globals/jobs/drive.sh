#!/bin/bash
# On the mini: the null, the gate set, then the scaling runs. Raw output
# under out/.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
T=$HOME/bench-shared/lglob; O=$T/out; J=$T/jobs; F=$HOME/rct/ns-final/test/fixtures/lang
load5() { sysctl -n vm.loadavg | awk '{print $3}'; }
waitq() { while :; do awk -v l=$(load5) 'BEGIN{exit !(l<4.5)}' && break; sleep 20; done; }
run() { # side max out
  local a
  for a in 1 2 3 4 5 6; do
    waitq
    { echo "load start $(load5)"; (cd $T/$1 && ERL_LIBS=_build/default/lib escript $J/lgk.escript $F $2); } > "$3" 2>&1
    local ok=$? end=$(load5)
    echo "load end $end" >> "$3"
    awk -v l=$end 'BEGIN{exit !(l<8)}' && [ $ok -eq 0 ] && return 0
    mv "$3" "$3.redo$a"
  done
  return 1
}
set_of() { # name base_side change_side
  local D=$O/$1; mkdir -p $D
  for i in $(seq 1 12); do
    if [ $((i % 2)) -eq 1 ]; then run $2 0 $D/$i-base.txt; run $3 0 $D/$i-change.txt
    else run $3 0 $D/$i-change.txt; run $2 0 $D/$i-base.txt; fi
  done
  echo "$1 done $(date)"
}
echo "== start $(date)"
set_of g-null base base
set_of g base change
mkdir -p $O/scale
for i in 1 2 3; do
  run base 40000 $O/scale/$i-base.txt
  run change 1000000 $O/scale/$i-change.txt
done
echo "== end $(date)"
