-module(wasm_wasi2_serve_SUITE).
-moduledoc """
wasmtime's `p2_cli_serve_*` reactor programs served through
`wasi_preview2:run_serve/3` (the `wasi:http/incoming-handler` path).

Each program exports `wasi:http/incoming-handler`: the host synthesizes an
incoming-request, calls the guest's `handle`, and reads back the response the guest
set on the response-outparam. These are the reactor counterparts of the command
components `wasm_wasi2_p2_SUITE` runs; they assert through the response they build,
so each case here names the response its program is expected to produce.

Skipped without the built fixtures: run `scripts/build-wasmtime-p2.sh`, which puts
the serve reactors in `test/fixtures/wasmtime-p2-serve` (not vendored).
""".

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

all() -> [hello_world, with_print, authority_and_scheme, live_over_h1,
          live_over_h2, a_listener_serves_past_the_load_rate,
          a_handler_serves_natively, a_listener_serves_natively].

init_per_suite(Config) ->
    case filelib:is_dir(dir()) of
        false ->
            wasi_p2_runner:missing_fixtures("no wasmtime serve fixtures");
        true ->
            {ok, _} = application:ensure_all_started(wasm),
            Config
    end.

end_per_suite(_Config) -> ok.

%% The canonical reactor: a 200 with a fixed body.
hello_world(_) ->
    {ok, Status, _Headers, Body} = serve("p2_cli_serve_hello_world", request()),
    ?assertEqual(200, Status),
    ?assertEqual(<<"Hello, WASI!">>, Body).

%% Printing to stdout/stderr during `handle` does not disturb the response.
with_print(_) ->
    {ok, Status, _Headers, Body} = serve("p2_cli_serve_with_print", request()),
    ?assertEqual(200, Status),
    ?assertEqual(<<>>, Body).

%% The program asserts the request authority and scheme the host synthesized, so a
%% 200 back means the incoming-request carried `localhost` over `http`.
authority_and_scheme(_) ->
    {ok, Status, _Headers, _Body} = serve("p2_cli_serve_authority_and_scheme", request()),
    ?assertEqual(200, Status).

%% The reactor served over a live HTTP/1.1 listener: a real client request reaches
%% the guest and its response comes back on the wire.
live_over_h1(_) ->
    {ok, Bin} = file:read_file(filename:join(dir(), "p2_cli_serve_hello_world.component.wasm")),
    {ok, Listener} = wasi_http_listener:start(#{component => Bin, port => 0}),
    try
        {Host, Port} = split(wasi_http_listener:address(Listener)),
        Req = #{host => Host, port => Port, method => <<"GET">>,
                path => <<"/">>, headers => [], body => <<>>},
        {ok, Status, _Headers, Body} = wasi_http_h1:request(Req, 5000),
        ?assertEqual(200, Status),
        ?assertEqual(<<"Hello, WASI!">>, Body)
    after
        wasi_http_listener:stop(Listener)
    end.

%% The same over cleartext HTTP/2. h2 holds a stream's events until a process
%% asks for them, and the listener never asked: every h2 request waited for a
%% body that never came, and was answered 408.
live_over_h2(_) ->
    {ok, Bin} = file:read_file(filename:join(dir(), "p2_cli_serve_hello_world.component.wasm")),
    {ok, Listener} = wasi_http_listener:start(#{component => Bin, port => 0,
                                                transport => h2,
                                                request_timeout => 5000}),
    try
        {Host, Port} = split(wasi_http_listener:address(Listener)),
        Req = #{host => Host, port => Port, method => <<"GET">>,
                path => <<"/">>, headers => [], body => <<>>},
        {ok, Status, _Headers, Body} = wasi_http_h2:request(Req, 10000),
        ?assertEqual(200, Status),
        ?assertEqual(<<"Hello, WASI!">>, Body)
    after
        wasi_http_listener:stop(Listener)
    end.

%% Each request instantiates in its own process, and nothing held the
%% component's four cores between requests, so each one loaded them again.
%% Past `max_module_loads_per_second' every request was a 500: at the default
%% 50, about 12 requests a second for this component. At 6, the second request
%% was already over; the listener now loads the cores once and holds them.
a_listener_serves_past_the_load_rate(_) ->
    {ok, Bin} = file:read_file(filename:join(dir(), "p2_cli_serve_hello_world.component.wasm")),
    with_load_rate(6, fun() ->
        {ok, Listener} = wasi_http_listener:start(#{component => Bin, port => 0}),
        try
            {Host, Port} = split(wasi_http_listener:address(Listener)),
            Req = #{host => Host, port => Port, method => <<"GET">>,
                    path => <<"/">>, headers => [], body => <<>>},
            Statuses = [element(2, wasi_http_h1:request(Req, 5000))
                        || _ <- lists:seq(1, 10)],
            ?assertEqual(lists:duplicate(10, 200), Statuses)
        after
            wasi_http_listener:stop(Listener)
        end
    end).

%% `execution => native' reaches the handler's cores: the same response, from
%% the engine. Fail-first: the runner gave `execution' to the import builder,
%% which ignored it.
a_handler_serves_natively(_) ->
    native(fun() ->
                   {ok, Bin} = file:read_file(
                                 filename:join(dir(), "p2_cli_serve_hello_world"
                                                      ".component.wasm")),
                   Want = wasi_preview2:run_serve(Bin, request(), #{}),
                   {Got, Runs} = engine_runs(
                                   fun() ->
                                           wasi_preview2:run_serve(
                                             Bin, request(),
                                             #{execution => native})
                                   end),
                   ?assertMatch({ok, 200, _, <<"Hello, WASI!">>}, Want),
                   ?assertEqual(Want, Got),
                   ?assert(Runs >= 1, no_engine_entry)
           end).

%% And through a live listener, whose `serve_opts' are the runner's options.
a_listener_serves_natively(_) ->
    native(fun() ->
                   {ok, Bin} = file:read_file(
                                 filename:join(dir(), "p2_cli_serve_hello_world"
                                                      ".component.wasm")),
                   {ok, Listener} = wasi_http_listener:start(
                                      #{component => Bin, port => 0,
                                        serve_opts => #{execution => native}}),
                   try
                       {Host, Port} = split(wasi_http_listener:address(Listener)),
                       Req = #{host => Host, port => Port, method => <<"GET">>,
                               path => <<"/">>, headers => [], body => <<>>},
                       {Answer, Runs} = engine_runs(
                                          fun() ->
                                                  wasi_http_h1:request(Req, 5000)
                                          end),
                       ?assertMatch({ok, 200, _, <<"Hello, WASI!">>}, Answer),
                       ?assert(Runs >= 1, no_engine_entry)
                   after
                       wasi_http_listener:stop(Listener)
                   end
           end).

native(Fun) ->
    case wasm_vm:available() of
        true -> Fun();
        false -> {skip, "the native engine is not built on this node"}
    end.

%% How many runs the engine started while `Fun' ran, in any process.
engine_runs(Fun) ->
    {module, _} = code:ensure_loaded(wasm_mem_nif),
    MFA = {wasm_mem_nif, vm_start, 8},
    1 = erlang:trace_pattern(MFA, true, [call_count]),
    _ = erlang:trace_pattern(MFA, restart, [call_count]),
    R = Fun(),
    {call_count, N} = erlang:trace_info(MFA, call_count),
    _ = erlang:trace_pattern(MFA, false, [call_count]),
    {R, N}.

%% The module cache reads its rate when it starts.
with_load_rate(Rate, Fun) ->
    Old = application:get_env(wasm, max_module_loads_per_second),
    ok = application:stop(wasm),
    ok = application:set_env(wasm, max_module_loads_per_second, Rate),
    {ok, _} = application:ensure_all_started(wasm),
    try Fun()
    after
        ok = application:stop(wasm),
        case Old of
            {ok, V} -> application:set_env(wasm, max_module_loads_per_second, V);
            undefined -> application:unset_env(wasm, max_module_loads_per_second)
        end,
        {ok, _} = application:ensure_all_started(wasm)
    end.

split(Addr) ->
    [Host, PortBin] = binary:split(Addr, <<":">>),
    {Host, binary_to_integer(PortBin)}.

%% A GET / over http from localhost, the request every case here serves.
request() ->
    #{method => <<"GET">>, path => <<"/">>, scheme => <<"http">>,
      authority => <<"localhost">>, headers => [], body => <<>>}.

serve(Name, Request) ->
    {ok, Bin} = file:read_file(filename:join(dir(), Name ++ ".component.wasm")),
    wasi_preview2:run_serve(Bin, Request, #{compile => true}).

dir() ->
    filename:join([code:lib_dir(wasm), "..", "..", "..", "..",
                   "test", "fixtures", "wasmtime-p2-serve"]).
