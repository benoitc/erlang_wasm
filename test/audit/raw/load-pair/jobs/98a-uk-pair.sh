# Not a gate: the paired load on the native memory alone, without the
# single-site change the gates measured it on top of. Six sweeps.
. $HOME/sqlp/scripts/lib.sh
D=/tmp/uk-step0.9rrekR
OUT=$S/out/uk-pair
mkdir -p $OUT
(cd $D/repo-mk && ERLANG_WASM_DIR=$D/ew-pair UK_MEMORY=native make beam-linux-worker > $D/worker-pair.log 2>&1)
ST=$(grep "beam-linux worker build directory" $D/worker-pair.log | sed 's/.*: //')
cp $(cat $D/stage-live)/priv/alpine.erofs $ST/priv/
echo "$ST" > $D/stage-pair
run() { # stage
  echo "load start $(sysctl -n vm.loadavg)"
  (cd $1 && UK_MEMORY=native perl -e 'alarm shift; exec @ARGV' 600 escript $D/repo-mk/bench/apk-search/run.escript $D/APKINDEX.tar.gz off time 2>&1 |
     grep "^lookup\|^unit=\|^otp=\|^memory=\|apk-search")
  echo "load end $(sysctl -n vm.loadavg)"
}
i=1
while [ $i -le 6 ]; do
  for arm in $(order $i native pair); do
    waitq
    run $(cat $D/stage-$arm) > $OUT/$i-$arm.txt 2>&1
  done
  i=$((i+1))
done
echo finished > $OUT/done
