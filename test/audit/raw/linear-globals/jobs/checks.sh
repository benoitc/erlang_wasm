#!/bin/zsh -l
# Every required check for linear-globals on the mini, after the timed
# drive: compile, lint, xref, dialyzer, the full suites, ex_doc, and the
# strict docs and architecture suites.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
T=~/rct/lg-full; L=~/rct/lg-logs; rm -rf $T $L; mkdir -p $T $L
until grep -q "== end" ~/bench-shared/lglob/drive.log 2>/dev/null; do sleep 30; done
tar xzf ~/rct/lg-full.tgz -C $T && tar xzf ~/rct/ns-final-fix.tgz -C $T
cd $T
step() { echo "-- $1 $(date +%T) $(sysctl -n vm.loadavg)" >> $L/steps.log; }
step compile;  rebar3 compile > $L/compile.log 2>&1; echo "exit $?" >> $L/compile.log
step lint;     rebar3 lint > $L/lint.log 2>&1; echo "exit $?" >> $L/lint.log
step xref;     rebar3 xref > $L/xref.log 2>&1; echo "exit $?" >> $L/xref.log
step dialyzer; rebar3 dialyzer > $L/dialyzer.log 2>&1; echo "exit $?" >> $L/dialyzer.log
step ct;       rebar3 ct > $L/ct.log 2>&1; echo "exit $?" >> $L/ct.log
cp -R $(ls -td _build/test/logs/ct_run.*/ | head -1) $L/ct-logs 2>/dev/null
step exdoc;    rebar3 ex_doc > $L/exdoc.log 2>&1; echo "exit $?" >> $L/exdoc.log
step docs
WASM_DOCS_STRICT=1 WASM_DOCS_FIXTURES=qjs,python,qjs_reactor,lua_reactor \
  rebar3 ct --suite test/wasm_docs_SUITE,test/wasm_architecture_SUITE > $L/docs.log 2>&1
echo "exit $?" >> $L/docs.log
step done
