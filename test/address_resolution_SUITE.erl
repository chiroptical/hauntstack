-module(address_resolution_SUITE).

-import_record(address_resolution, [arp_packet]).

-import_record(frame_trace, [trace_tag]).

-include_lib("stdlib/include/assert.hrl").

-export([
    all/0,
    init_per_suite/1,
    end_per_suite/1,
    broadcast_request_gets_unicast_reply_from_target/1
]).

all() ->
    [broadcast_request_gets_unicast_reply_from_target].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(hauntstack),
    Config.

end_per_suite(_Config) ->
    application:stop(hauntstack).

broadcast_request_gets_unicast_reply_from_target(_Config) ->
    {ok, Switch} = multiport_switch:create(3),
    IpA = <<0, 0, 0, 1>>,
    IpB = <<0, 0, 0, 2>>,
    {A, WireA} = connect_node(Switch, IpA),
    {B, WireB} = connect_node(Switch, IpB),
    {C, WireC} = connect_node(Switch, <<0, 0, 0, 3>>),

    {ok, MacA} = network_interface_card:get_mac(A),
    {ok, Frame} = address_resolution:request_frame(MacA, IpA, IpB),
    TraceId = 12345,
    Tag = #trace_tag{flags = 1, trace_id = TraceId, parent_id = 1},
    ok = network_interface_card:send(A, ethernet:set_trace_tag(Frame, Tag)),
    ok = wait_for:dispatch(A),
    wait_for:forwarding([WireA], Switch, [WireB, WireC]),

    {ok, [Request]} = network_interface_card:get_buffer(B),
    {ok, [Flooded]} = network_interface_card:get_buffer(C),
    ?assertMatch(#trace_tag{trace_id = TraceId}, ethernet:trace_tag(Request)),
    ?assertEqual(ethernet:decode(Request), ethernet:decode(Flooded)),

    wait_for:forwarding([WireB, WireC], Switch, [WireA, WireB, WireC]),

    {ok, [Reply]} = network_interface_card:get_buffer(A),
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
    ?assertEqual({ok, ResolvedMac}, network_interface_card:get_mac(B)),
    ?assertEqual({ok, [Request]}, network_interface_card:get_buffer(B)),
    ?assertEqual({ok, [Flooded]}, network_interface_card:get_buffer(C)).

connect_node(Switch, Ip) ->
    {ok, Nic} = network_interface_card:create(Ip),
    {ok, Wire} = wire:create(),
    {ok, _} = multiport_switch:connect(Switch, Wire),
    {ok, _} = network_interface_card:connect(Nic, Wire),
    {Nic, Wire}.
