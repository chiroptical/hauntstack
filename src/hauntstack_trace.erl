-module(hauntstack_trace).
-moduledoc "Propagate an OpenTelemetry span across a simulated hardware hop.".

-include_lib("opentelemetry_api/include/opentelemetry.hrl").

-export([send/3, send/4, stamp/1, with_frame/4, event/2, span/3, pid/1, mac/1, ip/1]).

-spec span(unicode:unicode_binary(), map(), fun(() -> T)) -> T.
span(Name, Attributes, Fun) ->
    otel_tracer:with_span(
        opentelemetry:get_application_tracer(?MODULE),
        Name,
        #{attributes => process_attributes(self(), Attributes)},
        fun(_) -> Fun() end
    ).

process_attributes(Pid, Attributes) when node(Pid) =:= node() ->
    case process_info(Pid, message_queue_len) of
        {message_queue_len, QueueLen} ->
            Base = Attributes#{~"process.message_queue_len" => QueueLen},
            case proc_lib:get_label(Pid) of
                Name when is_binary(Name) -> Base#{~"device.name" => Name};
                _ -> Base
            end;
        undefined ->
            Attributes
    end;
process_attributes(_, Attributes) ->
    Attributes.

pid(Pid) ->
    list_to_binary(pid_to_list(Pid)).

mac(Mac) ->
    iolist_to_binary(lists:join(":", [binary:encode_hex(<<B>>) || <<B>> <:= Mac])).

ip(Ip) ->
    iolist_to_binary(lists:join(".", [integer_to_binary(B) || <<B>> <:= Ip])).

send(Frame, Attributes, Dispatch) ->
    send(self(), Frame, Attributes, Dispatch).

send(Sender, Frame, Attributes, Dispatch) ->
    case otel_span:is_valid(otel_tracer:current_span_ctx()) of
        true ->
            Dispatch(stamp(Frame));
        false ->
            Tracer = opentelemetry:get_application_tracer(?MODULE),
            Options = #{attributes => process_attributes(Sender, Attributes)},
            otel_tracer:with_span(Tracer, ~"frame.send", Options, fun(_) ->
                Dispatch(stamp(Frame))
            end)
    end.

stamp(Frame) ->
    case otel_tracer:current_span_ctx() of
        #span_ctx{trace_id = TraceId, span_id = Parent, trace_flags = Flags} when
            TraceId > 0, Parent > 0
        ->
            ethernet:set_trace_tag(Frame, {Flags, TraceId, Parent});
        _ ->
            Frame
    end.

with_frame(Frame, Name, Attributes, Handle) ->
    case ethernet:trace_tag(Frame) of
        none ->
            Handle(Frame);
        {Flags, TraceId, ParentId} ->
            Parent = otel_tracer:from_remote_span(TraceId, ParentId, Flags),
            Context = otel_tracer:set_current_span(otel_ctx:new(), Parent),
            Token = otel_ctx:attach(Context),
            try
                otel_tracer:with_span(
                    opentelemetry:get_application_tracer(?MODULE),
                    Name,
                    #{attributes => process_attributes(self(), Attributes)},
                    fun(_) -> Handle(Frame) end
                )
            after
                otel_ctx:detach(Token)
            end
    end.

event(Name, Attributes) ->
    otel_span:add_event(otel_tracer:current_span_ctx(), Name, Attributes).
