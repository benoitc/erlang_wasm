-module(inf).
-export([go/1]).
-define(M, m_inf).
fi(N, A, E) -> [{label,E-1},{func_info,{atom,?M},{atom,N},A},{label,E}].
go(_) ->
    %% masked: x0 band 16#FFFFFFFF, then + 1 and band again; no {tr}.
    A = {function, masked, 1, 2, fi(masked, 1, 2) ++
         [{gc_bif,'band',{f,0},1,[{x,0},{integer,4294967295}],{x,0}},
          {gc_bif,'+',{f,0},1,[{x,0},{integer,1}],{x,0}},
          {gc_bif,'band',{f,0},1,[{x,0},{integer,4294967295}],{x,0}},
          return]},
    %% guarded: is_integer, 0 =< x0 =< 4294967295, then + 1; no {tr}.
    B = {function, guarded, 1, 4, fi(guarded, 1, 4) ++
         [{test,is_integer,{f,3},[{x,0}]},
          {test,is_ge,{f,3},[{x,0},{integer,0}]},
          {test,is_ge,{f,3},[{integer,4294967295},{x,0}]},
          {gc_bif,'+',{f,0},1,[{x,0},{integer,1}],{x,0}},
          return]},
    Asm = {?M, [{guarded,1},{masked,1}], [], #{records=>[]}, [A,B], 5},
    {ok, ?M, Bin} = compile:forms(Asm, [from_asm, binary, report]),
    {module, ?M} = code:load_binary(?M, "m_inf.beam", Bin),
    io:format("~p ~p~n", [?M:masked(7), ?M:guarded(7)]),
    halt().
