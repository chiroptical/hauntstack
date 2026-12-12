-module(icmp).
-moduledoc "ICMP echo requests and replies over IPv4.".

-export([request/3, reply/1, encode/1, decode/1]).
-export_type([
    echo_request/0,
    echo_reply/0,
    echo/0,
    echo_fields/0,
    request_error/0,
    encode_error/0,
    decode_error/0,
    decode_result/0
]).

-record #echo_fields{
    identifier :: 0..65535,
    sequence_number :: 0..65535,
    data :: binary()
}.

-record #checksummed_message{
    type :: byte(),
    code :: byte(),
    body :: binary()
}.

-opaque echo_fields() :: #echo_fields{}.
-type echo_request() :: {request, echo_fields()}.
-type echo_reply() :: {reply, echo_fields()}.
-type echo() :: echo_request() | echo_reply().
-type request_error() :: invalid_identifier | invalid_sequence_number | invalid_data.

-spec request(term(), term(), term()) -> {ok, echo_request()} | {error, request_error()}.
request(Id, _, _) when not is_integer(Id); Id < 0; Id > 65535 ->
    {error, invalid_identifier};
request(_, Seq, _) when not is_integer(Seq); Seq < 0; Seq > 65535 ->
    {error, invalid_sequence_number};
request(_, _, Data) when not is_binary(Data) ->
    {error, invalid_data};
request(Id, Seq, Data) ->
    {ok, {request, #echo_fields{identifier = Id, sequence_number = Seq, data = Data}}}.

-spec reply(echo_request()) -> echo_reply().
reply({request, #echo_fields{} = Fields}) ->
    {reply, Fields}.

-type encode_error() :: invalid_operation.

-spec encode(echo()) -> {ok, binary()} | {error, encode_error()}.
encode({Operation, #echo_fields{identifier = Id, sequence_number = Seq, data = Data}}) ->
    maybe
        {ok, Type} ?= maps:find(Operation, #{request => 8, reply => 0}),
        Body = <<Id:16, Seq:16, Data/binary>>,
        Checksum = internet_checksum:compute(<<Type, 0, 0:16, Body/binary>>),
        {ok, <<Type, 0, Checksum/binary, Body/binary>>}
    else
        error -> {error, invalid_operation}
    end.

-type decode_error() :: invalid_icmp_message | invalid_checksum | invalid_echo.
-type decode_result() :: {ok, echo()} | {error, decode_error()}.

-spec decode(binary()) -> decode_result().
decode(Message) ->
    maybe
        {ok, Checksummed} ?= parse_checksum(Message),
        decode_echo(Checksummed)
    end.

parse_checksum(<<Type, Code, _:16, Body/binary>> = Message) ->
    case internet_checksum:compute(Message) of
        <<0:16>> ->
            {ok, #checksummed_message{type = Type, code = Code, body = Body}};
        _ ->
            {error, invalid_checksum}
    end;
parse_checksum(_) ->
    {error, invalid_icmp_message}.

decode_echo(#checksummed_message{
    type = Type, code = 0, body = <<Id:16, Seq:16, Data/binary>>
}) when Type =:= 8; Type =:= 0 ->
    Operation =
        case Type of
            8 -> request;
            0 -> reply
        end,
    {ok, {Operation, #echo_fields{identifier = Id, sequence_number = Seq, data = Data}}};
decode_echo(#checksummed_message{}) ->
    {error, invalid_echo}.
