# Working on hauntstack

Treat the requirements below as acceptance criteria for changes you make.
Apply them to the task at hand. Leave unrelated code alone.

## Who does the work

For changes to Erlang source or tests, the coordinating agent must delegate
implementation and review to separate sub-agents. For questions, investigation,
and documentation-only work, the coordinator can work directly.

Use the latest available model unless the user specifies otherwise. For a
role with a named family, use the latest available model in that family.
Check the available models when spawning each agent. Do not pin
version numbers in these instructions. If the requested family or delegation
is unavailable, explain the limitation and identify any fallback used. Never
describe a self-review as independent.

### Coordinator

1. Establish the requested behavior, scope, and observable acceptance criteria.
   Record the starting state so you can distinguish existing edits from this
   task's changes. Preserve the user's work.
2. Spawn a **Sol implementer**. Give it the request, relevant decisions,
   constraints, starting state, and the files it may change. Have it read the
   repository instructions itself. Give it ownership of edits and corrections.
3. Once the implementation is ready, spawn a **fresh, read-only Astra reviewer**.
   Give it the original request, constraints, review baseline, and access to
   the resulting changes. Let it form its own judgment before seeing the
   implementer's rationale.
4. Evaluate findings against the code and the applicable instruction. Send
   substantiated issues back to the implementer. Explain disputed findings
   with evidence. Resolve disagreements on their merits.
5. Inspect the final changes and verification results. Have Astra review
   material revisions again, especially changes to ownership, parsing,
   message ordering, or test coverage. Report what changed, what was
   verified, and any unresolved issues or departures from this workflow.

### Implementer

Before editing, read the applicable rules and the code that owns the behavior.
Identify the invariant being established, the component that owns it, and how
the change will be verified. Keep the change within the requested scope.

After editing, inspect every changed hunk and new file against the review
questions below. Fix violations, run the relevant checks, and give the
coordinator the changed files, results, and remaining uncertainties.

### Reviewer

Independently read the instructions, the complete task diff including new
files, and enough surrounding code to follow the behavior through callers
and tests. Do not edit files. Look for a concrete counterexample to the
implementation's assumptions. A passing test suite can still miss a broken
invariant or an incorrect test setup.

For each finding, give the file and line, the applicable requirement or
requested behavior, the evidence, and the smallest correction that would
resolve it. Separate violations from optional suggestions. A preference
alone cannot block completion. Keep unrelated cleanup out of the review.

If you find no violations, say so and identify any material gaps in what
you could verify. There is no quota for findings.

## Required

These rules block completion when they apply. Personal style choices in
this section carry the same weight as architectural requirements.

### Write the happy path and let unexpected failures crash

Use `maybe` for a sequence of dependent matches with expected failures.
Use `?=` where the operation can legitimately fail and `=` where the
contract guarantees success. Use an ordinary match for a single assumption.
Do not add defensive branches for impossible states or catch exceptions
just to turn programming errors into error tuples.

At a codec boundary, malformed input is expected. Return `{error, Reason}`
for invalid input covered by the codec contract. Keep reasons specific and
bounded. Let a failed `?=` propagate when it already has the right shape.
Use `else` to translate expected mismatches, such as a failed checksum
comparison, into the promised error. Never leak a bare `false` or an
unmatched binary from a decoder that promises an error tuple.

A missing wire is an expected disconnect error. A misspelled `{conect, Wire}`
is a programming error. End the last supported callback clause with a
period and let the supervisor handle unexpected failures.

### Parse at module boundaries

Parse input into a representation that carries the guarantees downstream
code needs. Keep intermediate records private when only the parser should
construct them. Do not return `ok` from a validator and then unpack the
original input separately. That makes it easy for a caller to skip the check.

In [ethernet.erl](src/ethernet.erl), follow `decode_packet/2` into
`parse_frame/1`. Only a frame that passes the size and checksum checks
produces a `#checksummed_frame{}`. Decode the header from that record.

### Give each component ownership of its behavior and state

Before choosing an implementation, answer three questions.

1. Which component owns this behavior?
2. Which component owns the state needed to implement it?
3. What must always be true about this component, and where is that guaranteed?

- Keep device identity and state explicit in native records owned by the
  device process. Do not hide them in the process dictionary.
- Let callers express intent without knowing another component's internal
  representation or how it implements an operation.
- Keep adjacent features and speculative abstractions out of the change.
  Implementing IPv4 does not require implementing ICMP in the same change.

### Preserve the endpoint contract

| Operation | OTP mechanism | Guarantee |
| --- | --- | --- |
| Connect or disconnect | Call | Topology changes are synchronous. |
| Initiate or deliver traffic | Cast | Traffic is asynchronous. |
| Query simulator state | Call | Observation leaves device state unchanged. |

[network_endpoint](src/network_endpoint.erl) owns OTP messaging, monitoring,
and tracing. Devices own networking behavior and state. Every device must
implement all seven callbacks and handle each operation within its return type.

For example, follow a disconnect from `network_endpoint:handle_call/3` to
[multiport_switch:handle_disconnect/2](src/multiport_switch.erl). The
endpoint manages the call and monitor. The switch manages its ports and
content-addressable memory (CAM).

### Model the networking domain with types

- Use the same networking terms in modules, functions, types, and tests.
  An ARP operation is `request | reply`. Either peer can send or receive it.
- Use native records for private process state, internal structures, and
  records shared across modules. Import shared records from their owner.
  Give related fields names so callers can match only what they need.
- Preserve widths established by parsing, such as `<<_:48>>` for a MAC
  address. Use bounded atom unions for protocol values, metric names,
  trace events, and metadata keys. When a value is renamed or removed,
  its type should help identify affected callers. Do not widen a type
  just to silence Dialyzer.
- Make invalid states unrepresentable. When two fields constrain each
  other, encode their relationship in the type so callers can rely on it.

```erlang
%% Independent fields allow {connected, undefined} and {disconnected, Pid}.
%% -type port_status() :: {connected | disconnected, pid() | undefined}.

%% Only a connected port has a peer.
-type port_status() :: disconnected | {connected, pid()}.
```

See [address_resolution.erl](src/address_resolution.erl) for named ARP
addresses and [host_SUITE.erl](test/host_SUITE.erl) for a native record import.

### Separate public and private shapes

When callers need to inspect an opaque value, keep its invariant-bearing
native record private. Export `view/1` to return a public native record
named `#view{}`.
Callers pattern match the fields they need. Do not export a getter per field
or let a public record stand in for a parsed value.

For example, [ipv4.erl](src/ipv4.erl) owns the private `#ipv4_datagram{}`.
The target API lets a caller select just the header. For codecs still
using `unpack/1` and `#unpacked{}`, migrate the codec and its callers
together when that change is in scope.

```erlang
#ipv4:view{header = Header} = ipv4:view(Datagram).
```

Constructing that public shape does not produce an opaque datagram. Keep
opaque values that require no inspection private.

### Inline by default

Do not extract a helper just to remove duplication. If repetition prompts
the idea, wait for at least three occurrences and still require a concrete
reason to share the implementation. Keep a single event emission inline.
Do not introduce forwarding functions that simply rename another call.

### Test distinct behavior

Identify what regression each test would catch. Check that its inputs reach
the intended path. In [multiport_switch_SUITE.erl](test/multiport_switch_SUITE.erl),
compare `broadcast/1` with `learning/1`. A CAM miss and a broadcast can
reach the same recipients. Use `<<16#FFFFFFFFFFFF:48>>` for the broadcast.

Test the behavior hauntstack owns, including how it integrates with
dependencies. Leave guarantees provided by Erlang, OTP, and third-party
libraries to their own tests. An assertion should survive an implementation
change that preserves the behavior under test.

Avoid repeating an entire ARP exchange to test OpenTelemetry machinery,
asserting an exact span hierarchy when only network behavior matters, or
testing that Erlang raises `function_clause` for an unsupported request.

### Synchronize in the order traffic travels

Never sleep, poll for delivery, or assume ordering across different processes.
Establish observable preconditions such as a learned CAM entry before relying
on them. A cast returning `ok` says nothing about downstream delivery.

An empty buffer can mean the frame is still in flight. Seeing a frame at
one receiver tells you nothing about progress on another branch. Before
asserting that a receiver got nothing, synchronize along every path that
could deliver the frame to it. Polling an empty buffer cannot establish
that forwarding has finished.

Until [wait_for.erl](test/wait_for.erl) exposes `traffic/1`, follow the
same order with `dispatch/1`, `delivery/1`, and `forwarding/3`.

Pass one ordered list of local processes to `wait_for:traffic/1`. Start
with the process that received the cast. Include every relevant branch,
even when you expect a receiver to stay empty. Repeat a process each time
traffic passes through it.

A synchronous buffer read synchronizes with the receiving host, so a direct
delivery test can stop at the wire before reading the buffer.

```erlang
ok = host:send(A, Frame),
ok = wait_for:traffic([A, Wire]),
{ok, [Received]} = host:get_buffer(B),
?assertEqual(ethernet:decode(Frame), ethernet:decode(Received)).
```

For switched traffic from A, use `wait_for:traffic([A, WireA, Switch, WireB, WireC])`
before checking B and C. For a direct round trip, use
`wait_for:traffic([A, Wire, B, Wire, A])` to include the reply.

## Preferences

These defaults can yield to readability. A preference alone cannot block
a change.

- Bind intermediate values when they clarify a binary layout or expression.
  For example, name a computed checksum before assembling the packet.
- Match only the fields a caller needs. Use names that distinguish source
  and destination or sender and target at the call site.

## Trade-offs

Use the actual contract and the cost of each choice to resolve these cases.
Explain a consequential choice in review. These decisions do not waive
the requirements above.

- **Error handling.** Identify who controls the input. Invalid bytes from
  the wire warrant an error tuple. Encoding an already parsed opaque value
  can return a binary directly. An internal invariant failure should surface
  where it occurs. Do not wrap an infallible operation in `{ok, Value}`.
- **Inlining and ownership.** Keep similar branches inline when they may
  evolve independently. A parser that alone constructs a checksummed frame
  protects an invariant even with one caller. That is a reason to extract
  it regardless of repetition.
- **Records and tuples.** Keep conventional `{ok, Value}`, `{error, Reason}`,
  tagged states, and externally specified OTP or library contracts. For
  multiple domain fields use a native record, including the payload of a
  result such as `{ok, #decoded_frame{}}`. Ask whether swapping two fields
  could silently change meaning. A pair from `maps:to_list/1` can stay a
  pair when it goes straight into a traversal.
- **Shared state.** Start with ordinary Erlang data structures. Introduce
  ETS only when sharing has a concrete benefit and the owner, lifetime,
  and cleanup are explicit.

## Verification and completion

Use the [Makefile](Makefile) in the development shell for focused feedback.
For example, `nix develop -c make test` runs EUnit and Common Test.
Use `nix flake check -L` for the full native checks defined in
[checks.nix](checks.nix), covering formatting, EUnit, Common Test, Dialyzer,
ELP, and Elvis. Ensure new source and test files are included in the checked
input. For documentation-only edits, check the references and examples.

[Elvis](elvis.config) rejects direct process dictionary calls to `put/2`,
`get/0,1`, and `erase/0,1` in source and `timer:sleep/1` in tests.
When changing types or contracts, run `nix develop -c make tuple-warnings`
if the target is available in the checkout.
Review new warnings for unnamed domain fields. This advisory check scans
source types, opaque declarations, specs, and callbacks. It cannot infer
the meaning of a tuple or see a tuple used only in a function body.

Both implementer and reviewer should answer the applicable questions from
the actual changes.

- Can a caller bypass parsing or represent an invalid state?
- Which process owns the state, and which component enforces the invariant?
- Do callbacks, message ordering, and error paths preserve their contracts?
- Do types and field names communicate the guarantees callers rely on?
- What distinct failure would each test detect? Could it pass for the wrong
  reason or fail under a different schedule?
- What code, abstraction, or test could be removed without losing requested
  behavior or necessary coverage?

Correct violations introduced by the change and rerun affected checks.
Do not claim completion with known unresolved violations. If verification
is blocked, identify the specific gap and its impact.
