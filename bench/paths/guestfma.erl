-module(guestfma).
-export([main/0]).

%% Run the four kwemu numerical probes through the public entry, including
%% an actually entered compiled unit at each quality.
main() ->
    {ok, _} = application:ensure_all_started(wasm),
    Fs = [{32,madd}, {32,nmadd}, {64,madd}, {64,nmadd}],
    {ok, M} = wasm:compile({wat, iolist_to_binary(["(module ",
                                      [wat(W,Op) || {W,Op} <- Fs], ")"])}),
    [begin
         Opts = case Q of
                    interp -> #{};
                    _ -> #{compile => true, compile_after => 0,
                           compile_sync => true, compile_quality => Q,
                           compile_whole => true}
                end,
         {ok, I} = wasm:instantiate(M, #{}, Opts),
         [probe(I, Q, W, Op) || {W, Op} <- Fs],
         ok = wasm:destroy(I)
     end || Q <- [interp, baseline, full]],
    halt().

name(W, Op) -> iolist_to_binary(io_lib:format("f~b_~s", [W, Op])).

wat(W, Op) ->
    T = "f" ++ integer_to_list(W),
    Vec = T ++ "x" ++ integer_to_list(128 div W),
    [ "(func (export \"", name(W, Op), "\") (param ", T, " ", T, " ", T,
      ") (result ", T, ") ", [["local.get ", N, " ", Vec, ".splat "]
                              || N <- ["0","1","2"]],
      Vec, ".relaxed_", atom_to_list(Op), " ", Vec, ".extract_lane 0)"].

probe(I, Quality, W, Op) ->
    E = case W of 32 -> 12; 64 -> 27 end,
    X = 1.0 + math:pow(2, -E),
    Y = 1.0 + math:pow(2, 1-E),
    Z = case Op of madd -> -Y; nmadd -> Y end,
    F = fun(A,B,C) ->
                {ok, [V]} = wasm:call(I, name(W,Op), [A,B,C]), V
        end,
    Before = map_get(entered, wasm_jit:counts()),
    R = F(X,X,Z),
    %% NaN and infinity are explicit values at the Erlang API boundary.
    {nan, _, _} = F(infinity, 0.0, 1.0),
    {nan, _, _} = F({nan,0,1}, 1.0, 0.0),
    Inf = F(infinity, 1.0, 0.0),
    Inf = case Op of madd -> infinity; nmadd -> neg_infinity end,
    Zero = F(-0.0, 1.0, -0.0),
    ZeroBits = case W of
                   32 -> wasm_num:f32_to_bits(Zero);
                   64 -> wasm_num:f64_to_bits(Zero)
               end,
    ZeroBits = case Op of madd -> 1 bsl (W-1); nmadd -> 0 end,
    Entries = map_get(entered, wasm_jit:counts()) - Before,
    Entries = case Quality of interp -> 0; _ -> 5 end,
    io:format("~p ~s result ~p compiled_entries ~p zero_bits ~.16b~n",
              [Quality,name(W, Op), R, Entries, ZeroBits]).
