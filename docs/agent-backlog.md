# Agent-Ops Backlog — governed by the Requirements-to-Release model

This backlog improves how Claude agents consume work items. It is **dogfooded**:
the work items that build the agent process are themselves governed by the same
requirement model used in the `Req Test` policy-as-code system.

## Decisions (locked)

| Question | Decision |
|----------|----------|
| Depth | **Model-faithful work items + requirement-tagged tests.** No Conftest/OPA pipeline ported into this repo. |
| Project | **KjellDev** (MCP default). *Pre-flight:* verify it carries the `Requirement` / `Requirement Delivery` / `Component` WITs + `Custom.*` fields. |
| Component | **`dotfiles-claude`** (Component work item already created by the user; `System.Title = "dotfiles-claude"`). |
| Four-eyes | **Relaxed for this repo.** Orchestrator may self-complete (open PR, run tagged test, set RD = Pass) without 2 human approvers. The real `requirements_gate.rego` in Req Test is NOT modified. |

## Model mapping

The requirement model (from `Req Test`):

- **Component** WIT — `System.Title` *is* the component id → here `dotfiles-claude`.
- **Requirement** WIT — `System.State = Approved` to be in scope; `Custom.ValidFrom`
  bounds applicability; linked to the Component.
- **Requirement Delivery** (child of Requirement) — `Custom.ComponentIDs`,
  `Custom.TargetApplicability = Applicable`, `Custom.DeliveryState`,
  `Custom.VerificationMethod`, `Custom.VerificationResult`, `Custom.VerifiedOn`.
- **Verification** — a requirement-tagged test emitting `requirement_id` + result.
  This repo uses **BATS** (emits **TAP**, a format `parse_test_results.sh` supports).
  Test naming: `@test "REQ-<workItemId>: <assertion>"`.

### Work-item Description template (every Requirement)

```
## Context        — why this requirement exists
## Target files   — explicit paths / globs the change lands in
## Acceptance      — verifiable statements (one per assertion in the tagged test)
## Verify          — exact command, e.g. `bats tests/requirements/req-<id>.bats`
## Definition of Done — tagged test green; PR opened on feat branch; RD set Pass/VerifiedOn
## Routing         — explicit specialist agent (overrides classifier)
```

Tags: `agent-ops`, `agent-ready`, `verify:test`.

## Backlog (5 Requirements → 1 Requirement Delivery each, component `dotfiles-claude`)

> Requirement work-item IDs are assigned by AzDO at creation. The tagged BATS test
> for each item references that real id, so creation order is: **create Requirement
> → capture id → author `tests/requirements/req-<id>.bats`**.

| # | Requirement (statement) | Target files | Verification (BATS) | Routing | Pri |
|---|--------------------------|--------------|---------------------|---------|-----|
| A **(pilot)** | The process SHALL provide a documented, machine-parseable work-item schema. | `docs/work-item-schema.md`, `templates/work-item.md` | asserts both files exist and contain the 6 template sections | feature-builder | 1 |
| B | Each specialist agent SHALL have a defined consumption contract. | `docs/agent-conventions.md` + each `agents/**/*.md` | asserts doc exists and every agent file links it | feature-builder | 2 |
| C | The orchestrator SHALL define a structured item→agent handoff + completion report. | `agents/orchestration/orchestrator.md` + specialists | asserts handoff/report block present | feature-builder | 3 |
| D | The orchestrator SHALL route only to agents that exist. | `agents/orchestration/orchestrator.md` (+ new agent stubs) | parses dispatch table; asserts every routed agent has a file | feature-builder | 4 |
| E | Tracking formats (PROGRESS, exec-plan) SHALL be reproducible templates. | `templates/progress.md`, `templates/exec-plan.md` | asserts files exist and match documented format | feature-builder | 5 |

`VerificationMethod = Test` for all (automated BATS). ISMS / Source-Citation /
Domain fields left `N/A — internal tooling` unless mapped later.

All route to **feature-builder** because the dispatch targets for `chore`/`docs`
(`refactor-advisor`, `docs-writer`) do not yet exist — item **D** fixes that.

## Execution phases

0. **(done)** AzDO MCP auth fixed (`AZURE_DEVOPS_AUTH_METHOD=pat`). Requires Claude restart.
1. **Pre-flight (post-restart):** `get_me` + `list_projects`; confirm KjellDev has the
   Requirement/RD/Component WITs + `Custom.*` fields and the `dotfiles-claude` Component.
   **If the WITs/fields are absent → stop and report; do not create generic items.**
2. **Create backlog:** create the 5 Requirements (State=Approved, ValidFrom=today, linked
   to Component `dotfiles-claude`) + a Requirement Delivery child each
   (`TargetApplicability=Applicable`, `DeliveryState=Planned`, `VerificationMethod=Test`).
3. **Pilot (item A), then pause:** orchestrator → feature-builder writes the schema +
   template → author `tests/requirements/req-<A-id>.bats` → `bats` green → open PR on
   `feat/work-item-schema` → set RD `VerificationResult=Pass`, `VerifiedOn=now`,
   `DeliveryState=Verified` → **pause for review** before items B–E.
