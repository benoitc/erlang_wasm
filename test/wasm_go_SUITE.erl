-module(wasm_go_SUITE).
-moduledoc """
End-to-end acceptance: a component built with Go's own toolchain.

`scripts/build-go-fixture.sh` builds the calculator world as Go 1.27.3 builds
a reactor for `wasip1`, with `//go:wasmexport` exports, and makes it a
component with wasmtime's preview 1 reactor adapter. Go sets up its runtime
in `_initialize`, which the component calls from a core of its own. This
suite expects the answers `wasmtime run --invoke` gives.

The fixture is 1.9 MB of Go runtime, so it is built rather than committed:
the suite skips without it, and fails without it where
`WASM_REQUIRE_GO_FIXTURE` is set, as in CI's Integration job, which builds
it.
""".

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-define(SIG, {[s32, s32], s32}).

all() ->
    [exports_answer_as_wasmtime_does,
     every_instance_sets_up_its_runtime,
     runs_under_the_untrusted_limits].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Path = filename:join([wasm_spec_runner:fixtures_dir(), "go",
                          "calculator.component.wasm"]),
    case file:read_file(Path) of
        {ok, Bin} ->
            [{bin, Bin} | Config];
        {error, _} ->
            Why = "go fixture missing: run scripts/build-go-fixture.sh",
            case os:getenv("WASM_REQUIRE_GO_FIXTURE") of
                V when V =:= false; V =:= ""; V =:= "0" -> {skip, Why};
                _ -> {fail, Why}
            end
    end.

end_per_suite(_Config) -> ok.

%% wasmtime gives 42, 42 and -2147483648: the sum wraps, as Go's int32 does.
exports_answer_as_wasmtime_does(Config) ->
    {ok, I} = instantiate(?config(bin, Config), #{}),
    ?assertEqual({ok, 42}, wasm_component:call(I, ~"add", ?SIG, [20, 22])),
    ?assertEqual({ok, 42}, wasm_component:call(I, ~"multiply", ?SIG, [6, 7])),
    ?assertEqual({ok, -2147483648},
                 wasm_component:call(I, ~"add", ?SIG, [2147483647, 1])),
    ok = wasm_component:destroy(I).

%% Each instance of a prepared component runs `_initialize' itself.
every_instance_sets_up_its_runtime(Config) ->
    {ok, P} = wasm_component:prepare(?config(bin, Config)),
    lists:foreach(
      fun(N) ->
              {ok, I} = instantiate(P, #{}),
              ?assertEqual({ok, N + 1},
                           wasm_component:call(I, ~"add", ?SIG, [N, 1])),
              ok = wasm_component:destroy(I)
      end, lists:seq(1, 3)).

%% Go's runtime starts and a call answers within the limits an untrusted
%% guest gets.
runs_under_the_untrusted_limits(Config) ->
    {ok, I} = instantiate(?config(bin, Config), wasm_limits:untrusted()),
    ?assertEqual({ok, 42}, wasm_component:call(I, ~"add", ?SIG, [20, 22])),
    ok = wasm_component:destroy(I).

instantiate(Comp, Opts) ->
    wasm_component:instantiate(Comp, wasi_preview2:command(#{}), Opts).
