-module(wait_for).

-export([traffic/1]).

-doc "Synchronize with local processes in the order traffic reaches them.".
-spec traffic(nonempty_list(pid())) -> ok.
traffic(Processes) ->
    lists:foreach(fun sys:get_state/1, Processes).
