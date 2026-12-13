-module(host).
-moduledoc "An IPv4 host with a single Ethernet interface and a local ARP cache.".
-behavior(network_endpoint).

-import_record(ethernet, [ethernet_header]).
-import_record(ipv4, [ipv4_header]).
-import_record(icmp, [echo_header]).
-import_record(address_resolution, [arp_addresses]).

-export([create/1, get_mac/1, get_buffer/1, request_address/2, lookup_arp/2, send_echo_request/3]).
-export([connect/2, send/2, start_link/1]).
-export([
    init/1,
    handle_connect/2,
    handle_disconnect/2,
    handle_link_down/2,
    handle_command/2,
    handle_query/2,
    handle_frame/3
]).
-export_type([state/0, command/0, query/0]).

-record #state{
    ip :: ipv4:address(),
    buffer = [] :: [binary()],
    mac :: ethernet:mac(),
    link = down :: down | {up, wire:connection()},
    pending_datagrams = #{} :: #{ipv4:address() => [ipv4:datagram()]},
    arp_cache = #{} :: #{ipv4:address() => ethernet:mac()}
}.

-opaque state() :: #state{}.

-spec create(ipv4:address()) -> supervisor:startchild_ret().
create(<<_:32>> = Ip) ->
    supervisor:start_child(host_sup, [Ip]).

-spec start_link(ipv4:address()) -> gen_server:start_ret().
start_link(Ip) ->
    network_endpoint:start_link(?MODULE, Ip).

-spec connect(pid(), pid()) ->
    {ok, wire:connection()} | {error, wire_fully_connected | unable_to_connect_wire}.
connect(Endpoint, Wire) ->
    wire:connect(Endpoint, Wire).

-spec send(pid(), binary()) -> ok.
send(Endpoint, Frame) when is_binary(Frame) ->
    network_endpoint:command(Endpoint, {send, Frame}).

-spec get_mac(pid()) -> {ok, ethernet:mac()}.
get_mac(Endpoint) ->
    network_endpoint:query(Endpoint, get_mac).

-spec get_buffer(pid()) -> {ok, [binary()]}.
get_buffer(Endpoint) ->
    network_endpoint:query(Endpoint, get_buffer).

-spec request_address(pid(), ipv4:address()) -> ok.
request_address(Host, <<_:32>> = Target) ->
    network_endpoint:command(Host, {request_address, Target}).

-doc "Queue an echo request for a same-link host without waiting for a reply.".
-spec send_echo_request(pid(), ipv4:address(), icmp:echo_request()) -> ok.
send_echo_request(Host, <<_:32>> = Target, Request) ->
    #icmp:unpacked{header = #echo_header{operation = request}} = icmp:unpack(Request),
    network_endpoint:command(Host, {send_echo_request, Target, Request}).

-spec lookup_arp(pid(), ipv4:address()) -> {ok, ethernet:mac()} | error.
lookup_arp(Host, <<_:32>> = Target) ->
    network_endpoint:query(Host, {lookup_arp, Target}).

-spec init(ipv4:address()) -> state().
init(Ip) ->
    ok = proc_lib:set_label(<<"host ", (hauntstack_trace:ip(Ip))/binary>>),
    Mac = crypto:strong_rand_bytes(6),
    #state{ip = Ip, mac = Mac}.

-type command() ::
    {send, binary()}
    | {request_address, ipv4:address()}
    | {send_echo_request, ipv4:address(), icmp:echo_request()}.

-spec handle_command(command(), state()) -> state().
handle_command({Command, _}, #state{link = down, mac = Mac} = State) when
    Command =:= send; Command =:= request_address
->
    hauntstack_trace:span(~"host.send", #{host_mac => hauntstack_trace:mac(Mac)}, fun() ->
        hauntstack_trace:event(host_dropped, #{reason => ~"disconnected"})
    end),
    State;
handle_command({send_echo_request, _, _}, #state{link = down, mac = Mac} = State) ->
    hauntstack_trace:span(~"host.send", #{host_mac => hauntstack_trace:mac(Mac)}, fun() ->
        hauntstack_trace:event(host_dropped, #{reason => ~"disconnected"})
    end),
    State;
handle_command({send, Frame}, #state{link = {up, Connection}} = State) ->
    ok = wire:send(Connection, Frame),
    State;
handle_command({request_address, Target}, State) ->
    ok = send_arp_request(Target, State),
    State;
handle_command({send_echo_request, Target, Request}, #state{ip = Ip, mac = Mac} = State) ->
    maybe
        {ok, Datagram} ?= ipv4:icmp(Ip, Target, Request, ethernet:mtu()),
        send_ipv4(Datagram, State)
    else
        {error, Reason} ->
            hauntstack_trace:span(~"host.send", #{host_mac => hauntstack_trace:mac(Mac)}, fun() ->
                hauntstack_trace:event(host_dropped, #{reason => atom_to_binary(Reason)})
            end),
            State
    end.

send_ipv4(Datagram, #state{mac = Mac, link = {up, Connection}, arp_cache = Cache} = State) ->
    #ipv4:unpacked{header = #ipv4_header{dest_address = Target}} = ipv4:unpack(Datagram),
    case Cache of
        #{Target := Dest} ->
            {ok, Frame} = ethernet:ipv4(Mac, Dest, Datagram),
            ok = wire:send(Connection, ethernet:encode(Frame)),
            State;
        #{} ->
            ok = send_arp_request(Target, State),
            Pending = State#state.pending_datagrams,
            Datagrams = maps:get(Target, Pending, []),
            State#state{pending_datagrams = Pending#{Target => [Datagram | Datagrams]}}
    end.

send_arp_request(Target, #state{mac = Mac, ip = Ip, link = {up, Connection}}) ->
    {ok, Request} = address_resolution:request(Mac, Ip, Target),
    Frame = ethernet:arp(Request),
    hauntstack_trace:span(~"arp.request", #{}, fun() ->
        hauntstack_trace:event(arp_request_send, #{
            arp_sender_ip => hauntstack_trace:ip(Ip),
            arp_target_ip => hauntstack_trace:ip(Target)
        }),
        wire:send(Connection, ethernet:encode(Frame))
    end).

-type query() :: get_mac | get_buffer | {lookup_arp, ipv4:address()}.

-spec handle_query(query(), state()) -> {ok, ethernet:mac() | [binary()]} | error.
handle_query(get_mac, #state{mac = Mac}) ->
    {ok, Mac};
handle_query(get_buffer, #state{buffer = Buffer}) ->
    {ok, Buffer};
handle_query({lookup_arp, Target}, #state{arp_cache = Cache}) ->
    maps:find(Target, Cache).

-spec handle_connect(wire:connection(), state()) -> {ok, state()} | {error, wire_connect_failed}.
handle_connect(Connection, #state{link = down} = State) ->
    {ok, State#state{link = {up, Connection}}};
handle_connect(_, #state{link = {up, _}}) ->
    {error, wire_connect_failed}.

-spec handle_disconnect(wire:connection(), state()) ->
    {ok, state()} | {error, wire_disconnect_failed}.
handle_disconnect(Connection, #state{link = {up, Connection}} = State) ->
    {ok, State#state{link = down, arp_cache = #{}, pending_datagrams = #{}}};
handle_disconnect(_, _) ->
    {error, wire_disconnect_failed}.

-spec handle_link_down(wire:connection(), state()) -> state().
handle_link_down(Connection, #state{link = {up, Connection}} = State) ->
    State#state{link = down, arp_cache = #{}, pending_datagrams = #{}}.

-spec handle_frame(wire:connection(), binary(), state()) -> state().
handle_frame(Connection, Msg, #state{mac = Mac, ip = Ip, link = {up, Connection}} = State) ->
    hauntstack_trace:set_attributes(#{
        host_mac => hauntstack_trace:mac(Mac), host_ip => hauntstack_trace:ip(Ip)
    }),
    Buffered = State#state{buffer = [Msg | State#state.buffer]},
    case ethernet:decode(Msg) of
        {ok, Frame} ->
            #ethernet:unpacked{header = Header, payload = Payload} = ethernet:unpack(Frame),
            case Header of
                #ethernet_header{dest_mac = Dest} when
                    Dest =:= Mac; Dest =:= <<16#FFFFFFFFFFFF:48>>
                ->
                    receive_frame(Header, Payload, Buffered);
                _ ->
                    hauntstack_trace:event(host_frame_not_for_us, #{
                        reason => ~"Destination MAC is not this host's MAC"
                    }),
                    Buffered
            end;
        {error, invalid_checksum} ->
            hauntstack_trace:event(ethernet_decode_failed, #{reason => ~"invalid_checksum"}),
            Buffered;
        {error, invalid_ethernet_message} ->
            hauntstack_trace:event(ethernet_decode_failed, #{
                reason => ~"invalid_ethernet_message"
            }),
            Buffered
    end;
handle_frame(_Connection, _Msg, State) ->
    State.

receive_frame(#ethernet_header{ether_type = address_resolution_protocol}, Payload, State) ->
    maybe
        {ok, Packet} ?= address_resolution:decode(Payload),
        handle_arp(Packet, State)
    else
        {error, _} -> State
    end;
receive_frame(
    #ethernet_header{ether_type = ipv4, src_mac = Sender},
    Packet,
    #state{ip = Ip, mac = Mac, link = {up, Connection}} = State
) ->
    maybe
        {ok, Incoming} ?= ipv4:decode(Packet),
        #ipv4:unpacked{
            header = #ipv4_header{dest_address = Ip, src_address = Source, protocol = icmp},
            payload = Message
        } ?=
            ipv4:unpack(Incoming),
        {ok, Request} ?= icmp:decode(Message),
        #icmp:unpacked{header = #echo_header{operation = request}} ?= icmp:unpack(Request),
        {ok, Datagram} = ipv4:icmp(Ip, Source, icmp:reply(Request)),
        {ok, Frame} = ethernet:ipv4(Mac, Sender, Datagram),
        ok = wire:send(Connection, ethernet:encode(Frame)),
        State
    else
        #ipv4:unpacked{} -> State;
        #icmp:unpacked{header = #echo_header{operation = reply}} -> State;
        {error, _} -> State
    end.

handle_arp(Packet, #state{ip = Ip, mac = Mac, link = {up, Connection}} = State) ->
    case address_resolution:unpack(Packet) of
        #address_resolution:unpacked{operation = reply, addresses = Addresses} ->
            handle_arp_reply(Addresses, State);
        #address_resolution:unpacked{
            operation = request,
            addresses = #arp_addresses{sender_ip = Source, target_ip = Target, sender_mac = Sender}
        } ->
            hauntstack_trace:event(arp_request_receive, #{
                arp_sender_ip => hauntstack_trace:ip(Source),
                arp_target_ip => hauntstack_trace:ip(Target)
            }),
            case Target of
                Ip ->
                    hauntstack_trace:event(arp_reply_send, #{
                        arp_requester_mac => hauntstack_trace:mac(Sender),
                        arp_requester_ip => hauntstack_trace:ip(Source)
                    }),
                    {ok, Reply} = address_resolution:reply(Packet, Mac),
                    Frame = ethernet:arp(Reply),
                    ok = wire:send(Connection, ethernet:encode(Frame)),
                    State;
                _ ->
                    hauntstack_trace:event(host_frame_not_for_us, #{
                        reason => ~"ARP request target IP is not this host's IP"
                    }),
                    State
            end
    end.

handle_arp_reply(Addresses, #state{ip = Ip, mac = Mac} = State) ->
    case Addresses of
        #arp_addresses{target_ip = Ip, target_mac = Mac, sender_ip = Source, sender_mac = Sender} ->
            learn_arp(Source, Sender, State);
        #arp_addresses{target_ip = Ip} ->
            hauntstack_trace:event(host_frame_not_for_us, #{
                reason => ~"ARP reply target MAC mismatch"
            }),
            State;
        _ ->
            hauntstack_trace:event(host_frame_not_for_us, #{
                reason => ~"ARP reply target IP mismatch"
            }),
            State
    end.

learn_arp(
    Source,
    Sender,
    #state{mac = Mac, link = {up, Connection}, arp_cache = Cache, pending_datagrams = Pending} =
        State
) ->
    hauntstack_trace:event(arp_reply_receive, #{
        arp_responder_mac => hauntstack_trace:mac(Sender),
        arp_responder_ip => hauntstack_trace:ip(Source)
    }),
    % An explicit ARP request can resolve an address without any queued datagrams.
    Datagrams = maps:get(Source, Pending, []),
    lists:foreach(
        fun(Datagram) ->
            {ok, Frame} = ethernet:ipv4(Mac, Sender, Datagram),
            ok = wire:send(Connection, ethernet:encode(Frame))
        end,
        lists:reverse(Datagrams)
    ),
    State#state{
        arp_cache = Cache#{Source => Sender}, pending_datagrams = maps:remove(Source, Pending)
    }.
