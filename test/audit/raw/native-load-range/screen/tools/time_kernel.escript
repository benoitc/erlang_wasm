#!/usr/bin/env escript
%% Measurement only. One timed run: boot the kernel on a memory of KIND with
%% whatever unit priv/ holds, then three offline apk lookups. The run's number
%% is the mean of the later two (as raw/load-pair/uk.py reads it).
%%
%% usage: time_kernel.escript KIND INDEX   (from the unkernel_beam tree)
-mode(compile).

main([Kind, Index]) ->
    ok = code:add_pathsa(filelib:wildcard("_build/default/lib/*/ebin") ++
                         filelib:wildcard("_build/default/checkouts/*/ebin")),
    {ok, Bytes} = file:read_file(Index),
    io:format("load start ~s~n", [load()]),
    {ok, Vm} = unkernel_beam:boot(#{distro => alpine, memory_mib => 512,
                                    jit => false,
                                    memory => list_to_atom(Kind)}),
    try
        run(Vm, "true", [], #{}),
        run(Vm, "sh", ["-c", "mkdir -p /tmp/repo/aarch64 && "
                             "echo /tmp/repo > /tmp/repos && "
                             "cat > /tmp/repo/aarch64/APKINDEX.tar.gz"],
            #{input => Bytes}),
        [io:format("lookup ~b ~.3f s~n", [N, lookup(Vm)]) || N <- [1, 2, 3]],
        io:format("counts ~p~n", [wasm_jit:counts()])
    after
        unkernel_beam:stop(Vm)
    end,
    io:format("load end ~s~n", [load()]),
    halt().

load() -> string:trim(os:cmd("sysctl -n vm.loadavg")).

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
