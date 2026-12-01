-module(openai_wasi_nn).
-moduledoc """
A `wasi_nn` backend: a WebAssembly component that imports `wasi:nn`
runs its models on any OpenAI-compatible HTTP endpoint: llama.cpp's
server, Ollama, vLLM, LM Studio, erllama_server, or a hosted API.

Name this module as the `backend` of the `nn` grant you pass to
erlang_wasm, and map each name a guest may load to a model the endpoint
serves:

```erlang
Grant = #{
    backend => openai_wasi_nn,
    models => [<<"chat">>, <<"embed">>],
    backend_opts => #{
        endpoint => <<"http://127.0.0.1:8080/v1">>,
        api_key => <<"sk-...">>,
        models => #{
            <<"chat">> => #{
                model => <<"qwen2.5-7b-instruct">>,
                task => completion,
                request_opts => #{<<"temperature">> => 0.2}
            },
            <<"embed">> => #{model => <<"bge-m3">>, task => embedding}
        }
    }
}.
```

A `completion` graph reads the first input tensor as a UTF-8 prompt and
answers one `u8` tensor named `output` holding the reply, from
`POST /chat/completions` with `stream` forced to `false`. An
`embedding` graph reads the first input tensor as UTF-8 text and
answers one `fp32` tensor named `embedding`, little-endian, from
`POST /embeddings`. The guest sets nothing but the text: sampling and
length come from `request_opts`. A context holds no state; a guest
that wants a multi-turn conversation sends the whole transcript as the
prompt. The answer comes once; nothing streams, because `wasi:nn` has
no way to stream.

The endpoint and the API key stay on the host: a guest only ever sees
the names you grant, and a name you do not grant answers `not-found`
before this module is called. This backend never loads a model from
bytes (`load` answers `unsupported-operation`) and `close/1` does
nothing: the endpoint owns the models.

HTTP goes through hackney. `https` endpoints verify the peer against the
operating system's CA store; set `ssl_opts` in the options for a private
CA (`cacerts` or `cacertfile`).
`compute` blocks until the endpoint answers, bounded by
`recv_timeout_ms`; run the component in a worker if you need a hard
bound. Failures come back as `wasi:nn` errors: 400 and 422 are
`invalid_argument`, 401 and 403 are `security`, 404 is `not_found`,
413 is `too_large`, a timeout is `timeout`, and anything else,
including a malformed answer, is `runtime_error`. An error message is
at most 1024 bytes of UTF-8 and never carries a host path or term.
""".
-behaviour(wasi_nn).

-export([load_by_name/2, init_execution_context/1, compute/2, close/1]).

-export_type([backend_opts/0, entry/0, task/0, graph/0]).

-doc "What a graph does with its input.".
-type task() :: completion | embedding.

-doc """
One guest-visible model: the model id the endpoint serves, the task,
and for a completion any extra fields of the request body. Any of
`endpoint`, `api_key`, `recv_timeout_ms`, `request_opts` and
`ssl_opts` may also be set here, overriding the top level for this
name only.
""".
-type entry() :: #{
    model := binary(),
    task => task(),
    request_opts => map(),
    endpoint => binary(),
    api_key => binary(),
    recv_timeout_ms => pos_integer(),
    ssl_opts => [term()]
}.

-doc """
The `backend_opts` of the grant: the endpoint every model is served
from, and the guest-visible name to entry map. `endpoint` and
`models` are required; `api_key` adds an `Authorization: Bearer`
header, `recv_timeout_ms` bounds the HTTP call (30000 by default),
`request_opts` is merged into every request body, and `ssl_opts`
overrides the TLS options of `https` endpoints.
""".
-type backend_opts() :: #{
    endpoint := binary(),
    api_key => binary(),
    recv_timeout_ms => pos_integer(),
    request_opts => map(),
    ssl_opts => [term()],
    models := #{binary() => entry()}
}.

-doc "A loaded graph, and its execution context: a checked entry.".
-type graph() :: #{
    endpoint := binary(),
    api_key => binary(),
    recv_timeout_ms := pos_integer(),
    ssl_opts := [term()],
    model := binary(),
    task := task(),
    request_opts := map()
}.

%% ============================================================================
%% wasi_nn callbacks
%% ============================================================================

-doc """
Resolve a granted name to its entry. A name with no entry is
`not_found`; an entry of the wrong shape is `invalid_argument`.
""".
-spec load_by_name(binary(), term()) ->
    {ok, graph()} | {error, wasi_nn:error()}.
load_by_name(Name, BackendOpts) when is_map(BackendOpts) ->
    case BackendOpts of
        #{models := Models} when is_map(Models) ->
            case maps:find(Name, Models) of
                {ok, Entry} when is_map(Entry) ->
                    graph(BackendOpts, Entry);
                {ok, _NotAMap} ->
                    {error, {invalid_argument,
                        <<"a model entry must be a map">>}};
                error ->
                    {error, {not_found, <<"no such model">>}}
            end;
        _ ->
            {error, {invalid_argument, <<"backend_opts needs a models map">>}}
    end;
load_by_name(_Name, _BackendOpts) ->
    {error, {not_found, <<"no such model">>}}.

-doc "A context is the graph itself: a request holds no state between calls.".
-spec init_execution_context(graph()) -> {ok, graph()}.
init_execution_context(Graph) ->
    {ok, Graph}.

-doc """
Run the task on the first input tensor, which must be `u8` and hold
UTF-8 text. Its name and its dimensions are ignored.
""".
-spec compute(graph(), [{binary(), wasi_nn:tensor()}]) ->
    {ok, [{binary(), wasi_nn:tensor()}]} | {error, wasi_nn:error()}.
compute(Graph, [{_Name, #{type := u8, data := Data}} | _]) when
    is_binary(Data)
->
    case unicode:characters_to_binary(Data, utf8, utf8) of
        Data -> run(Graph, Data);
        _ -> {error, {invalid_argument, <<"the input is not UTF-8">>}}
    end;
compute(_Context, [_ | _]) ->
    {error, {invalid_argument, <<"the first input must be a u8 tensor">>}};
compute(_Context, _Inputs) ->
    {error, {invalid_argument, <<"no input">>}}.

-doc "Nothing to free: the endpoint owns the model.".
-spec close({graph | context, term()}) -> ok.
close(_GraphOrContext) ->
    ok.

%% ============================================================================
%% Internal: the graph
%% ============================================================================

graph(Opts, Entry) ->
    case Entry of
        #{model := Model} when is_binary(Model) ->
            case maps:get(task, Entry, completion) of
                completion -> resolved(Opts, Entry, Model, completion);
                embedding -> resolved(Opts, Entry, Model, embedding);
                _Other ->
                    {error, {invalid_argument,
                            <<"task must be completion or embedding">>}}
            end;
        _ ->
            {error, {invalid_argument, <<"a model entry needs a model id">>}}
    end.

resolved(Opts, Entry, Model, Task) ->
    case pick(Entry, Opts, endpoint) of
        Endpoint when is_binary(Endpoint) ->
            Timeout = pick(Entry, Opts, recv_timeout_ms, 30000),
            ReqOpts = pick(Entry, Opts, request_opts, #{}),
            SslOpts = pick(Entry, Opts, ssl_opts, []),
            ApiKey = pick(Entry, Opts, api_key, undefined),
            if
                is_integer(Timeout), Timeout > 0,
                is_map(ReqOpts), is_list(SslOpts) ->
                    Graph = #{
                        endpoint => Endpoint,
                        model => Model,
                        task => Task,
                        recv_timeout_ms => Timeout,
                        request_opts => ReqOpts,
                        ssl_opts => SslOpts
                    },
                    case ApiKey of
                        undefined -> {ok, Graph};
                        _ when is_binary(ApiKey) ->
                            {ok, Graph#{api_key => ApiKey}};
                        _ ->
                            {error, {invalid_argument,
                                      <<"api_key must be a binary">>}}
                    end;
                true ->
                    {error,
                        {invalid_argument,
                            <<"bad recv_timeout_ms, request_opts"
                              " or ssl_opts">>}}
            end;
        _ ->
            {error, {invalid_argument, <<"a model entry needs an endpoint">>}}
    end.

pick(Entry, Opts, Key) ->
    case maps:find(Key, Entry) of
        {ok, V} -> V;
        error -> maps:get(Key, Opts, undefined)
    end.

pick(Entry, Opts, Key, Default) ->
    case maps:find(Key, Entry) of
        {ok, V} -> V;
        error -> maps:get(Key, Opts, Default)
    end.

%% ============================================================================
%% Internal: the tasks
%% ============================================================================

run(Graph, Text) ->
    try
        case maps:get(task, Graph) of
            completion -> completion(Graph, Text);
            embedding -> embedding(Graph, Text)
        end
    catch
        _:_ -> {error, {runtime_error, <<"the request failed">>}}
    end.

completion(Graph, Text) ->
    Body = maps:merge(maps:get(request_opts, Graph), #{
        <<"model">> => maps:get(model, Graph),
        <<"stream">> => false,
        <<"messages">> => [#{<<"role">> => <<"user">>, <<"content">> => Text}]
    }),
    case post(Graph, <<"/chat/completions">>, Body) of
        {ok, Json} ->
            Content = completion_content(Json),
            {ok, [
                {<<"output">>,
                    #{dimensions => [byte_size(Content)],
                      type => u8, data => Content}}
            ]};
        {error, _Reason} = Refused ->
            Refused
    end.

embedding(Graph, Text) ->
    Body = maps:merge(maps:get(request_opts, Graph), #{
        <<"model">> => maps:get(model, Graph),
        <<"input">> => Text
    }),
    case post(Graph, <<"/embeddings">>, Body) of
        {ok, Json} ->
            Vector = embedding_vector(Json),
            Data = <<<<F:32/float-little>> || F <- Vector>>,
            {ok, [
                {<<"embedding">>,
                    #{dimensions => [length(Vector)],
                      type => fp32, data => Data}}
            ]};
        {error, _Reason} = Refused ->
            Refused
    end.

%% These raise on a malformed answer; `run/2` turns a raise into a
%% `runtime_error`.
completion_content(Json) ->
    [Choice | _] = maps:get(<<"choices">>, Json),
    Content = maps:get(<<"content">>, maps:get(<<"message">>, Choice)),
    true = is_binary(Content),
    Content.

embedding_vector(Json) ->
    [Datum | _] = maps:get(<<"data">>, Json),
    Vector = maps:get(<<"embedding">>, Datum),
    true = is_list(Vector) andalso lists:all(fun is_number/1, Vector),
    Vector.

%% ============================================================================
%% Internal: HTTP
%% ============================================================================

post(Graph, Path, Body) ->
    {ok, _} = application:ensure_all_started(hackney),
    Url = join(maps:get(endpoint, Graph), Path),
    Headers = headers(Graph),
    Timeout = maps:get(recv_timeout_ms, Graph),
    ReqOpts = [
        {recv_timeout, Timeout},
        {connect_timeout, Timeout},
        {pool, false}
    ]
        ++ ssl_request_opts(Graph, Url),
    JsonBody = iolist_to_binary(json:encode(Body)),
    case hackney:request(post, Url, Headers, JsonBody, ReqOpts) of
        %% hackney 4 answers with the body in the tuple, never a client ref.
        {ok, Status, _RespHeaders, RespBody} when
            is_integer(Status), is_binary(RespBody)
        ->
            answer(Status, RespBody);
        {ok, Status, _RespHeaders} when is_integer(Status) ->
            answer(Status, <<>>);
        {error, timeout} ->
            {error, {timeout, <<"the endpoint did not answer in time">>}};
        {error, _Reason} ->
            {error, {runtime_error, <<"the endpoint could not be reached">>}}
    end.

answer(200, RespBody) ->
    decode(RespBody);
answer(Status, RespBody) ->
    {error, status_error(Status, RespBody)}.

headers(Graph) ->
    Base = [
        {<<"content-type">>, <<"application/json">>},
        {<<"accept">>, <<"application/json">>}
    ],
    case maps:get(api_key, Graph, undefined) of
        undefined -> Base;
        Key -> [{<<"authorization">>, <<"Bearer ", Key/binary>>} | Base]
    end.

%% The base URL with no trailing slash, and the path with one.
join(Endpoint, Path) ->
    E = case binary:last(Endpoint) of
        $/ -> binary:part(Endpoint, 0, byte_size(Endpoint) - 1);
        _ -> Endpoint
    end,
    <<E/binary, Path/binary>>.

ssl_request_opts(Graph, Url) ->
    case Url of
        <<"https://", _/binary>> ->
            [{ssl_options, ssl_defaults(maps:get(ssl_opts, Graph))}];
        _ ->
            []
    end.

%% The peer is verified unless the embedder said otherwise; with no
%% `cacerts` or `cacertfile` of its own, ssl uses the operating system's
%% CA store, and a private CA is one of those two in `ssl_opts`.
ssl_defaults(User) ->
    case proplists:get_value(verify, User) of
        undefined -> [{verify, verify_peer} | User];
        _ -> User
    end.

decode(Body) ->
    try json:decode(Body) of
        Json when is_map(Json) -> {ok, Json};
        _NotAnObject -> {error, {runtime_error, <<"a malformed answer">>}}
    catch
        _:_ -> {error, {runtime_error, <<"a malformed answer">>}}
    end.

%% ============================================================================
%% Internal: errors
%% ============================================================================

status_error(Status, Body) ->
    {status_code(Status), server_message(Status, Body)}.

status_code(400) -> invalid_argument;
status_code(401) -> security;
status_code(403) -> security;
status_code(404) -> not_found;
status_code(413) -> too_large;
status_code(422) -> invalid_argument;
status_code(_) -> runtime_error.

%% The endpoint's own message when it sent one; a fixed text otherwise.
%% No host term or path is formatted into a message.
server_message(Status, Body) ->
    Fallback = <<"the endpoint answered ", (integer_to_binary(Status))/binary>>,
    try json:decode(Body) of
        #{<<"error">> := #{<<"message">> := Msg}} when is_binary(Msg) ->
            limit_message(Msg);
        _ ->
            Fallback
    catch
        _:_ -> Fallback
    end.

%% A `wasi:nn` error message is at most 1024 bytes of UTF-8.
limit_message(Bin) when is_binary(Bin), byte_size(Bin) =< 1024 -> Bin;
limit_message(Bin) when is_binary(Bin) ->
    drop_partial_rune(binary:part(Bin, 0, 1024)).

%% The last byte of a complete rune is never a continuation byte.
drop_partial_rune(Bin) when byte_size(Bin) > 0 ->
    case binary:last(Bin) band 16#C0 of
        16#80 -> drop_partial_rune(binary:part(Bin, 0, byte_size(Bin) - 1));
        _ -> Bin
    end;
drop_partial_rune(<<>>) ->
    <<>>.
