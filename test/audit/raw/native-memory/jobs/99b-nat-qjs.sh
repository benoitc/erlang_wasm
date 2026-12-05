# QuickJS on an ordinary memory, before and after the native kind: compiled
# (six sweeps) and interpreted (six sweeps). The kind is opt-in, so this is
# what a guest that does not ask for it pays.
. $HOME/sqlp/scripts/lib.sh
cd $S
cp ew-i644/test/fixtures/lang/qjs.wasm ew-nat5/test/fixtures/lang/
(cd ew-nat5 && rebar3 compile > $S/out/build-ew-nat5.log 2>&1)
sh scripts/rbsweep.sh $S/out/nat-qjs 6 $S/benchbin4 base=$S/ew-i644 change=$S/ew-nat5
sed 's/realbench main qjs on/realbench main qjs off/' scripts/rbsweep.sh > scripts/rbsweep-off.sh
sh scripts/rbsweep-off.sh $S/out/nat-qjs-off 6 $S/benchbin4 base=$S/ew-i644 change=$S/ew-nat5
