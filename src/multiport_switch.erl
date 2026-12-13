-module(multiport_switch).
-moduledoc """
""".

-import_record(ethernet, [ethernet_header]).

-export_type([state/0]).
-behavior(network_endpoint).

-export([
    create/1,
    connect/2
]).

-export([
    start_link/2,
    handle_connect/2,
    handle_disconnect/2,
    handle_query/2,
    handle_frame/3,
    handle_command/2,
    handle_link_down/2,
    init/1
]).

-spec create(Ports :: pos_integer()) -> supervisor:startchild_ret().
create(Ports) ->
    Mac = crypto:strong_rand_bytes(6),
    supervisor:start_child(multiport_switch_sup, [Mac, Ports]).

-spec connect(pid(), pid()) ->
    {ok, wire:connection()} | {error, wire_fully_connected | unable_to_connect_wire}.
connect(Endpoint, Wire) ->
    wire:connect(Endpoint, Wire).

-spec start_link(Mac :: ethernet:mac(), Ports :: pos_integer()) -> gen_server:start_ret().
start_link(Mac, Ports) ->
    network_endpoint:start_link(?MODULE, {Mac, Ports}).

-nominal switch_port() :: pos_integer().

-type up_links() :: #{wire:connection() => switch_port()}.

-record #state{
    mac :: ethernet:mac(),
    down_links :: sets:set(switch_port()),
    up_links :: up_links(),
    content_addressable_memory :: #{ethernet:mac() => switch_port()}
}.

-opaque state() :: #state{}.

-spec init({ethernet:mac(), pos_integer()}) -> state().
init({Mac, Ports}) ->
    ok = proc_lib:set_label(<<"switch ", (hauntstack_trace:mac(Mac))/binary>>),
    #state{
        mac = Mac,
        down_links = sets:from_list(lists:seq(1, Ports)),
        up_links = #{},
        content_addressable_memory = #{}
    }.

-spec get_broadcast_wires(wire:connection(), up_links()) ->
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

-spec get_port_wire(up_links(), switch_port()) ->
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
        wire:send(Wire, Msg)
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

-spec handle_frame(wire:connection(), binary(), state()) -> state().
handle_frame(
    Wire, Msg, #state{up_links = UpLinks, content_addressable_memory = Cam} = State
) ->
    case UpLinks of
        #{Wire := PortNumber} ->
            maybe
                {ok, Frame} ?= ethernet:decode(Msg),
                #ethernet:unpacked{header = Header} = ethernet:unpack(Frame),
                #ethernet_header{src_mac = SrcMac, dest_mac = DestMac} = Header,
                NextCam = learn(SrcMac, PortNumber, Cam),
                DestPort = lookup(DestMac, NextCam),
                ok = forward(DestPort, PortNumber, Wire, UpLinks, Msg),
                State#state{content_addressable_memory = NextCam}
            else
                {error, Reason} ->
                    hauntstack_trace:event(ethernet_decode_failed, #{
                        reason => atom_to_binary(Reason)
                    }),
                    logger:error("Unable to parse ethernet frame"),
                    State
            end;
        #{} ->
            State
    end.

lookup(<<16#FFFFFFFFFFFF:48>>, _Cam) ->
    broadcast;
lookup(Mac, Cam) ->
    Destination = hauntstack_trace:mac(Mac),
    case Cam of
        #{Mac := Port} ->
            hauntstack_trace:event(switch_cam_hit, #{
                destination_mac => Destination, egress_port => Port
            }),
            Port;
        #{} ->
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

-spec handle_command(term(), state()) -> state().
handle_command(_Command, State) ->
    State.

-spec handle_query(term(), state()) -> {error, unsupported_query}.
handle_query(_Query, _State) ->
    {error, unsupported_query}.

-spec handle_connect(wire:connection(), state()) -> {ok, state()} | {error, no_available_ports}.
handle_connect(Connection, #state{down_links = DownLinks, up_links = UpLinks} = State) ->
    case sets:to_list(DownLinks) of
        [] ->
            {error, no_available_ports};
        [PortNumber | RemainingPorts] ->
            {ok, State#state{
                down_links = sets:from_list(RemainingPorts),
                up_links = UpLinks#{Connection => PortNumber}
            }}
    end.

-spec handle_disconnect(wire:connection(), state()) -> {ok, state()} | {error, wire_not_connected}.
handle_disconnect(Connection, #state{up_links = UpLinks} = State) ->
    case UpLinks of
        #{Connection := Number} ->
            {ok, link_down(Connection, Number, State)};
        #{} ->
            {error, wire_not_connected}
    end.

-spec handle_link_down(wire:connection(), state()) -> state().
handle_link_down(Connection, #state{up_links = UpLinks} = State) ->
    #{Connection := Number} = UpLinks,
    link_down(Connection, Number, State).

link_down(Connection, Number, State) ->
    Cam = State#state.content_addressable_memory,
    State#state{
        content_addressable_memory = maps:filter(fun(_, Port) -> Port =/= Number end, Cam),
        up_links = maps:remove(Connection, State#state.up_links),
        down_links = sets:add_element(Number, State#state.down_links)
    }.
