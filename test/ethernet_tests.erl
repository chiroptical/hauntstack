-module(ethernet_tests).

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
    Tag = {1, 12345, 678},
    Tagged = ethernet:set_trace_tag(Frame, Tag),
    ?assertEqual(byte_size(Frame) + 25, byte_size(Tagged)),
    ?assertEqual(Tag, ethernet:trace_tag(Tagged)),
    ?assertEqual(ethernet:decode(Frame), ethernet:decode(Tagged)),
    ?assertEqual(Frame, ethernet:set_trace_tag(Tagged, none)),
    <<Prefix:26/binary, First, Rest/binary>> = Tagged,
    ?assertEqual(
        {error, invalid_checksum}, ethernet:decode(<<Prefix/binary, (First bxor 1), Rest/binary>>)
    ),
    lists:foreach(
        fun(Bad) ->
            ?assertEqual({error, invalid_ethernet_message}, frame_trace:decode(Bad))
        end,
        [<<>>, <<2>>, <<1, 1>>, <<1, 1, 0:128, 1:64>>, <<1, 1, 1:128, 0:64>>]
    ).
