-module(icmp_tests).

-import_record(icmp, [echo]).
-include_lib("eunit/include/eunit.hrl").

echo_test() ->
    Request = icmp:request(1, 2, <<3>>),
    Message = <<8, 0, 16#F4FC:16, 1:16, 2:16, 3>>,
    ?assertEqual(Message, icmp:encode(Request)),
    ?assertEqual({ok, Request}, icmp:decode(Message)),
    Reply = icmp:reply(Request),
    ?assertEqual(Request#echo{operation = reply}, Reply),
    ?assertEqual({ok, Reply}, icmp:decode(icmp:encode(Reply))),
    ?assertEqual({error, invalid_checksum}, icmp:decode(<<8, 0, 16#F4FC:16, 1:16, 2:16, 4>>)).

echo_bounds_test() ->
    Request = icmp:request(65535, 0, <<>>),
    ?assertEqual({ok, Request}, icmp:decode(icmp:encode(Request))),
    ?assertError(badarg, icmp:encode(Request#echo{identifier = 65536})),
    ?assertError(badarg, icmp:encode(Request#echo{sequence_number = -1})).
