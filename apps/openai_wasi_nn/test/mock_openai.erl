%% @doc
%% A loopback HTTP/1.1 server, plain or over TLS, that answers canned
%% JSON per path and records what it received, so a case can assert
%% the exact request the backend sent. One request per connection; the
%% answer carries `connection: close`.
%%
%% Start it in `init_per_testcase` and stop it in `end_per_testcase`:
%% the listen socket and the ETS table belong to the test case process,
%% which is alive for the whole case, and a port dies with its owner.
%%
%% `start_tls/2` takes the `cert` and `key` of a server certificate, as
%% DER, for `ssl:listen`; see `public_key:pkix_test_data/1` for a way
%% to mint them in a test.
%% @end
-module(mock_openai).

-export([start/1, start_tls/2, stop/1, port/1, set_response/3, clear/1,
         requests/1]).

-export_type([server/0]).

-type response() ::
    {Status :: pos_integer(), Body :: binary(),
     DelayMs :: non_neg_integer()}.
-type request() ::
    {Method :: binary(), Path :: binary(),
     Headers :: #{binary() => binary()}, Body :: binary()}.
-type server() :: #{
    port := inet:port_number(),
    table := atom(),
    mod := gen_tcp | ssl,
    lsock := term()
}.

-spec start(#{binary() => response()}) -> {ok, server()}.
start(Responses) ->
    start(Responses, gen_tcp, [], mock_openai).

-spec start_tls(#{binary() => response()},
                [{cert, binary()} | {key, term()}]) ->
    {ok, server()}.
start_tls(Responses, TlsOpts) ->
    {ok, _} = application:ensure_all_started(ssl),
    start(Responses, ssl, TlsOpts ++ [{verify, verify_none}], mock_openai_tls).

-spec stop(server()) -> ok.
stop(#{mod := Mod, lsock := LSock, table := Table}) ->
    Mod:close(LSock),
    ets:delete(Table),
    ok.

-spec port(server()) -> inet:port_number().
port(#{port := Port}) ->
    Port.

-spec set_response(server(), binary(), response()) -> ok.
set_response(#{table := Table}, Path, Response) ->
    [{responses, Responses}] = ets:lookup(Table, responses),
    true = ets:insert(Table, {responses, maps:put(Path, Response, Responses)}),
    ok.

-spec clear(server()) -> ok.
clear(#{table := Table}) ->
    true = ets:insert(Table, {requests, []}),
    ok.

-spec requests(server()) -> [request()].
requests(#{table := Table}) ->
    [{requests, Reqs}] = ets:lookup(Table, requests),
    lists:reverse(Reqs).

%% ============================================================================
%% Internal
%% ============================================================================

start(Responses, Mod, ExtraOpts, Table) ->
    try ets:delete(Table) catch _:_ -> ok end,
    _ = ets:new(Table, [named_table, public, set]),
    true = ets:insert(Table, {responses, Responses}),
    true = ets:insert(Table, {requests, []}),
    Base = [
        binary,
        {packet, raw},
        {active, false},
        {ip, {127, 0, 0, 1}},
        {reuseaddr, true}
    ],
    {ok, LSock} = case Mod of
        gen_tcp -> gen_tcp:listen(0, Base);
        ssl -> ssl:listen(0, Base ++ ExtraOpts)
    end,
    {ok, Port} = sock_port(Mod, LSock),
    _Acceptor = spawn(fun() -> accept_loop(LSock, Mod, Table) end),
    {ok, #{port => Port, table => Table, mod => Mod, lsock => LSock}}.

sock_port(gen_tcp, LSock) ->
    inet:port(LSock);
sock_port(ssl, LSock) ->
    {ok, {_, Port}} = ssl:sockname(LSock),
    {ok, Port}.

accept_loop(LSock, gen_tcp, Table) ->
    case gen_tcp:accept(LSock) of
        {ok, Sock} ->
            _ = spawn(fun() -> handle(Sock, gen_tcp, Table) end),
            accept_loop(LSock, gen_tcp, Table);
        {error, closed} ->
            ok
    end;
accept_loop(LSock, ssl, Table) ->
    case ssl:transport_accept(LSock) of
        {ok, Sock} ->
            _ = spawn(fun() -> handshake(Sock, Table) end),
            accept_loop(LSock, ssl, Table);
        {error, closed} ->
            ok
    end.

handshake(Sock, Table) ->
    case ssl:handshake(Sock, 10000) of
        {ok, S} -> handle(S, ssl, Table);
        {error, _} -> ssl:close(Sock)
    end.

handle(Sock, Mod, Table) ->
    case read_request(Sock, Mod) of
        {ok, {_Method, Path, _Headers, _Body} = Req} ->
            record(Table, Req),
            case lookup(Table, Path) of
                {Status, RespBody, Delay} ->
                    timer:sleep(Delay),
                    send_response(Sock, Mod, Status, RespBody);
                not_found ->
                    send_response(Sock, Mod, 404,
                                  error_body(<<"no mock response">>))
            end;
        {error, _} ->
            ok
    end,
    Mod:close(Sock).

record(Table, Req) ->
    [{requests, Reqs}] = ets:lookup(Table, requests),
    true = ets:insert(Table, {requests, [Req | Reqs]}),
    ok.

lookup(Table, Path) ->
    [{responses, Responses}] = ets:lookup(Table, responses),
    maps:get(Path, Responses, not_found).

read_request(Sock, Mod) ->
    case recv_headers(Sock, Mod, <<>>) of
        {ok, Head, Rest} ->
            [ReqLine | HeaderLines] = binary:split(Head, <<"\r\n">>, [global]),
            case binary:split(ReqLine, <<" ">>, [global]) of
                [Method, Path, _Version] ->
                    Headers = parse_headers(HeaderLines),
                    N = binary_to_integer(
                        maps:get(<<"content-length">>, Headers, <<"0">>)
                    ),
                    case take_body(Sock, Mod, N, Rest) of
                        {ok, Body} -> {ok, {Method, Path, Headers, Body}};
                        {error, _} = E -> E
                    end;
                _ ->
                    {error, bad_request}
            end;
        {error, _} = E ->
            E
    end.

parse_headers(Lines) ->
    maps:from_list([
        begin
            [K, V] = binary:split(L, <<":">>),
            {string:lowercase(K), string:trim(V, leading)}
        end
     || L <- Lines, L =/= <<>>
    ]).

%% Returns the head before the blank line and the bytes already read
%% past it, which may hold part of the body.
recv_headers(Sock, Mod, Acc) ->
    case binary:match(Acc, <<"\r\n\r\n">>) of
        {Pos, Len} ->
            Rest = binary:part(Acc, Pos + Len, byte_size(Acc) - Pos - Len),
            {ok, binary:part(Acc, 0, Pos), Rest};
        nomatch ->
            case Mod:recv(Sock, 0, 10000) of
                {ok, Data} ->
                    recv_headers(Sock, Mod, <<Acc/binary, Data/binary>>);
                {error, _} = E -> E
            end
    end.

take_body(_Sock, _Mod, N, Acc) when byte_size(Acc) >= N ->
    {ok, binary:part(Acc, 0, N)};
take_body(Sock, Mod, N, Acc) ->
    case Mod:recv(Sock, 0, 10000) of
        {ok, Data} -> take_body(Sock, Mod, N, <<Acc/binary, Data/binary>>);
        {error, _} = E -> E
    end.

send_response(Sock, Mod, Status, Body) ->
    Head = [
        "HTTP/1.1 ",
        integer_to_binary(Status),
        " ",
        reason(Status),
        "\r\ncontent-type: application/json\r\ncontent-length: ",
        integer_to_binary(byte_size(Body)),
        "\r\nconnection: close\r\n\r\n"
    ],
    Mod:send(Sock, [Head, Body]).

error_body(Msg) ->
    Json = #{<<"error">> => #{<<"message">> => Msg, <<"type">> => <<"mock">>}},
    iolist_to_binary(json:encode(Json)).

reason(200) -> <<"OK">>;
reason(400) -> <<"Bad Request">>;
reason(401) -> <<"Unauthorized">>;
reason(403) -> <<"Forbidden">>;
reason(404) -> <<"Not Found">>;
reason(413) -> <<"Content Too Large">>;
reason(422) -> <<"Unprocessable Content">>;
reason(429) -> <<"Too Many Requests">>;
reason(500) -> <<"Internal Server Error">>;
reason(_) -> <<"Status">>.
