-module(wasi3_endpoint_server).
-moduledoc """
The HTTP servers a WASI 0.3 test's `servers` entry asks for, as the
wasi-testsuite runner stands them up (`test-runner/wasi_test_runner/
test_suite_runner.py`, `_EndpointServer`): one connection per request,
`Connection: close`, and per endpoint a static response (a body, or chunks
and trailers), the request body echoed (`echo-body`), or the request line and
headers echoed as `x-request-*` and `x-echo-*` response headers
(`echo-headers`). A request no endpoint names is answered 404. A server of
kind `closed` is an address nothing listens on.
""".

-export([start/1, stop/1]).

-doc """
Start the server `Spec` describes, a `servers` entry of a test's JSON, and
answer `{Address, Stop}`: `"127.0.0.1:Port"` and what `stop/1` takes.
""".
-spec start(map()) -> {binary(), term()}.
start(#{<<"kind">> := <<"closed">>}) ->
    %% A port that was free a moment ago, and that nothing listens on.
    {ok, L} = gen_tcp:listen(0, [{ip, {127, 0, 0, 1}}]),
    {ok, Port} = inet:port(L),
    ok = gen_tcp:close(L),
    {address(Port), none};
start(Spec) ->
    Routes = maps:from_list(
               [{{upper(maps:get(<<"method">>, E, <<"GET">>)),
                  maps:get(<<"path">>, E, <<"/">>)}, E}
                || E <- maps:get(<<"endpoints">>, Spec, [])]),
    {ok, L} = gen_tcp:listen(0, [binary, {ip, {127, 0, 0, 1}},
                                 {active, false}, {reuseaddr, true},
                                 {packet, http_bin}]),
    {ok, Port} = inet:port(L),
    Pid = spawn(fun() -> accept(L, Routes) end),
    ok = gen_tcp:controlling_process(L, Pid),
    {address(Port), {Pid, L}}.

-doc "Stop a server `start/1` started.".
-spec stop(term()) -> ok.
stop(none) -> ok;
stop({Pid, L}) ->
    exit(Pid, kill),
    _ = gen_tcp:close(L),
    ok.

address(Port) ->
    <<"127.0.0.1:", (integer_to_binary(Port))/binary>>.

accept(L, Routes) ->
    case gen_tcp:accept(L) of
        {ok, S} ->
            Pid = spawn(fun() ->
                            receive go -> ok end,
                            serve(S, Routes)
                        end),
            ok = gen_tcp:controlling_process(S, Pid),
            Pid ! go,
            accept(L, Routes);
        {error, _} ->
            ok
    end.

serve(S, Routes) ->
    try
        {Method, Path} = request_line(S),
        Headers = headers(S, []),
        ok = inet:setopts(S, [{packet, raw}]),
        {Body, Trailers} = body(S, Headers),
        reply(S, Method, Path, maps:find({Method, Path}, Routes), Headers,
              Body, Trailers)
    catch
        _:_ -> ok
    after
        gen_tcp:close(S)
    end.

request_line(S) ->
    {ok, {http_request, M, {abs_path, Path}, _}} = gen_tcp:recv(S, 0, 10000),
    {method(M), Path}.

method(M) when is_atom(M) -> atom_to_binary(M);
method(M) -> upper(M).

headers(S, Acc) ->
    case gen_tcp:recv(S, 0, 10000) of
        {ok, {http_header, _, Name, _, Value}} ->
            headers(S, [{lower(name(Name)), Value} | Acc]);
        {ok, http_eoh} ->
            lists:reverse(Acc)
    end.

name(N) when is_atom(N) -> atom_to_binary(N);
name(N) -> N.

body(S, Headers) ->
    case proplists:get_value(<<"transfer-encoding">>, Headers) of
        V when is_binary(V) ->
            case binary:match(lower(V), <<"chunked">>) of
                nomatch -> {fixed(S, Headers), []};
                _ -> chunked(S, <<>>)
            end;
        undefined ->
            {fixed(S, Headers), []}
    end.

fixed(S, Headers) ->
    case binary_to_integer(proplists:get_value(<<"content-length">>, Headers,
                                               <<"0">>)) of
        0 -> <<>>;
        N -> {ok, B} = gen_tcp:recv(S, N, 10000), B
    end.

chunked(S, Acc) ->
    Line = line(S),
    [Hex | _] = binary:split(Line, <<";">>),
    case binary_to_integer(string:trim(Hex), 16) of
        0 ->
            {Acc, trailers(S, [])};
        Size ->
            {ok, Chunk} = gen_tcp:recv(S, Size, 10000),
            {ok, _CrLf} = gen_tcp:recv(S, 2, 10000),
            chunked(S, <<Acc/binary, Chunk/binary>>)
    end.

trailers(S, Acc) ->
    case line(S) of
        <<>> ->
            lists:reverse(Acc);
        L ->
            [N, V] = binary:split(L, <<":">>),
            trailers(S, [{lower(string:trim(N)), string:trim(V)} | Acc])
    end.

%% One CRLF-ended line, read a byte at a time: the body after it is raw.
line(S) -> line(S, <<>>).

line(S, Acc) ->
    case gen_tcp:recv(S, 1, 10000) of
        {ok, <<"\n">>} -> string:trim(Acc, trailing, "\r");
        {ok, B} -> line(S, <<Acc/binary, B/binary>>)
    end.

reply(S, _M, _P, error, _H, _Body, _T) ->
    send(S, 404, [], <<>>);
reply(S, _M, _P, {ok, #{<<"mode">> := <<"echo-body">>}}, _H, Body, _T) ->
    send(S, 200, [], Body);
reply(S, M, P, {ok, #{<<"mode">> := <<"echo-headers">>}}, Headers, _B, Trls) ->
    Echoed = [{<<"x-request-method">>, M}, {<<"x-request-path">>, P}]
        ++ [{<<"x-echo-", N/binary>>, V} || {N, V} <- Headers]
        ++ [{<<"x-trailer-", N/binary>>, V} || {N, V} <- Trls],
    send(S, 200, Echoed, <<>>);
reply(S, _M, _P, {ok, E}, _H, _Body, _T) ->
    R = case maps:get(<<"response">>, E, <<>>) of
            B when is_binary(B) -> #{<<"body">> => B};
            Map -> Map
        end,
    Status = maps:get(<<"status">>, R, 200),
    Headers = maps:to_list(maps:get(<<"headers">>, R, #{})),
    case maps:find(<<"chunks">>, R) of
        {ok, Chunks} ->
            chunked_reply(S, Status, Headers, Chunks,
                          maps:to_list(maps:get(<<"trailers">>, R, #{})));
        error ->
            send(S, Status, Headers, maps:get(<<"body">>, R, <<>>))
    end.

send(S, Status, Headers, Body) ->
    gen_tcp:send(S, [status_line(Status), header_lines(Headers),
                     "Content-Length: ", integer_to_list(byte_size(Body)),
                     "\r\nConnection: close\r\n\r\n", Body]).

chunked_reply(S, Status, Headers, Chunks, Trailers) ->
    Names = [N || {N, _} <- Trailers],
    Announce = case Names of
                   [] -> [];
                   _ -> ["Trailer: ", lists:join(", ", Names), "\r\n"]
               end,
    gen_tcp:send(S, [status_line(Status), header_lines(Headers),
                     "Transfer-Encoding: chunked\r\n", Announce,
                     "Connection: close\r\n\r\n",
                     [[integer_to_list(byte_size(C), 16), "\r\n", C, "\r\n"]
                      || C <- Chunks],
                     "0\r\n", header_lines(Trailers), "\r\n"]).

status_line(Status) ->
    ["HTTP/1.1 ", integer_to_list(Status), " ", reason(Status), "\r\n"].

reason(200) -> "OK";
reason(404) -> "Not Found";
reason(_) -> "Status".

header_lines(Headers) ->
    [[N, ": ", V, "\r\n"] || {N, V} <- Headers].

upper(B) -> string:uppercase(B).
lower(B) -> string:lowercase(B).
