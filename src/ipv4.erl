-module(ipv4).
-moduledoc "Encode and decode IPv4 packets and compute header checksums.".

-export([
    encode/3,
    decode/1,
    checksum/1
]).

-type encode_error() :: exceeds_maximum_length.

-export_type([
    encode_error/0,
    decode_error/0,
    decode_result/0,
    address/0
]).

-type address() :: <<_:32>>.

-record #ipv4_datagram{
    src_address :: address(),
    dest_address :: address(),
    payload :: binary()
}.

-export_record([ipv4_datagram]).

-spec encode(SrcAddress :: address(), DestAddress :: address(), Payload :: binary()) ->
    {ok, binary()} | {error, encode_error()}.
-doc """
https://en.wikipedia.org/wiki/IPv4
- maximum IP length of 65,535 bytes

# TODO

- Do we want to allow the Options field? https://en.wikipedia.org/wiki/IPv4#Options
  Requires change to guard `> 65515` (65535 - 20 = 65515), compute proper
  InternetHeaderLength
- TimeToLive hardcoded to 10 probably doesn't make sense
- Protocol is hardcoded to ICMP
""".
encode(_, _, Payload) when byte_size(Payload) > 65515 ->
    % TODO: If we allow options, `> 65515` is no longer correct
    {error, exceeds_maximum_length};
encode(SrcAddress, DestAddress, Payload) ->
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

    % 16 bits
    TotalLength = InternetHeaderLength * 4 + byte_size(Payload),

    % First 80 bits of the header
    Header =
        <<Version:4, InternetHeaderLength:4, DifferentiatedServicesCodePoint:6,
            ExplicitCongestionNotification:2, TotalLength:16, Identification:16, Reserved:1,
            DontFragment:1, MoreFragments:1, FragmentOffset:13, TimeToLive:8, Protocol:8>>,

    % Initialize checksum to zero to compute checksum
    HeaderWithoutChecksum =
        <<Header/binary, 0:16, SrcAddress/binary, DestAddress/binary>>,

    % 16 bits, 16-bit ones' complement of the ones' complement sum of all 16-bit words in the header
    Checksum = checksum(HeaderWithoutChecksum),

    Packet =
        <<Header/binary, Checksum:2/binary, SrcAddress/binary, DestAddress/binary, Payload/binary>>,
    {ok, Packet}.

-type decode_error() :: invalid_ipv4_message | invalid_ipv4_checksum | unsupported_header_length.

-type decode_result() :: {ok, #ipv4_datagram{}} | {error, decode_error()}.

-spec decode(In :: binary()) -> decode_result().
decode(
    <<4:4, 5:4, Service:8, TotalLength:16, Fields:48, Checksum:2/binary, SrcAddress:4/binary,
        DestAddress:4/binary, Payload:(TotalLength - 20)/binary, _Padding/binary>>
) ->
    HeaderWithoutChecksum =
        <<4:4, 5:4, Service:8, TotalLength:16, Fields:48, 0:16, SrcAddress/binary,
            DestAddress/binary>>,
    ComputedChecksum = checksum(HeaderWithoutChecksum),
    case ComputedChecksum of
        Checksum ->
            {ok, #ipv4_datagram{
                src_address = SrcAddress, dest_address = DestAddress, payload = Payload
            }};
        _ ->
            {error, invalid_ipv4_checksum}
    end;
decode(<<4:4, Ihl:4, _/binary>>) when Ihl =/= 5 ->
    {error, unsupported_header_length};
decode(_In) ->
    {error, invalid_ipv4_message}.

-spec checksum(Header :: binary()) -> <<_:16>>.
checksum(Header) ->
    % draw 16 bit chunks from the Header and sum them
    WordBytes = byte_size(Header) - byte_size(Header) rem 2,
    <<Words:WordBytes/binary, _/binary>> = Header,
    Sum = lists:sum([W || <<W:16>> <:= Words]),
    Result = fold(bnot fold(Sum) band 16#FFFF),
    <<Result:16>>.

fold(N) when N > 16#FFFF ->
    fold((N band 16#FFFF) + (N bsr 16));
fold(N) ->
    N.
