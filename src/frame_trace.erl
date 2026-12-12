-module(frame_trace).
-moduledoc "Simulator prefix outside the Ethernet CRC. Apply haunts only to the decoded frame.".

-export([encode/2, decode/1]).
-export_type([tag/0]).

-define(MAX_TRACE_ID, ((1 bsl 128) - 1)).
-define(MAX_PARENT_ID, ((1 bsl 64) - 1)).

-record #trace_tag{
    flags :: byte(),
    trace_id :: 1..?MAX_TRACE_ID,
    parent_id :: 1..?MAX_PARENT_ID
}.

-export_record([trace_tag]).

-type tag() :: none | #trace_tag{}.

-spec encode(tag(), binary()) -> binary().
encode(none, Frame) ->
    <<0, Frame/binary>>;
encode(#trace_tag{flags = Flags, trace_id = TraceId, parent_id = ParentId}, Frame) when
    is_integer(Flags),
    Flags >= 0,
    Flags =< 255,
    is_integer(TraceId),
    TraceId > 0,
    TraceId =< ?MAX_TRACE_ID,
    is_integer(ParentId),
    ParentId > 0,
    ParentId =< ?MAX_PARENT_ID
->
    <<1, Flags, TraceId:128, ParentId:64, Frame/binary>>;
encode(#trace_tag{}, _) ->
    error(badarg).

-spec decode(binary()) -> {ok, tag(), binary()} | {error, invalid_ethernet_message}.
decode(<<0, Frame/binary>>) ->
    {ok, none, Frame};
decode(<<1, Flags, TraceId:128, ParentId:64, Frame/binary>>) when TraceId > 0, ParentId > 0 ->
    {ok, #trace_tag{flags = Flags, trace_id = TraceId, parent_id = ParentId}, Frame};
decode(_) ->
    {error, invalid_ethernet_message}.
