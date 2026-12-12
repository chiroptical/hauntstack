-module(address_resolution_SUITE).

-import_record(address_resolution, [arp_packet]).

-import_record(frame_trace, [trace_tag]).

-include_lib("stdlib/include/assert.hrl").

-export([
    all/0,
    init_per_suite/1,
    end_per_suite/1,
    request_while_disconnected/1,
    broadcast_request_gets_unicast_reply_from_target/1
]).

all() ->
    [request_while_disconnected, broadcast_request_gets_unicast_reply_from_target].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(hauntstack),
    Config.

end_per_suite(_Config) ->
    application:stop(hauntstack).

request_while_disconnected(_Config) ->
    {ok, Host} = host:create(<<1:32>>),
    Target = <<2:32>>,
    ok = host:request_address(Host, Target),
    ok = wait_for:dispatch(Host),
    {ok, Wire} = wire:create(),
    {ok, Peer} = host:create(Target),
    {ok, _} = host:connect(Host, Wire),
    {ok, _} = host:connect(Peer, Wire),
    ok = host:request_address(Host, Target),
    ok = wait_for:dispatch(Host),
    ok = wait_for:delivery(Wire),
    {ok, [Frame]} = host:get_buffer(Peer),
    ?assertMatch(
        {ok, #arp_packet{operation = request, target_ip = Target}},
        address_resolution:decode_frame(Frame)
    ).

broadcast_request_gets_unicast_reply_from_target(_Config) ->
    {ok, Switch} = multiport_switch:create(3),
    IpA = <<0, 0, 0, 1>>,
    IpB = <<0, 0, 0, 2>>,
    {A, WireA} = connect_node(Switch, IpA),
    {B, WireB} = connect_node(Switch, IpB),
    {C, WireC} = connect_node(Switch, <<0, 0, 0, 3>>),

    {ok, MacA} = host:get_mac(A),
    {ok, Frame} = address_resolution:request_frame(MacA, IpA, IpB),
    TraceId = 12345,
    Tag = #trace_tag{flags = 1, trace_id = TraceId, parent_id = 1},
    ok = host:send(A, ethernet:set_trace_tag(Frame, Tag)),
    ok = wait_for:dispatch(A),
    wait_for:forwarding([WireA], Switch, [WireB, WireC]),

    {ok, [Request]} = host:get_buffer(B),
    {ok, [Flooded]} = host:get_buffer(C),
    ?assertMatch(#trace_tag{trace_id = TraceId}, ethernet:trace_tag(Request)),
    ?assertEqual(ethernet:decode(Request), ethernet:decode(Flooded)),

    wait_for:forwarding([WireB, WireC], Switch, [WireA, WireB, WireC]),

    {ok, [Reply]} = host:get_buffer(A),
    ?assertMatch(#trace_tag{trace_id = TraceId}, ethernet:trace_tag(Reply)),
    UnknownTargetMac = <<0:48>>,
    ExpectedRequest = #arp_packet{
        operation = request,
        sender_mac = MacA,
        sender_ip = IpA,
        target_mac = UnknownTargetMac,
        target_ip = IpB
    },
    {ok, DecodedRequest} = address_resolution:decode_frame(Request),
    ?assertEqual(ExpectedRequest, DecodedRequest),
    {ok, #arp_packet{
        operation = reply,
        sender_mac = ResolvedMac,
        sender_ip = IpB,
        target_mac = MacA,
        target_ip = IpA
    }} = address_resolution:decode_frame(Reply),
    ?assertEqual({ok, ResolvedMac}, host:lookup_arp(A, IpB)),
    ?assertEqual({ok, ResolvedMac}, host:get_mac(B)),
    ?assertEqual({ok, [Request]}, host:get_buffer(B)),
    ?assertEqual({ok, [Flooded]}, host:get_buffer(C)).

connect_node(Switch, Ip) ->
    {ok, Host} = host:create(Ip),
    {ok, Wire} = wire:create(),
    {ok, _} = multiport_switch:connect(Switch, Wire),
    {ok, _} = host:connect(Host, Wire),
    {Host, Wire}.
