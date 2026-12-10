-module(ethernet).
-moduledoc "Encode and decode Ethernet frames.".

-export([
    options/1,
    encode/4,
    decode/1,
    decode/2
]).

-export_type([
    encode_error/0,
    decode_error/0,
    decode_result/1,
    options/0,
    mac/0
]).

-type mac() :: <<_:48>>.

-record #options{ether_type = ipv4 :: ether_type:ether_type()}.

-record #frame{
    src_mac :: mac(),
    dest_mac :: mac(),
    ether_type :: ether_type:ether_type(),
    payload :: binary()
}.

-opaque options() :: #options{}.
-type decode_result(Error) :: {ok, #frame{}} | {error, Error}.

-export_record([options, frame]).

-spec options(ether_type:ether_type()) -> options().
options(EtherType) ->
    #options{ether_type = EtherType}.

-type encode_error() :: mac_invalid_size | too_small_payload | too_large_payload.

-spec encode(
    SrcNicMac :: binary(),
    DestNicMac :: binary(),
    Payload :: binary(),
    Options :: options()
) ->
    {ok, binary()} | {error, encode_error()}.
-doc """
Excerpts from https://en.wikipedia.org/wiki/Ethernet_frame#Ethernet_II

EtherType value of 0x0800 indicates that the frame contains an IPv4 datagram,
0x0806 indicates an ARP datagram, and 0x86DD indicates an IPv6 datagram.

Anything below 0x0600 is an 802.3 standard length

# Notes

Technically, this isn't a valid Ethernet II frame because pattern matching on
the Payload is simpler if the CheckSum comes first.

# Learning opportunities

- Why is there a minimum frame size?
- Reimplement `erlang:crc32/1` yourself i.e. https://en.wikipedia.org/wiki/Frame_check_sequence

# Future considerations

- Runt frames?
- Long frames?
- IPv6 and ARP EtherType
- IEEE 802.3 length i.e. < 0x0600
""".
encode(SrcNicMac, _, _, _) when byte_size(SrcNicMac) =/= 6 ->
    {error, mac_invalid_size};
encode(_, DestNicMac, _, _) when byte_size(DestNicMac) =/= 6 ->
    {error, mac_invalid_size};
encode(SrcNicMac, DestNicMac, Payload, #options{ether_type = Type}) ->
    Size = byte_size(Payload),
    case Size of
        Size when Size < 46 -> {error, too_small_payload};
        Size when Size > 1500 -> {error, too_large_payload};
        _ ->
            EtherType = ether_type:encode(Type),
            CheckSum = erlang:crc32(Payload),
            {ok,
                <<SrcNicMac:6/binary, DestNicMac:6/binary, EtherType:2/binary, CheckSum:32,
                    Payload:Size/binary>>}
    end.

-type decode_error() :: invalid_checksum | invalid_ethernet_message.

-spec decode(binary()) -> decode_result(decode_error()).
decode(Msg) ->
    decode_packet(Msg, any).

-spec decode(binary(), ether_type:ether_type()) ->
    decode_result(decode_error() | unexpected_ether_type).
decode(Msg, ExpectedType) ->
    decode_packet(Msg, ether_type:encode(ExpectedType)).

decode_packet(
    <<SrcNicMac:6/binary, DestNicMac:6/binary, EtherType:2/binary, CheckSum:32, Payload/binary>>,
    ExpectedType
) when ExpectedType =:= any; EtherType =:= ExpectedType ->
    ComputedCheckSum = erlang:crc32(Payload),
    case CheckSum of
        ComputedCheckSum ->
            {ok, Type} = ether_type:decode(EtherType),
            {ok, #frame{
                src_mac = SrcNicMac, dest_mac = DestNicMac, ether_type = Type, payload = Payload
            }};
        _ ->
            {error, invalid_checksum}
    end;
decode_packet(<<_:112, _:32, _/binary>>, _) ->
    {error, unexpected_ether_type};
decode_packet(_, _) ->
    {error, invalid_ethernet_message}.
