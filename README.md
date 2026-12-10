hauntstack
=====

![NixCI Badge](https://nix-ci.com/badge/gh:chiroptical:hauntstack)

"A haunted network simulator"

This is a learning project to implement Layer 2-4 of the [Open Systems
Interconnection (OSI)][osi] model via haunted hardware. A haunted piece of
hardware is unpredictable and may fail in many ways. My understanding is that
these layers are supposed to be robust even in these conditions.

# Tracing

Ordinary runs start the OpenTelemetry API. A send starts a trace when there is
no active span.
Each simulated Ethernet frame carries a one-byte marker after the checksum.
Marker 0 precedes the payload. Marker 1 precedes one byte of trace flags, a
16-byte trace ID, an 8-byte parent span ID and the payload. The checksum covers
the marker, trace fields and payload. The payload limit is still 1,500 bytes.

Endpoints started with `network_endpoint:start_link/2` receive frames with their trace tags intact
in `handle_frame/3` with their receive span active. They can call
`hauntstack_trace:event/2` or use the OpenTelemetry API directly. A forward or
fresh reply sent through `wire:send/3` inherits that span.

# Parts

- [x] Two network interface cards (NICs) connected via a perfect wire
- [x] Multi-port switch with learning and flooding
- [ ] IPv4
    - [x] Basic codec
    - [ ] Fragmentation of packets
- [ ] ARP
    - [x] Codec
        - https://en.wikipedia.org/wiki/Address_Resolution_Protocol#Packet_structure
    - [x] Fix ethernet.erl to stop using `~"2048"` and use two octets
    - [x] Broadcast request and unicast reply frames with 46-byte padded payloads
    - [ ] Test: three nodes (A -> B, A -> C), A broadcasts ARP, B responds ARP
- [ ] ICMP
    - [ ] Codec
        - Type - 8 bits
        - Code - 8 bits
        - Checksum - 16 bits, same checksum as IPv4 packet
        - Rest of Header - 32 bits
        - Messages - https://en.wikipedia.org/wiki/Internet_Control_Message_Protocol#Control_messages 
            - Start with echo request/reply
- [ ] Add host gen_server which owns a NIC
    - [ ] Test an ARP request/reply between two hosts
    - [ ] Test an ICMP echo request/reply between two hosts
- [ ] Add router network endpoint
    - [ ] ipv4:encode/decode extended to deal with TTL properly
- [ ] UDP
- [ ] TCP

# Later

- Larger MTUs (Maximum Transmission Unit)
    - max is currently 1500 bytes in ethernet.erl
- Topology DSL, define endpoints with names/options and wires which connect endpoints
- MAC registry service, start with globally unique MAC addresses
- TAP is a network endpoint which records ethernet frames
- TUN is a network endpoint which records IP packets
- Add metrics for components
- Support for special addresses (e.g. 127.0.0.0/8)

# Haunting ideas

- Wires
    - Latency (via event based clock)
    - Loss
    - Corruption
    - Re-ordering (needs a buffer to support this)
    - Bandwidth (via event based clock)
- NIC
    - MAC address change
    - MAC address overlap (via MAC registry)

# Local Development

## Re-run `nix flake check`

```shell
# Get current system value
$ nix eval --impure --raw --expr 'builtins.currentSystem'
# Get nix store paths we would need to delete to re-run the checks
$ nix path-info .#checks.<system>.ct .#checks.<system>.eunit .#checks.<system>.treefmt
# Delete the store paths from the store
$ nix-store --delete <paths...>
# Re-run the checks, printing the build output and with more verbosity
$ nix flake check -L -v
```

# Potential inspiration

- Simulate bad network connections with [comcast][comcast]
- Chaos engineering for Kubernetes with [Chaos Mesh][chaos-mesh] 

[comcast]: https://github.com/tylertreat/comcast
[chaos-mesh]: https://github.com/chaos-mesh/chaos-mesh
[osi]: https://en.wikipedia.org/wiki/OSI_model
