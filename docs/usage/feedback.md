# Gathering Feedback via Board Work Items

The efficient feedback loop for dotfiles-claude is the **board**. File bugs and feature requests as work items, and they flow through the same refinement → orchestrator → release pipeline as everything else.

## Why file feedback on the board?

When you dogfood your own process, feedback becomes a first-class citizen:

- It is **triaged** by the scheduled detector alongside all other work (REFINE/IMPLEMENT/COVERAGE-GAP categories).
- It is **refined** by the same refinement agent that authors Stories from plans.
- It is **drained** by the orchestrator in priority order, not as a special case.
- It is **verified** by the release workflow, with passing tests stamping evidence on the Requirement Delivery.

Filing feedback as a work item means it doesn't get lost in an email, a Slack thread, or a TODO comment. It is on the board, visible, prioritized, and trackable.

## What to file as a work item

| Feedback type | WIT to create | Example |
|---------------|---------------|---------|
| **Feature request** or **new behavior** | `Agent Enabled Requirement` | "The orchestrator should skip Stories tagged `blocked`" |
| **Bug** or **defect** | `Agent Enabled User Story` (tagged `defect`) | "scripts/record-verification.sh crashes when a test name has no REQ- prefix" |
| **Chore** or **refactor** | `Agent Enabled User Story` (tagged `chore`) | "Consolidate duplicate board-config loading logic" |
| **Documentation gap** | `Agent Enabled User Story` (tagged `docs`) | "Add a usage guide for multi-person workflows" |

**Requirement** vs **Story**:

- A **Requirement** is durable, business-level, and technology-agnostic. It carries BDD `Given/When/Then` behavior. Use it when the feedback is "the system should behave this way."
- A **Story** is the implementation unit. Use it when the feedback is "fix this bug" or "refactor this script."

When in doubt, file a **Requirement** — refinement can decompose it into Stories later.

## How to file via the CLI

Use the `az` CLI to create a work item directly on the board:

### File a Requirement (new behavior)

```sh
# Set up auth (required)
export AZURE_DEVOPS_AUTH_METHOD=pat
export AZURE_DEVOPS_EXT_PAT=your-pat-here

# Get the board coordinates from board.env
source board.env

# Create the Requirement
az boards work-item create \
  --org "https://dev.azure.com/$AZDO_ORG" \
  --project "$AZDO_PROJECT" \
  --type "AgilewithAgentSupport.AgentEnabledRequirement" \
  --title "The orchestrator should skip Stories tagged 'blocked'" \
  --description "<h2>Context</h2><p>Currently the orchestrator selects all New + agent-ready Stories regardless of tags. When a Story is waiting on an external dependency, there is no way to mark it as skippable.</p><h2>Behavior</h2><pre>Scenario: Skip blocked Stories\nGiven a Story is in New state, tagged agent-ready and blocked\nWhen the orchestrator queries ready Stories\nThen the Story is excluded from the selection</pre><h2>Governance</h2><p>Owner: kjell@tillstrand.com. Valid from 2026-06-21.</p>" \
  --fields "System.Tags=agent-ops" \
          "Custom.ValidFrom=2026-06-21"
```

The Requirement starts in `Review` state. When it's ready, transition it to `Approved`:

```sh
az boards work-item update --id <req-id> --state Approved
```

### File a Story (bug or chore)

```sh
# Create a Story (bug example)
az boards work-item create \
  --org "https://dev.azure.com/$AZDO_ORG" \
  --project "$AZDO_PROJECT" \
  --type "AgilewithAgentSupport.AgentEnabledUserStory" \
  --title "record-verification.sh crashes when test name has no REQ- prefix" \
  --description "<h2>Goal</h2><p>Fix the crash in record-verification.sh when a test name does not contain a REQ- identifier.</p><h2>Satisfies</h2><p>None (defect fix).</p><h2>Approach</h2><p>Add a guard to skip lines that do not match the expected pattern.</p><h2>Target files</h2><p>scripts/record-verification.sh</p><h2>Verify</h2><code>bats tests/requirements/req-XXX.bats</code><h2>Feature toggle</h2><p>none</p><h2>Dependencies</h2><p>none</p><h2>Routing</h2><p>debugger</p>" \
  --fields "System.Tags=agent-ops;defect" \
          "Microsoft.VSTS.Common.Priority=1"
```

Tag it `defect` for bugs, `chore` for refactors, `docs` for documentation, etc. The orchestrator uses tags to classify and route work.

## How to file via the board UI

If you prefer the web UI:

1. Navigate to your board: `https://dev.azure.com/<org>/<project>/_workitems`
2. Click **New Work Item** → select **Agent Enabled Requirement** (for new behavior) or **Agent Enabled User Story** (for bugs/chores).
3. Fill in the **Title** and **Description** (use the HTML `<h2>` section structure defined in [work-item-schema.md](../work-item-schema.md)).
4. Set **Tags** to `agent-ops` (and `defect` / `chore` / `docs` as appropriate).
5. For a Requirement, set **Valid From** to today's date, and transition it to **Approved** when ready.
6. For a Story, set **Priority** (lower number = higher priority).
7. Save.

The work item is now on the board.

## What happens next

1. **Scheduled detector** (daily at 06:00 UTC) scans the board and flags your work item:
   - If it's a childless Requirement or an un-refined Story, it appears in the **REFINE** category.
   - If it's a `New` + `agent-ready` Story linked to an `Approved` Requirement, it appears in the **IMPLEMENT** category.

2. **Refinement** (on-demand or triggered by the detector report):
   - If it's a Requirement, refinement decomposes it into Stories (and Epics/Features if the scope is large).
   - If it's a Story, refinement ensures it has the right fields, links, and tags, then marks it `agent-ready`.

3. **Orchestrator** (on-demand or recurring drain):
   - Queries `New` + `agent-ready` Stories in priority order.
   - Claims your Story, dispatches the appropriate specialist agent (debugger for a bug, feature-builder for a feature).
   - Moves it to `Deployed` when the PR is ready.

4. **Release workflow** (on merge to main):
   - Tags a release.
   - Runs the requirement tests and harvests `@verifies REQ-NNN` annotations.
   - Updates the Requirement Delivery with verification evidence.

Your feedback is now delivered, verified, and stamped on the board.

## Example: filing a bug and seeing it through

You notice `scripts/detect-candidates.sh` crashes when `board.env` is missing. File it:

```sh
# Create the Story
az boards work-item create \
  --org "https://dev.azure.com/kjell0687" \
  --project "KjellDev" \
  --type "AgilewithAgentSupport.AgentEnabledUserStory" \
  --title "detect-candidates.sh crashes when board.env is missing" \
  --description "<h2>Goal</h2><p>Fail gracefully when board.env is missing.</p><h2>Satisfies</h2><p>None (defect).</p><h2>Approach</h2><p>Add a check for board.env existence at the top of the script.</p><h2>Target files</h2><p>scripts/detect-candidates.sh</p><h2>Verify</h2><code>bats tests/requirements/</code><h2>Feature toggle</h2><p>none</p><h2>Dependencies</h2><p>none</p><h2>Routing</h2><p>debugger</p>" \
  --fields "System.Tags=agent-ops;defect" \
          "System.State=New" \
          "Microsoft.VSTS.Common.Priority=1"

# Note the returned work item ID (e.g., 420)
```

Tag it `agent-ready` when it's genuinely ready to build:

```sh
az boards work-item update --id 420 --fields "System.Tags=agent-ops;defect;agent-ready"
```

Next orchestrator drain:

```sh
# In a Claude session
"Work the backlog"
```

The orchestrator picks up Story 420, claims it, dispatches the debugger, and opens a PR. On merge, the release workflow stamps the verification evidence.

## Related

- [Board flow](board-flow.md) — the full plan → refinement → orchestrator → release loop
- [Install and setup](install.md) — clone and configure the repo
- [Work-item schema](../work-item-schema.md) — authoritative WIT/field/state definitions
