-module(kcoverage).
%% G1.1: what share of the kernel the tier takes, by function and by unfused
%% IR words, and the first refusing instruction of the rest. The kernel is
%% instantiated as uk_vm does it (uk_host:imports/2 and a 128 MiB memory), with
%% fuse => false, and every function asked through wasm_core:can_compile/2.
%%
%%   erl -noshell -pa EW/_build/default/lib/wasm/ebin \
%%       -pa UKB/_build/default/lib/unkernel_beam/ebin -pa DIR \
%%       -run kcoverage main UKB/priv/unkernel.wasm
-export([main/1]).
-include_lib("wasm/include/wasm.hrl").
-include_lib("wasm/include/wasm_exec.hrl").

main([Path]) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, Bin} = file:read_file(Path),
    {ok, Mod} = wasm:compile(Bin),
    {ok, Mem} = wasm_memory:new(128 * 16, 128 * 16),
    Imports = uk_host:imports(Mod, #{args => [<<"vmlinux">>, <<>>],
                                     t0 => erlang:monotonic_time(nanosecond)}),
    {ok, I} = wasm:instantiate(Mod, Imports#{{<<"env">>, <<"memory">>} => Mem},
                               #{fuse => false}),
    Fns = [F || F <- tuple_to_list(I#inst.funcs), is_record(F, fn)],
    Rows = [begin
                IR = wasm_instance:compiler_ir(F, I),
                {wasm_core:can_compile(F, IR), erts_debug:flat_size(IR)}
            end || F <- Fns],
    Total = length(Rows),
    Words = lists:sum([W || {_, W} <- Rows]),
    Ok = [W || {{ok, _}, W} <- Rows],
    Refused = [{key(V), W} || {V, W} <- Rows, element(1, V) =/= ok],
    Tally = lists:reverse(lists:keysort(2, maps:to_list(
              lists:foldl(fun({K, W}, A) ->
                              maps:update_with(K, fun({N, S}) -> {N + 1, S + W} end,
                                               {1, W}, A)
                          end, #{}, Refused)))),
    io:format("RESULT functions=~b compilable=~b words=~b compilable_words=~b "
              "pct_functions=~.2f pct_words=~.2f wasm=~s~n",
              [Total, length(Ok), Words, lists:sum(Ok),
               100 * length(Ok) / Total, 100 * lists:sum(Ok) / Words,
               code:which(wasm_core)]),
    [io:format("  refused ~p functions=~b words=~b~n", [K, N, S])
     || {K, {N, S}} <- lists:sublist(Tally, 12)],
    halt().

key({unsupported, {Op, _}}) -> Op;
key({unsupported, {Op, _, _}}) -> Op;
key({unsupported, Op}) when is_atom(Op) -> Op;
key({unsupported, T}) when is_tuple(T) -> element(1, T);
key({limit, R}) -> {limit, R};
key(Other) -> Other.
