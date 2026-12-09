-module(wait_for).

-export([forwarding/3]).

-doc """
""".
-spec forwarding([pid()], pid(), [pid()]) -> ok.
forwarding(IngressWires, Switch, EgressWires) ->
    lists:foreach(fun sys:get_state/1, IngressWires ++ [Switch | EgressWires]).
