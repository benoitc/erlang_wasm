#!/usr/bin/env escript
%% Build compiled code ahead of time for the WebAssembly modules an
%% application declares, so a node loads it at boot (`wasm:preload_app/1`)
%% instead of compiling it in the background.
%%
%%     escript wasm-units.escript APP_DIR...
%%
%% Each APP_DIR is a built application, `_build/default/lib/my_app`. Its `.app`
%% file declares the modules under `env`:
%%
%%     {wasm_modules, [#{file => "priv/qjs.wasm"},
%%                     #{file => "priv/k.wasm", functions => "priv/k.hot",
%%                       quality => baseline}]}
%%
%% and this writes `priv/qjs.wasm.unit` and `priv/k.wasm.unit` beside them. An
%% entry with `memory => Kind` is the unit for that kind of memory 0
%% (`wasm_memory:kind/0`), written as `priv/k.wasm.Kind.unit`: a module may
%% have an entry for each kind it runs on. A
%% unit file whose header still matches (the module, the runtime, the request,
%% the slot) is left alone. A module that cannot be compiled is reported in
%% one line and skipped, and the script still exits 0: without its unit file
%% the module interprets and the tier compiles it, as it always did.
%%
%% From an embedding application's `rebar.config`:
%%
%%     {post_hooks,
%%      [{compile, "escript \"$REBAR_DEPS_DIR/wasm/scripts/wasm-units.escript\""
%%                 " \"$REBAR_DEPS_DIR/my_app\""}]}.
-mode(compile).

main([]) ->
    io:format(standard_error, "usage: wasm-units.escript APP_DIR...~n", []),
    halt(2);
main(Dirs) ->
    %% Every application built beside the first one is on the path: the
    %% `wasm` application and what it needs are among them.
    Lib = filename:dirname(filename:absname(hd(Dirs))),
    Ebins = filelib:wildcard(filename:join(Lib, "*/ebin")),
    _ = [code:add_patha(E) || E <- Ebins],
    case application:ensure_all_started(wasm) of
        {ok, _} ->
            Entries = lists:append([entries(D) || D <- Dirs]),
            _ = lists:foldl(fun build/2, #{}, Entries),
            halt(0);
        {error, Why} ->
            io:format("wasm-units: the wasm application did not start: ~p~n",
                      [Why]),
            halt(0)
    end.

%% `{AppDir, Entry}' for each module the application's `.app` declares.
entries(Dir) ->
    case filelib:wildcard(filename:join([Dir, "ebin", "*.app"])) of
        [App] ->
            case file:consult(App) of
                {ok, [{application, _, Props}]} ->
                    Env = proplists:get_value(env, Props, []),
                    Mods = proplists:get_value(wasm_modules, Env, []),
                    [{Dir, E} || E <- Mods, is_map(E),
                                 is_list(maps:get(file, E, x))];
                _ ->
                    say(App, "not an application file"), []
            end;
        _ ->
            say(Dir, "no single .app file in ebin/"), []
    end.

%% `Taken' is the slots units of this run already have: an entry whose home
%% slot is taken gets the next free one, so two declared modules never collide.
%% A large module is built as a group of units in its slot and the ones after
%% it, so every slot of a group is taken, and a slot with room after it for a
%% whole group is preferred.
build({Dir, #{file := File} = E}, Taken) ->
    Path = filename:join(Dir, File),
    try prepare(Dir, Path, E) of
        {ok, M, Hash, Fs, Q} ->
            Kind = maps:get(memory, E, words64),
            Slot = free_slot(wasm_jit:home_slot(M, Kind), Taken),
            Unit = wasm_unit_file:name(Path, Kind),
            case current(Unit, Hash, Fs, Q, Slot, Kind) of
                true ->
                    say(File, "up to date");
                false ->
                    Opts = #{functions => Fs, quality => Q, memory => Kind},
                    case wasm_jit:precompile(M, Opts, Slot) of
                        {ok, Bin, #{compiled := N, left_out := L}} ->
                            ok = file:write_file(Unit, Bin),
                            say(File, io_lib:format(
                                        "functions compiled ~b, left out ~b; "
                                        "~b bytes, slots ~w",
                                        [N, L, byte_size(Bin), slots(Unit)]));
                        {error, Kind, _} ->
                            say(File, io_lib:format("not compiled: ~p", [Kind]))
                    end
            end,
            maps:merge(Taken, maps:from_keys([Slot | slots(Unit)], true));
        {error, Why} ->
            say(File, io_lib:format("skipped: ~p", [Why])),
            Taken
    catch
        C:R ->
            say(File, io_lib:format("skipped: ~p:~p", [C, R])),
            Taken
    end.

prepare(Dir, Path, E) ->
    case wasm:load_file(Path) of
        {ok, {wasm_module, Hash} = H} ->
            {ok, M} = wasm_module_cache:get(H),
            Q = maps:get(quality, E, full),
            case maps:get(functions, E, all) of
                all -> {ok, M, Hash, all, Q};
                Hot when is_list(Hot) ->
                    case file:read_file(filename:join(Dir, Hot)) of
                        {ok, B} -> {ok, M, Hash, indexes(B), Q};
                        {error, Why} -> {error, {functions, Hot, Why}}
                    end
            end;
        {error, Why} ->
            {error, Why}
    end.

%% One function index per line; anything else on a line is ignored.
indexes(B) ->
    [I || L <- binary:split(B, [<<"\n">>, <<"\r\n">>], [global, trim_all]),
          {I, _} <- [string:to_integer(string:trim(L))], is_integer(I)].

free_slot(Home, Taken) ->
    G = wasm_code_slots:general(),
    Order = [(Home + K) rem G || K <- lists:seq(0, G - 1)],
    Room = fun(S) -> not lists:any(fun(K) -> is_map_key((S + K) rem G, Taken)
                                   end, lists:seq(0, 7))
           end,
    hd([S || S <- Order, Room(S)] ++
       [S || S <- Order, not is_map_key(S, Taken)] ++ [Home]).

%% The slots a unit file's group was built for, or none.
slots(Unit) ->
    case file:read_file(Unit) of
        {ok, Bin} ->
            case wasm_unit_file:decode(Bin) of
                {ok, #{units := Us}} -> [S || #{slot := S} <- Us];
                _ -> []
            end;
        {error, _} -> []
    end.

%% The header says what the unit was built from and for; equal to what this
%% run would build, the file is kept.
current(Unit, Hash, Fs, Q, Slot, Kind) ->
    case file:read_file(Unit) of
        {ok, Bin} ->
            {ok, Vsn} = application:get_key(wasm, vsn),
            case wasm_unit_file:decode(Bin) of
                {ok, #{hash := Hash, abi := Abi, version := V, otp := Otp,
                       emulator := Emu, architecture := Arch, quality := Q,
                       units := [#{slot := Slot} | _], memory := Kind,
                       request := Req}} ->
                    Abi =:= wasm_jit:abi() andalso
                        V =:= list_to_binary(Vsn) andalso
                        Otp =:= list_to_binary(erlang:system_info(otp_release))
                        andalso Emu =:= erlang:system_info(emu_flavor)
                        andalso Arch =:= arch()
                        andalso Req =:= wasm_unit_file:request_digest(Fs);
                _ ->
                    false
            end;
        {error, _} ->
            false
    end.

arch() -> list_to_binary(erlang:system_info(system_architecture)).

say(What, Msg) ->
    io:format("wasm-units: ~ts: ~ts~n", [What, Msg]).
