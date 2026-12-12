-module(internet_checksum).
-moduledoc "Internet checksum for IPv4 headers and ICMP messages.".

-export([compute/1]).

-spec compute(binary()) -> <<_:16>>.
compute(Bytes) ->
    Sum = sum(Bytes, 0),
    <<(bnot Sum):16>>.

sum(<<Word:16, Rest/binary>>, Acc) ->
    sum(Rest, Acc + Word);
sum(<<Last>>, Acc) ->
    sum(<<Last, 0>>, Acc);
sum(~"", Acc) when Acc > 16#FFFF ->
    sum(~"", (Acc band 16#FFFF) + (Acc bsr 16));
sum(~"", Acc) ->
    Acc.
