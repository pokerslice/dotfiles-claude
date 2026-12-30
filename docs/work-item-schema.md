# Requirement & Work-Item Schema

A documented, machine-parseable schema for the two distinct artifact families
agents consume in this repo, governed by the Requirements-to-Release model
dogfooded on this repo's own agent-ops backlog.

The model separates **what** from **how**, because they have different
lifecycles and governance:

- A **Requirement** is the durable, business-level statement of behavior. It must
  survive a change of technology or infrastructure. It carries **no** file paths,
  commands, or agent names.
- A **Work Item** (Epic → Feature → Story) is the disposable plan and the unit of
  delivery. It carries the implementation specifics and is what an agent turns
  into a PR. It does **not** restate acceptance criteria — it *links to* the
  Requirement(s) whose behavior it delivers.

Either may be authored first: a Requirement may exist with zero work items (intent
declared, awaiting delivery), and a Story may be created first by a human or agent
and later linked to — or used to spawn — a Requirement.

---

## 1. Requirement schema (the *what*)

WIT: **Agent Enabled Requirement** (`AgilewithAgentSupport.AgentEnabledRequirement`).

Business-level and technology-agnostic. The `System.Description` is authored in
HTML and contains exactly these three `<h2>` sections, in order. A parser splits
on the `<h2>` headings and keys on the heading text.

| # | Section | Purpose | Parseable as |
|---|---------|---------|--------------|
| 1 | **Context** | The business reason this requirement exists. No solution detail. | prose |
| 2 | **Behavior** | One or more BDD scenarios (`Given / When / Then`). This *is* the acceptance contract. | Gherkin blocks |
| 3 | **Governance** | Owner, rationale for `ValidFrom`, links to superseded requirements. | prose |

Governance lives in fields, not prose, where AzDO provides them:

- `System.State` — `Review` (draft) → `Approved` (in force) → `Deprecated` /
  `Retired` (superseded or withdrawn). A requirement is **in scope** when
  `Approved`.
- `Custom.ValidFrom` — bounds applicability.
- Related-linked to its **Component** (`AgilewithAgentSupport.Component`), whose
  `System.Title` is the component id (here: `dotfiles-claude`).

A Requirement deliberately contains **no** Target files, Verify command, or
Routing. Those are implementation details and live on the Story.

### BDD authoring

Each scenario is a `Given / When / Then` block describing observable behavior in
business terms. Scenarios are the source of truth for acceptance; the executable
test that proves a scenario lives with the delivering Story's code (see §3).

```gherkin
Scenario: <behavior name>
  Given <business precondition>
  When <business action>
  Then <observable outcome>
```

---

## 2. Work-item schema (the *how*)

Three WITs form the delivery hierarchy:

| Level | WIT | Holds |
|-------|-----|-------|
| Epic | `AgilewithAgentSupport.AgentEnabledEpic` | The initiative; why this body of work exists; links to the Requirements it advances. **Optional** — only create when ≥2 related Features need aggregation. |
| Feature | `AgilewithAgentSupport.AgentEnabledFeature` | A deliverable slice of an Epic; the feature-toggle that gates it, if any. **Optional** — only create when ≥2 related or dependent Stories need aggregation. |
| Story | `AgilewithAgentSupport.AgentEnabledUserStory` | The worked unit — small, independent, normally one PR. **Always present** — the unit of implementation. |

**Implementation is always based on Stories.** Epics and Features organize and
sequence; only a Story is dispatched to an agent.

### Hierarchy depth matches scope

The hierarchy depth is not fixed — it flexes to match the plan's scope:

- **Small plan** (one independent unit of work) → a single Story, linked directly to
  its Requirement. The Story's `System.Parent` is omitted; no Epic or Feature is
  created.
- **Related or dependent Stories** → create a Feature to aggregate them when they
  share aggregated information (a feature toggle, common context, etc.).
- **Related Features** → create an Epic to aggregate them when they advance the same
  initiative.
- **Never** create an Epic or Feature that would hold exactly one child and carry no
  extra information — skip the level and link the child directly to its parent (or,
  for a Story, directly to the Requirement).

### Story Description sections (the machine-parseable contract)

Every Story's `System.Description` contains these `<h2>` sections, in order:

| # | Section | Purpose | Parseable as |
|---|---------|---------|--------------|
| 1 | **Goal** | What this story delivers, in one or two sentences. | prose |
| 2 | **Satisfies** | The Requirement(s) this story delivers behavior for, by id. The linked Requirement's **Behavior** is the acceptance contract — do not restate it here. | list of REQ ids |
| 3 | **Approach** | The implementation plan. | prose |
| 4 | **Target files** | Explicit paths / globs the change lands in. | list of paths |
| 5 | **Verify** | Exact command that runs the story's test(s). | code span |
| 6 | **Feature toggle** | Toggle key gating this story, or `none`. Used when a story can ship value ahead of a dependency. | flag key |
| 7 | **Dependencies** | Other Story ids this depends on, or `none`. | list of ids |
| 8 | **Routing** | Explicit specialist agent (overrides the classifier). | agent name |

`templates/work-item.md` is the fill-in copy for all three levels.
`templates/requirement.md` is the fill-in copy for a Requirement.

### Story lifecycle (board states)

Stories move through the four-state lifecycle of the `Agent Enabled User Story`
WIT, which the orchestrator and agents honor:

| State | Meaning | Who acts |
|-------|---------|----------|
| `New` | Ready to build (carries the `agent-ready` tag). **The orchestrator picks up Stories in this state.** | human / agent authors it |
| `InDevelopment` | The agent is converting it to code and opening a PR. | agent |
| `Deployed` | PR open and green; ready to go to prod. | agent sets on PR-ready |
| `Released` | In production. | release process |

An agent only converts a Story to production code from `New` (and only when its
linked Requirement is `Approved`). It moves the Story to `InDevelopment` while
working, sets `Deployed` when the work is ready for prod, and the item reaches
`Released` once shipped.

> Epics and Features use a different workflow — `New → Active → Resolved → Closed`
> — since they organize rather than get built directly.

### Story order, size and value (board fields)

The process profile names these as the optional `fields.rank`, `fields.size` and
`fields.value` roles (`scripts/boards/default-process.json`); the adapters read
the names from there, never hardcoded (AB#988).

| Concept | Profile role | Field | Notes |
|---|---|---|---|
| Rank (backlog order) | `rank` | `Microsoft.VSTS.Common.StackRank` | `query_ready` returns ready Stories by rank ascending, then id; an unranked Story comes after every ranked one. This is the order the drain follows. |
| Size | `size` | `Microsoft.VSTS.Scheduling.StoryPoints` | Effort, complexity and dependency range: `1`, `2`, `3`, `5`, `8`. Recorded for `/refine` and `/retro`; the drain computes nothing from it. |
| Value | `value` | `Microsoft.VSTS.Common.BusinessValue` | `1`, `3`, `5`. Recorded for `/refine` and `/retro`; the drain computes nothing from it. |

These are standard Agile-process fields, not `Custom.*` fields. The GitHub
profile declares none of them; its ordering is in `docs/board-port.md`
§ query_ready.

### Story ↔ Requirement linking

A Story **satisfies** its Requirement(s) (many-to-many): one Requirement may need
many Stories; one Story may satisfy more than one Requirement. The link — not
duplicated text — is how an agent retrieves the BDD behavior that defines "done"
for the story.

Azure DevOps has no Satisfies link type, so on that board the link is a
`Related` link (`System.LinkTypes.Related`) from the Story to the Requirement,
and the Story's **Satisfies** section names the Requirement by id. A Story also
has a `Related` link to its Component, so the linked item's type is what tells
the two apart. This is a convention; nothing on the board enforces it. What each
platform does with a `Satisfies` link is in `docs/board-port.md` § link_items.

### Feature toggles for decoupling

When Story B depends on Story A but can deliver value independently, gate B's
behavior behind a feature toggle (recorded in the Story's **Feature toggle**
section) rather than blocking B on A. This keeps Stories independently shippable.

---

## 3. Verification & the Requirement Delivery

WIT: **Agent Requirement Delivery** (`AgilewithAgentSupport.AgentRequirementDelivery`).
One RD per Requirement per component. It is a **current-state** record — it reflects
the *latest* release and is overwritten each release. (AzDO retains prior revisions,
but the RD is not a usable history log; per-release history would need a separate
record.)

### Links — the component ↔ requirement spine

- **RD → Requirement**: `System.Parent` (Hierarchy). The RD is a child of the
  Requirement it verifies.
- **RD → Component**: a direct `System.LinkTypes.Related` link to the Component is
  the **structural source of truth**, mirrored by `Custom.targetComponentID` (the
  component id, e.g. `dotfiles-claude`) as a denormalized field for board/query.

An RD's component **must** match its parent Requirement's component (the Requirement
also carries its own `Related` link to that Component).

### Fields — one canonical field per concept

| Concept | Field | Notes |
|---|---|---|
| Component (denormalized) | `Custom.targetComponentID` | = the Component's `System.Title` / id |
| **Release version** | `Custom.VerificationVersion` | the **component release** this RD reflects (SemVer tag preferred, else pipeline build number). Always the latest, since the RD is overwritten. |
| Verification method | `Custom.VerificationMethod` | picklist: `Automated Test`, `Code Review`, `Demonstration`, `Inspection`, `Manual Test` |
| Verification result | `Custom.VerificationResult` | `Pass` / `Fail` — aligns with State (`Released` ≈ Pass, `Failing` ≈ Fail) |
| Verification date | `Custom.VerificationDate` | when the result was recorded |
| Evidence | `Custom.PipelineUrl`, `Custom.PipelineId` | the CI run that produced the result |

State: `Unreleased → Released → Failing → Retired`.

**Removed from the process** (minimal-process trim, 2026-06-21 — Epic 430): every custom
WIT previously carried the same ~60 shared `Custom.*` fields. The unused ones were detached,
leaving only the fields above. Gone from the RD include `Custom.ComponentIDs`,
`Custom.targetComponentName`, `Custom.CorrelationId`, `Custom.Version`,
`Custom.LatestVersion`, `Custom.LastVerified`. After the trim: the **RD** keeps the 7 fields
above; the **Requirement** keeps `targetComponentID` + `ValidFrom`; the **Component** keeps
`targetComponentID` + `ComponentOwner` + `BusinessApplication` + `RepoUrl`; and **Epic /
Feature / Story** carry **no** custom fields (System.* and the standard
`Microsoft.VSTS.*` fields only, such as the Story's rank, size and value above).

### How the RD is filled

The test file lives with the delivering Story's code, not in a path named after the
requirement. The test→requirement mapping is carried *in the test*, by annotation:

```
# @verifies REQ-<requirement-id>
@test "REQ-<requirement-id>: <scenario assertion>" { ... }
```

A small manifest (the `@verifies` annotations, harvested across the suite) maps each
passing test to the Requirement(s) it proves. On release, CI writes onto each
verified Requirement's RD: `VerificationMethod`, `VerificationResult`,
`VerificationDate`, `VerificationVersion` (the release version), `targetComponentID`,
and the `PipelineUrl` / `PipelineId` evidence — and ensures the RD → Component
`Related` link exists.

This repo uses **BATS** (TAP output, which `parse_test_results.sh` supports). The
runner and file layout are implementation details of a Story and may change without
touching any Requirement.

---

## Tags

`agent-ops`, `agent-ready`, `verify:test`.

## Notes / known gaps

- The RD reflects only the **latest** release (overwritten each release); it is not
  a per-release history log. Capturing release history would need a separate record.
- `Custom.VerificationVersion` always shows the latest released version for the same
  reason — there is no older-version trail on the RD.
- The CI write-back step (`azure-pipelines.yml`, `record_verification` stage) is
  documented but needs a PAT / service connection wired before it can PATCH RDs.
