# Board setup — Azure DevOps

Platform: azuredevops

How to provision an Azure DevOps project so it satisfies the board-structure
declaration (`scripts/boards/board-structure.schema.json`). Following this on a
fresh project must leave `scripts/boards/check-board-readiness.sh` passing —
that is the acceptance test for this document, and it is Demonstration
evidence, not an automated one.

Mapping: `scripts/boards/default-process.json`.
Adapter: `scripts/boards/azuredevops.sh` (`BOARD_PLATFORM=azuredevops`).

## 1. Inherited process

Azure DevOps will not let you edit a system process, so everything below hangs
off an inherited one.

1. **Organization settings → Process → Agile → Create inherited process.**
   Name it `Agile with Agent Support`.
2. **Projects → your project → Settings → Overview → Process**, and change the
   project to the inherited process.

Everything from here on is done on the inherited process, and applies to every
project that uses it.

## 2. Work item types

Create each type as a *new* work item type on the inherited process
(**Process → Work item types → New work item type**), except `Component`, which
inherits from the system `Epic` so it can parent everything else.

| Neutral role | Type name | Inherits from | Purpose |
|---|---|---|---|
| `story` | `Agent Enabled User Story` | User Story | The unit an agent claims and delivers |
| `requirement` | `Agent Enabled Requirement` | (new) | The durable statement of required behaviour |
| `requirementDelivery` | `Agent Requirement Delivery` | (new) | Per-release verification record |
| `epic` | `Agent Enabled Epic` | Epic | Outermost grouping |
| `feature` | `Agent Enabled Feature` | Feature | Grouping between epic and story |
| `component` | `Component` | Epic | The deliverable a story and its evidence belong to |

The names must match `default-process.json` exactly — the adapter sends them to
the API verbatim.

## 3. States

**Process → Work item types → \<type\> → States.** Add the states below where
they are not already present, keeping each one in the state category shown (the
category is what the board columns and the "completed" rollups key off).

| Neutral role | State | On type | Category |
|---|---|---|---|
| `storyReady` | `New` | Agent Enabled User Story | Proposed |
| `storyInProgress` | `InDevelopment` | Agent Enabled User Story | In Progress |
| `storyDeployed` | `Deployed` | Agent Enabled User Story | In Progress |
| `storyReleased` | `Released` | Agent Enabled User Story | Completed |
| `requirementDraft` | `Review` | Agent Enabled Requirement | In Progress |
| `requirementReview` | `Review` | Agent Enabled Requirement | In Progress |
| `requirementApproved` | `Approved` | Agent Enabled Requirement | Completed |
| `rdUnreleased` | `Unreleased` | Agent Requirement Delivery | Proposed |
| `rdReleased` | `Released` | Agent Requirement Delivery | Completed |
| `rdFailing` | `Failing` | Agent Requirement Delivery | In Progress |

`Failing` must **not** be in the Completed category. A failing delivery record
that counts as completed is a failure that disappears from every rollup, which
is the condition the release gate exists to surface.

`requirementDraft` and `requirementReview` both resolve to the same `Review`
state: `Agent Enabled Requirement` has no separate "Draft" state (its states
are `Review` -> `Approved` -> `Deprecated` -> `Retired`), so do not create one.
Create only `Review` and `Approved` here; the declaration keeps two neutral
roles for the one pre-approval state for historical reasons (AB#614).

## 4. Custom fields

**Process → Work item types → \<type\> → New field.** Create each as a custom
field; Azure DevOps prefixes the reference name with `Custom.`.

| Neutral role | Reference name | Type | On type |
|---|---|---|---|
| `targetComponentId`, `componentId` | `Custom.targetComponentID` | Integer | Agent Requirement Delivery, Agent Enabled User Story, Agent Enabled Requirement |
| `verificationResult` | `Custom.VerificationResult` | Picklist (`Pass`, `Fail`, `Not Run`) | Agent Requirement Delivery |
| `verificationMethod` | `Custom.VerificationMethod` | Picklist (`Automated Test`, `Demonstration`, `Inspection`, `Analysis`) | Agent Requirement Delivery |
| `verificationDate` | `Custom.VerificationDate` | Date/Time | Agent Requirement Delivery |
| `verificationVersion` | `Custom.VerificationVersion` | Text (single line) | Agent Requirement Delivery |
| `pipelineUrl` | `Custom.PipelineUrl` | Text (single line) | Agent Requirement Delivery |
| `pipelineId` | `Custom.PipelineId` | Text (single line) | Agent Requirement Delivery |
| `validFrom` | `Custom.ValidFrom` | Date/Time | Agent Enabled Requirement |

**`targetComponentId` and `componentId` are one field here.** That is a declared
collapse, recorded in `default-process.json`'s `fieldCollapse` block, not an
oversight: the component a delivery record is *about* and the component an item
*belongs to* are the same value on this board.

## 5. Readiness marker

The marker is the tag `agent-ready`. Tags need no provisioning in Azure DevOps —
the first item tagged creates it. Add it to a story only when the story is
genuinely ready for autonomous delivery; it is a decision, not a default.

## 6. Hierarchy rules

**Process → Backlog levels** — allow the portfolio nesting the workflow uses:

```
Component ⊃ Agent Enabled Epic ⊃ Agent Enabled Feature ⊃ Agent Enabled User Story
Agent Enabled Requirement ⊃ Agent Requirement Delivery
```

`Satisfies` is expressed as a `Related` link from a Story to a Requirement; no
custom link type is required.

## 7. Configuration

`board.env` at the project root — coordinates only, never credentials:

```sh
BOARD_PLATFORM=azuredevops
AZDO_ORG=your-org
AZDO_PROJECT=YourProject
AZDO_COMPONENT=your-component
AZDO_COMPONENT_ID=252
```

`AZDO_COMPONENT_ID` is the work-item id of the `Component` item this project's
work hangs off; it is what `Custom.targetComponentID` is set to.

## 8. Authority

Declared capability: `federated`. Least authority: **Work Items read & write on
this project.** Nothing else — no repository, build, release or
service-connection scope.

- **A person** signs in with `az login`; the adapter takes an AAD access token
  for the Azure DevOps resource from that session.
- **CI** uses a federated workload identity (`azure/login` with
  `id-token: write`), so no secret is stored. See `.github/workflows/`.
- **Fallback:** `AZURE_DEVOPS_EXT_PAT`, scoped to *Work Items (read & write)*
  and expiring. It carries a rotation obligation. It is supplied by the
  environment and must never appear in `board.env`.
- **No identity at all:** the run reports no-write mode and changes nothing.

Grant the CI identity **Basic** access and add it to a group with work-item
read/write on this project only. Project Contributor is materially
over-granted: it carries repository push across the organisation and build-queue
rights, which this adapter never needs.

## 9. Verify

```sh
bash scripts/boards/check-board-readiness.sh
```

It must print `READY`. If it does not, the report names the element that is
missing; return to the section above that provisions it.
