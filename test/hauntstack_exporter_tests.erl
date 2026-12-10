-module(hauntstack_exporter_tests).
-include_lib("eunit/include/eunit.hrl").
-include_lib("opentelemetry/include/otel_span.hrl").

-export([export/3]).

group_results_test() ->
    Tab = ets:new(spans, [duplicate_bag]),
    try
        lists:foreach(
            fun(Name) ->
                Attrs = otel_attributes:new(#{~"device.name" => Name}, 8, infinity),
                true = ets:insert(Tab, #span{name = Name, attributes = Attrs})
            end,
            [~"left", ~"right"]
        ),
        check_groups(Tab, success, ok, ok),
        check_groups(Tab, success, failed_retryable, failed_retryable),
        check_groups(Tab, failed_not_retryable, failed_retryable, failed_not_retryable)
    after
        ets:delete(Tab)
    end.

check_groups(Tab, Left, Right, Expected) ->
    Results = #{~"left" => Left, ~"right" => Right},
    Resource = otel_resource:create(#{'service.name' => ~"default"}),
    ?assertEqual(Expected, hauntstack_exporter:export(Tab, Resource, {?MODULE, Results})),
    lists:foreach(
        fun(Name) ->
            receive
                {exported, Name} -> ok
            after 0 -> error({missing_group, Name})
            end
        end,
        maps:keys(Results)
    ).

export(Tab, Resource, Results) ->
    [#span{name = Name}] = ets:tab2list(Tab),
    #{'service.name' := Name} = otel_attributes:map(otel_resource:attributes(Resource)),
    self() ! {exported, Name},
    maps:get(Name, Results).
