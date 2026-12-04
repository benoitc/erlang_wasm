-module(guesttail).
-export([main/1, wat/2]).

%% Two independently owned functions alternate via entries in an imported
%% table. Each increments its own global. Replacing the second instance
%% must change which counter is incremented.
main([Quality, Count, Mode]) ->
    {ok, _} = application:ensure_all_started(wasm),
    N = list_to_integer(Count),
    Opts = case Quality of
               "interp" -> #{max_depth => 4};
               _ -> #{max_depth => 4, compile => true, compile_after => 0,
                      compile_sync => true, compile_whole => true,
                      compile_quality => list_to_existing_atom(Quality)}
           end,
    {ok, P} = wasm:compile({wat, ~"(module (table (export \"t\") 2 funcref))"}),
    {ok, Parent} = wasm:instantiate(P, #{}, #{}),
    {ok, T} = wasm:extern(Parent, <<"t">>),
    Inst = fun(Slot, Tag) ->
                   Wat = wat(Slot, Tag),
                   Source = case Mode of
                                "ordinary" ->
                                    binary:replace(Wat, <<"return_call_indirect">>,
                                                   <<"call_indirect">>);
                                _ -> Wat
                            end,
                   {ok, M} = wasm:compile({wat, Source}),
                   {ok, I} = wasm:instantiate(M, #{{<<"env">>, <<"t">>} => T},
                                              Opts#{link => Parent}), I
           end,
    A = Inst(0, 10), B = Inst(1, 21),
    {ok,[21]} = wasm:call(A, <<"f">>, [1]),
    ParentPid = self(),
    Sampler = case Mode of
                  "sample" -> spawn(fun() -> sample(ParentPid, 0, 0, 0) end);
                  _ -> undefined
              end,
    Entries = map_get(entered, wasm_jit:counts()),
    {Us, Answer} = case Mode of
                       "ordinary" -> timer:tc(wasm,call,[A,<<"drive">>,[N div 2]]);
                       _ -> timer:tc(wasm,call,[A,<<"f">>,[N]])
                   end,
    Actual = map_get(entered, wasm_jit:counts()) - Entries,
    case Sampler of
        undefined -> ok;
        _ -> Sampler ! stop, receive {samples, K, Stack, Mem} ->
                 io:format("samples ~p peak_stack_words ~p peak_process_bytes ~p~n",
                           [K,Stack,Mem]) end
    end,
    {ok,[NA]} = wasm:call(A, <<"count">>, []),
    {ok,[NB]} = wasm:call(B, <<"count">>, []),
    case {Mode,Answer} of
        {"ordinary",{ok,[]}} -> true = {NA,NB} =:= {N div 2+1,N div 2+1};
        {_,{ok,[10]}} -> true = {NA,NB} =:= {N div 2+2,N div 2+1};
        {_,{error,#{kind := call_stack_exhausted}}} -> ok
    end,
    C = Inst(1, 33),
    {ok,[33]} = wasm:call(A, <<"f">>, [1]),
    {ok,[1]} = wasm:call(C, <<"count">>, []),
    {ok,[NB]} = wasm:call(B, <<"count">>, []),
    [ok = wasm:destroy(I) || I <- [C,B,A,Parent]],
    Result = case Answer of {error,#{kind := Err}} -> Err; _ -> Answer end,
    io:format("~s ~s requested ~b us ~b answer ~w entered ~b globals ~w replacement 33~n",
              [Quality,Mode,N,Us,Result,Actual,{NA,NB}]),
    halt().

sample(P, N, S, M) ->
    [{stack_size, Stack}, {memory, Mem}] = process_info(P, [stack_size,memory]),
    receive stop -> P ! {samples, N+1, max(S,Stack), max(M,Mem)}
    after 1 -> sample(P, N+1, max(S,Stack), max(M,Mem)) end.

wat(Slot, Tag) ->
    iolist_to_binary(["(module
      (type $t (func (param i32) (result i32)))
      (import \"env\" \"t\" (table 2 funcref))
      (global $n (mut i32) (i32.const 0))
      (func (export \"count\") (result i32) global.get $n)
      (func (export \"drive\") (param i32)
        (block $end (loop $again
          local.get 0 i32.eqz br_if $end
          i32.const 1 i32.const 1 call_indirect (type $t) drop
          local.get 0 i32.const 1 i32.sub local.set 0 br $again)))
      (elem (i32.const ", integer_to_list(Slot), ") func $f)
      (func $f (export \"f\") (param i32) (result i32)
        global.get $n i32.const 1 i32.add global.set $n
        local.get 0 i32.eqz if (result i32) i32.const ", integer_to_list(Tag),
        " else local.get 0 i32.const 1 i32.sub i32.const ",
        integer_to_list(1-Slot), " return_call_indirect (type $t) end))"]).
