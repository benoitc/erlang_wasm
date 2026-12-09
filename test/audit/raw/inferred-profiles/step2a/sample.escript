#!/usr/bin/env escript
%% Measurement only. Step 2a: where QuickJS's compiled time goes, by wasm
%% function, sampled. Run with ERL_LIBS pointing at the tree under test.
%%
%%   sample.escript QJS.wasm HOT RUNS OUT.term
-mode(compile).

main([Wasm, Hot, RunsS, Out]) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, H} = wasm:load_file(Wasm),
    {ok, HB} = file:read_file(Hot),
    Fs = [binary_to_integer(L) || L <- binary:split(HB, <<"\n">>,
                                                     [global, trim_all])],
    {T, {ok, Unit, Info}} =
        timer:tc(fun() -> wasm:precompile(H, #{functions => Fs,
                                               quality => baseline}) end),
    io:format("precompile ~.1f s ~p~n", [T / 1.0e6, Info]),
    UF = filename:join(filename:dirname(Out), "qjs-baseline.unit"),
    ok = file:write_file(UF, Unit),
    ok = wasm:preload(UF),
    [Mod] = units(Wasm),
    {ok, Idx} = wasm_code_slots:functions(Mod),
    {ok, #{beam := Beam}} = wasm_unit_file:decode(Unit),
    {Owner, Size} = graph(Mod, Beam),
    Opts = #{compile => true},
    _ = start(H, Opts, none),
    Runs = list_to_integer(RunsS),
    Per = [begin
               {Us, S} = start(H, Opts, sample),
               io:format("run ~b ~b us ~b samples~n", [I, Us, total(S)]),
               S
           end || I <- lists:seq(1, Runs)],
    Map = fun(Counts) -> by_fn(Counts, Owner, Idx) end,
    ok = file:write_file(Out, term_to_binary(
                                #{runs => [Map(S) || S <- Per],
                                  size => by_fn(Size, Owner, Idx),
                                  idx => Idx})),
    io:format("written~n"),
    case os:getenv("CALL_TIME") of
        "1" ->
            CT = call_time(H, Opts, Mod),
            ok = file:write_file(Out ++ ".ct", term_to_binary(Map(CT)));
        _ -> ok
    end,
    halt().

%% {F, A} => samples, summed per wasm function index; `other' for time
%% outside the unit, `miss' for the unit's shared memory paths.
by_fn(Counts, Owner, Idx) ->
    maps:fold(fun(K, N, Acc) ->
                      Key = case maps:get(K, Owner, undefined) of
                                undefined -> other_key(K);
                                P -> lists:nth(pos(P) + 1, Idx)
                            end,
                      maps:update_with(Key, fun(V) -> V + N end, N, Acc)
              end, #{}, Counts).

other_key({_, F, _}) -> other_key(F);
other_key(F) when is_atom(F) ->
    case lists:prefix("wasm_m_", atom_to_list(F)) of
        true -> miss;
        false -> other
    end;
other_key(_) -> other.

pos(F) ->
    "wasm_f_" ++ N = atom_to_list(F),
    list_to_integer(N).

%% The unit's local call graph: each continuation belongs to the wasm
%% function it is reached from through continuations only.
graph(Mod, Beam) ->
    {beam_file, Mod, _, _, _, Code} = beam_disasm:file(Beam),
    Calls = maps:from_list([{{F, A}, callees(Mod, Is)}
                            || {function, F, A, _, Is} <- Code]),
    Sizes = maps:from_list([{{F, A}, length(Is)}
                            || {function, F, A, _, Is} <- Code]),
    Roots = [K || {F, _} = K <- maps:keys(Calls), prefix("wasm_f_", F)],
    Owner = lists:foldl(fun({F, _} = K, Acc) -> walk([K], F, Calls, Acc) end,
                        #{}, Roots),
    {Owner, Sizes}.

walk([], _, _, Acc) -> Acc;
walk([K | T], P, Calls, Acc) when is_map_key(K, Acc) -> walk(T, P, Calls, Acc);
walk([K | T], P, Calls, Acc) ->
    Next = [C || {F, _} = C <- maps:get(K, Calls, []), prefix("wasm_k_", F)],
    walk(Next ++ T, P, Calls, Acc#{K => P}).

callees(Mod, Is) -> lists:usort(deep(Mod, Is, [])).

deep(Mod, {Mod, F, A}, Acc) when is_atom(F), is_integer(A) -> [{F, A} | Acc];
deep(Mod, T, Acc) when is_tuple(T) -> deep(Mod, tuple_to_list(T), Acc);
deep(Mod, [H | T], Acc) -> deep(Mod, T, deep(Mod, H, Acc));
deep(_, _, Acc) -> Acc.

prefix(P, A) -> lists:prefix(P, atom_to_list(A)).

total(S) -> lists:sum(maps:values(S)).

%% One _start in a fresh process; with `sample', a sampler reads its
%% current function every millisecond.
start(H, Opts, Mode) ->
    Self = self(),
    Run = fun() ->
                  {ok, I} = wasm:instantiate(H, imports(), Opts),
                  {ok, _} = wasm:call(I, ~"_start", []),
                  ok = wasm:destroy(I)
          end,
    {Pid, Ref} = spawn_monitor(fun() ->
                                       receive go -> ok end,
                                       T0 = erlang:monotonic_time(),
                                       Run(),
                                       T1 = erlang:monotonic_time(),
                                       exit({done, T1 - T0})
                               end),
    Sampler = case Mode of
                  sample -> spawn_link(fun() -> sampler(Pid, #{}, Self) end);
                  _ -> none
              end,
    Pid ! go,
    Us = receive
             {'DOWN', Ref, process, Pid, {done, D}} ->
                 erlang:convert_time_unit(D, native, microsecond);
             {'DOWN', Ref, process, Pid, Why} -> error(Why)
         end,
    S = case Sampler of
            none -> #{};
            _ -> Sampler ! stop,
                 receive {samples, X} -> X end
        end,
    {Us, S}.

sampler(Pid, Acc, Parent) ->
    receive
        stop -> Parent ! {samples, Acc}
    after 1 ->
        Acc1 = case process_info(Pid, current_function) of
                   {current_function, {_, _, _} = MFA} ->
                       maps:update_with(key(MFA), fun(N) -> N + 1 end, 1,
                                        Acc);
                   _ -> Acc
               end,
        sampler(Pid, Acc1, Parent)
    end.

key({M, F, A}) ->
    case atom_to_list(M) of
        "wasm_code_" ++ _ -> {F, A};
        _ -> {M, F, A}
    end.

call_time(H, Opts, Mod) ->
    erlang:trace_pattern({Mod, '_', '_'}, true, [local, call_time]),
    _ = erlang:trace(new_processes, true, [call]),
    _ = start(H, Opts, none),
    _ = erlang:trace(new_processes, false, [call]),
    R = maps:from_list(
          [{{F, A}, lists:sum([Us + S * 1000000
                               || {_, _, S, Us} <- L])}
           || {F, A} <- erlang:get_module_info(Mod, functions),
              {call_time, L} <- [erlang:trace_info({Mod, F, A}, call_time)],
              is_list(L)]),
    erlang:trace_pattern({Mod, '_', '_'}, false, [local, call_time]),
    R.

units(Wasm) ->
    {ok, Bin} = file:read_file(Wasm),
    Hash = crypto:hash(sha256, Bin),
    [M || {M, {Id, _Abi}, _Owners} <- wasm_code_slots:resident(),
          hash_of(Id) =:= Hash].

hash_of({sha256, H}) -> H;
hash_of({{sha256, H}, _}) -> H;
hash_of(_) -> undefined.

imports() ->
    Dir = "/tmp/wasm-realbench",
    ok = filelib:ensure_path(Dir),
    ok = file:write_file(filename:join(Dir, "bench.js"),
                         <<"var a=0; for (var i=0;i<30000;i++) "
                           "{ a=(a+i*3)^(a>>>7); } print(a);">>),
    wasi_preview1:imports(
      #{args => [~"qjs", ~"/s/bench.js"], env => #{},
        dirs => [{~"/s", Dir, read}],
        clocks => [monotonic, realtime], random => strong,
        stdout => fun(_) -> ok end, stderr => fun(_) -> ok end}).
