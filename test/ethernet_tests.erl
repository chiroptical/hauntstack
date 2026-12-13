-module(ethernet_tests).

-import_record(frame_trace, [trace_tag]).

-include_lib("eunit/include/eunit.hrl").

roundtrip_test() ->
    {ok, Echo} = icmp:request(1, 2, <<>>),
    {ok, Datagram} = ipv4:icmp(<<1:32>>, <<2:32>>, Echo),
    {ok, Frame} = ethernet:ipv4(<<1:48>>, <<2:48>>, Datagram),
    Encoded = ethernet:encode(Frame),
    ?assertEqual({ok, Frame}, ethernet:decode(Encoded)),
    ?assertEqual({ok, Frame}, ethernet:decode(Encoded, ipv4)),
    #ethernet:unpacked{payload = Packet} = ethernet:unpack(Frame),
    ?assertEqual({ok, Datagram}, ipv4:decode(Packet)).

unexpected_ether_type_test() ->
    Encoded = test_frame:echo_reply(<<1:48>>, <<2:48>>),
    ?assertEqual(
        {error, unexpected_ether_type}, ethernet:decode(Encoded, address_resolution_protocol)
    ).

invalid_mac_test() ->
    {ok, Echo} = icmp:request(1, 2, <<>>),
    {ok, Datagram} = ipv4:icmp(<<1:32>>, <<2:32>>, Echo),
    ?assertEqual({error, mac_invalid_size}, ethernet:ipv4(<<>>, <<2:48>>, Datagram)),
    ?assertEqual({error, mac_invalid_size}, ethernet:ipv4(<<1:48>>, <<>>, Datagram)).

maximum_payload_test() ->
    {ok, Echo} = icmp:request(1, 2, <<0:1472/unit:8>>),
    {ok, Datagram} = ipv4:icmp(<<1:32>>, <<2:32>>, Echo),
    {ok, Ethernet} = ethernet:ipv4(<<1:48>>, <<2:48>>, Datagram),
    #ethernet:unpacked{payload = Payload} = ethernet:unpack(Ethernet),
    ?assertEqual(1500, byte_size(Payload)),
    ?assertEqual({ok, Ethernet}, ethernet:decode(ethernet:encode(Ethernet))).

trace_tag_test() ->
    Frame = test_frame:echo_reply(<<1:48>>, <<2:48>>),
    Tag = #trace_tag{flags = 1, trace_id = 12345, parent_id = 678},
    Tagged = ethernet:set_trace_tag(Frame, Tag),
    ?assertEqual(byte_size(Frame) + 25, byte_size(Tagged)),
    ?assertEqual(Tag, ethernet:trace_tag(Tagged)),
    ?assertEqual(ethernet:decode(Frame), ethernet:decode(Tagged)),
    ?assertEqual(Frame, ethernet:set_trace_tag(Tagged, none)),
    <<Prefix:26/binary, First, Rest/binary>> = Tagged,
    ?assertEqual(
        {error, invalid_checksum}, ethernet:decode(<<Prefix/binary, (First bxor 1), Rest/binary>>)
    ).

invalid_trace_prefix_test() ->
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

undersized_payload_test() ->
    Header = <<1:48, 2:48, 16#0800:16>>,
    Payload = <<0:45/unit:8>>,
    Checksum = erlang:crc32([Header, Payload]),
    Frame = frame_trace:encode(none, <<Header/binary, Checksum:32, Payload/binary>>),
    ?assertEqual({error, invalid_ethernet_message}, ethernet:decode(Frame)).

oversized_datagram_test() ->
    {ok, Echo} = icmp:request(1, 2, <<0:1473/unit:8>>),
    {ok, Datagram} = ipv4:icmp(<<1:32>>, <<2:32>>, Echo),
    ?assertEqual({error, too_large_payload}, ethernet:ipv4(<<1:48>>, <<2:48>>, Datagram)).

oversized_payload_test() ->
    Header = <<1:48, 2:48, 16#0800:16>>,
    Payload = <<0:1501/unit:8>>,
    Checksum = erlang:crc32([Header, Payload]),
    Frame = frame_trace:encode(none, <<Header/binary, Checksum:32, Payload/binary>>),
    ?assertEqual({error, invalid_ethernet_message}, ethernet:decode(Frame)).
