#!/bin/zsh -l
umask 022
cd ~/rct
for c in a11eca0 9b85b76 cecf7cf; do
  rm -rf g2-$c; mkdir g2-$c; tar -xzf g2-$c.tgz -C g2-$c; tar -xzf rct-fixtures.tgz -C g2-$c
done
rm -rf base2; mkdir base2; tar -xzf base2.tgz -C base2; (cd base2 && rebar3 compile) > base2-build.log 2>&1
for c in cecf7cf a11eca0 9b85b76; do
  cd ~/rct/g2-$c
  { for s in compile lint xref dialyzer ct; do
      echo "=== $s"; rebar3 $s; echo "=== $s exit=$?"; done; } > ~/rct/g2-$c.log 2>&1
done
cd ~/rct
B=~/rct/bob
base() { echo "== base $(uptime)" >> boots2.out; erl -noshell +S 8 -pa ~/rct/base2/_build/default/lib/wasm/ebin $B/beam_on_beam/ebin $B/h1/ebin $B/h2/ebin ~/rct -eval 'boot_pair:run(), halt().' 2>&1 | grep RESULT >> boots2.out; }
pr() { echo "== pr-$1 $(uptime)" >> boots2.out; erl -noshell +S 8 -pa ~/rct/g2-cecf7cf/_build/default/lib/wasm/ebin $B/beam_on_beam/ebin $B/h1/ebin $B/h2/ebin ~/rct -eval "boot_floor:run($1), halt()." 2>&1 | grep RESULT >> boots2.out; }
rm -f boots2.out
base; pr 233; pr 4000000
pr 4000000; base; pr 233
pr 233; pr 4000000; base
echo ALLDONE >> boots2.out
