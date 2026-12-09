#!/bin/bash
# Step 3a timed gates. Run from ~/bench-shared/prof/step3a on the mini.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
D=$PWD
quiet() { while :; do l=$(sysctl -n vm.loadavg | awk '{print $2}'); \
  awk -v l=$l 'BEGIN{exit !(l<4.5)}' && return; sleep 20; done; }
l5() { sysctl -n vm.loadavg | awk '{print $3}'; }
k() { quiet; a=$(l5); r=$(ERL_LIBS=$D/$1/_build/default/lib erl -noshell -pa $D/kbin -run callk main 2>&1 | tail -1); \
  echo "$2 k $1 load $a $(l5) :: $r"; }
q() { quiet; a=$(l5); WS=$D/ws-$1; r=$(cd $WS && ERL_LIBS=$WS/_build/default/lib:$WS/_build/default/checkouts \
  ERL_FLAGS="-pa $WS/bench-ebin" escript $D/q3a.escript 2>&1 | tail -1); echo "$2 q $1 load $a $(l5) :: $r"; }
mkdir -p kbin && erlc -o kbin callk.erl
echo "== start $(date) $(sysctl -n vm.loadavg)"
echo "-- K null"
for p in 1 2 3; do k base KN$p-AB-a; k base KN$p-AB-b; k base KN$p-BA-b; k base KN$p-BA-a; done
echo "-- K"
for p in 1 2 3; do k base K$p-BC; k change K$p-BC; k change K$p-CB; k base K$p-CB; done
echo "-- Q null"
for p in 1 2 3; do q base QN$p-AB-a; q base QN$p-AB-b; q base QN$p-BA-b; q base QN$p-BA-a; done
echo "-- Q"
for p in 1 2 3; do q base Q$p-BC; q change Q$p-BC; q change Q$p-CB; q base Q$p-CB; done
echo "== end $(date) $(sysctl -n vm.loadavg)"
