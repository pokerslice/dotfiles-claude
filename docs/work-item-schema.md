# Work-Item Schema

A documented, machine-parseable schema for the work items that agents consume in
this repo. It is governed by the Requirements-to-Release model dogfooded in
`docs/agent-backlog.md`. Every Requirement worked by an agent MUST carry the six
Description sections defined here; `templates/work-item.md` is the fill-in copy.

## Description sections (the six)

Every Requirement's `System.Description` is authored in HTML and contains exactly
these six `<h2>` sections, in this order. They are the machine-parseable contract:
a parser splits on the `<h2>` headings and keys on the heading text.

| # | Section | Purpose | Parseable as |
|---|---------|---------|--------------|
| 1 | **Context** | Why this requirement exists. | prose |
| 2 | **Target files** | Explicit paths / globs the change lands in. | list of paths |
| 3 | **Acceptance** | Verifiable statements — one per assertion in the tagged test. | list |
| 4 | **Verify** | Exact command, e.g. `bats tests/requirements/req-<id>.bats`. | code span |
| 5 | **Definition of Done** | Test green; PR opened on a feat branch; RD set Pass + VerificationDate. | prose |
| 6 | **Routing** | Explicit specialist agent (overrides the classifier). | agent name |

## Azure DevOps model mapping (KjellDev process: "Agile with Agent Support")

The WIT and field reference names below are the **actual** ones in the KjellDev
process — verified against the live project, not assumed.

- **Component** (`AgilewithAgentSupport.Component`) — a CMDB CI. The component id is
  carried in `Custom.CorrelationId`; `Custom.RepoUrl` points at the git repo;
  `Custom.ComponentClass` is the CMDB class (e.g. `cmdb_ci_library`). This repo's
  component is titled `dotfiles-claude`.
- **Agent Enabled Requirement** (`AgilewithAgentSupport.AgentEnabledRequirement`) —
  the requirement. In scope when `System.State = Approved`. `Custom.ValidFrom`
  bounds applicability. Related-linked to its Component.
- **Agent Requirement Delivery** (`AgilewithAgentSupport.AgentRequirementDelivery`) —
  child of a Requirement; reflects the latest release. Default state `Unreleased`.
  Carries `Custom.ComponentIDs` (picklist of component ids — human-readability),
  `Custom.VerificationMethod` (picklist: `Automated Test`, `Code Review`,
  `Demonstration`, `Inspection`, `Manual Test`), `Custom.VerificationResult`,
  `Custom.VerificationDate`.

### Verification

A requirement-tagged test emits a `requirement_id` and a result. This repo uses
**BATS** (TAP output, which `parse_test_results.sh` supports). Test naming:

```
@test "REQ-<workItemId>: <assertion>" { ... }
```

The Requirement Delivery is intended to be updated by a CI pipeline on each release:
the pipeline runs the tagged tests and writes `VerificationMethod = Automated Test`,
`VerificationResult`, and `VerificationDate` back onto the RD for the component.

## Tags

`agent-ops`, `agent-ready`, `verify:test`.

## Notes / known gaps

- The `Custom.ComponentIDs` picklist is process-managed; a new Component's id is not
  selectable until the picklist includes it. The field is redundant (human-readable)
  — the RD→Requirement→Component hierarchy is the source of truth.
- The plan in `docs/agent-backlog.md` referenced field names (`TargetApplicability`,
  `DeliveryState`, `VerifiedOn`) that do not exist in this process; the real fields
  are documented above.
