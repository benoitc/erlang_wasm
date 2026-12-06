# A-U, B-U and the end gate in one sweep: the kernel's lookup on a native
# memory, alone, with this change, and with the paired load as well. Six
# sweeps, forwards on odd ones and backwards on even ones.
. $HOME/sqlp/scripts/lib.sh
D=/tmp/uk-step0.9rrekR
OUT=$S/out/uk-sweep
mkdir -p $OUT
run() { # stage
  echo "load start $(sysctl -n vm.loadavg)"
  (cd $1 && UK_MEMORY=native perl -e 'alarm shift; exec @ARGV' 600 escript $D/repo-mk/bench/apk-search/run.escript $D/APKINDEX.tar.gz off time 2>&1 |
     grep "^lookup\|^unit=\|^otp=\|^memory=\|apk-search")
  echo "load end $(sysctl -n vm.loadavg)"
}
i=1
while [ $i -le 6 ]; do
  for arm in $(order $i native int int2); do
    waitq
    run $(cat $D/stage-$arm) > $OUT/$i-$arm.txt 2>&1
  done
  i=$((i+1))
done
echo finished > $OUT/done
