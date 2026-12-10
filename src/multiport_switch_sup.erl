-module(multiport_switch_sup).
-moduledoc "Supervise multiport switches.".

-behavior(supervisor).

-export([
    start_link/0,
    init/1
]).

start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, {}).

init({}) ->
    {ok,
        {{simple_one_for_one, 3, 30}, [
            {multiport_switch,
                {
                    multiport_switch, start_link, []
                },
                temporary, 2000, worker, []}
        ]}}.
