-module(guestblocks).
-export([main/1]).
-include_lib("wasm/include/wasm_exec.hrl").

%% Replay compilation eligibility on captured modules without executing
%% instructions that expect real Linux machine state. Log the hash so a
%% second capture can be compared without publishing the blocks.
main(Dirs) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, M} = wasm:compile({wat, ~"(module (memory (export \"memory\") 1)
                                  (table (export \"table\") 2 funcref))"}),
    {ok, K} = wasm:instantiate(M, #{}, #{}),
    {ok, Mem} = wasm:extern(K, <<"memory">>),
    {ok, Tab} = wasm:extern(K, <<"table">>),
    Im = #{{<<"env">>, <<"memory">>} => Mem,
           {<<"env">>, <<"table">>} => Tab},
    [begin
         Files = filelib:wildcard(filename:join(D, "*.wasm")),
         true = Files =/= [],
         [report(P, Im) || P <- Files]
     end || D <- Dirs],
    ok = wasm:destroy(K),
    halt().

report(Path, Im) ->
    {ok, Bin} = file:read_file(Path),
    {ok, M} = wasm:compile(Bin),
    {ok, I} = wasm:instantiate(M, Im, #{}),
    try
        [begin
             IR = wasm_instance:compiler_ir(F, I),
             Verdict = case wasm_core:can_compile(F, IR) of
                           {ok, _} -> eligible;
                           {limit, L} -> {limit,L};
                           {unsupported, Op} when is_tuple(Op) ->
                               {unsupported,element(1, Op)};
                           {unsupported, Op} -> {unsupported,Op}
                       end,
             io:format("~ts ~s ~b ~w~n", [Path,
                 binary:encode_hex(crypto:hash(sha256,Bin)), F#fn.idx,Verdict])
         end || F <- tuple_to_list(I#inst.funcs), is_record(F, fn)]
    after wasm:destroy(I) end.
