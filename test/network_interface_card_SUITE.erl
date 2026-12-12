-module(network_interface_card_SUITE).

-include_lib("eunit/include/eunit.hrl").

-export([
    basic/1
]).

-export([
    all/0,
    init_per_suite/1,
    end_per_suite/1
]).

all() ->
    [
        basic
    ].

basic(_Config) ->
    {ok, WirePid} = wire:create(),
    {ok, NicOnePid} = network_interface_card:create(<<0, 0, 0, 1>>),
    {ok, NicTwoPid} = network_interface_card:create(<<0, 0, 0, 2>>),
    ?assertEqual({ok, <<0, 0, 0, 1>>}, network_interface_card:get_ip_address(NicOnePid)),
    ok = network_interface_card:connect(NicOnePid, WirePid),
    ok = network_interface_card:connect(NicTwoPid, WirePid),
    {ok, MacOne} = network_interface_card:get_mac(NicOnePid),
    {ok, MacTwo} = network_interface_card:get_mac(NicTwoPid),
    {ok, Frame} = ethernet:encode(MacOne, MacTwo, binary:copy(~"a", 46), ethernet:options(ipv4)),
    ok = network_interface_card:send(NicOnePid, WirePid, Frame),
    Deadline = erlang:monotonic_time(millisecond) + 1000,
    [Received] = await_delivery(NicTwoPid, Deadline),
    {ok, OneBuffer} = network_interface_card:get_buffer(NicOnePid),
    ?assertEqual([], OneBuffer),
    ?assertEqual(ethernet:decode(Frame), ethernet:decode(Received)).

await_delivery(Nic, Deadline) ->
    case network_interface_card:get_buffer(Nic) of
        {ok, []} ->
            case erlang:monotonic_time(millisecond) < Deadline of
                true -> await_delivery(Nic, Deadline);
                false -> ct:fail(delivery_timeout)
            end;
        {ok, Buffer} ->
            Buffer
    end.

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(hauntstack),
    Config.

end_per_suite(_Config) ->
    ok = application:stop(hauntstack),
    ok.
