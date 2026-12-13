#!/usr/bin/env escript
%% Measurement only. One timed run: preload a unit, start a wasm_python
%% worker with the tier on, warm it, and time 50 requests.
%%   timed.escript UNIT MODE SHAPE      MODE handle | entry
%%                                      SHAPE real | heldout
-mode(compile).
-define(PATH, "fixtures/py_reactor.wasm").
-define(LIB, "fixtures/py_reactor_lib").
-define(REAL, ~"import json\n\ndef main(c):\n    out = {}\n    for it in c['items']:\n        out.setdefault(it['k'], []).append(it['v'] * 2)\n    s = json.dumps(out, sort_keys=True)\n    return {'n': len(c['items']), 'keys': sorted(out), 'len': len(s),\n            'top': max(it['v'] for it in c['items'])}\n").
-define(HELDOUT, ~"import re\n\ndef main(c):\n    words = re.findall(r'[a-z]+', c['text'])\n    counts = {}\n    for w in words:\n        counts[w] = counts.get(w, 0) + 1\n    top = sorted(counts.items(), key=lambda kv: (-kv[1], kv[0]))[:5]\n    return {'top': ['%s=%d' % kv for kv in top], 'total': len(words)}\n").
-define(ENTRY, ~"import worker, json\n\ndef run(c):\n    if 'items' not in c:\n        return {'answer': c['value'] + 1}\n    out = {}\n    for it in c['items']:\n        out.setdefault(it['k'], []).append(it['v'] * 2)\n    s = json.dumps(out, sort_keys=True)\n    return {'n': len(c['items']), 'keys': sorted(out), 'len': len(s),\n            'top': max(it['v'] for it in c['items'])}\n\nworker.set_entry(run)\n").

main([Unit, Mode, Shape]) ->
    {ok, _} = application:ensure_all_started(wasm),
    logger:set_primary_config(level, error),
    {ok, H} = wasm:load_file(?PATH),
    ok = wasm:preload(Unit),
    Limits = (wasm_python:limits())#{compile => true, fuel => infinity,
                                      max_heap_words => 32 * 1024 * 1024},
    Extra = case Mode of "entry" -> #{entry => ?ENTRY}; _ -> #{} end,
    {StartUs, {ok, W}} =
        timer:tc(wasm_script_worker, start_link,
                 [wasm_python,
                  maps:merge(#{path => ?PATH, lib => ?LIB, root => scratch,
                               capture_timeout => 600000,
                               capture_min_heap_words => 2000000,
                               limits => Limits}, Extra)]),
    Req = request(Mode, Shape),
    [ok = once(W, Req) || _ <- lists:seq(1, 20)],
    MFAs = cross:start(),
    [ok = once(W, Req) || _ <- lists:seq(1, 50)],
    io:format("crossings per request ~.1f over ~b exported~n",
              [cross:stop(MFAs) / 50, length(MFAs)]),
    halt(),
    {ok, Mark} = wasm_jit:mark(H),
    C0 = wasm_jit:counts(),
    Ts = [element(1, timer:tc(fun() -> ok = once(W, Req) end))
          || _ <- lists:seq(1, 50)],
    C1 = wasm_jit:counts(),
    {ok, Interp} = wasm_jit:executed_functions(H, #{since => Mark}),
    D = maps:map(fun(K, V) -> V - maps:get(K, C0) end, C1),
    S = lists:sort(Ts),
    io:format("median_us=~b min_us=~b p90_us=~b start_us=~b "
              "entered=~b reentered=~b compiled=~b cached=~b refused=~b "
              "failed=~b crashed=~b interpreted=~b~n",
              [lists:nth(25, S), hd(S), lists:nth(45, S), StartUs,
               maps:get(entered, D), maps:get(reentered, D),
               maps:get(compiled, D), maps:get(cached, D),
               maps:get(refused, D), maps:get(failed, D),
               maps:get(crashed, D), length(Interp)]),
    halt().

request("entry", "real") -> #{context => #{~"items" => items()}};
request("handle", "real") ->
    #{source => ?REAL, context => #{~"items" => items()}};
request("handle", "heldout") ->
    #{source => ?HELDOUT,
      context => #{~"text" => binary:copy(<<"the quick brown fox jumps over "
                                            "the lazy dog and the cat ">>,
                                          40)}}.

items() ->
    [#{~"k" => integer_to_binary(I rem 7), ~"v" => I} || I <- lists:seq(1, 200)].

once(W, Req) ->
    case wasm_script_worker:run(W, Req) of
        {ok, #{result := _}} -> ok;
        Other -> error({request, Other})
    end.
