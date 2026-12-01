-module(wasm_literal_area).
-moduledoc """
How much room the node's literal area has left, so that a `persistent_term`
put that would not fit is not made.

A cached module is a `persistent_term` literal, and so is every set of lowered
bodies a process publishes for it. Literals live in one area of the node, the
literal super carrier, which the loaded code's own literals share and which is
1 GiB unless the node is started with `+MIscs <MB>`. When a put finds it full
the BEAM does not raise: it writes a crash dump and the node is gone. So
nothing in this runtime relies on the put to say no; it asks here first.

Two rules keep the area from filling:

- `wasm_module_cache` holds at most half of it, whatever
  `max_resident_module_bytes` says (`share/1`), which leaves the rest for the
  bodies published for those modules and for every other literal.
- a put is made only when what it adds leaves an eighth of the area free
  (`fits/1`), because the area is shared and the cache's budget is only its
  own share.

A node with the super carrier off allocates literals like anything else, and
then there is nothing to read and nothing here caps them.
""".
-export([size/0, fits/1, share/1]).

-doc """
The literal area's size and how much of it is in use, in bytes, or
`undefined` when the node has no literal super carrier.
""".
-spec size() -> {non_neg_integer(), non_neg_integer()} | undefined.
size() ->
    try erlang:system_info({allocator, erts_mmap}) of
        Info when is_list(Info) ->
            Lit = proplists:get_value(literal_mmap, Info, []),
            Sc = proplists:get_value(supercarrier, Lit, []),
            Sizes = proplists:get_value(sizes, Sc, []),
            case {proplists:get_value(total, Sizes),
                  proplists:get_value(used, Sizes)} of
                {Total, Used} when is_integer(Total), Total > 0,
                                   is_integer(Used) ->
                    {Total, Used};
                _ ->
                    undefined
            end;
        _ ->
            undefined
    catch
        _:_ -> undefined
    end.

-doc "Whether `Bytes` more literals leave an eighth of the area free.".
-spec fits(non_neg_integer()) -> boolean().
fits(Bytes) ->
    case size() of
        undefined -> true;
        {Total, Used} -> Used + Bytes + Total div 8 =< Total
    end.

-doc """
A byte budget for cached modules: `Configured`, and never more than half the
area.
""".
-spec share(pos_integer()) -> pos_integer().
share(Configured) ->
    case size() of
        undefined -> Configured;
        {Total, _Used} -> max(1, min(Configured, Total div 2))
    end.
