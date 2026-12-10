-module(address_resolution_SUITE).

-include_lib("stdlib/include/assert.hrl").
-include_lib("opentelemetry/include/otel_span.hrl").

-export([
    all/0,
    init_per_suite/1,
    end_per_suite/1,
    traced_exchange/1,
    broadcast_request_gets_unicast_reply_from_target/1
]).

all() ->
    [broadcast_request_gets_unicast_reply_from_target, traced_exchange].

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

    ok = network_interface_card:request_address(A, IpB),
    wait_for:forwarding([WireA], Switch, [WireB, WireC]),

    {ok, [Request]} = network_interface_card:get_buffer(B),
    ?assertEqual({ok, [Request]}, network_interface_card:get_buffer(C)),

    wait_for:forwarding([WireB, WireC], Switch, [WireA, WireB, WireC]),

    {ok, [Reply]} = network_interface_card:get_buffer(A),
    {ok, MacA} = network_interface_card:get_mac(A),
    UnknownTargetMac = <<0:48>>,
    ExpectedRequest = {send, MacA, IpA, UnknownTargetMac, IpB},
    {ok, DecodedRequest} = address_resolution:decode_frame(Request),
    ?assertEqual(ExpectedRequest, DecodedRequest),
    {ok, {recv, ResolvedMac, IpB, MacA, IpA}} = address_resolution:decode_frame(Reply),
    ?assertEqual({ok, ResolvedMac}, network_interface_card:get_mac(B)),
    ?assertEqual({ok, [Request]}, network_interface_card:get_buffer(B)),
    ?assertEqual({ok, [Request]}, network_interface_card:get_buffer(C)).

connect_node(Switch, Ip) ->
    {ok, Nic} = network_interface_card:create(Ip),
    {ok, Wire} = wire:create(),
    ok = multiport_switch:connect(Switch, Wire),
    ok = network_interface_card:connect(Nic, Wire),
    {Nic, Wire}.

traced_exchange(Config) ->
    application:set_env(opentelemetry, processors, [
        {otel_simple_processor, #{exporter => {otel_exporter_pid, self()}}}
    ]),
    {ok, _} = application:ensure_all_started(opentelemetry),
    try
        broadcast_request_gets_unicast_reply_from_target(Config),
        Spans = [
            receive
                {span, S} -> S
            after 3000 -> ct:fail(missing_span)
            end
         || _ <- lists:seq(1, 11)
        ],
        [_TraceId] = lists:usort([S#span.trace_id || S <- Spans]),
        [Root] = [S || S <- Spans, S#span.parent_span_id =:= undefined],
        ?assertEqual(~"frame.send", Root#span.name),
        [Ingress] = children(Root, Spans),
        [Flood] = children(Ingress, Spans),
        ?assert(has_event(Flood, ~"switch.flood")),
        Wires = children(Flood, Spans),
        ?assertEqual([~"wire.deliver", ~"wire.deliver"], [S#span.name || S <- Wires]),
        Nics = lists:append([children(W, Spans) || W <- Wires]),
        ?assertEqual(2, length(Nics)),
        [Target] = [Nic || Nic <- Nics, has_event(Nic, ~"arp.reply.send")],
        [ReturnWire] = children(Target, Spans),
        [Switch] = children(ReturnWire, Spans),
        ?assert(has_event(Switch, ~"switch.unicast")),
        [FinalWire] = children(Switch, Spans),
        [Requester] = children(FinalWire, Spans),
        ?assert(has_event(Requester, ~"arp.reply.receive"))
    after
        application:stop(opentelemetry),
        application:unset_env(opentelemetry, processors)
    end.

children(Parent, Spans) ->
    [S || S <- Spans, S#span.parent_span_id =:= Parent#span.span_id].

has_event(Span, Name) ->
    lists:keymember(Name, #event.name, otel_events:list(Span#span.events)).
