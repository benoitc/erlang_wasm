-module(stagetable).
%% Summarises `blockcompile' output, one term per line:
%%
%%     erlc stagetable.erl && erl -noshell -run stagetable main stages.txt
%%
%% For the traced baseline compiles of the captured blocks: the share of each
%% stage in the total, summed over every block; the total per workload; and
%% the blocks by size, with their Core nodes and compile time.
-export([main/1]).

main([File]) ->
    {ok, Bin} = file:read_file(File),
    Terms = [T || L <- binary:split(Bin, <<"\n">>, [global]),
                  {ok, T} <- [parse(L)]],
    Traced = [T || #{mode := "traced", quality := "baseline"} = T <- Terms],
    Blocks = [T || #{file := F} = T <- Traced, F =/= "fixture"],
    io:format("blocks ~b~n", [length(Blocks)]),
    Total = lists:sum([U || #{total_us := U} <- Blocks]),
    Stages = lists:foldl(fun(#{stages_us := S}, Acc) ->
                                 maps:fold(fun(K, V, A) ->
                                                   maps:update_with(K, fun(X) -> X + V end, V, A)
                                           end, Acc, S)
                         end, #{}, Blocks),
    io:format("~nstage, summed over the blocks (us, share of the total ~b us)~n",
              [Total]),
    [io:format("  ~-34s ~10b  ~5.1f%~n", [K, V, 100 * V / Total])
     || {K, V} <- lists:reverse(lists:keysort(2, maps:to_list(Stages)))],
    io:format("~nper workload: blocks, wasm bytes, compile us summed, median, max~n"),
    [begin
         Ws = [T || #{file := F} = T <- Blocks, string:find(F, "base-" ++ W) =/= nomatch],
         Us = lists:sort([U || #{total_us := U} <- Ws]),
         io:format("  ~-5s ~4b ~9b ~10b ~8b ~8b~n",
                   [W, length(Ws), lists:sum([B || #{wasm_bytes := B} <- Ws]),
                    lists:sum(Us), median(Us), lists:last(Us)])
     end || W <- ["sha", "sort", "loop"]],
    io:format("~nby wasm size: bucket, blocks, median Core nodes, median us, us per KB~n"),
    [begin
         In = [T || #{wasm_bytes := B} = T <- Blocks, B >= Lo, B < Hi],
         case In of
             [] -> ok;
             _ ->
                 Us = lists:sort([U || #{total_us := U} <- In]),
                 Ns = lists:sort([N || #{core_nodes := N} <- In]),
                 Kb = lists:sum([B || #{wasm_bytes := B} <- In]) / 1024,
                 io:format("  ~6b-~-6b ~4b ~8b ~9b ~8b~n",
                           [Lo, Hi, length(In), median(Ns), median(Us),
                            round(lists:sum(Us) / Kb)])
         end
     end || {Lo, Hi} <- [{0, 1024}, {1024, 2048}, {2048, 4096}, {4096, 8192},
                         {8192, 16384}, {16384, 65536}]],
    Fixture = [T || #{file := "fixture"} = T <- Terms],
    io:format("~nfixture: ~p~n", [[{M, Q, U} || #{mode := M, quality := Q, total_us := U} <- Fixture]]),
    Untraced = [{F, U} || #{mode := "untraced", file := F, total_us := U} <- Terms],
    TracedBy = maps:from_list([{F, U} || #{mode := "traced", quality := "baseline", file := F, total_us := U} <- Terms]),
    Ratios = [U / maps:get(F, TracedBy) || {F, U} <- Untraced, maps:is_key(F, TracedBy)],
    io:format("untraced over traced, ~b modules: median ~.3f~n",
              [length(Ratios), median(lists:sort(Ratios))]),
    Full = [{F, U} || #{quality := "full", file := F, total_us := U} <- Terms],
    io:format("full quality: ~p~n", [Full]),
    erlang:halt(0).

parse(<<"#{", _/binary>> = L) ->
    {ok, Toks, _} = erl_scan:string(binary_to_list(L)),
    case erl_parse:parse_term(Toks) of
        {ok, T} -> {ok, T};
        _ -> error
    end;
parse(_) ->
    error.

median([]) -> 0;
median(L) -> lists:nth((length(L) + 1) div 2, L).
