-module(wait_for).

-export([delivery/1, forwarding/3]).

-doc "Wait for the local wire to dispatch earlier frames before reading the receiving NIC.".
-spec delivery(pid()) -> ok.
delivery(Wire) ->
    _ = sys:get_state(Wire),
    ok.

-doc "Synchronize with each hop in the order the frame travels through the switch.".
-spec forwarding([pid()], pid(), [pid()]) -> ok.
forwarding(IngressWires, Switch, EgressWires) ->
    lists:foreach(fun sys:get_state/1, IngressWires ++ [Switch | EgressWires]).
