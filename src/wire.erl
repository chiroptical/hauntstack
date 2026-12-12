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
    connection/0,
    link_status/0
]).

-type connection() :: {pid(), left | right}.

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
disconnect(Endpoint, Wire) ->
    try
        gen_server:call(Wire, {disconnect, Endpoint}, 5000)
    catch
        exit:{noproc, _} ->
            case network_endpoint:notify_disconnect(Endpoint, {Wire, left}) of
                ok -> ok;
                {error, _} -> network_endpoint:notify_disconnect(Endpoint, {Wire, right})
            end
    end.

-spec send({Module :: atom(), Endpoint :: pid()}, Wire :: pid() | connection(), Msg :: binary()) ->
    ok.
send(Sender, {Wire, Side}, Msg) ->
    send(Sender, Wire, Side, Msg);
send(Sender, Wire, Msg) ->
    send(Sender, Wire, either, Msg).

send({Module, Endpoint}, Wire, Side, Msg) ->
    Attributes = #{
        sender_pid => hauntstack_trace:pid(Endpoint), wire_pid => hauntstack_trace:pid(Wire)
    },
    hauntstack_trace:send(Endpoint, Msg, Attributes, fun(Frame) ->
        gen_server:cast(Wire, {send, {Module, Endpoint}, Side, Frame})
    end).

-record(link, {
    network_endpoint :: {Module :: atom(), Endpoint :: pid()}
}).

-type link_status() :: down | {up, #link{}}.

-record(state, {id :: binary(), left :: link_status(), right :: link_status()}).

-type state() :: #state{}.

-spec init(binary()) -> {ok, state()}.
init(Id) ->
    ok = proc_lib:set_label(<<"wire ", (binary:encode_hex(Id))/binary>>),
    {ok, #state{id = Id, left = down, right = down}}.

handle_info(_Msg, State) ->
    {noreply, State}.

handle_cast(
    {send, Sender, Side, Msg}, #state{id = Id, left = {up, Left}, right = {up, Right}} = State
) ->
    case {Left#link.network_endpoint, Right#link.network_endpoint} of
        {Sender, Other} when Side =:= left; Side =:= either ->
            deliver(Other, right, Msg, State);
        {Other, Sender} when Side =:= right; Side =:= either ->
            deliver(Other, left, Msg, State);
        _ ->
            Attributes = #{wire_id => binary:encode_hex(Id), reason => ~"unknown_sender"},
            hauntstack_trace:with_frame(Msg, ~"wire.send", Attributes, fun(_) ->
                hauntstack_trace:event(wire_dropped, Attributes)
            end)
    end,
    {noreply, State};
handle_cast({send, _, _, Msg}, #state{id = Id} = State) ->
    Attributes = #{wire_id => binary:encode_hex(Id), reason => ~"disconnected"},
    hauntstack_trace:with_frame(Msg, ~"wire.send", Attributes, fun(_) ->
        hauntstack_trace:event(wire_dropped, Attributes)
    end),
    {noreply, State}.

deliver(Endpoint, Side, Msg, #state{id = Id}) ->
    Attributes = #{
        wire_id => binary:encode_hex(Id), wire_pid => hauntstack_trace:pid(self())
    },
    hauntstack_trace:with_frame(Msg, ~"wire.deliver", Attributes, fun(Frame) ->
        network_endpoint:deliver(Endpoint, {self(), Side}, Frame)
    end).

handle_call({connect, Endpoint}, _From, #state{left = down} = State) ->
    Link = #link{network_endpoint = Endpoint},
    connect_side(Endpoint, left, State, State#state{left = {up, Link}});
handle_call({connect, Endpoint}, _From, #state{right = down} = State) ->
    Link = #link{network_endpoint = Endpoint},
    connect_side(Endpoint, right, State, State#state{right = {up, Link}});
handle_call({connect, _Endpoint}, _From, State) ->
    {reply, {error, wire_fully_connected}, State};
handle_call(
    {disconnect, Endpoint}, _From, #state{left = {up, #link{network_endpoint = Endpoint}}} = State
) ->
    disconnect_side(Endpoint, left, State, State#state{left = down});
handle_call(
    {disconnect, Endpoint}, _From, #state{right = {up, #link{network_endpoint = Endpoint}}} = State
) ->
    disconnect_side(Endpoint, right, State, State#state{right = down});
handle_call({disconnect, _Endpoint}, _From, State) ->
    {reply, {error, wire_not_connected}, State}.

connect_side(Endpoint, Side, State, Connected) ->
    case network_endpoint:notify_connect(Endpoint, {self(), Side}) of
        ok -> {reply, ok, Connected};
        _ -> {reply, {error, unable_to_connect_wire}, State}
    end.

disconnect_side(Endpoint, Side, State, Disconnected) ->
    case network_endpoint:notify_disconnect(Endpoint, {self(), Side}) of
        ok -> {reply, ok, Disconnected};
        _ -> {reply, {error, unable_to_disconnect_wire}, State}
    end.

code_change(_OldVersion, State, _Extra) ->
    {ok, State}.

terminate(_Reason, _State) ->
    ok.
