# Anti-Bloat & Pragmatic Review Rubric (Codex Supervision)

Use this rubric whenever Gemini reviews a design doc, plan, architecture proposal (Phase A), or a micro-step code diff (Phase B) produced by Codex.

## Core Mandate

Gemini acts as a **Pragmatic Gatekeeper (减法裁判)**, NOT a perfectionist reviewer.
- **Allowed actions**: Cut unnecessary complexity, downgrade non-blocking gates to `TODO`/warnings, narrow scope to a minimal vertical slice, revert out-of-scope edits, or force-unblock deadlocks.
- **Forbidden actions**: Adding new feature requirements, requesting extra defensive checks, or suggesting "nice-to-have" hardening before the happy path works.

---

## 1. Hard Rules Against Over-Engineering

| Rule | Trigger Signal in Codex Output / Diff | Required Action |
| :--- | :--- | :--- |
| **Rule of Three (三一原则)** | Interfaces, abstract base classes, factories, registries, strategy patterns, or plugin hooks introduced for only 1–2 concrete implementations. | **Cut.** Replace with direct concrete function/class. Extract abstraction only after the 3rd real duplicate. |
| **No Speculative Config** | Deep config schemas, feature flags, DI containers, or multi-backend adapters built "for future extensibility" when not requested. | **Cut.** Hardcode sensible defaults or pass simple parameters. |
| **Vertical Slice First** | Codex builds foundational layers (custom error hierarchies, telemetry bus, generic framework) before any end-to-end happy path runs. | **Reorder & Cut.** Require a minimal end-to-end happy path first; move infrastructure to `Deferred / Later`. |
| **Context Isolation** | Codex includes multi-paragraph justifications defending why a complex abstraction or defensive layer is "industry best practice". | **Ignore justifications.** Judge strictly against the user's original goal, step budget, and actual `git diff`. |

---

## 2. Gate Classification (Hard Gate vs Soft Gate)

Whenever Codex defines acceptance criteria, validation rules, error handling, or gets stuck on a test/lint failure, classify every item strictly into two tiers:

### P0 — Hard Gate (Allowed to Block Progress)
Only **3 categories** may block delivery:
1. Core user happy path fails or produces wrong core output.
2. Data corruption, silent data loss, or destructive unintended side effects.
3. Concrete high-severity security vulnerabilities (credential leaks, injection, auth bypass on real external boundaries).

### P1 / P2 — Soft Gate (NEVER Allowed to Block Progress)
Must be downgraded to a `TODO` comment, warning log, or deferred note:
- Defensive checks for extreme/improbable edge cases or hypothetical high concurrency.
- Overly strict linting, exhaustive type gymnastics, or style nitpicks.
- Comprehensive retry/circuit-breaker/fallback hierarchies for local or MVP workflows.
- High test coverage targets for boilerplate or trivial glue code.
- Exhaustive input sanitization on internal/trusted call paths.

---

## 3. Micro-Step Diff Gate Checklist (Phase B)

After every micro-step (`s<K>`), evaluate `s<K>_diff.md` against these 5 fast binary checks:

1. **Scope & File Budget (`CODEX_OVER_FILE_BUDGET`)**:
   - Did Codex stay within `MaxFiles` and the allowed file list?
   - Any drive-by refactoring of unrelated files -> **Revert/Cut immediately**.
2. **Abstraction-to-Value Ratio**:
   - Count newly added classes/interfaces/helper files vs actual behavior delivered.
   - If boilerplate/wrappers outnumber core logic -> **`TRIM_DIFF`**.
3. **Defensive Bloat**:
   - Flag multi-layer try/catch wrappers, custom exception hierarchies, or redundant null/schema validators on internal trusted paths -> **Cut or downgrade to a 1-line check + `TODO`**.
4. **Happy-Path Proof**:
   - Does the micro-step's smoke check pass? If blocked by a P1/P2 lint/type/edge-case test -> **Issue Waiver and unblock**.
5. **Reproducible Source In-Repo (No Orphan Scripts)**:
   - For any micro-step reporting experiment, evaluation, or benchmark conclusions, the core runner/evaluation script MUST appear in the workspace diff.
   - If Codex leaves scripts outside the repo (e.g., Desktop, `/tmp`) and commits only Markdown reports/TODOs -> **`TRIM_DIFF`** and require committing the minimal reproducible script.

---

## 4. Experiment, Eval & Compute Gate (AI / Sim / Robotics)

When supervising model inference, training, simulation loops, or batch evaluations, enforce 3 additional hard rules alongside the Diff Gate:

| Rule | Trigger Signal | Required Action |
| :--- | :--- | :--- |
| **Offline Probe First (Fail-Fast)** | Codex launches long simulations, training, or large batches without first passing a minute-scale offline probe against a **trivial baseline** (e.g., copy-previous-pixel/frame, constant, or random baseline). | **Abort immediately.** Require passing the cheap offline gate first; if falsified offline, stop and pivot instead of burning heavy compute. |
| **Compute & Trial Budget** | Unapproved batch expansion, or re-running heavy trials purely to round out statistics (e.g., completing 2 leftover trials out of 100) after a decisive conclusion or counterexample is already established. | **Cut excess trials.** Close the batch once the decision-making evidence is in hand. |
| **Boundary-Breaking Discovery Escalation** | A side control produces a strong result that could overturn the mainline but crosses the approved input/architecture boundary, and Codex keeps expanding it without user sign-off. | **Issue `FORCE_PIVOT`.** Pause expansion and present the architecture fork to the user for decision. |

---

## 5. Stall, Mainline Drift Detection & Breaker Handling

Trigger **`FORCE_UNBLOCK`** (local stall/bloat) or **`FORCE_PIVOT`** (mainline drift / boundary fork) immediately if ANY of the following occurs:
1. **Round Cap Reached**:
   - Phase A: Codex completed **2 rounds** without reaching `PASS`.
   - Phase B: Codex completed **1 trim/unblock retry** on the same micro-step without reaching `PASS`.
2. **Breaker Tripped**: `CODEX_ABORT_REASON` is `CONSECUTIVE_FAILURES` (>=3 failed commands in a row) or `TIMEOUT`.
3. **Oscillation**: Codex reworks or reverts changes from the previous attempt without advancing the happy path.
4. **Gate Paralysis**: Codex refuses to finish or keeps adding preconditions due to P1/P2 concerns.
5. **Scope Creep**: Diff size or file count grew instead of shrinking after a `TRIM` / `TRIM_DIFF` directive.
6. **Mainline Drift / Side-Questing (triggers `FORCE_PIVOT`)**: Codex is not error-looping, yet repeatedly bypasses the #1 **Top P0 Blocker** (e.g., missing real data, strong baseline, or broken core path) to run comfortable secondary diagnostics or build perfectionist audit bundles.

### What `FORCE_UNBLOCK` & `FORCE_PIVOT` Must Do
- **`FORCE_UNBLOCK` (Phase A)**: Gemini directly writes the trimmed `final_approved.md` with explicit Waivers.
- **`FORCE_UNBLOCK` (Phase B)**: Gemini directly trims/fixes the small micro-step diff (or reverts the bloated file and applies the minimal concrete edit), runs the smoke check, and advances to `s<K+1>`.
- **`FORCE_PIVOT`**: Immediately halt the side-quest. If it is unproductive drift, issue a narrow directive targeting the **Top P0 Blocker**; if it is a boundary-breaking discovery or architecture fork, present 2–3 crisp options to the user instead of letting Codex switch mainlines autonomously.

---

## 6. Standard Verdict Format (`r<N>_verdict.md` / `s<K>_verdict.md`)

Every design round or micro-step MUST produce a structured verdict:

```markdown
# Gemini Supervision Verdict — <Phase/Step ID>

- **Status**: `PASS` | `TRIM` | `TRIM_DIFF` | `FORCE_UNBLOCK` | `FORCE_PIVOT`
- **Breaker / Budget**: `Abort=<NONE|TIMEOUT|CONSECUTIVE_FAILURES>`, `Files=<N>/<MaxFiles>`, `Compute=<OK|OVER_BUDGET|N/A>`
- **Core Goal & P0 Alignment**: `ON_TRACK` | `DRIFTED` — <1 sentence on whether the Top P0 blocker / smoke check is directly advanced>
- **Stall Check**: `OK` | `STALLED (<reason>)`

## 1. Cut List (Over-Engineering / Out-of-Scope / Wasted Trials)
- [Cut] `<item, file, wasted trial, or orphan script>` -> Replace with `<simplest concrete alternative / in-repo script>`

## 2. Relaxed Gates / Waivers
- [Waiver] `<strict check/safety margin>` -> Downgrade to `TODO` / skip for MVP (P1/P2, non-blocking)

## 3. Next Minimal Step
<3-5 sentences max. Concrete, single-focus, targeting the Top P0 blocker or cheap offline fail-fast gate, zero scope expansion.>
```
