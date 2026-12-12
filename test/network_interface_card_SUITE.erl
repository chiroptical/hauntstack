-module(network_interface_card_SUITE).

-import_record(address_resolution, [arp_packet]).

-include_lib("eunit/include/eunit.hrl").

-export([
    request_while_disconnected/1,
    basic/1
]).

-export([
    all/0,
    init_per_suite/1,
    end_per_suite/1
]).

all() ->
    [
        request_while_disconnected,
        basic
    ].

request_while_disconnected(_Config) ->
    {ok, Nic} = network_interface_card:create(<<1:32>>),
    Target = <<2:32>>,
    ok = network_interface_card:request_address(Nic, Target),
    ok = wait_for:dispatch(Nic),

    {ok, Wire} = wire:create(),
    {ok, Peer} = network_interface_card:create(Target),
    {ok, _} = network_interface_card:connect(Nic, Wire),
    {ok, _} = network_interface_card:connect(Peer, Wire),
    ok = network_interface_card:request_address(Nic, Target),
    ok = wait_for:dispatch(Nic),
    ok = wait_for:delivery(Wire),
    {ok, [Frame]} = network_interface_card:get_buffer(Peer),
    ?assertMatch(
        {ok, #arp_packet{operation = request, target_ip = Target}},
        address_resolution:decode_frame(Frame)
    ).

basic(_Config) ->
    {ok, WirePid} = wire:create(),
    {ok, NicOnePid} = network_interface_card:create(<<0, 0, 0, 1>>),
    {ok, NicTwoPid} = network_interface_card:create(<<0, 0, 0, 2>>),
    ?assertEqual({ok, <<0, 0, 0, 1>>}, network_interface_card:get_ip_address(NicOnePid)),
    {ok, _} = network_interface_card:connect(NicOnePid, WirePid),
    {ok, _} = network_interface_card:connect(NicTwoPid, WirePid),
    {ok, MacOne} = network_interface_card:get_mac(NicOnePid),
    {ok, MacTwo} = network_interface_card:get_mac(NicTwoPid),
    {ok, Frame} = ethernet:encode(MacOne, MacTwo, binary:copy(~"a", 46), ethernet:options(ipv4)),
    ok = network_interface_card:send(NicOnePid, Frame),
    ok = wait_for:dispatch(NicOnePid),
    ok = wait_for:delivery(WirePid),
    {ok, [Received]} = network_interface_card:get_buffer(NicTwoPid),
    {ok, OneBuffer} = network_interface_card:get_buffer(NicOnePid),
    ?assertEqual([], OneBuffer),
    ?assertEqual(ethernet:decode(Frame), ethernet:decode(Received)).

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(hauntstack),
    Config.

end_per_suite(_Config) ->
    ok = application:stop(hauntstack),
    ok.
