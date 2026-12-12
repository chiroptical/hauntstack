-module(ethernet_tests).

-import_record(frame_trace, [trace_tag]).

-include_lib("eunit/include/eunit.hrl").

-import_record(ethernet, [frame]).

roundtrip_test() ->
    SrcNicMac = ~"000001",
    DestNicMac = ~"000002",
    Payload = ~"Lorem ipsum dolor sit amet consectetur adipiscing elit quisque faucibus",
    {ok, Frame} = ethernet:encode(
        SrcNicMac, DestNicMac, Payload, ethernet:options(ipv4)
    ),
    Expected =
        {ok, #frame{
            src_mac = SrcNicMac, dest_mac = DestNicMac, ether_type = ipv4, payload = Payload
        }},
    ?assertEqual(Expected, ethernet:decode(Frame)),
    ?assertEqual(Expected, ethernet:decode(Frame, ipv4)).

trace_tag_test() ->
    {ok, Frame} = ethernet:encode(<<1:48>>, <<2:48>>, <<0:12000>>, ethernet:options(ipv4)),
    Tag = #trace_tag{flags = 1, trace_id = 12345, parent_id = 678},
    Tagged = ethernet:set_trace_tag(Frame, Tag),
    ?assertEqual(byte_size(Frame) + 25, byte_size(Tagged)),
    ?assertEqual(Tag, ethernet:trace_tag(Tagged)),
    ?assertEqual(ethernet:decode(Frame), ethernet:decode(Tagged)),
    ?assertEqual(Frame, ethernet:set_trace_tag(Tagged, none)),
    <<Prefix:26/binary, First, Rest/binary>> = Tagged,
    ?assertEqual(
        {error, invalid_checksum}, ethernet:decode(<<Prefix/binary, (First bxor 1), Rest/binary>>)
    ),
    Invalid = {error, invalid_ethernet_message},
    ?assertEqual(Invalid, frame_trace:decode(<<>>)),
    ?assertEqual(Invalid, frame_trace:decode(<<2>>)),
    ?assertEqual(Invalid, frame_trace:decode(<<1, 1>>)),
    ?assertEqual(Invalid, frame_trace:decode(<<1, 1, 0:128, 1:64>>)),
    ?assertEqual(Invalid, frame_trace:decode(<<1, 1, 1:128, 0:64>>)).

trace_tag_bounds_test() ->
    MaxTraceId = (1 bsl 128) - 1,
    MaxParentId = (1 bsl 64) - 1,
    Tag = #trace_tag{flags = 255, trace_id = MaxTraceId, parent_id = MaxParentId},
    Encoded = frame_trace:encode(Tag, ~"frame"),
    ?assertEqual({ok, Tag, ~"frame"}, frame_trace:decode(Encoded)),
    ?assertError(badarg, frame_trace:encode(Tag#trace_tag{trace_id = 0}, <<>>)),
    ?assertError(badarg, frame_trace:encode(Tag#trace_tag{trace_id = MaxTraceId + 1}, <<>>)),
    ?assertError(badarg, frame_trace:encode(Tag#trace_tag{parent_id = 0}, <<>>)),
    ?assertError(badarg, frame_trace:encode(Tag#trace_tag{parent_id = MaxParentId + 1}, <<>>)),
    ?assertError(badarg, frame_trace:encode(Tag#trace_tag{flags = 256}, <<>>)).

oversized_payload_test() ->
    Header = <<1:48, 2:48, 16#0800:16>>,
    Payload = <<0:1501/unit:8>>,
    Checksum = erlang:crc32([Header, Payload]),
    Frame = frame_trace:encode(none, <<Header/binary, Checksum:32, Payload/binary>>),
    ?assertEqual({error, invalid_ethernet_message}, ethernet:decode(Frame)).
