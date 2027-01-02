# AGENTS.md — SGL for Blood

Primary entry point for AI coding agents working **with** or **inside** `sgl-blood` (**Blood `0.0.30`**).
For package/spec matrix, multi-platform/sanitizer commands, and full Blood 0.0.30 reference notes, see [`docs/agent-reference.md`](docs/agent-reference.md).

## Repository tooling

Write all new repository tools and their tests in Blood (use Blood when replacing existing tools). Tools may invoke Git and native compilers via `std.sys.Process`.

## Hard rule — never let experiments drive the design

**Never let experiments drive the design.** Before experimenting, state the required behavior, underlying model, invariants, and simplest architecture that satisfies them. Start from first principles and established practice; for a port, trace the reference end to end and explain any deliberate departure.

Use experiments to isolate a defect, falsify a hypothesis, or verify a design (stating the prediction and independent falsification signal). If evidence contradicts the model, stop patching and revisit the design—never accumulate special cases, tuned constants, or extra passes because individual experiments looked better. Before shipping, review the whole path from first principles, remove experimental machinery, and verify on isolated cases and the real workload.

### First-principles architecture & review workflow

Follow global `MODEL_ROUTING.md` for model/effort selection; protect output quality without cold-start waste:

1. **Direct Implementer vs. Design Gate:**
   - When implementing a settled spec or porting a known reference, write the **numbered contract checklist (3–6 items)** in-session and implement directly without an extra delegate hop.
   - Spawn a separate pre-coding **Design Gate** (`gpt-6.3-astra` at `high`/`xhigh`; `gemini-4-carbon` at `high` **only** for novel math derivations with no reference or irreversible foundational ABI sign-offs) only when the mathematical model or cross-subsystem invariants are genuinely unresolved.
   - Run well-specified implementation at `medium` (or `gpt-6.2-sol` at `medium` for tightly-scoped checklists); keep `high` for ambiguous/complex Blood renderer, shader, or concurrency work, and escalate immediately to `high` on any non-obvious failure.
2. **100% Verbatim Handover + Completion Matrix:**
   - When handing off a multi-item contract or review blockers, save the **exact, verbatim** text to a `.md` file and pass that file path directly—**never summarize or paraphrase**.
   - Before declaring a multi-item implementation or remediation pass done, emit a **Completion Matrix** mapping every numbered requirement `#1..#N` → exact `file:line` → exact test/assertion name (or `BLOCKED`).
3. **Fresh-Context Adversarial Review & Targeted Delta Re-Review:**
   - For non-trivial rendering, shader, physics, netcode, or engine changes, run a **fresh, zero-history cross-model adversarial reviewer at `high` effort** (`gpt-6.3-astra` ↔ `gemini-4-neon`; reserve `Carbon` strictly for novel math or numerical/precision bugs that already stumped `Astra`/`Neon`). Bound its context to the exact diff range, changed files, and relevant contract excerpts (trust already-passed test exit results)—probing Slang↔WGSL parity, fast-math/precision edge cases, boundary clamping, loop/step suprema, steady-state allocations, and test falsifiability.
   - After fixing blockers: verify localized 1–3 file fixes directly with an independent failing-then-passing check; run a fresh **delta re-review** (`medium`/`high` on `Neon`/`Astra`, never Carbon) only for multi-file or algorithmic remediation. On any unexpected failure, stop and report the exact measurement instead of weakening assertions or improvising patches.

## Core Verification Commands

Run from repo root (for sanitizer, Metal/Vulkan/D3D12, `gpu_scenarios`, Velox/Thalassa, and WebGPU commands, see [`docs/agent-reference.md`](docs/agent-reference.md#3-extended-verification-sanitizer--multi-platform-commands)):

```sh
blood pkg fetch                                # Populate locked deps on a fresh checkout
blood check && blood lint                      # Type-check & lint workspace (or `blood lint <pkg>`)
BLOOD_CC="$PWD/scripts/sgl-cc" blood test      # Full suite including sgl.host (or `blood test <pkg>`)
BLOOD_NO_VERDICT_CACHE=1 blood test <pkg>      # Bypass verdict cache when debugging
blood guide list | blood map 'sgl.r3d.*' --sig | blood show sgl.r3d.Scene
```

## Non-Negotiable Invariants

1. **Host owns the loop and GPU lifecycle.** Packages never open windows, create devices/queues, or submit encoders behind the caller's back.
2. **Linear resource ownership.** Renderers, scenes, views, GPU registries, audio outputs, capture writers, and network handles are linear owners (`Type.release(move owner)` / `errdefer`), released before their underlying device/sources, including on error paths.
3. **Opaque `u64` GPU handles (`sgl.gpu.Driver`).** Never fabricate handles, mix devices, reuse released handles, or mismatch object types (`0` = absent).
4. **Frame settlement protocol.** Temporal/retained renderers (`sgl.r3d`, `sgl.post_fx`) call `finish_frame` / `settle(true)` only after GPU submission and `discard_frame` / `settle(false)` when dropping or rolling back.
5. **Zero steady-state per-frame allocations.** Hot paths must allocate neither CPU heap storage nor GPU resources once warmed. Inside `sgl.r3d.low_level`, reuse `BytePacker`, `write_stage_words`, `fill_zero_u32`, and `view_buffers_into`.
6. **Metal AGX fast-math reciprocal divergence (critical):** Default Metal fast-math (`fdiv arcp afn`) can schedule a software-folded reciprocal (`1.0 / d`) on one expression and hardware SFU `frcp(d)` (1 ULP apart on non-power-of-two divisors like `0.75`) on another within the same function. **Never use bitwise `==` on divided floats**; compare with an explicit scale- and span-relative tolerance.
7. **Slang & multi-backend parity.** Author built-in shaders in `pkg/r3d/shaders/slang/`, `pkg/display/shaders/slang/`, and shared includes in `pkg/shaders/slang/sgl/`. Keep ABI changes synced across `pkg/gpu/driver.h`, `tools/{metal,vulkan,d3d12}`, `pkg/gpu/web.mjs`, `pkg/gpu_mock/`, and Blood callers. Rebuild `out/sgl-shaders pack` (`metal`/`web`/`spirv`) and exercise WebGPU readbacks (`out/web_test`) as well as native scenarios because Metal does not execute WGSL.
8. **Licenses & provenance.** Never move/remove per-package `LICENSE-*.txt` or `PROVENANCE.md`; record copied code in `licenses/upstreams.json` and regenerate notices via `tools/notices`.
9. **Blood 0.0.30 sharp traps.** `{ CONST }` in patterns binds a local (write `{ CONST: CONST }`); `pub impl` and all-public `priv impl` are rejected (write bare `impl`); never rebind a lent local while an inline slot borrow is live (`view_escapes`). Full list in [`docs/agent-reference.md`](docs/agent-reference.md#4-blood-0030-specifics--platform-limits).

## Where to Read Next

- Package/spec matrix & extended commands: [`docs/agent-reference.md`](docs/agent-reference.md)
- Behavioral specs & docs index: [`specs/README.md`](specs/README.md), [`docs/README.md`](docs/README.md)
- Architecture & `sgl.r3d` pipeline (Layers 2a–5c): [`docs/architecture.md`](docs/architecture.md), [`docs/r3d-pipeline.md`](docs/r3d-pipeline.md)
- Examples & setup: [`docs/getting-started.md`](docs/getting-started.md), [`docs/examples.md`](docs/examples.md)
