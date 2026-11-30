-module(coverage).
-moduledoc """
What share of a real module the compiled tier takes, and what refuses the rest.

Use this before and after every change that adds an instruction to
`wasm_core:supported/1`. It answers the only question that decides whether such
a change paid for itself: how many more functions compile, and what the top
refusal is now.

    erlc -o bench/paths -pa _build/default/lib/wasm/ebin bench/paths/coverage.erl
    ERL_LIBS=_build/default/lib erl -noshell -pa bench/paths \\
        -run coverage main test/fixtures/lang/qjs.wasm

It walks the lowered IR of every function and asks `wasm_core:can_compile/2`,
so it reports exactly what the tier would decide at run time rather than a
model of it. Refusals are tallied by the *first* refusing instruction in each
function, which is what makes the histogram an ordering rather than a census:
removing the top entry uncovers whatever stood behind it, so predicting the
next coverage number by summing rows overshoots. It has, by 7 points.

Then it lists the largest functions, with their index, IR words, declared
locals and verdict, because one large function the tier refuses can matter
more than the whole histogram: a C guest whose instruction loop was inlined
into the function that calls `setjmp` compiled everything but the one
function it spent its time in.

Any module instantiates: WASI is supplied, and every other function import is
a stub that traps, since nothing here calls the guest. A module that imports a
memory, a table or a global is refused, with the error.

A diagnostic, never a timed run.
""".
-include_lib("wasm/include/wasm.hrl").
-include_lib("wasm/include/wasm_exec.hrl").
-export([main/1]).

main([Path]) -> report(Path, 12);
main([Path, N]) -> report(Path, list_to_integer(N)).

report(Path, Top) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, Bin} = file:read_file(Path),
    {ok, M} = wasm:compile(Bin),
    %% Unfused, because that is what the tier compiles: the superinstructions
    %% save the interpreter a dispatch and generated code has none to save.
    case wasm:instantiate(M, imports(M), #{fuse => false}) of
        {ok, I} -> report(Path, Top, I);
        {error, Why} ->
            io:format("~ts~ncannot instantiate: ~tp~n", [Path, Why]),
            init:stop()
    end.

report(Path, Top, I) ->
    Fns = [F || F <- tuple_to_list(I#inst.funcs), is_record(F, fn)],
    %% The size is taken as each verdict is, so that no more than one
    %% function's IR is alive at a time: CPython's whole module is gigabytes.
    Rows = [begin
                IR = wasm_instance:compiler_ir(F, I),
                {erts_debug:flat_size(IR), F, wasm_core:can_compile(F, IR)}
            end || F <- Fns],
    Verdicts = [V || {_, _, V} <- Rows],
    ok = wasm:destroy(I),

    Total = length(Verdicts),
    Ok = length([x || {ok, _} <- Verdicts]),
    io:format("~ts~n", [Path]),
    io:format("~-34s ~8w~n", ["functions", Total]),
    io:format("~-34s ~8w  ~5.1f%~n",
              ["compilable", Ok, pct(Ok, Total)]),

    Limits = [R || {limit, R} <- Verdicts],
    [io:format("~-34s ~8w~n", ["over a generator bound", length(Limits)])
     || Limits =/= []],
    [io:format("    ~-30s ~8w~n", [R, C]) || {R, C} <- tally(Limits)],

    Refusals = [key(Instr) || {unsupported, Instr} <- Verdicts],
    io:format("~n~-34s ~8s~n", ["first refusing instruction", "count"]),
    [io:format("~-34s ~8w~n", [K, C])
     || {K, C} <- lists:sublist(tally(Refusals), Top)],
    Rest = length(Refusals) - lists:sum(
                                [C || {_, C} <- lists:sublist(tally(Refusals), Top)]),
    [io:format("~-34s ~8w~n", ["(everything else)", Rest]) || Rest > 0],

    %% The index is the one `wasm-tools print' shows, imports counted first.
    io:format("~n~-10s ~12s ~8s  ~s~n",
              ["largest", "IR words", "locals", "verdict"]),
    Largest = lists:sublist(lists:reverse(lists:keysort(1, Rows)), Top),
    [io:format("~-10w ~12w ~8w  ~ts~n",
               [F#fn.idx, Words, length(F#fn.locals), verdict(V)])
     || {Words, F, V} <- Largest],
    init:stop().

%% WASI as the tool always supplied it, and a trapping stub for every other
%% function the module imports.
imports(#module{imports = Imports}) ->
    Wasi = wasi_preview1:imports(#{}),
    Stub = fun(_Ctx, _Args) -> {trap, not_supplied_by_coverage} end,
    maps:merge(maps:from_list([{{Mod, Name}, Stub}
                               || #import{module = Mod, name = Name,
                                          desc = {func, _}} <- Imports]),
               Wasi).

verdict({ok, _}) -> "compiles";
verdict({unsupported, Instr}) -> io_lib:format("~p", [key(Instr)]);
verdict({limit, R}) -> io_lib:format("over a bound: ~p", [R]).

pct(_, 0) -> 0.0;
pct(N, D) -> (N * 100) / D.

tally(L) ->
    Counts = lists:foldl(fun(K, A) -> maps:update_with(K, fun(C) -> C + 1 end, 1, A) end,
                         #{}, L),
    lists:sort(fun({_, A}, {_, B}) -> A >= B end, maps:to_list(Counts)).

%% One refusing instruction, named the way the specification names it, so that
%% two encodings of one operation do not appear as two rows. The immediates are
%% dropped: `memory.copy' between memories 0 and 0 and between 0 and 1 are the
%% same missing feature.
key(I) when is_atom(I) -> I;
key({Op, {_Align, _Off, _Mem}}) when is_atom(Op) -> Op;
key(I) when is_tuple(I), is_atom(element(1, I)) -> element(1, I);
key(I) -> I.
