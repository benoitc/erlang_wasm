# Measurement only: a native unit whose continuation names say what construct
# each one is, then one counted lookup and one windowed lookup.
. $HOME/sqlp/scripts/lib.sh
D=/tmp/uk-step0.9rrekR
O=$S/out/count
mkdir -p $O
ST=$(cat $D/stage-native)
C=$D/stage-count
{
  rm -rf $C && cp -R $ST $C
  mkdir -p $C/count-ebin
  erlc -o $C/count-ebin -I $D/ew-native/include -I $D/ew-native/src -pa $C/_build/default/checkouts/wasm/ebin $D/count/wasm_core.erl
  cd $C
  erl -noshell -pa _build/default/lib/*/ebin -pa _build/default/checkouts/*/ebin -eval '
      true = code:add_patha("count-ebin"),
      io:format("generator ~s~n", [code:which(wasm_core)]),
      {ok, _} = application:ensure_all_started(wasm),
      {ok, H} = wasm:load_file("priv/unkernel.wasm"),
      {ok, Hot} = file:read_file("priv/unkernel.hot"),
      Fs = [binary_to_integer(L) || L <- binary:split(Hot, <<"\n">>, [global, trim_all])],
      {ok, Unit, Info} = wasm:precompile(H, #{functions => Fs, quality => full, memory => native}),
      ok = file:write_file("priv/unkernel.wasm.native.unit", Unit),
      io:format("unit ~p, ~b bytes~n", [Info, byte_size(Unit)]),
      halt().'
  echo "== count $(uptime | sed 's/.*load averages: //')"
  perl -e 'alarm shift; exec @ARGV' 1500 escript $D/count/count.escript $D/APKINDEX.tar.gz $O
  echo "== end $(uptime | sed 's/.*load averages: //')"
} > $O/r1.log 2>&1
