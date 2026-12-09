-module(pre).
-export([go/1, build/0]).
-define(M, m_pre).

fi(N, A, E) -> [{label,E-1},{func_info,{atom,?M},{atom,N},A},{label,E}].

build() ->
    %% (a) raw backward jump in one function: x0 = I, x1 = N
    A = {function, raw, 2, 2, fi(raw, 2, 2) ++
         [{test,is_integer,{f,1},[{x,1}]},
          {label,3},
          {test,is_lt,{f,4},[{x,0},{x,1}]},
          {gc_bif,'+',{f,0},2,[{x,0},{integer,1}],{x,0}},
          {jump,{f,3}},
          {label,4}, return]},
    %% (b) back-edge is call_only to the function itself
    B = {function, tail, 2, 6, fi(tail, 2, 6) ++
         [{test,is_lt,{f,7},[{x,0},{x,1}]},
          {gc_bif,'+',{f,0},2,[{x,0},{integer,1}],{x,0}},
          {call_only,2,{f,6}},
          {label,7}, return]},
    %% (c) one frame, Y registers; back-edge = call to a no-op, then jump
    C = {function, frame, 2, 9, fi(frame, 2, 9) ++
         [{allocate,2,2},
          {move,{x,0},{y,0}}, {move,{x,1},{y,1}},
          {label,10},
          {call,0,{f,13}},
          {test,is_lt,{f,11},[{y,0},{y,1}]},
          {gc_bif,'+',{f,0},0,[{y,0},{integer,1}],{x,0}},
          {move,{x,0},{y,0}},
          {jump,{f,10}},
          {label,11},
          {move,{y,0},{x,0}},
          {deallocate,2}, return]},
    Y = {function, yield, 0, 13,
         fi(yield, 0, 13) ++ [{move,{atom,ok},{x,0}}, return]},
    {?M, [{frame,2},{raw,2},{tail,2}], [], #{records=>[]}, [A,B,C,Y], 14}.

go([Kind, NS]) ->
    N = list_to_integer(NS),
    {ok, ?M, Bin} = compile:forms(build(), [from_asm, binary, report]),
    {module, ?M} = code:load_binary(?M, "m_pre.beam", Bin),
    F = list_to_atom(Kind),
    case N of
        0 -> %% infinite: is the loop preempted and killable on +S 1:1?
            Self = self(),
            P = spawn(fun() -> Self ! started, ?M:F(0, 1 bsl 62) end),
            receive started -> ok end,
            T0 = erlang:monotonic_time(millisecond),
            receive after 200 -> ok end,
            T1 = erlang:monotonic_time(millisecond),
            exit(P, kill),
            receive after 50 -> ok end,
            io:format("~s: main resumed after ~p ms, alive after kill: ~p~n",
                      [Kind, T1 - T0, is_process_alive(P)]);
        _ ->
            {T, R} = timer:tc(fun() -> ?M:F(0, N) end),
            {T2, R} = timer:tc(fun() -> ?M:F(0, N) end),
            io:format("~s: ~p iters ~.2f ns/iter (~p)~n",
                      [Kind, R, min(T, T2) * 1000 / N, R])
    end,
    halt().
