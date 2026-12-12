-module(wire).
-moduledoc """
A wire connects two network endpoints. Each attachment gets its own handle,
even when both ends connect to the same switch. Sending is asynchronous.
The wire drops frames from expired handles or when the other end is down.
""".

-behavior(gen_server).

-export_type([connection/0, endpoint/0]).
-export([create/0, connect/2, disconnect/1, send/2, monitor/1]).
-export([
    start_link/1, handle_cast/2, handle_info/2, handle_call/3, init/1, code_change/3, terminate/2
]).

-type endpoint() :: {module(), pid()}.

-record #connection{
    wire :: pid(),
    endpoint :: endpoint(),
    reference :: reference()
}.

-opaque connection() :: #connection{}.
-type link_status() :: down | {up, #connection{}}.

-record #state{id :: binary(), left :: link_status(), right :: link_status()}.
-type state() :: #state{}.

create() ->
    Id = crypto:strong_rand_bytes(6),
    supervisor:start_child(wire_sup, [Id]).

-spec start_link(Id :: binary()) -> gen_server:start_ret().
start_link(Id) ->
    gen_server:start_link(?MODULE, Id, []).

-spec connect(endpoint(), pid()) ->
    {ok, connection()} | {error, wire_fully_connected | unable_to_connect_wire}.
connect(Endpoint, Wire) ->
    gen_server:call(Wire, {connect, Endpoint}, 5000).

-spec disconnect(connection()) ->
    ok | {error, wire_not_connected | unable_to_disconnect_wire}.
disconnect(#connection{wire = Wire} = Connection) ->
    gen_server:call(Wire, {disconnect, Connection}, 5000).

-doc "Monitor one attachment. A looped wire has a distinct handle at each port.".
-spec monitor(connection()) -> reference().
monitor(#connection{wire = Wire} = Connection) ->
    erlang:monitor(process, Wire, [{tag, {'DOWN', Connection}}]).

-spec send(connection(), binary()) -> ok.
send(#connection{wire = Wire, endpoint = {_, Sender}} = Connection, Msg) ->
    Attributes = #{
        sender_pid => hauntstack_trace:pid(Sender), wire_pid => hauntstack_trace:pid(Wire)
    },
    hauntstack_trace:send(Sender, Msg, Attributes, fun(Frame) ->
        gen_server:cast(Wire, {send, Connection, Frame})
    end).

-spec init(binary()) -> {ok, state()}.
init(Id) ->
    ok = proc_lib:set_label(<<"wire ", (binary:encode_hex(Id))/binary>>),
    {ok, #state{id = Id, left = down, right = down}}.

handle_info(_Msg, State) ->
    {noreply, State}.

handle_cast({send, Source, Msg}, #state{left = {up, Source}, right = {up, Other}} = State) ->
    deliver(Other, Msg, State),
    {noreply, State};
handle_cast({send, Source, Msg}, #state{right = {up, Source}, left = {up, Other}} = State) ->
    deliver(Other, Msg, State),
    {noreply, State};
handle_cast({send, _, Msg}, #state{id = Id, left = Left, right = Right} = State) ->
    Reason =
        case {Left, Right} of
            {{up, _}, {up, _}} -> ~"stale_connection";
            _ -> ~"disconnected"
        end,
    Attributes = #{wire_id => binary:encode_hex(Id), reason => Reason},
    hauntstack_trace:with_frame(Msg, ~"wire.send", Attributes, fun(_) ->
        hauntstack_trace:event(wire_dropped, Attributes)
    end),
    {noreply, State}.

deliver(#connection{endpoint = Endpoint} = Connection, Msg, #state{id = Id}) ->
    Attributes = #{
        wire_id => binary:encode_hex(Id), wire_pid => hauntstack_trace:pid(self())
    },
    hauntstack_trace:with_frame(Msg, ~"wire.deliver", Attributes, fun(Frame) ->
        network_endpoint:deliver(Endpoint, Connection, Frame)
    end).

handle_call({connect, _}, _From, #state{left = {up, _}, right = {up, _}} = State) ->
    {reply, {error, wire_fully_connected}, State};
handle_call({connect, Endpoint}, _From, State) ->
    Connection = #connection{wire = self(), endpoint = Endpoint, reference = make_ref()},
    case network_endpoint:notify_connect(Endpoint, Connection) of
        ok ->
            Next =
                case State#state.left of
                    down -> State#state{left = {up, Connection}};
                    {up, _} -> State#state{right = {up, Connection}}
                end,
            {reply, {ok, Connection}, Next};
        {error, _} ->
            {reply, {error, unable_to_connect_wire}, State}
    end;
handle_call({disconnect, Connection}, _From, #state{left = {up, Connection}} = State) ->
    disconnect_side(Connection, State, State#state{left = down});
handle_call({disconnect, Connection}, _From, #state{right = {up, Connection}} = State) ->
    disconnect_side(Connection, State, State#state{right = down});
handle_call({disconnect, _Connection}, _From, State) ->
    {reply, {error, wire_not_connected}, State}.

disconnect_side(#connection{endpoint = Endpoint} = Connection, State, Disconnected) ->
    case network_endpoint:notify_disconnect(Endpoint, Connection) of
        ok -> {reply, ok, Disconnected};
        {error, _} -> {reply, {error, unable_to_disconnect_wire}, State}
    end.

code_change(_OldVersion, State, _Extra) ->
    {ok, State}.

terminate(_Reason, _State) ->
    ok.
