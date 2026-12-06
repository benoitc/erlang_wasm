# The kernel's lookup, step 1b against step 1, one worker stage a side, then a
# native sample of each.
. $HOME/sqlp/scripts/lib.sh
D=/tmp/uk-step0.9rrekR
mkdir -p $S/out/i64
BASE=$(cat $D/stage-live)
(cd $D/repo && ERLANG_WASM_DIR=$D/ew-i64 WASM_NIF=off make beam-linux-worker > $D/worker-i64.log 2>&1)
CHANGE=$(grep "beam-linux worker build directory" $D/worker-i64.log | sed 's/.*: //')
cp $BASE/priv/alpine.erofs $CHANGE/priv/
echo "$CHANGE" > $D/stage-i64
run() { echo "== $1 $(uptime | sed 's/.*load averages: //')"; (cd "$2" && perl -e 'alarm shift; exec @ARGV' 400 escript $D/repo/bench/apk-search/run.escript $D/APKINDEX.tar.gz off time 2>&1 | grep "^lookup\|^unit=\|^otp=\|load_end"); }
native() {
  (cd "$2" && escript $D/repo/bench/apk-search/run.escript $D/APKINDEX.tar.gz off time > $S/out/i64/native-$1.run 2>&1 &)
  sleep 22
  P=$(pgrep -f apk-search/run.escript | head -1)
  sample $P 20 1 -file $S/out/i64/native-$1.txt > /dev/null 2>&1
  while pgrep -f apk-search/run.escript > /dev/null; do sleep 5; done
  escript $D/repo/bench/apk-search/shares.escript $S/out/i64/native-$1.txt > $S/out/i64/shares-$1.txt 2>&1
}
{
  grep "wasm-units: priv/unkernel\|Verified" $D/worker-i64.log
  run change $CHANGE; run base $BASE
  run base $BASE; run change $CHANGE
  run change $CHANGE; run base $BASE
  ls -la $BASE/priv/unkernel.wasm.unit $CHANGE/priv/unkernel.wasm.unit
} > $S/out/i64/r1.log 2>&1
native base $BASE
native change $CHANGE
