#!/bin/zsh -l
# Every check for nif-safety on the mini, in order, one log each, after the
# timed work: the required checks, the full suites, the check and switch
# builds, then AddressSanitizer, UndefinedBehaviorSanitizer and
# ThreadSanitizer in containers on a copy that never ran a suite.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
export DOCKER_HOST=unix://$HOME/.colima/default/docker.sock
T=~/rct/ns-final; C=~/rct/ns-final-san; L=~/rct/ns-final-logs; rm -rf $L; mkdir -p $L
until [ -f ~/bench-shared/nifsafe/diag/attr/done2 ]; do sleep 30; done
step() { echo "== $1 $(date +%T) $(sysctl -n vm.loadavg)" >> $L/steps.log; }
NIF=test/wasi_nif_SUITE,test/wasi_SUITE,test/wasi_file_stream_SUITE,test/wasi_dir_entries_SUITE,test/wasi_p1_iovec_SUITE
MEM=test/wasm_native_memory_SUITE
ENG=test/wasm_vm_SUITE,test/wasm_vm_prop_SUITE
cd $T
step compile;  rebar3 compile > $L/compile.log 2>&1; echo "exit $?" >> $L/compile.log
step lint;     rebar3 lint > $L/lint.log 2>&1; echo "exit $?" >> $L/lint.log
step xref;     rebar3 xref > $L/xref.log 2>&1; echo "exit $?" >> $L/xref.log
step dialyzer; rebar3 dialyzer > $L/dialyzer.log 2>&1; echo "exit $?" >> $L/dialyzer.log
step build-nif; scripts/test-build-nif.sh > $L/build-nif.log 2>&1; echo "exit $?" >> $L/build-nif.log
step ct;       rebar3 ct > $L/ct.log 2>&1; echo "exit $?" >> $L/ct.log
cp -R $(ls -td _build/test/logs/ct_run.*/ | head -1) $L/ct-logs 2>/dev/null
step check
rm -rf _build/test priv/wasi_file_nif.so priv/wasm_mem_nif.so
WASM_NIF_CFLAGS="-DWASM_NIF_STACK_CHECK -DWASM_NIF_FAULTS -O0 -fno-inline" WASM_NIF_FAULTS=1 \
  zsh -c "rebar3 compile && rebar3 ct --suite=$NIF,$MEM,$ENG" > $L/check.log 2>&1
echo "exit $?" >> $L/check.log
step switch
rm -rf _build/test priv/wasi_file_nif.so priv/wasm_mem_nif.so
WASM_NIF_CFLAGS=-DWASM_VM_SWITCH zsh -c "rebar3 compile && rebar3 ct --suite=$ENG" > $L/switch.log 2>&1
echo "exit $?" >> $L/switch.log
rm -rf _build/test priv/wasi_file_nif.so priv/wasm_mem_nif.so; rebar3 compile > /dev/null 2>&1
cd $C
for san in address undefined; do
  step $san
  WASM_SANITIZER=$san scripts/sanitize.sh > $L/$san.log 2>&1; echo "exit $?" >> $L/$san.log
done
step tsan
mkdir -p $L/tsan-out
docker run --rm --security-opt seccomp=unconfined -e WASM_VM_MUTANTS=2000 -v $C:/src:ro \
  -v ~/rct/run-tsan.sh:/run.sh:ro -v $L/tsan-out:/out wasm-tsan:29.1.2 \
  setarch "$(uname -m)" -R bash /run.sh > $L/tsan.log 2>&1
echo "exit $?" >> $L/tsan.log
step done
