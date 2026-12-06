# A-R and B-R: what one later lookup calls, on each of the three stages.
. $HOME/sqlp/scripts/lib.sh
D=/tmp/uk-step0.9rrekR
for arm in native int int2; do
  O=$S/out/uk-count/$arm
  mkdir -p $O
  (cd $(cat $D/stage-$arm) && perl -e 'alarm shift; exec @ARGV' 1500 escript $D/count/count.escript $D/APKINDEX.tar.gz $O) > $O/run.log 2>&1
done
