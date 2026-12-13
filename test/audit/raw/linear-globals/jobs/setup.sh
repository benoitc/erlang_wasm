#!/bin/bash
# On the mini: unpack and build both trees.
set -euo pipefail
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
T=$HOME/bench-shared/lglob
cd $T
for s in base change; do
  rm -rf $s && mkdir $s && tar -xzf $s.tgz -C $s
  (cd $s && rebar3 compile >/dev/null 2>&1 && echo "built $s")
done
grep -c visible_globals change/include/wasm_validate.hrl base/include/wasm_validate.hrl || true
echo "setup done $(date)"
