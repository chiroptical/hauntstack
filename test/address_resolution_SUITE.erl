-module(address_resolution_SUITE).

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
    {ok, Mac} = host:get_mac(Host),
    ?assertEqual(
        address_resolution:request(Mac, <<1:32>>, Target), test_frame:decode_arp(Frame)
    ).

broadcast_request_gets_unicast_reply_from_target(_Config) ->
    {ok, Switch} = multiport_switch:create(3),
    IpA = <<0, 0, 0, 1>>,
    IpB = <<0, 0, 0, 2>>,
    {A, WireA} = connect_node(Switch, IpA),
    {B, WireB} = connect_node(Switch, IpB),
    {C, WireC} = connect_node(Switch, <<0, 0, 0, 3>>),

    {ok, MacA} = host:get_mac(A),
    {ok, ExpectedRequest} = address_resolution:request(MacA, IpA, IpB),
    Ethernet = ethernet:arp(ExpectedRequest),
    Frame = ethernet:encode(Ethernet),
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
    ?assertEqual({ok, ExpectedRequest}, test_frame:decode_arp(Request)),
    {ok, DecodedReply} = test_frame:decode_arp(Reply),
    {ok, ResolvedMac} = host:get_mac(B),
    ?assertEqual(address_resolution:reply(ExpectedRequest, ResolvedMac), {ok, DecodedReply}),
    ?assertEqual({ok, ResolvedMac}, host:lookup_arp(A, IpB)),
    ?assertEqual({ok, [Request]}, host:get_buffer(B)),
    ?assertEqual({ok, [Flooded]}, host:get_buffer(C)).

connect_node(Switch, Ip) ->
    {ok, Host} = host:create(Ip),
    {ok, Wire} = wire:create(),
    {ok, _} = multiport_switch:connect(Switch, Wire),
    {ok, _} = host:connect(Host, Wire),
    {Host, Wire}.
