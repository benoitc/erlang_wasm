-module(wasm_wasi3_testsuite_SUITE).
-moduledoc """
The official WASI 0.3 tests, `tests/rust/testsuite/wasm32-wasip3/` of the
pinned wasi-testsuite checkout (`scripts/fetch-suites.sh`), run by
`wasi3_testsuite_runner` the way the suite's own runner runs them with
wasmtime. Skipped without the checkout.

`baseline/0` names every case known to fail and what it shows. The suite
fails when a case outside it fails, and when a case in it passes, so the
list is lowered as the host is fixed and never hides a regression.
""".

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-export([all/0, init_per_suite/1, end_per_suite/1]).
-export([wasip3_cases/1, baseline_names_real_cases/1]).


all() -> [wasip3_cases, baseline_names_real_cases].

init_per_suite(Config) ->
    case filelib:is_dir(wasi3_testsuite_runner:dir()) of
        false ->
            {skip, "no wasi-testsuite checkout: run scripts/fetch-suites.sh"};
        true ->
            {ok, _} = application:ensure_all_started(wasm),
            {ok, _} = application:ensure_all_started(inets),
            Config
    end.

end_per_suite(_Config) -> ok.

%% Cases known to fail on this host, each with what it shows. Every one is a
%% difference of this host from the WASI 0.3 specification as these tests
%% read it, found by this suite.
baseline() ->
    #{<<"http-client-trailers">> =>
          "the HTTP/1.1 client (erlang_h1) cannot send a request's "
          "trailers, so they do not reach the server"}.

wasip3_cases(_Config) ->
    Results = [{C, wasi3_testsuite_runner:run_case(C)}
               || C <- wasi3_testsuite_runner:cases()],
    [ct:log("~s: ~p", [C, R]) || {C, R} <- Results, R =/= ok],
    Baseline = baseline(),
    Failed = [{C, R} || {C, R} <- Results, R =/= ok,
                        not is_map_key(C, Baseline)],
    Fixed = [C || {C, ok} <- Results, is_map_key(C, Baseline)],
    ct:log("~p of ~p cases pass, ~p known to fail",
           [length([ok || {_, ok} <- Results]), length(Results),
            map_size(Baseline)]),
    ?assertEqual({[], []}, {Failed, Fixed}).

%% A baseline entry for a case the checkout does not have would never fail.
baseline_names_real_cases(_Config) ->
    ?assertEqual([], maps:keys(baseline()) -- wasi3_testsuite_runner:cases()).
