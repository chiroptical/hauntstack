-module(internet_checksum_tests).

-include_lib("eunit/include/eunit.hrl").

% https://en.wikipedia.org/wiki/Internet_checksum#Examples
checksum_test() ->
    Header =
        <<16#45, 16#00, 16#00, 16#73, 16#00, 16#00, 16#40, 16#00, 16#40, 16#11, 16#00, 16#00, 16#c0,
            16#a8, 16#00, 16#01, 16#c0, 16#a8, 16#00, 16#c7>>,
    Checksum = internet_checksum:compute(Header),
    ?assertEqual(<<16#b8, 16#61>>, Checksum).

odd_length_test() ->
    ?assertEqual(<<16#FBFD:16>>, internet_checksum:compute(<<1, 2, 3>>)).
