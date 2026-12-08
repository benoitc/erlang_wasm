-module(bsa_mark).
-moduledoc false.
%% Measurement only: counters the marked generator's code calls.
-export([init/0, reset/0, dump/0, hit/1, same/2]).

init() ->
    case ets:whereis(bsa_mark) of
        undefined ->
            Self = self(),
            spawn(fun() ->
                          _ = ets:new(bsa_mark, [named_table, public, set,
                                                 {write_concurrency, true}]),
                          Self ! bsa_mark_ready,
                          receive stop -> ok end
                  end),
            receive bsa_mark_ready -> ok end;
        _ -> ok
    end.

reset() -> true = ets:delete_all_objects(bsa_mark), ok.

dump() -> lists:sort(ets:tab2list(bsa_mark)).

hit(Tag) ->
    try ets:update_counter(bsa_mark, Tag, 1, {Tag, 0}) of _ -> ok
    catch error:badarg -> ok
    end.

same(Tag, Same) -> hit({Tag, Same}).
