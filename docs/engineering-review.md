# Engineering review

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
