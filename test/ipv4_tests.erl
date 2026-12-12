-module(ipv4_tests).

-import_record(ipv4, [ipv4_datagram]).

-include_lib("eunit/include/eunit.hrl").

roundtrip_test() ->
    SrcAddress = <<0:32>>,
    DestAddress = <<1:32>>,
    Payload = ~"roundtrip?",
    {ok, Packet} = ipv4:encode(SrcAddress, DestAddress, Payload),
    Expected = #ipv4_datagram{
        src_address = SrcAddress, dest_address = DestAddress, protocol = icmp, payload = Payload
    },
    ?assertEqual({ok, Expected}, ipv4:decode(Packet)).

datagram_length_test() ->
    {ok, <<Header:20/binary, "hello">> = Packet} = ipv4:encode(<<1:32>>, <<2:32>>, ~"hello"),
    ?assertEqual({error, invalid_ipv4_message}, ipv4:decode(<<Header/binary, "hell">>)),
    Expected = #ipv4_datagram{
        src_address = <<1:32>>, dest_address = <<2:32>>, protocol = icmp, payload = ~"hello"
    },
    ?assertEqual({ok, Expected}, ipv4:decode(<<Packet/binary, 0>>)),
    ?assertEqual({error, invalid_ipv4_message}, ipv4:decode(header(4, 5, 19))).

header(Version, Ihl, Length) ->
    Prefix = <<Version:4, Ihl:4, 0, Length:16, 0:40, 1:8>>,
    Checksum = internet_checksum:compute(<<Prefix/binary, 0:16, 1:32, 2:32>>),
    <<Prefix/binary, Checksum/binary, 1:32, 2:32>>.

unsupported_header_test() ->
    ?assertEqual({error, invalid_ipv4_message}, ipv4:decode(header(6, 5, 20))),
    ?assertEqual({error, unsupported_header_length}, ipv4:decode(header(4, 4, 20))),
    WithOptions = <<(header(4, 6, 24))/binary, 0:32>>,
    ?assertEqual({error, unsupported_header_length}, ipv4:decode(WithOptions)).
