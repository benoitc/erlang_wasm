#!/usr/bin/env escript
%% Measurement only. Count ARM64 instructions in a BeamAsm +JDdump file.
%%
%% usage: jdcount.escript MODULE.asm OUT.term
%% Per function: ARM64 instructions in all, and per BEAM instruction kind
%% the number of times it appears and the ARM64 instructions under it.
%% Stubs the JIT flushes inside a function count to that function.
-mode(compile).

main([In, Out]) ->
    {ok, B} = file:read_file(In),
    Lines = binary:split(B, <<"\n">>, [global]),
    Funs = scan(Lines, none, none, #{}),
    ok = file:write_file(Out, term_to_binary(Funs)),
    io:format("~b functions, ~b instructions~n",
              [map_size(Funs),
               lists:sum([T || #{total := T} <- maps:values(Funs)])]),
    halt().

scan([], _F, _Op, Acc) -> Acc;
scan([L | Ls], F, Op, Acc) ->
    case L of
        <<"# ", Rest/binary>> ->
            case function_header(Rest) of
                {ok, FA} -> scan(Ls, FA, none, Acc);
                no -> scan(Ls, F, Rest, Acc)
            end;
        <<"    ", I/binary>> when F =/= none ->
            case I of
                <<".", _/binary>> -> scan(Ls, F, Op, Acc);
                _ -> scan(Ls, F, Op, add(F, Op, Acc))
            end;
        _ -> scan(Ls, F, Op, Acc)
    end.

%% `# wasm_code_13:invoke/6' names a function; `# is_int_ge_fSc' does not.
function_header(Rest) ->
    case binary:split(Rest, <<":">>) of
        [_Mod, FA] ->
            case binary:split(FA, <<"/">>) of
                [Fn, A] ->
                    try {ok, {Fn, binary_to_integer(A)}}
                    catch error:badarg -> no
                    end;
                _ -> no
            end;
        _ -> no
    end.

add(F, Op, Acc) ->
    M0 = maps:get(F, Acc, #{total => 0, ops => #{}}),
    #{total := T, ops := Ops} = M0,
    Acc#{F => M0#{total => T + 1,
                  ops => maps:update_with(Op, fun(N) -> N + 1 end, 1, Ops)}}.
