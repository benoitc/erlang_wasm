-module(ty).
-export([go/1]).
strip({tr, R, _}) -> R;
strip(T) when is_tuple(T) -> list_to_tuple([strip(E) || E <- tuple_to_list(T)]);
strip(L) when is_list(L) -> [strip(E) || E <- L];
strip(X) -> X.
go([Arm]) ->
    {ok, Fs} = epp:parse_file("t1.erl", []),
    {ok, t1, {M, E, A, R, Fns, N}} = compile:forms(Fs, [to_asm, binary]),
    Fns1 = case Arm of "typed" -> Fns; "untyped" -> strip(Fns) end,
    {ok, t1, Bin} = compile:forms({M, E, A, R, Fns1, N}, [from_asm, binary]),
    {module, t1} = code:load_binary(t1, "t1.beam", Bin),
    T = lists:min([element(1, timer:tc(t1, loop, [0, 4000000, 0]))
                   || _ <- lists:seq(1, 5)]),
    io:format("~s ~.2f ns/iter (~p)~n", [Arm, T * 1000 / 4000000,
                                         t1:loop(0, 4000000, 0)]),
    halt().
