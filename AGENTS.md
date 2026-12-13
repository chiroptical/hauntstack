# Parse, don't validate

At module boundaries, you should parse. In this example, `#checksummed_frame{}`
is an internal structure which outside callers can't generate.

```erlang
 decode_packet(Msg, ExpectedType) ->
    maybe
        {ok, _, Frame} ?= frame_trace:decode(Msg),
        {ok, #checksummed_frame{header = Header, payload = Payload}} ?= parse_checksum(Frame),
    % ...
```

Code like,

```erlang
ok ?= validate_checksum(Frame),
<<Header:14/binary, Checksum:32, Payload/binary>> = Frame,
% ...
```

open us up to forgetting to validate!

# State ownership

- **Implicit state** - Storing device identity in the process dictionary
  makes dependencies less visible and obscures where state lives.
- **Unnecessary shared state** - Introducing an ETS table adds questions
  about ownership, lifetime, and cleanup that may be avoidable with ordinary
  Erlang data structures.

# Network endpoints

- **Topology is synchronous.** Use calls to connect and disconnect endpoints.
- **Network traffic is asynchronous.** Use casts to initiate and deliver traffic.
- **Simulator introspection is synchronous.** Queries observe device state
  without modifying it.
- **Process ownership.** `network_endpoint` owns OTP messaging, monitoring and
  tracing. Devices own their networking behavior and state.
- **Required callbacks.** Every device implements all seven callbacks and
  decides how to handle each operation within its return type.

# Domain responsibilities

- **Ubiquitous language** - Use the terminology of the networking domain
  consistently across modules, functions, types, and tests.
- **Encapsulation** - A caller should be able to express its intent without
  understanding how another component fulfills it.
- **Domain boundaries** - Which component owns this behavior? Which component
  owns the state necessary to implement it?
- **Domain invariants** - What must always be true about this component, and
  where is that guaranteed?

**Don't**

```erlang
-type operation() :: send | recv.
```

A NIC can send or receive either ARP operation. Name the operation
encoded in the packet so both ends describe it the same way.

**Do**

```erlang
-type operation() :: request | reply.
```

# Model the domain with types

- **Bounded vocabularies** - Use unions of atoms for metric names, trace
  events, and metadata keys. When we rename a metric, updating its type
  helps us find callers that still use the old name.

## Do

```erlang
-type mac() :: <<_:48>>.
-type ether_type() :: ipv4 | address_resolution_protocol.
-type port_status() :: disconnected | {connected, pid()}.
```

## Don't

```erlang
-type mac() :: binary().
-type ether_type() :: atom().
-type port_status() :: {connected | disconnected, pid() | undefined}.
```

## Naming ARP addresses

**Don't**

```erlang
-spec decode(binary()) ->
    {ok, {operation(), binary(), binary(), binary(), binary()}} | {error, decode_error()}.
```

The tuple hides which addresses belong to the sender and loses the
widths guaranteed by the decoder. A [native record](#use-native-records)
lets callers match only the fields they need.

**Do**

```erlang
-record #arp_packet{
    operation :: operation(),
    sender_mac :: ethernet:mac(),
    sender_ip :: ipv4:address(),
    target_mac :: ethernet:mac(),
    target_ip :: ipv4:address()
}.

-type decode_result() :: {ok, #arp_packet{}} | {error, decode_error()}.

-spec decode(binary()) -> decode_result().
```

# Let it crash

In Erlang, the supervisor is intended to be the place we recover from unexpected
errors. This doesn't mean we shouldn't recover from _any_ errors.

**Don't**

```erlang
handle_call(_Msg, _From, State) ->
    {reply, ok, State}.
```

This clause answered `{conect, Wire}` with `ok` without connecting anything.
End the last supported clause with a period. A missing connection gets
an explicit reply and a misspelled call raises `function_clause`.

**Do**

```erlang
handle_call({disconnect, Wire}, _From, #state{up_links = UpLinks} = State) ->
    case UpLinks of
        #{Wire := PortNumber} ->
            Cam = State#state.content_addressable_memory,
            NextCam = maps:filter(fun(_, Port) -> Port =/= PortNumber end, Cam),
            {reply, ok, State#state{
                content_addressable_memory = NextCam,
                up_links = maps:remove(Wire, UpLinks),
                down_links = sets:add_element(PortNumber, State#state.down_links)
            }};
        #{} ->
            {reply, {error, wire_not_connected}, State}
    end.
```

## Prefer `maybe` expressions

Keep the happy path easy to read. Use `=` for assumptions that should hold
and `?=` for failures we expect. Without an `else` clause, a failed `?=`
returns the unmatched value from the `maybe` expression.

```erlang
maybe
    {ok, Mac} = network_interface_card:get_mac(Nic),
    {ok, Frame} ?= ethernet:encode(Mac, DestMac, Payload, Options),
    ok = network_interface_card:send(Nic, Frame)
end
```

# Use native records

Use native records for private process state and internal records as well
as records shared across modules.

```erlang
-import_record(ethernet, [frame]).

payload(#frame{payload = Payload}) ->
    Payload.
```

# DRY is not a strict rule

Only consider extracting a shared helper once the same block appears at
least three times. Repetition alone never requires extraction. Keep the
code inline if the call sites are likely to diverge as the domain evolves.

# What deserves a test?

- **Duplicated coverage** - `traced_exchange/1` reran the entire ARP integration
  test to collect spans.
- **Testing dependencies** - The test exercised OpenTelemetry's span collection
  and propagation machinery.
- **Brittle assertions** - The test expected exactly 15 spans in a specific
  hierarchy. Changing `nic.ignore` from a span to an event would have broken
  it even though the network behavior stayed the same.
- **Unexpected errors** - Removing a catch-all from `handle_call/3` allows
  unexpected requests to crash. There's little value in testing that Erlang
  raises `function_clause` when no clause matches.

**Don't**

```erlang
{ok, DestMac} = network_interface_card:get_mac(NicTwoPid),
```

In the broadcast test, this address causes a CAM miss. The same NICs see
both frames, so checking recipients alone missed the duplicate coverage.
Keep the unlearned address in the learning test and use the Ethernet
broadcast address in the broadcast test.

**Do**

```erlang
DestMac = <<16#FFFFFFFFFFFF:48>>,
```

# Testing asynchronous systems

- **Arbitrary sleeps** - Waiting a fixed amount of time makes tests sensitive
  to machine performance and scheduler load.
- **Assumptions about message ordering** - Messages traveling through
  different processes can arrive in an unexpected order.
- **Observable preconditions** - A switch forwarding test was flaky because
  it assumed a MAC address had already been learned. The test needed to wait
  for the CAM table entry before proceeding.

**Don't**

```erlang
ok = network_interface_card:send(NicOnePid, Frame),
{ok, OneBuffer} = network_interface_card:get_buffer(NicOnePid),
?assertEqual([], OneBuffer),
{ok, TwoBuffer} = network_interface_card:get_buffer(NicTwoPid),
?assertMatch([_], TwoBuffer).
```

The cast can return before the sending NIC processes the frame. The
receiver can then return an empty buffer.

**Don't**

```erlang
ok = network_interface_card:send(NicOnePid, Frame),
Deadline = erlang:monotonic_time(millisecond) + 1000,
[Received] = await_delivery(NicTwoPid, Deadline).
```

Do not poll for delivery. Repeated buffer reads add work for the receiving
NIC and can fail under load when the deadline expires. An empty buffer
also cannot tell you whether the switch finished forwarding a frame to
other ports. This matters when asserting that a NIC received nothing.

**Do**

Use `wait_for` to synchronize with the local processes in the order the
frame travels. After `wait_for:dispatch/1` synchronizes with the sender,
`wait_for:delivery/1` waits for the wire to process it. The synchronous
buffer read then waits for the receiving NIC.
For switched traffic, use `wait_for:forwarding/3` with the ingress wires,
switch, and egress wires before reading the buffers. Include wires whose
receivers you expect to stay empty.

```erlang
ok = network_interface_card:send(NicOnePid, Frame),
ok = wait_for:dispatch(NicOnePid),
ok = wait_for:delivery(WirePid),
{ok, [Received]} = network_interface_card:get_buffer(NicTwoPid),
{ok, OneBuffer} = network_interface_card:get_buffer(NicOnePid),
?assertEqual([], OneBuffer),
?assertEqual(ethernet:decode(Frame), ethernet:decode(Received)).
```

# Readability

- **Intermediate bindings** - Would binding the result to a variable simplify
  the syntax or make the code easier to read? For example, binding the
  checksum to `Checksum` can make the binary layout easier to scan.
- **Unnecessary indirection** - Extracting a single event emission into a
  helper forces the reader to jump elsewhere to understand what happened.

# Scope discipline

- **Adjacent features** - Implementing IPv4 doesn't require implementing ICMP
  in the same pull request.
- **Speculative functionality** - Leave room for future requirements without
  implementing them before they're needed.
- **Unrelated improvements** - Discovering an opportunity to refactor
  something doesn't necessarily make it part of the current task.
