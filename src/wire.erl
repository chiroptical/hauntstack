-module(wire).
-moduledoc """
A wire represents a connection between two network endpoints, e.g. network
interface cards NICs.

The connection has a `left` and `right` side, each can be `down` or `up`. The
sides have no semantic meaning they are used to determine the directionality of
data tranmission. For example, a frame sent to the left side will be received on
the right side.

All networking messages should use `wire:send/3` to relay information. These are
asynchronous messages and only do anything if both sides are plugged in and the
network endpoint `pid()` matches one of the sides.

A wire can be connected to anything that implements the `network_endpoint`
behavior.

# Future considerations

Add `connect/3` to connect both sides of a wire at once.
""".

-behavior(gen_server).

%% Public types
-export_type([
    link_status/0
]).

%% Public exports
-export([
    create/0,
    connect/2,
    disconnect/2,
    send/3
]).

%% 'gen_server' exports
-export([
    start_link/1,
    handle_cast/2,
    handle_info/2,
    handle_call/3,
    init/1,
    code_change/3,
    terminate/2
]).

create() ->
    Id = crypto:strong_rand_bytes(6),
    supervisor:start_child(wire_sup, [Id]).

-spec start_link(Id :: binary()) -> gen_server:start_ret().
start_link(Id) ->
    gen_server:start_link(?MODULE, Id, []).

-spec connect({Module :: atom(), Endpoint :: pid()}, Wire :: pid()) -> Reply :: term().
connect({Module, Endpoint}, Wire) ->
    gen_server:call(Wire, {connect, {Module, Endpoint}}, 5000).

-spec disconnect({Module :: atom(), Endpoint :: pid()}, Wire :: pid()) -> Reply :: term().
disconnect({Module, Endpoint}, Wire) ->
    gen_server:call(Wire, {disconnect, {Module, Endpoint}}, 5000).

-spec send({Module :: atom(), Endpoint :: pid()}, Wire :: pid(), Msg :: binary()) -> ok.
send({Module, Endpoint}, Wire, Msg) ->
    Attributes = #{
        ~"sender.pid" => hauntstack_trace:pid(Endpoint), ~"wire.pid" => hauntstack_trace:pid(Wire)
    },
    hauntstack_trace:send(Msg, Attributes, fun(Frame) ->
        gen_server:cast(Wire, {send, {Module, Endpoint}, Frame})
    end).

-record(link, {
    network_endpoint :: {Module :: atom(), Endpoint :: pid()}
}).

-type link_status() :: down | {up, #link{}}.

-record(state, {id :: binary(), left :: link_status(), right :: link_status()}).

-type state() :: #state{}.

-spec init(binary()) -> {ok, state()}.
init(Id) ->
    {ok, #state{id = Id, left = down, right = down}}.

handle_info(_Msg, State) ->
    {noreply, State}.

handle_cast({send, Sender, Msg}, #state{left = {up, Left}, right = {up, Right}} = State) ->
    Attributes = #{
        ~"wire.id" => binary:encode_hex(State#state.id),
        ~"wire.pid" => hauntstack_trace:pid(self())
    },
    hauntstack_trace:with_frame(Msg, ~"wire.deliver", Attributes, fun(Frame) ->
        case {Left#link.network_endpoint, Right#link.network_endpoint} of
            {Sender, Other} -> network_endpoint:deliver(Other, self(), Frame);
            {Other, Sender} -> network_endpoint:deliver(Other, self(), Frame);
            _ -> ok
        end
    end),
    {noreply, State};
handle_cast({send, _, _}, State) ->
    {noreply, State}.

handle_call({connect, Endpoint}, _From, #state{left = down} = State) ->
    connect_side(Endpoint, State, State#state{left = {up, #link{network_endpoint = Endpoint}}});
handle_call({connect, Endpoint}, _From, #state{right = down} = State) ->
    connect_side(Endpoint, State, State#state{right = {up, #link{network_endpoint = Endpoint}}});
handle_call({connect, _Endpoint}, _From, State) ->
    {reply, {error, wire_fully_connected}, State};
handle_call(
    {disconnect, Endpoint}, _From, #state{left = {up, #link{network_endpoint = Endpoint}}} = State
) ->
    disconnect_side(Endpoint, State, State#state{left = down});
handle_call(
    {disconnect, Endpoint}, _From, #state{right = {up, #link{network_endpoint = Endpoint}}} = State
) ->
    disconnect_side(Endpoint, State, State#state{right = down});
handle_call({disconnect, _Endpoint}, _From, State) ->
    {reply, {error, wire_not_connected}, State}.

connect_side(Endpoint, State, Connected) ->
    case network_endpoint:notify_connect(Endpoint, self()) of
        ok -> {reply, ok, Connected};
        _ -> {reply, {error, unable_to_connect_wire}, State}
    end.

disconnect_side(Endpoint, State, Disconnected) ->
    case network_endpoint:notify_disconnect(Endpoint, self()) of
        ok -> {reply, ok, Disconnected};
        _ -> {reply, {error, unable_to_disconnect_wire}, State}
    end.

code_change(_OldVersion, State, _Extra) ->
    {ok, State}.

terminate(_Reason, _State) ->
    ok.
