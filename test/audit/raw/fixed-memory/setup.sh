#!/bin/sh
# A memory that cannot grow is one array: build both erlang_wasm trees, the
# kernel tree on the change, check what each runs, then the gates.
R="$HOME/bench-shared/fm"; P="$HOME/bench-shared/pr2"
cd "$R" || exit 1
for t in base change; do
  rm -rf ew-$t && mkdir -p ew-$t/test/fixtures/lang && tar xzf ew-$t.tgz -C ew-$t
  tar xzf "$P/fixtures.tgz" -C ew-$t/test/fixtures/lang
  (cd ew-$t && rebar3 compile > "$R/build-$t.log" 2>&1; echo "ew-$t compile exit $?" >> "$R/setup.log")
done
rm -rf rb && cp -R "$P/rb" rb && cp "$P/qjsbench.beam" . && erlc ukexec.erl ukaot.erl
rm -rf uk && mkdir uk && tar xzf uk.tgz -C uk && cp "$HOME/bench-shared/unkernel.wasm" uk/priv/unkernel.wasm
mkdir -p uk/_checkouts && ln -s "$R/ew-change" uk/_checkouts/wasm
(cd uk && rebar3 compile > "$R/build-uk.log" 2>&1; echo "uk compile exit $?" >> "$R/setup.log")
(cd uk && ERL_LIBS="$R/uk/_build/default/checkouts" /usr/bin/time -l escript _checkouts/wasm/scripts/wasm-units.escript "$R/uk/_build/default/lib/unkernel_beam" >> "$R/setup.log" 2>&1; echo "uk unit exit $?" >> "$R/setup.log")
B="$HOME/bench-shared/ukpair/trim"
for p in "ew-base:$R/ew-base/_build/default/lib/wasm/ebin" "ew-change:$R/ew-change/_build/default/lib/wasm/ebin" \
         "uk-base:$B/_build/default/lib/wasm/ebin" "uk-change:$R/uk/_build/default/checkouts/wasm/ebin"; do
  n=${p%%:*}; d=${p#*:}
  echo "$n single_chunk_shift in wasm_memory.beam: $(grep -c single_chunk_shift $d/wasm_memory.beam)" >> "$R/setup.log"
done
for t in "$B" "$R/uk"; do
  echo "$t: start_preload $(grep -c start_preload $t/_build/default/lib/unkernel_beam/ebin/uk_vm.beam), hot $(wc -l < $t/priv/unkernel.hot | tr -d ' '), unit $(ls -la $t/priv/unkernel.wasm.unit | awk '{print $5}')" >> "$R/setup.log"
done
/usr/bin/python3 -I fm-gates.py "$R" "$B" "$R/uk" "$R/fm.json" > fm.txt 2>&1
/usr/bin/python3 -I quickjs.py "$R" "$HOME/bench-shared/percommit/qjs.wasm" "$R/quickjs.json" > quickjs.txt 2>&1
echo "all done" >> fm.txt
