-module(address_resolution_tests).

-import_record(address_resolution, [arp_addresses]).

-include_lib("eunit/include/eunit.hrl").

probe_and_announcement_test() ->
    Mac = <<1:48>>,
    Ip = <<2:32>>,
    {ok, Probe} = address_resolution:probe(Mac, Ip),
    ?assertMatch(
        #address_resolution:unpacked{
            operation = request, addresses = #arp_addresses{sender_ip = <<0:32>>, target_ip = Ip}
        },
        address_resolution:unpack(Probe)
    ),
    {ok, Announcement} = address_resolution:announce(Mac, Ip),
    ?assertMatch(
        #address_resolution:unpacked{
            operation = request, addresses = #arp_addresses{sender_ip = Ip, target_ip = Ip}
        },
        address_resolution:unpack(Announcement)
    ),
    ?assertEqual(
        {ok, Announcement}, address_resolution:decode(address_resolution:encode(Announcement))
    ).

invalid_construction_test() ->
    Error = {error, invalid_arp_message},
    ?assertEqual(Error, address_resolution:request(<<>>, <<1:32>>, <<2:32>>)),
    ?assertEqual(Error, address_resolution:request(<<1:48>>, <<>>, <<2:32>>)),
    ?assertEqual(Error, address_resolution:request(<<1:48>>, <<1:32>>, <<>>)),
    {ok, Request} = address_resolution:request(<<1:48>>, <<1:32>>, <<2:32>>),
    ?assertEqual(Error, address_resolution:reply(Request, <<>>)),
    {ok, Reply} = address_resolution:reply(Request, <<2:48>>),
    ?assertEqual(Error, address_resolution:reply(Reply, <<1:48>>)).

broadcast_request_frame_layout_test() ->
    SenderMac = <<2, 0, 0, 0, 0, 1>>,
    SenderIp = <<192, 0, 2, 1>>,
    TargetIp = <<192, 0, 2, 2>>,
    {ok, Request} = address_resolution:request(SenderMac, SenderIp, TargetIp),
    Ethernet = ethernet:arp(Request),
    Frame = ethernet:encode(Ethernet),
    ?assertEqual({ok, Request}, test_frame:decode_arp(Frame)),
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
    {ok, Request} = address_resolution:request(TargetMac, TargetIp, SenderIp),
    {ok, Reply} = address_resolution:reply(Request, SenderMac),
    Ethernet = ethernet:arp(Reply),
    Frame = ethernet:encode(Ethernet),
    ?assertEqual({ok, Reply}, test_frame:decode_arp(Frame)),
    ?assertMatch(
        <<0, SenderMac:6/binary, TargetMac:6/binary, 16#0806:16, _:32, 1:16, 16#0800:16, 6, 4, 2:16,
            SenderMac:6/binary, SenderIp:4/binary, TargetMac:6/binary, TargetIp:4/binary, 0:144>>,
        Frame
    ).

empty_packet_test() ->
    ?assertEqual({error, invalid_arp_message}, address_resolution:decode(<<>>)).

unsupported_opcode_test() ->
    Packet = <<1:16, 16#0800:16, 6, 4, 3:16, 0:160>>,
    ?assertEqual({error, invalid_arp_message}, address_resolution:decode(Packet)).

invalid_hardware_address_length_test() ->
    Packet = <<1:16, 16#0800:16, 8, 4, 1:16, 0:160>>,
    ?assertEqual({error, invalid_arp_message}, address_resolution:decode(Packet)).
