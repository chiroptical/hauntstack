-module(icmp).
-moduledoc "ICMP echo requests and replies over IPv4.".

-export([request/3, reply/1, encode/1, decode/1]).
-export_record([echo]).

-record #echo{
    operation :: request | reply,
    identifier :: 0..65535,
    sequence_number :: 0..65535,
    data :: binary()
}.

-nominal echo() :: #echo{}.
-export_type([echo/0, decode_result/0]).

-spec request(0..65535, 0..65535, binary()) -> echo().
request(Id, Seq, Data) ->
    #echo{operation = request, identifier = Id, sequence_number = Seq, data = Data}.

-spec reply(echo()) -> echo().
reply(#echo{operation = request} = Request) ->
    Request#echo{operation = reply}.

-spec encode(echo()) -> binary().
encode(#echo{operation = Operation, identifier = Id, sequence_number = Seq, data = Data}) ->
    maybe
        true ?= is_uint16(Id),
        true ?= is_uint16(Seq),
        true ?= is_binary(Data),
        Type =
            case Operation of
                request -> 8;
                reply -> 0
            end,
        Body = <<Id:16, Seq:16, Data/binary>>,
        Checksum = internet_checksum:compute(<<Type, 0, 0:16, Body/binary>>),
        <<Type, 0, Checksum/binary, Body/binary>>
    else
        false -> error(badarg)
    end.

is_uint16(Value) ->
    is_integer(Value) andalso Value >= 0 andalso Value =< 65535.

-type decode_result() :: {ok, #echo{}} | {error, invalid_echo | invalid_checksum}.

-spec decode(binary()) -> decode_result().
decode(<<Type, 0, _:16, Id:16, Seq:16, Data/binary>> = Message) when Type =:= 8; Type =:= 0 ->
    case internet_checksum:compute(Message) of
        <<0:16>> ->
            Operation =
                case Type of
                    8 -> request;
                    0 -> reply
                end,
            {ok, #echo{operation = Operation, identifier = Id, sequence_number = Seq, data = Data}};
        _ ->
            {error, invalid_checksum}
    end;
decode(_) ->
    {error, invalid_echo}.
