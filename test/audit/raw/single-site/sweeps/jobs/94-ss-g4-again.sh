# A-G4 a second time, with a null arm: thirty sweeps.
. $HOME/sqlp/scripts/lib.sh
cd $S
rsync -a --exclude _build ew-i644/ ew-null5/
(cd ew-null5 && rebar3 compile > $S/out/build-ew-null5.log 2>&1)
sh scripts/bcsweep.sh $S/out/ss-g4b 30 $S/bench-ss base=$S/ew-i644 null=$S/ew-null5 none=$S/ew-ss0 wide=$S/ew-ssw narrow=$S/ew-ssn
