-module(wasm_wasi2_http_SUITE).
-moduledoc """
The `wasi:http` transport is pluggable: the same request goes over HTTP/1.1
(`wasi_http_h1`) or HTTP/2 (`wasi_http_h2`), against the matching echo server.

This checks each binding directly, a round-trip through `wasi_http_transport` and
`wasi_http_server`, so a transport works before it is wired under a guest. The
end-to-end guest path over h1 is covered by `wasm_wasi2_p2_SUITE`.

The `http` grant and the `http_authorize` hook are checked under a guest,
`httpsget`, which gets the authority its environment names: a request
allowed by host name with no `network` grant at all, one the hook refuses
before the name is looked up, one it refuses by the address the name gave,
and a component that, given only `http`, gets no socket and no name lookup.
Before the `http` grant, a request to a name needed `resolve => allow` in the
`network` grant, which gave the guest `ip-name-lookup` too.
""".

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

all() -> [h1_binding_round_trips, h2_binding_round_trips,
          a_request_is_allowed_by_host_name,
          the_http_grant_resolves_names_without_a_hook,
          a_name_the_hook_refuses_is_never_looked_up,
          an_address_the_hook_refuses_is_refused_after_the_lookup,
          a_hook_that_raises_denies,
          the_http_grant_takes_the_place_of_network,
          only_http_gives_no_socket_and_no_lookup,
          a_grant_that_cannot_be_read_is_refused,
          a_server_that_closes_does_not_kill_the_caller,
          the_connection_goes_down_with_its_caller,
          an_h2_request_leaves_the_mailbox_clean].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Config.

end_per_suite(_Config) -> ok.

%% The h1 binding echoes the method and URI back through the h1 server.
h1_binding_round_trips(_) ->
    round_trip(wasi_http_h1, h1).

%% The h2 binding does the same over HTTP/2 (cleartext), a different transport
%% behind the same behaviour.
h2_binding_round_trips(_) ->
    round_trip(wasi_http_h2, h2).

round_trip(Binding, ServerTransport) ->
    {ok, Server} = wasi_http_server:start(ServerTransport),
    try
        {Host, Port} = split(wasi_http_server:address(Server)),
        Req = #{host => Host, port => Port, method => <<"GET">>,
                path => <<"/some/path?q=1">>, headers => [], body => <<>>},
        {ok, Status, Headers, Body} = Binding:request(Req, 5000),
        ?assertEqual(200, Status),
        ?assertEqual(<<"GET">>, header(<<"x-wasmtime-test-method">>, Headers)),
        ?assertEqual(<<"/some/path?q=1">>, header(<<"x-wasmtime-test-uri">>, Headers)),
        ?assertEqual(<<>>, Body)
    after
        wasi_http_server:stop(Server)
    end.

split(Addr) ->
    [Host, PortBin] = binary:split(Addr, <<":">>),
    {Host, binary_to_integer(PortBin)}.

header(Name, Headers) ->
    case [V || {N, V} <- Headers, string:lowercase(N) =:= Name] of
        [V | _] -> V;
        []      -> undefined
    end.

%%% ------------------------------------------ the http grant and its hook ---

%% No `network' grant: the `http' grant names the address, the host resolves
%% `localhost' itself, and the hook allows the name and then the address.
a_request_is_allowed_by_host_name(_) ->
    with_tls_server(fun(Port) ->
        Self = self(),
        Hook = fun(R) -> Self ! {authorize, R}, allow end,
        {ok, #{exit_code := Code, stdout := Out}} =
            get_by(<<"localhost">>, Port,
                   #{http => #{connect => [{tcp, <<"127.0.0.1">>, Port}]},
                     http_authorize => Hook}),
        ?assertEqual({0, <<"status=200\n">>}, {Code, Out}),
        Scheme = <<"https">>,
        Name = #{scheme => Scheme, host => <<"localhost">>, port => Port},
        ?assertEqual([Name, Name#{address => {127, 0, 0, 1}}],
                     authorizations())
    end).

%% Under the `http' grant a name is resolved on the host: no hook, no
%% `resolve => allow'.
the_http_grant_resolves_names_without_a_hook(_) ->
    with_tls_server(fun(Port) ->
        {ok, #{exit_code := Code, stdout := Out}} =
            get_by(<<"localhost">>, Port,
                   #{http => #{connect => [{tcp, <<"127.0.0.1">>, Port}]}}),
        ?assertEqual({0, <<"status=200\n">>}, {Code, Out})
    end).

%% The hook sees the name first: refused there, the name is not resolved,
%% and the request never reaches the transport. The grant alone would let
%% it through.
a_name_the_hook_refuses_is_never_looked_up(_) ->
    Self = self(),
    Hook = fun(R) -> Self ! {authorize, R}, deny end,
    Opts = #{network => everything(), http_authorize => Hook},
    {Req, Lookups} = lookups_during(
                       fun() -> fake_get(<<"localhost:8443">>, Opts) end),
    ?assertEqual(none, Req),
    ?assertEqual([], Lookups),
    ?assertEqual([#{scheme => <<"https">>, host => <<"localhost">>,
                    port => 8443}],
                 authorizations()),
    %% The trace sees a lookup when there is one.
    {_, Seen} = lookups_during(
                  fun() -> fake_get(<<"localhost:8443">>,
                                    maps:remove(http_authorize, Opts))
                  end),
    ?assertNotEqual([], Seen).

%% The hook allows the name and refuses the address it resolved to.
an_address_the_hook_refuses_is_refused_after_the_lookup(_) ->
    Self = self(),
    Hook = fun(#{address := A} = R) -> Self ! {authorize, R}, refuse(A);
              (R) -> Self ! {authorize, R}, allow
           end,
    Opts = #{network => everything(), http_authorize => Hook},
    {Req, Lookups} = lookups_during(
                       fun() -> fake_get(<<"localhost:8443">>, Opts) end),
    ?assertEqual(none, Req),
    ?assertNotEqual([], Lookups),
    ?assertMatch([#{host := <<"localhost">>},
                  #{host := <<"localhost">>, address := {127, 0, 0, 1}}],
                 authorizations()).

refuse({127, _, _, _}) -> deny;
refuse(_) -> allow.

a_hook_that_raises_denies(_) ->
    [?assertEqual({Hook, none},
                  {Hook, fake_get(<<"127.0.0.1:8443">>,
                                  #{network => everything(),
                                    http_authorize => Hook})})
     || Hook <- [fun(_) -> error(boom) end, fun(_) -> exit(boom) end,
                 fun(_) -> throw(boom) end, fun(_) -> yes end]],
    ?assertMatch(#{address := {127, 0, 0, 1}},
                 fake_get(<<"127.0.0.1:8443">>,
                          #{http => #{connect => [{tcp, <<"127.0.0.1">>,
                                                   8443}]},
                            http_authorize => fun(_) -> allow end})).

everything() ->
    #{connect => [{tcp, <<"0.0.0.0/0">>, any}], resolve => allow}.

%% With `http', `network' no longer reaches `wasi:http': a network grant
%% that allows everything does not let a request past an empty http grant.
the_http_grant_takes_the_place_of_network(_) ->
    Everything = everything(),
    ?assertMatch(#{address := {127, 0, 0, 1}},
                 fake_get(<<"127.0.0.1:8443">>, #{network => Everything})),
    ?assertEqual(none, fake_get(<<"127.0.0.1:8443">>,
                                #{network => Everything,
                                  http => #{connect => []}})).

%% `wasisock' imports `wasi:sockets/ip-name-lookup'. With only `http' the
%% host has no `wasi:sockets' at all, so the component does not link; with
%% `network' it does and resolves.
only_http_gives_no_socket_and_no_lookup(_) ->
    Http = #{http => #{connect => [{tcp, <<"0.0.0.0/0">>, any}]}},
    ?assertEqual([], [I || {I, _} <- maps:keys(wasi_preview2:command(Http)),
                           binary:match(I, <<"wasi:sockets">>) =/= nomatch]),
    {ok, Sock} = file:read_file(fixture_path("wasisock")),
    ?assertMatch({error, _},
                 wasm_component:instantiate(Sock, wasi_preview2:command(Http),
                                            #{loader => compile})),
    {ok, I} = wasm_component:instantiate(
                Sock, wasi_preview2:command(#{network => #{resolve => allow}}),
                #{loader => compile}),
    {ok, Addrs} = wasm_component:call(I, <<"lookup">>,
                                      {[string], {list, string}},
                                      [<<"localhost">>]),
    ?assert(lists:member(<<"127.0.0.1">>, Addrs)),
    wasm_component:destroy(I).

a_grant_that_cannot_be_read_is_refused(_) ->
    ?assertError({bad_net_grant, {http, resolve}},
                 wasi_preview2:command(#{http => #{connect => [],
                                                   resolve => allow}})),
    ?assertError({bad_net_grant, {http, all}},
                 wasi_preview2:command(#{http => all})),
    ?assertError({bad_http_authorize, allow},
                 wasi_preview2:command(#{http => #{},
                                         http_authorize => allow})).

%%% -------------------------------------------------------------- helpers ---

%% Run `httpsget' against the TLS echo server on `Port', at `Host'.
get_by(Host, Port, Opts) ->
    {ok, Bin} = file:read_file(fixture_path("httpsget")),
    Authority = <<Host/binary, ":", (integer_to_binary(Port))/binary>>,
    wasi_preview2:run_command(Bin, <<>>,
        Opts#{compile => true, http_tls => [{verify, verify_none}],
              env => [{<<"HTTPS_SERVER">>, Authority}]}).

%% Run `httpsget' against `fake_http_transport', and answer the request the
%% transport was asked to make, or `none' when the host refused before it.
fake_get(Authority, Opts) ->
    {ok, Bin} = file:read_file(fixture_path("httpsget")),
    _ = wasi_preview2:run_command(Bin, <<>>,
            Opts#{compile => true, http_transport => fake_http_transport,
                  env => [{<<"HTTPS_SERVER">>, Authority}]}),
    receive {fake_http_request, Req} -> Req
    after 0 -> none
    end.

with_tls_server(Fun) ->
    {ok, Server} = wasi_http_server:start(h1, #{tls => true}),
    try
        {_, Port} = split(wasi_http_server:address(Server)),
        Fun(Port)
    after
        wasi_http_server:stop(Server)
    end.

%% The hook's calls, in order, as it sent them to this process.
authorizations() ->
    receive {authorize, R} -> [R | authorizations()]
    after 0 -> []
    end.

%% What `F' returns, and the name lookups made in this process meanwhile:
%% the guest runs here, and so does its request.
lookups_during(F) ->
    Self = self(),
    Tracer = spawn_link(fun() -> collect(Self, []) end),
    MFA = {inet, getaddrs, 2},
    _ = erlang:trace_pattern(MFA, true, [global]),
    _ = erlang:trace(self(), true, [call, {tracer, Tracer}]),
    Result = try F()
             after
                 _ = erlang:trace(self(), false, [call]),
                 _ = erlang:trace_pattern(MFA, false, [global])
             end,
    Ref = erlang:trace_delivered(self()),
    receive {trace_delivered, _, Ref} -> ok end,
    Tracer ! {done, Self},
    receive {lookups, Tracer, L} -> {Result, L} end.

collect(Owner, Acc) ->
    receive
        {trace, _, call, {inet, getaddrs, [Name, _]}} ->
            collect(Owner, [Name | Acc]);
        {done, Owner} ->
            Owner ! {lookups, self(), lists:reverse(Acc)}
    end.

fixture_path(Name) ->
    filename:join([code:lib_dir(wasm), "..", "..", "..", "..", "test",
                   "fixtures", "component", Name ++ ".component.wasm"]).

%%% --------------------------------------- a server closing its connection ---

%% A server that answers `connection: close' and closes, as any HTTP/1.1
%% server may. The h1 connection then exits with `{shutdown, peer_closed}',
%% and it was linked to the caller, the guest's process: a process that does
%% not trap exits died, at whatever point it had reached, and one that does
%% kept the connection's messages in its mailbox.
a_server_that_closes_does_not_kill_the_caller(_) ->
    {ok, Listen} = gen_tcp:listen(0, [binary, {active, false},
                                      {ip, {127, 0, 0, 1}}, {reuseaddr, true}]),
    {ok, Port} = inet:port(Listen),
    Server = spawn_link(fun() -> close_after_one(Listen) end),
    Self = self(),
    Caller = spawn(fun() ->
        Req = #{host => <<"127.0.0.1">>, port => Port, method => <<"GET">>,
                path => <<"/">>, headers => [], body => <<>>},
        Result = wasi_http_h1:request(Req, 5000),
        %% Wait for anything still linked to this process to go; on the
        %% connection's exit signal, it would die here.
        {links, Links} = process_info(self(), links),
        [begin
             M = monitor(process, P),
             receive {'DOWN', M, process, P, _} -> ok after 5000 -> ok end
         end || P <- Links],
        {messages, Left} = process_info(self(), messages),
        Self ! {self(), Result, Links, Left}
    end),
    Mon = monitor(process, Caller),
    receive
        {Caller, Result, Links, Left} ->
            ?assertMatch({ok, 200, _, <<"hello">>}, Result),
            ?assertEqual([], Links),
            ?assertEqual([], Left);
        {'DOWN', Mon, process, Caller, Why} ->
            ct:fail({caller_died, Why})
    after 10000 ->
        ct:fail(no_answer)
    end,
    unlink(Server),
    exit(Server, kill),
    gen_tcp:close(Listen).

close_after_one(Listen) ->
    {ok, S} = gen_tcp:accept(Listen),
    {ok, _Request} = gen_tcp:recv(S, 0, 5000),
    ok = gen_tcp:send(S, <<"HTTP/1.1 200 OK\r\ncontent-length: 5\r\n"
                           "connection: close\r\n\r\nhello">>),
    ok = gen_tcp:close(S),
    receive stop -> ok end.

%% The other way round: a caller killed while it waits for its response takes
%% the connection down, and the server sees the socket close. The h1
%% connection watches its owner; the link is no longer what ends it.
the_connection_goes_down_with_its_caller(_) ->
    {ok, Listen} = gen_tcp:listen(0, [binary, {active, false},
                                      {ip, {127, 0, 0, 1}}, {reuseaddr, true}]),
    {ok, Port} = inet:port(Listen),
    Self = self(),
    Server = spawn_link(fun() ->
        {ok, S} = gen_tcp:accept(Listen),
        {ok, _Request} = gen_tcp:recv(S, 0, 5000),
        Self ! {server, got_request},
        Self ! {server, gen_tcp:recv(S, 0, 10000)}
    end),
    Caller = spawn(fun() ->
        Req = #{host => <<"127.0.0.1">>, port => Port, method => <<"GET">>,
                path => <<"/">>, headers => [], body => <<>>},
        wasi_http_h1:request(Req, 30000)
    end),
    receive {server, got_request} -> ok after 5000 -> ct:fail(no_request) end,
    exit(Caller, kill),
    receive
        {server, Closed} -> ?assertEqual({error, closed}, Closed)
    after 12000 ->
        ct:fail(connection_left_open)
    end,
    unlink(Server),
    gen_tcp:close(Listen).

%%% ----------------------------------------- what an h2 request leaves ---

%% The h2 client tells the process that opens a connection when it is up and
%% when it closes, as `{h2, Conn, connected}' and `{h2, Conn, {closed, _}}'.
%% The transport runs in the guest's process, so whatever it does not take out
%% stays in the guest's mailbox for as long as the guest runs, one pair per
%% request. Fail-first: on the parent, both messages were left.
an_h2_request_leaves_the_mailbox_clean(_) ->
    {ok, Server} = wasi_http_server:start(h2),
    try
        {Host, Port} = split(wasi_http_server:address(Server)),
        Self = self(),
        Caller = spawn(fun() ->
            Req = #{host => Host, port => Port, method => <<"GET">>,
                    path => <<"/">>, headers => [], body => <<>>},
            Result = wasi_http_h2:request(Req, 5000),
            %% Long enough for a close event sent after the call to arrive.
            timer:sleep(200),
            {messages, Left} = process_info(self(), messages),
            {links, Links} = process_info(self(), links),
            Self ! {self(), Result, Left, Links}
        end),
        receive
            {Caller, Result, Left, Links} ->
                ?assertMatch({ok, 200, _, _}, Result),
                ?assertEqual([], Left),
                ?assertEqual([], Links)
        after 10000 ->
            ct:fail(no_answer)
        end
    after
        wasi_http_server:stop(Server)
    end.
