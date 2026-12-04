#!/usr/bin/env escript
-mode(compile).
main([Port, Crypto, ExpectedABI]) ->
    ok = code:add_paths(filelib:wildcard("_build/default/lib/*/ebin")),
    true = list_to_integer(ExpectedABI) =:= wasm_jit:abi(),
    {ok, V} = unkernel_beam:boot(#{distro => alpine, memory_mib => 512,
                                   jit => true, net => #{host_loopback => true}}),
    try
        {_, <<"Linux\n">>} = run(V, "uname", ["-s"]),
        Shell = "i=0; while [ $i -lt 30000 ]; do i=$((i+1)); done; echo $i",
        {Ash, <<"30000\n">>} = run(V, "sh", ["-c", Shell]),
        {Sort, Sorted} = run(V, "sh", ["-c", "seq 100000 | sort -r"]),
        Expected = lists:reverse(lists:sort([integer_to_binary(I) ||
                                               I <- lists:seq(1, 100000)])),
        true = Sorted =:= iolist_to_binary([[X, 10] || X <- Expected]),
        io:format("ash_ms ~p sort_ms ~p~n", [Ash, Sort]),
        ok = unkernel_beam:mount(V, "/mnt/host", Crypto),
        run(V, "sh", ["-c", "cp /mnt/host/crypto /tmp/crypto && chmod +x /tmp/crypto"]),
        [begin
             {Ms, Out} = run(V, "/tmp/crypto", [Alg]),
             io:format("~s host_ms ~p ~ts~n", [Alg, Ms, Out])
         end || Alg <- ["gcm","sha256"]],
        Base = "http://10.0.2.2:" ++ Port ++ "/v3.24/",
        run(V, "sh", ["-c", "printf '%s\\n' " ++ Base ++ "main " ++ Base ++
                      "community > /etc/apk/repositories && mkdir -p /tmp/apk-cache && ! apk info -e jq"]),
        {Update, _} = run(V, "apk", ["--cache-dir","/tmp/apk-cache","update"]),
        {Install, _} = run(V, "apk", ["--cache-dir","/tmp/apk-cache","add","jq"]),
        {_, <<"42\n">>} = run(V, "jq", ["-n","6*7"]),
        io:format("update_ms ~p install_ms ~p check 42 stats ~w~n",
                  [Update, Install, uk_jit:stats(V)])
    after unkernel_beam:stop(V) end.
run(V, Cmd, Args) ->
    T = erlang:monotonic_time(millisecond),
    {ok, #{exit_code := 0, stdout := Out}} =
        unkernel_beam:exec(V, Cmd, Args, #{user => 0, timeout => timer:minutes(15)}),
    {erlang:monotonic_time(millisecond) - T, Out}.
