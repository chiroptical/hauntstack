-module(network_interface_card).
-moduledoc "Network interface card for a simulated Ethernet link.".

-import_record(address_resolution, [arp_packet]).

-export_type([state/0]).
-behavior(network_endpoint).

-import_record(ethernet, [frame]).

%% public exports
-export([
    create/1,
    get_mac/1,
    get_ip_address/1,
    request_address/2,
    get_buffer/1
]).

%% network_endpoint exports
-export([
    connect/2,
    disconnect/2,
    send/3,
    on_connect/2,
    on_disconnect/2,
    on_receive/3
]).

%% gen_server exports
-export([
    start_link/2,
    handle_frame/3,
    handle_call/3,
    init/1
]).

create(<<_:32>> = Ip) ->
    Mac = crypto:strong_rand_bytes(6),
    supervisor:start_child(network_interface_card_sup, [Mac, Ip]).

connect(Endpoint, Wire) ->
    wire:connect({?MODULE, Endpoint}, Wire).

disconnect(Endpoint, Wire) ->
    wire:disconnect({?MODULE, Endpoint}, Wire).

-spec send
    (pid(), pid(), binary()) -> ok | {error, wire_not_connected};
    (pid(), wire:connection(), binary()) -> ok.
send(Endpoint, Wire, Msg) when is_pid(Wire) ->
    maybe
        {ok, Connection} ?= gen_server:call(Endpoint, {connection, Wire}, 5000),
        send(Endpoint, Connection, Msg)
    end;
send(Endpoint, {_, _} = Connection, Msg) ->
    wire:send({?MODULE, Endpoint}, Connection, Msg).

on_connect(Endpoint, Wire) ->
    gen_server:call(Endpoint, {connect, Wire}, 5000).

on_disconnect(Endpoint, Wire) ->
    gen_server:call(Endpoint, {disconnect, Wire}, 5000).

on_receive(Endpoint, Wire, Msg) ->
    gen_server:cast(Endpoint, {on_receive, Wire, Msg}).

-doc """
This is useful in tests when encoding ethernet frames
""".
get_mac(Endpoint) ->
    gen_server:call(Endpoint, get_mac, 5000).

get_ip_address(Endpoint) ->
    gen_server:call(Endpoint, get_ip_address, 5000).

-doc "Broadcast an ARP request for TargetIp on the connected wire.".
-spec request_address(pid(), ipv4:address()) -> ok | {error, wire_not_connected}.
request_address(Endpoint, <<_:32>> = TargetIp) ->
    gen_server:call(Endpoint, {request_address, TargetIp, otel_ctx:get_current()}, 5000).

get_buffer(Endpoint) ->
    gen_server:call(Endpoint, get_buffer, 5000).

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

-spec init({ethernet:mac(), ipv4:address()}) -> {ok, state()}.
init({Mac, Ip}) ->
    ok = proc_lib:set_label(<<"nic ", (hauntstack_trace:ip(Ip))/binary>>),
    {ok, #state{mac = Mac, ip_address = Ip, link = down, buffer = []}}.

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
    {noreply, State#state{buffer = [Msg | State#state.buffer]}};
handle_frame(_Wire, _Msg, State) ->
    {noreply, State}.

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
            send(self(), Wire, Reply);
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
        send(self(), Wire, Frame)
    end).

handle_call({connection, Wire}, _From, #state{link = {up, {Wire, _} = Connection}} = State) ->
    {reply, {ok, Connection}, State};
handle_call({connection, _Wire}, _From, State) ->
    {reply, {error, wire_not_connected}, State};
handle_call(get_mac, _From, #state{mac = Mac} = State) ->
    {reply, {ok, Mac}, State};
handle_call(get_ip_address, _From, State) ->
    {reply, {ok, State#state.ip_address}, State};
handle_call({request_address, _TargetIp, _Context}, _From, #state{link = down} = State) ->
    {reply, {error, wire_not_connected}, State};
handle_call({request_address, TargetIp, Context}, _From, #state{link = {up, Wire}} = State) ->
    {Result, _} = otel_ctx:with_ctx(Context, fun() ->
        send_arp_request(TargetIp, Wire, State)
    end),
    {reply, Result, State};
handle_call(get_buffer, _From, #state{buffer = Buffer} = State) ->
    {reply, {ok, Buffer}, State};
handle_call({disconnect, Wire}, _From, #state{link = Link} = State) ->
    case Link of
        {up, Wire} ->
            {reply, ok, State#state{link = down}};
        _ ->
            {reply, {error, wire_disconnect_failed}, State}
    end;
handle_call({connect, Wire}, _From, #state{link = Link} = State) ->
    case Link of
        down ->
            {reply, ok, State#state{link = {up, Wire}}};
        {up, _} ->
            {reply, {error, wire_connect_failed}, State}
    end.
