#!/bin/zsh -l
umask 022
cd ~/rct
rm -rf a0a; mkdir a0a; tar -xzf a0a.tar.gz -C a0a; (cd a0a && rebar3 compile) > a0a-build.log 2>&1
erlc -o ~/rct boot_floor.erl
B=~/rct/bob
base() { echo "== base $(uptime)" >> floor.out; erl -noshell +S 8 -pa ~/rct/base/_build/default/lib/wasm/ebin $B/beam_on_beam/ebin $B/h1/ebin $B/h2/ebin ~/rct -eval 'boot_pair:run(), halt().' 2>&1 | grep RESULT >> floor.out; }
fl() { echo "== a0a-$1 $(uptime)" >> floor.out; erl -noshell +S 8 -pa ~/rct/a0a/_build/default/lib/wasm/ebin $B/beam_on_beam/ebin $B/h1/ebin $B/h2/ebin ~/rct -eval "boot_floor:run($1), halt()." 2>&1 | grep RESULT >> floor.out; }
rm -f floor.out
base; fl 1000000; fl 4000000
fl 4000000; base; fl 1000000
fl 1000000; fl 4000000; base
echo ALLDONE >> floor.out
