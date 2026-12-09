#!/bin/bash
# K3a rerun. Run from ~/bench-shared/prof/step3a on the mini.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
D=$PWD
quiet() { while :; do l=$(sysctl -n vm.loadavg | awk '{print $2}'); \
  awk -v l=$l 'BEGIN{exit !(l<4.5)}' && return; sleep 20; done; }
l5() { sysctl -n vm.loadavg | awk '{print $3}'; }
k() { quiet; a=$(l5); r=$(ERL_LIBS=$D/$1/_build/default/lib erl -noshell -pa $D/kbin -run callk20 main x 2>&1 | tail -1); \
  echo "$2 k $1 load $a $(l5) :: $r"; }
mkdir -p kbin && erlc -o kbin callk20.erl
echo "== start $(date) $(sysctl -n vm.loadavg)"
echo "-- K null"
for p in $(seq 1 15); do k base KN$p-AB-a; k base KN$p-AB-b; k base KN$p-BA-b; k base KN$p-BA-a; done
echo "-- K"
for p in $(seq 1 15); do k base K$p-BC; k change K$p-BC; k change K$p-CB; k base K$p-CB; done
echo "== end $(date) $(sysctl -n vm.loadavg)"
