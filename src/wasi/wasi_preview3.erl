-module(wasi_preview3).
-moduledoc """
The WASI 0.3 host: `wasi:cli`, `wasi:clocks`, `wasi:random`, and
`wasi:filesystem`, `wasi:sockets` and `wasi:http` through
`wasi_p3_filesystem`, `wasi_p3_sockets` and `wasi_p3_http`.

WASI 0.3 replaces `wasi:io`'s streams and pollables with the Component Model's
own `stream<T>`, `future<T>` and `async func`. Each interface here is keyed
`Interface@0.3`, so it serves every `0.3.x` import and never answers a 0.2 one
(see `wasm_component`'s import resolution). A 0.3 program built through the
wasip1 adapter imports both versions, so `command/1` is the 0.2 host and this
one together, and `run_command/3` runs a 0.2 or a 0.3 command.

```erlang
{ok, #{stdout := Out, exit_code := 0}} =
    wasi_preview3:run_command(Bin, <<>>, #{args => [~"prog"]}).
```

- stdout and stderr: `write-via-stream` takes the guest's stream and passes
  every write to the sink as it happens (`wasm_async:host_sink/2`).
- stdin: `read-via-stream` gives the guest a stream that a producer fills with
  the input.
- `wait-for` and `wait-until` are async imports: the guest's task waits on a
  timer while the instance's other tasks run.
""".

-export([command/1, run_command/3, run_serve/3, run_serve/4, run_serve_stream/5,
         serve_imports/2, cli/1,
         clocks/0, random/0]).
%% For a component snapshot, as `wasi_preview2' has them.
-export([snapshot_hooks/0, host_remake/1]).

%% The largest HTTP body the host holds, as `wasi_http' has it.
-define(MAX_BODY_BYTES, 8388608).

%% The bytes, or what `wasm_component:prepare/1` made of them.
-type component() :: binary() | wasm_component:prepared().
-type fields() :: [{binary(), binary()}].
-type serve_result() ::
        {ok, 0..65535, fields(), binary()} |
        {ok, 0..65535, fields(), binary(), Trailers :: fields()} |
        {error, term()}.
-export_type([component/0, serve_result/0]).

-define(STDIO_RESULT, {result, none, {enum, [~"io", ~"illegal-byte-sequence", ~"pipe"]}}).

-type host() :: #{{binary(), binary()} => term()}.

-doc """
The WASI 0.2 and 0.3 interfaces this host serves, declared for
`wasm_component:snapshot/2`, as `wasi_preview2:snapshot_hooks/0` declares the
0.2 ones. A 0.3 stdio stream is a stream end, not a host entry: a guest that
holds one after init leaves a task frame open, and the capture is refused.
""".
-spec snapshot_hooks() -> #{binary() => stateless}.
snapshot_hooks() ->
    Keys = maps:keys(command(#{network => #{connect => [], listen => [], resolve => deny}})),
    maps:from_list([{Iface, stateless} || {Iface, _} <- Keys]).

-doc "As `wasi_preview2:host_remake/1`: the 0.3 host's preopens are 0.2's.".
-spec host_remake(map()) -> fun((term()) -> {ok, atom(), term()} | {error, atom()}).
host_remake(Opts) ->
    wasi_preview2:host_remake(Opts).

-doc """
Every import a `wasi:cli/command` needs at 0.2 and at 0.3: the 0.2 host of
`wasi_preview2:command/1` with cli, clocks and random at 0.3 beside it. `Opts`
is as for `wasi_preview2:command/1`.
""".
-spec command(map()) -> host().
command(Opts) ->
    lists:foldl(fun maps:merge/2, wasi_preview2:command(Opts),
                [cli(Opts), clocks(), random(),
                 wasi_p3_filesystem:filesystem(
                   #{mounts => wasi_preview2:command_mounts(Opts)}),
                 wasi_p3_sockets:sockets(Opts),
                 wasi_p3_http:http(Opts)]).

-doc """
Run a command component, 0.2 or 0.3, as `wasi_preview2:run_command/3` does,
with stdin as bytes or a function and `stdout` and `stderr` callbacks if you
want the output as it is written. A 0.3 `wasi:cli/run` export is async, and
its task is run to its end.
""".
-spec run_command(component(), wasi_preview2:stdin(), map()) ->
          {ok, #{stdout := binary(), stderr := binary(), exit_code := integer()}} |
          {error, term()}.
run_command(Bin, Stdin, Extra) ->
    wasi_preview2:run_command_with(Bin, Stdin, Extra, host(Bin)).

%% A component that names no 0.3 interface gets the 0.2 host alone: the 0.3
%% maps are built per run, and a 0.2 program would pay for them for nothing.
host(Component) ->
    case binary:match(wasm_component:source(Component), ~"@0.3.") of
        nomatch -> fun wasi_preview2:command/1;
        _ -> fun command/1
    end.

-doc """
Serve one request through a `wasi:http` handler, 0.2 or 0.3, as
`wasi_preview2:run_serve/3` does. A 0.3 handler is async: its response is
taken once it has one, and its body read while the task writes it; what the
guest does after that runs too, before the instance is destroyed.

A 0.3 request can carry `trailers`, a header list, which the handler reads
from the request's trailers future. A 0.3 response that sets trailers answers
`{ok, Status, Headers, Body, Trailers}`; one that sets none answers the
4-tuple.
""".
-spec run_serve(component(), map(), map()) -> serve_result().
run_serve(Bin, Request, Extra) ->
    run_serve(Bin, Request, Extra, serve_imports(Bin, Extra)).

-doc """
As `run_serve/3`, with the imports `serve_imports/2` built: a server that
serves many requests builds them once, not once per request.

```erlang
Imports = wasi_preview3:serve_imports(Bin, #{}),
{ok, 200, _, _} = wasi_preview3:run_serve(Bin, Request, #{}, Imports).
```
""".
-spec run_serve(component(), map(), map(), map()) -> serve_result().
run_serve(Bin, Request, Extra, Imports) ->
    MaxBody = maps:get(http_max_body_bytes, Extra, ?MAX_BODY_BYTES),
    wasi_preview2:run_serve_with(Bin, Request, Extra, Imports,
                                 fun(I, R) -> serve(I, R, MaxBody) end).

-doc """
The imports `run_serve/4` serves component `Bin` with, under the options
`Extra` (as for `run_serve/3`): the 0.2 host, and the 0.3 host too when the
component names a 0.3 interface. Nothing in them belongs to one request.
""".
-spec serve_imports(component(), map()) -> map().
serve_imports(Bin, Extra) ->
    (host(Bin))(wasi_preview2:serve_options(Extra)).

-doc false.
%% As `run_serve/4', handing a 0.3 response to `Emit' as the guest writes it
%% (`wasi_p3_http:stream_response/2'), and answering `streamed' once it is
%% done. A 0.2 handler answers as `run_serve/4' does. The listener serves
%% through this.
-spec run_serve_stream(component(), map(), map(), map(), fun((tuple()) -> ok)) ->
          serve_result() | streamed.
run_serve_stream(Bin, Request, Extra, Imports, Emit) ->
    wasi_preview2:run_serve_with(
      Bin, Request, Extra, Imports,
      fun(I, R) ->
              serve_with(I, R, fun(Resp) -> wasi_p3_http:stream_response(Resp, Emit) end)
      end).

serve(Instance, Request, MaxBody) ->
    serve_with(Instance, Request,
               fun(Resp) -> wasi_p3_http:take_response(Resp, MaxBody) end).

serve_with(Instance, Request, Take) ->
    case [E || E <- wasm_component:exports(Instance),
               binary:match(E, ~"wasi:http/handler@0.3") =/= nomatch] of
        [Handler | _] ->
            serve_p3(Instance, <<Handler/binary, "#handle">>, Request, Take);
        [] -> wasi_preview2:serve(Instance, Request)
    end.

serve_p3(Instance, Export, Request, Take) ->
    Req = wasi_p3_http:incoming_request(Request),
    Sig = {[handle], {result, handle, wasi_http:error_code()}},
    case wasm_component:start_async(Instance, Export, Sig, [Req]) of
        {ok, {ok, Resp}} ->
            Result = Take(Resp),
            _ = wasm_component:pump(Instance, 5000),
            Result;
        {ok, {error, E}} -> {error, E};
        {error, _} = E -> E
    end.

-doc "`wasi:cli` at 0.3: stdio through streams, the environment, exit, terminals.".
-spec cli(map()) -> host().
cli(Opts) ->
    Stdout = maps:get(stdout, Opts, fun(_) -> ok end),
    Stderr = maps:get(stderr, Opts, fun(_) -> ok end),
    Stdin = maps:get(stdin, Opts, <<>>),
    Cwd = case maps:find(initial_cwd, Opts) of
              {ok, C} -> {some, C};
              error -> none
          end,
    Env = maps:get(env, Opts, []),
    Args = maps:get(args, Opts, []),
    E = ~"wasi:cli/environment@0.3",
    Exit = ~"wasi:cli/exit@0.3",
    maps:merge(
      #{{~"wasi:cli/stdout@0.3", ~"write-via-stream"} => write_via_stream(Stdout),
        {~"wasi:cli/stderr@0.3", ~"write-via-stream"} => write_via_stream(Stderr),
        {~"wasi:cli/stdin@0.3", ~"read-via-stream"} => read_via_stream(Stdin),
        {E, ~"get-environment"} =>
            wasm_component:import_fun({[], {list, {tuple, [string, string]}}},
                                      fun([]) -> Env end),
        {E, ~"get-arguments"} =>
            wasm_component:import_fun({[], {list, string}}, fun([]) -> Args end),
        {E, ~"get-initial-cwd"} =>
            wasm_component:import_fun({[], {option, string}}, fun([]) -> Cwd end)},
      maps:merge(rekey(Exit, wasi_preview2:cli_exit()), terminals())).

%% The guest's stream is the host's from now on: every write reaches the sink
%% as it is made. The future answers at once: the sink takes each write before
%% the guest's `stream.write' returns, so there is nothing left to wait for.
write_via_stream(Sink) ->
    wasm_component:import_fun(
      {[{stream, u8}], {future, ?STDIO_RESULT}},
      fun([H]) ->
              ok = wasm_async:host_sink(H, fun(eof) -> ok; (B) -> Sink(B) end),
              resolved({ok, undefined})
      end).

%% A stream a producer fills with the whole input, then ends; and a future that
%% reports how reading went.
read_via_stream(Stdin) ->
    wasm_component:import_fun(
      {[], {tuple, [{stream, u8}, {future, ?STDIO_RESULT}]}},
      fun([]) ->
              R = wasm_async:new_stream_channel(u8),
              Status = case Stdin of
                           eisdir -> {error, ~"io"};
                           _ -> {ok, undefined}
                       end,
              ok = wasm_async:register_producer(R, stdin_producer(Stdin)),
              {R, resolved(Status)}
      end).

%% Stdin as bytes is handed over at once. As a function, the producer, a
%% process of its own, calls it until it answers `eof', so the guest reads
%% each piece as it comes and the function may block without blocking it.
stdin_producer(F) when is_function(F, 1) ->
    fun(#{owner := O, task_ref := Ref, handle := H}) ->
            feed(F, O, Ref, H)
    end;
stdin_producer(Stdin) ->
    Data = case Stdin of eisdir -> <<>>; Bin -> Bin end,
    fun(#{owner := O, task_ref := Ref, handle := H}) ->
            O ! {async_ready, Ref, H, {data, Data}},
            O ! {async_ready, Ref, H, close}
    end.

feed(F, O, Ref, H) ->
    case F(65536) of
        {ok, Bin} when is_binary(Bin) ->
            Bin =:= <<>> orelse (O ! {async_ready, Ref, H, {data, Bin}}),
            feed(F, O, Ref, H);
        _ ->
            O ! {async_ready, Ref, H, close}
    end.

resolved(Value) ->
    {R, W} = wasm_async:host_future(?STDIO_RESULT),
    ok = wasm_async:host_future_resolve(W, Value),
    R.

terminals() ->
    None = fun(Iface, Field) ->
                   {{<<"wasi:cli/", Iface/binary, "@0.3">>, Field},
                    wasm_component:import_fun({[], {option, handle}},
                                              fun([]) -> none end)}
           end,
    maps:from_list([None(~"terminal-stdin", ~"get-terminal-stdin"),
                    None(~"terminal-stdout", ~"get-terminal-stdout"),
                    None(~"terminal-stderr", ~"get-terminal-stderr")]).

-doc """
`wasi:clocks` at 0.3: the monotonic clock with async `wait-for` and
`wait-until`, the system clock, and a timezone that reports UTC.
""".
-spec clocks() -> host().
clocks() ->
    M = ~"wasi:clocks/monotonic-clock@0.3",
    S = ~"wasi:clocks/system-clock@0.3",
    Tz = ~"wasi:clocks/timezone@0.3",
    Instant = {record, [{~"seconds", s64}, {~"nanoseconds", u32}]},
    #{{M, ~"now"} =>
          wasm_component:import_fun({[], u64},
                                    fun([]) -> wasi_preview2:monotonic_now() end),
      {M, ~"get-resolution"} => wasm_component:import_fun({[], u64}, fun([]) -> 1 end),
      %% The import's result is how many nanoseconds to wait; the producer
      %% sleeps that long, and the guest's task waits meanwhile.
      {M, ~"wait-for"} =>
          {async_import, {[u64], none}, fun([D]) -> wait(D) end, {producer, fun timer/1}},
      {M, ~"wait-until"} =>
          {async_import, {[u64], none},
           fun([When]) -> wait(When - wasi_preview2:monotonic_now()) end,
           {producer, fun timer/1}},
      {S, ~"now"} =>
          wasm_component:import_fun(
            {[], Instant},
            fun([]) ->
                    Ns = erlang:system_time(nanosecond),
                    #{~"seconds" => Ns div 1000000000,
                      ~"nanoseconds" => Ns rem 1000000000}
            end),
      {S, ~"get-resolution"} => wasm_component:import_fun({[], u64}, fun([]) -> 1000 end),
      {Tz, ~"iana-id"} =>
          wasm_component:import_fun({[], {option, string}}, fun([]) -> {some, ~"UTC"} end),
      {Tz, ~"utc-offset"} =>
          wasm_component:import_fun({[Instant], {option, s64}}, fun([_]) -> {some, 0} end),
      {Tz, ~"to-debug-string"} =>
          wasm_component:import_fun({[], string}, fun([]) -> ~"UTC" end)}.

%% A wait that is already over completes at once: the guest sees it ready
%% without suspending.
wait(Ns) when Ns =< 0 -> {returned, undefined};
wait(Ns) -> Ns.

timer(#{owner := O, task_ref := Ref, handle := H, value := Ns}) ->
    sleep((Ns + 999999) div 1000000),
    O ! {async_ready, Ref, H, subtask_complete}.

%% `after' takes at most 2^32 - 1 ms, about 49 days; a guest may ask for more.
sleep(Ms) when Ms > 4294967295 ->
    receive after 4294967295 -> ok end,
    sleep(Ms - 4294967295);
sleep(Ms) ->
    receive after Ms -> ok end.

-doc "`wasi:random` at 0.3: the same functions as 0.2.".
-spec random() -> host().
random() ->
    P2 = wasi_preview2:random(),
    Seed = maps:get({~"wasi:random/insecure-seed", ~"insecure-seed"}, P2),
    maps:merge(
      maps:from_list([{{<<I/binary, "@0.3">>, F}, Fun}
                      || {{I, F}, Fun} <- maps:to_list(P2),
                         I =/= ~"wasi:random/insecure-seed"]),
      #{{~"wasi:random/insecure-seed@0.3", ~"get-insecure-seed"} => Seed}).

%% A 0.2 interface whose functions are unchanged in 0.3, under its 0.3 key.
rekey(Iface, P2) ->
    maps:from_list([{{Iface, F}, Fun} || {{_I, F}, Fun} <- maps:to_list(P2)]).
