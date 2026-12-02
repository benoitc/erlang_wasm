#!/bin/sh
# Builds the trees cbrun.py measures. Run under the bench lock.
C=$HOME/cbench
for t in base null change; do
  rm -rf $C/$t && mkdir -p $C/$t && tar -x -C $C/$t -f $C/$t.tar
  cp $C/$t.commit $C/$t/COMMIT
  mkdir -p $C/$t/test/fixtures/lang
  for f in lua_reactor.wasm qjs_reactor.wasm python.wasm py_reactor.wasm; do
    ln -sf $C/fix/$f $C/$t/test/fixtures/lang/$f
  done
  ln -sfn $C/fix/py_reactor_lib $C/$t/test/fixtures/lang/py_reactor_lib
  cp $C/modulesize.erl $C/$t/bench/paths/
  (cd $C/$t && zsh -lc "rebar3 compile && rebar3 as test compile" > $C/build-$t.log 2>&1) || { echo "build $t failed"; exit 1; }
  (cd $C/$t && zsh -lc "ERL_LIBS=_build/default/lib erlc -o bench/paths bench/paths/modulesize.erl && erlc -o bench/paths -pa _build/test/lib/wasm/ebin -pa _build/test/lib/wasm/examples bench/paths/workerbench.erl") >> $C/build-$t.log 2>&1 || { echo "bench $t failed"; exit 1; }
  echo "$t $(cat $C/$t/COMMIT) nif=$(ls $C/$t/_build/default/lib/wasm/priv/wasi_file_nif.so 2>/dev/null | wc -l | tr -d ' ')"
done
for t in base change; do
  rm -rf $C/uk-$t && mkdir -p $C/uk-$t && tar -x -C $C/uk-$t -f $C/uk2.tar
  cp $C/fix/unkernel.wasm $C/fix/alpine.erofs $C/fix/unkernel.version $C/uk-$t/priv/
  mkdir -p $C/uk-$t/_checkouts && ln -sfn $C/$t $C/uk-$t/_checkouts/wasm
  (cd $C/uk-$t && zsh -lc "rebar3 compile" > $C/build-uk-$t.log 2>&1) || { echo "uk $t failed"; exit 1; }
  [ -e $C/uk-$t/_build/default/lib/wasm ] || ln -s ../checkouts/wasm $C/uk-$t/_build/default/lib/wasm
  (cd $C/uk-$t && zsh -lc "escript $C/$t/scripts/wasm-units.escript _build/default/lib/unkernel_beam" >> $C/build-uk-$t.log 2>&1) || { echo "unit $t failed"; exit 1; }
  (cd $C/uk-$t && zsh -lc "erlc -o . $C/cb_uk.erl") || exit 1
  echo "uk-$t unit $(ls -la $C/uk-$t/priv/unkernel.wasm.unit | awk '{print $5}') wasm $(grep vsn $C/uk-$t/_build/default/lib/wasm/ebin/wasm.app)"
done
