-module(lie).
-export([go/1]).
go([Arg]) ->
    F = {function, f, 1, 2,
         [{label,1},{func_info,{atom,m_lie},{atom,f},1},{label,2},
          {gc_bif,'+',{f,0},1,
           [{tr,{x,0},{t_integer,{0,255}}},{integer,1}],{x,0}},
          return]},
    {ok, m_lie, Bin} = compile:forms({m_lie,[{f,1}],[],#{records=>[]},[F],3},
                                     [from_asm, binary]),
    {module, m_lie} = code:load_binary(m_lie, "m_lie.beam", Bin),
    X = case Arg of "atom" -> foo; "big" -> 1 bsl 62; "small" -> 5;
                    "max" -> (1 bsl 59) - 1; "float" -> 1.5 end,
    R = try m_lie:f(X) catch C:E -> {C, E} end,
    io:format("~s -> ~p~n", [Arg, R]),
    halt().
