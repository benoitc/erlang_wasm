#!/bin/zsh -l
# PR 4 checkpoint 2: the runs raw/realworld/gates.md describes.
# tree.tgz is `git archive' of the commit that recorded the gates.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
B=~/rct/p4g; O=$B/out; R=$O/runs; U=$O/units; T=$B/tree
mkdir -p $R $U
rm -rf $T; mkdir -p $T; tar xzf $B/tree.tgz -C $T
tar xzf ~/rct/ns-final-fix.tgz -C $T
mkdir -p $T/test/fixtures/realworld
cp $B/fixtures/*.wasm $T/test/fixtures/realworld/
(cd $T/test/fixtures/realworld && shasum -a 256 *.wasm) > $O/fixtures.sha256
(cd $T && rebar3 compile > $O/compile.log 2>&1 &&
   erlc -o bench/paths -pa _build/default/lib/wasm/ebin \
     bench/paths/realworld.erl) ||
  { echo "build FAILED" >> $O/driver.log; exit 1; }
cat > $B/rw.sh <<RW
#!/bin/zsh
cd $T && exec erl -noshell -pa _build/default/lib/*/ebin -pa bench/paths \
  -run realworld main "\$@"
RW
chmod +x $B/rw.sh
load5() { sysctl -n vm.loadavg | awk '{print $3}'; }
quiet() {
  while [ "$(awk -v l=$(load5) 'BEGIN{print (l < 4.5)}')" != 1 ]; do
    sleep 15
  done; }
log() { echo "$(date +%T) $*" >> $O/driver.log; }
run() { # out cmd...
  local out=$1; shift
  for a in 1 2 3 4 5 6; do
    quiet; local l0=$(load5)
    "$@" > $out.tmp 2>&1
    local rc=$?; local l1=$(load5)
    echo "load $l0 $l1 rc $rc attempt $a" >> $out.tmp
    if [ $rc -eq 0 ] && awk -v b=$l1 'BEGIN{exit !(b < 8)}'; then
      mv $out.tmp $out; return 0
    fi
    mv $out.tmp $out.fail$a; log "retry $out"
  done; log "GAVE UP $out"; return 1; }
P=(markdown jaq blake3 blake3_simd plugin)
log "start $(sysctl -n vm.loadavg)"
# What a run on the benchmark input executes, tier off: the unit's functions.
for p in $P; do run $O/profile-$p $B/rw.sh profile $p $U/$p.fns; done
log "profiles done"
for i in 1 2 3 4 5 6; do
  for p in $P; do
    for k in words64 native; do
      run $R/build-$p-$k-$i $B/rw.sh build $p $k $U/$p.fns $U/$p-$k-$i.unit
    done
  done
done
log "builds done"
for i in 1 2 3 4 5 6; do
  for p in $P; do
    run $R/run-$p-interp-$i $B/rw.sh run $p interp none
    run $R/run-$p-compiled-$i $B/rw.sh run $p compiled $U/$p-words64-1.unit
    run $R/run-$p-native-$i $B/rw.sh run $p native $U/$p-native-1.unit
  done
done
log "programs done"
# P4-C: what a release ships, built once, then six fresh starts from it.
rm -rf $O/ship; mkdir -p $O/ship
run $O/python-setup $B/rw.sh python-setup $O/ship \
  $T/test/audit/raw/inferred-profiles/cpython-mark/sets/handle-mark.hot
for i in 1 2 3 4 5 6; do
  run $R/python-run-$i /usr/bin/time -p $B/rw.sh python-run $O/ship
done
log "== end $(sysctl -n vm.loadavg)"
