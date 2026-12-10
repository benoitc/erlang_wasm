#!/bin/bash
# On the mini: G3-L and G3-P three times each, the CPython first answers, and
# the gap kernels, three launches each, interleaved.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
T=$HOME/bench-shared/t2cp3; O=$T/out; mkdir -p $O/l $O/p $O/first $O/gap
load5() { sysctl -n vm.loadavg | awk '{print $3}'; }
waitq() { while :; do awk -v l=$(load5) 'BEGIN{exit !(l<4.5)}' && break; sleep 20; done; }
cd $T/change
for i in 1 2 3; do
  waitq; ERL_LIBS=_build/default/lib /usr/bin/time -l escript $T/jobs/lower.escript test/fixtures/lang/py_reactor.wasm > $O/l/$i.txt 2>&1
done
for i in 1 2 3; do
  waitq; rebar3 ct --suite wasm_vm_SUITE --group engine --case a_runaway_loop_yields_and_dies_promptly > $O/p/$i.txt 2>&1
  grep -h -A2 "ticker gap" _build/test/logs/ct_run*/*/run*/*runaway*.html | tail -3 >> $O/p/$i.txt
  rm -rf _build/test/logs/ct_run*
done
for i in 1 2 3; do
  waitq; ERL_LIBS=_build/default/lib escript $T/jobs/pylive.escript first engine x > $O/first/engine-$i.txt 2>&1
  waitq; ERL_LIBS=_build/default/lib escript $T/jobs/pylive.escript first compiled $T/units/py.bin > $O/first/compiled-$i.txt 2>&1
done
erlc -o bench/paths -pa _build/default/lib/wasm/ebin bench/paths/allocwords.erl bench/paths/gapref.erl bench/paths/gap.erl bench/paths/benchlib.erl
for i in 1 2 3; do
  for k in loop fib sieve rmw mandel fnv xorshift indirect brtable; do
    for a in engine compiled interp native; do
      waitq; erl -noshell -pa _build/default/lib/*/ebin -pa bench/paths -run gap main $k $a >> $O/gap/$i.txt 2>&1
    done
  done
done
echo "== once done $(date)"
