-module(wasm_wasi3_p3_SUITE).
-moduledoc """
wasmtime's WASI 0.3 test programs (`p3_*`) run through
`wasi_preview3:run_command/3`.

Each program is a self-asserting command: it exits 0 when every check passed,
and traps or exits non-zero otherwise. Each imports `wasi:*@0.3.0` and, through
the wasip1 adapter it was built with, `wasi:*@0.2.12` too, so it needs both
hosts at once. The first cases name a program and what it must do, from
wasmtime's own tests of it. `p3_cases` runs every program and keeps, per
interface group, how many still fail, as `wasm_wasi2_p2_SUITE` does for 0.2: a
fix lowers a count, a regression that raises one fails, and a count lower than
the baseline fails until the baseline is lowered with it.

The handlers are served as wasmtime's own tests serve them: the echo test
with its header and trailer, the two middleware programs composed with the
echo handler, and the frame tests through the listener over HTTP/2.

Skipped without the built fixtures: run `scripts/build-wasmtime-p2.sh`, which
also puts the 0.3 programs in `test/fixtures/wasmtime-p3` and composes the
middleware ones (not vendored).
""".

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-export([all/0, init_per_suite/1, end_per_suite/1]).

-define(ECHO_BODY, ~"And the mome raths outgrabe").
%% How long a program may run: the sweep's bound, and the slow programs'.
-define(DEADLINE, 60000).
-define(SLOW_DEADLINE, 900000).
-export([a_handler_serves_natively/1]).
-export([hello_stdout/1, read_stdin/1, cli/1, clocks_sleep/1, random_imports/1,
         big_random_buf/1, random_limits/1, much_stdout/1,
         many_tasks_reach_the_resource_limit/1, file_write_chunked/1,
         file_truncation_readonly/1, serve_hello_world/1, serve_echo/1,
         a_response_body_past_the_ceiling_fails/1,
         serve_post_return/1, serve_drops_forbidden_headers/1, serve_proxy/1,
         serve_echo_trailers/1, serve_echo_trailers_host_to_host/1,
         listener_echo_trailers_h1/1, listener_echo_trailers_h2/1,
         listener_streams_past_the_ceiling_h1/1,
         listener_streams_past_the_ceiling_h2/1,
         middleware/1, middleware_host_to_host/1,
         middleware_with_chain/1, middleware_with_chain_host_to_host/1,
         empty_frame_at_end_of_stream/1, data_frame_at_end_of_stream/1,
         empty_frames_interleaved/1, chunks_over_h1/1,
         outbound_by_host_name_under_the_http_grant/1,
         outbound_refused_by_the_hook/1,
         p3_cases/1, slow_programs/1]).

all() ->
    [hello_stdout, read_stdin, cli, clocks_sleep, random_imports, big_random_buf,
     random_limits, much_stdout, many_tasks_reach_the_resource_limit,
     file_write_chunked, file_truncation_readonly, serve_hello_world, serve_echo,
     a_response_body_past_the_ceiling_fails,
     serve_post_return, serve_drops_forbidden_headers, serve_proxy,
     serve_echo_trailers, serve_echo_trailers_host_to_host,
     listener_echo_trailers_h1, listener_echo_trailers_h2,
     listener_streams_past_the_ceiling_h1, listener_streams_past_the_ceiling_h2,
     middleware, middleware_host_to_host,
     middleware_with_chain, middleware_with_chain_host_to_host,
     empty_frame_at_end_of_stream, data_frame_at_end_of_stream,
     empty_frames_interleaved, chunks_over_h1,
     outbound_by_host_name_under_the_http_grant, outbound_refused_by_the_hook,
     a_handler_serves_natively, p3_cases, slow_programs].

%% Programs still failing, by group, and why. Each step of the WASI 0.3 work
%% lowers its group to 0.
baseline() ->
    #{~"cli"        => 0,
      ~"clocks"     => 0,
      ~"random"     => 0,
      ~"filesystem" => 0,
      ~"sockets"    => 0,
      ~"http"       => 0}.

init_per_suite(Config) ->
    case programs() of
        [] -> wasi_p2_runner:missing_fixtures("no wasmtime p3 fixtures");
        _ ->
            {ok, _} = application:ensure_all_started(wasm),
            %% The server the outbound HTTP programs reach, as wasmtime's own
            %% tests give them through HTTP_SERVER.
            {ok, Server} = wasi_http_server:start(),
            persistent_term:put({?MODULE, http}, wasi_http_server:address(Server)),
            [{http_server, Server} | Config]
    end.

end_per_suite(Config) ->
    wasi_http_server:stop(?config(http_server, Config)),
    persistent_term:erase({?MODULE, http}),
    ok.

%%% --------------------------------------------------------------- cases ---

%% The `http' grant and the `http_authorize' hook at 0.3, which sends
%% through `wasi_http:perform/4' as 0.2 does: no `network' grant, a server
%% named `localhost', resolved on the host, and the hook asked by name, then
%% by address. The 0.3 request is sent from a process of its own.
outbound_by_host_name_under_the_http_grant(_) ->
    Self = self(),
    Hook = fun(R) -> Self ! {authorize, R}, allow end,
    {Port, Opts} = by_name("p3_http_outbound_request_get", Hook),
    ?assertMatch({ok, #{exit_code := 0}},
                 run("p3_http_outbound_request_get", <<>>, Opts)),
    [First, Second | _] = authorizations(),
    ?assertMatch(#{host := ~"localhost", port := Port}, First),
    ?assertNot(maps:is_key(address, First)),
    ?assertMatch(#{host := ~"localhost", address := {127, 0, 0, 1}}, Second).

%% The `network' grant lets the request through; the hook alone refuses it.
outbound_refused_by_the_hook(_) ->
    Name = "p3_http_outbound_request_get",
    ?assertMatch({ok, #{exit_code := 0}}, run(Name, <<>>, opts(Name))),
    Refused = (opts(Name))#{http_authorize => fun(_) -> deny end},
    ?assertNotMatch({ok, #{exit_code := 0}}, run(Name, <<>>, Refused)).

%% The program's options, with the server named `localhost' and reached under
%% an `http' grant only.
by_name(Name, Hook) ->
    [_, PortBin] = binary:split(persistent_term:get({?MODULE, http}), ~":"),
    Port = binary_to_integer(PortBin),
    Base = maps:without([network], opts(Name)),
    Env = [E || {K, _} = E <- maps:get(env, Base), K =/= ~"HTTP_SERVER"],
    {Port, Base#{http => #{connect => [{tcp, ~"127.0.0.1", Port}]},
                 http_authorize => Hook,
                 env => [{~"HTTP_SERVER", <<"localhost:", PortBin/binary>>}
                         | Env]}}.

authorizations() ->
    receive {authorize, R} -> [R | authorizations()]
    after 0 -> []
    end.

hello_stdout(_) ->
    ?assertMatch({ok, #{exit_code := 0, stdout := <<"hello, world\n">>}},
                 run("p3_cli_hello_stdout", <<>>, #{})).

read_stdin(_) ->
    ?assertMatch({ok, #{exit_code := 0}}, run("p3_cli_read_stdin", <<"hello!">>, #{})).

cli(_) ->
    ?assertMatch({ok, #{exit_code := 0}}, run("p3_cli", <<>>, opts("p3_cli"))).

%% Waiting until now is ready at once; waiting for a while suspends the task.
clocks_sleep(_) ->
    ?assertMatch({ok, #{exit_code := 0}}, run("p3_clocks_sleep", <<>>, #{})).

random_imports(_) ->
    ?assertMatch({ok, #{exit_code := 0}}, run("p3_random_imports", <<>>, #{})).

big_random_buf(_) ->
    ?assertMatch({ok, #{exit_code := 0}}, run("p3_big_random_buf", <<>>, #{})).

random_limits(_) ->
    [?assertMatch({ok, #{exit_code := 0}},
                  run("p3_cli_random_limits", <<>>,
                      #{args => [~"p3_cli_random_limits", Which, ~"256"]}))
     || Which <- [~"random", ~"insecure"]].

%% 1 KiB written 256 times reaches stdout whole.
much_stdout(_) ->
    {ok, #{exit_code := 0, stdout := Out}} =
        run("p3_cli_much_stdout", <<>>, opts("p3_cli_much_stdout")),
    ?assertEqual(binary:copy(<<"a">>, 1 bsl 18), Out).

%% A thousand waits of 2^60 ns at once: wasmtime runs the program with a limit
%% of 100 resources and expects it to trap.
many_tasks_reach_the_resource_limit(_) ->
    {error, E} = run("p3_cli_many_tasks", <<>>,
                     (opts("p3_cli_many_tasks"))#{resource_limit => 100}),
    ?assertMatch(#{ctx := #{reason := resource_limit_reached}}, E).

%% Writes that double until the host takes less than it was offered; a file
%% taking each write whole let them grow without end.
file_write_chunked(_) ->
    ?assertMatch({ok, #{exit_code := 0}},
                 run("p3_file_write_chunked", <<>>, opts("p3_file_write_chunked"))).

file_truncation_readonly(_) ->
    ?assertMatch({ok, #{exit_code := 0}},
                 run("p3_file_truncation_readonly", <<>>,
                     opts("p3_file_truncation_readonly"))).

%% The 0.3 handlers, served through wasi_preview3:run_serve/3.
serve_hello_world(_) ->
    ?assertEqual({ok, 200, [], <<"Hello, WASI!">>}, serve("p3_cli_serve_hello_world")).

%% The handler answers with the request's own headers and body.
serve_echo(_) ->
    ?assertMatch({ok, 200, [{<<"content-type">>, <<"text/plain">>}], <<"hello body">>},
                 serve("p3_http_echo")).


%% A served response body is read whole before it is answered, so the host
%% holds it; nothing bounded it. The echo handler answers with the request's
%% ten bytes, past a four-byte ceiling.
a_response_body_past_the_ceiling_fails(_) ->
    ?assertMatch({error, {~"HTTP-response-body-size", {some, _}}},
                 serve("p3_http_echo", [{<<"content-type">>, <<"text/plain">>}],
                       #{http_max_body_bytes => 4})).

%% What the handler does after returning its response still runs.
serve_post_return(_) ->
    ?assertMatch({ok, 200, _, _}, serve("p3_cli_serve_post_return")).

%% The headers a guest may not set do not reach it from outside either, as
%% wasmtime's forbidden-headers test asserts of what the guest forwards. The
%% echo handler answers with the request's own headers.
serve_drops_forbidden_headers(_) ->
    {ok, 200, Headers, _} =
        serve("p3_http_echo",
              [{<<"host">>, <<"victim.internal">>}, {<<"connection">>, <<"close">>},
               {<<"custom-forbidden-header">>, <<"yes">>}, {<<"foo">>, <<"bar">>}],
              #{}),
    ?assertEqual([{<<"foo">>, <<"bar">>}], Headers).

%% The proxy forwards to the URL its `url' header names, here the suite's
%% server, and answers with that server's response.
serve_proxy(_) ->
    Url = <<"http://", (persistent_term:get({?MODULE, http}))/binary, "/">>,
    ?assertMatch({ok, 200, _, _},
                 serve("p3_http_proxy", [{<<"url">>, Url}], #{network => loopback()})).

%% wasmtime's `p3_http_echo': the request's header `foo', body and trailer
%% `fizz' come back in the response. Without `x-host-to-host' the guest copies
%% the body and the trailers itself; with it, it answers with the request's own
%% stream and future.
serve_echo_trailers(_) ->
    ?assertEqual({ok, 200, [{~"foo", ~"bar"}], ?ECHO_BODY, [{~"fizz", ~"buzz"}]},
                 echo([{~"foo", ~"bar"}])).

serve_echo_trailers_host_to_host(_) ->
    ?assertEqual({ok, 200, [{~"foo", ~"bar"}, {~"x-host-to-host", ~"true"}],
                  ?ECHO_BODY, [{~"fizz", ~"buzz"}]},
                 echo([{~"foo", ~"bar"}, {~"x-host-to-host", ~"true"}])).

%% Through the listener: the client sends the body chunked with a trailer
%% section, and reads the trailers after the echoed body. It asked to close,
%% and the response ending with trailers still closes the connection.
listener_echo_trailers_h1(_) ->
    with_listener(h1, "p3_http_echo", fun(Port) ->
        {ok, S} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}]),
        Len = integer_to_binary(byte_size(?ECHO_BODY), 16),
        ok = gen_tcp:send(S, [<<"POST / HTTP/1.1\r\nhost: localhost\r\n"
                                "foo: bar\r\ntransfer-encoding: chunked\r\n"
                                "connection: close\r\n\r\n">>,
                              Len, ~"\r\n", ?ECHO_BODY, ~"\r\n",
                              ~"0\r\nfizz: buzz\r\n\r\n"]),
        {Head, Body, Trailers} = recv_chunked(S, <<>>),
        %% The response that ends with trailers is the last one asked for.
        ?assertEqual({error, closed}, gen_tcp:recv(S, 0, 5000)),
        ok = gen_tcp:close(S),
        ?assertMatch(<<"HTTP/1.1 200", _/binary>>, Head),
        ?assertNotEqual(nomatch, binary:match(string:lowercase(Head), ~"foo: bar")),
        ?assertEqual(?ECHO_BODY, Body),
        ?assertEqual(~"fizz: buzz", string:lowercase(Trailers))
    end).

listener_echo_trailers_h2(_) ->
    with_listener(h2, "p3_http_echo", fun(Port) ->
        {ok, C} = h2:connect("127.0.0.1", Port, #{transport => tcp}),
        {ok, Sid} = h2:request(C, [{~":method", ~"POST"}, {~":path", ~"/"},
                                   {~":scheme", ~"http"},
                                   {~":authority", ~"localhost"},
                                   {~"foo", ~"bar"}], #{end_stream => false}),
        ok = h2:send_data(C, Sid, ?ECHO_BODY, false),
        ok = h2:send_trailers(C, Sid, [{~"fizz", ~"buzz"}]),
        {Status, Headers, Body, Trailers} = h2_response(C, Sid, undefined, [], <<>>),
        ok = h2:close(C),
        ?assertEqual(200, Status),
        ?assertEqual(~"bar", proplists:get_value(~"foo", Headers)),
        ?assertEqual(?ECHO_BODY, Body),
        ?assertEqual([{~"fizz", ~"buzz"}], Trailers)
    end).

%% The listener streams a 0.3 response as the guest writes it, so the host
%% never holds it whole and `http_max_body_bytes' does not bound it: the echo
%% handler answers with a 200 KiB body past a 1 KiB ceiling. `run_serve/3',
%% which answers one value, still holds it and refuses it.
listener_streams_past_the_ceiling_h1(_) ->
    with_listener(h1, "p3_http_echo", #{http_max_body_bytes => 1024},
                  fun(Port) ->
        Req = #{host => ~"127.0.0.1", port => Port, method => ~"POST",
                path => ~"/", headers => [], body => big_body()},
        {ok, 200, _, Body} = wasi_http_h1:request(Req, 30000),
        ?assertEqual(big_body(), Body)
    end).

listener_streams_past_the_ceiling_h2(_) ->
    with_listener(h2, "p3_http_echo", #{http_max_body_bytes => 1024},
                  fun(Port) ->
        Req = #{host => ~"127.0.0.1", port => Port, method => ~"POST",
                path => ~"/", headers => [], body => big_body()},
        {ok, 200, _, Body} = wasi_http_h2:request(Req, 30000),
        ?assertEqual(big_body(), Body)
    end).

%% wasmtime's middleware tests: the middleware, composed with the echo handler
%% it imports as `wasi:http/handler', inflates a deflated request body, the
%% echo answers it, and the middleware deflates the answer because the client
%% accepts deflate. The header and the trailer come back as for the echo
%% alone, and no content-length, since the body's length changed.
middleware(_) ->
    check_middleware(middleware("p3_http_middleware_composed", [])).

%% With `x-host-to-host' the echo answers with the request's own trailers
%% future, which the middleware made: the middleware then reads a future it
%% also writes, which a component may not do with a resource in it. wasmtime
%% fails this test the same way.
middleware_host_to_host(_) ->
    ?assertMatch({error, #{kind := intra_component_copy}},
                 middleware("p3_http_middleware_composed", [{~"x-host-to-host", ~"true"}])).

%% The chain middleware waits 10 ms, then forwards the request as it came to
%% the echo through its own `chain-http' import: the body stays deflated.
middleware_with_chain(_) ->
    check_middleware(middleware("p3_http_middleware_with_chain_composed", [])).

middleware_with_chain_host_to_host(_) ->
    check_middleware(middleware("p3_http_middleware_with_chain_composed",
                                [{~"x-host-to-host", ~"true"}])).

check_middleware(Result) ->
    ?assertMatch({ok, 200, _, _, [{~"fizz", ~"buzz"}]}, Result),
    {ok, 200, Headers, Body, _} = Result,
    ?assertEqual(~"bar", proplists:get_value(~"foo", Headers)),
    ?assertEqual(~"deflate", proplists:get_value(~"content-encoding", Headers)),
    ?assertEqual(undefined, proplists:get_value(~"content-length", Headers)),
    ?assertEqual(?ECHO_BODY, zlib:unzip(Body)).

middleware(Name, Extra) ->
    {ok, Bin} = file:read_file(serve_path(Name)),
    Req = #{method => ~"GET", path => ~"/", scheme => ~"http",
            authority => ~"localhost",
            headers => [{~"foo", ~"bar"}, {~"content-encoding", ~"deflate"},
                        {~"accept-encoding", ~"nonexistent-encoding, deflate"}
                        | Extra],
            body => zlib:zip(?ECHO_BODY), trailers => [{~"fizz", ~"buzz"}]},
    bounded(fun() -> wasi_preview3:run_serve(Bin, Req, #{compile => true}) end).

%% wasmtime's frame tests, through the listener over HTTP/2, whose DATA frames
%% can be empty: the echo handler answers with the body the frames carry.
empty_frame_at_end_of_stream(_) ->
    ?assertEqual(~"test", h2_echo([{~"test", false}, {<<>>, true}])).

data_frame_at_end_of_stream(_) ->
    ?assertEqual(~"hello world",
                 h2_echo([{~"hello ", false}, {~"world", true}])).

empty_frames_interleaved(_) ->
    ?assertEqual(~"hello world",
                 h2_echo([{<<>>, false}, {<<>>, false}, {~"hello ", false},
                          {<<>>, false}, {<<>>, false}, {~"world", false},
                          {<<>>, true}])).

%% HTTP/1.1 has no empty chunk but the last; the body in several chunks.
chunks_over_h1(_) ->
    with_listener(h1, "p3_http_echo", fun(Port) ->
        {ok, S} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}]),
        ok = gen_tcp:send(S, [<<"POST / HTTP/1.1\r\nhost: localhost\r\n"
                                "transfer-encoding: chunked\r\n\r\n">>,
                              ~"6\r\nhello \r\n", ~"5\r\nworld\r\n",
                              ~"0\r\n\r\n"]),
        {Head, Body, _} = recv_chunked(S, <<>>),
        ok = gen_tcp:close(S),
        ?assertMatch(<<"HTTP/1.1 200", _/binary>>, Head),
        ?assertEqual(~"hello world", Body)
    end).

h2_echo(Frames) ->
    with_listener(h2, "p3_http_echo", fun(Port) ->
        {ok, C} = h2:connect("127.0.0.1", Port, #{transport => tcp}),
        {ok, Sid} = h2:request(C, [{~":method", ~"POST"}, {~":path", ~"/"},
                                   {~":scheme", ~"http"},
                                   {~":authority", ~"localhost"}],
                               #{end_stream => false}),
        _ = [ok = h2:send_data(C, Sid, D, Fin) || {D, Fin} <- Frames],
        {200, _, Body, _} = h2_response(C, Sid, undefined, [], <<>>),
        ok = h2:close(C),
        Body
    end).

big_body() ->
    << <<(I rem 251)>> || I <- lists:seq(1, 204800) >>.

echo(Headers) ->
    {ok, Bin} = file:read_file(serve_path("p3_http_echo")),
    Req = #{method => ~"GET", path => ~"/", scheme => ~"http",
            authority => ~"localhost", headers => Headers, body => ?ECHO_BODY,
            trailers => [{~"fizz", ~"buzz"}]},
    bounded(fun() -> wasi_preview3:run_serve(Bin, Req, #{compile => true}) end).

with_listener(Transport, Name, Fun) ->
    with_listener(Transport, Name, #{}, Fun).

with_listener(Transport, Name, ServeOpts, Fun) ->
    {ok, Bin} = file:read_file(serve_path(Name)),
    {ok, L} = wasi_http_listener:start(#{component => Bin, transport => Transport,
                                         serve_opts => ServeOpts#{compile => true}}),
    [_, Port] = binary:split(wasi_http_listener:address(L), ~":"),
    try Fun(binary_to_integer(Port)) after wasi_http_listener:stop(L) end.

%% A response's head, its chunked body and the trailer section after the
%% last chunk, read until that section ends.
recv_chunked(S, Acc) ->
    case binary:split(Acc, ~"\r\n\r\n") of
        [Head, Chunked] ->
            case dechunk(Chunked, <<>>) of
                {Body, Trailers} -> {Head, Body, Trailers};
                more -> recv_more(S, Acc)
            end;
        [_] -> recv_more(S, Acc)
    end.

recv_more(S, Acc) ->
    {ok, B} = gen_tcp:recv(S, 0, 30000),
    recv_chunked(S, <<Acc/binary, B/binary>>).

dechunk(Bin, Acc) ->
    case binary:split(Bin, ~"\r\n") of
        [SizeLine, Rest] ->
            case binary_to_integer(hd(binary:split(SizeLine, ~";")), 16) of
                0 ->
                    case Rest of
                        <<"\r\n", _/binary>> -> {Acc, <<>>};
                        _ ->
                            case binary:split(Rest, ~"\r\n\r\n") of
                                [Trailers, _] -> {Acc, Trailers};
                                [_] -> more
                            end
                    end;
                N ->
                    case Rest of
                        <<Chunk:N/binary, "\r\n", More/binary>> ->
                            dechunk(More, <<Acc/binary, Chunk/binary>>);
                        _ -> more
                    end
            end;
        [_] -> more
    end.

h2_response(C, Sid, Status, Headers, Body) ->
    receive
        {h2, C, {response, Sid, St, Hs}} -> h2_response(C, Sid, St, Hs, Body);
        {h2, C, {data, Sid, D, true}} -> {Status, Headers, <<Body/binary, D/binary>>, []};
        {h2, C, {data, Sid, D, false}} ->
            h2_response(C, Sid, Status, Headers, <<Body/binary, D/binary>>);
        {h2, C, {trailers, Sid, Ts}} -> {Status, Headers, Body, Ts}
    after 30000 -> {timeout, Status, Headers, Body}
    end.

%% `execution => native' reaches a 0.3 handler's cores: the same response,
%% from the engine. Fail-first: the runner did not read `execution'.
a_handler_serves_natively(_) ->
    case wasm_vm:available() of
        false ->
            {skip, "the native engine is not built on this node"};
        true ->
            {ok, Bin} = file:read_file(serve_path("p3_cli_serve_hello_world")),
            Req = #{method => ~"GET", path => ~"/", scheme => ~"http",
                    authority => ~"localhost", headers => [], body => <<>>},
            Want = bounded(fun() -> wasi_preview3:run_serve(Bin, Req, #{}) end),
            MFA = {wasm_mem_nif, vm_start, 8},
            {module, _} = code:ensure_loaded(wasm_mem_nif),
            1 = erlang:trace_pattern(MFA, true, [call_count]),
            _ = erlang:trace_pattern(MFA, restart, [call_count]),
            Got = bounded(fun() ->
                                  wasi_preview3:run_serve(
                                    Bin, Req, #{execution => native})
                          end),
            {call_count, Runs} = erlang:trace_info(MFA, call_count),
            _ = erlang:trace_pattern(MFA, false, [call_count]),
            ?assertMatch({ok, 200, _, _}, Want),
            ?assertEqual(Want, Got),
            ?assert(Runs >= 1, no_engine_entry)
    end.

serve_path(Name) ->
    filename:join(dir() ++ "-serve", Name ++ ".component.wasm").

serve(Name) ->
    serve(Name, [{<<"content-type">>, <<"text/plain">>}], #{}).

serve(Name, Headers, Extra) ->
    {ok, Bin} = file:read_file(filename:join(dir() ++ "-serve", Name ++ ".component.wasm")),
    Req = #{method => <<"POST">>, path => <<"/">>, scheme => <<"http">>,
            authority => <<"localhost">>, headers => Headers, body => <<"hello body">>},
    bounded(fun() -> wasi_preview3:run_serve(Bin, Req, Extra#{compile => true}) end).

%% The programs the sweep leaves out, each under `SLOW_DEADLINE'. Only with
%% WASM_RUN_SLOW_PROGRAMS=1, as CI's "wasmtime programs" job sets it: a plain
%% `rebar3 ct' stays fast.
slow_programs(_) ->
    case os:getenv("WASM_RUN_SLOW_PROGRAMS") of
        "1" ->
            Results = [{N, outcome(filename:join(dir(), N ++ ".component.wasm"),
                                   ?SLOW_DEADLINE)} || N <- slow()],
            ?assertEqual([{N, pass} || N <- slow()], Results);
        _ ->
            {skip, "set WASM_RUN_SLOW_PROGRAMS=1 to run the slow programs"}
    end.

p3_cases(_) ->
    Results = [{group(P), filename:basename(P, ".component.wasm"), outcome(P)}
               || P <- programs()],
    Failures = [{G, N, O} || {G, N, O} <- Results, O =/= pass],
    ct:log("~p", [Failures]),
    Counts = lists:foldl(fun({G, _, _}, M) -> maps:update_with(G, fun(C) -> C + 1 end, 1, M) end,
                         #{}, Failures),
    Regressions = [{G, maps:get(G, Counts, 0), Allowed}
                   || {G, Allowed} <- maps:to_list(baseline()),
                      maps:get(G, Counts, 0) > Allowed],
    ?assertEqual([], Regressions),
    Stale = [{G, maps:get(G, Counts, 0), Allowed}
             || {G, Allowed} <- maps:to_list(baseline()),
                maps:get(G, Counts, 0) < Allowed],
    ?assertEqual([], Stale),
    ?assert(length(Results) > length(Failures)).

%%% ------------------------------------------------------------- helpers ---

run(Name, Stdin, Opts) ->
    run(Name, Stdin, Opts, ?DEADLINE).

run(Name, Stdin, Opts, Deadline) ->
    {ok, Bin} = file:read_file(filename:join(dir(), Name ++ ".component.wasm")),
    bounded(fun() -> wasi_preview3:run_command(Bin, Stdin, Opts#{compile => true}) end,
            Deadline).

%% Each program in its own process, under a deadline.
bounded(Fun) ->
    bounded(Fun, ?DEADLINE).

bounded(Fun, Deadline) ->
    {Pid, Mon} = spawn_monitor(fun() -> exit({done, Fun()}) end),
    receive
        {'DOWN', Mon, process, Pid, {done, R}} -> R;
        {'DOWN', Mon, process, Pid, Other} -> {error, {crashed, Other}}
    after Deadline ->
        exit(Pid, kill),
        {error, timeout}
    end.

outcome(Path) ->
    outcome(Path, ?DEADLINE).

outcome(Path, Deadline) ->
    Name = filename:basename(Path, ".component.wasm"),
    case {Name, run(Name, stdin(Name), opts(Name), Deadline)} of
        {_, {ok, #{exit_code := 0}}} -> pass;
        %% Passes by trapping at the limit, as wasmtime's own test has it.
        {"p3_cli_many_tasks", {error, #{ctx := #{reason := resource_limit_reached}}}} ->
            pass;
        {_, Other} -> Other
    end.

stdin("p3_cli_read_stdin") -> <<"hello!">>;
stdin(_) -> <<>>.

%% As wasmtime's own harness runs them: the program's name and "." as its
%% arguments, its errno environment, and a fresh writable scratch directory
%% mounted as ".".
opts("p3_cli_random_limits") -> #{args => [~"p3_cli_random_limits", ~"random", ~"256"]};
opts("p3_cli_much_stdout") ->
    #{args => [~"p3_cli_much_stdout", binary:copy(<<"a">>, 1024), ~"256"]};
opts("p3_cli_many_tasks") -> #{resource_limit => 100};
%% TCP with no right to listen: the bind it tries is refused.
opts("p3_cli_deny_listen" = Name) ->
    (base(Name))#{network => (unrestricted())#{listen => []}};
opts("p3_sockets" ++ _ = Name) ->
    (base(Name))#{network => unrestricted()};
%% The outbound programs reach the loopback server; the timeout one connects to
%% an unroutable TEST-NET-3 address and expects the connect to time out.
opts("p3_http_outbound_request" ++ _ = Name) ->
    Grant = loopback(),
    Connect = [{tcp, ~"203.0.113.12", {0, 65535}} | maps:get(connect, Grant)],
    (base(Name))#{network => Grant#{connect => Connect},
                  env => [errno_mode(),
                          {~"HTTP_SERVER", persistent_term:get({?MODULE, http})}]};
opts(Name) -> base(Name).

base(Name) ->
    #{args => [list_to_binary(Name ++ ".component"), ~"."],
      env => [errno_mode()],
      preopens => [{~".", scratch(), true} | readonly(Name)]}.

%% The cross-permission programs also get a read-only mount holding a file
%% they must not be able to change.
readonly(Name) when Name =:= "p3_file_truncation_readonly";
                    Name =:= "p3_file_hardlink_across_perms";
                    Name =:= "p3_file_rename_across_perms" ->
    Dir = scratch(),
    ok = file:write_file(filename:join(Dir, "test.txt"), <<"read only test file\n">>),
    [{~"readonly", Dir, false}];
readonly(_) ->
    [].

%% Any address and port for TCP and UDP, and name resolution.
unrestricted() ->
    Any = [{P, R, {0, 65535}} || P <- [tcp, udp], R <- [~"0.0.0.0/0", ~"::/0"]],
    #{connect => Any, listen => Any, resolve => allow}.

loopback() ->
    Local = [{P, A, {0, 65535}} || P <- [tcp, udp], A <- [~"127.0.0.1", ~"::1"]],
    #{connect => Local, listen => Local, resolve => allow}.

%% wasmtime's `wasi_tests_environment()': which errno conventions to expect.
errno_mode() ->
    case os:type() of
        {unix, darwin} -> {~"ERRNO_MODE_MACOS", ~"1"};
        _ -> {~"ERRNO_MODE_UNIX", ~"1"}
    end.

%% Fresh for every program and every run: a unique integer alone repeats
%% across VMs, and an earlier run's files then showed up in a listing.
scratch() ->
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"),
                        lists:concat(["wasi3-", os:system_time(nanosecond), "-",
                                      erlang:unique_integer([positive])])),
    ok = filelib:ensure_path(Dir),
    Dir.

group(Path) ->
    case filename:basename(Path) of
        %% Denies a listen: it needs wasi:sockets.
        "p3_cli_deny_listen" ++ _ -> ~"sockets";
        "p3_cli" ++ _ -> ~"cli";
        "p3_clocks" ++ _ -> ~"clocks";
        "p3_random" ++ _ -> ~"random";
        "p3_big_random" ++ _ -> ~"random";
        "p3_file" ++ _ -> ~"filesystem";
        "p3_readdir" ++ _ -> ~"filesystem";
        "p3_sockets" ++ _ -> ~"sockets";
        "p3_http" ++ _ -> ~"http";
        _ -> ~"other"
    end.

programs() ->
    lists:sort([P || P <- filelib:wildcard(filename:join(dir(), "p3_*.component.wasm")),
                     not lists:member(filename:basename(P, ".component.wasm"), slow())]).

%% Programs that pass but run past the sweep's 60 s bound: `slow_programs'
%% runs them, under a bound of their own. p3_sockets_tcp_streams sends 2 MiB
%% over loopback in 256-byte chunks and checks every byte, twice, in a debug
%% build, all interpreted: about seven minutes (test/audit/PERF.md).
slow() -> ["p3_sockets_tcp_streams"].

dir() ->
    filename:join([code:lib_dir(wasm), "..", "..", "..", "..", "test", "fixtures",
                   "wasmtime-p3"]).
