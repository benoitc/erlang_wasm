#!/usr/bin/env escript
-mode(compile).
main([In]) ->
    {ok, B} = file:read_file(In),
    {ok, _, {_, _, _, _, Fs, _}} =
        compile:forms(binary_to_term(B), [from_core, binary, 'S',
                                          return_errors]),
    Is = lists:append([I || {function, _, _, _, I} <- Fs]),
    Count = fun(P) -> length([x || I <- Is, P(I)]) end,
    Narrow = fun({tr, _, {t_integer, {Lo, Hi}}}) ->
                     Lo >= -(1 bsl 31) andalso Hi =< 16#FFFFFFFF;
                (_) -> false
             end,
    Typed = fun(I) -> lists:any(Narrow, args(I)) end,
    Arith = fun({gc_bif, _, _, _, _, _}) -> true; ({bif, _, _, _, _}) -> true;
               ({test, _, _, _}) -> true; (_) -> false end,
    io:format("instructions ~b, arith/tests ~b, with a narrow-typed operand ~b,"
              " is_integer tests ~b~n",
              [length(Is), Count(Arith), Count(fun(I) -> Arith(I) andalso
                                                       Typed(I) end),
               Count(fun({test, is_integer, _, _}) -> true; (_) -> false end)]),
    halt().
args({gc_bif, _, _, _, A, _}) -> A;
args({bif, _, _, A, _}) -> A;
args({test, _, _, A}) -> A;
args(_) -> [].
