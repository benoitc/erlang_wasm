-module(entry).
-export([main/1]).
%% slot_module/1, lease_ref/1, and the entry a crossing makes: 0.25.0's
%% slot_module/1 then lease_ref/1, against slot_entry/1. Minimum of seven
%% rounds of two million calls, inside one emulator. Run each arm in its own
%% emulator with its wasm_code_slots.beam first on the path:
%%   erl -noshell -pa <old or new> -pa . -run entry main <old or new>
main([Arm]) ->
    ok = wasm_code_slots:ensure_table(),
    Slots = list_to_tuple([rand:uniform(64) || _ <- lists:seq(1, 1024)]),
    Mods = list_to_tuple([wasm_code_slots:slot_module(element(I, Slots))
                          || I <- lists:seq(1, 1024)]),
    N = 2_000_000,
    T = fun(F) -> F(20000),
                  lists:min([element(1, timer:tc(fun() -> F(N) end))
                             || _ <- lists:seq(1, 7)]) * 1000 / N end,
    SM = T(fun(K) -> sm(Slots, K, 0) end),
    LR = T(fun(K) -> lr(Mods, K, 0) end),
    EN = case Arm of
             "old" -> T(fun(K) -> pair(Slots, K, 0) end);
             "new" -> T(fun(K) -> entry(Slots, K, 0) end)
         end,
    E0 = T(fun(K) -> empty(Slots, K, 0) end),
    io:format("~s slot_module ~.2f lease_ref ~.2f entry ~.2f empty ~.2f~n",
              [Arm, SM, LR, EN, E0]),
    halt().
empty(_, 0, _) -> ok;
empty(T, K, I) -> _ = element((I band 1023) + 1, T), empty(T, K - 1, I + 1).
sm(_, 0, _) -> ok;
sm(T, K, I) ->
    _ = wasm_code_slots:slot_module(element((I band 1023) + 1, T)),
    sm(T, K - 1, I + 1).
lr(_, 0, _) -> ok;
lr(T, K, I) ->
    {_, _} = wasm_code_slots:lease_ref(element((I band 1023) + 1, T)),
    lr(T, K - 1, I + 1).
pair(_, 0, _) -> ok;
pair(T, K, I) ->
    S = element((I band 1023) + 1, T),
    M = wasm_code_slots:slot_module(S),
    {_, _} = wasm_code_slots:lease_ref(M),
    pair(T, K - 1, I + 1).
entry(_, 0, _) -> ok;
entry(T, K, I) ->
    S = element((I band 1023) + 1, T),
    {_, _} = wasm_code_slots:slot_entry(S),
    entry(T, K - 1, I + 1).
