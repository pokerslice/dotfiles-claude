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

The model separates the durable **what** (Requirement) from the disposable **how**
(Epic → Feature → Story). Full schema: [`work-item-schema.md`](work-item-schema.md).
WIT reference names below are verified against the live KjellDev process.

- **Component** (`AgilewithAgentSupport.Component`) — `System.Title` *is* the
  component id → here `dotfiles-claude`.
- **Agent Enabled Requirement** (`AgilewithAgentSupport.AgentEnabledRequirement`) —
  business-level, technology-agnostic. `System.State = Approved` to be in scope
  (workflow `Review → Approved → Deprecated → Retired`); `Custom.ValidFrom` bounds
  applicability; linked to the Component. Holds **Context + Behavior (BDD) +
  Governance** only — no paths, commands, or agents.
- **Agent Enabled Epic / Feature / User Story**
  (`AgilewithAgentSupport.AgentEnabledEpic` / `…Feature` / `…UserStory`) — the
  delivery hierarchy. The **Story** is the worked unit (~1 PR), carries the plan,
  and links to the Requirement(s) it **Satisfies**. Stories run
  `New → InDevelopment → Deployed → Released`; Epics/Features run
  `New → Active → Resolved → Closed`. The orchestrator picks up Stories that are
  **New** and tagged `agent-ready`.
- **Agent Requirement Delivery** (`AgilewithAgentSupport.AgentRequirementDelivery`)
  — child of a Requirement; `Custom.ComponentIDs`, `Custom.VerificationMethod`,
  `Custom.VerificationResult`, `Custom.VerificationDate`.
- **Verification** — the executable test lives with the delivering Story's code and
  is annotated `# @verifies REQ-<id>`; CI maps passing tests to Requirements and
  writes back the RD. This repo uses **BATS** (emits **TAP**, supported by
  `parse_test_results.sh`).

### Description templates

- Requirement → `templates/requirement.md` (Context / Behavior / Governance).
- Epic / Feature / Story → `templates/work-item.md`.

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

0. **(done, historical)** AzDO MCP auth fixed (`AZURE_DEVOPS_AUTH_METHOD=pat`). Requires Claude restart.
   Superseded by AB#522: the MCP now uses `AZURE_DEVOPS_AUTH_METHOD=azure-cli` (`az login`),
   with the PAT kept only as a legacy fallback.
1. **Pre-flight (post-restart):** `get_me` + `list_projects`; confirm KjellDev has the
   Requirement/RD/Component WITs + `Custom.*` fields and the `dotfiles-claude` Component.
   **If the WITs/fields are absent → stop and report; do not create generic items.**
2. **Create backlog:** create the Requirements (`State=Approved`, `Custom.ValidFrom=today`,
   linked to Component `dotfiles-claude`) + a Requirement Delivery child each
   (`Custom.VerificationMethod="Automated Test"`), and a delivering Story per
   Requirement (`State=New`, `agent-ready`, **Satisfies**-linked to the Requirement).
3. **Pilot (item A), then pause:** orchestrator → feature-builder writes the schema +
   template → author the `@verifies REQ-<A-id>` BATS test → `bats` green → open PR on
   `feat/work-item-schema` → set the Story `Deployed`, set RD
   `Custom.VerificationResult=Pass`, `Custom.VerificationDate=now` → **pause for
   review** before items B–E.
