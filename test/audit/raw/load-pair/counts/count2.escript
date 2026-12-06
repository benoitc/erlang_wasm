#!/usr/bin/env escript
%% Measurement only. Counts what the kernel's compiled unit does during one
%% offline apk lookup on a native memory: calls of each memory function and
%% entries of each continuation (whole lookup), then the order of both in
%% short windows of a second lookup. usage: count.escript INDEX OUTDIR
-mode(compile).

-define(GAP_MS, 480).
-define(WIN_MS, 15).

main([Index, Out]) ->
    Ebins = filelib:wildcard("_build/default/lib/*/ebin") ++
            filelib:wildcard("_build/default/checkouts/*/ebin"),
    ok = code:add_pathsa(Ebins),
    ok = filelib:ensure_path(Out),
    {ok, Bytes} = file:read_file(Index),
    {ok, Vm} = unkernel_beam:boot(#{distro => alpine, memory_mib => 512, jit => false,
                                    memory => native}),
    try
        run(Vm, "true", [], #{}),
        Units = kernel_units(uk_kernel:path(linux)),
        io:format("units=~w abi=~b wasm_jit=~s~n", [Units, wasm_jit:abi(), code:which(wasm_jit)]),
        Units =/= [] orelse halt(1),
        run(Vm, "sh", ["-c", "mkdir -p /tmp/repo/aarch64 && echo /tmp/repo > /tmp/repos && "
                             "cat > /tmp/repo/aarch64/APKINDEX.tar.gz"], #{input => Bytes}),
        io:format("lookup plain ~.3f s~n", [lookup(Vm)]),
        %% Whole lookup: how many times each function was entered.
        Pats = [{wasm_mem_nif, '_', '_'} | [{U, '_', '_'} || U <- Units]],
        [erlang:trace_pattern(P, true, [local, call_count]) || P <- Pats],
        io:format("lookup counted ~.3f s~n", [lookup(Vm)]),
        Counts = [{M, F, A, N}
                  || M <- [wasm_mem_nif | Units],
                     {F, A} <- erlang:get_module_info(M, functions),
                     {call_count, N} <- [erlang:trace_info({M, F, A}, call_count)],
                     is_integer(N), N > 0],
        [erlang:trace_pattern(P, false, [local, call_count]) || P <- Pats],
        ok = file:write_file(filename:join(Out, "counts.term"), io_lib:format("~p.~n", [Counts])),
        %% Windows: the order of memory calls and continuation entries.
        [erlang:trace_pattern({wasm_mem_nif, F, 2}, [{['_', '$1'], [], [{message, '$1'}]}], [local])
         || F <- [ld8, ld16, ld32, ld64, ld8s, ld16s, ld32s, ld64s]],
        [erlang:trace_pattern({wasm_mem_nif, F, 3}, [{['_', '$1', '_'], [], [{message, '$1'}]}], [local])
         || F <- [st8, st16, st32, st64]],
        [erlang:trace_pattern({wasm_mem_nif, F, A}, true, [local])
         || {F, A} <- [{aload, 3}, {astore, 4}, {cmpxchg, 5}, {rmw, 5}, {fill, 4}, {copy, 5},
                       {read, 3}, {write, 3}, {size, 1}]],
        [erlang:trace_pattern({U, '_', '_'}, true, [local]) || U <- Units],
        Self = self(),
        T = spawn_link(fun() -> tracer(#{}, #{}, 0) end),
        D = spawn_link(fun() -> driver(T, 0) end),
        Secs = lookup(Vm),
        D ! {stop, Self},
        Windows = receive {D, W} -> W end,
        T ! {stop, Self},
        Seq = receive {T, C, Events} -> io:format("lookup windows ~.3f s windows=~b events=~b~n",
                                                  [Secs, Windows, Events]), C end,
        ok = file:write_file(filename:join(Out, "seq.term"), io_lib:format("~p.~n", [Seq]))
    after
        unkernel_beam:stop(Vm)
    end.

kernel_units(Kernel) ->
    {ok, Bin} = file:read_file(Kernel),
    Hash = crypto:hash(sha256, Bin),
    [M || {M, {Id, _Abi}, _Owners} <- wasm_code_slots:resident(), hash_of(Id) =:= Hash].

hash_of({sha256, H}) -> H;
hash_of({{sha256, H}, _}) -> H;
hash_of(_) -> undefined.

run(Vm, Cmd, Args, Opts) ->
    case unkernel_beam:exec(Vm, Cmd, Args, Opts#{user => 0, timeout => timer:minutes(30)}) of
        {ok, #{exit_code := 0, stdout := Output}} -> Output;
        Error -> error({Cmd, Args, Error})
    end.

lookup(Vm) ->
    T = erlang:monotonic_time(microsecond),
    <<"python3-", _/binary>> = run(Vm, "apk", ["--repositories-file", "/tmp/repos", "--no-network",
                                               "search", "-x", "python3"], #{}),
    (erlang:monotonic_time(microsecond) - T) / 1000000.

%% Tracing on for a short window, off for a long gap, until told to stop.
driver(T, N) ->
    receive
        {stop, Parent} -> Parent ! {self(), N}
    after ?GAP_MS ->
        erlang:trace(processes, true, [call, arity, {tracer, T}]),
        timer:sleep(?WIN_MS),
        erlang:trace(processes, false, [call, arity]),
        Ref = erlang:trace_delivered(all),
        receive {trace_delivered, all, Ref} -> ok end,
        T ! window_end,
        driver(T, N + 1)
    end.

%% Per process within a window: the event before this one, and for each view of
%% the stream the last access not yet paired. Views differ in which
%% continuation entries they look through: none, the joins of pure ifs, all.
tracer(C, Ps, Events) ->
    receive
        {trace, Pid, call, {wasm_mem_nif, F, _}, Addr} ->
            tracer_ev(C, Ps, Events, Pid, {acc, F, Addr});
        {trace, Pid, call, {wasm_mem_nif, F, _}} ->
            tracer_ev(C, Ps, Events, Pid, {nif, F});
        {trace, Pid, call, {_M, F, A}} ->
            tracer_ev(C, Ps, Events, Pid, {enter, kind(F), A});
        window_end ->
            tracer(C, #{}, Events);
        {stop, Parent} ->
            Parent ! {self(), C, Events}
    end.

tracer_ev(C, Ps, Events, Pid, Ev) ->
    St0 = maps:get(Pid, Ps, {start, [none || _ <- views()]}),
    {C1, St1} = event(Ev, St0, C),
    tracer(C1, Ps#{Pid => St1}, Events + 1).

kind(F) ->
    case get(F) of
        undefined ->
            K = case atom_to_list(F) of
                    "wasm_f_" ++ _ -> f;
                    "wasm_" ++ R -> list_to_atom(hd(string:split(R, "_")));
                    _ -> other
                end,
            put(F, K), K;
        K -> K
    end.

bump(K, C) -> maps:update_with(K, fun(V) -> V + 1 end, 1, C).
bump(K, N, C) -> maps:update_with(K, fun(V) -> V + N end, N, C).

tok({acc, F, _}) -> F;
tok({nif, F}) -> {nif, F};
tok({enter, K, _}) -> {enter, K}.

views() -> [v0, ve, v1, ve1, va].

event(Ev, {Prev, Vs}, C0) ->
    C1 = bump({uni, tok(Ev)}, C0),
    C2 = case Ev of {enter, K, A} -> bump({args, K}, A, C1); _ -> C1 end,
    C2b = bump({bi, ptok(Prev), tok(Ev)}, C2),
    %% A load and the next event a store of the same width to the same address,
    %% whatever the pairing made of the load.
    C3 = case {Prev, Ev} of
             {{acc, F0, A0}, {acc, F1, A0}} ->
                 case is_load(F0) andalso not is_load(F1) andalso width(F0) =:= width(F1) of
                     true -> bump({rmw_adjacent, F0, F1}, C2b);
                     false -> C2b
                 end;
             _ -> C2b
         end,
    {Vs1, C4} = lists:mapfoldl(fun({V, S}, C) -> {C1x, S1} = view(V, Ev, S, C), {S1, C1x} end,
                               C3, lists:zip(views(), Vs)),
    {C4, {Ev, Vs1}}.

ptok(start) -> start;
ptok(Ev) -> tok(Ev).

%% Which continuation entries a view looks through: none, those of constructs
%% that could answer values, those with one call site, either, all.
through(v0, _) -> false;
through(va, _) -> true;
through(V, K) ->
    case get({through, V, K}) of
        undefined ->
            Name = atom_to_list(K),
            E = case Name of [_, $e | _] -> true; _ -> false end,
            One = lists:suffix("1", Name),
            T = case V of ve -> E; v1 -> One; ve1 -> E orelse One end,
            put({through, V, K}, T), T;
        T -> T
    end.

%% A view's state: `none', or {F, Addr, Between}: the last access not yet in a
%% pair, and how many continuation entries were looked through since.
view(_, {nif, _}, _, C) -> {C, none};
view(_, {enter, f, _}, _, C) -> {C, none};
view(V, {enter, K, _}, S, C) ->
    case through(V, K) of
        true -> {C, through(S)};
        false -> {C, none}
    end;
view(_, {acc, F, Addr}, none, C) -> {C, {F, Addr, 0}};
view(V, {acc, F, Addr}, {F0, A0, B}, C) ->
    W = width(F), W0 = width(F0),
    L = is_load(F), L0 = is_load(F0),
    Thru = case B of 0 -> direct; _ -> through end,
    if
        F =:= F0 ->
            Near = case abs(Addr - A0) of W -> contiguous; 0 -> same; _ -> apart end,
            {bump({pair, V, F, Near, Thru}, C), none};
        L, L0 ->
            {bump({pair, V, {loads, F0, F}, any, Thru}, C), none};
        (not L), (not L0) ->
            Near = case Addr - A0 of W0 -> contiguous; _ -> apart end,
            {bump({pair, V, {stores, F0, F}, Near, Thru}, C), none};
        L0, (not L), Addr =:= A0, W =:= W0 ->
            {bump({rmw, V, F0, F, Thru}, C), none};
        true ->
            {bump({nopair, V, kind_of(L0), kind_of(L)}, C), {F, Addr, 0}}
    end.

through(none) -> none;
through({F, A, B}) -> {F, A, B + 1}.

kind_of(true) -> load;
kind_of(false) -> store.

is_load(F) -> lists:member(F, [ld8, ld16, ld32, ld64, ld8s, ld16s, ld32s, ld64s]).

width(F) ->
    case F of
        ld8 -> 1; ld8s -> 1; st8 -> 1;
        ld16 -> 2; ld16s -> 2; st16 -> 2;
        ld32 -> 4; ld32s -> 4; st32 -> 4;
        _ -> 8
    end.
