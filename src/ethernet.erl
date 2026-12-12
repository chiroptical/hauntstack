-module(ethernet).
-moduledoc "Encode and decode Ethernet frames.".

-export([
    options/1,
    encode/4,
    trace_tag/1,
    set_trace_tag/2,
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

-define(MAX_PAYLOAD, 1500).

-type mac() :: <<_:48>>.

-record #options{ether_type = ipv4 :: ether_type:ether_type()}.

-record #frame{
    src_mac :: mac(),
    dest_mac :: mac(),
    ether_type :: ether_type:ether_type(),
    payload :: binary()
}.

-record #checksummed_frame{
    header :: <<_:112>>,
    payload :: binary()
}.

-opaque options() :: #options{}.
-type decode_result(Error) :: {ok, #frame{}} | {error, Error}.

-export_record([options, frame]).

-spec options(ether_type:ether_type()) -> options().
options(EtherType) ->
    #options{ether_type = EtherType}.

-type encode_error() :: mac_invalid_size | too_large_payload.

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

Payloads shorter than 46 bytes are zero-padded before computing the CRC.
The decoded Ethernet payload includes this padding.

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
encode(_, _, Payload, _) when byte_size(Payload) > ?MAX_PAYLOAD ->
    {error, too_large_payload};
encode(SrcNicMac, DestNicMac, Payload, #options{ether_type = Type}) ->
    EtherType = ether_type:encode(Type),
    Header = <<SrcNicMac/binary, DestNicMac/binary, EtherType/binary>>,
    Padding = binary:copy(<<0>>, max(0, 46 - byte_size(Payload))),
    Checksum = erlang:crc32([Header, Payload, Padding]),
    Frame = <<Header/binary, Checksum:32, Payload/binary, Padding/binary>>,
    {ok, frame_trace:encode(none, Frame)}.

-type decode_error() :: invalid_checksum | invalid_ethernet_message.

-spec decode(binary()) -> decode_result(decode_error()).
decode(Msg) ->
    decode_packet(Msg, any).

-spec decode(binary(), ether_type:ether_type()) ->
    decode_result(decode_error() | unexpected_ether_type).
decode(Msg, ExpectedType) ->
    decode_packet(Msg, ether_type:encode(ExpectedType)).

decode_packet(Msg, ExpectedType) ->
    maybe
        {ok, _, Frame} ?= frame_trace:decode(Msg),
        {ok, #checksummed_frame{header = Header, payload = Payload}} ?= parse_frame(Frame),
        <<Src:6/binary, Dest:6/binary, Type:2/binary>> = Header,
        true ?= ExpectedType =:= any orelse ExpectedType =:= Type,
        {ok, EtherType} ?= ether_type:decode(Type),
        {ok, #frame{src_mac = Src, dest_mac = Dest, ether_type = EtherType, payload = Payload}}
    else
        false -> {error, unexpected_ether_type};
        {error, unknown_ether_type} -> {error, invalid_ethernet_message};
        Error -> Error
    end.

parse_frame(<<Header:14/binary, Checksum:32, Payload/binary>>) when
    byte_size(Payload) =< ?MAX_PAYLOAD
->
    case erlang:crc32([Header, Payload]) of
        Checksum ->
            {ok, #checksummed_frame{header = Header, payload = Payload}};
        _ ->
            {error, invalid_checksum}
    end;
parse_frame(_) ->
    {error, invalid_ethernet_message}.

-spec trace_tag(binary()) -> frame_trace:tag().
trace_tag(Msg) ->
    {ok, Tag, _} = frame_trace:decode(Msg),
    Tag.

-spec set_trace_tag(binary(), frame_trace:tag()) -> binary().
set_trace_tag(Msg, Tag) ->
    {ok, _, Frame} = frame_trace:decode(Msg),
    frame_trace:encode(Tag, Frame).
