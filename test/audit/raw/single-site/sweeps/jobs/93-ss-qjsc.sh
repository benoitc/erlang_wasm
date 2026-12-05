# A-G3 and A-G6 for QuickJS: its hot set compiled behind one interpreted run,
# base and the three settings, six sweeps.
. $HOME/sqlp/scripts/lib.sh
cd $S
sh ss-sweeps/cmdsweep.sh $S/out/ss-qjsc 6 $S/bench-ss "-run qjscompile main" \
  base=$S/ew-i644 none=$S/ew-ss0 wide=$S/ew-ssw narrow=$S/ew-ssn
