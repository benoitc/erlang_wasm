#!/bin/zsh -l
# Parallel precompile, checkpoint 2: build both trees and their workspaces.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
B=~/rct/p1
for t in base change; do
  rm -rf $B/$t; mkdir -p $B/$t; tar xzf $B/$t.tgz -C $B/$t
  tar xzf ~/rct/ns-final-fix.tgz -C $B/$t
  (cd $B/$t && rebar3 compile > $B/out/$t-compile.log 2>&1 && \
     erlc -o bench/paths -pa _build/default/lib/wasm/ebin \
       bench/paths/benchlib.erl bench/paths/realbench.erl) || echo "$t tree FAILED"
  W=$B/ws-$t; rm -rf $W; mkdir -p $W
  rsync -a --exclude _build --exclude _checkouts ~/bench-shared/bsa/ws/ $W/
  mkdir -p $W/_checkouts; ln -s $B/$t $W/_checkouts/wasm
  (cd $W && rebar3 compile > $B/out/ws-$t-compile.log 2>&1) || echo "ws-$t FAILED"
done
cp ~/bench-shared/bsa/tools/qjs.escript ~/bench-shared/bsa/tools/sqlite.escript $B/tools/
cp ~/bench-shared/bsa/out/qjs.hot $B/sets/qjs.hot
mkdir -p $B/py && ln -sfn $B/base/test/fixtures/lang $B/py/fixtures
echo setup-done
