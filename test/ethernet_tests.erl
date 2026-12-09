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
