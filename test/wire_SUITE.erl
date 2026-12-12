-module(wire_SUITE).

-include_lib("eunit/include/eunit.hrl").

-export([
    wire_failure/1,
    stale_connection/1,
    connect_disconnect/1,
    connect_connect/1
]).

-export([
    all/0,
    init_per_suite/1,
    end_per_suite/1
]).

all() ->
    [
        wire_failure,
        stale_connection,
        connect_disconnect,
        connect_connect
    ].

wire_failure(_Config) ->
    {ok, Wire} = wire:create(),
    {ok, Nic} = network_interface_card:create(<<1:32>>),
    {ok, _} = network_interface_card:connect(Nic, Wire),
    ok = gen_server:stop(Wire),
    {ok, Replacement} = wire:create(),
    {ok, _} = network_interface_card:connect(Nic, Replacement).

stale_connection(_Config) ->
    {ok, Wire} = wire:create(),
    {ok, A} = network_interface_card:create(<<1:32>>),
    {ok, B} = network_interface_card:create(<<2:32>>),
    {ok, Old} = network_interface_card:connect(A, Wire),
    {ok, _} = network_interface_card:connect(B, Wire),
    {ok, Src} = network_interface_card:get_mac(A),
    {ok, Dest} = network_interface_card:get_mac(B),
    {ok, Frame} = ethernet:encode(Src, Dest, <<0:368>>, ethernet:options(ipv4)),
    ok = wire:disconnect(Old),
    ?assertEqual({error, wire_not_connected}, network_interface_card:send(A, Frame)),
    {ok, Current} = network_interface_card:connect(A, Wire),
    ?assertEqual({error, wire_not_connected}, wire:disconnect(Old)),
    ok = wire:send(Old, Frame),
    ok = wait_for:delivery(Wire),
    ?assertEqual({ok, []}, network_interface_card:get_buffer(B)),
    ok = wire:send(Current, Frame),
    ok = wait_for:delivery(Wire),
    {ok, [Received]} = network_interface_card:get_buffer(B),
    ?assertEqual(ethernet:decode(Frame), ethernet:decode(Received)).

connect_disconnect(_Config) ->
    {ok, WirePid} = wire:create(),
    {ok, NicPid} = network_interface_card:create(<<1:32>>),
    {ok, Connection} = wire:connect(NicPid, WirePid),
    ok = wire:disconnect(Connection),
    ?assertEqual({error, wire_not_connected}, wire:disconnect(Connection)).

connect_connect(_Config) ->
    {ok, WirePid} = wire:create(),
    {ok, NicPid} = network_interface_card:create(<<1:32>>),
    {ok, Original} = network_interface_card:connect(NicPid, WirePid),
    Two = network_interface_card:connect(NicPid, WirePid),
    ?assertEqual({error, unable_to_connect_wire}, Two),
    ok = wire:disconnect(Original).

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(hauntstack),
    Config.

end_per_suite(_Config) ->
    ok = application:stop(hauntstack),
    ok.
