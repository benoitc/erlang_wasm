# A worker stage for each integration tree: the native memory with this change,
# and that with the paired load. The stage of the native memory alone is the
# one its own gates built.
. $HOME/sqlp/scripts/lib.sh
D=/tmp/uk-step0.9rrekR
for t in int int2; do
  (cd $D/repo-mk && ERLANG_WASM_DIR=$D/ew-$t UK_MEMORY=native make beam-linux-worker > $D/worker-$t.log 2>&1)
  ST=$(grep "beam-linux worker build directory" $D/worker-$t.log | sed 's/.*: //')
  cp $(cat $D/stage-live)/priv/alpine.erofs $ST/priv/
  echo "$ST" > $D/stage-$t
  grep "wasm-units: priv/unkernel\|unkernel.wasm.native.unit\|rror" $D/worker-$t.log
  ls -la $ST/priv/
done
