# The three settings of the cap grid, one tree each, from one source archive.
. $HOME/sqlp/scripts/lib.sh
cd $S
build() { # tree options
  cp ew-i644/test/fixtures/lang/qjs.wasm $1/test/fixtures/lang/
  (cd $1 && ERL_COMPILER_OPTIONS="$2" rebar3 compile > $S/out/build-$1.log 2>&1)
  (cd $1 && erl -noshell -pa _build/default/lib/wasm/ebin -eval \
     'io:format("~s ~p~n", [code:which(wasm_core), [O || {d, _, _} = O <- proplists:get_value(options, wasm_core:module_info(compile))]]), halt().')
}
build ew-ss0 '[]'
build ew-ssw "[{d,'IN_PLACE_CAP',2048},{d,'IN_PLACE_BUDGET',8192}]"
build ew-ssn "[{d,'IN_PLACE_CAP',512},{d,'IN_PLACE_BUDGET',2048}]"
mkdir -p bench-ss && cp ew-ss0/bench/paths/blockcompile.erl ew-ss0/bench/paths/benchlib.erl ss-sweeps/qjscompile.erl ss-sweeps/kunit.erl bench-ss/ &&
  (cd bench-ss && erlc -pa ../ew-ss0/_build/default/lib/wasm/ebin *.erl)
ls bench-ss
