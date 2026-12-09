-module(mech).
-export([run/1]).

mod(Name, Fns, Exports, Next) ->
    {Name, Exports, [], #{records => []}, Fns, Next}.

compile(Asm) ->
    compile:forms(Asm, [from_asm, binary, return_errors]).

%% A: a lying {tr,...}: claim x0 is a 0..255 integer without testing.
lie() ->
    F = {function, f, 1, 2,
         [{label,1},{func_info,{atom,m_lie},{atom,f},1},{label,2},
          {gc_bif,'+',{f,0},1,
           [{tr,{x,0},{t_integer,{0,255}}},{integer,1}],{x,0}},
          return]},
    compile(mod(m_lie, [F], [{f,1}], 3)).

%% B: honest after a test: is_integer + range tests give the range.
honest() ->
    F = {function, f, 1, 2,
         [{label,1},{func_info,{atom,m_ok},{atom,f},1},{label,2},
          {test,is_integer,{f,1},[{x,0}]},
          {gc_bif,'band',{f,0},1,[{x,0},{integer,255}],{x,0}},
          {gc_bif,'+',{f,0},1,
           [{tr,{x,0},{t_integer,{0,255}}},{integer,1}],{x,0}},
          return]},
    compile(mod(m_ok, [F], [{f,1}], 3)).

run(_) ->
    io:format("lie: ~p~n", [element(1, lie())]),
    case lie() of {error,E,_} -> io:format("  ~P~n",[E,12]); _ -> ok end,
    {ok, m_ok, Bin} = honest(),
    {ok, {_, Chunks}} = beam_lib:chunks(Bin, ["Type"], [allow_missing_chunks]),
    io:format("honest ok, Type chunk ~p~n", [Chunks]),
    halt().
