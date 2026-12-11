#!/bin/bash
# On the mini: unpack and build both trees, the SQLite workspace on the
# change tree, the guest fixtures, and the three units.
set -euo pipefail
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
T=$HOME/bench-shared/t2cp3; B=$HOME/bench-shared/bsa
cd $T
for s in base change; do
  rm -rf $s && mkdir $s && tar -xzf $s.tgz -C $s
  mkdir -p $s/test/fixtures/lang
  cp $B/out/qjs.wasm $B/py_reactor.wasm $s/test/fixtures/lang/
  tar -xzf py_reactor_lib.tgz -C $s/test/fixtures/lang/
  (cd $s && rebar3 compile >/dev/null 2>&1 && echo "built $s")
done
nm change/priv/wasm_mem_nif.so | grep -q wasm_vm_load && echo "change NIF has the engine"
# The workspace, on the change tree.
rm -rf ws && rsync -a --exclude _build/default/checkouts $B/ws/ ws/
rm -f ws/_checkouts/wasm && ln -s $T/change ws/_checkouts/wasm
(cd ws && rebar3 compile >/dev/null 2>&1 && echo "built ws")
ls ws/_build/default/checkouts/wasm/priv/wasm_mem_nif.so
mkdir -p units
(cd change && ERL_LIBS=_build/default/lib /usr/bin/time -l escript $T/jobs/qjsunit.escript \
   test/fixtures/lang/qjs.wasm $B/out/qjs.hot $T/units/qjs.bin) > units/qjs.log 2>&1
(cd ws && ERL_LIBS=$PWD/_build/default/lib:$PWD/_build/default/checkouts ERL_FLAGS="-pa $PWD/bench-ebin" \
   /usr/bin/time -l escript $T/jobs/sqlite.escript unit $B/out/sqlite-native/sqlite.hot $T/units/sqlite.bin) > units/sqlite.log 2>&1
(cd change && ERL_LIBS=_build/default/lib /usr/bin/time -l escript $T/jobs/pylive.escript \
   unit $T/jobs/entry-mark.hot $T/units/py.bin) > units/py.log 2>&1
head -1 units/*.log
echo "setup done $(date)"
