-module(ipv4).
-moduledoc "Encode and decode IPv4 packets and compute header checksums.".

-export([icmp/3, icmp/4, encode/1, decode/1, unpack/1]).
-export_type([
    unpacked/0, address/0, datagram/0, construction_error/0, decode_error/0
]).

-type construction_error() :: invalid_address | exceeds_maximum_length | too_large_payload.
-type address() :: <<_:32>>.

-record #ipv4_header{
    src_address :: address(),
    dest_address :: address(),
    total_length :: 20..65535,
    protocol :: icmp
}.
-record #unpacked{header :: #ipv4_header{}, payload :: binary()}.
-export_record([ipv4_header, unpacked]).
-type unpacked() :: #?MODULE:unpacked{}.

-record #ipv4_datagram{
    header :: #ipv4_header{},
    payload :: binary()
}.

-opaque datagram() :: #ipv4_datagram{}.

-spec unpack(datagram()) -> unpacked().
unpack(#ipv4_datagram{header = Header, payload = Payload}) ->
    #unpacked{header = Header, payload = Payload}.

-spec icmp(binary(), binary(), icmp:echo()) -> {ok, datagram()} | {error, construction_error()}.
icmp(Src, Dest, Echo) ->
    icmp(Src, Dest, Echo, 65535).

-spec icmp(binary(), binary(), icmp:echo(), pos_integer()) ->
    {ok, datagram()} | {error, construction_error()}.
icmp(<<_:32>> = Src, <<_:32>> = Dest, Echo, Mtu) when is_integer(Mtu), Mtu > 0 ->
    #icmp:unpacked{data = Data} = icmp:unpack(Echo),
    % Fixed IPv4 and ICMP echo headers, followed by the echo data.
    case 20 + 8 + byte_size(Data) of
        Length when Length > 65535 ->
            {error, exceeds_maximum_length};
        Length when Length > Mtu ->
            {error, too_large_payload};
        TotalLength ->
            Header = #ipv4_header{
                src_address = Src, dest_address = Dest, protocol = icmp, total_length = TotalLength
            },
            {ok, #ipv4_datagram{header = Header, payload = icmp:encode(Echo)}}
    end;
icmp(_, _, _, Mtu) when is_integer(Mtu), Mtu > 0 ->
    {error, invalid_address}.

-spec encode(datagram()) -> binary().
-doc """
https://en.wikipedia.org/wiki/IPv4
- maximum IP length of 65,535 bytes

# TODO

- Do we want to allow the Options field? https://en.wikipedia.org/wiki/IPv4#Options
  Account for options in both the total length and the header length.
- TimeToLive hardcoded to 10 probably doesn't make sense
- Protocol is hardcoded to ICMP
""".
encode(#ipv4_datagram{header = Fields, payload = Payload}) ->
    #ipv4_header{
        src_address = SrcAddress,
        dest_address = DestAddress,
        protocol = icmp,
        total_length = TotalLength
    } = Fields,
    % 4 bits, always set to 4
    Version = 4,
    % 4 bits, minimum size is 5, maximum size is 15
    InternetHeaderLength = 5,
    % 6 bits, sometimes used for VOIP
    % https://en.wikipedia.org/wiki/Differentiated_services#Class_Selector
    DifferentiatedServicesCodePoint = 0,
    % 2 bits, end to end notifications of network congestion without dropping packets
    % https://en.wikipedia.org/wiki/Explicit_Congestion_Notification#Operation_of_ECN_with_IP
    ExplicitCongestionNotification = 2#00,
    % 16 bits, identify groups of fragments of a single datagram
    Identification = 0,
    % Flags, 1 bit each
    % always set to zero
    Reserved = 0,
    % can the datagram be fragmented
    DontFragment = 0,
    % set to 1 when there are more fragments to a datagram
    MoreFragments = 0,
    % 13 bits, range 0-8191, first fragment is offset 0
    FragmentOffset = 0,
    % 8 bits, specified in seconds but in practice a "hop counter"
    TimeToLive = 10,
    % 8 bits
    % 1 - Internet Control Message Protocol (ICMP)
    % 2 - Internet Group Management Protocol (IGMP)
    % 6 - Transmission Control Protocol (TCP)
    % 17 - User Datagram Protocol (UDP)
    Protocol = 1,

    % 0-320 bits, padded to multiples of 32 bits
    % Options = 0,

    % First 80 bits of the header
    Header =
        <<Version:4, InternetHeaderLength:4, DifferentiatedServicesCodePoint:6,
            ExplicitCongestionNotification:2, TotalLength:16, Identification:16, Reserved:1,
            DontFragment:1, MoreFragments:1, FragmentOffset:13, TimeToLive:8, Protocol:8>>,

    % Initialize checksum to zero to compute checksum
    HeaderWithoutChecksum =
        <<Header/binary, 0:16, SrcAddress/binary, DestAddress/binary>>,

    % 16 bits, 16-bit ones' complement of the ones' complement sum of all 16-bit words in the header
    Checksum = internet_checksum:compute(HeaderWithoutChecksum),

    <<Header/binary, Checksum:2/binary, SrcAddress/binary, DestAddress/binary, Payload/binary>>.

-type decode_error() ::
    invalid_ipv4_message | invalid_ipv4_checksum | unsupported_header_length | unsupported_protocol.

-spec decode(In :: binary()) -> {ok, datagram()} | {error, decode_error()}.
decode(
    <<4:4, 5:4, Service:8, TotalLength:16, Fields:40, Protocol:8, Checksum:2/binary,
        SrcAddress:4/binary, DestAddress:4/binary, Payload:(TotalLength - 20)/binary,
        _Padding/binary>>
) ->
    HeaderWithoutChecksum =
        <<4:4, 5:4, Service:8, TotalLength:16, Fields:40, Protocol:8, 0:16, SrcAddress/binary,
            DestAddress/binary>>,
    ComputedChecksum = internet_checksum:compute(HeaderWithoutChecksum),
    case ComputedChecksum of
        Checksum when Protocol =:= 1 ->
            Header = #ipv4_header{
                src_address = SrcAddress,
                dest_address = DestAddress,
                protocol = icmp,
                total_length = TotalLength
            },
            {ok, #ipv4_datagram{header = Header, payload = Payload}};
        Checksum ->
            {error, unsupported_protocol};
        _ ->
            {error, invalid_ipv4_checksum}
    end;
decode(<<4:4, Ihl:4, _/binary>>) when Ihl =/= 5 ->
    {error, unsupported_header_length};
decode(_In) ->
    {error, invalid_ipv4_message}.
