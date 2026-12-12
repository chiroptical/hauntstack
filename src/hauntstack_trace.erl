-module(hauntstack_trace).
-moduledoc "Propagate an OpenTelemetry span across a simulated hardware hop.".

-import_record(frame_trace, [trace_tag]).

-include_lib("opentelemetry_api/include/opentelemetry.hrl").

-export([
    send/3,
    send/4,
    stamp/1,
    with_frame/4,
    event/2,
    span/3,
    set_attributes/1,
    pid/1,
    mac/1,
    ip/1
]).

-export_type([event/0, attribute/0, attributes/0]).

-type event() ::
    arp_request_send
    | arp_request_receive
    | arp_reply_send
    | arp_reply_receive
    | host_dropped
    | host_frame_not_for_us
    | ethernet_decode_failed
    | wire_dropped
    | mac_learned
    | mac_moved
    | switch_cam_hit
    | switch_cam_miss
    | switch_broadcast
    | switch_filtered.

-type attribute() ::
    host_mac
    | host_ip
    | arp_requester_mac
    | arp_requester_ip
    | arp_responder_mac
    | arp_responder_ip
    | arp_sender_ip
    | arp_target_ip
    | wire_id
    | wire_pid
    | sender_pid
    | endpoint_pid
    | mac
    | port
    | cam_size
    | destination_mac
    | ingress_port
    | egress_port
    | egress_count
    | reason.

-type attributes() :: #{attribute() => term()}.

-spec span(unicode:unicode_binary(), attributes(), fun(() -> T)) -> T.
span(Name, Attributes, Fun) ->
    otel_tracer:with_span(
        opentelemetry:get_application_tracer(?MODULE),
        Name,
        #{attributes => process_attributes(self(), Attributes)},
        fun(_) -> Fun() end
    ).

-spec set_attributes(attributes()) -> boolean().
set_attributes(Attributes) ->
    otel_span:set_attributes(otel_tracer:current_span_ctx(), attribute_names(Attributes)).

process_attributes(Pid, Attributes) when node(Pid) =:= node() ->
    Named = attribute_names(Attributes),
    case process_info(Pid, message_queue_len) of
        {message_queue_len, QueueLen} ->
            Base = Named#{~"process.message_queue_len" => QueueLen},
            case proc_lib:get_label(Pid) of
                Name when is_binary(Name) -> Base#{~"device.name" => Name};
                _ -> Base
            end;
        undefined ->
            Named
    end;
process_attributes(_, Attributes) ->
    attribute_names(Attributes).

attribute_names(Attributes) ->
    maps:fold(fun(Key, Value, Acc) -> Acc#{attribute_name(Key) => Value} end, #{}, Attributes).

attribute_name(host_mac) -> ~"host.mac";
attribute_name(host_ip) -> ~"host.ip";
attribute_name(arp_requester_mac) -> ~"arp.requester.mac";
attribute_name(arp_requester_ip) -> ~"arp.requester.ip";
attribute_name(arp_responder_mac) -> ~"arp.responder.mac";
attribute_name(arp_responder_ip) -> ~"arp.responder.ip";
attribute_name(arp_sender_ip) -> ~"arp.sender.ip";
attribute_name(arp_target_ip) -> ~"arp.target.ip";
attribute_name(wire_id) -> ~"wire.id";
attribute_name(wire_pid) -> ~"wire.pid";
attribute_name(sender_pid) -> ~"sender.pid";
attribute_name(endpoint_pid) -> ~"endpoint.pid";
attribute_name(mac) -> ~"mac";
attribute_name(port) -> ~"port";
attribute_name(cam_size) -> ~"cam.size";
attribute_name(destination_mac) -> ~"destination.mac";
attribute_name(ingress_port) -> ~"ingress.port";
attribute_name(egress_port) -> ~"egress.port";
attribute_name(egress_count) -> ~"egress.count";
attribute_name(reason) -> ~"reason".

event_name(arp_request_send) -> ~"arp.request.send";
event_name(arp_request_receive) -> ~"arp.request.receive";
event_name(arp_reply_send) -> ~"arp.reply.send";
event_name(arp_reply_receive) -> ~"arp.reply.receive";
event_name(host_dropped) -> ~"host.dropped";
event_name(host_frame_not_for_us) -> ~"host.frame.not_for_us";
event_name(ethernet_decode_failed) -> ~"ethernet.decode.failed";
event_name(wire_dropped) -> ~"wire.dropped";
event_name(mac_learned) -> ~"mac.learned";
event_name(mac_moved) -> ~"mac.moved";
event_name(switch_cam_hit) -> ~"switch.cam.hit";
event_name(switch_cam_miss) -> ~"switch.cam.miss";
event_name(switch_broadcast) -> ~"switch.broadcast";
event_name(switch_filtered) -> ~"switch.filtered".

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
            Tag = #trace_tag{flags = Flags, trace_id = TraceId, parent_id = Parent},
            ethernet:set_trace_tag(Frame, Tag);
        _ ->
            Frame
    end.

with_frame(Frame, Name, Attributes, Handle) ->
    case ethernet:trace_tag(Frame) of
        none ->
            Handle(Frame);
        #trace_tag{flags = Flags, trace_id = TraceId, parent_id = ParentId} ->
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

-spec event(event(), attributes()) -> boolean().
event(Name, Attributes) ->
    otel_span:add_event(
        otel_tracer:current_span_ctx(), event_name(Name), attribute_names(Attributes)
    ).
