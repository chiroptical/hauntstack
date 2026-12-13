-module(address_resolution).
-moduledoc """
Ethernet/IPv4 ARP requests and replies.
""".

-record #arp_addresses{
    sender_mac :: ethernet:mac(),
    sender_ip :: ipv4:address(),
    target_mac :: ethernet:mac(),
    target_ip :: ipv4:address()
}.

-record #unpacked{operation :: operation(), addresses :: #arp_addresses{}}.
-export_record([arp_addresses, unpacked]).
-type unpacked() :: #?MODULE:unpacked{}.
-record #arp_packet{operation :: operation(), addresses :: #arp_addresses{}}.

-opaque packet() :: #arp_packet{}.
-type operation() :: request | reply.
-type construction_error() :: invalid_arp_message.

-export_type([
    unpacked/0,
    packet/0,
    construction_error/0,
    decode_error/0,
    operation/0
]).
-export([request/3, reply/2, probe/2, announce/2, encode/1, decode/1]).
-export([unpack/1]).

-spec unpack(packet()) -> unpacked().
unpack(#arp_packet{operation = Operation, addresses = Addresses}) ->
    #unpacked{operation = Operation, addresses = Addresses}.

-spec request(binary(), binary(), binary()) -> {ok, packet()} | {error, construction_error()}.
request(<<_:48>> = Mac, <<_:32>> = Ip, <<_:32>> = Target) ->
    Addresses = #arp_addresses{
        sender_mac = Mac, sender_ip = Ip, target_mac = <<0:48>>, target_ip = Target
    },
    {ok, #arp_packet{operation = request, addresses = Addresses}};
request(_, _, _) ->
    {error, invalid_arp_message}.

-spec reply(packet(), binary()) -> {ok, packet()} | {error, construction_error()}.
reply(#arp_packet{operation = request, addresses = Request}, <<_:48>> = Mac) ->
    #arp_addresses{sender_mac = Sender, sender_ip = Source, target_ip = Ip} = Request,
    Addresses = #arp_addresses{
        sender_mac = Mac, sender_ip = Ip, target_mac = Sender, target_ip = Source
    },
    {ok, #arp_packet{operation = reply, addresses = Addresses}};
reply(_, _) ->
    {error, invalid_arp_message}.

-spec probe(binary(), binary()) -> {ok, packet()} | {error, construction_error()}.
probe(Mac, Target) -> request(Mac, <<0:32>>, Target).

-spec announce(binary(), binary()) -> {ok, packet()} | {error, construction_error()}.
announce(Mac, Ip) -> request(Mac, Ip, Ip).

decode_operation(1) -> {ok, request};
decode_operation(2) -> {ok, reply};
decode_operation(_) -> {error, invalid_arp_message}.

-spec encode(packet()) -> binary().
encode(#arp_packet{operation = Operation, addresses = Addresses}) ->
    #arp_addresses{
        sender_mac = SenderMac,
        sender_ip = SenderIp,
        target_mac = TargetMac,
        target_ip = TargetIp
    } = Addresses,
    Opcode =
        case Operation of
            request -> 1;
            reply -> 2
        end,
    ProtocolType = ether_type:encode(ipv4),
    <<1:16, ProtocolType/binary, 6, 4, Opcode:16, SenderMac/binary, SenderIp/binary,
        TargetMac/binary, TargetIp/binary>>.

-type decode_error() :: invalid_arp_message.

-spec decode(binary()) -> {ok, packet()} | {error, decode_error()}.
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
        Addresses = #arp_addresses{
            sender_mac = SenderMac,
            sender_ip = SenderIp,
            target_mac = TargetMac,
            target_ip = TargetIp
        },
        {ok, #arp_packet{operation = Operation, addresses = Addresses}}
    end;
decode(_) ->
    {error, invalid_arp_message}.
