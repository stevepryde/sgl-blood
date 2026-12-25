// SPDX-License-Identifier: MIT OR Apache-2.0
// The Wasm host supplies the listener-space mix and Freeverb impulse response.
const HRTF_LEVEL = 2.063
const clamp = (v, low, high) => Math.max(low, Math.min(v, high))
const unit = v => Number.isFinite(v) ? clamp(v, 0, 1) : 0

export function createBrowserAudio(context = new AudioContext()) {
  const limiter = context.createDynamicsCompressor()
  limiter.threshold.value = -0.5
  limiter.knee.value = 0
  limiter.ratio.value = 20
  limiter.attack.value = 0.001
  limiter.release.value = 0.05
  limiter.connect(context.destination)
  const room = context.createGain()
  room.channelCount = 1
  room.channelCountMode = "explicit"
  const voices = new Set()
  const paused = new Set()
  const muted = new Set()
  let enginePaused = false
  let engineMuted = false
  let autoResumeInFlight = false
  function reconcile() {
    if (context.state === "closed") return
    if (enginePaused && context.state === "running") {
      Promise.resolve(context.suspend()).catch(() => {}).finally(() => {
        if (!enginePaused && context.state === "suspended") {
          Promise.resolve(context.resume()).catch(() => {})
        }
      })
    } else if (!enginePaused && context.state === "suspended") {
      Promise.resolve(context.resume()).catch(() => {}).finally(() => {
        if (enginePaused && context.state === "running") {
          Promise.resolve(context.suspend()).catch(() => {})
        }
      })
    }
  }
  function wake() {
    if (enginePaused || context.state !== "suspended" || autoResumeInFlight) return
    autoResumeInFlight = true
    Promise.resolve(context.resume()).catch(() => {}).finally(() => {
      autoResumeInFlight = false
      reconcile()
    })
  }
  function levelsFor({ bus = "Sfx", pitch = 1, mix }) {
    const hold = paused.has(bus) || !Number.isFinite(pitch) || pitch <= 0
    const silent = enginePaused || hold || engineMuted || muted.has(bus)
    const level = mix?.gain ?? 1
    return { hold, silent, gain: silent || !Number.isFinite(level) ? 0 : Math.max(0, level) }
  }
  const regions = new WeakMap()
  const gain = () => {
    const node = context.createGain()
    node.gain.value = 0
    return node
  }
  const approach = (param, value, seconds = 0.005) =>
    param.setTargetAtTime(value, context.currentTime, seconds / 3)

  const slots = [gain(), gain()].map(level => {
    level.connect(limiter)
    return { level, convolver: null }
  })
  let active = 0

  // Pass only wet to adjust a loaded response without interrupting the tail.
  function setReverb(wet, left, right) {
    if (left && right) {
      const next = slots[1 - active]
      const ir = context.createBuffer(2, left.length, context.sampleRate)
      ir.copyToChannel(left, 0)
      ir.copyToChannel(right, 1)
      if (next.convolver) {
        room.disconnect(next.convolver)
        next.convolver.disconnect()
      }
      const convolver = context.createConvolver()
      convolver.normalize = false
      convolver.buffer = ir
      room.connect(convolver).connect(next.level)
      next.convolver = convolver
      approach(slots[active].level.gain, 0, 0.04)
      active = 1 - active
    }
    approach(slots[active].level.gain, unit(wet), 0.04)
  }

  function loadPcm(samples, channels, rate) {
    if (![1, 2].includes(channels) || !samples.length || samples.length % channels)
      throw new RangeError("Expected whole mono or stereo frames")
    const buffer = context.createBuffer(channels, samples.length / channels, rate)
    for (let ch = 0; ch < channels; ++ch) {
      const data = buffer.getChannelData(ch)
      for (let i = 0; i < data.length; ++i) {
        const x = samples[i * channels + ch]
        if (!Number.isFinite(x) || Math.abs(x) > 1) throw new RangeError("Invalid PCM")
        data[i] = x
      }
    }
    return buffer
  }

  // Copy before decodeAudioData detaches the underlying ArrayBuffer.
  async function decode(bytes) {
    const buffer = await context.decodeAudioData(new Uint8Array(bytes).slice().buffer)
    if (buffer.numberOfChannels <= 2) return buffer
    const folded = context.createBuffer(1, buffer.length, buffer.sampleRate)
    const mono = folded.getChannelData(0)
    for (let ch = 0; ch < buffer.numberOfChannels; ++ch) {
      const data = buffer.getChannelData(ch)
      for (let i = 0; i < data.length; ++i) mono[i] += data[i] / buffer.numberOfChannels
    }
    return folded
  }

  function select(buffer, [start, end] = [0, buffer.length]) {
    end = Math.min(buffer.length, end)
    if (!Number.isInteger(start) || !Number.isInteger(end) || start < 0 || start >= end) return null
    if (!start && end === buffer.length) return buffer
    const cache = regions.get(buffer) ?? { frames: 0, items: new Map() }
    regions.set(buffer, cache)
    const key = start + "/" + end
    if (cache.items.has(key)) return cache.items.get(key)
    const part = context.createBuffer(buffer.numberOfChannels, end - start, buffer.sampleRate)
    for (let i = 0; i < buffer.numberOfChannels; ++i)
      part.copyToChannel(buffer.getChannelData(i).subarray(start, end), i)
    while (cache.frames + part.length > buffer.length || cache.items.size >= 64) {
      const oldest = cache.items.keys().next().value
      cache.frames -= cache.items.get(oldest).length
      cache.items.delete(oldest)
    }
    cache.frames += part.length
    cache.items.set(key, part)
    return part
  }

  // A voice owns its source and routing nodes. Buffers may be shared or
  // replaced by the host while an earlier one-shot is still playing.
  function start(buffer, options = {}) {
    if (context.state === "closed") return null
    if (enginePaused || context.state === "suspended") {
      if (!enginePaused) wake()
      if (options.oneshot) return null
    }
    const part = select(buffer, options.region)
    if (!part) return null
    let quietest = null
    if (options.oneshot) {
      const shots = [...voices].filter(v => v.oneshot)
      if (shots.length >= 64) {
        quietest = shots.reduce((a, b) => a.gain <= b.gain ? a : b)
        if (levelsFor(options).gain <= quietest.gain) return null
      }
    }
    const source = context.createBufferSource()
    source.buffer = part
    source.loop = Boolean(options.looping)
    const filter = context.createBiquadFilter()
    filter.type = "lowpass"
    filter.Q.value = -3.0103
    filter.frequency.value = options.cutoff ?? 20000
    const channels = part.numberOfChannels
    const splitter = context.createChannelSplitter(channels)
    const merger = context.createChannelMerger(2)
    const send = gain()
    source.connect(filter).connect(splitter)
    merger.connect(limiter)
    merger.connect(send).connect(room)
    const nodes = [source, filter, splitter, merger, send]
    const routes = []
    for (let input = 0; input < channels; ++input) {
      for (let output = 0; output < 2; ++output) {
        const path = gain()
        splitter.connect(path, input)
        path.connect(merger, 0, output)
        nodes.push(path)
        routes.push({ input, output, path })
      }
    }

    let head
    let panner
    let state = options
    let rate
    function set(changes = {}) {
      state = { ...state, ...changes }
      const { mix, pitch = 1, positional, binaural } = state
      const { hold, silent, gain: effective } = levelsFor(state)
      const useHead = positional && binaural
      voice.gain = effective
      const speed = hold ? 0 : clamp(pitch, 1 / 16, 16)
      const span = part.duration * context.sampleRate
      const next = speed > span ? (source.loop ? speed % span : span) : speed
      if (rate === undefined) source.playbackRate.value = next
      else if (rate !== next) {
        const now = context.currentTime
        source.playbackRate.cancelScheduledValues(now)
        approach(source.playbackRate, next)
        source.playbackRate.setValueAtTime(next, now + 0.005)
      }
      rate = next
      approach(filter.frequency, state.cutoff ?? 20000)
      approach(send.gain, unit(state.reverb))
      const levels = [mix?.left_gain ?? 1, mix?.right_gain ?? 1]
      for (const { input, output, path } of routes) {
        const scale = positional ? 1 / channels : Number(channels === 1 || input === output)
        approach(path.gain, useHead || silent ? 0 : levels[output] * scale)
      }
      if (useHead && !head) {
        head = gain()
        head.channelCount = 1
        head.channelCountMode = "explicit"
        for (let i = 0; i < channels; ++i) splitter.connect(head, i)
        panner = context.createPanner()
        panner.panningModel = "HRTF"
        panner.rolloffFactor = 0
        head.connect(panner)
        panner.connect(limiter)
        panner.connect(send)
        nodes.push(head, panner)
      }
      if (head) {
        const dir = mix?.direction
        approach(head.gain, useHead && !silent ? levels[0] * HRTF_LEVEL / channels : 0)
        approach(panner.positionX, dir?.x ?? 0)
        approach(panner.positionY, dir?.y ?? 0)
        approach(panner.positionZ, dir?.z ?? -1)
      }
    }
    function release() {
      if (!voices.delete(voice)) return
      source.onended = null
      for (const node of nodes) node.disconnect()
    }
    function stop() {
      if (voices.has(voice)) source.stop()
      release()
    }
    const voice = { set, stop, oneshot: Boolean(options.oneshot), get ended() { return !voices.has(voice) } }
    source.onended = release
    set()
    const phase = Number.isFinite(options.start_phase) ? options.start_phase : 0
    source.start(0, (phase - Math.floor(phase)) * part.duration)
    quietest?.stop()
    voices.add(voice)
    return voice
  }
  return {
    context, decode, loadPcm, start, setReverb,
    resume() {
      if (enginePaused || context.state === "closed") return Promise.resolve()
      return Promise.resolve(context.resume()).finally(reconcile)
    },
    setPaused(value) {
      enginePaused = Boolean(value)
      for (const voice of voices) voice.set()
      if (context.state === "closed") return Promise.resolve()
      return Promise.resolve(enginePaused ? context.suspend() : context.resume()).finally(reconcile)
    },
    setMuted(value) {
      engineMuted = value
      for (const voice of voices) voice.set()
    },
    setBusMuted(bus, value) {
      if (value) muted.add(bus)
      else muted.delete(bus)
      for (const voice of voices) voice.set()
    },
    setBusPaused(bus, value) {
      if (value) paused.add(bus)
      else paused.delete(bus)
      for (const voice of voices) voice.set()
    },
    close() {
      for (const voice of voices) voice.stop()
      return context.close()
    }
  }
}
