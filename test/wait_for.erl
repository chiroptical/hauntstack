-module(wait_for).

-export([dispatch/1, delivery/1, forwarding/3]).

-doc "Wait for the sending host to process earlier commands before synchronizing with the wire.".
-spec dispatch(pid()) -> ok.
dispatch(Host) ->
    _ = sys:get_state(Host),
    ok.

-doc "Wait for the local wire to dispatch earlier frames before reading the receiving host.".
-spec delivery(pid()) -> ok.
delivery(Wire) ->
    _ = sys:get_state(Wire),
    ok.

-doc "Synchronize with each hop in the order the frame travels through the switch.".
-spec forwarding([pid()], pid(), [pid()]) -> ok.
forwarding(IngressWires, Switch, EgressWires) ->
    lists:foreach(fun sys:get_state/1, IngressWires ++ [Switch | EgressWires]).
