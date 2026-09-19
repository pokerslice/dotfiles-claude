# Board Flow: How the Board is the Source of Truth

The board is not just a tracking tool — it is the backlog. Work items authored to the board flow through a plan → refinement → orchestrator → release loop, with human and agent edits feeding back into the same pipeline.

## The work-item model: Requirement → Epic → Feature → Story → RD

This repo dogfoods the Requirements-to-Release model. Work items form a hierarchy:

| Level | WIT | Purpose |
|-------|-----|---------|
| **Requirement** | `Agent Enabled Requirement` | The **what** — durable, business-level statement of behavior (BDD `Given/When/Then`). Technology-agnostic. No file paths, commands, or agent names. |
| **Epic** | `Agent Enabled Epic` | The initiative; why this body of work exists. **Optional** — only create when ≥2 related Features need aggregation. |
| **Feature** | `Agent Enabled Feature` | A deliverable slice of an Epic. **Optional** — only create when ≥2 related or dependent Stories need aggregation. |
| **Story** | `Agent Enabled User Story` | The worked unit — small, independent, normally one PR. **Always present** — the unit of implementation. |
| **Requirement Delivery (RD)** | `Agent Requirement Delivery` | The verification evidence record. One per Requirement per component. Overwritten each release (current-state, not a history log). |

**Implementation is always based on Stories.** Epics and Features organize and sequence; only a Story is dispatched to an agent.

A Requirement and a work item may each be authored first. A Requirement may exist with zero Stories (intent declared, awaiting delivery), and a Story may be created first by a human or agent and later linked to — or used to spawn — a Requirement.

## Right-sizing: hierarchy depth matches scope

The hierarchy is not fixed — it flexes to match the plan's scope:

- **Small plan** (one independent unit of work) → a single Story, linked directly to its Requirement. The Story's `System.Parent` is omitted; no Epic or Feature is created.
- **Related or dependent Stories** → create a Feature to aggregate them when they share aggregated information (a feature toggle, common context).
- **Related Features** → create an Epic to aggregate them when they advance the same initiative.

Never create an Epic or Feature that would hold exactly one child and carry no extra information — skip the level and link the child directly to its parent (or, for a Story, directly to the Requirement).

## The loop: plan → refinement → orchestrator → release

```
 ┌──────────────────────────────────────────────────────────────┐
 │  Plan                                                        │
 │  ├─ docs/agent-backlog.md (dogfooded R2R backlog)          │
 │  ├─ docs/exec-plan.md (per-repo off-AzDO work)             │
 │  └─ Direct prompt (split, new tree, edits)                  │
 └───────────────────┬──────────────────────────────────────────┘
                     │
                     v
 ┌──────────────────────────────────────────────────────────────┐
 │  Refinement Agent                                            │
 │  ├─ Authors Requirements (BDD Behavior), Epics, Features,   │
 │  │  Stories to the board in `New` state                     │
 │  ├─ Tags Stories `agent-ready` when ready                   │
 │  ├─ Stops — does NOT drain or execute the backlog           │
 │  └─ Board = standing backlog, across all plans              │
 └───────────────────┬──────────────────────────────────────────┘
                     │
                     v
 ┌──────────────────────────────────────────────────────────────┐
 │  Scheduled Detector (read-only)                              │
 │  ├─ Runs daily (GitHub Actions .github/workflows/detect.yml) │
 │  ├─ Queries the board and reports three categories:         │
 │  │  - REFINE: work items needing refinement                 │
 │  │  - IMPLEMENT: Stories ready for implementation           │
 │  │  - COVERAGE-GAP: Requirements with no delivery/RD        │
 │  └─ Never mutates the board (read-only scan)                │
 └───────────────────┬──────────────────────────────────────────┘
                     │
                     v
 ┌──────────────────────────────────────────────────────────────┐
 │  Orchestrator (separate step, drains standing backlog)      │
 │  ├─ Queries board for `New` + `agent-ready` Stories         │
 │  │  linked to `Approved` Requirements                        │
 │  ├─ Selects highest-priority Story (cross-plan)             │
 │  ├─ Claims it atomically (New → InDevelopment)              │
 │  ├─ Dispatches specialist agents (feature-builder, etc.)    │
 │  ├─ Moves Story to `Deployed` when PR is ready              │
 │  ├─ Loops until ready set is empty, blocked, or context >60%│
 │  ├─ Rolls up parent Feature/Epic states                     │
 │  └─ Invokes retrospective agent (if ≥1 Story completed)     │
 └───────────────────┬──────────────────────────────────────────┘
                     │
                     v
 ┌──────────────────────────────────────────────────────────────┐
 │  Release Workflow                                            │
 │  ├─ Runs on merge to main (.github/workflows/release.yml)   │
 │  ├─ Re-runs quality gate (ShellCheck, config lint, BATS)    │
 │  ├─ Computes next version from conventional commits         │
 │  ├─ Tags release, publishes GitHub Release                  │
 │  └─ Runs record-verification.sh:                            │
 │     - Harvests @verifies REQ-NNN from passing tests         │
 │     - Updates each Requirement's RD with verification       │
 │       result, version, method, date, pipeline evidence      │
 │     - Stamps Pass/Fail, transitions RD state                │
 └──────────────────────────────────────────────────────────────┘
```

## How human or agent board edits are picked up

The board is the source of truth. Human and agent edits feed into the same pipeline:

### 1. Scheduled read-only detector (triage)

Every day at 06:00 UTC, the detector scans the board and reports three categories:

- **REFINE**: work items needing refinement
  - Childless Epics or Features (no decomposition yet)
  - `Approved` Requirements with no delivering Story
  - Stories that are `New` but not tagged `agent-ready`
- **IMPLEMENT**: Stories ready for implementation
  - State = `New`, tagged `agent-ready`, linked to an `Approved` Requirement
- **COVERAGE-GAP**: Requirements with no delivering Story or no passing RD

The detector is **read-only** — it issues no POST/PATCH requests, never mutates the board. It just reports what needs attention.

### 2. Bidirectional refinement of human-authored items

When you (or another human) create an Epic, Feature, or Requirement in the board UI, the refinement agent can **flesh it out**:

- A human-created Epic is decomposed into the appropriate Features and/or Stories needed to deliver it, without replacing the Epic's own content.
- A human-authored Requirement is decomposed into the delivery hierarchy (Epic → Feature → Story, or directly to Stories if the scope is small) needed to satisfy it, while preserving the Requirement's **Behavior** section intact.
- The human's original title, description, and acceptance criteria are left **as-is** — the agent augments (creates children, links, and fills gaps) but does not overwrite the human-authored content.

When refinement runs **again** on a previously refined item (iterative re-run), the reconcile is **idempotent** and **non-clobbering**:

- Match existing children by stable key (`System.Title` or Requirement+component for RDs). Do not create duplicates.
- **Add what's missing** — create new children, links, or fields the plan calls for but the board lacks.
- **Leave human-authored content intact** — if a human has edited a field, do not replace it with agent-generated content. Recognize that humans and agents co-author the board.
- **Surface conflicts for human resolution** — when the plan and a human edit disagree (e.g., the plan expects a Story title of "X" but the board shows a human renamed it to "Y"), flag the conflict in the reconciliation plan's `notes:` section rather than overwriting.

This mode supports human-first planning: a human drafts the high-level intent (Epic or Requirement), and refinement fleshes it into the deliverable board state the orchestrator can consume.

### 3. The orchestrator draining New + agent-ready Stories

The orchestrator runs as a separate, cadence-driven step (or on-demand). It queries the board for `New` + `agent-ready` Stories with `Approved` linked Requirements, and drains them into PRs.

The orchestrator does not re-refine items or re-author the backlog. It only reads and executes.

### 4. The release write-back stamping Requirement Deliveries

On every release (merge to main), the release workflow:

1. Runs the requirement-tagged test suite (`tests/requirements/`).
2. Maps each `@verifies REQ-NNN` annotation to its test result (Pass/Fail).
3. Updates each Requirement's RD with:
   - `Custom.VerificationResult` (Pass or Fail)
   - `Custom.VerificationMethod` (Automated Test)
   - `Custom.VerificationVersion` (the released version tag)
   - `Custom.VerificationDate` (release date)
   - `Custom.PipelineUrl` and `Custom.PipelineId` (GitHub Actions run URL and ID)
   - State transition (`Released` for Pass, `Failing` for Fail)

The write-back is **board-platform-agnostic** (`BOARD_PLATFORM=azuredevops` today; JIRA/GitHub adapters can be added later) and runs via `scripts/record-verification.sh`.

CI authenticates via GitHub OIDC federation (`azure/login`, no stored secret) as the primary path (AB#522); the `AZURE_DEVOPS_PAT` secret is a legacy fallback only. Until either credential is available, the write-back runs in safe dry-run mode (logs intended updates, exits 0, does not fail the release).

## Feedback enters the same pipeline

When you have feedback (a bug, a feature request, an improvement idea), file it **as a board work item**:

- **Requirement** for new behavior
- **Story** (tagged `defect`) for bugs

Tag it appropriately, and the scheduled detector will flag it as a REFINE candidate. Refinement refines it, and the orchestrator drains it. This is the dogfood loop — feedback enters the same pipeline as everything else.

See [feedback.md](feedback.md) for exact commands and the board UI path.

## Planning a new Feature while a drain is running

You don't interrupt the drain — **authoring is decoupled from execution**, so you plan
in a *separate* session while the first Feature keeps draining.

A Claude Code session is a single conversation loop: when one session is acting as the
orchestrator, it's busy dispatching specialists and waiting on them. To plan at the same
time, open a **second session** in the same repo and run **plan → refinement** there to
author the new Feature onto the board. The two sessions never talk to each other — they
talk to the board.

This is safe by construction:

- **Refinement creates, it doesn't claim.** Planning only adds `New` items; it never
  touches the Stories the running drain already claimed (`claim_item` / `InDevelopment`),
  so there's no race.
- **One-shot drain semantics.** The running orchestrator drains the set that was ready
  *when it started*. Items you add mid-drain wait for the **next** drain or a concurrent
  runner — they're never yanked in half-finished. (See
  [parallel-multi.md](parallel-multi.md).)
- **The detector** will surface your new Feature as a REFINE/IMPLEMENT candidate on its
  next scheduled run, so it gets triaged even if you do nothing else.

If you just want to capture intent without an agent, file the Feature/Requirement
directly as board work items (`az boards work-item create` or the board UI, per
[feedback.md](feedback.md)) — refinement refines it later and the next drain executes it.

Rule of thumb: **one session executes (orchestrator), another plans (refinement) — the
board is the hand-off.** It's the same pattern as two people working in parallel.

## Related

- [Parallel workflow (single person)](parallel-single.md) — the basics when you're the only runner
- [Parallel workflow (multiple people)](parallel-multi.md) — atomic claim and assignment-aware selection for teams
- [Feedback via board work items](feedback.md) — how to file a bug or feature request
- [Work-item schema](../work-item-schema.md) — authoritative WIT/field/state definitions
