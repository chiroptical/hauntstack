-module(network_interface_card).
-moduledoc "Network interface card for a simulated Ethernet link.".

-import_record(address_resolution, [arp_packet]).

-export_type([state/0, message_buffer/0, query/0]).
-behavior(network_endpoint).

-import_record(ethernet, [frame]).

%% public exports
-export([
    create/1,
    connect/2,
    send/2,
    get_mac/1,
    get_ip_address/1,
    request_address/2,
    get_buffer/1
]).

-export([
    start_link/2,
    handle_connect/2,
    handle_disconnect/2,
    handle_query/2,
    handle_frame/3,
    handle_call/3,
    handle_link_down/2,
    init/1
]).

create(<<_:32>> = Ip) ->
    Mac = crypto:strong_rand_bytes(6),
    supervisor:start_child(network_interface_card_sup, [Mac, Ip]).

-spec connect(pid(), pid()) ->
    {ok, wire:connection()} | {error, wire_fully_connected | unable_to_connect_wire}.
connect(Endpoint, Wire) ->
    wire:connect(Endpoint, Wire).

-spec send(pid(), binary()) -> ok | {error, wire_not_connected}.
send(Endpoint, Frame) ->
    gen_server:call(Endpoint, {send, Frame, otel_ctx:get_current()}, 5000).

-doc """
This is useful in tests when encoding ethernet frames
""".
-spec get_mac(pid()) -> {ok, ethernet:mac()}.
get_mac(Endpoint) ->
    network_endpoint:query(Endpoint, get_mac).

-spec get_ip_address(pid()) -> {ok, ipv4:address()}.
get_ip_address(Endpoint) ->
    network_endpoint:query(Endpoint, get_ip_address).

-doc "Broadcast an ARP request for TargetIp on the connected wire.".
-spec request_address(pid(), ipv4:address()) -> ok | {error, wire_not_connected}.
request_address(Endpoint, <<_:32>> = TargetIp) ->
    gen_server:call(Endpoint, {request_address, TargetIp, otel_ctx:get_current()}, 5000).

-spec get_buffer(pid()) -> {ok, message_buffer()}.
get_buffer(Endpoint) ->
    network_endpoint:query(Endpoint, get_buffer).

-spec start_link(ethernet:mac(), ipv4:address()) -> gen_server:start_ret().
start_link(Mac, <<_:32>> = Ip) ->
    network_endpoint:start_link(?MODULE, {Mac, Ip}).

-type message_buffer() :: list(binary()).

-record #state{
    mac :: ethernet:mac(),
    ip_address :: ipv4:address(),
    link :: down | {up, wire:connection()},
    buffer :: message_buffer()
}.

-opaque state() :: #state{}.

-spec init({ethernet:mac(), ipv4:address()}) -> state().
init({Mac, Ip}) ->
    ok = proc_lib:set_label(<<"nic ", (hauntstack_trace:ip(Ip))/binary>>),
    #state{mac = Mac, ip_address = Ip, link = down, buffer = []}.

-spec handle_frame(wire:connection(), binary(), state()) -> state().
handle_frame(Wire, Msg, #state{mac = Mac, ip_address = Ip, link = {up, Wire}} = State) ->
    hauntstack_trace:set_attributes(#{
        nic_mac => hauntstack_trace:mac(Mac),
        nic_ip => hauntstack_trace:ip(Ip)
    }),
    case ethernet:decode(Msg) of
        {ok, #frame{dest_mac = Dest, ether_type = Type, payload = Payload}} when
            Dest =:= Mac; Dest =:= <<16#FFFFFFFFFFFF:48>>
        ->
            handle_payload(Type, Payload, Wire, State);
        {ok, _} ->
            hauntstack_trace:event(nic_frame_not_for_us, #{
                reason => ~"Destination MAC is not this NIC's MAC"
            });
        {error, Reason} ->
            hauntstack_trace:event(ethernet_decode_failed, #{
                reason => atom_to_binary(Reason)
            })
    end,
    State#state{buffer = [Msg | State#state.buffer]};
handle_frame(_Wire, _Msg, State) ->
    State.

handle_payload(address_resolution_protocol, Payload, Wire, State) ->
    case address_resolution:decode(Payload) of
        {ok, Arp} -> handle_arp(Arp, Wire, State);
        {error, _} -> ok
    end;
handle_payload(_Type, _Payload, _Wire, _State) ->
    ok.

handle_arp(#arp_packet{operation = request} = Request, Wire, State) ->
    handle_arp_request(Request, Wire, State);
handle_arp(
    #arp_packet{operation = reply, sender_mac = ReplyMac, sender_ip = ReplyIp, target_ip = Ip},
    _Wire,
    #state{ip_address = Ip}
) ->
    hauntstack_trace:event(arp_reply_receive, #{
        arp_responder_mac => hauntstack_trace:mac(ReplyMac),
        arp_responder_ip => hauntstack_trace:ip(ReplyIp)
    }),
    ok;
handle_arp(#arp_packet{operation = reply}, _Wire, _State) ->
    hauntstack_trace:event(nic_frame_not_for_us, #{
        reason => ~"ARP reply target IP is not this NIC's IP"
    }).

handle_arp_request(
    #arp_packet{
        sender_mac = SenderMac, sender_ip = SenderIp, target_ip = TargetIp
    },
    Wire,
    #state{mac = Mac, ip_address = Ip}
) ->
    hauntstack_trace:event(arp_request_receive, #{
        arp_sender_ip => hauntstack_trace:ip(SenderIp),
        arp_target_ip => hauntstack_trace:ip(TargetIp)
    }),
    case TargetIp of
        Ip ->
            hauntstack_trace:event(arp_reply_send, #{
                arp_requester_mac => hauntstack_trace:mac(SenderMac),
                arp_requester_ip => hauntstack_trace:ip(SenderIp)
            }),
            {ok, Reply} = address_resolution:reply_frame(Mac, Ip, SenderMac, SenderIp),
            wire:send(Wire, Reply);
        _ ->
            hauntstack_trace:event(nic_frame_not_for_us, #{
                reason => ~"ARP request target IP is not this NIC's IP"
            })
    end.

send_arp_request(TargetIp, Wire, #state{mac = Mac, ip_address = Ip}) ->
    {ok, Frame} = address_resolution:request_frame(Mac, Ip, TargetIp),
    hauntstack_trace:span(~"arp.request", #{}, fun() ->
        hauntstack_trace:event(arp_request_send, #{
            arp_sender_ip => hauntstack_trace:ip(Ip),
            arp_target_ip => hauntstack_trace:ip(TargetIp)
        }),
        wire:send(Wire, Frame)
    end).

handle_call({send, _, _}, _From, #state{link = down} = State) ->
    {reply, {error, wire_not_connected}, State};
handle_call({send, Frame, Context}, _From, #state{link = {up, Connection}} = State) ->
    {ok, _} = otel_ctx:with_ctx(Context, fun() -> wire:send(Connection, Frame) end),
    {reply, ok, State};
handle_call({request_address, _TargetIp, _Context}, _From, #state{link = down} = State) ->
    {reply, {error, wire_not_connected}, State};
handle_call({request_address, TargetIp, Context}, _From, #state{link = {up, Wire}} = State) ->
    {Result, _} = otel_ctx:with_ctx(Context, fun() ->
        send_arp_request(TargetIp, Wire, State)
    end),
    {reply, Result, State}.

-type query() :: get_mac | get_ip_address | get_buffer.

-spec handle_query(query(), state()) -> {ok, ethernet:mac() | ipv4:address() | message_buffer()}.
handle_query(get_mac, #state{mac = Mac}) ->
    {ok, Mac};
handle_query(get_ip_address, #state{ip_address = Ip}) ->
    {ok, Ip};
handle_query(get_buffer, #state{buffer = Buffer}) ->
    {ok, Buffer}.

-spec handle_connect(wire:connection(), state()) -> {ok, state()} | {error, wire_connect_failed}.
handle_connect(Connection, #state{link = down} = State) ->
    {ok, State#state{link = {up, Connection}}};
handle_connect(_, #state{link = {up, _}}) ->
    {error, wire_connect_failed}.

-spec handle_disconnect(wire:connection(), state()) ->
    {ok, state()} | {error, wire_disconnect_failed}.
handle_disconnect(Connection, #state{link = {up, Connection}} = State) ->
    {ok, State#state{link = down}};
handle_disconnect(_, _) ->
    {error, wire_disconnect_failed}.

-spec handle_link_down(wire:connection(), state()) -> state().
handle_link_down(Connection, #state{link = {up, Connection}} = State) ->
    State#state{link = down}.
