-module(network_endpoint).
-moduledoc """
Each endpoint runs a device module in a shared gen_server implementation.
Wires address endpoints by PID. Keep the handle returned by wire:connect/2
to disconnect that specific attachment with wire:disconnect/1.

The final send returns ok without waiting for the NIC to dispatch the frame.
The receiver may still have an empty buffer when the call returns.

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
-export([start_link/2, notify_connect/2, notify_disconnect/2, deliver/3, command/2, query/2]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-type endpoint() :: pid().
-type connect_error() :: wire_connect_failed | no_available_ports.
-type disconnect_error() :: wire_disconnect_failed | wire_not_connected.

-callback init(Config :: term()) -> State :: term().
-callback handle_connect(wire:connection(), State :: term()) ->
    {ok, NewState :: term()} | {error, connect_error()}.
-callback handle_disconnect(wire:connection(), State :: term()) ->
    {ok, NewState :: term()} | {error, disconnect_error()}.
-callback handle_link_down(wire:connection(), State :: term()) -> NewState :: term().
-callback handle_frame(wire:connection(), binary(), State :: term()) -> NewState :: term().
-callback handle_query(Query :: term(), State :: term()) -> Reply :: term().
-callback handle_command(Command :: term(), State :: term()) -> NewState :: term().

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

-doc "Initiate device activity without waiting for transmission or delivery.".
-spec command(endpoint(), term()) -> ok.
command(Endpoint, Command) ->
    gen_server:cast(Endpoint, {command, Command, otel_ctx:get_current()}).

-doc "Read a snapshot of device state.".
-spec query(endpoint(), term()) -> term().
query(Endpoint, Query) ->
    gen_server:call(Endpoint, {query, Query}, 5000).

-spec init({module(), term()}) -> {ok, state()}.
init({Module, Args}) ->
    {ok, #state{module = Module, data = Module:init(Args)}}.

handle_call(
    {connect, Connection},
    _From,
    #state{module = Module, data = State, monitors = Monitors} = Server
) ->
    case Module:handle_connect(Connection, State) of
        {ok, Next} ->
            Updated = Monitors#{Connection => wire:monitor(Connection)},
            {reply, ok, Server#state{data = Next, monitors = Updated}};
        {error, _} = Error ->
            {reply, Error, Server}
    end;
handle_call(
    {disconnect, Connection},
    _From,
    #state{module = Module, data = State, monitors = Monitors} = Server
) ->
    case Module:handle_disconnect(Connection, State) of
        {ok, Next} ->
            {Monitor, Remaining} = maps:take(Connection, Monitors),
            erlang:demonitor(Monitor, [flush]),
            {reply, ok, Server#state{data = Next, monitors = Remaining}};
        {error, _} = Error ->
            {reply, Error, Server}
    end;
handle_call({query, Query}, _From, #state{module = Module, data = State} = Server) ->
    {reply, Module:handle_query(Query, State), Server}.

handle_info(
    {{'DOWN', Connection}, Monitor, process, _, _},
    #state{module = Module, data = State, monitors = Monitors} = Server
) ->
    {Monitor, Remaining} = maps:take(Connection, Monitors),
    Next = Module:handle_link_down(Connection, State),
    {noreply, Server#state{data = Next, monitors = Remaining}}.

handle_cast({on_receive, Connection, Frame}, #state{module = Module, data = State} = Server) ->
    Name = <<(atom_to_binary(Module))/binary, ".receive">>,
    Attributes = #{endpoint_pid => hauntstack_trace:pid(self())},
    Next = hauntstack_trace:with_frame(Frame, Name, Attributes, fun(Received) ->
        Module:handle_frame(Connection, Received, State)
    end),
    {noreply, Server#state{data = Next}};
handle_cast({command, Command, Context}, #state{module = Module, data = State} = Server) ->
    {Next, _} = otel_ctx:with_ctx(Context, fun() ->
        Module:handle_command(Command, State)
    end),
    {noreply, Server#state{data = Next}}.
