#!/bin/zsh -l
umask 022
cd ~/rct
rm -rf a0r; mkdir a0r; tar -xzf a0r.tar.gz -C a0r; (cd a0r && rebar3 compile) > a0r-build.log 2>&1
B=~/rct/bob
one() { echo "== $1 $(uptime)" >> rot.out; erl -noshell +S 8 -pa ~/rct/$1/_build/default/lib/wasm/ebin $B/beam_on_beam/ebin $B/h1/ebin $B/h2/ebin ~/rct -eval 'boot_pair:run(), halt().' 2>&1 | grep RESULT >> rot.out; }
rm -f rot.out
one base; one a0; one a0r
one a0r; one base; one a0
one a0; one a0r; one base
one base; one a0r; one a0
echo ALLDONE >> rot.out
