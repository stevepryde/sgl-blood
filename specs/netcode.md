# sgl.net network contract

Games own payload encodings, session authority and simulation. A transport
carries opaque bytes. Client and server use the same identity, wire version
and lane limits. See [pkg/net](../pkg/net/README.md) for setup.

## Operations and delivery

- Supply monotonic milliseconds to poll, send, flush and disconnect. Poll
  emits a connection event before messages. Terminal events follow completed
  messages. A server connection ID belongs to one transport lifetime.
  A mux assigns a separate ID to each source and child connection pair.
  Stop admission leaves existing connections available.
- `poll` transfers an owned event vector. `poll_each` consumes the same
  events in order, lending each event and payload only for the callback.
  Visitors run outside transport locks. Established memory routes, including
  through the mux, reuse queue slots, event storage and bounded payload pools.
  Once warmed, send, flush and borrowed polling allocate no heap storage
  for a recurring batch that fits those pools. New routes, larger batches
  and transport-specific packet processing can allocate.
- Send admits a whole payload or returns UnknownConnection, Disconnected,
  PayloadTooLarge or WouldBlock. Capacity is advisory. Flush releases queued
  work. A threaded UDP worker also wakes on commands and flushes itself.
- Four lanes share item turns in weighted rounds. Each weight is 1–256.
  Reliable messages are ordered and deduplicated per lane. Unreliable
  messages use separate queues, alternate with new reliable work on that
  lane and get no application retransmissions. Latest state coalesces.
  These classes and distinct lanes have no general cross-message order.
- Reliable messages default to 64 KiB and can be configured up to 16 MiB.
  Unreliable and latest state each fit 1,168 bytes. Each lane defaults to
  128 messages and 256 KiB in each reliable direction, plus 128 messages
  and 64 KiB for unreliable traffic. A lane holding no outbound reliable
  bytes can admit one message up to the message cap. Inbound usage can
  include one oversized message alongside its ordinary byte allowance.
  Slow receivers discard the oldest unpolled unreliable messages.
- Memory moves complete messages on flush. Simulated UDP uses seeded
  latency, jitter, loss, duplication and reordering with caller time.
  Neither requires native sockets. Native workers live in scoped tasks and
  join before their enclosing constructors return.

## UDP version 3

Datagrams are at most 1,200 bytes. Integers use little-endian encoding.
The 21-byte base header contains three magic bytes, version, kind and two
64-bit nonces. Control kinds 1–6 are request, challenge, confirm, accept,
deny and disconnect. The server challenges with a keyed BLAKE3 cookie tied
to the address, client nonce and five-second epoch. Current and preceding
epochs are accepted with prefix rate limits and replay tracking. Native
clients and servers draw their nonces and cookie keys from the OS.

Payload kind 7 uses the top nibble as the lane ACK mask. Each selected
lane contributes a 16-bit next sequence and a 32-bit mask. Bits 0–30
acknowledge the following 31 positions. Bit 31 (HELD) means the receiver
has the next fragment but needs caller space to deliver it. The window
holds 32 fragments. Marked and held fragments skip retransmission.
Retransmission backs off to one second. Keepalives continue during stalls.

Items carry a tag, 16-bit sequence and 16-bit length. Tag bits 0–1 select
reliable (0), latest (1) or unreliable (2), bits 2 and 3 are FIRST and
MORE, and the high nibble is the lane. Latest uses lane zero. Reliable
payloads fit 1,150 bytes, reduced by four for a first fragment's declared
32-bit total. A whole reliable message has FIRST only. Other classes
carry neither flag. Oversize or failed receives consume a poll attempt.
Temporary send refusals retry. Malformed connected traffic can end its peer.

The threaded server sleeps on readiness, commands and endpoint deadlines.
Turns are spaced by at least the configured interval, two milliseconds by
default. Each peer has bounded command queues and ingress. The worker
rotates reliable admissions across connection and lane pairs. Temporary
socket refusal leaves that peer's packet, ACK and retry state uncommitted
and lets other peers send. A poll returns
up to 32 lane messages per peer plus latest state and lifecycle events.
Retained reliable usage counts against the next endpoint poll, allowing
HELD to close a sender's window. Graceful disconnect stops new sends and
drains accepted lane work within the close deadline. Shutdown abandons
outbound work, attempts redundant disconnects, closes the socket and
returns pending events including local ends.

## Binary WebSocket version 2

The default path is `/game/ws`. Identity requires a nonempty path and an
ASCII HTTP token subprotocol. A native upgrade requires the configured
path, an offered matching protocol and a single canonical HTTP(S) Origin.
Repeated Sec-WebSocket-Protocol request fields form one comma-separated
list. A response must select exactly one protocol.
Exact policy uses a nonempty allowlist. Allow-any still requires a canonical
origin, including lowercase host, compressed bracketed IPv6 and omission
of default ports. Native clients require plaintext `ws://`. Terminate TLS
at the edge for secure browser traffic.

| Offset | Binary envelope field |
| --- | --- |
| 0 | Three magic bytes |
| 3 | Version 2 |
| 4 | Kind and FIRST/MORE in the same low four bits as UDP. High bits reserved. |
| 5 | Lane 0–3, zero for latest state |
| 6 | Big-endian u64 sequence, strictly increasing and nonzero for latest, zero otherwise |
| 14 | Big-endian u32 payload length |
| 18 | Big-endian u32 message total only on FIRST and MORE together |
| 18 or 22 | Exactly the declared payload bytes |

One binary WebSocket message carries one envelope. Reliable fragments fit
16,384 bytes and the entire envelope fits 16,406. A lane reassembles one message
at a time. First totals must exceed their fragment and stay within the
message cap. The last fragment must reach the exact total. A latest state
waits for lane work flushed with or before it. Later lanes may progress
while a state waits. States due together coalesce.

Native DNS, TCP connection and HTTP upgrade share a deadline of at most
10 seconds. IP literals skip DNS. A late lookup returns Timeout even on
resolver failure. Blood 0.0.22 exposes only synchronous DNS. Its live
resolver blocks in `getaddrinfo`, which cancellation cannot interrupt.
Scoped tasks join on exit, so a hostname lookup can delay the return past
the deadline. Use a numeric address for a strict time bound. The client
divides remaining time among addresses in resolver order.

Native clients mask each frame with fresh random bytes. A non-final
binary frame starts a message. Only continuation frames may extend it,
ending with a final continuation. The 16,406-byte limit applies to the
sum of all data fragments. Unexpected continuations, interleaved data
messages, text, incorrect masking, reserved bits and unsupported opcodes
are protocol violations. Ping, Pong and Close may interrupt a fragmented
message. Each control frame must be final and at most 125 bytes. Pings
use caller time for RTT. Ping and inactivity intervals are at most
300,000 ms, with zero disabling the respective timer.

A server admits at most 1,024 pending and connected sockets and 4,096
accepts per rolling second. Poll rotates through peers within a configured
budget of at most 4,096 events, taking latest state before a peer's lane
backlog. A native receiver retains a blocked completing frame and pauses
TCP reads until its lane drains. A browser reports InboundOverflow after
already queued messages. The first terminal event wins even when a browser
send fails or the caller closes locally. Graceful close has a one-second
caller deadline. Stopping admission closes the native TCP listener before
returning and leaves established peers active. Release attempts a final
nonblocking Close on each established stream without waiting for a reply.

Browser sends respect the reliable buffered-byte watermark (at most
262,144). Latest state has a separate watermark and may proceed when all
bytes that preceded it have drained, always within the reliable limit.
Polling retries nonlocal closes with exponential backoff, at most 64
attempts and 60 seconds between attempts. A connection lasting the maximum
delay resets the count. Local disconnect cancels retries.
