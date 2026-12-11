#!/usr/bin/env escript
%% Measurement only. A live py_reactor instance answering fixed-entry
%% requests, as `wasm_python' would after its capture, but with no image: the
%% engine cannot run a restored one in this stage, so both sides here are
%% live.
%%
%%   pylive.escript time SIDE UNIT       20 warm requests, then 50 timed;
%%                                       prints the median and the rest
%%   pylive.escript first SIDE UNIT      from load to the first answer
%%   pylive.escript unit HOT OUT         a unit for a native memory 0
%% SIDE engine | compiled (UNIT read for compiled). Run from a tree whose
%% fixtures hold py_reactor.wasm and py_reactor_lib.
-mode(compile).
-define(PATH, "test/fixtures/lang/py_reactor.wasm").
-define(LIB, "test/fixtures/lang/py_reactor_lib").
-define(ENTRY, ~"import worker, json\n\ndef run(c):\n    if 'items' not in c:\n        return {'answer': c['value'] + 1}\n    out = {}\n    for it in c['items']:\n        out.setdefault(it['k'], []).append(it['v'] * 2)\n    s = json.dumps(out, sort_keys=True)\n    return {'n': len(c['items']), 'keys': sorted(out), 'len': len(s),\n            'top': max(it['v'] for it in c['items'])}\n\nworker.set_entry(run)\n").
-define(UNBOUNDED, #{fuel => infinity, timeout => infinity}).

main(["unit", Hot, Out]) ->
    {ok, _} = application:ensure_all_started(wasm),
    logger:set_primary_config(level, error),
    {ok, H} = wasm:load_file(?PATH),
    {ok, B} = file:read_file(Hot),
    Fs = [binary_to_integer(L) || L <- binary:split(B, <<"\n">>, [global]),
                                  L =/= <<>>],
    {T, {ok, Unit, Info}} =
        timer:tc(wasm, precompile, [H, #{functions => Fs, memory => native}]),
    ok = file:write_file(Out, Unit),
    io:format("~b functions, ~b bytes, ~b ms, ~p~n",
              [length(Fs), byte_size(Unit), T div 1000, Info]),
    halt();
main(["time", Side, Unit]) ->
    setup(),
    R = in_proc(fun() ->
                    {_, I} = boot(Side, Unit),
                    Req = items(),
                    [ok = once(I, Req) || _ <- lists:seq(1, 20)],
                    L0 = load(),
                    C0 = wasm_jit:counts(),
                    Ts = [element(1, timer:tc(fun() -> ok = once(I, Req) end))
                          || _ <- lists:seq(1, 50)],
                    C1 = wasm_jit:counts(),
                    {L0, Ts, maps:map(fun(K, V) -> V - maps:get(K, C0) end,
                                      C1)}
                end),
    {L0, Ts, D} = R,
    S = lists:sort(Ts),
    io:format("side ~s~nload start ~s~nload end ~s~nruns ~w~n"
              "median ~b~nmin ~b~np90 ~b~nengine ~s~ncounts ~p~n",
              [Side, L0, load(), Ts, lists:nth(25, S), hd(S),
               lists:nth(45, S), engine(Side), D]),
    halt();
main(["first", Side, Unit]) ->
    setup(),
    {Us, _} = timer:tc(fun() ->
                  in_proc(fun() ->
                      {_, I} = boot(Side, Unit),
                      ok = once(I, items())
                  end)
              end),
    io:format("side ~s~nfirst_us ~b~nengine ~s~n", [Side, Us, engine(Side)]),
    halt().

setup() ->
    {ok, _} = application:ensure_all_started(wasm),
    logger:set_primary_config(level, error),
    {module, _} = code:ensure_loaded(wasm_mem_nif),
    _ = erlang:trace_pattern({wasm_mem_nif, vm_start, 8}, true, [call_count]),
    ok.

boot(Side, Unit) ->
    {ok, H} = wasm:load_file(?PATH),
    Opts = case Side of
               "engine" -> #{execution => native};
               "compiled" ->
                   ok = wasm:preload(Unit),
                   #{compile => true,
                     memory_opts => #{0 => #{kind => native}}}
           end,
    {ok, I} = wasm:instantiate(H, imports(), Opts),
    [{ok, _} = wasm:call(I, F, [], ?UNBOUNDED)
     || F <- [~"_initialize", ~"init", ~"handle"]],
    {ok, [1]} = wasm:call(I, ~"has_entry", [], ?UNBOUNDED),
    {H, I}.

once(I, Context) ->
    put(py_context, wasm_script_v1:encode_context(Context)),
    put(py_result, undefined),
    {ok, _} = wasm:call(I, ~"call", [], ?UNBOUNDED),
    case get(py_result) of
        undefined -> error(no_result);
        _ -> ok
    end.

items() ->
    #{~"items" => [#{~"k" => integer_to_binary(I rem 7), ~"v" => I}
                   || I <- lists:seq(1, 200)]}.

imports() ->
    Dir = filename:join("/tmp", "t2-pylive"),
    ok = filelib:ensure_path(Dir),
    ok = file:write_file(filename:join(Dir, "main.py"), ?ENTRY),
    ok = file:write_file(filename:join(Dir, "context.json"), ~"null"),
    Quiet = fun(_) -> ok end,
    Wasi = wasi_preview1:imports(
             #{args => [~"python"], env => #{},
               dirs => [{~"/", Dir, read}, {~"/lib", ?LIB, read}],
               clocks => [monotonic], random => strong,
               stdout => Quiet, stderr => Quiet}),
    Wasi#{{~"worker", ~"context_size"} =>
              fun(_Ctx, []) -> {ok, [byte_size(context())]} end,
          {~"worker", ~"context"} =>
              fun(Ctx, [Ptr, Len]) ->
                      C = context(),
                      N = max(0, min(Len, byte_size(C))),
                      case wasm:write_memory(Ctx, Ptr band 16#FFFFFFFF,
                                             binary_part(C, 0, N)) of
                          ok -> {ok, [N]};
                          {error, _} -> {ok, [-1]}
                      end
              end,
          {~"worker", ~"result"} =>
              fun(Ctx, [Ptr, Len]) ->
                      {ok, Bytes} = wasm:read_memory(Ctx, Ptr, Len),
                      put(py_result, Bytes),
                      {ok, []}
              end}.

context() ->
    case get(py_context) of
        undefined -> ~"null";
        C -> C
    end.

engine("engine") ->
    {call_count, N} = erlang:trace_info({wasm_mem_nif, vm_start, 8},
                                        call_count),
    N > 0 orelse error(not_in_engine),
    io_lib:format("entered ~b", [N]);
engine(_) -> "n/a".

%% A request process as a worker's runner has: a heap floor, so neither side
%% collects its way through the requests.
in_proc(F) ->
    {Pid, Ref} = spawn_opt(fun() -> exit({done, F()}) end,
                           [monitor, {min_heap_size, 1000000}]),
    receive {'DOWN', Ref, process, Pid, {done, R}} -> R;
            {'DOWN', Ref, process, Pid, Why} -> error(Why)
    end.

load() -> string:trim(os:cmd("sysctl -n vm.loadavg")).
