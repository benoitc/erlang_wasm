-module(dig).
-export([run/1]).
-include_lib("kernel/include/file.hrl").
run(Lib) ->
    T = fun(F) -> lists:sort([element(1, timer:tc(F)) || _ <- lists:seq(1, 9)]) end,
    io:format("server ~p~nraw    ~p~nwalk   ~p~n",
              [T(fun() -> d(Lib, []) end), T(fun() -> d(Lib, [raw]) end),
               T(fun() -> w(Lib, []) end)]).
d(Lib, O) -> crypto:hash(sha256, term_to_binary(lists:sort(e(Lib, [], O)))).
e(Lib, Rel, O) ->
    {ok, Ns} = file:list_dir(filename:join([Lib | Rel])),
    lists:append([x(Lib, Rel ++ [N], O) || N <- Ns]).
x(Lib, Rel, O) ->
    P = filename:join([Lib | Rel]),
    case file:read_link_info(P, O) of
        {ok, #file_info{type = directory}} -> e(Lib, Rel, O);
        {ok, #file_info{type = regular, size = S}} ->
            {ok, B} = file:read_file(P, O), [{Rel, S, crypto:hash(sha256, B)}];
        _ -> []
    end.
w(Lib, Rel) ->
    {ok, Ns} = file:list_dir(filename:join([Lib | Rel])),
    lists:append([case file:read_link_info(filename:join([Lib | Rel ++ [N]]), [raw]) of
                      {ok, #file_info{type = directory}} -> w(Lib, Rel ++ [N]);
                      _ -> [N] end || N <- Ns]).
