# N0 and A-G1: QuickJS, compiled: base, a second copy of it, and the change,
# ten sweeps. CHANGE names the tree of the chosen setting.
. $HOME/sqlp/scripts/lib.sh
cd $S
CHANGE=${CHANGE:-ew-ssw}
[ -d ew-null5/_build ] || rsync -a --exclude _build ew-i644/ ew-null5/
(cd ew-null5 && rebar3 compile > $S/out/build-ew-null5.log 2>&1)
sh scripts/rbsweep.sh $S/out/ss-qjs 10 $S/benchbin4 base=$S/ew-i644 null=$S/ew-null5 change=$S/$CHANGE
