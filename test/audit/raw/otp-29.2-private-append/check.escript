#!/usr/bin/env escript
%% Which functions of the two measured modules append in place
%% (`private_append'), from the beams on disk under ERL_LIBS: the proof
%% that a build stands for the OTP its arm names (gates.md).
-mode(compile).

main(_) ->
    [begin
         {module, M} = code:ensure_loaded(M),
         {beam_file, M, _, _, _, Code} = beam_disasm:file(code:which(M)),
         Fs = [atom_to_list(F) ++ "/" ++ integer_to_list(A)
               || {function, F, A, _, Is} <- Code,
                  has_private_append(Is)],
         io:format("~s: ~ts~n", [M, lists:join(" ", lists:usort(Fs))])
     end || M <- [wasm_memory, wasm_snapshot_file]],
    halt().

has_private_append(Is) ->
    lists:any(fun(I) -> string:find(io_lib:format("~0p", [I]),
                                    "private_append") =/= nomatch
              end, Is).
