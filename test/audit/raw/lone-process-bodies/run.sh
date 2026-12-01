#!/bin/sh
export PATH=/opt/homebrew/bin:$PATH
R="$HOME/bench-shared/lone"; cd "$R" || exit 1
: > run.log
rm -rf ew-change && mkdir ew-change && tar xzf ew-change.tgz -C ew-change
(cd ew-change && rebar3 compile > ../build-change.log 2>&1; echo "ew-change compile exit $?" >> run.log)
for side in base change; do
  mkdir -p ew-$side/test/fixtures/lang && cp "$HOME/bench-shared/percommit/qjs.wasm" ew-$side/test/fixtures/lang/qjs.wasm
  (cd ew-$side && erlc -o bench/paths -pa _build/default/lib/wasm/ebin bench/paths/benchlib.erl bench/paths/realbench.erl; echo "realbench $side exit $?" >> ../run.log)
  echo "$side lone publish in wasm_instance: $(grep -c publish_generation ew-$side/_build/default/lib/wasm/ebin/wasm_instance.beam)" >> run.log
done
/usr/bin/python3 -I gates.py "$R" "$R/gates.json" > gates.txt 2>&1
echo "all done" >> run.log
