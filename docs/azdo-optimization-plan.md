# Plan: Optimizing Azure DevOps for the agent model

Status: **design** (no destructive changes yet). Scope: align the AzDO process and board
structure to our current board-driven agent model, retire the legacy "agent-enabled"
plugin/custom-pages approach, and give teams a clean way to separate boards and filter by
component. Tracked as **Epic 430**.

---

## 1 · Interaction model — the board is the API

We are **replacing** the legacy model (an AzDO plugin + custom work-item pages/fields where
board users chat with agents synchronously). In the new model:

- **The board is the source of truth and the interface.** Users create/edit work items;
  the **detector** (scheduled, read-only) triages them; **refinement** fleshes them out; the
  **orchestrator** drains them. Interaction is **asynchronous, via board state** — tags
  (`agent-ready`), states, and fields — not a synchronous plugin call.
- **Decision:** board-state polling (detector + cron). No service-hook bridge for now.
- **Future option (not in scope):** AzDO **Service Hooks** on work-item events (tag added /
  state change / comment command) → `repository_dispatch` to trigger an orchestrator run for
  near-real-time interaction. Captured so we don't rebuild a plugin if we want responsiveness
  later.

**Implication:** the plugin-era custom pages and the fields that existed only to drive in-board
agent chat can be **removed** from the process (see §2).

---

## 2 · Minimal process design

**Principle:** the process should contain *only* the WITs, fields, and states our model uses —
dedicated fields for the data we create, nothing for data we don't. Our model's used set is
already authoritative in **`scripts/boards/default-process.json`** + `docs/work-item-schema.md`.
The minimal process = that set.

### KEEP (the model's used set)

**Work item types**
- Agent Enabled **Requirement** (the *what*; 3 Description sections: Context / Behavior / Governance)
- Agent Enabled **Epic**, **Feature**, **User Story** (delivery hierarchy; Story has 8 Description sections)
- Agent **Requirement Delivery** (RD — the verification record)
- **Component** (the CMDB CI)

**Custom fields (the data we create)**
| Field | On | Purpose |
|---|---|---|
| `Custom.targetComponentID` | RD (+ Requirement link) | which component this delivers/verifies |
| `Custom.VerificationResult` | RD | Pass / Fail |
| `Custom.VerificationMethod` | RD | picklist (Automated Test, …) |
| `Custom.VerificationDate` | RD | when verified |
| `Custom.VerificationVersion` | RD | released version |
| `Custom.PipelineUrl`, `Custom.PipelineId` | RD | CI evidence |
| `Custom.ValidFrom` | Requirement | applicability date |
| `Custom.componentID` | Component | the component id |

**States** (per the workflows): Requirement `Review→Approved→Deprecated→Retired`; Story
`New→InDevelopment→Deployed→Released`; RD `Unreleased→Released→Failing→Retired`;
Epic/Feature/Component `New→Active→Resolved→Closed`. **Tags:** `agent-ready`, `agent-ops`.
Standard `System.*` fields (State, Title, Description, Tags, AssignedTo, Parent, AreaPath).

### DROP (confirm via the audit story before removing)

- **Plugin-era interaction fields & custom work-item pages** (the in-board agent-chat UI).
- Legacy/unused fields previously flagged: `Custom.TargetApplicability`, `Custom.DeliveryState`,
  `Custom.VerifiedOn`, `Custom.ComponentIDs` (picklist), `Custom.targetComponentName`,
  `Custom.requirementID/requirementName`, `Custom.Version/LatestVersion/LastVerified/CorrelationId`
  on the RD (several already removed in the 2026-06-14 cleanup).

### Execution approach (deferred — design-only now)

1. **Audit** the live process via the Work Item Tracking **Process REST API** (az can't call it;
   use an AAD bearer token + REST; process **"Agile with Agent Support"**, `processId =
   372edaad-0a5a-48ee-b8e0-10c82fc352a2`). Produce the exact field/control inventory + confirmed
   keep/drop.
2. **Review** the drop list (org-wide; removes data on existing items — low risk here since the
   board was recently rebuilt).
3. **Trim**: remove unused fields per WIT (`DELETE /workItemTypes/{wit}/fields/{ref}` — detaches
   per-WIT only) and remove plugin pages/controls; keep the layout to the parsed sections.
4. Re-run the requirement-test suite + a board round-trip.

> The process model is now **profile-driven** (`default-process.json`), so trimming the process
> and updating the profile stay in lockstep — the profile is the contract.

---

## 3 · Team boards — Area Path = team

**Decision:** separate boards per team = a **Team + Area Path per team** in the shared project.

- Create an **Area Path** per team (e.g., `KjellDev\TeamA`, `KjellDev\TeamB`) and a **Team**
  whose default area = that path; its board/backlog then shows only that area's items.
- Every work item carries an **Area Path = owning team**. Refinement sets it when authoring (add
  `areaPath` to the per-project config/profile if it should default).
- Cross-team rollups use queries spanning area paths.

**Guideline — add a team:** create the Area Path → create the Team (default area = the path) →
its board is scoped automatically; new items default to the team's area.

---

## 4 · Component filtering — a cross-cutting dimension

**Component is *not* a team.** A component (CMDB CI) can be worked by multiple teams, and a team
owns multiple components — so **do not** map Component to Area Path.

- Components live as the **Component WIT** + the **`Custom.targetComponentID`** field (and the
  Requirement/RD→Component `Related` link) we already use.
- **Filter backlogs/boards by component** via:
  - **Board filters + saved queries** on `targetComponentID` (or the Component link) — the
    durable, structural way.
  - An **optional component tag** mirrored onto items for one-click board filtering.
- **Recommended:** keep `targetComponentID` as the source of truth; add a saved **"by component"**
  query per active component; optionally mirror as a tag for quick board filtering.

**Guideline — a component view:** create a shared query `WHERE targetComponentID = <component>`
(optionally scoped to a team's Area Path) → pin it / add the field as a board column + filter.

### How it combines

A work item carries **Area Path (team)** + **`targetComponentID` (component)**. Team boards are
scoped by area; within a team's board you filter to a component via the field/tag. One Requirement
for component X may be delivered by Stories owned by different teams — Area Path tracks *who*,
`targetComponentID` tracks *what*.

---

## 5 · Execution roadmap (tracked on the board — Epic 430)

| Step | Type | Ready? |
|---|---|---|
| Audit live process → confirmed keep/drop list | read-only | ready |
| Trim process to the minimal field set (+ retire plugin pages) | **destructive, org-wide** | needs review |
| Update `default-process.json` in lockstep with the trim | config | follows the trim |
| Document team board setup (Area Path = team) | docs | ready |
| Document component filtering (field/tag + saved queries) | docs | ready |

The destructive trim is gated on the audit + human review; the docs and audit can proceed
independently.
