#!/bin/bash
# Step 2b driver. Run from ~/bench-shared/prof/step2b on the mini.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
WS=$HOME/bench-shared/bsa/ws
export ERL_LIBS=$WS/_build/default/lib:$WS/_build/default/checkouts:$WS/_checkouts
export ERL_FLAGS="-pa $WS/bench-ebin"
T=$HOME/bench-shared/bsa/tools/sqlite.escript
quiet() { while :; do l=$(sysctl -n vm.loadavg | awk '{print $2}'); \
  awk -v l=$l 'BEGIN{exit !(l<4.5)}' && return; sleep 20; done; }
l5() { sysctl -n vm.loadavg | awk '{print $3}'; }
build() { quiet; a=$(l5); r=$(cd $WS && escript $D/build.escript $1 $2 2>&1 | tail -1); \
  echo "$3 build $1 load $a $(l5) :: $r"; }
timed() { quiet; a=$(l5); r=$(cd $WS && escript $T time words64 $1 x 5 2>&1 | \
  grep -E '^(rounds|min|counts)' | tr '\n' ' '); echo "$2 time $1 load $a $(l5) :: $r"; }
D=$PWD
echo "== start $(date) $(sysctl -n vm.loadavg)"
cd $WS && escript $D/build.escript $D/full.hot $D/full0.unit | tail -1; cd $D
echo "-- null"
for p in 1 2 3; do timed $D/full0.unit N$p-AB-a; timed $D/full0.unit N$p-AB-b; done
for p in 1 2 3; do timed $D/full0.unit N$p-BA-b; timed $D/full0.unit N$p-BA-a; done
echo "-- compile"
for p in 1 2; do build $D/full.hot $D/full.unit C$p-FR; build $D/req.hot $D/req.unit C$p-FR; done
for p in 1 2; do build $D/req.hot $D/req.unit C$p-RF; build $D/full.hot $D/full.unit C$p-RF; done
echo "-- warm"
for p in 1 2 3; do timed $D/full.unit W$p-FR; timed $D/req.unit W$p-FR; done
for p in 1 2 3; do timed $D/req.unit W$p-RF; timed $D/full.unit W$p-RF; done
echo "== end $(date) $(sysctl -n vm.loadavg)"
