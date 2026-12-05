# The compiled fixture, main against step 1, ten sweeps.
. $HOME/sqlp/scripts/lib.sh
cd $S
sh scripts/bcsweep.sh $S/out/q3-g4 10 $S/bench-live4 main=$S/ew-base4 step1=$S/ew-live4
