#!/usr/bin/env escript
%% The file kernels for the NIF safety gates, one launch:
%%
%%   escript fsk.escript DIR
%%
%% DIR holds `f.txt', `a/b/c/g.txt' and `big/' with 20,000 empty files
%% (`setup.sh' makes it). Each line is a kernel and the minimum of its rounds
%% in this launch: an open and a close through a preopen, in microseconds
%% each (seven rounds of 2,000), and a listing of `big/', names or names and
%% types, in microseconds (five rounds).
-mode(compile).

main([Dir]) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, Root} = wasi_fs:preopen(Dir),
    _ = [begin
             F = fun() ->
                         {ok, H} = wasi_fs:open(Root, P, [read]),
                         ok = wasi_fs:close(H)
                 end,
             io:format("open:~s ~.2f~n", [P, best(7, 2000, F)])
         end || P <- [~"f.txt", ~"a/b/c/g.txt", ~"a/b/c/../c/g.txt"]],
    {ok, Big} = wasi_fs:open_dir_at(Root, ~"big"),
    {ok, Names} = wasi_fs:list(Big),
    20000 = length(Names),
    io:format("list ~b~n",
              [round(best(5, 1, fun() -> {ok, _} = wasi_fs:list(Big) end))]),
    io:format("list_types ~b~n",
              [round(best(5, 1, fun() -> {ok, _} = wasi_fs:list_types(Big)
                                end))]),
    ok.

best(R, N, F) ->
    _ = F(),
    lists:min([begin
                   {T, _} = timer:tc(fun() ->
                                             [F() || _ <- lists:seq(1, N)]
                                     end),
                   T / N
               end || _ <- lists:seq(1, R)]).
