# QuickJS, compiled: main, step 1 and step 1b in one sweep, ten sweeps.
. $HOME/sqlp/scripts/lib.sh
cd $S
cp ew-main2/test/fixtures/lang/qjs.wasm ew-i644/test/fixtures/lang/
(cd ew-i644 && rebar3 compile > $S/out/build-ew-i644.log 2>&1)
sh scripts/rbsweep.sh $S/out/q3-qjs 10 $S/benchbin4 main=$S/ew-base4 step1=$S/ew-live4 step1b=$S/ew-i644
