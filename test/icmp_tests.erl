-module(icmp_tests).

-include_lib("eunit/include/eunit.hrl").

echo_test() ->
    {ok, Request} = icmp:request(1, 2, <<3>>),
    Message = <<8, 0, 16#F4FC:16, 1:16, 2:16, 3>>,
    ?assertEqual({ok, Message}, icmp:encode(Request)),
    ?assertEqual({ok, Request}, icmp:decode(Message)),
    Reply = icmp:reply(Request),
    ReplyMessage = <<0, 0, 16#FCFC:16, 1:16, 2:16, 3>>,
    ?assertEqual({ok, ReplyMessage}, icmp:encode(Reply)),
    ?assertEqual({ok, Reply}, icmp:decode(ReplyMessage)),
    ?assertEqual({error, invalid_checksum}, icmp:decode(<<8, 0, 16#F4FC:16, 1:16, 2:16, 4>>)).

echo_bounds_test() ->
    {ok, Request} = icmp:request(65535, 0, <<>>),
    {ok, Message} = icmp:encode(Request),
    ?assertEqual({ok, Request}, icmp:decode(Message)),
    ?assertEqual({error, invalid_identifier}, icmp:request(65536, 0, <<>>)),
    ?assertEqual({error, invalid_sequence_number}, icmp:request(0, -1, <<>>)),
    ?assertEqual({error, invalid_data}, icmp:request(0, 0, [])),
    {request, Fields} = Request,
    ?assertEqual({error, invalid_operation}, icmp:encode({unknown, Fields})).

invalid_message_test() ->
    ?assertEqual({error, invalid_icmp_message}, icmp:decode(<<8, 0, 0>>)),
    % A valid checksum alone cannot make a truncated body an echo.
    ?assertEqual({error, invalid_echo}, icmp:decode(<<8, 0, 16#F7FF:16>>)),
    ?assertEqual({error, invalid_echo}, icmp:decode(<<3, 0, 16#FCFF:16, 0:32>>)),
    % Checksum parsing precedes interpretation of the nonzero code.
    ?assertEqual({error, invalid_checksum}, icmp:decode(<<8, 1, 0:16, 0:32>>)),
    ?assertEqual({error, invalid_echo}, icmp:decode(<<8, 1, 16#F7FE:16, 0:32>>)).
