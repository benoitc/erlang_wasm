#!/usr/bin/env escript
%% Measurement only. One run, in this emulator, of a restored reactor worker.
%%
%%   nr.escript warm    GUEST ARM SHAPE AHEAD FLOOR UNIT IMAGES
%%   nr.escript cold    GUEST ARM SHAPE UNIT IMAGES      IMAGES empty
%%   nr.escript restore GUEST ARM UNIT IMAGES
%%   nr.escript image   GUEST SHAPE IMAGES               file one image
%%   nr.escript unit    GUEST HOTFILE KIND OUT           KIND words64 | native
%%   nr.escript record  GUEST IMAGES OUT                 the since-mark list
%%
%% GUEST py | qjs; ARM W | N | NC; SHAPE handle | entry; AHEAD on | off;
%% FLOOR default | words; UNIT a file or none. Prints one line of key=value,
%% ending in ok=1, or ok=0 and why. Run from a tree whose fixtures hold
%% py_reactor.wasm, py_reactor_lib and qjs_reactor.wasm.
-mode(compile).
-define(PY, "test/fixtures/lang/py_reactor.wasm").
-define(LIB, "test/fixtures/lang/py_reactor_lib").
-define(QJS, "test/fixtures/lang/qjs_reactor.wasm").
-define(REAL, ~"import json\n\ndef main(c):\n    out = {}\n    for it in c['items']:\n        out.setdefault(it['k'], []).append(it['v'] * 2)\n    s = json.dumps(out, sort_keys=True)\n    return {'n': len(c['items']), 'keys': sorted(out), 'len': len(s),\n            'top': max(it['v'] for it in c['items'])}\n").
-define(ENTRY, ~"import worker, json\n\ndef run(c):\n    if 'items' not in c:\n        return {'answer': c['value'] + 1}\n    out = {}\n    for it in c['items']:\n        out.setdefault(it['k'], []).append(it['v'] * 2)\n    s = json.dumps(out, sort_keys=True)\n    return {'n': len(c['items']), 'keys': sorted(out), 'len': len(s),\n            'top': max(it['v'] for it in c['items'])}\n\nworker.set_entry(run)\n").
-define(QSRC, ~"export function main(c) { return {doubled: c.n * 2}; }").

main(Args) ->
    try run(Args) of
        Fields -> say(Fields)
    catch C:E:S ->
            io:format("ok=0 why=~0p~n", [{C, E, hd(S ++ [none])}]),
            halt(1)
    end.

say(Fields) ->
    Bad = [W || {why, W} <- Fields],
    io:format("~s ok=~b~s~n",
              [lists:join(" ", [io_lib:format("~s=~w", [K, V])
                                || {K, V} <- Fields, K =/= why]),
               case Bad of [] -> 1; _ -> 0 end,
               [io_lib:format(" why=~0p", [B]) || B <- Bad]]),
    halt(case Bad of [] -> 0; _ -> 1 end).

%%% ---------------------------------------------------------------- runs ---

run(["warm", G, Arm, Shape, Ahead, Floor, Unit, Images]) ->
    start(Images),
    preload(G, Unit),
    {Adapter, Opts} = opts(G, Arm, Shape, Ahead, Floor),
    Before = files(Images),
    {{StartUs, {ok, W}}, Stored} =
        stored(fun() ->
                       timer:tc(wasm_script_worker, start_link, [Adapter, Opts])
               end),
    Rewritten = Stored > 0,
    Req = request(G, Shape),
    Want = answer(W, Req),
    [Want = answer(W, Req) || _ <- lists:seq(1, 19)],
    {Ts, Proof} =
        proved(fun() ->
                       [begin
                            ahead(Ahead, W),
                            {T, Want} = timer:tc(fun() -> answer(W, Req) end),
                            T
                        end || _ <- lists:seq(1, samples())]
               end),
    S = lists:sort(Ts),
    N = length(S),
    [{median_us, lists:nth((N + 1) div 2, S)}, {min_us, hd(S)},
     {p90_us, lists:nth(max(1, (N * 9) div 10), S)}, {start_us, StartUs},
     {load, load()} | Proof]
        ++ check(G, Arm, Proof, N)
        ++ [{why, no_filed_image} || Before =:= []]
        ++ [{why, image_was_captured} || Rewritten];
run(["cold", G, Arm, Shape, Unit, Images]) ->
    start(Images),
    [] = files(Images),
    {Adapter, Opts} = opts(G, Arm, Shape, "off", "default"),
    Req = request(G, Shape),
    T0 = erlang:monotonic_time(microsecond),
    {ok, _} = wasm:load_file(path(G)),
    T1 = erlang:monotonic_time(microsecond),
    preload(G, Unit),
    T2 = erlang:monotonic_time(microsecond),
    {{ok, W}, Proof} =
        proved(fun() -> wasm_script_worker:start_link(Adapter, Opts) end),
    T3 = erlang:monotonic_time(microsecond),
    {First, FirstProof} = proved(fun() -> answer(W, Req) end),
    T4 = erlang:monotonic_time(microsecond),
    true = is_map(First) orelse is_list(First),
    Filed = length(files(Images)),
    [{total_us, T4 - T0}, {load_us, T1 - T0}, {preload_us, T2 - T1},
     {start_us, T3 - T2}, {first_us, T4 - T3}, {filed, Filed},
     {load, load()}
     | [{list_to_atom("capture_" ++ atom_to_list(K)), V} || {K, V} <- Proof]]
        ++ [{list_to_atom("first_" ++ atom_to_list(K)), V}
            || {K, V} <- FirstProof]
        ++ [{why, {filed, Filed}} || Filed =/= 1];
run(["restore", G, Arm, Unit, Images]) ->
    start(Images),
    preload(G, Unit),
    {Adapter, Opts} = opts(G, Arm, "handle", "off", "default"),
    Before = files(Images),
    {{ok, W}, Stored} =
        stored(fun() -> wasm_script_worker:start_link(Adapter, Opts) end),
    Rewritten = Stored > 0,
    State = sys:get_state(W),
    Limits = element(5, State),
    Floor = element(6, State),
    Image = element(10, State),
    #{imports := ImportSet} = element(11, State),
    RO = maps:merge(Limits, restore_opts(ImportSet)),
    Bindings = maps:get(bindings, ImportSet),
    Self = self(),
    {Pid, Mon} =
        spawn_opt(fun() -> Self ! {done, self(), restores(Image, Bindings, RO)}
                  end,
                  [monitor | case Floor of 0 -> [];
                                 _ -> [{min_heap_size, Floor}] end]),
    R = receive {done, Pid, X} -> X;
            {'DOWN', Mon, process, Pid, Why} -> error({restorer, Why})
        end,
    R ++ [{load, load()}] ++ [{why, no_filed_image} || Before =:= []]
        ++ [{why, image_was_captured} || Rewritten];
run(["image", G, Shape, Images]) ->
    start(Images),
    {Adapter, Opts} = opts(G, "W", Shape, "off", "default"),
    {T, {ok, W}} = timer:tc(wasm_script_worker, start_link, [Adapter, Opts]),
    First = answer(W, request(G, Shape)),
    Filed = length(files(Images)),
    [{start_us, T}, {files, Filed}, {answer_is_map, is_map(First)}]
        ++ [{why, nothing_filed} || Filed =:= 0];
run(["unit", G, Hot, Kind, Out]) ->
    start(none),
    {ok, H} = wasm:load_file(path(G)),
    {ok, B} = file:read_file(Hot),
    Fs = [binary_to_integer(L) || L <- binary:split(B, <<"\n">>, [global]),
                                  L =/= <<>>],
    {T, {ok, Unit, _Info}} =
        timer:tc(wasm, precompile,
                 [H, #{functions => Fs, memory => list_to_atom(Kind)}]),
    ok = file:write_file(Out, Unit),
    [{functions, length(Fs)}, {bytes, byte_size(Unit)}, {build_us, T}];
run(["record", G, Images, Out]) ->
    start(Images),
    {ok, H} = wasm:load_file(path(G)),
    {Adapter, Opts0} = opts(G, "W", "handle", "off", "default"),
    Opts = Opts0#{limits => maps:remove(compile, maps:get(limits, Opts0))},
    {ok, W} = wasm_script_worker:start_link(Adapter, Opts),
    Req = request(G, "handle"),
    _ = answer(W, Req),
    {ok, Mark} = wasm_jit:mark(H),
    [_ = answer(W, Req) || _ <- lists:seq(1, 20)],
    {ok, Fs} = wasm_jit:executed_functions(H, #{since => Mark}),
    ok = file:write_file(Out, [[integer_to_list(F), $\n]
                               || F <- lists:sort(Fs)]),
    [{functions, length(Fs)}].

%%% ------------------------------------------------------------- the arms ---

opts(py, Arm, Shape, Ahead, Floor) ->
    Limits0 = (wasm_python:limits())#{max_heap_words => 32 * 1024 * 1024},
    Base = #{path => ?PY, lib => ?LIB, root => scratch,
             capture_timeout => 600_000, capture_min_heap_words => 2_000_000},
    with(Arm, Shape, Ahead, Floor, wasm_python, Base, Limits0);
opts(qjs, Arm, Shape, Ahead, Floor) ->
    Limits0 = #{timeout => 120_000, fuel => infinity},
    with(Arm, Shape, Ahead, Floor, wasm_javascript,
         #{path => ?QJS, root => scratch}, Limits0);
opts(G, Arm, Shape, Ahead, Floor) when is_list(G) ->
    opts(list_to_atom(G), Arm, Shape, Ahead, Floor).

with(Arm, Shape, Ahead, Floor, Adapter, Base, Limits0) ->
    Tiered = Limits0#{compile => true, fuel => infinity},
    Arms = #{"W" => #{limits => Tiered},
             "N" => #{limits => Limits0, execution => native},
             "NC" => #{limits => Tiered, memory => native}},
    Extra = maps:merge(
              case Shape of "entry" -> #{entry => ?ENTRY}; _ -> #{} end,
              maps:merge(
                case Ahead of "on" -> #{restore_ahead => true}; _ -> #{} end,
                case Floor of
                    "default" -> #{};
                    Words -> #{runner_min_heap_words =>
                                   list_to_integer(Words)}
                end)),
    {Adapter, maps:merge(maps:merge(Base, maps:get(Arm, Arms)), Extra)}.

path(py) -> ?PY;
path(qjs) -> ?QJS;
path(G) -> path(list_to_atom(G)).

request(G, Shape) when is_list(G) -> request(list_to_atom(G), Shape);
request(py, "entry") -> #{context => #{~"items" => items()}};
request(py, "handle") -> #{source => ?REAL, context => #{~"items" => items()}};
request(qjs, _) -> #{source => ?QSRC, context => #{~"n" => 21}}.

items() ->
    [#{~"k" => integer_to_binary(I rem 7), ~"v" => I}
     || I <- lists:seq(1, 200)].

answer(W, Req) ->
    case wasm_script_worker:run(W, Req) of
        {ok, #{result := R}} -> R;
        Other -> error({request, Other})
    end.

%%% ---------------------------------------------------------------- proof ---

%% What ran during `F': generated code entered and compiled, engine runs
%% started, native memories made.
proved(F) ->
    MFAs = [{wasm_mem_nif, vm_start, 8}, {wasm_mem_nif, new, 2}],
    {module, _} = code:ensure_loaded(wasm_mem_nif),
    [begin
         1 = erlang:trace_pattern(MFA, true, [call_count]),
         _ = erlang:trace_pattern(MFA, restart, [call_count])
     end || MFA <- MFAs],
    C0 = wasm_jit:counts(),
    R = F(),
    C1 = wasm_jit:counts(),
    [Engine, Native] = [begin
                            {call_count, N} = erlang:trace_info(MFA,
                                                                call_count),
                            _ = erlang:trace_pattern(MFA, false,
                                                     [call_count]),
                            N
                        end || MFA <- MFAs],
    D = fun(K) -> maps:get(K, C1) - maps:get(K, C0) end,
    {R, [{entered, D(entered)}, {compiled, D(compiled)}, {engine, Engine},
         {native_mems, Native}]}.

check(_G, Arm, Proof, N) ->
    P = maps:from_list(Proof),
    Want = case Arm of
               "W" -> [{entered, at_least, N}, {compiled, exactly, 0},
                       {engine, exactly, 0}, {native_mems, exactly, 0}];
               "N" -> [{engine, at_least, N}, {entered, exactly, 0},
                       {native_mems, at_least, N}];
               "NC" -> [{entered, at_least, N}, {compiled, exactly, 0},
                        {engine, exactly, 0}, {native_mems, at_least, N}]
           end,
    [{why, {K, How, V, maps:get(K, P)}}
     || {K, How, V} <- Want,
        not case How of
                at_least -> maps:get(K, P) >= V;
                exactly -> maps:get(K, P) =:= V
            end].

%%% ------------------------------------------------------------ restores ---

restores(Image, Bindings, Opts) ->
    One = fun() ->
                  {Tr, {ok, I}} = timer:tc(wasm, restore,
                                           [Image, Bindings, Opts]),
                  {Td, ok} = timer:tc(wasm, destroy, [I]),
                  {Tr, Td}
          end,
    [One() || _ <- lists:seq(1, 5)],
    Ts = [One() || _ <- lists:seq(1, 20)],
    Rs = lists:sort([R || {R, _} <- Ts]),
    Ds = lists:sort([D || {_, D} <- Ts]),
    true = erlang:garbage_collect(),
    P0 = wasm_engine:pages_in_use(),
    K0 = rss_kb(),
    Held = [begin {ok, I} = wasm:restore(Image, Bindings, Opts), I end
            || _ <- lists:seq(1, 8)],
    true = erlang:garbage_collect(),
    P1 = wasm_engine:pages_in_use(),
    K1 = rss_kb(),
    Kind = kind(hd(Held)),
    [ok = wasm:destroy(I) || I <- Held],
    [{restore_us, lists:nth(10, Rs)}, {restore_min_us, hd(Rs)},
     {destroy_us, lists:nth(10, Ds)}, {pages_per, (P1 - P0) div 8},
     {rss_kb_per, (K1 - K0) div 8}, {kind, Kind}].

kind(I) ->
    {ok, Mem} = wasm:extern(I, ~"memory"),
    wasm_memory:kind(Mem).

restore_opts(ImportSet) ->
    Base = case maps:get(snapshot_hooks, ImportSet, #{}) of
               E when map_size(E) =:= 0 -> #{};
               Hooks -> #{snapshot_hooks => Hooks}
           end,
    case maps:get(compatibility_key, ImportSet, undefined) of
        undefined -> Base;
        Key -> Base#{compatibility_key => Key}
    end.

%%% -------------------------------------------------------------- helpers ---

start(Images) ->
    _ = application:load(wasm),
    case Images of
        none -> ok;
        _ ->
            ok = filelib:ensure_path(Images),
            ok = application:set_env(wasm, snapshot_dir,
                                     filename:absname(Images))
    end,
    {ok, _} = application:ensure_all_started(wasm),
    logger:set_primary_config(level, error).

%% The module first, as a worker's artifact would load it, then its unit.
preload(_G, "none") -> ok;
preload(G, Unit) ->
    {ok, _} = wasm:load_file(path(G)),
    ok = wasm:preload(Unit).

%% The filed images. A read updates a file's time, for the storage's
%% least-recently-used order, so whether a start captured is counted instead:
%% an image is stored only after a capture.
files(Dir) ->
    lists:sort(filelib:wildcard(filename:join(Dir, "*"))).

stored(F) ->
    MFA = {wasm_snapshot_store, store, 3},
    {module, _} = code:ensure_loaded(wasm_snapshot_store),
    1 = erlang:trace_pattern(MFA, true, [call_count]),
    _ = erlang:trace_pattern(MFA, restart, [call_count]),
    R = F(),
    {call_count, N} = erlang:trace_info(MFA, call_count),
    _ = erlang:trace_pattern(MFA, false, [call_count]),
    {R, N}.

%% Untimed: until the ahead runner holds the next instance.
ahead("on", W) -> ahead_wait(W, 10_000);
ahead(_, _W) -> ok.

ahead_wait(W, 0) -> error({no_instance_waiting, W});
ahead_wait(W, N) ->
    Ready = case process_info(W, monitors) of
                {monitors, [{process, R}]} ->
                    case process_info(R, dictionary) of
                        {dictionary, D} ->
                            lists:keymember(wasm_worker_ahead, 1, D);
                        _ -> false
                    end;
                _ -> false
            end,
    case Ready of
        true -> ok;
        false -> timer:sleep(1), ahead_wait(W, N - 1)
    end.

samples() ->
    case os:getenv("NR_SMOKE") of false -> 50; _ -> 3 end.

load() ->
    [_, Five | _] = string:lexemes(os:cmd("sysctl -n vm.loadavg"), " {}\n"),
    list_to_float(Five).

rss_kb() ->
    list_to_integer(string:trim(os:cmd("ps -o rss= -p " ++ os:getpid()))).
