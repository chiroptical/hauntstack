-module(address_resolution_tests).

-import_record(address_resolution, [arp_packet]).

-include_lib("eunit/include/eunit.hrl").

roundtrip_test() ->
    SrcNicMac = <<2, 0, 0, 0, 0, 1>>,
    SrcIpAddr = <<192, 0, 2, 1>>,
    DestNicMac = <<2, 0, 0, 0, 0, 2>>,
    DestIpAddr = <<192, 0, 2, 2>>,
    {ok, Encoded} = address_resolution:encode(
        SrcNicMac, SrcIpAddr, DestNicMac, DestIpAddr, request
    ),
    Result = address_resolution:decode(Encoded),
    ?assertEqual(
        Result,
        {ok, #arp_packet{
            operation = request,
            sender_mac = SrcNicMac,
            sender_ip = SrcIpAddr,
            target_mac = DestNicMac,
            target_ip = DestIpAddr
        }}
    ).

request_frame_roundtrip_test() ->
    SenderMac = <<2, 0, 0, 0, 0, 1>>,
    SenderIp = <<192, 0, 2, 1>>,
    TargetIp = <<192, 0, 2, 2>>,
    {ok, Frame} = address_resolution:request_frame(SenderMac, SenderIp, TargetIp),
    Result = address_resolution:decode_frame(Frame),
    ?assertEqual(
        {ok, #arp_packet{
            operation = request,
            sender_mac = SenderMac,
            sender_ip = SenderIp,
            target_mac = <<0:48>>,
            target_ip = TargetIp
        }},
        Result
    ).

reply_frame_roundtrip_test() ->
    SenderMac = <<2, 0, 0, 0, 0, 2>>,
    SenderIp = <<192, 0, 2, 2>>,
    TargetMac = <<2, 0, 0, 0, 0, 1>>,
    TargetIp = <<192, 0, 2, 1>>,
    {ok, Frame} = address_resolution:reply_frame(SenderMac, SenderIp, TargetMac, TargetIp),
    Result = address_resolution:decode_frame(Frame),
    ?assertEqual(
        {ok, #arp_packet{
            operation = reply,
            sender_mac = SenderMac,
            sender_ip = SenderIp,
            target_mac = TargetMac,
            target_ip = TargetIp
        }},
        Result
    ).

broadcast_request_frame_layout_test() ->
    SenderMac = <<2, 0, 0, 0, 0, 1>>,
    SenderIp = <<192, 0, 2, 1>>,
    TargetIp = <<192, 0, 2, 2>>,
    {ok, Frame} = address_resolution:request_frame(SenderMac, SenderIp, TargetIp),
    ?assertMatch(
        <<0, SenderMac:6/binary, 16#FFFFFFFFFFFF:48, 16#0806:16, _:32, 1:16, 16#0800:16, 6, 4, 1:16,
            SenderMac:6/binary, SenderIp:4/binary, 0:48, TargetIp:4/binary, 0:144>>,
        Frame
    ).

unicast_reply_frame_layout_test() ->
    SenderMac = <<2, 0, 0, 0, 0, 2>>,
    TargetMac = <<2, 0, 0, 0, 0, 1>>,
    SenderIp = <<192, 0, 2, 2>>,
    TargetIp = <<192, 0, 2, 1>>,
    {ok, Frame} = address_resolution:reply_frame(SenderMac, SenderIp, TargetMac, TargetIp),
    ?assertMatch(
        <<0, SenderMac:6/binary, TargetMac:6/binary, 16#0806:16, _:32, 1:16, 16#0800:16, 6, 4, 2:16,
            SenderMac:6/binary, SenderIp:4/binary, TargetMac:6/binary, TargetIp:4/binary, 0:144>>,
        Frame
    ).

reject_ipv4_ether_type_test() ->
    {ok, Packet} = address_resolution:probe(<<1:48>>, <<192, 0, 2, 1>>),
    {ok, Frame} = ethernet:encode(
        <<1:48>>,
        <<16#FFFFFFFFFFFF:48>>,
        <<Packet/binary, 0:144>>,
        ethernet:options(ipv4)
    ),
    ?assertEqual({error, unexpected_ether_type}, address_resolution:decode_frame(Frame)).

empty_packet_test() ->
    ?assertEqual({error, invalid_arp_message}, address_resolution:decode(<<>>)).

unsupported_opcode_test() ->
    Packet = <<1:16, 16#0800:16, 6, 4, 3:16, 0:160>>,
    ?assertEqual({error, invalid_arp_message}, address_resolution:decode(Packet)).

invalid_hardware_address_length_test() ->
    Packet = <<1:16, 16#0800:16, 8, 4, 1:16, 0:160>>,
    ?assertEqual({error, invalid_arp_message}, address_resolution:decode(Packet)).
