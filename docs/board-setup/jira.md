# Board setup — JIRA (specified, not implemented)

Platform: jira

**There is no JIRA adapter.** There is a JIRA specification, and this is it.

The distinction matters: REQ-510 requires that a platform the harness does not
yet support still be *specified* well enough to determine what it must provide,
so that "we have not built it" is never mistaken for "we do not know what it
would take". Everything below is decided, not deferred. Building
`scripts/boards/jira.sh` is then an implementation job against a settled target,
and the conformance suite it must pass already exists.

Mapping: none yet — a `scripts/boards/jira-process.json` built from §1–§4 below.
Adapter: none. Selecting `BOARD_PLATFORM=jira` fails closed, naming the
platforms that do have an adapter.

## 1. Issue types

JIRA's company-managed projects carry issue types per project scheme; a
team-managed project defines them in the project itself. Either satisfies the
declaration. Create a scheme with:

| Neutral role | JIRA issue type | Hierarchy level |
|---|---|---|
| `story` | `Story` | Base (0) |
| `requirement` | `Requirement` | Base (0) |
| `requirementDelivery` | `Requirement Delivery` | Sub-task (-1) of Requirement |
| `epic` | `Epic` | Epic (1) |
| `feature` | `Feature` | Epic (1), or a custom level above Epic on Premium |
| `component` | *(see below)* | — |

**`component` has two admissible mappings** and the choice must be recorded in
the profile, because it changes what `AZDO_COMPONENT_ID`'s counterpart means:

- **as JIRA's native Component field** — natural, but components are not
  issues, so they cannot be parented to and cannot carry their own state; or
- **as an issue type `Component` at the Epic level** — heavier, but preserves
  the "a component is an item you can link to and hang work off" property that
  the Azure DevOps and GitHub mappings both have.

Prefer the second. The first is a valid mapping only for a project that never
needs a component to be a link target.

## 2. Workflow states

JIRA statuses live in a workflow, and a workflow is shared across issue types
unless a workflow scheme assigns different ones. Two workflows:

**Delivery workflow** (Story):

| Neutral role | Status | Category |
|---|---|---|
| `storyReady` | `New` | To Do |
| `storyInProgress` | `In Development` | In Progress |
| `storyDeployed` | `Deployed` | In Progress |
| `storyReleased` | `Released` | Done |

**Governance workflow** (Requirement, Requirement Delivery):

| Neutral role | Status | Category |
|---|---|---|
| `requirementDraft` | `Draft` | To Do |
| `requirementReview` | `Review` | In Progress |
| `requirementApproved` | `Approved` | Done |
| `rdUnreleased` | `Unreleased` | To Do |
| `rdReleased` | `Released` | Done |
| `rdFailing` | `Failing` | In Progress |

`Failing` must sit in the **In Progress** category, not Done. A failing
delivery record in a Done category disappears from every rollup the release
gate reads.

Note that JIRA status *names* are global to the instance: `Released` is one
status shared by both workflows. That is fine — the issue type disambiguates —
but it means renaming it in one workflow renames it in both.

## 3. Fields

JIRA has structured custom fields, so unlike GitHub there is **no collapse**:
every neutral field role gets its own field, and `jira-process.json` needs no
`fieldCollapse` block.

| Neutral role | Field name | Type |
|---|---|---|
| `targetComponentId` | `Target Component` | Number, or Issue Picker if `component` is an issue type |
| `componentId` | `Component Id` | Number (or reuse `Target Component` and declare the collapse) |
| `verificationResult` | `Verification Result` | Select list — `Pass`, `Fail`, `Not Run` |
| `verificationMethod` | `Verification Method` | Select list — `Automated Test`, `Demonstration`, `Inspection`, `Analysis` |
| `verificationDate` | `Verification Date` | Date time picker |
| `verificationVersion` | `Verification Version` | Text field (single line) |
| `pipelineUrl` | `Pipeline URL` | URL field |
| `pipelineId` | `Pipeline Id` | Text field (single line) |
| `validFrom` | `Valid From` | Date time picker |

The profile must carry the **field ids** (`customfield_10042`), not the display
names: JIRA's REST API addresses custom fields by id, and display names are not
unique across an instance. This is the one place where a JIRA profile differs
structurally from the existing two, whose platforms address fields by name.
Resolve them once with `GET /rest/api/3/field` and record them.

Add every field to the screens of the issue types that use them. A field that
is not on an issue type's *create* and *edit* screens is silently dropped by the
API rather than rejected — the JIRA equivalent of the GitHub "wrote to a field
that does not exist" defect.

## 4. Readiness marker

The marker is the **label** `agent-ready`. JIRA labels need no provisioning.
Do not use a component or a custom checkbox: labels are what both other
platforms use, and the marker must stay one concept across platforms.

## 5. Hierarchy and links

- Parent/child: `Epic ⊃ Story` uses the parent field; `Feature ⊃ Epic` needs
  Premium's Advanced Roadmaps hierarchy, and without it `Feature` must be a
  linked issue rather than a parent — record which, in the profile's `_comment`.
- `requirementDelivery` as a sub-task of `requirement` gives the containment
  the workflow needs with no extra configuration.
- `Satisfies`: create a custom **issue link type** named `Satisfies` /
  `Satisfied by`. JIRA supports custom link types natively, so unlike GitHub
  this needs no text-field workaround.
- `Related`: JIRA's built-in `Relates to`.

## 6. Configuration

Coordinates only, never credentials:

```sh
BOARD_PLATFORM=jira
JIRA_SITE=your-org.atlassian.net
JIRA_PROJECT=ABC
JIRA_COMPONENT_ID=10042
```

Adding these to `load-config.sh`'s per-platform validation and to the
configuration-contract table in `docs/board-port.md` is part of building the
adapter; the two are checked against each other.

## 7. Authority

Planned capability: **`token-fallback`**, and this is the most consequential
line in this document.

Atlassian Cloud has no per-repository federated workload identity equivalent to
Azure DevOps' AAD federation or GitHub Actions' workflow token. The options are:

- **A person** — an OAuth 2.0 (3LO) session, which is a genuine
  `user-session`; or
- **Automation** — an API token, or a Connect/Forge app token. Both are stored,
  scoped, expiring credentials.

So a JIRA adapter must declare `token-fallback`, which under REQ-524 means the
run reports a **credential-rotation obligation** every time it starts, and the
platform needs a rotation runbook before it is used for delivery. That is a real
operational cost the other two platforms do not carry, and it should be weighed
before adopting JIRA as a board rather than discovered afterwards.

Least authority to state in the adapter's declaration: **read and write issues
in the configured project, and nothing else** — no admin, no project
administration, no user management.

Credentials come from the environment (`JIRA_API_TOKEN`, `JIRA_USER_EMAIL`);
they must never appear in `board.env`, and `validate-config.sh` fails any
committed file that names them as required configuration.

## 8. Adapter notes

For whoever builds `scripts/boards/jira.sh`:

- Start from the declaration header block in `docs/board-port.md`; it is what
  enrolls the adapter in the conformance suite.
- Declare `@failure-vocabulary: strict` — the transitional `legacy-exit2` is
  closed to new adapters.
- `query` maps naturally onto **JQL** — JIRA is the one other platform that can
  answer the free-form query operation rather than reporting UNSUPPORTED.
- `claim_item` can be genuinely atomic: JIRA supports optimistic concurrency
  via the `If-Match`/version semantics of a transition-with-conditions, so a
  claim can fail cleanly when another runner won. Prefer that to the GitHub
  best-effort pattern.
- 404 is DECLINED, 401/403 is FAILED and must name the identity and the
  remedy — do not map a rejected token onto no-write mode.

## 9. Verify

Once the adapter exists:

```sh
BOARD_CONFORMANCE_ADAPTER=jira PORT_CONFORMANCE_LIVE=1 \
  bats tests/harness/port-conformance.bats
bash scripts/boards/check-board-readiness.sh
```
