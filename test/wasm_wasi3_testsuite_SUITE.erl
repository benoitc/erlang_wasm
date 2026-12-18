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

-define(OPEN_DIR_TO_CHANGE,
        "open-at of a directory with mutate-directory answers is-directory").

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
    #{<<"filesystem-advise">> =>
          "advise on a directory answers ok, not bad-descriptor",
      <<"filesystem-dotdot">> => ?OPEN_DIR_TO_CHANGE,
      <<"filesystem-flags-and-type">> =>
          "the preopen's flags read read and write, not read and "
          "mutate-directory",
      <<"filesystem-hard-links">> =>
          "link-at with an empty path answers invalid, not no-entry",
      <<"filesystem-metadata-hash">> => ?OPEN_DIR_TO_CHANGE,
      <<"filesystem-mkdir-rmdir">> =>
          "create-directory-at with an empty path answers invalid, not "
          "no-entry",
      <<"filesystem-open-errors">> =>
          "open-at with an empty path answers invalid, not no-entry",
      <<"filesystem-rename">> => ?OPEN_DIR_TO_CHANGE,
      <<"filesystem-set-size">> =>
          "set-size past 2^63 traps in the file NIF instead of answering "
          "an error code",
      <<"filesystem-stat">> =>
          "stat-at through a regular file answers bad-descriptor, not "
          "not-directory",
      <<"filesystem-unlink-errors">> =>
          "unlink-file-at with an empty path answers invalid, not no-entry",
      <<"http-client-chunked">> =>
          "the trailer section of a chunked response does not reach the "
          "guest",
      <<"http-client-path">> =>
          "one of the requests fails with http-response-incomplete",
      <<"http-client-path-none">> =>
          "a request with no path fails with http-request-uri-invalid "
          "rather than being sent as /",
      <<"http-client-trailer-error">> =>
          "a request whose trailers resolve to an error still gets a "
          "response",
      <<"http-client-trailers">> =>
          "a request's trailers do not reach the server",
      <<"http-fields">> =>
          "a header value with invalid syntax is accepted",
      <<"http-request">> =>
          "the scheme other(\"https\") reads back as other, not https",
      <<"http-request-options">> =>
          "a request's options can be changed once the request has them",
      <<"http-response">> =>
          "an invalid status code such as 0 or 600 is accepted"}.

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
