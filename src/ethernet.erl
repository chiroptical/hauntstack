-module(ethernet).
-moduledoc "Encode and decode Ethernet frames.".

-import_record(address_resolution, [arp_addresses]).
-import_record(ipv4, [ipv4_header]).

-export([
    mtu/0,
    ipv4/3,
    arp/1,
    encode/1,
    unpack/1,
    trace_tag/1,
    set_trace_tag/2,
    decode/1,
    decode/2
]).

-export_type([
    unpacked/0,
    construction_error/0,
    decode_error/0,
    frame/0,
    mac/0
]).

-type mac() :: <<_:48>>.

-record #ethernet_header{
    src_mac :: mac(),
    dest_mac :: mac(),
    ether_type :: ether_type:ether_type()
}.
-record #unpacked{header :: #ethernet_header{}, payload :: binary()}.
-export_record([ethernet_header, unpacked]).
-type unpacked() :: #?MODULE:unpacked{}.

-record #frame{
    header :: #ethernet_header{},
    payload :: binary()
}.

-record #checksummed_frame{
    header :: <<_:112>>,
    payload :: binary()
}.

-opaque frame() :: #frame{}.
-type construction_error() :: mac_invalid_size | too_large_payload.

-spec mtu() -> pos_integer().
mtu() -> 1500.

minimum_payload() -> 46.

-spec unpack(frame()) -> unpacked().
unpack(#frame{header = Header, payload = Payload}) -> #unpacked{header = Header, payload = Payload}.

-spec ipv4(binary(), binary(), ipv4:datagram()) -> {ok, frame()} | {error, construction_error()}.
ipv4(<<_:48>> = Src, <<_:48>> = Dest, Datagram) ->
    #ipv4:unpacked{header = #ipv4_header{total_length = Length}} = ipv4:unpack(Datagram),
    case Length =< mtu() of
        true -> {ok, frame(Src, Dest, ipv4, ipv4:encode(Datagram))};
        false -> {error, too_large_payload}
    end;
ipv4(_, _, _) ->
    {error, mac_invalid_size}.

-spec arp(address_resolution:packet()) -> frame().
arp(Packet) ->
    #address_resolution:unpacked{
        operation = Operation, addresses = #arp_addresses{sender_mac = Src, target_mac = Target}
    } = address_resolution:unpack(Packet),
    Dest =
        case Operation of
            request -> <<16#FFFFFFFFFFFF:48>>;
            reply -> Target
        end,
    Payload = address_resolution:encode(Packet),
    frame(Src, Dest, address_resolution_protocol, Payload).

frame(Src, Dest, Type, Payload) ->
    Header = #ethernet_header{src_mac = Src, dest_mac = Dest, ether_type = Type},
    case minimum_payload() - byte_size(Payload) of
        N when N > 0 -> #frame{header = Header, payload = <<Payload/binary, 0:N/unit:8>>};
        _ -> #frame{header = Header, payload = Payload}
    end.

-spec encode(frame()) -> binary().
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
""".
encode(#frame{header = Fields, payload = Payload}) ->
    #ethernet_header{src_mac = Src, dest_mac = Dest, ether_type = Type} = Fields,
    EtherType = ether_type:encode(Type),
    Header = <<Src/binary, Dest/binary, EtherType/binary>>,
    Checksum = erlang:crc32([Header, Payload]),
    frame_trace:encode(none, <<Header/binary, Checksum:32, Payload/binary>>).

-type decode_error() :: invalid_checksum | invalid_ethernet_message | unexpected_ether_type.

-spec decode(binary()) -> {ok, frame()} | {error, decode_error()}.
decode(Msg) ->
    decode_packet(Msg, any).

-spec decode(binary(), ether_type:ether_type()) ->
    {ok, frame()} | {error, decode_error()}.
decode(Msg, ExpectedType) ->
    decode_packet(Msg, ether_type:encode(ExpectedType)).

decode_packet(Msg, ExpectedType) ->
    maybe
        {ok, _, Frame} ?= frame_trace:decode(Msg),
        {ok, #checksummed_frame{header = Header, payload = Payload}} ?= parse_frame(Frame),
        <<Src:6/binary, Dest:6/binary, Type:2/binary>> = Header,
        true ?= ExpectedType =:= any orelse ExpectedType =:= Type,
        {ok, EtherType} ?= ether_type:decode(Type),
        Fields = #ethernet_header{src_mac = Src, dest_mac = Dest, ether_type = EtherType},
        {ok, #frame{header = Fields, payload = Payload}}
    else
        false -> {error, unexpected_ether_type};
        {error, unknown_ether_type} -> {error, invalid_ethernet_message};
        Error -> Error
    end.

parse_frame(<<Header:14/binary, Checksum:32, Payload/binary>>) ->
    Size = byte_size(Payload),
    maybe
        true ?= Size >= minimum_payload() andalso Size =< mtu(),
        Checksum ?= erlang:crc32([Header, Payload]),
        {ok, #checksummed_frame{header = Header, payload = Payload}}
    else
        false -> {error, invalid_ethernet_message};
        _ -> {error, invalid_checksum}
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
