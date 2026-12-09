#!/usr/bin/env escript
main(_) ->
    E = rd("eligible.term"),
    Sizes = maps:get(sizes, E),
    All = maps:get(all, E), Elig = sets:from_list(maps:get(eligible, E)),
    Total = lists:sum(maps:values(Sizes)),
    Line = fun(Name, L) ->
                   B = lists:sum([maps:get(I, Sizes) || I <- L]),
                   NE = length([I || I <- L, sets:is_element(I, Elig)]),
                   io:format("  ~-34s ~6b fns (~b eligible)  ~9b bytes  "
                             "~5.1f% of the module's code~n",
                             [Name, length(L), NE, B, 100 * B / Total])
           end,
    io:format("py_reactor.wasm: ~b defined functions, ~b eligible, "
              "~b bytes of code~n", [length(All), sets:size(Elig), Total]),
    [begin
         R = rd(atom_to_list(Mode) ++ ".term"),
         io:format("~p mode~n", [Mode]),
         [Line(K, maps:get(K, R))
          || K <- [init, simple, real, since_mark, since_load]],
         New = maps:get(since_load, R) -- maps:get(init, R),
         Line(not_in_init, New),
         Line(since_mark_not_in_init, maps:get(since_mark, R) -- maps:get(init, R))
     end || Mode <- [handle, entry]].
rd(F) -> {ok, B} = file:read_file(F), binary_to_term(B).
