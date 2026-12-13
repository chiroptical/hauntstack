-module(test_frame).
-export([echo_reply/2, decode_arp/1]).

% A valid frame that won't trigger a response from a receiving host.
-spec echo_reply(ethernet:mac(), ethernet:mac()) -> binary().
echo_reply(Src, Dest) ->
    {ok, Request} = icmp:request(1, 1, <<>>),
    {ok, Datagram} = ipv4:icmp(<<1:32>>, <<2:32>>, icmp:reply(Request)),
    {ok, Frame} = ethernet:ipv4(Src, Dest, Datagram),
    ethernet:encode(Frame).

-spec decode_arp(binary()) ->
    {ok, address_resolution:packet()}
    | {error, address_resolution:decode_error() | ethernet:decode_error()}.
decode_arp(Frame) ->
    maybe
        {ok, Ethernet} ?= ethernet:decode(Frame, address_resolution_protocol),
        #ethernet:unpacked{payload = Payload} = ethernet:unpack(Ethernet),
        address_resolution:decode(Payload)
    end.
