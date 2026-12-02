-module(cbprof).
%% Where a first call's time goes, on one build, for one module made with
%% `wasm:compile/1' (as `modulesize main lower'): every function whose body is
%% lazy lowered in a fresh process at the default heap, the instance read as a
%% `persistent_term' literal.
%%
%%   erl -noshell -pa ... -run cbprof main MODULE.wasm
%%
%% Prints, summed over the functions:
%%   lower      body_of/2: time, reductions, minor collections, the heap the
%%              process ends with;
%%   decode     on a build that keeps bytes, every instruction read through
%%              `wasm_decode_code:next/1' and dropped, the same way;
%%   floor      body_of/2 with a 1M-word heap floor: no collection;
%%   msacc      the schedulers' emulator and gc time over one `lower' pass;
%%   eprof      the functions that take the time over every fifth function.
-export([main/1]).

-include_lib("wasm/include/wasm.hrl").
-include_lib("wasm/include/wasm_exec.hrl").

main([Path]) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, Bin} = file:read_file(Path),
    {ok, M} = wasm:compile(Bin),
    {ok, I} = wasm:instantiate(M, imports(M), #{}),
    persistent_term:put(cbprof, I),
    Idxs = [Idx || {Idx, #fn{body = {lazy, _}}}
                       <- lists:enumerate(0, tuple_to_list(I#inst.funcs))],
    Form = case element(hd(Idxs) + 1, I#inst.funcs) of
               #fn{body = {lazy, {code, _}}} -> code;
               #fn{body = {lazy, {validated, _}}} -> validated
           end,
    _ = pass(Idxs, lower, 233),                       % warm the code
    out(lower, Form, pass(Idxs, lower, 233)),
    Form =:= code andalso out(decode, Form, pass(Idxs, decode, 233)),
    out(floor, Form, pass(Idxs, lower, 1000000)),
    msacc:start(),
    _ = pass(Idxs, lower, 233),
    Stats = msacc:stats(),
    msacc:stop(),
    Sum = fun(K) ->
                  lists:sum([maps:get(K, C, 0)
                             || #{type := scheduler, counters := C} <- Stats])
          end,
    io:format("msacc ~p emulator_us ~b gc_us ~b other_us ~b~n",
              [Form, us(Sum(emulator)), us(Sum(gc) + Sum(gc_full)),
               us(Sum(other))]),
    Log = "cbprof-eprof-" ++ atom_to_list(Form) ++ ".txt",
    {ok, _} = eprof:start(),
    ok = eprof:log(Log),
    Every5 = [X || {K, X} <- lists:enumerate(Idxs), K rem 5 =:= 0],
    {ok, _} = eprof:profile([], fun() -> pass(Every5, lower, 233) end),
    ok = eprof:analyze(total, [{sort, time}]),
    stopped = eprof:stop(),
    io:format("eprof ~p in ~s~n", [Form, Log]),
    erlang:halt(0).

us(N) -> erlang:convert_time_unit(N, perf_counter, microsecond).

out(What, Form, {N, Us, Reds, Gcs, Heap}) ->
    io:format("~p ~p functions ~b us ~b reductions ~b minor_gcs ~b "
              "heap_words ~b~n", [What, Form, N, Us, Reds, Gcs, Heap]).

pass(Idxs, Mode, Floor) ->
    lists:foldl(fun(Idx, {N, U, R, G, H}) ->
                        {U1, R1, G1, H1} = once(Idx, Mode, Floor),
                        {N + 1, U + U1, R + R1, G + G1, H + H1}
                end, {0, 0, 0, 0, 0}, Idxs).

once(Idx, Mode, Floor) ->
    Self = self(),
    {P, Ref} = spawn_opt(
                 fun() ->
                         I = persistent_term:get(cbprof),
                         F = element(Idx + 1, I#inst.funcs),
                         {minor_gcs, G0} = minor(),
                         {reductions, R0} = process_info(self(), reductions),
                         T0 = erlang:monotonic_time(),
                         _ = work(Mode, F, I),
                         T1 = erlang:monotonic_time(),
                         {reductions, R1} = process_info(self(), reductions),
                         {minor_gcs, G1} = minor(),
                         {total_heap_size, H} =
                             process_info(self(), total_heap_size),
                         Self ! {self(),
                                 {erlang:convert_time_unit(T1 - T0, native,
                                                           microsecond),
                                  R1 - R0, G1 - G0, H}}
                 end, [monitor, {min_heap_size, Floor}]),
    receive {P, V} -> erlang:demonitor(Ref, [flush]), V end.

minor() ->
    {garbage_collection, L} = process_info(self(), garbage_collection),
    lists:keyfind(minor_gcs, 1, L).

work(lower, F, I) ->
    wasm_instance:body_of(F, I);
work(decode, #fn{body = {lazy, {code, B}}}, _I) ->
    read(B, 0).

%% Every instruction read through `wasm_decode_code:next/1' and dropped: the
%% reading alone, through the decoder rather than the lowering's own clauses.
read(<<>>, N) -> N;
read(B, N) ->
    {_, R} = wasm_decode_code:next(B),
    read(R, N + 1).

imports(#module{imports = Is}) ->
    Wasi = wasi_preview1:imports(#{}),
    lists:foldl(fun(#import{module = Mod, name = Name, desc = Desc}, Acc) ->
                        Key = {Mod, Name},
                        case maps:find(Key, Wasi) of
                            {ok, F} -> Acc#{Key => F};
                            error -> Acc#{Key => provide(Desc)}
                        end
                end, #{}, Is).

provide({func, _}) ->
    fun(_, _) -> {ok, []} end;
provide({mem, #memtype{limits = #limits{min = Min, max = Max}}}) ->
    extern(io_lib:format("(memory (export \"x\") ~b~s)", [Min, max(Max)]));
provide({table, #tabletype{limits = #limits{min = Min, max = Max}}}) ->
    extern(io_lib:format("(table (export \"x\") ~b~s funcref)",
                         [Min, max(Max)])).

max(undefined) -> "";
max(N) -> io_lib:format(" ~b", [N]).

extern(Decl) ->
    {ok, P} = wasm:compile({wat, iolist_to_binary(["(module ", Decl, ")"])}),
    {ok, PI} = wasm:instantiate(P, #{}, #{}),
    {ok, X} = wasm:extern(PI, ~"x"),
    X.
