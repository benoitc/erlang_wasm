#!/bin/sh
export PATH=/opt/homebrew/bin:$PATH
R="$HOME/bench-shared/tgsched"; cd "$R" || exit 1
rm -rf ew && mkdir ew && tar xzf ew-main.tgz -C ew && (cd ew && rebar3 compile > ../build.log 2>&1; echo "compile exit $?" >> ../run.log)
erlc tgbench.erl
for round in 1 2 3 4 5; do
  for m in "default.wasm interp" "default.wasm compiled" "none.wasm interp"; do
    l0=$(sysctl -n vm.loadavg | awk '{print $3}')
    set -- $m
    erl -noshell -pa ew/_build/default/lib/*/ebin -pa . -run tgbench main "$R/$1" "$2" | grep RESULT | sed "s/^/round=$round load=$l0 /" >> results.txt
  done
done
echo "all done" >> run.log
