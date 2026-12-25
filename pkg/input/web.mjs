// SPDX-License-Identifier: MIT OR Apache-2.0
// The embedding Wasm host forwards sample(index, name, buttons, axes, canRumble)
// and disconnect(index) synchronously. Arrays are reused after each call.
export function createBrowserGamepads({ sample, disconnect }) {
  const live = new Map()
  const buttons = new Uint8Array(17)
  const axes = new Float32Array(6)
  const ignore = () => {}

  function supportsDualRumble(actuator) {
    if (typeof actuator?.playEffect !== "function") return false
    if (Array.isArray(actuator.effects) && actuator.effects.includes("dual-rumble")) return true
    return actuator.type === "dual-rumble"
  }

  function isSupportedPad(pad) {
    return Boolean(pad?.connected && pad.mapping === "standard")
  }

  function reset(actuator) {
    if (typeof actuator?.reset !== "function") return false
    try {
      actuator.reset()?.catch(ignore)
      return true
    } catch { return false }
  }

  function remove(index) {
    const slot = live.get(index)
    if (!slot) return
    live.delete(index)
    if (slot.playing) reset(slot.actuator)
    disconnect(index)
  }
  function unplug(event) { remove(event.gamepad.index) }
  globalThis.addEventListener?.("gamepaddisconnected", unplug)

  function readPads() {
    try { return globalThis.navigator?.getGamepads?.() ?? null } catch { return null }
  }

  function poll() {
    const pads = readPads()
    if (!pads) return
    for (const index of Array.from(live.keys())) {
      const current = pads[index]
      const slot = live.get(index)
      if (!isSupportedPad(current) || (slot.pad !== current && (!slot.pad.connected || slot.pad.id !== current.id))) {
        remove(index)
      }
    }
    for (const pad of pads) {
      if (!isSupportedPad(pad)) continue
      const { index, vibrationActuator: actuator } = pad
      const canRumble = supportsDualRumble(actuator)
      let slot = live.get(index)
      if (!slot) {
        slot = { playing: false, pad }
        live.set(index, slot)
      }
      slot.pad = pad
      slot.actuator = actuator
      slot.canRumble = canRumble
      for (let i = 0; i < 17; i++) buttons[i] = pad.buttons[i]?.pressed ? 1 : 0
      for (let i = 0; i < 4; i++) axes[i] = pad.axes[i] ?? 0
      axes[4] = pad.buttons[6]?.value ?? 0
      axes[5] = pad.buttons[7]?.value ?? 0
      // Blood sanitizes the readings and flips both Y axes before diffing.
      sample(index, pad.id, buttons, axes, canRumble)
    }
  }

  function rumble(index, strong = 0, weak = 0, durationMs = 0) {
    const slot = live.get(index)
    if (!slot) return false
    const pads = readPads()
    const current = pads?.[index]
    if (!isSupportedPad(current) || (slot.pad !== current && (!slot.pad.connected || slot.pad.id !== current.id))) {
      remove(index)
      return false
    }
    const actuator = current.vibrationActuator
    if (!supportsDualRumble(actuator)) return false
    slot.pad = current
    slot.actuator = actuator
    slot.canRumble = true
    if (durationMs <= 0 || !(strong || weak)) {
      if (!reset(actuator)) return false
      slot.playing = false
      return true
    }
    try {
      actuator.playEffect("dual-rumble", {
        startDelay: 0, duration: Math.min(durationMs, 5000),
        strongMagnitude: strong, weakMagnitude: weak,
      })?.catch(ignore)
      slot.playing = true
      return true
    } catch { return false }
  }

  function release() {
    globalThis.removeEventListener?.("gamepaddisconnected", unplug)
    for (const index of Array.from(live.keys())) remove(index)
  }
  return { poll, rumble, release }
}
