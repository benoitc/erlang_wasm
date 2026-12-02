-module(wasm_wasi2_udp_SUITE).
-moduledoc """
A component that sends and receives UDP datagrams runs against the
`wasi:sockets` host (`wasi_preview2:sockets/1`), the udp slice.

The guest imports the udp interfaces and exports `ping(addr, port, msg)`: it
creates a udp-socket, binds, opens a connected datagram stream, sends the
message and receives the reply (see `scripts/build-component-fixture.sh`). A
local echo server answers. The point of this suite is `send_needs_a_grant`:
without a connect grant the datagram stream is refused, because stream asks
`wasi_net:allows(connect, ...)`.

The connect cases call the host's UDP connect directly, the one behind
`stream(some(_))` and the 0.3 `connect`, because what they check is how
Linux differs from the BSDs: it keeps the source address of a socket's
first connect and gives up its port on a disconnect. They fail on Linux
only, and need no network beyond the host's own addresses.
""".

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

all() ->
    [a_datagram_round_trips,
     send_needs_a_grant,
     a_datagram_destination_is_checked_against_the_grant,
     a_connected_stream_hears_only_its_peer,
     a_reconnect_takes_the_source_of_the_new_route,
     a_disconnect_keeps_the_port,
     a_failed_reconnect_keeps_the_old_peer].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, Bin} = file:read_file(fixture_path()),
    [{component, Bin} | Config].

end_per_suite(_Config) -> ok.

%% A datagram sent to the echo server comes back over the incoming stream.
a_datagram_round_trips(Config) ->
    Port = start_udp_echo(),
    {ok, I} = instance(Config, #{connect => [{udp, <<"127.0.0.1">>, Port}]}),
    ?assertEqual(<<"udp hello">>, ping(I, Port, <<"udp hello">>)).

%% With no connect grant the datagram stream is refused, so the guest sends
%% nothing and returns empty. This is the capability check.
send_needs_a_grant(Config) ->
    Port = start_udp_echo(),
    {ok, I} = instance(Config, none),
    ?assertEqual(<<>>, ping(I, Port, <<"blocked">>)).

%% Every explicit per-datagram destination is checked against the grant, so an
%% unconnected stream cannot send to an address the grant does not name. Fail-first:
%% before the check, send_datagram reached any address with no grant at all.
a_datagram_destination_is_checked_against_the_grant(_Config) ->
    None = wasi_net:grant(none),
    Grant = wasi_net:grant(#{connect => [{udp, <<"127.0.0.1">>, 9000}]}),
    To = fun(Port) ->
             #{<<"data">> => <<"x">>,
               <<"remote-address">> =>
                   {some, {<<"ipv4">>, #{<<"port">> => Port,
                                         <<"address">> => {127, 0, 0, 1}}}}}
         end,
    %% No grant refuses any explicit destination.
    ?assertNot(wasi_preview2:datagram_allowed(To(9000), none, None)),
    %% A granted address is allowed; one outside the grant is refused.
    ?assert(wasi_preview2:datagram_allowed(To(9000), none, Grant)),
    ?assertNot(wasi_preview2:datagram_allowed(To(9999), none, Grant)).

%% A connected datagram stream (a chosen peer) delivers datagrams from that peer
%% and drops any from a different sender. Fail-first: receive ignored the peer and
%% handed over whatever arrived.
a_connected_stream_hears_only_its_peer(_Config) ->
    Peer = {udp, {127, 0, 0, 1}, 9000},
    ?assert(wasi_preview2:peer_matches(Peer, {127, 0, 0, 1}, 9000)),
    ?assertNot(wasi_preview2:peer_matches(Peer, {127, 0, 0, 1}, 9001)),
    ?assertNot(wasi_preview2:peer_matches(Peer, {10, 0, 0, 1}, 9000)),
    %% An unconnected stream hears anyone.
    ?assert(wasi_preview2:peer_matches(none, {10, 0, 0, 1}, 1234)).

%% A socket bound to any address that connects to a second peer takes the
%% source address of the route to it and keeps its port. One of the host's
%% own addresses stands for a peer behind another interface. Fail-first on
%% Linux: the socket kept the loopback source of its first connect, so it
%% sent from 127.0.0.1 and reported that as its local address.
a_reconnect_takes_the_source_of_the_new_route(_Config) ->
    case own_ipv4() of
        none ->
            {skip, "no IPv4 address besides the loopback"};
        Own ->
            Sock = bound_udp({0, 0, 0, 0}),
            {ok, _} = connect_udp(Sock, {127, 0, 0, 1}, 4321),
            {ok, {{127, 0, 0, 1}, Port}} = wasi_sock2:sockname(Sock),
            {ok, _} = connect_udp(Sock, Own, 4322),
            ?assertEqual({ok, {Own, Port}}, wasi_sock2:sockname(Sock)),
            wasi_sock2:close(Sock)
    end.

%% A disconnected socket stays bound to its port and still hears what is
%% sent to it. Fail-first on Linux: a socket bound to port 0 gave its port
%% up, read as 0.0.0.0:0 and heard nothing.
a_disconnect_keeps_the_port(_Config) ->
    Sock = bound_udp({0, 0, 0, 0}),
    {ok, _} = connect_udp(Sock, {127, 0, 0, 1}, 4321),
    {ok, {_, Port}} = wasi_sock2:sockname(Sock),
    ok = wasi_sock2:disconnect(Sock),
    ?assertEqual({ok, {{0, 0, 0, 0}, Port}}, wasi_sock2:sockname(Sock)),
    {ok, Other} = gen_udp:open(0, [binary, {ip, {127, 0, 0, 1}}]),
    ok = gen_udp:send(Other, {127, 0, 0, 1}, Port, <<"still here">>),
    ?assertMatch({ok, {{127, 0, 0, 1}, _}, <<"still here">>},
                 wasi_sock2:recvfrom(Sock, 2000)),
    ok = gen_udp:close(Other),
    wasi_sock2:close(Sock).

%% A connect that fails leaves the socket with the peer it had, the one the
%% host still records. Linux cannot reach a public address from a socket
%% bound to the loopback address; macOS moves the socket to another source
%% and succeeds, and the peer is then the new one. Fail-first on Linux: the
%% old peer was dissolved before the connect that failed.
a_failed_reconnect_keeps_the_old_peer(_Config) ->
    Sock = bound_udp({127, 0, 0, 1}),
    {ok, _} = connect_udp(Sock, {127, 0, 0, 1}, 4321),
    case connect_udp(Sock, {123, 234, 12, 34}, 47) of
        {ok, _} ->
            ?assertEqual({ok, {{123, 234, 12, 34}, 47}},
                         wasi_sock2:peername(Sock));
        {error, _} ->
            ?assertEqual({ok, {{127, 0, 0, 1}, 4321}},
                         wasi_sock2:peername(Sock))
    end,
    wasi_sock2:close(Sock).

%%% -------------------------------------------------------------- helpers ---

bound_udp(Ip) ->
    {ok, Sock} = wasi_sock2:open_udp(inet),
    ok = wasi_sock2:bind(Sock, {Ip, 0}),
    Sock.

connect_udp(Sock, Ip, Port) ->
    Grant = wasi_net:grant(#{connect => [{udp, <<"0.0.0.0/0">>, {0, 65535}}]}),
    Addr = {<<"ipv4">>, #{<<"port">> => Port, <<"address">> => Ip}},
    wasi_p2_sockets:udp_connect(Sock, {some, Addr}, Grant).

%% The first IPv4 address of an interface that is up and not the loopback.
own_ipv4() ->
    {ok, Ifs} = inet:getifaddrs(),
    Own = [A || {_, Opts} <- Ifs,
                Flags <- [proplists:get_value(flags, Opts, [])],
                lists:member(up, Flags), not lists:member(loopback, Flags),
                {addr, {_, _, _, _} = A} <- Opts],
    case Own of
        [A | _] -> A;
        [] -> none
    end.

ping(I, Port, Msg) ->
    {ok, V} = wasm_component:call(
                I, <<"ping">>,
                {[u8, u8, u8, u8, u16, {list, u8}], {list, u8}},
                [127, 0, 0, 1, Port, Msg]),
    V.

instance(Config, Grant) ->
    Imports = wasi_preview2:sockets(#{grant => Grant}),
    wasm_component:instantiate(?config(component, Config), Imports).

%% A UDP echo server in its own process (it owns the socket it recvs on).
start_udp_echo() ->
    Parent = self(),
    _ = spawn(fun() ->
                  {ok, S} = gen_udp:open(0, [binary, {active, false},
                                             {ip, {127, 0, 0, 1}}]),
                  {ok, Port} = inet:port(S),
                  Parent ! {udp_port, Port},
                  udp_echo_loop(S)
              end),
    receive {udp_port, Port} -> Port after 2000 -> error(no_udp_port) end.

udp_echo_loop(S) ->
    case gen_udp:recv(S, 0) of
        {ok, {Addr, Port, Data}} -> _ = gen_udp:send(S, Addr, Port, Data),
                                    udp_echo_loop(S);
        {error, _}               -> ok
    end.

fixture_path() ->
    filename:join([code:lib_dir(wasm), "..", "..", "..", "..",
                   "test", "fixtures", "component", "wasiudp.component.wasm"]).
