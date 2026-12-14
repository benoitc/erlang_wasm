-module(fresh_vm).
-moduledoc """
Run one function in a fresh emulator whose user's cache is under a directory
the case chooses, so that what the runtime writes there by default lands in
the case's directory and in no cache of whoever runs the suite.

The emulator reads no `sys.config`: no setting is made, which is the
configuration a default answers. `call/5` makes the settings it is given,
for a key read once when the application starts.
""".

-export([call/4, call/5]).

-doc "`apply(M, F, A)` in a fresh emulator with `HOME` at `Home`.".
-spec call(file:filename(), module(), atom(), [term()]) -> term().
call(Home, M, F, A) ->
    call(Home, [], M, F, A).

-doc """
As `call/4`, with each `{Key, Value}` of `AppEnv` set in the `wasm`
application's environment before `M:F` runs. The application is loaded and
not started, so `M:F` starts it.
""".
-spec call(file:filename(), [{atom(), term()}], module(), atom(), [term()]) ->
          term().
call(Home, AppEnv, M, F, A) ->
    ok = filelib:ensure_path(Home),
    Env = [{"HOME", Home}, {"XDG_CACHE_HOME", filename:join(Home, ".cache")}],
    {ok, Peer, _} = peer:start_link(#{connection => standard_io,
                                      args => ["-pa" | code:get_path()],
                                      env => Env}),
    try
        _ = AppEnv =/= [] andalso
            (ok = peer:call(Peer, application, load, [wasm])),
        [ok = peer:call(Peer, application, set_env, [wasm, K, V])
         || {K, V} <- AppEnv],
        peer:call(Peer, M, F, A, 60_000)
    after
        peer:stop(Peer)
    end.
