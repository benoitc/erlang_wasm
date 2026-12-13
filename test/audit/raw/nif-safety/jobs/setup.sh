#!/bin/bash
# On the mini: unpack and build both trees with the guest fixtures, a
# wasm_storage workspace on each, and the file kernels' tree.
set -euo pipefail
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
T=$HOME/bench-shared/nifsafe; B=$HOME/bench-shared/bsa
P=$HOME/bench-shared/t2cp3/py_reactor_lib.tgz
cd $T
for s in base change; do
  rm -rf $s && mkdir $s && tar -xzf $s.tgz -C $s
  mkdir -p $s/test/fixtures/lang
  cp $B/out/qjs.wasm $B/py_reactor.wasm $s/test/fixtures/lang/
  tar -xzf $P -C $s/test/fixtures/lang/
  (cd $s && rebar3 compile >/dev/null 2>&1 && echo "built $s")
  rm -rf ws-$s && rsync -a --exclude _build/default/checkouts $B/ws/ ws-$s/
  rm -f ws-$s/_checkouts/wasm && ln -s $T/$s ws-$s/_checkouts/wasm
  (cd ws-$s && rebar3 compile >/dev/null 2>&1 && echo "built ws-$s")
done
grep -c REMAP_SLICE change/c_src/wasm_mem_nif.c base/c_src/wasm_mem_nif.c || true
rm -rf fsdir && mkdir -p fsdir/a/b/c fsdir/big
echo x > fsdir/f.txt; echo y > fsdir/a/b/c/g.txt
(cd fsdir/big && seq 1 20000 | xargs touch)
echo "setup done $(date)"
