#!/usr/bin/env escript
-mode(compile).
main(Files) ->
    Cores = [{F, binary_to_term(element(2, file:read_file(F)))} || F <- Files],
    [begin
         erlang:garbage_collect(),
         {T, {ok, _}} = timer:tc(core_lint, module, [C]),
         io:format("~s ~.3f s~n", [F, T / 1.0e6])
     end || _ <- [1, 2, 3], {F, C} <- Cores],
    halt().
