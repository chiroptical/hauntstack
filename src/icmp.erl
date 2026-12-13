-module(icmp).
-moduledoc "ICMP echo requests and replies over IPv4.".

-export([request/3, reply/1, encode/1, decode/1, unpack/1]).
-export_type([
    unpacked/0,
    echo_request/0,
    echo_reply/0,
    echo/0,
    construction_error/0,
    decode_error/0
]).

-record #echo_header{
    operation :: request | reply,
    identifier :: 0..65535,
    sequence_number :: 0..65535
}.
-record #unpacked{header :: #echo_header{}, data :: binary()}.
-export_record([echo_header, unpacked]).
-type unpacked() :: #?MODULE:unpacked{}.

-record #echo_request{header :: #echo_header{}, data :: binary()}.
-record #echo_reply{header :: #echo_header{}, data :: binary()}.

-record #checksummed_message{
    type :: byte(),
    code :: byte(),
    body :: binary()
}.

-opaque echo_request() :: #echo_request{}.
-opaque echo_reply() :: #echo_reply{}.
-type echo() :: echo_request() | echo_reply().
-type construction_error() :: invalid_identifier | invalid_sequence_number | invalid_data.

-spec request(term(), term(), term()) -> {ok, echo_request()} | {error, construction_error()}.
request(Id, _, _) when not is_integer(Id); Id < 0; Id > 65535 ->
    {error, invalid_identifier};
request(_, Seq, _) when not is_integer(Seq); Seq < 0; Seq > 65535 ->
    {error, invalid_sequence_number};
request(_, _, Data) when not is_binary(Data) ->
    {error, invalid_data};
request(Id, Seq, Data) ->
    Header = #echo_header{operation = request, identifier = Id, sequence_number = Seq},
    {ok, #echo_request{header = Header, data = Data}}.

-spec reply(echo_request()) -> echo_reply().
reply(#echo_request{header = Header, data = Data}) ->
    #echo_reply{header = Header#echo_header{operation = reply}, data = Data}.

-spec unpack(echo()) -> unpacked().
unpack(#echo_request{header = Header, data = Data}) -> #unpacked{header = Header, data = Data};
unpack(#echo_reply{header = Header, data = Data}) -> #unpacked{header = Header, data = Data}.

-spec encode(echo()) -> binary().
encode(Echo) ->
    #unpacked{header = Header, data = Data} = unpack(Echo),
    #echo_header{operation = Operation, identifier = Id, sequence_number = Seq} = Header,
    Type =
        case Operation of
            request -> 8;
            reply -> 0
        end,
    Body = <<Id:16, Seq:16, Data/binary>>,
    Checksum = internet_checksum:compute(<<Type, 0, 0:16, Body/binary>>),
    <<Type, 0, Checksum/binary, Body/binary>>.

-type decode_error() :: invalid_icmp_message | invalid_checksum | invalid_echo.

-spec decode(binary()) -> {ok, echo()} | {error, decode_error()}.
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
    type = 8, code = 0, body = <<Id:16, Seq:16, Data/binary>>
}) ->
    Header = #echo_header{operation = request, identifier = Id, sequence_number = Seq},
    {ok, #echo_request{header = Header, data = Data}};
decode_echo(#checksummed_message{
    type = 0, code = 0, body = <<Id:16, Seq:16, Data/binary>>
}) ->
    Header = #echo_header{operation = reply, identifier = Id, sequence_number = Seq},
    {ok, #echo_reply{header = Header, data = Data}};
decode_echo(#checksummed_message{}) ->
    {error, invalid_echo}.
