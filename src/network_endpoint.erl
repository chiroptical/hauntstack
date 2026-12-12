-module(network_endpoint).
-moduledoc """
A network endpoint is a behavior to unify the interface for building network
topology and sending messages over connected endpoints. All endpoints are
connected by wires which control the flow of information in the network.

The module `network_interface_card` implements this behavior which allows us to
write code like,

```erlang
{ok, Wire} = wire:create(),
{ok, Nic} = network_interface_card:create(<<1:32>>),
{ok, _} = network_interface_card:connect(Nic, Wire),
{ok, Peer} = network_interface_card:create(<<2:32>>),
{ok, _} = network_interface_card:connect(Peer, Wire),
{ok, SrcMac} = network_interface_card:get_mac(Nic),
{ok, DestMac} = network_interface_card:get_mac(Peer),
Payload = ~"hello world",
{ok, Frame} = ethernet:encode(SrcMac, DestMac, Payload, ethernet:options(ipv4)),
ok = network_interface_card:send(Nic, Frame).
```

# Future considerations

May want to narrow the return type for the synchronous calls. It will simplify
handling `wire.erl` when these callbacks fail, e.g. if it is already connected
to another wire.
""".

-behavior(gen_server).

-export([start_link/2, init/1, handle_call/3, handle_cast/2, handle_info/2]).
-export([notify_connect/2, notify_disconnect/2, deliver/3]).

-doc """
Attach this endpoint to a wire. Keep the returned handle to disconnect this
attachment with `wire:disconnect/1`. The endpoint receives it through `on_connect/2`.
""".
-callback connect(Endpoint :: pid(), Wire :: pid()) ->
    {ok, wire:connection()} | {error, wire_fully_connected | unable_to_connect_wire}.

-doc """
A synchronous callback for a network endpoint to determine how it wants to store
the opaque connection supplied by the wire.
""".
-callback on_connect(Endpoint :: pid(), Connection :: wire:connection()) -> Reply :: term().

-doc """
Forget a connection when the wire requests a disconnect.
""".
-callback on_disconnect(Endpoint :: pid(), Connection :: wire:connection()) ->
    Reply :: term().

-doc """
An asynchronous callback to handle a message transmitted over a wire.
""".
-callback on_receive(Endpoint :: pid(), Connection :: wire:connection(), Msg :: binary()) -> ok.

%% Endpoints started with start_link/2 get a receive span around handle_frame/3.
-callback init(term()) -> {ok, term()}.
-callback handle_frame(wire:connection(), binary(), State :: term()) -> {noreply, term()}.
-callback handle_call(term(), gen_server:from(), State :: term()) -> {reply, term(), term()}.

-doc "Release the attachment when its wire exits.".
-callback handle_link_down(wire:connection(), State :: term()) -> {noreply, term()}.

-record #state{
    module :: module(),
    data :: term(),
    monitors = #{} :: #{wire:connection() => reference()}
}.
-type state() :: #state{}.

start_link(Module, Args) ->
    gen_server:start_link(?MODULE, {Module, Args}, []).

-spec init({module(), term()}) -> {ok, state()}.
init({Module, Args}) ->
    {ok, State} = Module:init(Args),
    {ok, #state{module = Module, data = State}}.

handle_call(Request, From, #state{module = Module, data = State} = Server) ->
    {reply, Reply, Next} = Module:handle_call(Request, From, State),
    Monitors = update_monitors(Request, Reply, Server#state.monitors),
    {reply, Reply, Server#state{data = Next, monitors = Monitors}}.

update_monitors({connect, Connection}, ok, Monitors) ->
    Monitors#{Connection => wire:monitor(Connection)};
update_monitors({disconnect, Connection}, ok, Monitors) ->
    {Monitor, Remaining} = maps:take(Connection, Monitors),
    erlang:demonitor(Monitor, [flush]),
    Remaining;
update_monitors(_, _, Monitors) ->
    Monitors.

handle_info(
    {{'DOWN', Connection}, Monitor, process, _, _},
    #state{module = Module, data = State, monitors = Monitors} = Server
) ->
    {Monitor, Remaining} = maps:take(Connection, Monitors),
    {noreply, Next} = Module:handle_link_down(Connection, State),
    {noreply, Server#state{data = Next, monitors = Remaining}}.

handle_cast({on_receive, Wire, Frame}, #state{module = Module, data = State} = Server) ->
    Name = <<(atom_to_binary(Module))/binary, ".receive">>,
    Attributes = #{endpoint_pid => hauntstack_trace:pid(self())},
    {noreply, Next} = hauntstack_trace:with_frame(Frame, Name, Attributes, fun(Received) ->
        Module:handle_frame(Wire, Received, State)
    end),
    {noreply, Server#state{data = Next}};
handle_cast(_, State) ->
    {noreply, State}.

notify_connect({Module, Endpoint}, Wire) ->
    Module:on_connect(Endpoint, Wire).

notify_disconnect({Module, Endpoint}, Wire) ->
    Module:on_disconnect(Endpoint, Wire).

deliver({Module, Endpoint}, Wire, Msg) ->
    Module:on_receive(Endpoint, Wire, hauntstack_trace:stamp(Msg)).
