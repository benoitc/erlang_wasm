-module(wasm_component_wast).
-moduledoc """
Runs a Component Model test script against `wasm_component`.

A script is the JSON command list `wasm-tools json-from-wast` makes from a
`.wast` file, with one binary per component beside it. `run/2` runs every
command and answers how many passed and which failed, by line. It never
raises: a command that crashes the runner is a failure of that command.

What each command checks:

- `module`: the component instantiates; it becomes the current instance.
- `module_definition`: the component prepares (decodes and checks).
- `module_instance`: the named definition instantiates; it becomes the
  current instance.
- `assert_return`: calling the export answers the expected value.
- `assert_trap`: calling the export traps. Any trap passes unless the caller
  gives a `trap` fun, which then decides from wasmtime's message.
- `action`: calling the export answers a value.
- `assert_invalid`, `assert_malformed`: the component is refused before it
  runs, by `prepare/1` or else by `instantiate/3`, with an error that says it
  is malformed or invalid. A refusal because a feature is not supported, an
  import was not given or the decoder crashed does not show that.
- `assert_uninstantiable`: instantiating traps.

A call takes the export's types from the component
(`wasm_component:describe/1`). An export lifted async goes through
`start_async/4`, which answers once the task has returned its value, as
wasmtime's runner does, and leaves the rest of the task to run; any other
goes through `call/4`. When `describe/1` cannot read the types,
the command's own argument and result types stand in; they name only the
type, so only primitive types work there.

A component's instances live in the process that made them, so a script runs
in one process. Each command has `timeout` milliseconds (default 20000); one
that takes longer fails, and so do the commands after it, which never ran.
""".

-export([run/2]).

-type failure() :: {Line :: pos_integer(), Type :: binary(), Why :: term()}.
-type report() :: #{pass := non_neg_integer(), failures := [failure()]}.
-export_type([report/0, failure/0]).

-doc """
Run the script `Json`; its binaries are in the same directory.

`Opts` may carry `host`, the imports map every instantiation gets; `trap`, a
`fun(Text, Error) -> boolean()` that decides an `assert_trap` from wasmtime's
message and the error; and `timeout` per command.
""".
-spec run(file:filename(), map()) -> report().
run(Json, Opts) ->
    {ok, Bin} = file:read_file(Json),
    #{<<"commands">> := Commands} = json:decode(Bin),
    Dir = filename:dirname(Json),
    Parent = self(),
    {Pid, Mon} = spawn_monitor(
                   fun() -> script(Parent, Commands, Dir, Opts) end),
    collect(Commands, Pid, Mon, maps:get(timeout, Opts, 20000),
            #{pass => 0, failures => []}).

collect([], _Pid, Mon, _Timeout, Report) ->
    demonitor(Mon, [flush]),
    finish(Report);
collect([C | Rest], Pid, Mon, Timeout, Report) ->
    Line = maps:get(<<"line">>, C),
    Type = maps:get(<<"type">>, C),
    receive
        {Pid, Line, ok} ->
            collect(Rest, Pid, Mon, Timeout, bump(Report));
        {Pid, Line, {failed, Why}} ->
            collect(Rest, Pid, Mon, Timeout, fail(Report, Line, Type, Why));
        {'DOWN', Mon, process, Pid, Reason} ->
            abandon(Rest, fail(Report, Line, Type, {runner_died, Reason}))
    after Timeout ->
        exit(Pid, kill),
        receive {'DOWN', Mon, process, Pid, _} -> ok end,
        abandon(Rest, fail(Report, Line, Type, timeout))
    end.

%% The process the script ran in is gone: nothing after it ran.
abandon(Rest, Report) ->
    finish(lists:foldl(
             fun(C, R) ->
                     fail(R, maps:get(<<"line">>, C), maps:get(<<"type">>, C),
                          not_run)
             end, Report, Rest)).

bump(#{pass := N} = R) -> R#{pass := N + 1}.

fail(#{failures := Fs} = R, Line, Type, Why) ->
    R#{failures := [{Line, Type, Why} | Fs]}.

finish(#{failures := Fs} = R) -> R#{failures := lists:reverse(Fs)}.

%%% ------------------------------------------------------------- script ---

script(Parent, Commands, Dir, Opts) ->
    lists:foldl(
      fun(C, State) ->
              {Answer, State1} =
                  try step(C, State#{dir => Dir, opts => Opts})
                  catch Class:Reason:Stack ->
                          {{failed, {crashed, Class, Reason, top(Stack)}},
                           State}
                  end,
              Parent ! {self(), maps:get(<<"line">>, C), Answer},
              State1
      end, #{}, Commands),
    ok.

top([Frame | _]) -> Frame;
top([]) -> none.

step(#{<<"type">> := <<"module">>, <<"filename">> := File} = C, State) ->
    Bin = read(File, State),
    case instantiate(Bin, State) of
        {ok, Inst} ->
            {ok, named(C, State#{current => {Inst, exports(Bin)}})};
        Error ->
            {{failed, {instantiate, Error}}, maps:remove(current, State)}
    end;
step(#{<<"type">> := <<"module_definition">>, <<"filename">> := File} = C,
     State) ->
    Bin = read(File, State),
    State1 = case C of
                 #{<<"name">> := Name} -> State#{{def, Name} => Bin};
                 _ -> State
             end,
    case wasm_component:prepare(Bin) of
        {ok, _} -> {ok, State1};
        Error -> {{failed, {prepare, Error}}, State1}
    end;
step(#{<<"type">> := <<"module_instance">>, <<"module">> := Def} = C,
     State) ->
    case maps:find({def, Def}, State) of
        {ok, Bin} ->
            case instantiate(Bin, State) of
                {ok, Inst} ->
                    Current = {Inst, exports(Bin)},
                    Name = maps:get(<<"instance">>, C, undefined),
                    {ok, State#{current => Current,
                                {instance, Name} => Current}};
                Error ->
                    {{failed, {instantiate, Error}},
                     maps:remove(current, State)}
            end;
        error ->
            {{failed, {no_definition, Def}}, maps:remove(current, State)}
    end;
step(#{<<"type">> := <<"assert_return">>, <<"action">> := Action,
       <<"expected">> := Expected}, State) ->
    {check_return(invoke(Action, State), Expected), State};
step(#{<<"type">> := <<"assert_trap">>, <<"action">> := Action,
       <<"text">> := Text}, State) ->
    {Got, _} = invoke(Action, State),
    {check_trap(Got, Text, State), State};
step(#{<<"type">> := <<"action">>, <<"action">> := Action}, State) ->
    case invoke(Action, State) of
        {ok, _} -> {ok, State};
        {{ok, _}, _} -> {ok, State};
        {Other, _} -> {{failed, {action, Other}}, State}
    end;
step(#{<<"type">> := Type, <<"filename">> := File}, State)
  when Type =:= <<"assert_invalid">>; Type =:= <<"assert_malformed">> ->
    {refused(read(File, State), State), State};
step(#{<<"type">> := <<"assert_uninstantiable">>, <<"filename">> := File},
     State) ->
    case instantiate(read(File, State), State) of
        {error, #{class := trap}} -> {ok, State};
        Other -> {{failed, {assert_uninstantiable, Other}}, State}
    end;
step(#{<<"type">> := Type}, State) ->
    {{failed, {unknown_command, Type}}, State}.

named(#{<<"name">> := Name}, #{current := Current} = State) ->
    State#{{instance, Name} => Current};
named(_, State) ->
    State.

read(File, #{dir := Dir}) ->
    {ok, Bin} = file:read_file(filename:join(Dir, File)),
    Bin.

instantiate(Bin, #{opts := Opts}) ->
    wasm_component:instantiate(Bin, maps:get(host, Opts, #{}),
                               #{loader => compile}).

%% Refused before it ran, by prepare or else by instantiate, with an error
%% that says the component is malformed or invalid.
refused(Bin, State) ->
    case wasm_component:prepare(Bin) of
        {error, E} -> refusal(prepare, E);
        {ok, _} ->
            case instantiate(Bin, State) of
                {error, E} -> refusal(instantiate, E);
                {ok, _} -> {failed, accepted}
            end
    end.

refusal(Where, E) ->
    case shows_invalid(E) of
        true -> ok;
        false -> {failed, {not_shown_invalid, Where, E}}
    end.

%% A feature this runtime does not support, an import nobody gave, or a
%% crash caught at the boundary refuses a component without showing it is
%% invalid. The bare reasons are the decoder's and the lift check's.
shows_invalid(#{kind := internal}) -> false;
shows_invalid(#{kind := invalid_attribute}) -> true;
shows_invalid(#{class := Class}) ->
    Class =:= malformed orelse Class =:= invalid;
shows_invalid({Reason, _}) -> shows_invalid(Reason);
shows_invalid(Reason) ->
    lists:member(Reason, [not_wasm, not_a_component, truncated_section,
                          invalid_lift_type]).

%% Each export's types, by the name a command calls it.
exports(Bin) ->
    case wasm_component:describe(Bin) of
        {ok, #{exports := Exports}} ->
            maps:from_list([{N, E} || #{name := N} = E <- Exports]);
        {error, _} ->
            #{}
    end.

%%% ------------------------------------------------------------- invoke ---

%% The call's answer, and the type of its result.
invoke(Action, State) ->
    case target(Action, State) of
        {ok, {Inst, Exports}} ->
            Field = maps:get(<<"field">>, Action),
            {Params, Result, Async} = signature(Field, Exports, Action),
            Args = [value(D, A)
                    || {D, A} <- lists:zip(Params,
                                           maps:get(<<"args">>, Action))],
            Sig = {Params, Result},
            Answer = case Async of
                         true ->
                             wasm_component:start_async(Inst, Field, Sig, Args);
                         false ->
                             wasm_component:call(Inst, Field, Sig, Args)
                     end,
            {Answer, Result};
        Error ->
            {Error, none}
    end.

target(#{<<"module">> := Name}, State) ->
    case maps:find({instance, Name}, State) of
        {ok, Current} -> {ok, Current};
        error -> {error, {no_instance, Name}}
    end;
target(_, #{current := Current}) ->
    {ok, Current};
target(_, _) ->
    {error, no_instance}.

signature(Field, Exports, Action) ->
    case maps:find(Field, Exports) of
        {ok, #{params := Params, result := Result, async := Async}} ->
            {[D || {_, D} <- Params], Result, Async};
        error ->
            Result = case maps:get(<<"expected">>, Action, []) of
                         [] -> none;
                         [E] -> desc(E)
                     end,
            {[desc(A) || A <- maps:get(<<"args">>, Action)], Result, false}
    end.

desc(#{<<"type">> := T}) -> binary_to_existing_atom(T).

check_return({{error, _} = Got, _}, _Expected) ->
    {failed, {assert_return, Got}};
%% The component describes the export with no result, the script expects one.
check_return({Got, none}, [_]) ->
    {failed, {no_result_type, Got}};
check_return({Got, Desc}, Expected) ->
    Want = case Expected of
               [] -> none;
               [E] -> {ok, value(Desc, E)}
           end,
    case {Want, Got} of
        {none, ok} -> ok;
        {none, {ok, undefined}} -> ok;
        {Same, Same} -> ok;
        _ -> {failed, {assert_return, Want, Got}}
    end.

check_trap({error, #{class := trap} = E}, Text, #{opts := Opts}) ->
    case maps:find(trap, Opts) of
        error -> ok;
        {ok, Decide} ->
            case Decide(Text, E) of
                true -> ok;
                false -> {failed, {assert_trap, Text, E}}
            end
    end;
check_trap(Got, Text, _State) ->
    {failed, {assert_trap, Text, Got}}.

%%% ------------------------------------------------------------- values ---

%% A JSON value as the Erlang term `wasm_canon' takes and gives for `Desc'.
value(D, #{<<"value">> := V}) when D =:= u8; D =:= u16; D =:= u32; D =:= u64;
                                   D =:= s8; D =:= s16; D =:= s32;
                                   D =:= s64 ->
    binary_to_integer(V);
value(f32, #{<<"value">> := V}) ->
    <<F:32/float>> = <<(binary_to_integer(V)):32>>,
    F;
value(f64, #{<<"value">> := V}) ->
    <<F:64/float>> = <<(binary_to_integer(V)):64>>,
    F;
value(bool, #{<<"value">> := V}) -> V;
value(char, #{<<"value">> := V}) ->
    [C] = unicode:characters_to_list(V),
    C;
value(string, #{<<"value">> := V}) -> V;
value({list, u8}, #{<<"value">> := Vs}) ->
    << <<(value(u8, X))>> || X <- Vs >>;
value({list, D}, #{<<"value">> := Vs}) -> [value(D, X) || X <- Vs];
value({tuple, Ds}, #{<<"value">> := Vs}) ->
    list_to_tuple([value(D, X) || {D, X} <- lists:zip(Ds, Vs)]);
value({record, Fields}, #{<<"value">> := Vs}) ->
    maps:from_list([{N, value(proplists:get_value(N, Fields), X)}
                    || [N, X] <- Vs]);
value({variant, Cases}, #{<<"value">> := #{<<"case">> := Case} = V}) ->
    case proplists:get_value(Case, Cases) of
        none -> {Case, undefined};
        D -> {Case, value(D, maps:get(<<"payload">>, V))}
    end;
value({enum, _}, #{<<"value">> := V}) -> V;
value({flags, _}, #{<<"value">> := Vs}) -> Vs;
value({option, _}, #{<<"value">> := null}) -> none;
value({option, D}, #{<<"value">> := V}) -> {some, value(D, V)};
value({result, Ok, Err}, #{<<"value">> := V}) ->
    case maps:to_list(V) of
        [{<<"Ok">>, X}] -> {ok, arm(Ok, X)};
        [{<<"Err">>, X}] -> {error, arm(Err, X)}
    end.

arm(none, _) -> undefined;
arm(D, X) -> value(D, X).
