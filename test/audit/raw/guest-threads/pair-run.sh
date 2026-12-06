#!/bin/zsh -l
umask 022
cd ~/rct
for t in base a0; do rm -rf $t; mkdir $t; done
tar -xzf base.tgz -C base; tar -xzf a0.tar.gz -C a0
for t in base a0; do (cd $t && rebar3 compile) > $t-build.log 2>&1; done
erlc -o ~/rct boot_pair.erl
B=~/rct/bob
one() { echo "== $1 $(uptime)" >> pairs.out; erl -noshell +S 8 -pa ~/rct/$1/_build/default/lib/wasm/ebin $B/beam_on_beam/ebin $B/h1/ebin $B/h2/ebin ~/rct -eval 'boot_pair:run(), halt().' 2>&1 | grep RESULT >> pairs.out; }
rm -f pairs.out
one base; one a0
one a0; one base
one base; one a0
echo ALLDONE >> pairs.out
