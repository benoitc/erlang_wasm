#!/bin/sh
# PR 1 timed gates on the mini: G1.3 and G1.4 (quickjs.py), then G1.5, the
# perinstr global rows on both builds and both tiers, three launches each,
# each launch started and ended below load 8.
R="$1"
cd "$R" || exit 1
/usr/bin/python3 quickjs.py "$R" "$HOME/bench-shared/percommit/qjs.wasm" "$R/quickjs.json" > "$R/quickjs.txt" 2>&1
quiet() { while :; do L=$(sysctl -n vm.loadavg | awk '{print $3}'); awk "BEGIN{exit !($L < 8)}" && return; sleep 15; done; }
: > "$R/perinstr.txt"
for side in base change; do for tier in on off; do for n in 1 2 3; do
  quiet; L0=$(sysctl -n vm.loadavg | awk '{print $3}')
  OUT=$( (cd "$R/ew-$side" && ERL_LIBS="$R/ew-$side/_build/default/lib" /opt/homebrew/bin/erl -noshell -pa "$R/pi" -run perinstr main $tier global) 2>&1)
  L1=$(sysctl -n vm.loadavg | awk '{print $3}')
  printf '## side=%s tier=%s launch=%s load=%s/%s\n%s\n' "$side" "$tier" "$n" "$L0" "$L1" "$OUT" >> "$R/perinstr.txt"
done; done; done
echo done >> "$R/quickjs.txt"
