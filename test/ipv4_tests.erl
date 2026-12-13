-module(ipv4_tests).

-include_lib("eunit/include/eunit.hrl").

roundtrip_test() ->
    SrcAddress = <<0:32>>,
    DestAddress = <<1:32>>,
    {ok, Echo} = icmp:request(1, 2, ~"roundtrip?"),
    {ok, Datagram} = ipv4:icmp(SrcAddress, DestAddress, Echo),
    ?assertEqual({ok, Datagram}, ipv4:decode(ipv4:encode(Datagram))),
    #ipv4:unpacked{payload = Message} = ipv4:unpack(Datagram),
    ?assertEqual(icmp:encode(Echo), Message).

independent_payload_decoding_test() ->
    {ok, Datagram} = ipv4:decode(header(4, 5, 20)),
    #ipv4:unpacked{payload = Payload} = ipv4:unpack(Datagram),
    ?assertEqual(<<>>, Payload),
    ?assertEqual({error, invalid_icmp_message}, icmp:decode(Payload)).

invalid_address_test() ->
    {ok, Echo} = icmp:request(1, 2, <<>>),
    ?assertEqual({error, invalid_address}, ipv4:icmp(<<1>>, <<2:32>>, Echo)),
    ?assertEqual({error, invalid_address}, ipv4:icmp(<<1:32>>, <<1>>, Echo)).

datagram_length_test() ->
    {ok, Echo} = icmp:request(1, 2, ~"hello"),
    {ok, Datagram} = ipv4:icmp(<<1:32>>, <<2:32>>, Echo),
    Packet = ipv4:encode(Datagram),
    <<Truncated:32/binary, _>> = Packet,
    ?assertEqual({error, invalid_ipv4_message}, ipv4:decode(Truncated)),
    ?assertEqual({ok, Datagram}, ipv4:decode(<<Packet/binary, 0>>)),
    ?assertEqual({error, invalid_ipv4_message}, ipv4:decode(header(4, 5, 19))).

maximum_length_test() ->
    {ok, Max} = icmp:request(1, 2, <<0:65507/unit:8>>),
    {ok, Datagram} = ipv4:icmp(<<1:32>>, <<2:32>>, Max),
    ?assertEqual(65535, byte_size(ipv4:encode(Datagram))),
    {ok, Large} = icmp:request(1, 2, <<0:65508/unit:8>>),
    ?assertEqual({error, exceeds_maximum_length}, ipv4:icmp(<<1:32>>, <<2:32>>, Large)).

unsupported_protocol_test() ->
    Prefix = <<4:4, 5:4, 0, 20:16, 0:40, 17>>,
    Checksum = internet_checksum:compute(<<Prefix/binary, 0:16, 1:32, 2:32>>),
    ?assertEqual(
        {error, unsupported_protocol}, ipv4:decode(<<Prefix/binary, Checksum/binary, 1:32, 2:32>>)
    ).

header(Version, Ihl, Length) ->
    Prefix = <<Version:4, Ihl:4, 0, Length:16, 0:40, 1:8>>,
    Checksum = internet_checksum:compute(<<Prefix/binary, 0:16, 1:32, 2:32>>),
    <<Prefix/binary, Checksum/binary, 1:32, 2:32>>.

unsupported_header_test() ->
    ?assertEqual({error, invalid_ipv4_message}, ipv4:decode(header(6, 5, 20))),
    ?assertEqual({error, unsupported_header_length}, ipv4:decode(header(4, 4, 20))),
    WithOptions = <<(header(4, 6, 24))/binary, 0:32>>,
    ?assertEqual({error, unsupported_header_length}, ipv4:decode(WithOptions)).
