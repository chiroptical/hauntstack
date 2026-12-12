-module(address_resolution).
-moduledoc """
Ethernet/IPv4 ARP requests and replies.
""".

-import_record(ethernet, [frame]).

-record #arp_packet{
    operation :: operation(),
    sender_mac :: ethernet:mac(),
    sender_ip :: ipv4:address(),
    target_mac :: ethernet:mac(),
    target_ip :: ipv4:address()
}.

-export_record([arp_packet]).

-export_type([encode_error/0, decode_error/0, operation/0, decode_result/0]).

-export([
    request_frame/3,
    reply_frame/4,
    decode_frame/1,
    probe/2,
    announce/2,
    encode/5,
    decode/1
]).

request_frame(SenderMac, SenderIp, TargetIp) ->
    % The target MAC is unknown. Deliver the request to every NIC on the link.
    BroadcastMac = <<16#FF, 16#FF, 16#FF, 16#FF, 16#FF, 16#FF>>,
    frame(SenderMac, SenderIp, <<0:48>>, TargetIp, request, BroadcastMac).

reply_frame(SenderMac, SenderIp, TargetMac, TargetIp) ->
    frame(SenderMac, SenderIp, TargetMac, TargetIp, reply, TargetMac).

frame(SenderMac, SenderIp, TargetMac, TargetIp, Operation, DestMac) ->
    maybe
        {ok, Packet} ?= encode(SenderMac, SenderIp, TargetMac, TargetIp, Operation),
        % Pad the 28-byte ARP packet to the 46-byte Ethernet minimum.
        Options = ethernet:options(address_resolution_protocol),
        ethernet:encode(SenderMac, DestMac, <<Packet/binary, 0:144>>, Options)
    end.

decode_frame(Frame) ->
    maybe
        {ok, #frame{payload = Payload}} ?= ethernet:decode(Frame, address_resolution_protocol),
        decode(Payload)
    end.

probe(SrcMacAddr, DestIpAddr) ->
    encode(SrcMacAddr, <<0:32>>, <<0:48>>, DestIpAddr, request).

announce(SrcMacAddr, SrcIpAddr) ->
    encode(SrcMacAddr, SrcIpAddr, <<0:48>>, SrcIpAddr, request).

-type encode_error() :: invalid_arp_message.

-type operation() :: request | reply.

-spec encode_operation(operation()) -> 1 | 2.
-doc """
1 for request, 2 for reply
""".
encode_operation(request) -> 1;
encode_operation(reply) -> 2.

decode_operation(1) -> {ok, request};
decode_operation(2) -> {ok, reply};
decode_operation(_) -> {error, invalid_arp_message}.

-spec encode(
    ethernet:mac(),
    ipv4:address(),
    ethernet:mac(),
    ipv4:address(),
    operation()
) -> {ok, binary()} | {error, encode_error()}.
-doc """
# Future considerations
- mac address with different length? Is this a thing?
- ip address with different length? I think ARP is replaced for IPv6?
""".
encode(
    <<_:6/binary>> = SenderMac,
    <<_:4/binary>> = SenderIp,
    <<_:6/binary>> = TargetMac,
    <<_:4/binary>> = TargetIp,
    Operation
) ->
    Opcode = encode_operation(Operation),
    % You can also write <<16#00, 16#01>>
    % 16#01 is 1 in hexadecimal. Each segment in that two-byte example defaults to 8 bits.
    % 1 is ethernet
    % https://www.iana.org/assignments/arp-parameters lists other Hardware Types
    HardwareType = <<16#01:16>>,
    % The protocol for the intended ARP request
    ProtocolType = ether_type:encode(ipv4),
    % The size of mac addresses for the hardware in bytes
    HardwareLength = byte_size(SenderMac),
    % IPv4 address is 4 bytes
    ProtocolLength = byte_size(SenderIp),
    {ok,
        <<HardwareType/binary, ProtocolType/binary, HardwareLength:8, ProtocolLength:8, Opcode:16,
            SenderMac/binary, SenderIp/binary, TargetMac/binary, TargetIp/binary>>};
encode(_, _, _, _, _) ->
    {error, invalid_arp_message}.

-type decode_error() :: invalid_arp_message.

-type decode_result() :: {ok, #arp_packet{}} | {error, decode_error()}.

-spec decode(binary()) -> decode_result().
decode(
    <<
        % Hardware type (16 bits). Value 1 identifies Ethernet.
        1:16,
        % Protocol type (16 bits). The addresses being resolved are IPv4.
        16#0800:16,
        % Address lengths (one byte each). A MAC occupies 6 bytes and an IPv4 address occupies 4.
        6:8,
        4:8,
        Opcode:16,
        SenderMac:6/binary,
        SenderIp:4/binary,
        TargetMac:6/binary,
        TargetIp:4/binary,
        _Padding/binary
    >>
) ->
    maybe
        {ok, Operation} ?= decode_operation(Opcode),
        {ok, #arp_packet{
            operation = Operation,
            sender_mac = SenderMac,
            sender_ip = SenderIp,
            target_mac = TargetMac,
            target_ip = TargetIp
        }}
    end;
decode(_) ->
    {error, invalid_arp_message}.
