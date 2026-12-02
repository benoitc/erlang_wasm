-module(modulesize).
-moduledoc """
What a module costs to hold, to cache, to instantiate and to call first.

Use this to price a change to how a module keeps its function bodies. One
launch measures one module in one mode, in a fresh emulator:

    rebar3 compile
    ERL_LIBS=_build/default/lib erlc -o bench/paths bench/paths/modulesize.erl
    ERL_LIBS=_build/default/lib erl -noshell -pa bench/paths \\
        -run modulesize main sizes test/fixtures/lang/qjs_reactor.wasm
    ERL_LIBS=_build/default/lib erl -noshell -pa bench/paths \\
        -run modulesize main load test/fixtures/lang/qjs_reactor.wasm
    ERL_LIBS=_build/default/lib erl -noshell -pa bench/paths \\
        -run modulesize main lower test/fixtures/lang/qjs_reactor.wasm

`sizes` prints the code section's bytes and what the bodies take decoded
(`wasm_decode:module/1`), validated (`wasm_validate:module/1`), and the whole
module as `wasm:compile/1` answers it. A size is `erts_debug:size_shared/1`
in bytes plus the bytes of the off-heap binaries the term refers to, each
counted once (see `bytes/1`).

`load` prints what `wasm:load/1` takes and adds: its time, the growth of
`persistent_term:info/0`'s `memory` across it, and the off-heap binaries the
cached module refers to, which `persistent_term` does not count.
Then, from the handle, the time to instantiate, the size of the instance's
functions, and the time and `persistent_term` growth of putting the instance
there, which is what unkernel_beam does with a kernel instance.

`lower` prints the time to lower a body on a function's first call, in a
process that has lowered nothing: `wasm_instance:body_of/2` for 21 functions
picked at every twentieth of the module's functions ordered by the size of
their bodies in the binary, each five times in a fresh process, the median
kept. Each row is the function's index, its body's bytes and the time. The
instance is made from `wasm:compile/1`, not from the cache, so no body is
taken from another process's published set. Each process reads the instance
as a `persistent_term` literal, so it starts at the default heap whatever
the instance holds: one that held the instance in its closure would start
with a heap the size of the instance.

`first` prints the time every function's first call takes when the module
comes from the cache and the instance is a `persistent_term` literal, as a
kernel's tasks see it: each function lowered in a fresh process whose heap
starts at the given number of words, the times summed. A floor of 233 is the
default heap; a large one prices the lowering without its collections.

    ERL_LIBS=_build/default/lib erl -noshell -pa bench/paths \\
        -run modulesize main first test/fixtures/lang/qjs_reactor.wasm 233

A module's imports are met by `wasi_preview1:imports/1` for WASI, a memory or
table of the declared size for those, and a function that answers nothing for
any other function import, which is enough to instantiate a module whose start
function does not call it.
""".
-export([main/1]).

-include_lib("wasm/include/wasm.hrl").
-include_lib("wasm/include/wasm_exec.hrl").

main(["sizes", Path]) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, Bin} = file:read_file(Path),
    {ok, D} = wasm_decode:module(Bin),
    Decoded = bytes([F#func.body || F <- D#module.funcs]),
    {ok, V} = wasm_validate:module(D),
    Validated = bytes([F#func.body || F <- V#module.funcs]),
    {ok, M} = wasm:compile(Bin),
    report(#{module => Path, file_bytes => byte_size(Bin),
             code_bytes => code_bytes(Bin), funcs => length(D#module.funcs),
             decoded_bodies => Decoded, validated_bodies => Validated,
             compiled_module => bytes(M)});
main(["load", Path]) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, Bin} = file:read_file(Path),
    collect(),
    Pt0 = pt_memory(),
    {LoadUs, {ok, H}} = timer:tc(fun() -> wasm:load(Bin) end),
    collect(),
    Pt1 = pt_memory(),
    {ok, M} = wasm_module_cache:get(H),
    Imports = imports(M),
    {InstUs, {ok, I}} = timer:tc(fun() -> wasm:instantiate(H, Imports, #{}) end),
    InstFuncs = bytes(I#inst.funcs),
    {PutUs, ok} = timer:tc(fun() -> persistent_term:put(modulesize_inst, I) end),
    Pt2 = pt_memory(),
    report(#{module => Path, load_us => LoadUs, cached_pt_bytes => Pt1 - Pt0,
             cached_offheap_bytes => offheap(M, 0), instantiate_us => InstUs,
             instance_funcs => InstFuncs, put_instance_us => PutUs,
             put_instance_pt_bytes => Pt2 - Pt1,
             cache => wasm_module_cache:stats()});
main(["first", Path, Floor]) ->
    first(Path, list_to_integer(Floor));
main(["lower", Path]) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, Bin} = file:read_file(Path),
    {ok, M} = wasm:compile(Bin),
    {ok, I} = wasm:instantiate(M, imports(M), #{}),
    Fns = [F || F <- tuple_to_list(I#inst.funcs), is_record(F, fn)],
    %% Picked by each body's size in the binary, which is the same whatever
    %% form a build holds it in, so two builds lower the same functions.
    NImports = tuple_size(I#inst.funcs) - length(M#module.funcs),
    BySize = lists:sort([{Size, NImports + K}
                         || {K, Size} <- lists:enumerate(0, body_sizes(Bin))]),
    N = length(BySize),
    Picks = lists:usort([min(N, max(1, round(N * Q / 20))) || Q <- lists:seq(0, 20)]),
    persistent_term:put(modulesize_lower, I),
    Rows = [begin
                {Size, Idx} = lists:nth(P, BySize),
                Us = median([lower_once(Idx) || _ <- lists:seq(1, 5)]),
                {Idx, Size, Us}
            end || P <- Picks],
    report(#{module => Path, functions => N, lowered => Rows,
             total_us => lists:sum([Us || {_, _, Us} <- Rows]),
             lazy => lists:all(fun lazy/1, Fns)}).

lazy(#fn{body = {lazy, _}}) -> true;
lazy(#fn{}) -> false.

%% Every function's first call through the cache, as a real caller makes it:
%% the instance a `persistent_term' literal, each function lowered in a fresh
%% process with `min_heap_size' at `Floor' words, the processes' times summed.
first(Path, Floor) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, Bin} = file:read_file(Path),
    {ok, H} = wasm:load(Bin),
    {ok, M} = wasm_module_cache:get(H),
    {ok, I} = wasm:instantiate(H, imports(M), #{}),
    persistent_term:put(modulesize_first, I),
    Lit = persistent_term:get(modulesize_first),
    Fns = [F || F <- tuple_to_list(Lit#inst.funcs), is_record(F, fn)],
    Self = self(),
    Us = [begin
              {P, R} = spawn_opt(
                         fun() ->
                                 L = persistent_term:get(modulesize_first),
                                 T0 = erlang:monotonic_time(),
                                 _ = wasm_instance:body_of(F, L),
                                 T1 = erlang:monotonic_time(),
                                 Self ! {self(), erlang:convert_time_unit(
                                                   T1 - T0, native, microsecond)}
                         end, [monitor, {min_heap_size, Floor}]),
              receive {P, T} -> erlang:demonitor(R, [flush]), T end
          end || F <- Fns],
    report(#{module => Path, functions => length(Fns), floor => Floor,
             total_us => lists:sum(Us)}).

%% One first call's lowering, in a process that has never lowered anything
%% and holds only the function's index: the instance is a literal.
lower_once(Idx) ->
    Self = self(),
    Pid = spawn(fun() ->
                        I = persistent_term:get(modulesize_lower),
                        F = element(Idx + 1, I#inst.funcs),
                        Self ! {self(), lower_timed(F, I)}
                end),
    receive {Pid, Us} -> Us end.

lower_timed(#fn{body = {lazy, _}} = F, I) ->
    T0 = erlang:monotonic_time(),
    _ = wasm_instance:body_of(F, I),
    T1 = erlang:monotonic_time(),
    erlang:convert_time_unit(T1 - T0, native, microsecond);
lower_timed(#fn{}, _I) ->
    %% Lowered when the instance was made: a module this small has no first
    %% call to price.
    0.

median(L) -> lists:nth((length(L) + 1) div 2, lists:sort(L)).

report(R) ->
    io:format("~p.~n", [R#{load_avg => load_avg()}]),
    erlang:halt(0).

load_avg() ->
    string:trim(os:cmd("uptime")).

collect() ->
    _ = [erlang:garbage_collect(P) || P <- processes()],
    ok.

pt_memory() ->
    maps:get(memory, persistent_term:info()).

%% `size_shared/1' in bytes, plus the bytes of the off-heap binaries the term
%% refers to. A binary of 64 bytes or fewer lives on the heap and is already in
%% `size_shared/1'; a larger one is a few words there and its bytes elsewhere.
%% A sub-binary is a few words too, whatever its size, and its bytes are its
%% parent's: each parent is counted once, by its own size, which is how a
%% module whose bodies are slices of one copy of its code section is counted.
bytes(T) ->
    erts_debug:size_shared(T) * erlang:system_info(wordsize) + offheap(T, 0).

offheap(T, _) ->
    {Whole, Parents} = binaries(T, {0, #{}}),
    Whole + lists:sum(maps:keys(Parents)).

%% Parents are told apart by their size, which is enough here: a module has
%% one copy of its code section, and every other large binary it holds is
%% whole.
binaries(B, {W, P}) when is_binary(B) ->
    case binary:referenced_byte_size(B) of
        N when N > byte_size(B) -> {W, P#{N => true}};
        N when N > 64 -> {W + N, P};
        _ -> {W, P}
    end;
binaries([H | T], Acc) -> binaries(T, binaries(H, Acc));
binaries(T, Acc) when is_tuple(T) -> binaries_tuple(T, tuple_size(T), Acc);
binaries(M, Acc) when is_map(M) -> binaries(maps:to_list(M), Acc);
binaries(_, Acc) -> Acc.

binaries_tuple(_T, 0, Acc) -> Acc;
binaries_tuple(T, N, Acc) -> binaries_tuple(T, N - 1, binaries(element(N, T), Acc)).

%% Each function body's size in bytes, in the order the code section holds
%% them.
body_sizes(<<"\0asm", 1:32/little, Rest/binary>>) -> body_sizes(Rest);
body_sizes(<<10:8, Rest0/binary>>) ->
    {Size, Rest1} = wasm_leb128:u32(Rest0),
    <<Code:Size/binary, _/binary>> = Rest1,
    {Count, Entries} = wasm_leb128:u32(Code),
    entries(Count, Entries);
body_sizes(<<_Id:8, Rest0/binary>>) ->
    {Size, Rest1} = wasm_leb128:u32(Rest0),
    <<_:Size/binary, Rest2/binary>> = Rest1,
    body_sizes(Rest2).

entries(0, _) -> [];
entries(N, Bin) ->
    {Size, Rest} = wasm_leb128:u32(Bin),
    <<_:Size/binary, Rest1/binary>> = Rest,
    [Size | entries(N - 1, Rest1)].

%% The code section's own size, read from its header.
code_bytes(<<"\0asm", 1:32/little, Rest/binary>>) -> sections(Rest).

sections(<<>>) -> 0;
sections(<<Id:8, Rest0/binary>>) ->
    {Size, Rest1} = wasm_leb128:u32(Rest0),
    <<_:Size/binary, Rest2/binary>> = Rest1,
    case Id of
        10 -> Size;
        _ -> sections(Rest2)
    end.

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
    extern(io_lib:format("(table (export \"x\") ~b~s funcref)", [Min, max(Max)])).

max(undefined) -> "";
max(N) -> io_lib:format(" ~b", [N]).

extern(Decl) ->
    {ok, P} = wasm:compile({wat, iolist_to_binary(["(module ", Decl, ")"])}),
    {ok, PI} = wasm:instantiate(P, #{}, #{}),
    {ok, X} = wasm:extern(PI, ~"x"),
    X.
