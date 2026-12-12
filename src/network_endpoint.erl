-module(network_endpoint).
-moduledoc """
Each endpoint runs a device module in a shared gen_server implementation.
Wires address endpoints by PID. Keep the handle returned by wire:connect/2
to disconnect that specific attachment with wire:disconnect/1.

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
""".

-behavior(gen_server).

-export_type([endpoint/0]).
-export([start_link/2, notify_connect/2, notify_disconnect/2, deliver/3]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-type endpoint() :: pid().
-type connect_error() :: wire_connect_failed | no_available_ports.
-type disconnect_error() :: wire_disconnect_failed | wire_not_connected.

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

-spec start_link(module(), term()) -> gen_server:start_ret().
start_link(Module, Args) ->
    gen_server:start_link(?MODULE, {Module, Args}, []).

-spec notify_connect(endpoint(), wire:connection()) -> ok | {error, connect_error()}.
notify_connect(Endpoint, Connection) ->
    gen_server:call(Endpoint, {connect, Connection}, 5000).

-spec notify_disconnect(endpoint(), wire:connection()) -> ok | {error, disconnect_error()}.
notify_disconnect(Endpoint, Connection) ->
    gen_server:call(Endpoint, {disconnect, Connection}, 5000).

-spec deliver(endpoint(), wire:connection(), binary()) -> ok.
deliver(Endpoint, Connection, Frame) ->
    gen_server:cast(Endpoint, {on_receive, Connection, hauntstack_trace:stamp(Frame)}).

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
