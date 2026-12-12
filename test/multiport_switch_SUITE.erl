-module(multiport_switch_SUITE).

-include_lib("eunit/include/eunit.hrl").

-export([
    loop/1,
    broadcast/1,
    learning/1
]).

-export([
    all/0,
    init_per_suite/1,
    end_per_suite/1
]).

all() ->
    [
        loop,
        broadcast,
        learning
    ].

loop(_Config) ->
    {ok, Switch} = multiport_switch:create(2),
    {ok, Wire} = wire:create(),
    {ok, Other} = wire:create(),
    ok = multiport_switch:connect(Switch, Wire),
    ok = multiport_switch:connect(Switch, Wire),
    ?assertEqual({error, unable_to_connect_wire}, multiport_switch:connect(Switch, Other)),
    ok = multiport_switch:disconnect(Switch, Wire),
    ok = multiport_switch:connect(Switch, Other),
    ok = multiport_switch:disconnect(Switch, Wire),
    ok = multiport_switch:connect(Switch, Other).

broadcast(_Config) ->
    % Resources
    {ok, WireOnePid} = wire:create(),
    {ok, WireTwoPid} = wire:create(),
    {ok, WireThreePid} = wire:create(),

    {ok, SwitchPid} = multiport_switch:create(3),

    {ok, NicOnePid} = network_interface_card:create(<<0, 0, 0, 1>>),
    {ok, NicTwoPid} = network_interface_card:create(<<0, 0, 0, 2>>),
    {ok, NicThreePid} = network_interface_card:create(<<0, 0, 0, 3>>),

    % Topology
    %% graph LR
    %%     NicOne -->|WireOne| Switch
    %%     Switch -->|WireTwo| NicTwo
    %%     Switch -->|WireThree| NicThree
    ok = multiport_switch:connect(SwitchPid, WireOnePid),
    ok = network_interface_card:connect(NicOnePid, WireOnePid),

    ok = multiport_switch:connect(SwitchPid, WireTwoPid),
    ok = network_interface_card:connect(NicTwoPid, WireTwoPid),

    ok = multiport_switch:connect(SwitchPid, WireThreePid),
    ok = network_interface_card:connect(NicThreePid, WireThreePid),

    % Transmission
    {ok, SrcMac} = network_interface_card:get_mac(NicOnePid),
    {ok, DestMac} = network_interface_card:get_mac(NicTwoPid),
    {ok, Msg} = ethernet:encode(
        SrcMac, DestMac, crypto:strong_rand_bytes(46), ethernet:options(ipv4)
    ),
    ok = network_interface_card:send(NicOnePid, WireOnePid, Msg),

    ok = wait_for:forwarding([WireOnePid], SwitchPid, [WireTwoPid, WireThreePid]),

    % Assertions
    {ok, OneBuffer} = network_interface_card:get_buffer(NicOnePid),
    ?assertEqual([], OneBuffer),
    {ok, TwoBuffer} = network_interface_card:get_buffer(NicTwoPid),
    ?assertEqual([Msg], [ethernet:set_trace_tag(Frame, none) || Frame <- TwoBuffer]),
    {ok, ThreeBuffer} = network_interface_card:get_buffer(NicThreePid),
    ?assertEqual([Msg], [ethernet:set_trace_tag(Frame, none) || Frame <- ThreeBuffer]).

learning(_Config) ->
    % Resources
    {ok, WireOnePid} = wire:create(),
    {ok, WireTwoPid} = wire:create(),
    {ok, WireThreePid} = wire:create(),

    {ok, SwitchPid} = multiport_switch:create(3),

    {ok, NicOnePid} = network_interface_card:create(<<0, 0, 0, 1>>),
    {ok, NicTwoPid} = network_interface_card:create(<<0, 0, 0, 2>>),
    {ok, NicThreePid} = network_interface_card:create(<<0, 0, 0, 3>>),

    % Topology
    %% graph LR
    %%     NicOne -->|WireOne| Switch
    %%     Switch -->|WireTwo| NicTwo
    %%     Switch -->|WireThree| NicThree
    ok = multiport_switch:connect(SwitchPid, WireOnePid),
    ok = network_interface_card:connect(NicOnePid, WireOnePid),

    ok = multiport_switch:connect(SwitchPid, WireTwoPid),
    ok = network_interface_card:connect(NicTwoPid, WireTwoPid),

    ok = multiport_switch:connect(SwitchPid, WireThreePid),
    ok = network_interface_card:connect(NicThreePid, WireThreePid),

    % Transmission
    {ok, SrcMac} = network_interface_card:get_mac(NicOnePid),
    {ok, DestMac} = network_interface_card:get_mac(NicTwoPid),
    {ok, MsgOne} = ethernet:encode(
        SrcMac, DestMac, crypto:strong_rand_bytes(46), ethernet:options(ipv4)
    ),
    {ok, MsgTwo} = ethernet:encode(
        DestMac, SrcMac, crypto:strong_rand_bytes(46), ethernet:options(ipv4)
    ),

    % Source will be saved in the CAM table and then broadcast
    ok = network_interface_card:send(NicOnePid, WireOnePid, MsgOne),
    ok = wait_for:forwarding([WireOnePid], SwitchPid, [WireTwoPid, WireThreePid]),

    % Known destination, no broadcast!
    ok = network_interface_card:send(NicTwoPid, WireTwoPid, MsgTwo),
    ok = wait_for:forwarding([WireTwoPid], SwitchPid, [WireOnePid, WireThreePid]),

    % Assertions
    %% Frame sent from NicTwo directly
    {ok, OneBuffer} = network_interface_card:get_buffer(NicOnePid),
    ?assertEqual([MsgTwo], [ethernet:set_trace_tag(Frame, none) || Frame <- OneBuffer]),

    %% Frame sent from NicOne as broadcast
    {ok, TwoBuffer} = network_interface_card:get_buffer(NicTwoPid),
    ?assertEqual([MsgOne], [ethernet:set_trace_tag(Frame, none) || Frame <- TwoBuffer]),

    %% Frame sent from NicOne as broadcast
    {ok, ThreeBuffer} = network_interface_card:get_buffer(NicThreePid),
    ?assertEqual([MsgOne], [ethernet:set_trace_tag(Frame, none) || Frame <- ThreeBuffer]).

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(hauntstack),
    Config.

end_per_suite(_Config) ->
    ok = application:stop(hauntstack),
    ok.
