-module(host_SUITE).

-import_record(ethernet, [frame]).
-import_record(ipv4, [ipv4_datagram]).

-include_lib("eunit/include/eunit.hrl").

-export([frame_delivery/1, echo_exchange/1, pending_order/1, disconnect_discards_pending/1]).

-export([
    all/0,
    init_per_suite/1,
    end_per_suite/1
]).

all() ->
    [frame_delivery, echo_exchange, pending_order, disconnect_discards_pending].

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

echo_exchange(_Config) ->
    Source = <<1:32>>,
    Target = <<2:32>>,
    {ok, Wire} = wire:create(),
    {ok, A} = host:create(Source),
    {ok, B} = host:create(Target),
    {ok, _} = host:connect(A, Wire),
    {ok, _} = host:connect(B, Wire),

    {ok, First} = icmp:request(42, 1, ~"hello"),
    ok = host:send_echo_request(A, Target, First),
    ok = exchange(A, Wire, B),
    ok = exchange(A, Wire, B),
    {ok, [Request, Arp]} = host:get_buffer(B),
    {ok, _} = address_resolution:decode_frame(Arp),
    ?assertEqual(First, echo(Request, Source, Target)),
    {ok, [Reply, _]} = host:get_buffer(A),
    ?assertEqual(icmp:reply(First), echo(Reply, Target, Source)),

    % A cache hit only sends the new echo request.
    {ok, Second} = icmp:request(42, 2, ~"again"),
    ok = host:send_echo_request(A, Target, Second),
    ok = exchange(A, Wire, B),
    {ok, [Next, Request, Arp]} = host:get_buffer(B),
    ?assertEqual(Second, echo(Next, Source, Target)),
    {ok, [NextReply, Reply, _]} = host:get_buffer(A),
    ?assertEqual(icmp:reply(Second), echo(NextReply, Target, Source)).

pending_order(_Config) ->
    Source = <<1:32>>,
    Target = <<2:32>>,
    {ok, Wire} = wire:create(),
    {ok, A} = host:create(Source),
    {ok, _} = host:connect(A, Wire),
    {ok, First} = icmp:request(7, 1, <<>>),
    {ok, Second} = icmp:request(7, 2, <<>>),
    ok = host:send_echo_request(A, Target, First),
    ok = host:send_echo_request(A, Target, Second),
    ok = wait_for:dispatch(A),
    ok = wait_for:delivery(Wire),

    % Neither request could resolve before B joined the link.
    {ok, B} = host:create(Target),
    {ok, _} = host:connect(B, Wire),
    ok = host:request_address(A, Target),
    ok = exchange(A, Wire, B),
    ok = exchange(A, Wire, B),
    {ok, [Newest, Oldest, _]} = host:get_buffer(B),
    ?assertEqual(First, echo(Oldest, Source, Target)),
    ?assertEqual(Second, echo(Newest, Source, Target)).

disconnect_discards_pending(_Config) ->
    Target = <<2:32>>,
    {ok, A} = host:create(<<1:32>>),
    {ok, Wire} = wire:create(),
    {ok, Link} = host:connect(A, Wire),
    {ok, Request} = icmp:request(42, 1, <<>>),
    ok = host:send_echo_request(A, Target, Request),
    ok = wait_for:dispatch(A),
    ok = wait_for:delivery(Wire),
    ok = wire:disconnect(Link),

    {ok, B} = host:create(Target),
    {ok, _} = host:connect(A, Wire),
    {ok, _} = host:connect(B, Wire),
    ok = host:request_address(A, Target),
    ok = exchange(A, Wire, B),
    ?assertEqual(host:get_mac(B), host:lookup_arp(A, Target)),
    ok = wait_for:delivery(Wire),
    {ok, [Arp]} = host:get_buffer(B),
    ?assertMatch({ok, _}, address_resolution:decode_frame(Arp)).

exchange(A, Wire, B) ->
    ok = wait_for:dispatch(A),
    ok = wait_for:delivery(Wire),
    ok = wait_for:dispatch(B),
    ok = wait_for:delivery(Wire),
    wait_for:dispatch(A).

echo(Frame, Source, Target) ->
    {ok, #frame{payload = Packet}} = ethernet:decode(Frame, ipv4),
    {ok, #ipv4_datagram{
        src_address = Source, dest_address = Target, protocol = icmp, payload = Message
    }} =
        ipv4:decode(Packet),
    {ok, Echo} = icmp:decode(Message),
    Echo.

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(hauntstack),
    Config.

end_per_suite(_Config) ->
    ok = application:stop(hauntstack),
    ok.
