#!/usr/bin/env escript
%% Measurement only. Boot the kernel on a memory of KIND, run one offline apk
%% lookup plain, then one under call_count: every function of the kernel's
%% units (local), wasm_mem_nif (local), wasm_exec and bsa_mark (global, so only
%% calls from generated code count). Never a timed run.
%%
%% usage: dyn_kernel.escript KIND INDEX OUTFILE   (from the unkernel_beam tree)
-mode(compile).

main([Kind, Index, Out]) ->
    Ebins = filelib:wildcard("_build/default/lib/*/ebin") ++
            filelib:wildcard("_build/default/checkouts/*/ebin"),
    ok = code:add_pathsa(Ebins),
    case os:getenv("BSA_EXTRA") of
        false -> ok;
        X -> true = code:add_patha(X)
    end,
    {ok, Bytes} = file:read_file(Index),
    mark_init(),
    {ok, Vm} = unkernel_beam:boot(#{distro => alpine, memory_mib => 512,
                                    jit => false,
                                    memory => list_to_atom(Kind)}),
    try
        run(Vm, "true", [], #{}),
        Units = kernel_units(uk_kernel:path(linux)),
        io:format("units=~w abi=~b~n", [Units, wasm_jit:abi()]),
        Units =/= [] orelse halt(1),
        run(Vm, "sh", ["-c", "mkdir -p /tmp/repo/aarch64 && "
                             "echo /tmp/repo > /tmp/repos && "
                             "cat > /tmp/repo/aarch64/APKINDEX.tar.gz"],
            #{input => Bytes}),
        io:format("lookup plain ~.3f s~n", [lookup(Vm)]),
        Local = [{wasm_mem_nif, '_', '_'} | [{U, '_', '_'} || U <- Units]],
        Global = [{wasm_exec, '_', '_'}, {bsa_mark, '_', '_'}],
        [erlang:trace_pattern(P, true, [local, call_count]) || P <- Local],
        [erlang:trace_pattern(P, true, [local, call_count]) || P <- Global],
        mark_reset(),
        io:format("lookup counted ~.3f s~n", [lookup(Vm)]),
        Marks = mark_dump(),
        Mods = [wasm_mem_nif, wasm_exec, bsa_mark | Units],
        Counts = [{M, F, A, N}
                  || M <- Mods, code:is_loaded(M) =/= false,
                     {F, A} <- erlang:get_module_info(M, functions),
                     {call_count, N} <- [erlang:trace_info({M, F, A},
                                                           call_count)],
                     is_integer(N), N > 0],
        ok = file:write_file(Out, io_lib:format("~p.~n", [#{units => Units,
                                                            marks => Marks,
                                                            counts => Counts}]))
    after
        unkernel_beam:stop(Vm)
    end,
    halt().

kernel_units(Kernel) ->
    {ok, Bin} = file:read_file(Kernel),
    Hash = crypto:hash(sha256, Bin),
    [M || {M, {Id, _Abi}, _Owners} <- wasm_code_slots:resident(),
          hash_of(Id) =:= Hash].

hash_of({sha256, H}) -> H;
hash_of({{sha256, H}, _}) -> H;
hash_of(_) -> undefined.

run(Vm, Cmd, Args, Opts) ->
    case unkernel_beam:exec(Vm, Cmd, Args,
                            Opts#{user => 0, timeout => timer:minutes(30)}) of
        {ok, #{exit_code := 0, stdout := Output}} -> Output;
        Error -> error({Cmd, Args, Error})
    end.

lookup(Vm) ->
    T = erlang:monotonic_time(microsecond),
    <<"python3-", _/binary>> =
        run(Vm, "apk", ["--repositories-file", "/tmp/repos", "--no-network",
                        "search", "-x", "python3"], #{}),
    (erlang:monotonic_time(microsecond) - T) / 1000000.

mark_init() ->
    case code:ensure_loaded(bsa_mark) of
        {module, _} -> bsa_mark:init();
        _ -> ok
    end.

mark_reset() ->
    case code:is_loaded(bsa_mark) of
        false -> ok;
        _ -> bsa_mark:reset()
    end.

mark_dump() ->
    case code:is_loaded(bsa_mark) of
        false -> [];
        _ -> bsa_mark:dump()
    end.
