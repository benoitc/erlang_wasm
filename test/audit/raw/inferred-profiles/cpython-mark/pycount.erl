-module(pycount).
-moduledoc "Scratch, counts only: what py_reactor.wasm runs, by phase.".
-export([main/1]).
-include_lib("wasm/include/wasm.hrl").
-include_lib("wasm/include/wasm_exec.hrl").

-define(PATH, "test/fixtures/lang/py_reactor.wasm").
-define(LIB, "test/fixtures/lang/py_reactor_lib").

-define(SIMPLE, ~"def main(c):\n    return {'answer': c['value'] + 1}\n").
-define(REAL, ~"import json\n\ndef main(c):\n    out = {}\n    for it in c['items']:\n        out.setdefault(it['k'], []).append(it['v'] * 2)\n    s = json.dumps(out, sort_keys=True)\n    return {'n': len(c['items']), 'keys': sorted(out), 'len': len(s),\n            'top': max(it['v'] for it in c['items'])}\n").
-define(ENTRY, ~"import worker, json\n\ndef run(c):\n    if 'items' not in c:\n        return {'answer': c['value'] + 1}\n    out = {}\n    for it in c['items']:\n        out.setdefault(it['k'], []).append(it['v'] * 2)\n    s = json.dumps(out, sort_keys=True)\n    return {'n': len(c['items']), 'keys': sorted(out), 'len': len(s),\n            'top': max(it['v'] for it in c['items'])}\n\nworker.set_entry(run)\n").

main([Mode, Out]) ->
    {ok, _} = application:ensure_all_started(wasm),
    logger:set_primary_config(level, error),
    R = run(list_to_atom(Mode)),
    ok = file:write_file(Out, term_to_binary(R)),
    io:format("~s: ~p~n", [Mode, summary(R)]),
    halt().

summary(R) -> maps:map(fun(_, L) when is_list(L) -> length(L);
                          (_, V) -> V end, R).

items() ->
    [#{~"k" => integer_to_binary(I rem 7), ~"v" => I} || I <- lists:seq(1, 200)].

run(eligible) ->
    {ok, Bin} = file:read_file(?PATH),
    {ok, M} = wasm:compile(Bin),
    {ok, I} = wasm:instantiate(M, imports(M), #{fuse => false}),
    Fns = [F || F <- tuple_to_list(I#inst.funcs), is_record(F, fn)],
    NImp = length([x || #import{desc = {func, _}} <- M#module.imports]),
    Sizes = maps:from_list(
              [{NImp + K, body_bytes(F)}
               || {K, F} <- lists:enumerate(0, M#module.funcs)]),
    Rows = [begin
                IR = wasm_instance:compiler_ir(F, I),
                Ok = case wasm_core:can_compile(F, IR) of
                         {ok, _} -> true; _ -> false end,
                {F#fn.idx, Ok}
            end || F <- Fns],
    #{all => [Idx || {Idx, _} <- Rows],
      eligible => [Idx || {Idx, true} <- Rows],
      sizes => Sizes, imports => NImp};
run(handle) ->
    {ok, H} = wasm:load_file(?PATH),
    {ok, W} = start(#{}),
    {ok, Init} = wasm_jit:executed_functions(H),
    {ok, M1} = wasm_jit:mark(H),
    [ok = req(W, #{source => ?SIMPLE, context => #{~"value" => 41}})
     || _ <- [1, 2, 3]],
    {ok, Simple} = wasm_jit:executed_functions(H, #{since => M1}),
    {ok, M2} = wasm_jit:mark(H),
    [ok = req(W, #{source => ?REAL, context => #{~"items" => items()}})
     || _ <- [1, 2, 3]],
    {ok, Real} = wasm_jit:executed_functions(H, #{since => M2}),
    {ok, Both} = wasm_jit:executed_functions(H, #{since => M1}),
    {ok, Load} = wasm_jit:executed_functions(H),
    #{init => Init, simple => Simple, real => Real, since_mark => Both,
      since_load => Load};
run(entry) ->
    {ok, H} = wasm:load_file(?PATH),
    {ok, W} = start(#{entry => ?ENTRY}),
    {ok, Init} = wasm_jit:executed_functions(H),
    {ok, M1} = wasm_jit:mark(H),
    [ok = req(W, #{context => #{~"value" => 41}}) || _ <- [1, 2, 3]],
    {ok, Simple} = wasm_jit:executed_functions(H, #{since => M1}),
    {ok, M2} = wasm_jit:mark(H),
    [ok = req(W, #{context => #{~"items" => items()}}) || _ <- [1, 2, 3]],
    {ok, Real} = wasm_jit:executed_functions(H, #{since => M2}),
    {ok, Both} = wasm_jit:executed_functions(H, #{since => M1}),
    {ok, Load} = wasm_jit:executed_functions(H),
    #{init => Init, simple => Simple, real => Real, since_mark => Both,
      since_load => Load}.

start(Extra) ->
    wasm_script_worker:start_link(
      wasm_python,
      maps:merge(#{path => ?PATH, lib => ?LIB, root => scratch, capture_timeout => 600000,
                   limits => wasm_python:limits()}, Extra)).

req(W, Req) ->
    case wasm_script_worker:run(W, Req) of
        {ok, #{result := _}} -> ok;
        Other -> error({request, Other})
    end.

body_bytes(#func{body = {code, B}}) -> byte_size(B);
body_bytes(#func{body = B}) -> erts_debug:flat_size(B) * 8.

imports(#module{imports = Imports}) ->
    Wasi = wasi_preview1:imports(#{}),
    Stub = fun(_Ctx, _Args) -> {trap, not_supplied} end,
    maps:merge(maps:from_list([{{Mod, Name}, Stub}
                               || #import{module = Mod, name = Name,
                                          desc = {func, _}} <- Imports]),
               Wasi).
