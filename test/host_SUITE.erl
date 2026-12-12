-module(host_SUITE).

-include_lib("eunit/include/eunit.hrl").

-export([frame_delivery/1]).

-export([
    all/0,
    init_per_suite/1,
    end_per_suite/1
]).

all() ->
    [frame_delivery].

frame_delivery(_Config) ->
    {ok, WirePid} = wire:create(),
    {ok, HostOnePid} = host:create(<<1:32>>),
    {ok, HostTwoPid} = host:create(<<2:32>>),
    {ok, _} = host:connect(HostOnePid, WirePid),
    {ok, _} = host:connect(HostTwoPid, WirePid),
    {ok, MacOne} = host:get_mac(HostOnePid),
    {ok, MacTwo} = host:get_mac(HostTwoPid),
    {ok, Frame} = ethernet:encode(MacOne, MacTwo, binary:copy(~"a", 46), ethernet:options(ipv4)),
    ok = host:send(HostOnePid, Frame),
    ok = wait_for:dispatch(HostOnePid),
    ok = wait_for:delivery(WirePid),
    {ok, [Received]} = host:get_buffer(HostTwoPid),
    {ok, OneBuffer} = host:get_buffer(HostOnePid),
    ?assertEqual([], OneBuffer),
    ?assertEqual(ethernet:decode(Frame), ethernet:decode(Received)).

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(hauntstack),
    Config.

end_per_suite(_Config) ->
    ok = application:stop(hauntstack),
    ok.
