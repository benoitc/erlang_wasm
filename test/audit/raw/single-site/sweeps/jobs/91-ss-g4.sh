# A-G4: the compiled fixture's compile, base and the three settings, ten sweeps.
. $HOME/sqlp/scripts/lib.sh
cd $S
sh scripts/bcsweep.sh $S/out/ss-g4 10 $S/bench-ss base=$S/ew-i644 none=$S/ew-ss0 wide=$S/ew-ssw narrow=$S/ew-ssn
