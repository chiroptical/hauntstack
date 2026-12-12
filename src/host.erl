-module(host).
-moduledoc "An IPv4 host with a single Ethernet interface and a local ARP cache.".
-behavior(network_endpoint).

-import_record(ipv4, [ipv4_datagram]).
-import_record(ethernet, [frame]).
-import_record(address_resolution, [arp_packet]).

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
    pending_datagrams = #{} :: #{ipv4:address() => [binary()]},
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
send_echo_request(Host, <<_:32>> = Target, {request, _} = Request) ->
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
handle_command(
    {request_address, Target}, #state{mac = Mac, ip = Ip, link = {up, Connection}} = State
) ->
    {ok, Frame} = address_resolution:request_frame(Mac, Ip, Target),
    ok = hauntstack_trace:span(~"arp.request", #{}, fun() ->
        hauntstack_trace:event(arp_request_send, #{
            arp_sender_ip => hauntstack_trace:ip(Ip),
            arp_target_ip => hauntstack_trace:ip(Target)
        }),
        wire:send(Connection, Frame)
    end),
    State;
handle_command({send_echo_request, Target, Request}, State) ->
    {ok, Message} = icmp:encode(Request),
    send_ipv4(Target, Message, State).

send_ipv4(Target, Payload, #state{ip = Ip, mac = Mac, link = {up, Connection}} = State) ->
    Attributes = #{host_mac => hauntstack_trace:mac(Mac)},
    case {ipv4:encode(Ip, Target, Payload), State#state.arp_cache} of
        {{error, exceeds_maximum_length}, _} ->
            hauntstack_trace:span(~"host.send", Attributes, fun() ->
                hauntstack_trace:event(host_dropped, #{reason => ~"exceeds_maximum_length"})
            end),
            State;
        {{ok, Packet}, #{Target := Dest}} ->
            case ethernet:encode(Mac, Dest, Packet, ethernet:options(ipv4)) of
                {ok, Frame} ->
                    ok = wire:send(Connection, Frame);
                {error, too_large_payload} ->
                    hauntstack_trace:span(~"host.send", Attributes, fun() ->
                        hauntstack_trace:event(host_dropped, #{reason => ~"too_large_payload"})
                    end)
            end,
            State;
        {{ok, Packet}, #{}} ->
            Pending = State#state.pending_datagrams,
            {ok, Frame} = address_resolution:request_frame(Mac, Ip, Target),
            ok = hauntstack_trace:span(~"arp.request", #{}, fun() ->
                hauntstack_trace:event(arp_request_send, #{
                    arp_sender_ip => hauntstack_trace:ip(Ip),
                    arp_target_ip => hauntstack_trace:ip(Target)
                }),
                wire:send(Connection, Frame)
            end),
            Packets = maps:get(Target, Pending, []),
            State#state{pending_datagrams = Pending#{Target => [Packet | Packets]}}
    end.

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
        {ok, #frame{dest_mac = Dest} = Frame} when Dest =:= Mac; Dest =:= <<16#FFFFFFFFFFFF:48>> ->
            receive_frame(Frame, Buffered);
        {ok, _} ->
            hauntstack_trace:event(host_frame_not_for_us, #{
                reason => ~"Destination MAC is not this host's MAC"
            }),
            Buffered;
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

receive_frame(#frame{ether_type = address_resolution_protocol, payload = Payload}, State) ->
    case address_resolution:decode(Payload) of
        {ok, #arp_packet{operation = request} = Request} -> handle_arp_request(Request, State);
        {ok, #arp_packet{operation = reply} = Reply} -> handle_arp_reply(Reply, State);
        {error, _} -> State
    end;
receive_frame(
    #frame{ether_type = ipv4, src_mac = Sender, payload = Packet},
    #state{ip = Ip, mac = Mac, link = {up, Connection}} = State
) ->
    maybe
        {ok, #ipv4_datagram{
            dest_address = Ip, src_address = Source, protocol = icmp, payload = Payload
        }} ?= ipv4:decode(Packet),
        {ok, {request, _} = Request} ?= icmp:decode(Payload),
        {ok, Reply} = icmp:encode(icmp:reply(Request)),
        {ok, Datagram} = ipv4:encode(Ip, Source, Reply),
        {ok, Frame} = ethernet:encode(Mac, Sender, Datagram, ethernet:options(ipv4)),
        ok = wire:send(Connection, Frame),
        State
    else
        {ok, #ipv4_datagram{dest_address = Other}} when Other =/= Ip -> State;
        {ok, {reply, _}} -> State;
        {error, _} -> State
    end.

handle_arp_request(
    #arp_packet{sender_mac = Sender, sender_ip = Source, target_ip = Target},
    #state{ip = Ip, mac = Mac, link = {up, Connection}} = State
) ->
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
            {ok, Reply} = address_resolution:reply_frame(Mac, Ip, Sender, Source),
            ok = wire:send(Connection, Reply),
            State;
        _ ->
            hauntstack_trace:event(host_frame_not_for_us, #{
                reason => ~"ARP request target IP is not this host's IP"
            }),
            State
    end.

handle_arp_reply(#arp_packet{target_ip = Target}, #state{ip = Ip} = State) when Target =/= Ip ->
    hauntstack_trace:event(host_frame_not_for_us, #{reason => ~"ARP reply target IP mismatch"}),
    State;
handle_arp_reply(#arp_packet{target_mac = Target}, #state{mac = Mac} = State) when Target =/= Mac ->
    hauntstack_trace:event(host_frame_not_for_us, #{reason => ~"ARP reply target MAC mismatch"}),
    State;
handle_arp_reply(
    #arp_packet{sender_mac = Sender, sender_ip = Source},
    #state{mac = Mac, link = {up, Connection}, arp_cache = Cache, pending_datagrams = Pending} =
        State
) ->
    hauntstack_trace:event(arp_reply_receive, #{
        arp_responder_mac => hauntstack_trace:mac(Sender),
        arp_responder_ip => hauntstack_trace:ip(Source)
    }),
    % An explicit ARP request can resolve an address without any queued datagrams.
    Packets = maps:get(Source, Pending, []),
    lists:foreach(
        fun(Packet) ->
            case ethernet:encode(Mac, Sender, Packet, ethernet:options(ipv4)) of
                {ok, Frame} ->
                    ok = wire:send(Connection, Frame);
                {error, too_large_payload} ->
                    hauntstack_trace:event(host_dropped, #{reason => ~"too_large_payload"})
            end
        end,
        lists:reverse(Packets)
    ),
    State#state{
        arp_cache = Cache#{Source => Sender}, pending_datagrams = maps:remove(Source, Pending)
    }.
