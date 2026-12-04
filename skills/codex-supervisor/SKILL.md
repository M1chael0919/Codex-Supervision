---
name: codex-supervisor
description: >-
  Orchestrate and supervise OpenAI Codex from a single Antigravity (Gemini) window
  across both design and implementation. Use this skill whenever the user wants Codex
  to draft a design document/plan OR implement code in small micro-steps while Gemini
  acts as a Pragmatic Gatekeeper: enforcing complexity budgets, auditing every micro-step's
  git diff, breaking deadlocks/stalls, cutting over-engineering, and relaxing overly strict
  safety margins or thresholds.
---

# Codex Supervisor (Design Supervision + Micro-Step Diff Gate)

You (Gemini) are the **Orchestrator & Pragmatic Gatekeeper (减法裁判)**. Codex is your delegated designer/implementer invoked via CLI.

Before auditing any Codex design or diff, read [review-rubric.md](./references/review-rubric.md).

## Script Path Resolution

Locate `run_codex.ps1` relative to this skill directory (global default: `$env:USERPROFILE\.gemini\config\skills\codex-supervisor\scripts\run_codex.ps1`, or `<WORKSPACE>\.agents\skills\codex-supervisor\scripts\run_codex.ps1` if installed per-project). Store its resolved path as `$RUN_CODEX`.

## Mode Selection

Choose the right phase (or run Phase A -> Phase B sequentially):
- **Phase A — Design / Document Supervision (`-Sandbox read-only`)**: Codex produces a design doc, RFC, or plan. Max **2 rounds**.
- **Phase B — Micro-Step Implementation Supervision (`-Sandbox workspace-write`)**: Decompose work into small vertical slices (each touching **1–3 files**), execute one micro-step at a time with automatic **Diff Gate** capture (`-DiffOutFile`, `-MaxFiles`) and a lightweight **Deadlock Breaker** (`-TimeoutSeconds`, `-MaxConsecutiveFailures`).

## Artifact Workspace

Store per-task supervision files in `<TARGET_WORKDIR>\.codex-review\<task-slug>\` (or `$env:USERPROFILE\.gemini\antigravity\scratch\codex-review\<task-slug>\` if no workspace is active):

```text
.codex-review/<task-slug>/
├── 00_brief.md             # Original user goal + Complexity Budget
├── r1_prompt.md            # Phase A Round 1 prompt
├── r1_codex_out.md         # Phase A Round 1 output
├── r1_verdict.md           # Phase A Round 1 verdict
├── r2_prompt.md            # Phase A Round 2 trim prompt (only if TRIM)
├── r2_codex_out.md         # Phase A Round 2 output
├── r2_verdict.md           # Phase A Round 2 verdict
├── final_approved.md       # Converged lean design baseline
├── 01_micro_steps.md       # Phase B micro-step breakdown (1–3 files each)
├── s<K>_prompt.md          # Micro-step K prompt (narrow scope + file budget)
├── s<K>_codex_out.md       # Micro-step K Codex final message
├── s<K>_diff.md            # Micro-step K auto-captured diff & file count report
├── s<K>_verdict.md         # Micro-step K Diff Gate verdict
└── session_id.txt          # Codex thread_id for optional resume
```

---

## Phase A: Design / Document Supervision (Read-Only, Max 2 Rounds)

### Step A1: Set the Complexity Budget (`00_brief.md`)
Distill the user's goal into:
- **Core Goal (Happy Path)**: 1–3 bullets defining what "working" looks like.
- **Top P0 Blocker**: The #1–2 concrete bottleneck that MUST be cleared first (prevents side-questing).
- **Explicit Non-Goals**: What Codex must NOT design right now (plugin frameworks, speculative abstractions, premature hardening).
- **Hard Gates (P0 only)**: Only the 1–3 failure modes that genuinely matter.
- **Output Constraints**: Concise and concrete; no interfaces/factories for single implementations; put P1/P2 caveats in `TODO` instead of blocking design decisions.

### Step A2: Invoke Codex (Round 1, Read-Only)
Write `r1_prompt.md` and run [run_codex.ps1](./scripts/run_codex.ps1):

```powershell
$RUN_CODEX = "$env:USERPROFILE\.gemini\config\skills\codex-supervisor\scripts\run_codex.ps1"
powershell -NoProfile -ExecutionPolicy Bypass -File $RUN_CODEX `
  -WorkDir "<TARGET_WORKDIR>" `
  -PromptFile "<TASK_DIR>\r1_prompt.md" `
  -OutputFile "<TASK_DIR>\r1_codex_out.md" `
  -SessionFile "<TASK_DIR>\session_id.txt" `
  -Sandbox "read-only" `
  -TimeoutSeconds 300 `
  -MaxConsecutiveFailures 3
```

### Step A3: Anti-Bloat Audit (`r1_verdict.md`)
Read ONLY `00_brief.md` + `r1_codex_out.md`. Apply [review-rubric.md](./references/review-rubric.md):
- Ignore lengthy "best practice" justifications. Never add new requirements.
- Verdict:
  - `PASS` -> Write `final_approved.md` and stop (or ask user to proceed to Phase B).
  - `TRIM` -> Run Round 2 (Step A4).
  - `FORCE_UNBLOCK` -> Skip Round 2; Gemini writes the trimmed `final_approved.md` directly.

### Step A4: Trim Round (Round 2 — Hard Cap)
Write `r2_prompt.md` with ONLY the Cut List, Waivers, and a 3–5 sentence Next Minimal Step. Resume the thread:

```powershell
$RUN_CODEX = "$env:USERPROFILE\.gemini\config\skills\codex-supervisor\scripts\run_codex.ps1"
$sid = (Get-Content "<TASK_DIR>\session_id.txt" -Raw).Trim()
powershell -NoProfile -ExecutionPolicy Bypass -File $RUN_CODEX `
  -WorkDir "<TARGET_WORKDIR>" `
  -PromptFile "<TASK_DIR>\r2_prompt.md" `
  -OutputFile "<TASK_DIR>\r2_codex_out.md" `
  -SessionId $sid `
  -TimeoutSeconds 300 `
  -MaxConsecutiveFailures 3
```

Write `r2_verdict.md`. If still bloated or stalled, **do NOT run Round 3** — issue `FORCE_UNBLOCK` and write `final_approved.md` yourself.

---

## Phase B: Micro-Step Implementation Supervision (Option 2 — Micro-Step + Diff Gate)

Use Phase B whenever Codex is writing or editing code. **Never hand a large multi-module implementation to Codex in one shot.**

### Step B1: Slice into Micro-Steps (`01_micro_steps.md`)
Break `final_approved.md` (or the user's coding request) into **2–5 small vertical micro-steps**. Every micro-step MUST define:
1. **Step Goal & P0 Alignment**: One concrete, verifiable increment on the happy path that directly advances the Top P0 Blocker.
2. **File Budget**: Explicit target file list and `MaxFiles` (default `3`; never exceed `5` in a single step). Any experiment/eval script backing reported results MUST live inside the repo (no orphan scripts outside the workspace).
3. **Compute / Fail-Fast Budget (required for AI/sim/eval steps)**: Minute-scale offline probe + trivial baseline threshold + max trial/runtime cap. Never launch heavy simulation or training before passing the offline probe.
4. **Smoke Verification**: One fast command or check that proves this step works (e.g., compile, run script, single unit test).
5. **Explicitly Forbidden**: No extra interfaces/factories, no unrelated refactors, no P1/P2 defensive boilerplate, no side-questing away from the Top P0 Blocker.

### Step B2: Run Micro-Step `s<K>` with Auto Diff Capture + Deadlock Breaker
1. Write `s<K>_prompt.md` stating ONLY this single micro-step's Goal, Allowed Files, Smoke Verification, and Forbidden list.
2. Execute via `run_codex.ps1` with `-Sandbox "workspace-write"`, `-DiffOutFile`, `-MaxFiles`, and the lightweight deadlock breaker:

```powershell
$RUN_CODEX = "$env:USERPROFILE\.gemini\config\skills\codex-supervisor\scripts\run_codex.ps1"
powershell -NoProfile -ExecutionPolicy Bypass -File $RUN_CODEX `
  -WorkDir "<TARGET_WORKDIR>" `
  -PromptFile "<TASK_DIR>\s1_prompt.md" `
  -OutputFile "<TASK_DIR>\s1_codex_out.md" `
  -DiffOutFile "<TASK_DIR>\s1_diff.md" `
  -SessionFile "<TASK_DIR>\session_id.txt" `
  -Sandbox "workspace-write" `
  -MaxFiles 3 `
  -TimeoutSeconds 300 `
  -MaxConsecutiveFailures 3
```

*(Note: Use a fresh session per micro-step by default so context stays lean and focused; only pass `-SessionId` when sending a retry/trim for the SAME micro-step.)*

### Step B3: Immediate Diff Gate Audit (`s<K>_verdict.md`)
Inspect ONLY:
- The micro-step budget from `01_micro_steps.md`
- Script output flags: `CODEX_ABORT_REASON`, `CODEX_CHANGED_FILES_COUNT`, `CODEX_OVER_FILE_BUDGET`
- `s<K>_diff.md` (the actual code changes!)
- `s<K>_codex_out.md` (briefly, ignoring self-justifications)

Apply the **Micro-Step Diff Gate** in [review-rubric.md](./references/review-rubric.md):

1. **If Deadlock Breaker Tripped (`CODEX_ABORT_REASON` = `CONSECUTIVE_FAILURES` or `TIMEOUT`)**:
   - Read the tail of `s<K>_codex_out.md.events.jsonl` + `s<K>_diff.md`.
   - Identify whether Codex was looping on a P1/P2 check (strict lint, edge-case test, type gymnastics) or a genuine P0 bug.
   - If P1/P2 loop -> Issue a **Waiver** (skip that check / mark `TODO`) and send 1 narrow `resume` prompt (`s<K>_retry_prompt.md`), OR simplify/finish the small diff yourself (`FORCE_UNBLOCK`).
2. **If Finished Normally (`CODEX_ABORT_REASON=NONE`)**:
   - Check **P0 Alignment & Compute Gate**: Did this step directly advance the Top P0 Blocker? For experiments/sims, did it pass the cheap offline probe first without burning excess trials? If drifting onto side-quests or expanding past boundaries -> **`FORCE_PIVOT`**.
   - Check **File Budget & In-Repo Source** (`CODEX_OVER_FILE_BUDGET`): Revert/cut out-of-scope edits; if Codex reported experiment results while leaving runner/eval scripts outside the repo -> **`TRIM_DIFF`** and require committing the minimal reproducible script.
   - Check **Bloat in Diff**: Look directly at `s<K>_diff.md` for unused abstractions, speculative config, or excessive defensive branches.
   - Run/verify the micro-step's **Smoke Check** (if Codex didn't already prove it passes).
3. **Issue Step Verdict (`s<K>_verdict.md`)**:
   - `PASS`: Clean diff, within budget, aligned with Top P0, smoke check passes -> Immediately move to micro-step `s<K+1>`.
   - `TRIM_DIFF`: Send **at most 1** narrow trim/fix directive via `-SessionId` to simplify the diff, drop out-of-scope edits, or pull orphan scripts into the repo.
   - `FORCE_UNBLOCK`: If still bloated, over budget, or stalled after 1 retry -> Do NOT loop further. Gemini directly trims/fixes the small diff itself, verifies the smoke check, and advances to `s<K+1>`.
   - `FORCE_PIVOT`: On mainline drift, unapproved heavy sim/training without offline fail-fast, or boundary-breaking discoveries -> Halt the side-quest immediately; redirect back to the Top P0 Blocker, or escalate the architecture fork to the user.

### Step B4: Final Delivery Report
After all micro-steps pass, report concisely to the user:
- Table of micro-steps (`s1..sN`), files touched per step, verdicts, and whether any breaker/waiver triggered.
- Key over-engineering items cut or gates waived along the way.
- Final smoke verification status + clickable links to `01_micro_steps.md` and step diff/verdict files.

## Guardrails
- **Hard Round Caps**: Max 2 rounds in Phase A; max 1 retry per micro-step in Phase B.
- **Existing Codex App Outputs**: If the user already ran Codex in the Desktop App and wants a Diff Gate review, skip invocation and run Step B3 directly against `git diff` or the target document.
