// SPDX-License-Identifier: MIT OR Apache-2.0
import assert from "node:assert/strict"
import test from "node:test"
import { createBrowserAudio } from "./web.mjs"

const buffer = { numberOfChannels: 1, length: 48000, duration: 1 }

function fixture() {
  const param = () => ({ setTargetAtTime() {}, cancelScheduledValues() {}, setValueAtTime() {} })
  const node = () => ({ connect: next => next, disconnect() {} })
  const context = {
    state: "running", currentTime: 0, sampleRate: 48000, resumes: 0,
    async suspend() { this.state = "suspended" },
    async resume() { this.resumes++; this.state = "running" },
    createDynamicsCompressor: () => ({
      ...node(), threshold: {}, knee: {}, ratio: {}, attack: {}, release: {}
    }),
    createGain: () => ({ ...node(), gain: param() }),
    createBufferSource: () => ({ ...node(), playbackRate: param(), start() {}, stop() {} }),
    createBiquadFilter: () => ({ ...node(), Q: {}, frequency: param() }),
    createChannelSplitter: node,
    createChannelMerger: node
  }
  return createBrowserAudio(context)
}

test("only autoplay suspension triggers automatic resume", async () => {
  const host = fixture()
  await host.setPaused(true)
  assert.ok(host.start(buffer))
  assert.equal(host.start(buffer, { oneshot: true }), null)
  assert.equal(host.context.resumes, 0)
  await host.setPaused(false)
  await host.context.suspend()
  assert.ok(host.start(buffer))
  assert.equal(host.context.resumes, 2)
})

test("stealing compares audible levels for new and existing shots", async () => {
  const host = fixture()
  const shot = options => host.start(buffer, { oneshot: true, mix: { gain: 2 }, ...options })
  const voices = Array.from({ length: 64 }, () => shot({ mix: { gain: 1 } }))
  host.setBusPaused("Ui", true)
  assert.equal(shot({ bus: "Ui" }), null)
  host.setBusMuted("Music", true)
  assert.equal(shot({ bus: "Music" }), null)
  for (const pitch of [0, -1, NaN, Infinity]) assert.equal(shot({ pitch }), null)
  host.setMuted(true)
  assert.equal(shot(), null)
  host.setMuted(false)
  await host.setPaused(true)
  assert.equal(shot(), null)
  await host.setPaused(false)
  assert.ok(voices.every(v => !v.ended))
  voices[17].set({ bus: "Ui" })
  assert.ok(shot({ mix: { gain: 0.1 } }))
  assert.ok(voices[17].ended)
  assert.equal(voices.filter(v => v.ended).length, 1)
})
