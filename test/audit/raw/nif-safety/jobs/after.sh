#!/bin/zsh -l
# After the drive: the engine responsiveness cases, parent and change
# interleaved, three rounds; then the Linux release case three times.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
export DOCKER_HOST=unix://$HOME/.colima/default/docker.sock
T=$HOME/bench-shared/nifsafe; O=$T/out/after; mkdir -p $O
until grep -q "== end" $T/drive.log; do sleep 30; done
CASES=unclocked_work_yields_promptly,a_runaway_loop_yields_and_dies_promptly,straight_line_code_yields_and_dies_promptly
for i in 1 2 3; do for side in parent change; do
  [ $side = parent ] && D=$HOME/rct/ns-parent || D=$T/change
  cd $D; echo "== $i $side $(sysctl -n vm.loadavg)" >> $O/resp.txt
  rebar3 ct --suite test/wasm_vm_SUITE --group engine --case $CASES > $O/resp-$i-$side.log 2>&1
  grep -E "passed|Failed|_gap_us|kill_p99" $O/resp-$i-$side.log >> $O/resp.txt
  d=$(ls -td _build/test/logs/ct_run.*/ | head -1)
  grep -h "ticker gap\|one call" $d/*/run.*/*.html | sed "s/<[^>]*>//g" >> $O/resp.txt
done; done
mkdir -p $O/linux
for side in change parent; do
  docker run --rm -e SIDE=$side -v $T/change:/src:ro -v $HOME/rct/ns-parent/c_src/wasm_mem_nif.c:/parent.c:ro \
    -v $O/linux:/out -w /w erlang:29 bash -lc "
    set -e; mkdir -p /w && tar -C /src --exclude=./_build -cf - . | tar -C /w -xf - && cd /w
    rm -rf priv/*.so priv/*.dSYM
    [ \$SIDE = parent ] && cp /parent.c c_src/wasm_mem_nif.c
    rebar3 compile >/dev/null
    for i in 1 2 3; do
      rebar3 ct --suite=test/wasm_native_memory_SUITE --group=native --case=a_release_does_not_hold_up_mapping > /dev/null 2>&1 || true
      d=\$(ls -td _build/test/logs/ct_run.*/ | head -1)
      echo \"== \$SIDE \$i\" >> /out/release.txt
      grep -h \"longest map\|held_up\|=result\" \$d/*/run.*/*.html \$d/*/run.*/suite.log | sed \"s/<[^>]*>//g\" >> /out/release.txt
    done"
done
echo "after done $(date)" >> $O/resp.txt
