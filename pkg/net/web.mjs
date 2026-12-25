// SPDX-License-Identifier: MIT OR Apache-2.0
// One browser host per BrowserWebSocketClient. Forward these events through
// the embedding application's existing Wasm host boundary.
export function createBrowserSocket({ maxEvents = 4096, maxBytes = 4 * 1024 * 1024 } = {}) {
  let socket
  let events = []
  let queued = 0

  function close() {
    if (!socket) return
    socket.onopen = socket.onmessage = socket.onclose = socket.onerror = null
    socket.close()
    socket = undefined
  }

  function end(kind) {
    events.push({ kind })
    close()
  }

  return {
    open(url, protocol) {
      close()
      events = []
      queued = 0
      try {
        socket = new WebSocket(url, protocol)
      } catch {
        return false
      }
      socket.binaryType = "arraybuffer"
      socket.onopen = () => events.push({ kind: "Open", protocol: socket.protocol })
      socket.onmessage = ({ data }) => {
        if (!(data instanceof ArrayBuffer) || data.byteLength > 16406) return end("InvalidFrame")
        if (events.length >= maxEvents || queued + data.byteLength > maxBytes) return end("Overflow")
        queued += data.byteLength
        events.push({ kind: "Binary", bytes: new Uint8Array(data) })
      }
      socket.onerror = () => end("Error")
      socket.onclose = () => end("Closed")
      return true
    },
    buffered_amount() {
      return socket?.bufferedAmount ?? 0
    },
    send_binary(bytes) {
      if (socket?.readyState !== WebSocket.OPEN) return false
      try {
        socket.send(bytes)
        return true
      } catch {
        return false
      }
    },
    poll_events() {
      const pending = events
      events = []
      queued = 0
      return pending
    },
    close,
  }
}
