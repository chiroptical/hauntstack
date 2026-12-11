-module(frame_trace).
-moduledoc "Simulator prefix outside the Ethernet CRC. Apply haunts only to the decoded frame.".

-export([encode/2, decode/1]).
-export_type([tag/0]).

-type tag() :: none | {byte(), pos_integer(), pos_integer()}.

-spec encode(tag(), binary()) -> binary().
encode(none, Frame) ->
    <<0, Frame/binary>>;
encode({Flags, TraceId, ParentId}, Frame) ->
    <<1, Flags, TraceId:128, ParentId:64, Frame/binary>>.

-spec decode(binary()) -> {ok, tag(), binary()} | {error, invalid_ethernet_message}.
decode(<<0, Frame/binary>>) ->
    {ok, none, Frame};
decode(<<1, Flags, TraceId:128, ParentId:64, Frame/binary>>) when TraceId > 0, ParentId > 0 ->
    {ok, {Flags, TraceId, ParentId}, Frame};
decode(_) ->
    {error, invalid_ethernet_message}.
