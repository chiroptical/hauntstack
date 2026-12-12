-module(network_endpoint).
-moduledoc """
A network endpoint is a behavior to unify the interface for building network
topology and sending messages over connected endpoints. All endpoints are
connected by wires which control the flow of information in the network.

The module `network_interface_card` implements this behavior which allows us to
write code like,

```erlang
{ok, Wire} = wire:create(),
{ok, Nic} = network_interface_card:create(<<0, 0, 0, 1>>),
ok = network_interface_card:connect(Nic, Wire),
{ok, Peer} = network_interface_card:create(<<0, 0, 0, 2>>),
ok = network_interface_card:connect(Peer, Wire),
{ok, SrcMac} = network_interface_card:get_mac(Nic),
{ok, DestMac} = network_interface_card:get_mac(Peer),
Payload = <<"hello world", 0:280>>,
{ok, Frame} = ethernet:encode(SrcMac, DestMac, Payload, ethernet:options(ipv4)),
ok = network_interface_card:send(Nic, Wire, Frame).
```

# Future considerations

May want to narrow the return type for the synchronous calls. It will simplify
handling `wire.erl` when these callbacks fail, e.g. if it is already connected
to another wire.
""".

-behavior(gen_server).

-export([start_link/2, init/1, handle_call/3, handle_cast/2]).
-export([notify_connect/2, notify_disconnect/2, deliver/3]).

-doc """
A synchronous call to `wire:connect/2`, most implementations of this callback
will be,

```erlang
connect(Endpoint, Wire) ->
    wire:connect({?MODULE, Endpoint}, Wire).
```
""".
-callback connect(Endpoint :: pid(), Wire :: pid()) -> Reply :: term().

-doc """
A synchronous call to `wire:disconnect/2`, most implementations of this callback
will be,

```erlang
disconnect(Endpoint, Wire) ->
    wire:disconnect({?MODULE, Endpoint}, Wire).
```
""".
-callback disconnect(Endpoint :: pid(), Wire :: pid()) -> Reply :: term().

-doc """
A synchronous callback for a network endpoint to determine how it wants to store
the wire and the side attached to this endpoint.
""".
-callback on_connect(Endpoint :: pid(), Connection :: wire:connection()) -> Reply :: term().

-doc """
A synchronous callback for a network endpoint to drop its' knowledge of a
previously connected wire.
""".
-callback on_disconnect(Endpoint :: pid(), Connection :: wire:connection()) -> Reply :: term().

-doc """
An asynchronous call to `wire:send/3`, most implementations of this callback
will be,

```erlang
send(Endpoint, Connection, Msg) ->
    wire:send({?MODULE, Endpoint}, Connection, Msg).
```
""".
-callback send(Endpoint :: pid(), Connection :: wire:connection(), Msg :: binary()) -> ok.

-doc """
An asynchronous callback to handle a message transmitted over a wire.
""".
-callback on_receive(Endpoint :: pid(), Connection :: wire:connection(), Msg :: binary()) -> ok.

%% Endpoints started with start_link/2 get a receive span around handle_frame/3.
-callback init(term()) -> {ok, term()}.
-callback handle_frame(wire:connection(), binary(), State :: term()) -> {noreply, term()}.
-callback handle_call(term(), gen_server:from(), State :: term()) -> {reply, term(), term()}.

-record #state{module :: module(), data :: term()}.
-type state() :: #state{}.

start_link(Module, Args) ->
    gen_server:start_link(?MODULE, {Module, Args}, []).

-spec init({module(), term()}) -> {ok, state()}.
init({Module, Args}) ->
    {ok, State} = Module:init(Args),
    {ok, #state{module = Module, data = State}}.

handle_call(Request, From, #state{module = Module, data = State} = Server) ->
    {reply, Reply, Next} = Module:handle_call(Request, From, State),
    {reply, Reply, Server#state{data = Next}}.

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
