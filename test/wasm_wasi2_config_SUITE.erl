-module(wasm_wasi2_config_SUITE).
-moduledoc """
The `wasi:config/store` host, `wasi_config`, and the `config` option of
`wasi_preview2:command/1`.

`configget`, a component built from text like the other `.wat` fixtures,
reads a key the suite grants and one it does not. wasmtime's own programs
for the interface, `config_get` (a command that reads one key and every
pair) and `p2_cli_serve_config` (a handler that answers with one value), run
when `scripts/build-wasmtime-p2.sh` has built them: they skip in a working
copy without them and fail in the CI job that builds them.
""".

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-define(GRANT, #{~"hello" => ~"world"}).

all() ->
    [a_granted_key_is_some_and_another_none,
     without_the_option_the_component_is_refused,
     a_value_that_is_not_utf8_raises,
     the_standard_hooks_capture_it_and_a_restore_reads_its_own_grant,
     wasmtime_config_get_runs,
     get_all_answers_every_pair,
     wasmtime_handler_answers_the_value].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Config.

end_per_suite(_Config) -> ok.

%% Fail-first: without a host for the interface the component did not link.
a_granted_key_is_some_and_another_none(_Config) ->
    {ok, Inst} = wasm_component:instantiate(
                   fixture(), wasi_preview2:command(#{config => ?GRANT})),
    ?assertEqual({ok, 1}, wasm_component:call(Inst, ~"present", {[], u32}, [])),
    ?assertEqual({ok, 0}, wasm_component:call(Inst, ~"missing", {[], u32}, [])),
    ok = wasm_component:destroy(Inst).

without_the_option_the_component_is_refused(_Config) ->
    ?assertMatch({error, {unresolved_import,
                          {<<"wasi:config/store@0.2.0-rc.1">>, _}}},
                 wasm_component:instantiate(fixture(),
                                            wasi_preview2:command(#{}))).

%% The embedder's values become guest strings; one that is not UTF-8 is
%% refused before any guest runs.
a_value_that_is_not_utf8_raises(_Config) ->
    ?assertError(badarg, wasi_config:imports(#{~"key" => <<255>>})),
    ?assertError(badarg, wasi_config:imports(#{key => ~"value"})).

%% The standard snapshot hooks declare wasi:config/store, so a component that
%% imports it can be captured with them, and an instance restored from the
%% image answers from the grant it is restored with. Fail-first: the hooks did
%% not name the interface, and the capture was refused as
%% `import_not_snapshottable'.
the_standard_hooks_capture_it_and_a_restore_reads_its_own_grant(_Config) ->
    {ok, I} = wasm_component:instantiate(
                fixture(), wasi_preview2:command(#{config => ?GRANT}),
                #{snapshotable => true}),
    ?assertEqual({ok, 1}, wasm_component:call(I, ~"present", {[], u32}, [])),
    {ok, Image} = wasm_component:snapshot(
                    I, #{snapshot_hooks => wasi_preview2:snapshot_hooks()}),
    ok = wasm_component:destroy(I),
    Present = fun(Grant) ->
                      {ok, R} = wasm_component:restore(
                                  Image, wasi_preview2:command(#{config => Grant}),
                                  #{}),
                      Answer = wasm_component:call(R, ~"present", {[], u32}, []),
                      ok = wasm_component:destroy(R),
                      Answer
              end,
    ?assertEqual({ok, 1}, Present(?GRANT)),
    ?assertEqual({ok, 0}, Present(#{})),
    ok = wasm_component:release(Image).

%% wasmtime's command reads `hello' and asserts that `get-all' is exactly
%% that one pair.
wasmtime_config_get_runs(_Config) ->
    with_program("wasmtime-p2", "config_get",
                 fun(Bin) ->
                         ?assertMatch({ok, #{exit_code := 0}},
                                      wasi_preview2:run_command(
                                        Bin, <<>>, #{config => ?GRANT}))
                 end).

%% Another value for `hello' fails `get''s assertion, and one more pair fails
%% `get-all''s: the program sees the grant and the whole grant.
get_all_answers_every_pair(_Config) ->
    with_program("wasmtime-p2", "config_get",
                 fun(Bin) ->
                         ?assertMatch({error, #{class := trap}},
                                      wasi_preview2:run_command(
                                        Bin, <<>>,
                                        #{config => #{~"hello" => ~"x"}})),
                         ?assertMatch({error, #{class := trap}},
                                      wasi_preview2:run_command(
                                        Bin, <<>>,
                                        #{config => #{~"hello" => ~"world",
                                                      ~"a" => ~"b"}}))
                 end).

wasmtime_handler_answers_the_value(_Config) ->
    Request = #{method => <<"GET">>, path => <<"/">>, scheme => <<"http">>,
                authority => <<"localhost">>, headers => [], body => <<>>},
    with_program("wasmtime-p2-serve", "p2_cli_serve_config",
                 fun(Bin) ->
                         ?assertMatch({ok, 200, _, <<"world">>},
                                      wasi_preview2:run_serve(
                                        Bin, Request, #{config => ?GRANT}))
                 end).

fixture() ->
    {ok, Bin} = file:read_file(
                  filename:join([wasm_spec_runner:fixtures_dir(), "component",
                                 "configget.component.wasm"])),
    Bin.

with_program(Dir, Name, Fun) ->
    Path = filename:join([wasm_spec_runner:fixtures_dir(), Dir,
                          Name ++ ".component.wasm"]),
    case file:read_file(Path) of
        {ok, Bin} ->
            Fun(Bin);
        {error, _} ->
            case wasi_p2_runner:missing_fixtures("no " ++ Name) of
                {skip, _} = Skip -> Skip;
                {fail, Why} -> ct:fail(Why)
            end
    end.
