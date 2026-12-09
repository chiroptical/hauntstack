-module(hauntstack_app).
-moduledoc "Hauntstack application callback.".

-behavior(application).

-export([start/2, stop/1]).

start(_StartType, _StartArgs) ->
    hauntstack_sup:start_link().

stop(_State) ->
    ok.

%% internal functions
