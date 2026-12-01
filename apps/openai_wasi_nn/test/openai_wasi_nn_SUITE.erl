%% @doc
%% A component that imports `wasi:nn` runs against `openai_wasi_nn`,
%% with the endpoint answered by `mock_openai` on loopback.
%%
%% The two guests in `test/fixtures/` are copied unchanged from
%% `test/fixtures/component/` of this repository, where their Rust sources
%% live. `wasinn.component.wasm` is a library guest whose `run` export
%% loads a model by name, runs it on the input and answers every output.
%% `nncommand.component.wasm` is a `wasi:cli/command` that runs the
%% model named `echo` on stdin and writes the first output to stdout.
%%
%% The first cases call the backend directly against the mock; the
%% rest run the guests. Every case runs in a process of its own, so the
%% host table of erlang_wasm, which lives in the process dictionary,
%% starts empty.
%% @end
-module(openai_wasi_nn_SUITE).
-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include_lib("public_key/include/public_key.hrl").

-export([
    all/0,
    init_per_suite/1,
    end_per_suite/1,
    init_per_testcase/2,
    end_per_testcase/2
]).

-export([
    a_completion_answers_its_output_tensor/1,
    the_request_carries_model_messages_and_auth/1,
    request_opts_are_merged_into_the_body/1,
    no_authorization_header_without_an_api_key/1,
    an_embedding_comes_back_as_fp32/1,
    http_statuses_map_to_error_codes/1,
    a_malformed_answer_is_a_runtime_error/1,
    an_unreachable_endpoint_is_a_runtime_error/1,
    a_slow_endpoint_is_a_timeout/1,
    bad_inputs_are_invalid_argument/1,
    an_unknown_name_is_not_found/1,
    malformed_backend_opts_are_invalid_argument/1,
    a_command_runs_a_model/1,
    a_library_guest_runs_a_model/1,
    a_name_outside_the_grant_is_not_found/1,
    without_the_option_the_import_is_missing/1,
    nothing_is_left_live_after_a_run/1,
    https_with_a_private_ca_answers/1,
    https_without_the_ca_fails_closed/1
]).

-define(OUTPUT,
    {record, [
        {<<"name">>, string},
        {<<"dimensions">>, {list, u32}},
        {<<"ty">>, string},
        {<<"data">>, {list, u8}}
    ]}
).

-define(CHAT, <<"/v1/chat/completions">>).
-define(EMBED, <<"/v1/embeddings">>).
-define(PROMPT, <<"the quick brown fox">>).
-define(REPLY, <<"jumps over the lazy dog">>).
-define(VECTOR, [1.5, -2.25, 3.0]).

all() ->
    [
        a_completion_answers_its_output_tensor,
        the_request_carries_model_messages_and_auth,
        request_opts_are_merged_into_the_body,
        no_authorization_header_without_an_api_key,
        an_embedding_comes_back_as_fp32,
        http_statuses_map_to_error_codes,
        a_malformed_answer_is_a_runtime_error,
        an_unreachable_endpoint_is_a_runtime_error,
        a_slow_endpoint_is_a_timeout,
        bad_inputs_are_invalid_argument,
        an_unknown_name_is_not_found,
        malformed_backend_opts_are_invalid_argument,
        a_command_runs_a_model,
        a_library_guest_runs_a_model,
        a_name_outside_the_grant_is_not_found,
        without_the_option_the_import_is_missing,
        nothing_is_left_live_after_a_run,
        https_with_a_private_ca_answers,
        https_without_the_ca_fails_closed
    ].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(openai_wasi_nn),
    {ok, _} = application:ensure_all_started(wasm),
    {ok, Component} = file:read_file(fixture_path("wasinn")),
    {ok, Command} = file:read_file(fixture_path("nncommand")),
    [{component, Component}, {command, Command} | Config].

end_per_suite(_Config) ->
    _ = application:stop(openai_wasi_nn),
    ok.

%% The mock belongs to the test case process: a port and an ETS table
%% die with their owner, and the test case process is alive for the
%% whole case.
init_per_testcase(_Case, Config) ->
    {ok, Mock} = mock_openai:start(#{
        ?CHAT => {200, completion_json(?REPLY), 0},
        ?EMBED => {200, embedding_json(?VECTOR), 0}
    }),
    [{mock, Mock} | Config].

end_per_testcase(_Case, Config) ->
    mock_openai:stop(?config(mock, Config)),
    ok.

%% ============================================================================
%% The backend, called directly
%% ============================================================================

a_completion_answers_its_output_tensor(Config) ->
    ?assertMatch(
        {ok, [{<<"output">>, #{type := u8, data := ?REPLY}}]},
        run_direct(Config, <<"chat">>, ?PROMPT)
    ).

the_request_carries_model_messages_and_auth(Config) ->
    {ok, _} = run_direct(Config, <<"chat">>, ?PROMPT),
    [{Method, Path, Headers, Body}] =
        mock_openai:requests(?config(mock, Config)),
    ?assertEqual(<<"POST">>, Method),
    ?assertEqual(?CHAT, Path),
    ?assertEqual(<<"Bearer test-key">>, maps:get(<<"authorization">>, Headers)),
    ?assertEqual(<<"application/json">>, maps:get(<<"content-type">>, Headers)),
    Json = json:decode(Body),
    ?assertEqual(<<"test-model">>, maps:get(<<"model">>, Json)),
    ?assertEqual(false, maps:get(<<"stream">>, Json)),
    ?assertEqual(
        [#{<<"role">> => <<"user">>, <<"content">> => ?PROMPT}],
        maps:get(<<"messages">>, Json)
    ).

request_opts_are_merged_into_the_body(Config) ->
    {ok, _} = run_direct(Config, <<"chat">>, ?PROMPT),
    [{_, _, _, Body}] = mock_openai:requests(?config(mock, Config)),
    ?assertEqual(0.2, maps:get(<<"temperature">>, json:decode(Body))).

no_authorization_header_without_an_api_key(Config) ->
    Opts = maps:without([api_key], backend_opts(Config)),
    {ok, Graph} = openai_wasi_nn:load_by_name(<<"chat">>, Opts),
    {ok, Context} = openai_wasi_nn:init_execution_context(Graph),
    {ok, _} = openai_wasi_nn:compute(Context, [tensor(?PROMPT)]),
    [{_, _, Headers, _}] = mock_openai:requests(?config(mock, Config)),
    ?assertEqual(undefined, maps:get(<<"authorization">>, Headers, undefined)).

an_embedding_comes_back_as_fp32(Config) ->
    {ok, [{<<"embedding">>, T}]} = run_direct(Config, <<"embed">>, ?PROMPT),
    #{type := fp32, dimensions := [3], data := Data} = T,
    ?assertEqual(4 * length(?VECTOR), byte_size(Data)),
    ?assertEqual(?VECTOR, [F || <<F:32/float-little>> <= Data]),
    [{_, Path, _, Body}] = mock_openai:requests(?config(mock, Config)),
    ?assertEqual(?EMBED, Path),
    Json = json:decode(Body),
    ?assertEqual(<<"embed-model">>, maps:get(<<"model">>, Json)),
    ?assertEqual(?PROMPT, maps:get(<<"input">>, Json)).

http_statuses_map_to_error_codes(Config) ->
    Cases = [
        {400, invalid_argument},
        {401, security},
        {403, security},
        {404, not_found},
        {413, too_large},
        {422, invalid_argument},
        {429, runtime_error},
        {500, runtime_error}
    ],
    Mock = ?config(mock, Config),
    [
        begin
            ok = mock_openai:set_response(
                Mock, ?CHAT, {Status, error_json(), 0}
            ),
            ?assertMatch(
                {error, {Code, _}},
                run_direct(Config, <<"chat">>, ?PROMPT)
            )
        end
     || {Status, Code} <- Cases
    ].

a_malformed_answer_is_a_runtime_error(Config) ->
    Mock = ?config(mock, Config),
    ok = mock_openai:set_response(Mock, ?CHAT, {200, <<"not json">>, 0}),
    ?assertEqual(
        {error, {runtime_error, <<"a malformed answer">>}},
        run_direct(Config, <<"chat">>, ?PROMPT)
    ),
    Empty = <<"{\"choices\":[]}">>,
    ok = mock_openai:set_response(Mock, ?CHAT, {200, Empty, 0}),
    ?assertEqual(
        {error, {runtime_error, <<"the request failed">>}},
        run_direct(Config, <<"chat">>, ?PROMPT)
    ).

an_unreachable_endpoint_is_a_runtime_error(Config) ->
    %% A port that was open and is closed now: the connection is refused.
    {ok, LSock} = gen_tcp:listen(0, [{ip, {127, 0, 0, 1}}]),
    {ok, Port} = inet:port(LSock),
    gen_tcp:close(LSock),
    Opts = (backend_opts(Config))#{endpoint => endpoint(Port)},
    {ok, Graph} = openai_wasi_nn:load_by_name(<<"chat">>, Opts),
    {ok, Context} = openai_wasi_nn:init_execution_context(Graph),
    ?assertEqual(
        {error, {runtime_error, <<"the endpoint could not be reached">>}},
        openai_wasi_nn:compute(Context, [tensor(?PROMPT)])
    ).

a_slow_endpoint_is_a_timeout(Config) ->
    Mock = ?config(mock, Config),
    ok = mock_openai:set_response(
        Mock, ?CHAT, {200, completion_json(?REPLY), 3000}
    ),
    Opts = (backend_opts(Config))#{recv_timeout_ms => 100},
    {ok, Graph} = openai_wasi_nn:load_by_name(<<"chat">>, Opts),
    {ok, Context} = openai_wasi_nn:init_execution_context(Graph),
    ?assertMatch(
        {error, {timeout, _}},
        openai_wasi_nn:compute(Context, [tensor(?PROMPT)])
    ).

bad_inputs_are_invalid_argument(Config) ->
    {ok, Graph} = openai_wasi_nn:load_by_name(<<"chat">>, backend_opts(Config)),
    {ok, Context} = openai_wasi_nn:init_execution_context(Graph),
    ?assertMatch(
        {error, {invalid_argument, _}},
        openai_wasi_nn:compute(Context, [
            {<<"input">>,
             #{dimensions => [1], type => fp32, data => <<1.0:32/float>>}}
        ])
    ),
    ?assertMatch(
        {error, {invalid_argument, _}},
        openai_wasi_nn:compute(Context, [])
    ),
    ?assertEqual(
        {error, {invalid_argument, <<"the input is not UTF-8">>}},
        openai_wasi_nn:compute(Context, [tensor(<<255, 254>>)])
    ).

an_unknown_name_is_not_found(Config) ->
    ?assertEqual(
        {error, {not_found, <<"no such model">>}},
        openai_wasi_nn:load_by_name(<<"absent">>, backend_opts(Config))
    ).

malformed_backend_opts_are_invalid_argument(Config) ->
    ?assertMatch(
        {error, {invalid_argument, _}},
        openai_wasi_nn:load_by_name(<<"chat">>, #{})
    ),
    BadModels = (backend_opts(Config))#{models := not_a_map},
    ?assertMatch(
        {error, {invalid_argument, _}},
        openai_wasi_nn:load_by_name(<<"chat">>, BadModels)
    ),
    Entry = #{<<"chat">> => #{task => completion}},
    NoModel = (backend_opts(Config))#{models := Entry},
    ?assertMatch(
        {error, {invalid_argument, _}},
        openai_wasi_nn:load_by_name(<<"chat">>, NoModel)
    ).

%% ============================================================================
%% The guests
%% ============================================================================

a_command_runs_a_model(Config) ->
    Command = ?config(command, Config),
    {ok, #{stdout := Out, exit_code := 0}} =
        wasi_preview2:run_command(Command, ?PROMPT, #{nn => grant(Config)}),
    ?assertEqual(?REPLY, Out),
    ?assertEqual([], wasm_component:host_live()).

a_library_guest_runs_a_model(Config) ->
    I = instance(Config),
    {ok, [Output]} = run(I, <<"chat">>, ?PROMPT),
    ?assertEqual(
        #{
            <<"name">> => <<"output">>,
            <<"dimensions">> => [byte_size(?REPLY)],
            <<"ty">> => <<"U8">>,
            <<"data">> => ?REPLY
        },
        Output
    ).

%% `secret` has an entry but is not in `models`.
a_name_outside_the_grant_is_not_found(Config) ->
    I = instance(Config),
    ?assertEqual(
        {error, <<"not-found: no such model">>},
        run(I, <<"secret">>, ?PROMPT)
    ).

without_the_option_the_import_is_missing(Config) ->
    ?assertMatch(
        {error, _},
        wasm_component:instantiate(
            ?config(component, Config),
            wasi_preview2:command(#{}),
            #{}
        )
    ).

nothing_is_left_live_after_a_run(Config) ->
    I = instance(Config),
    {ok, _} = run(I, <<"chat">>, ?PROMPT),
    ?assertEqual([], wasm_component:host_live()).

%% ============================================================================
%% HTTPS
%% ============================================================================

%% A fake TLS endpoint with a certificate minted in the test; the
%% backend trusts its CA through `ssl_opts` and the reply comes back.
https_with_a_private_ca_answers(Config) ->
    {Cert, Key, CAs} = test_certs(),
    {ok, Mock} = mock_openai:start_tls(
        #{?CHAT => {200, completion_json(?REPLY), 0}},
        [{cert, Cert}, {key, Key}]
    ),
    Opts = (backend_opts(Config))#{
        endpoint => https_endpoint(mock_openai:port(Mock)),
        ssl_opts => [{cacerts, CAs}]
    },
    ?assertMatch(
        {ok, [{<<"output">>, #{type := u8, data := ?REPLY}}]},
        run_direct(Config, <<"chat">>, ?PROMPT, Opts)
    ),
    [{<<"POST">>, ?CHAT, _Headers, _Body}] = mock_openai:requests(Mock),
    mock_openai:stop(Mock).

%% The same endpoint with the default CA store: the handshake fails and
%% the guest reads a `runtime_error`, not a hang and not a raise.
https_without_the_ca_fails_closed(Config) ->
    {Cert, Key, _CAs} = test_certs(),
    {ok, Mock} = mock_openai:start_tls(
        #{?CHAT => {200, completion_json(?REPLY), 0}},
        [{cert, Cert}, {key, Key}]
    ),
    Opts = (backend_opts(Config))#{
        endpoint => https_endpoint(mock_openai:port(Mock)),
        ssl_opts => []
    },
    ?assertMatch(
        {error, {runtime_error, _}},
        run_direct(Config, <<"chat">>, ?PROMPT, Opts)
    ),
    mock_openai:stop(Mock).

%% ============================================================================
%% Helpers
%% ============================================================================

%% `secret` has an entry but is not granted; `absent` is granted
%% without an entry.
grant(Config) ->
    #{
        backend => openai_wasi_nn,
        models => [<<"chat">>, <<"echo">>, <<"embed">>,
                   <<"absent">>, <<"slow">>],
        backend_opts => backend_opts(Config)
    }.

backend_opts(Config) ->
    #{
        endpoint => endpoint(mock_openai:port(?config(mock, Config))),
        api_key => <<"test-key">>,
        recv_timeout_ms => 5000,
        models => #{
            <<"chat">> => #{
                model => <<"test-model">>,
                task => completion,
                request_opts => #{<<"temperature">> => 0.2}
            },
            <<"echo">> => #{model => <<"test-model">>, task => completion},
            <<"embed">> => #{model => <<"embed-model">>, task => embedding},
            <<"slow">> => #{
                model => <<"test-model">>,
                task => completion,
                recv_timeout_ms => 100
            },
            <<"secret">> => #{model => <<"test-model">>, task => completion}
        }
    }.

endpoint(Port) ->
    <<"http://127.0.0.1:", (integer_to_binary(Port))/binary, "/v1">>.

https_endpoint(Port) ->
    <<"https://127.0.0.1:", (integer_to_binary(Port))/binary, "/v1">>.

tensor(Data) ->
    {<<"input">>, #{dimensions => [byte_size(Data)], type => u8, data => Data}}.

run_direct(Config, Name, Data) ->
    run_direct(Config, Name, Data, backend_opts(Config)).

run_direct(_Config, Name, Data, Opts) ->
    {ok, Graph} = openai_wasi_nn:load_by_name(Name, Opts),
    {ok, Context} = openai_wasi_nn:init_execution_context(Graph),
    openai_wasi_nn:compute(Context, [tensor(Data)]).

%% A throwaway CA and a server certificate for 127.0.0.1, minted with
%% `public_key:pkix_test_data/1`: no openssl binary, no fixture files.
test_certs() ->
    San = #'Extension'{
        extnID = ?'id-ce-subjectAltName',
        critical = false,
        extnValue = [
            {dNSName, "localhost"},
            {dNSName, "127.0.0.1"},
            {iPAddress, <<127, 0, 0, 1>>}
        ]
    },
    Key = {rsa, 2048, 65537},
    Chain = #{
        root => [{key, Key}],
        intermediates => [],
        peer => [{key, Key}, {extensions, [San]}]
    },
    TD = public_key:pkix_test_data(Chain),
    [{cert, Cert}, {key, PrivKey}, {cacerts, CAs}] = TD,
    {Cert, PrivKey, CAs}.

instance(Config) ->
    {ok, I} = wasm_component:instantiate(
        ?config(component, Config),
        wasi_preview2:command(#{nn => grant(Config)}),
        #{resource_closer => fun wasi_preview2:close_resource/1}
    ),
    I.

run(I, Model, Input) ->
    {ok, Result} = wasm_component:call(
        I,
        <<"run">>,
        {[string, {list, u8}], {result, {list, ?OUTPUT}, string}},
        [Model, Input]
    ),
    Result.

completion_json(Reply) ->
    Msg = #{<<"role">> => <<"assistant">>, <<"content">> => Reply},
    Choices = [#{<<"message">> => Msg}],
    iolist_to_binary(json:encode(#{<<"choices">> => Choices})).

embedding_json(Vector) ->
    Data = [#{<<"embedding">> => Vector}],
    iolist_to_binary(json:encode(#{<<"data">> => Data})).

error_json() ->
    Error = #{<<"message">> => <<"the mock refuses">>},
    iolist_to_binary(json:encode(#{<<"error">> => Error})).

fixture_path(Name) ->
    filename:join(
        [code:lib_dir(openai_wasi_nn), "test", "fixtures",
         Name ++ ".component.wasm"]
    ).
