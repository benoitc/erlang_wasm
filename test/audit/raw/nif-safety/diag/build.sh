#!/bin/bash
# Three copies of the change tree, each with one part of it taken out.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
T=$HOME/bench-shared/nifsafe; D=$T/diag
for v in vA vB vC; do
  rm -rf $T/$v && rsync -a --exclude _build --exclude priv/*.so $T/change/ $T/$v/
  cp $D/vm-$v.c $T/$v/c_src/wasm_vm.c
  [ $v = vB ] && cp $D/wasm_mem.h $D/wasm_mem_nif.c $T/$v/c_src/
  (cd $T/$v && rebar3 compile >/dev/null 2>&1 && echo "built $v")
done
