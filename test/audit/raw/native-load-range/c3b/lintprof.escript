#!/usr/bin/env escript
-mode(compile).
main([F]) ->
    C = binary_to_term(element(2, file:read_file(F))),
    tprof:profile(core_lint, module, [C],
                  #{type => call_time,
                    report => {total, {measurement, descending}}}),
    halt().
