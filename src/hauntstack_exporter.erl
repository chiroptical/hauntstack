-module(hauntstack_exporter).
-moduledoc "Export spans grouped by `device.name`, one `service.name` per device.".

-behavior(otel_exporter_traces).

-include_lib("opentelemetry/include/otel_span.hrl").

-export([init/1, export/3, shutdown/1]).

-export_type([inner/0]).

-type inner() :: {module(), term()}.

-spec init(#{inner := {module(), term()}}) -> {ok, inner()} | ignore.
init(#{inner := Inner}) ->
    case otel_exporter:init(Inner) of
        undefined -> ignore;
        Exporter -> {ok, Exporter}
    end.

-spec export(ets:tab(), otel_resource:t(), inner()) -> ok | failed_retryable | failed_not_retryable.
export(Tab, Resource, Inner) ->
    Groups = ets:foldl(fun group/2, #{}, Tab),
    maps:fold(
        fun(Device, Spans, Previous) ->
            Result = export_group(Inner, device_resource(Device, Resource), Spans),
            combine(Result, Previous)
        end,
        ok,
        Groups
    ).

%% A permanently failed group makes retrying the entire batch futile.
combine(failed_not_retryable, _) -> failed_not_retryable;
combine(_, failed_not_retryable) -> failed_not_retryable;
combine(failed_retryable, _) -> failed_retryable;
combine(_, Previous) -> Previous.

-spec shutdown(inner()) -> ok.
shutdown(Inner) ->
    otel_exporter_traces:shutdown(Inner).

group(#span{attributes = Attributes} = Span, Groups) ->
    Device = maps:get(~"device.name", attributes_map(Attributes), none),
    maps:update_with(Device, fun(Spans) -> [Span | Spans] end, [Span], Groups).

attributes_map(undefined) -> #{};
attributes_map(Attributes) -> otel_attributes:map(Attributes).

device_resource(none, Resource) ->
    Resource;
device_resource(Device, Resource) ->
    otel_resource:merge(otel_resource:create(#{'service.name' => Device}), Resource).

export_group(Inner, Resource, Spans) ->
    Tab = ets:new(group, [public, duplicate_bag, {keypos, #span.instrumentation_scope}]),
    try
        true = ets:insert(Tab, Spans),
        otel_exporter_traces:export(Inner, Tab, Resource)
    after
        ets:delete(Tab)
    end.
