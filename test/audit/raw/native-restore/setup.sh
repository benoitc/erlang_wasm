#!/bin/bash
# On the mini, in ~/bench-shared/nr: unpack and build both trees, add the
# guest fixtures, build the units, file the images once.
set -euo pipefail
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
D=$HOME/bench-shared/nr; B=$HOME/bench-shared/bsa; T2=$HOME/bench-shared/t2cp3
cd "$D"
for s in change base; do
  rm -rf $s && mkdir $s && tar -xzf $s.tgz -C $s
  mkdir -p $s/test/fixtures/lang
  cp $B/py_reactor.wasm "$D/qjs_reactor.wasm" $s/test/fixtures/lang/
  tar -xzf $T2/py_reactor_lib.tgz -C $s/test/fixtures/lang/
  (cd $s && rebar3 compile >/dev/null 2>&1 && echo "built $s")
done
nm change/priv/wasm_mem_nif.so | grep -q wasm_vm_load && echo "change NIF has the engine"
shasum -a 256 change/test/fixtures/lang/*.wasm
rm -rf units img qimg img-base out timed.tsv redo.log progress.log
mkdir -p units img qimg img-base
H=$D/change/test/audit/raw/inferred-profiles/cpython-mark/sets
J() { local t=$1; shift
      (cd "$D/$t" && ERL_LIBS="$D/$t/_build/default/lib" \
         escript "$D/nr.escript" "$@"); }
J change unit py $H/handle-mark.hot words64 $D/units/handle-w.unit
J change unit py $H/entry-mark.hot words64 $D/units/entry-w.unit
J change unit py $H/handle-mark.hot native $D/units/handle-n.unit
J change unit py $H/entry-mark.hot native $D/units/entry-n.unit
J change image py handle $D/img
J change image py entry $D/img
J base image py handle $D/img-base
J change record qjs $D/qimg $D/units/qjs.hot
J change unit qjs $D/units/qjs.hot words64 $D/units/qjs-w.unit
ls -la units img qimg img-base
echo "setup done $(date)"
