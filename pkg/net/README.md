# sgl.net

Add `Dep { name: "sgl.net" }` to the game package. The package uses Blood's
standard library and needs no FFI permission. See the [network contract](../../specs/netcode.md)
for wire layouts and bounds.

Drive `ClientIo` or `ServerIo` with monotonic milliseconds. Poll for events,
send whole payloads and flush each tick. Retry `WouldBlock` later. Keep polling
after `disconnect` to finish a graceful close. Release each linear owner once.

Use `poll(now_ms)` to own the events or `poll_each(now_ms)` to borrow them.
The callback receives a read-only `ClientEvent` or `ServerEvent`. Process
payload bytes before returning; exclusive borrowing prevents calling `send`
or `disconnect` on the polled handle inside its own visitor, while opposite
endpoints remain safe to drive. Warmed memory connections reuse payload
buffers and event storage with `poll_each`, including through a mux.

```blood
server.poll_each(now_ms) { event =>
    if event is .Message { conn, delivery, payload } {
        receive(conn,delivery,payload)
    }
}
```

| Transport | Entry point |
| --- | --- |
| Local play | `memory_duplex()` returns a client and server. Use `memory_duplex_with(config)` for custom lanes. |
| Deterministic tests | Give each endpoint its own address on a seeded `SimulatedNetwork`. |
| Caller-polled UDP | `UdpServer.bind(addr, config)` and `UdpClient.connect(local, remote, config, now_ms)`. Port zero selects an ephemeral port. |
| Background UDP | `ThreadedUdpServer.bind(addr, config, ThreadedUdpConfig {})`. Use `shutdown()` to collect the remaining events. |
| Native WebSocket | `NativeWebSocketServer.bind(config)` and `NativeWebSocketClient.connect(config)`. Choose an explicit `OriginPolicy`. Native clients accept only `ws://`. |
| Browser WebSocket | Pass a `BrowserSocket` implementation and config to `BrowserWebSocketClient.connect`. The browser can use `wss://`. |

## Native lifetimes

Native constructors take a trailing callback. It owns the handle and runs on
the caller while Blood's task scope keeps the worker alive. Return the game's
result after releasing the handle. Provide `std.tasks.PoolTasks` and the live
services at the root. A threaded server can run inside this block.

```blood
provide { std.sys.Net.Live, std.sys.Random.Live, std.sys.Poll.Live,
          std.sys.Clock.Live, std.tasks.PoolTasks } {
    let addr = std.sys.SocketAddr.localhost(7777)
    let config = sgl.net.EndpointConfig { magic: [83,71,76] }
    sgl.net.ThreadedUdpServer.bind(addr,config,sgl.net.ThreadedUdpConfig {}) { move server =>
        defer server.release()
        run_game(mut server)
    }?
}
```

Caller-polled UDP needs only Net, Random and Tasks. Its scoped socket owner
executes individual nonblocking requests over a channel. The caller drives
all protocol work. Native WebSocket clients also need `std.sys.Dns.Live`.

For mixed servers, create a `ServerIoMux.new()` and call
`mux.push(sgl.net.ServerSource.memory(move server))`. The other constructors
are `simulated_udp`, `udp`, `threaded_udp` and `web_socket`. The mux owns pushed
sources. Call `source.release()` for an unpushed source. Route replies with
the mux IDs. Release the mux **inside the innermost native callback** so all
its workers can join. See the [live routing test](ws_native_tests.blood).

## Browser host

Create one `createBrowserSocket()` from [web.mjs](web.mjs) per client.
The embedding application bridges its Wasm boundary. Implement `BrowserSocket`
as a command and event buffer, forwarding `open(url, protocol)`, `send_binary`
and `close` to the helper. Transfer its `poll_events()` in order and snapshot
`buffered_amount()` before each tick. Count bytes staged for JS in the same
tick toward that amount. Each event has a `kind` matching `BrowserEvent`,
plus `protocol` on Open or a Uint8Array named `bytes` on Binary. Report host
failures as Error. The helper defaults to 4,096 queued events and 4 MiB
between host drains. Size these limits and the inbound lanes for the game.
