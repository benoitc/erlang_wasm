-module(irwords).
%% The lowered code of each module given, in heap words, summed over its
%% functions as `erts_debug:flat_size/1` counts them:
%%     erl -noshell -pa . -pa _build/default/lib/*/ebin -run irwords main F...
-export([main/1]).
-include_lib("wasm/include/wasm.hrl").
-include_lib("wasm/include/wasm_exec.hrl").
main(Files) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, P} = wasm:compile({wat, ~"(module (memory (export \"memory\") 1) (table (export \"table\") 1 funcref))"}),
    {ok, PI} = wasm:instantiate(P, #{}, #{}),
    {ok, Mem} = wasm:extern(PI, ~"memory"), {ok, Tab} = wasm:extern(PI, ~"table"),
    Imports = #{{~"env", ~"memory"} => Mem, {~"env", ~"table"} => Tab},
    [begin
         {ok, B} = file:read_file(F), {ok, M} = wasm:compile(B),
         {ok, I} = wasm:instantiate(M, Imports, #{}),
         Ws = lists:sum([erts_debug:flat_size(Fn#fn.body) || Fn <- tuple_to_list(I#inst.funcs), is_record(Fn, fn)]),
         io:format("~s ~b ~b~n", [F, byte_size(B), Ws]),
         wasm:destroy(I)
     end || F <- Files],
    halt().
