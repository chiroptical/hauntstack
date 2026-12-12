-module(multiport_switch_SUITE).

-include_lib("eunit/include/eunit.hrl").

-export([
    forget_disconnected_port/1,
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
        forget_disconnected_port,
        loop,
        broadcast,
        learning
    ].

forget_disconnected_port(_Config) ->
    {ok, Switch} = multiport_switch:create(3),
    {A, WireA, MacA, ConnectionA} = connect_nic(Switch, 1),
    {B, WireB, MacB, _} = connect_nic(Switch, 2),
    {C, WireC, MacC, _} = connect_nic(Switch, 3),

    send_frame(A, MacA, MacB),
    ok = wait_for:forwarding([WireA], Switch, [WireB, WireC]),
    {ok, [_]} = network_interface_card:get_buffer(B),
    send_frame(C, MacC, MacA),
    ok = wait_for:forwarding([WireC], Switch, [WireA]),
    {ok, [_]} = network_interface_card:get_buffer(A),

    ok = wire:disconnect(ConnectionA),
    send_frame(B, MacB, MacA),
    ok = wait_for:forwarding([WireB], Switch, [WireC]),
    {ok, [_, _]} = network_interface_card:get_buffer(C),

    {D, WireD, _, _} = connect_nic(Switch, 4),
    send_frame(B, MacB, MacA),
    ok = wait_for:forwarding([WireB], Switch, [WireC, WireD]),
    {ok, [_, _, _]} = network_interface_card:get_buffer(C),
    {ok, [Flooded]} = network_interface_card:get_buffer(D),

    % C's entry must survive A's disconnect.
    send_frame(B, MacB, MacC),
    ok = wait_for:forwarding([WireB], Switch, [WireC, WireD]),
    {ok, [_, _, _, _]} = network_interface_card:get_buffer(C),
    ?assertEqual({ok, [Flooded]}, network_interface_card:get_buffer(D)).

connect_nic(Switch, Ip) ->
    {ok, Nic} = network_interface_card:create(<<Ip:32>>),
    {ok, Wire} = wire:create(),
    {ok, Connection} = multiport_switch:connect(Switch, Wire),
    {ok, _} = network_interface_card:connect(Nic, Wire),
    {ok, Mac} = network_interface_card:get_mac(Nic),
    {Nic, Wire, Mac, Connection}.

send_frame(Nic, Src, Dest) ->
    {ok, Frame} = ethernet:encode(Src, Dest, <<0:368>>, ethernet:options(ipv4)),
    ok = network_interface_card:send(Nic, Frame),
    wait_for:dispatch(Nic).

loop(_Config) ->
    {ok, Switch} = multiport_switch:create(2),
    {ok, Wire} = wire:create(),
    {ok, Other} = wire:create(),
    {ok, Left} = multiport_switch:connect(Switch, Wire),
    {ok, Right} = multiport_switch:connect(Switch, Wire),
    ?assertEqual({error, unable_to_connect_wire}, multiport_switch:connect(Switch, Other)),
    ok = wire:disconnect(Right),
    ?assertEqual({error, wire_not_connected}, wire:disconnect(Right)),
    {ok, _} = multiport_switch:connect(Switch, Other),
    ok = wire:disconnect(Left),
    {ok, _} = multiport_switch:connect(Switch, Other).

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
    {ok, _} = multiport_switch:connect(SwitchPid, WireOnePid),
    {ok, _} = network_interface_card:connect(NicOnePid, WireOnePid),

    {ok, _} = multiport_switch:connect(SwitchPid, WireTwoPid),
    {ok, _} = network_interface_card:connect(NicTwoPid, WireTwoPid),

    {ok, _} = multiport_switch:connect(SwitchPid, WireThreePid),
    {ok, _} = network_interface_card:connect(NicThreePid, WireThreePid),

    % Transmission
    {ok, SrcMac} = network_interface_card:get_mac(NicOnePid),
    DestMac = <<16#FFFFFFFFFFFF:48>>,
    {ok, Msg} = ethernet:encode(
        SrcMac, DestMac, crypto:strong_rand_bytes(46), ethernet:options(ipv4)
    ),
    ok = network_interface_card:send(NicOnePid, Msg),
    ok = wait_for:dispatch(NicOnePid),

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
    {ok, _} = multiport_switch:connect(SwitchPid, WireOnePid),
    {ok, _} = network_interface_card:connect(NicOnePid, WireOnePid),

    {ok, _} = multiport_switch:connect(SwitchPid, WireTwoPid),
    {ok, _} = network_interface_card:connect(NicTwoPid, WireTwoPid),

    {ok, _} = multiport_switch:connect(SwitchPid, WireThreePid),
    {ok, _} = network_interface_card:connect(NicThreePid, WireThreePid),

    % Transmission
    {ok, SrcMac} = network_interface_card:get_mac(NicOnePid),
    {ok, DestMac} = network_interface_card:get_mac(NicTwoPid),
    {ok, MsgOne} = ethernet:encode(
        SrcMac, DestMac, crypto:strong_rand_bytes(46), ethernet:options(ipv4)
    ),
    {ok, MsgTwo} = ethernet:encode(
        DestMac, SrcMac, crypto:strong_rand_bytes(46), ethernet:options(ipv4)
    ),

    % Learn the source and flood the unknown unicast to both other ports.
    ok = network_interface_card:send(NicOnePid, MsgOne),
    ok = wait_for:dispatch(NicOnePid),
    ok = wait_for:forwarding([WireOnePid], SwitchPid, [WireTwoPid, WireThreePid]),

    % Forward the reply only to the learned port.
    ok = network_interface_card:send(NicTwoPid, MsgTwo),
    ok = wait_for:dispatch(NicTwoPid),
    ok = wait_for:forwarding([WireTwoPid], SwitchPid, [WireOnePid, WireThreePid]),

    % Assertions
    %% Frame sent from NicTwo directly
    {ok, OneBuffer} = network_interface_card:get_buffer(NicOnePid),
    ?assertEqual([MsgTwo], [ethernet:set_trace_tag(Frame, none) || Frame <- OneBuffer]),

    %% Unknown unicast flooded from NicOne
    {ok, TwoBuffer} = network_interface_card:get_buffer(NicTwoPid),
    ?assertEqual([MsgOne], [ethernet:set_trace_tag(Frame, none) || Frame <- TwoBuffer]),

    %% Unknown unicast flooded from NicOne
    {ok, ThreeBuffer} = network_interface_card:get_buffer(NicThreePid),
    ?assertEqual([MsgOne], [ethernet:set_trace_tag(Frame, none) || Frame <- ThreeBuffer]).

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(hauntstack),
    Config.

end_per_suite(_Config) ->
    ok = application:stop(hauntstack),
    ok.
