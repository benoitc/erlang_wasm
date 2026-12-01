-module(wasi_config).
-moduledoc """
The `wasi:config/store` host: configuration values a component may read.

A component that imports `wasi:config/store` asks the host for named
configuration values, such as an API endpoint or a token, instead of reading
them from its environment. The embedder decides the values: `imports/1`
takes a map of keys to values and answers `get` and `get-all` from it.
Nothing else is reachable through the interface, so a key you leave out
reads as absent.

`wasi_preview2:command/1` builds these imports from its `config` option, and
without that option a component that imports `wasi:config/store` is refused
when you instantiate it.

The interface is `wasi:config@0.2.0-rc.1`, the version wasmtime 48 serves
and Wassette's examples import. Its `error` variant is never answered: a
value is in the map or it is not.
""".

-export([imports/1]).
-export_type([values/0]).

-doc "The values a guest may read: UTF-8 keys to UTF-8 values.".
-type values() :: #{binary() => binary()}.

-define(STORE, <<"wasi:config/store">>).
-define(ERROR, {variant, [{<<"upstream">>, string}, {<<"io">>, string}]}).

-doc """
The `wasi:config/store` imports, answering from `Values`.

`get` answers `{some, Value}` for a key in the map and `none` for any other.
`get-all` answers every pair, sorted by key so that two runs see the same
list. A key or a value that is not a UTF-8 binary raises `badarg` here,
before any guest runs.
""".
-spec imports(values()) -> #{{binary(), binary()} => fun()}.
imports(Values) when is_map(Values) ->
    lists:all(fun utf8/1, maps:keys(Values) ++ maps:values(Values))
        orelse erlang:error(badarg, [Values]),
    Pairs = lists:sort(maps:to_list(Values)),
    Fun = fun wasm_component:import_fun/2,
    #{{?STORE, <<"get">>} =>
          Fun({[string], {result, {option, string}, ?ERROR}},
              fun([Key]) ->
                  case Values of
                      #{Key := Value} -> {ok, {some, Value}};
                      #{} -> {ok, none}
                  end
              end),
      {?STORE, <<"get-all">>} =>
          Fun({[], {result, {list, {tuple, [string, string]}}, ?ERROR}},
              fun([]) -> {ok, Pairs} end)}.

utf8(Bin) when is_binary(Bin) ->
    unicode:characters_to_binary(Bin, utf8, utf8) =:= Bin;
utf8(_) ->
    false.
