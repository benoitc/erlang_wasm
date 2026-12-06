# The price of each instruction, step 1b against step 1, three fresh emulators a side.
. $HOME/sqlp/scripts/lib.sh
cd $S
mkdir -p out/i64
for t in live4 i644; do
  mkdir -p bench-pi-$t && erlc -o bench-pi-$t -pa ew-$t/_build/default/lib/wasm/ebin ew-i644/bench/paths/perinstr.erl
done
OUT=$S/out/i64
for i in 1 2 3; do
  for t in live4 i644; do
    waitq
    (cd ew-$t && echo "load start $(sysctl -n vm.loadavg)" > $OUT/perinstr-$t-$i.txt &&
     perl -e 'alarm shift; exec @ARGV' 1800 erl -noshell -pa _build/default/lib/*/ebin -pa $S/bench-pi-$t \
       -run perinstr main on >> $OUT/perinstr-$t-$i.txt 2>&1;
     echo "load end $(sysctl -n vm.loadavg)" >> $OUT/perinstr-$t-$i.txt)
  done
done
