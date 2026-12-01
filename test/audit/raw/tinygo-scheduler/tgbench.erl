-module(tgbench).
%% TinyGo's per-call cost, one mode per fresh VM: the component file and
%% whether the instance runs compiled. Prints the median time to instantiate
%% a prepared component (20 instances) and the median time of one `add' call
%% (20 batches of 50 on one instance), after the tier is resident when
%% compiled.
%%
%%   erl -noshell -pa EBIN... -run tgbench main FILE interp|compiled
-export([main/1]).

-define(SIG, {[s32, s32], s32}).

main([File, Mode]) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, Bin} = file:read_file(File),
    {ok, P} = wasm_component:prepare(Bin),
    Imports = wasi_preview2:command(#{}),
    Opts = case Mode of
               "compiled" -> #{compile => true, fuel => infinity};
               "interp" -> #{}
           end,
    Inst = [element(1, timer:tc(fun() ->
                                       {ok, I} = wasm_component:instantiate(P, Imports, Opts),
                                       ok = wasm_component:destroy(I)
                               end)) || _ <- lists:seq(1, 20)],
    {ok, I} = wasm_component:instantiate(P, Imports, Opts),
    [{ok, _} = wasm_component:call(I, ~"add", ?SIG, [N, 1]) || N <- lists:seq(1, 40)],
    Mode =:= "compiled" andalso wait_compiled(200),
    Calls = [element(1, timer:tc(fun() ->
                                        [{ok, _} = wasm_component:call(I, ~"add", ?SIG, [N, 1])
                                         || N <- lists:seq(1, 50)]
                                end)) / 50 || _ <- lists:seq(1, 20)],
    #{compiled := C} = wasm_jit:counts(),
    io:format("RESULT file=~s mode=~s instantiate_us=~p call_us=~.3f compiled=~p~n",
              [filename:basename(File), Mode, median(Inst), median(Calls), C]),
    halt().

wait_compiled(0) -> error(no_compile);
wait_compiled(N) ->
    case wasm_jit:counts() of
        #{compiled := C} when C > 0 -> timer:sleep(500), ok;
        _ -> timer:sleep(100), wait_compiled(N - 1)
    end.

median(L) -> lists:nth(length(L) div 2 + 1, lists:sort(L)).
