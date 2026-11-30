-module(wasm_tinygo_SUITE).
-moduledoc """
End-to-end acceptance: a component built by TinyGo.

TinyGo sets up its runtime (the heap, the random seed, the package
initialisers, the goroutine scheduler) in `_initialize`, and `wasm-tools
component new` calls it from the start function of a core of its own. Every
export checks that it ran, and traps when it has not. This suite runs TinyGo
0.44's own output for the calculator world, with its default scheduler, and
expects the answers `wasmtime run --invoke` gives.

Rebuild with `scripts/build-tinygo-fixture.sh`; the artefact is committed so
this runs without TinyGo.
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
    Path = filename:join([wasm_spec_runner:fixtures_dir(), "tinygo",
                          "calculator.component.wasm"]),
    case file:read_file(Path) of
        {error, _} -> {skip, "tinygo fixture missing"};
        {ok, Bin} -> [{bin, Bin} | Config]
    end.

end_per_suite(_Config) -> ok.

%% wasmtime gives 42, 42 and -2147483648: the sum wraps, as Go's int32 does.
%% Fail-first: every call trapped with `unreachable', because the core that
%% calls `_initialize' was never built.
exports_answer_as_wasmtime_does(Config) ->
    {ok, I} = instantiate(?config(bin, Config), #{}),
    ?assertEqual({ok, 42}, wasm_component:call(I, ~"add", ?SIG, [20, 22])),
    ?assertEqual({ok, 42}, wasm_component:call(I, ~"multiply", ?SIG, [6, 7])),
    ?assertEqual({ok, -2147483648},
                 wasm_component:call(I, ~"add", ?SIG, [2147483647, 1])),
    ok = wasm_component:destroy(I).

%% Each instance of a prepared component runs `_initialize' itself: it shares
%% nothing with the instance before it.
every_instance_sets_up_its_runtime(Config) ->
    {ok, P} = wasm_component:prepare(?config(bin, Config)),
    lists:foreach(
      fun(N) ->
              {ok, I} = instantiate(P, #{}),
              ?assertEqual({ok, N + 1},
                           wasm_component:call(I, ~"add", ?SIG, [N, 1])),
              ok = wasm_component:destroy(I)
      end, lists:seq(1, 3)).

%% The runtime's start and a call fit in the limits an untrusted guest gets.
runs_under_the_untrusted_limits(Config) ->
    {ok, I} = instantiate(?config(bin, Config), wasm_limits:untrusted()),
    ?assertEqual({ok, 42}, wasm_component:call(I, ~"add", ?SIG, [20, 22])),
    ok = wasm_component:destroy(I).

instantiate(Comp, Opts) ->
    wasm_component:instantiate(Comp, wasi_preview2:command(#{}), Opts).
