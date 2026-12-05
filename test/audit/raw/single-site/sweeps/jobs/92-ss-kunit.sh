# A-G5 and A-G6: the kernel's 329-function unit, built by base and by the three
# settings, three sweeps: its bytes, its build time and the emulator's peak
# resident size.
. $HOME/sqlp/scripts/lib.sh
cd $S
K=$(cat /tmp/uk-step0.9rrekR/stage-live)/priv
sh ss-sweeps/cmdsweep.sh $S/out/ss-kunit 3 $S/bench-ss "-run kunit main $K/unkernel.wasm $K/unkernel.hot" \
  base=$S/ew-i644 none=$S/ew-ss0 wide=$S/ew-ssw narrow=$S/ew-ssn
