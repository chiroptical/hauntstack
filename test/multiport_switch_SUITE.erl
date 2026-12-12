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
    {A, WireA, MacA, ConnectionA} = connect_host(Switch, 1),
    {B, WireB, MacB, _} = connect_host(Switch, 2),
    {C, WireC, MacC, _} = connect_host(Switch, 3),

    send_frame(A, MacA, MacB),
    ok = wait_for:forwarding([WireA], Switch, [WireB, WireC]),
    {ok, [_]} = host:get_buffer(B),
    send_frame(C, MacC, MacA),
    ok = wait_for:forwarding([WireC], Switch, [WireA]),
    {ok, [_]} = host:get_buffer(A),

    ok = wire:disconnect(ConnectionA),
    send_frame(B, MacB, MacA),
    ok = wait_for:forwarding([WireB], Switch, [WireC]),
    {ok, [_, _]} = host:get_buffer(C),

    {D, WireD, _, _} = connect_host(Switch, 4),
    send_frame(B, MacB, MacA),
    ok = wait_for:forwarding([WireB], Switch, [WireC, WireD]),
    {ok, [_, _, _]} = host:get_buffer(C),
    {ok, [Flooded]} = host:get_buffer(D),

    % C's entry must survive A's disconnect.
    send_frame(B, MacB, MacC),
    ok = wait_for:forwarding([WireB], Switch, [WireC, WireD]),
    {ok, [_, _, _, _]} = host:get_buffer(C),
    ?assertEqual({ok, [Flooded]}, host:get_buffer(D)).

connect_host(Switch, Ip) ->
    {ok, Host} = host:create(<<Ip:32>>),
    {ok, Wire} = wire:create(),
    {ok, Connection} = multiport_switch:connect(Switch, Wire),
    {ok, _} = host:connect(Host, Wire),
    {ok, Mac} = host:get_mac(Host),
    {Host, Wire, Mac, Connection}.

send_frame(Host, Src, Dest) ->
    {ok, Frame} = ethernet:encode(Src, Dest, <<0:368>>, ethernet:options(ipv4)),
    ok = host:send(Host, Frame),
    wait_for:dispatch(Host).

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

    {ok, HostOnePid} = host:create(<<0, 0, 0, 1>>),
    {ok, HostTwoPid} = host:create(<<0, 0, 0, 2>>),
    {ok, HostThreePid} = host:create(<<0, 0, 0, 3>>),

    % Topology
    %% graph LR
    %%     HostOne -->|WireOne| Switch
    %%     Switch -->|WireTwo| HostTwo
    %%     Switch -->|WireThree| HostThree
    {ok, _} = multiport_switch:connect(SwitchPid, WireOnePid),
    {ok, _} = host:connect(HostOnePid, WireOnePid),

    {ok, _} = multiport_switch:connect(SwitchPid, WireTwoPid),
    {ok, _} = host:connect(HostTwoPid, WireTwoPid),

    {ok, _} = multiport_switch:connect(SwitchPid, WireThreePid),
    {ok, _} = host:connect(HostThreePid, WireThreePid),

    % Transmission
    {ok, SrcMac} = host:get_mac(HostOnePid),
    DestMac = <<16#FFFFFFFFFFFF:48>>,
    {ok, Msg} = ethernet:encode(
        SrcMac, DestMac, crypto:strong_rand_bytes(46), ethernet:options(ipv4)
    ),
    ok = host:send(HostOnePid, Msg),
    ok = wait_for:dispatch(HostOnePid),

    ok = wait_for:forwarding([WireOnePid], SwitchPid, [WireTwoPid, WireThreePid]),

    % Assertions
    {ok, OneBuffer} = host:get_buffer(HostOnePid),
    ?assertEqual([], OneBuffer),
    {ok, TwoBuffer} = host:get_buffer(HostTwoPid),
    ?assertEqual([Msg], [ethernet:set_trace_tag(Frame, none) || Frame <- TwoBuffer]),
    {ok, ThreeBuffer} = host:get_buffer(HostThreePid),
    ?assertEqual([Msg], [ethernet:set_trace_tag(Frame, none) || Frame <- ThreeBuffer]).

learning(_Config) ->
    % Resources
    {ok, WireOnePid} = wire:create(),
    {ok, WireTwoPid} = wire:create(),
    {ok, WireThreePid} = wire:create(),

    {ok, SwitchPid} = multiport_switch:create(3),

    {ok, HostOnePid} = host:create(<<0, 0, 0, 1>>),
    {ok, HostTwoPid} = host:create(<<0, 0, 0, 2>>),
    {ok, HostThreePid} = host:create(<<0, 0, 0, 3>>),

    % Topology
    %% graph LR
    %%     HostOne -->|WireOne| Switch
    %%     Switch -->|WireTwo| HostTwo
    %%     Switch -->|WireThree| HostThree
    {ok, _} = multiport_switch:connect(SwitchPid, WireOnePid),
    {ok, _} = host:connect(HostOnePid, WireOnePid),

    {ok, _} = multiport_switch:connect(SwitchPid, WireTwoPid),
    {ok, _} = host:connect(HostTwoPid, WireTwoPid),

    {ok, _} = multiport_switch:connect(SwitchPid, WireThreePid),
    {ok, _} = host:connect(HostThreePid, WireThreePid),

    % Transmission
    {ok, SrcMac} = host:get_mac(HostOnePid),
    {ok, DestMac} = host:get_mac(HostTwoPid),
    {ok, MsgOne} = ethernet:encode(
        SrcMac, DestMac, crypto:strong_rand_bytes(46), ethernet:options(ipv4)
    ),
    {ok, MsgTwo} = ethernet:encode(
        DestMac, SrcMac, crypto:strong_rand_bytes(46), ethernet:options(ipv4)
    ),

    % Learn the source and flood the unknown unicast to both other ports.
    ok = host:send(HostOnePid, MsgOne),
    ok = wait_for:dispatch(HostOnePid),
    ok = wait_for:forwarding([WireOnePid], SwitchPid, [WireTwoPid, WireThreePid]),

    % Forward the reply only to the learned port.
    ok = host:send(HostTwoPid, MsgTwo),
    ok = wait_for:dispatch(HostTwoPid),
    ok = wait_for:forwarding([WireTwoPid], SwitchPid, [WireOnePid, WireThreePid]),

    % Assertions
    %% Frame sent from HostTwo directly
    {ok, OneBuffer} = host:get_buffer(HostOnePid),
    ?assertEqual([MsgTwo], [ethernet:set_trace_tag(Frame, none) || Frame <- OneBuffer]),

    %% Unknown unicast flooded from HostOne
    {ok, TwoBuffer} = host:get_buffer(HostTwoPid),
    ?assertEqual([MsgOne], [ethernet:set_trace_tag(Frame, none) || Frame <- TwoBuffer]),

    %% Unknown unicast flooded from HostOne
    {ok, ThreeBuffer} = host:get_buffer(HostThreePid),
    ?assertEqual([MsgOne], [ethernet:set_trace_tag(Frame, none) || Frame <- ThreeBuffer]).

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(hauntstack),
    Config.

end_per_suite(_Config) ->
    ok = application:stop(hauntstack),
    ok.
