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
            Header = <<SrcNicMac/binary, DestNicMac/binary, EtherType/binary>>,
            {ok, pack(Header, none, Payload)}
    end.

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
        {ok, Header, _, Payload} ?= unpack(Msg),
        <<Src:6/binary, Dest:6/binary, Type:2/binary>> = Header,
        true ?= ExpectedType =:= any orelse ExpectedType =:= Type,
        {ok, EtherType} ?= ether_type:decode(Type),
        {ok, #frame{src_mac = Src, dest_mac = Dest, ether_type = EtherType, payload = Payload}}
    else
        false -> {error, unexpected_ether_type};
        {error, unknown_ether_type} -> {error, invalid_ethernet_message};
        Error -> Error
    end.

-spec trace_tag(binary()) -> frame_trace:tag().
trace_tag(Msg) ->
    case unpack(Msg) of
        {ok, _, Tag, _} -> Tag;
        {error, _} -> none
    end.

%% Wires also accept raw binaries. Only rewrite a valid, checksummed frame.
-spec set_trace_tag(binary(), frame_trace:tag()) -> binary().
set_trace_tag(Msg, Tag) ->
    case unpack(Msg) of
        {ok, _, Tag, _} -> Msg;
        {ok, Header, _, Payload} -> pack(Header, Tag, Payload);
        {error, _} -> Msg
    end.

pack(Header, Tag, Payload) ->
    Body = frame_trace:encode(Tag, Payload),
    <<Header/binary, (erlang:crc32(Body)):32, Body/binary>>.

unpack(<<Header:14/binary, Checksum:32, Body/binary>>) ->
    case erlang:crc32(Body) of
        Checksum ->
            maybe
                {ok, Tag, Payload} ?= frame_trace:decode(Body),
                {ok, Header, Tag, Payload}
            end;
        _ ->
            {error, invalid_checksum}
    end;
unpack(_) ->
    {error, invalid_ethernet_message}.
