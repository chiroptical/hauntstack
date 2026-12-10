-module(frame_trace).
-moduledoc "Hauntstack's optional trace tag between the frame checksum and payload.".

-export([encode/2, decode/1]).
-export_type([tag/0]).

-type tag() :: none | {byte(), pos_integer(), pos_integer()}.

-spec encode(tag(), binary()) -> binary().
encode(none, Payload) ->
    <<0, Payload/binary>>;
encode({Flags, TraceId, ParentId}, Payload) ->
    <<1, Flags, TraceId:128, ParentId:64, Payload/binary>>.

-spec decode(binary()) -> {ok, tag(), binary()} | {error, invalid_ethernet_message}.
decode(<<0, Payload/binary>>) ->
    {ok, none, Payload};
decode(<<1, Flags, TraceId:128, ParentId:64, Payload/binary>>) when TraceId > 0, ParentId > 0 ->
    {ok, {Flags, TraceId, ParentId}, Payload};
decode(_) ->
    {error, invalid_ethernet_message}.
