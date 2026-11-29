-module(qdump).
%% G1.2: the Core text wasm_jit:dump/1 prints for QuickJS's whole compilable
%% unit, written to OUT, so two builds can be compared byte for byte.
%%
%%   erl -noshell -pa EW/_build/default/lib/*/ebin -pa DIR -run qdump main QJS OUT
-export([main/1]).

main([Path, Out]) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, Bin} = file:read_file(Path),
    {ok, M} = wasm:compile(Bin),
    {ok, I} = wasm:instantiate(M, wasi_preview1:imports(#{}), #{}),
    Text = iolist_to_binary(wasm_jit:dump(I)),
    ok = file:write_file(Out, Text),
    io:format("RESULT bytes=~b sha256=~s~n",
              [byte_size(Text), binary:encode_hex(crypto:hash(sha256, Text), lowercase)]),
    halt().
