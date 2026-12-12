-module(multiport_switch).
-moduledoc """
""".

-export_type([state/0]).
-behavior(network_endpoint).

-import_record(ethernet, [frame]).

-export([
    create/1
]).

-export([
    connect/2,
    disconnect/2,
    send/3,
    on_connect/2,
    on_disconnect/2,
    on_receive/3
]).

-export([
    start_link/2,
    handle_frame/3,
    handle_call/3,
    init/1
]).

-spec create(Ports :: pos_integer()) -> supervisor:startchild_ret().
create(Ports) ->
    Mac = crypto:strong_rand_bytes(6),
    supervisor:start_child(multiport_switch_sup, [Mac, Ports]).

connect(Endpoint, Wire) ->
    wire:connect({?MODULE, Endpoint}, Wire).

disconnect(Endpoint, Wire) ->
    wire:disconnect({?MODULE, Endpoint}, Wire).

send(Endpoint, Wire, Msg) ->
    wire:send({?MODULE, Endpoint}, Wire, Msg).

on_connect(Endpoint, Wire) ->
    gen_server:call(Endpoint, {connect, Wire}, 5000).

on_disconnect(Endpoint, Wire) ->
    gen_server:call(Endpoint, {disconnect, Wire}, 5000).

on_receive(Endpoint, Wire, Msg) ->
    gen_server:cast(Endpoint, {on_receive, Wire, Msg}).

-spec start_link(Mac :: ethernet:mac(), Ports :: pos_integer()) -> gen_server:start_ret().
start_link(Mac, Ports) ->
    network_endpoint:start_link(?MODULE, {Mac, Ports}).

-nominal switch_port() :: pos_integer().

-record #state{
    mac :: ethernet:mac(),
    down_links :: sets:set(switch_port()),
    up_links :: #{wire:connection() => switch_port()},
    content_addressable_memory :: #{ethernet:mac() => switch_port()}
}.

-opaque state() :: #state{}.

-spec init({ethernet:mac(), pos_integer()}) -> {ok, state()}.
init({Mac, Ports}) ->
    ok = proc_lib:set_label(<<"switch ", (hauntstack_trace:mac(Mac))/binary>>),
    {ok, #state{
        mac = Mac,
        down_links = sets:from_list(lists:seq(1, Ports)),
        up_links = #{},
        content_addressable_memory = #{}
    }}.

-spec get_broadcast_wires(wire:connection(), #{wire:connection() => switch_port()}) ->
    list({wire:connection(), switch_port()}).
get_broadcast_wires(Wire, UpLinks) ->
    maps:fold(
        fun(Wi, Po, Acc) ->
            case Wi of
                Wire -> Acc;
                _ -> [{Wi, Po} | Acc]
            end
        end,
        [],
        UpLinks
    ).

-spec get_port_wire(#{wire:connection() => switch_port()}, switch_port()) ->
    none | {ok, wire:connection()}.
get_port_wire(UpLinks, Port) ->
    Iter = maps:iterator(UpLinks),
    go_get_port_wire(maps:next(Iter), Port).

go_get_port_wire(none, _) -> none;
go_get_port_wire({Connection, Port, _}, Port) -> {ok, Connection};
go_get_port_wire({_Connection, _Port, Iter}, Port) -> go_get_port_wire(maps:next(Iter), Port).

-spec flood(list({wire:connection(), switch_port()}), binary()) -> ok.
flood([], _Msg) ->
    ok;
flood([{Wire, Port} | Wires], Msg) ->
    send_on_port(~"switch.flood", Port, Wire, Msg),
    flood(Wires, Msg).

send_on_port(Name, Port, Wire, Msg) ->
    hauntstack_trace:span(Name, #{egress_port => Port}, fun() ->
        wire:send({?MODULE, self()}, Wire, Msg)
    end).

-spec learn(ethernet:mac(), switch_port(), #{ethernet:mac() => switch_port()}) ->
    #{ethernet:mac() => switch_port()}.
learn(Mac, Port, Cam) ->
    NextCam = maps:put(Mac, Port, Cam),
    Attributes = #{
        mac => hauntstack_trace:mac(Mac), port => Port, cam_size => map_size(NextCam)
    },
    case Cam of
        #{Mac := Port} -> ok;
        #{Mac := _} -> hauntstack_trace:event(mac_moved, Attributes);
        #{} -> hauntstack_trace:event(mac_learned, Attributes)
    end,
    NextCam.

handle_frame(
    Wire, Msg, #state{up_links = UpLinks, content_addressable_memory = Cam} = State
) ->
    case UpLinks of
        #{Wire := PortNumber} ->
            maybe
                {ok, #frame{src_mac = SrcMac, dest_mac = DestMac}} ?= ethernet:decode(Msg),
                NextCam = learn(SrcMac, PortNumber, Cam),
                DestPort = lookup(DestMac, NextCam),
                ok = forward(DestPort, PortNumber, Wire, UpLinks, Msg),
                {noreply, State#state{content_addressable_memory = NextCam}}
            else
                {error, Reason} ->
                    hauntstack_trace:event(ethernet_decode_failed, #{
                        reason => atom_to_binary(Reason)
                    }),
                    logger:error("Unable to parse ethernet frame"),
                    {noreply, State}
            end;
        #{} ->
            {noreply, State}
    end.

lookup(<<16#FFFFFFFFFFFF:48>>, _Cam) ->
    broadcast;
lookup(Mac, Cam) ->
    Destination = hauntstack_trace:mac(Mac),
    case maps:find(Mac, Cam) of
        {ok, Port} ->
            hauntstack_trace:event(switch_cam_hit, #{
                destination_mac => Destination, egress_port => Port
            }),
            Port;
        error ->
            hauntstack_trace:event(switch_cam_miss, #{
                destination_mac => Destination
            }),
            unknown
    end.

forward(broadcast, IngressPort, Wire, UpLinks, Msg) ->
    Wires = get_broadcast_wires(Wire, UpLinks),
    hauntstack_trace:event(switch_broadcast, #{
        ingress_port => IngressPort, egress_count => length(Wires)
    }),
    flood(Wires, Msg);
forward(unknown, _IngressPort, Wire, UpLinks, Msg) ->
    flood(get_broadcast_wires(Wire, UpLinks), Msg);
forward(Port, Port, _Wire, _UpLinks, _Msg) ->
    hauntstack_trace:event(switch_filtered, #{
        ingress_port => Port, reason => ~"same_port"
    }),
    ok;
forward(KnownPort, IngressPort, _Wire, UpLinks, Msg) ->
    case get_port_wire(UpLinks, KnownPort) of
        none ->
            hauntstack_trace:event(switch_filtered, #{
                ingress_port => IngressPort, reason => ~"egress_down"
            }),
            ok;
        {ok, KnownWire} ->
            send_on_port(~"switch.unicast", KnownPort, KnownWire, Msg)
    end.

-doc """
""".
handle_call({connect, Wire}, _From, #state{down_links = DownLinks, up_links = UpLinks} = State) ->
    case sets:to_list(DownLinks) of
        [] ->
            {reply, {error, no_available_ports}, State};
        [PortNumber | RemainingPorts] ->
            {reply, ok, State#state{
                down_links = sets:from_list(RemainingPorts), up_links = UpLinks#{Wire => PortNumber}
            }}
    end;
handle_call({disconnect, Wire}, _From, #state{up_links = UpLinks} = State) ->
    case UpLinks of
        #{Wire := PortNumber} ->
            Cam = State#state.content_addressable_memory,
            NextCam = maps:filter(fun(_, Port) -> Port =/= PortNumber end, Cam),
            {reply, ok, State#state{
                content_addressable_memory = NextCam,
                up_links = maps:remove(Wire, UpLinks),
                down_links = sets:add_element(PortNumber, State#state.down_links)
            }};
        #{} ->
            {reply, {error, wire_not_connected}, State}
    end.
