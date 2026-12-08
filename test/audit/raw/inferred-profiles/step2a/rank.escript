#!/usr/bin/env escript
main([F]) ->
    {ok, B} = file:read_file(F),
    #{runs := Runs, size := Size, idx := Idx} = binary_to_term(B),
    N = length(Runs),
    {A, Bh} = lists:split(N div 2, Runs),
    All = sum(Runs), First = sum(A), Second = sum(Bh),
    Tot = lists:sum(maps:values(All)),
    io:format("runs ~b, samples ~b, outside the unit ~b (~.1f%), memory "
              "paths ~b~n", [N, Tot, maps:get(other, All, 0),
                            100 * maps:get(other, All, 0) / Tot,
                            maps:get(miss, All, 0)]),
    [report(Name, S, Size, Idx) || {Name, S} <- [{all, All}, {first, First},
                                                 {second, Second}]],
    halt().

sum(L) -> lists:foldl(fun(M, Acc) -> maps:fold(fun(K, V, A) ->
              maps:update_with(K, fun(X) -> X + V end, V, A) end, Acc, M)
          end, #{}, L).

report(Name, S, Size, Idx) ->
    Rows = [{I, maps:get(I, S, 0), maps:get(I, Size, 1)} || I <- Idx],
    D = lists:sort(fun({_, A, SA}, {_, B, SB}) -> A * SB >= B * SA end, Rows),
    T = lists:sort(fun({_, A, _}, {_, B, _}) -> A >= B end, Rows),
    Zero = length([x || {_, 0, _} <- Rows]),
    io:format("~p: ~b of ~b functions never sampled~n", [Name, Zero, length(Rows)]),
    [begin
         {Rd, {_, Sm, Sz}} = rank(I, D), {Rt, _} = rank(I, T),
         io:format("  fn ~b: samples ~b, instructions ~b, rank by "
                   "samples/size ~b, by samples ~b~n", [I, Sm, Sz, Rd, Rt])
     end || I <- [46, 47, 48, 158]].

rank(I, L) -> hd([{R, X} || {R, {J, _, _} = X} <- lists:enumerate(L), J =:= I]).
