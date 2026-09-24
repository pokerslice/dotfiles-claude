# Multi-Person / Multi-Runner Parallel Workflow

How to work the same board when multiple people or runners are draining it in parallel.

## The board is shared, claims are atomic

When two or more runners (people or CI agents) drain the same board, they must coordinate to prevent racing the same Story. The board port provides an **atomic claim protocol** that makes this safe.

Before working a selected Story, each runner **must claim it**:

```sh
scripts/boards/port.sh claim_item <story-id> <runner-id>
```

The claim is a single conditional PATCH (JSON-Patch `test` on revision) that:

1. Verifies the Story is still in `New` state (not yet claimed).
2. Transitions it to `InDevelopment` and sets `System.AssignedTo` to the runner.
3. Returns exit 0 (claimed) on success, or exit 1 (already-claimed) if another runner modified it concurrently.

If two runners select the same Story and call `claim_item` simultaneously, **only one wins** — the conditional PATCH fails with HTTP 409 for the loser, and it skips to the next Story.

## Runner-id convention

Each runner needs a stable identifier so you can tell who claimed a Story. The
adapter defaults the runner identity to:

```
${RUNNER_ID:-${CLAUDE_SESSION_ID:-$(hostname)-$$}}
```

This resolves in priority order:
1. **`RUNNER_ID`** environment variable (explicit override)
2. **`CLAUDE_SESSION_ID`** (set by Claude when available)
3. **`hostname-PID`** (fallback: distinguishes concurrent processes)

Set `export RUNNER_ID=<unique>` per session to override:

- **Manual session**: `export RUNNER_ID=kjell-laptop` (distinguishes your local runs)
- **CI job ID**: `export RUNNER_ID=${{ github.run_id }}` (GitHub Actions) or `export RUNNER_ID=$BUILD_BUILDID` (Azure Pipelines)

The runner-id is written to `System.AssignedTo` when the claim succeeds, so the
board UI shows who is working each Story. It is also recorded in `System.History`
for all create/update/claim operations, making mutations attributable to the session.

**Subagent inheritance:** When the orchestrator launches specialist subagents
during a drain, those subagents **inherit** the session's `RUNNER_ID` — there is
no per-subagent identity. All work in a drain is attributed to the top-level runner.

**Logical vs. physical identity:** Today, all runners share one AzDO authentication
identity (PAT or AAD token). `RUNNER_ID` is a **logical** session identifier for
attribution and claim tracking. See Zero Trust Epic 376 for true per-identity auth
(unique credentials per runner).

## Assignment-aware selection

When selecting the next ready Story from the board, the orchestrator **honors ownership**:

- **Unassigned Stories** (`System.AssignedTo` is empty or null) may be picked up by any runner.
- **Stories assigned to the current runner** (or its queue) are eligible.
- **Stories assigned to a different owner** are **skipped** — they belong to another runner or a human.

This means:

- If you assign a Story to yourself in the board UI (state still `New`), your orchestrator will claim and work it, but another runner will skip it.
- If a human assigns a Story to their own name, no runner will touch it.

The claim primitive sets `System.AssignedTo` on success, so after claiming, a Story is effectively owned.

## Stale-claim reclamation

A claim becomes **stale** when its runner stops without finishing (crash, timeout, context-limit exit). The board port exposes `query_stale_claims <minutes>` to find Stories stuck in `InDevelopment` whose `System.ChangedDate` is older than the threshold.

**Default threshold: 60 minutes.** Any Story unchanged in `InDevelopment` for longer is considered abandoned.

To reclaim stale Stories, a periodic supervisor (or the start of a new drain) can run:

```sh
# Find all Stories stale beyond 60 min. Capture into a variable first --
# piping or process-substituting straight into the `while` loop discards
# query_stale_claims's exit code, so a board error (anything other than 0)
# silently reads as "no stale claims" (board-ops.md § Stale-claim detection
# and reclamation fixes the same bug for the drain's own reclamation path).
stale_claims="$(scripts/boards/port.sh query_stale_claims 60)" \
  || { echo "STOP: query_stale_claims failed, cannot verify stale claims" >&2; exit 2; }
while IFS= read -r id; do
  [[ "$id" =~ ^[0-9]+$ ]] || continue   # banner text is not an id
  # Return it to the ready pool
  scripts/boards/port.sh update_item "$id" --state New
done <<<"$stale_claims"
```

After reclamation, the Story is back in `New` state, unassigned, and eligible for any runner to claim.

Adjust the threshold via `STALE_CLAIM_THRESHOLD_MINUTES` if your typical Story takes longer than 60 minutes.

## Per-person credentials and board.env

Each person has their own:

1. **Credential** — an `az login` session (`AZURE_DEVOPS_AUTH_METHOD=azure-cli`, AB#522). A
   PAT (`AZURE_DEVOPS_EXT_PAT`) in their environment or `~/.claude/secrets.env` is only a
   legacy fallback where `az` is unavailable — never commit either.
2. **`board.env`** — the per-project board configuration (org, project, component). This file is **not secret** and is committed to the repo, so everyone shares the same board coordinates.

```sh
# On each machine, once (or whenever the cached session expires):
az login
```

All runners targeting the same board must have the same `board.env` (same `AZDO_ORG`, `AZDO_PROJECT`, `AZDO_COMPONENT`). Their credentials (each person's own `az login` identity, or legacy PAT) may differ, but they all read and write the same work items.

## Example: two people working in parallel

**Person A** (laptop, runner-id `alice-mbp`):

```sh
# Drain the board
"Work the backlog"
```

Orchestrator:
- Queries `New` + `agent-ready` Stories.
- Selects Story 410 (priority 1).
- Claims Story 410: `claim_item 410 alice-mbp` → success, Story 410 now `InDevelopment`, assigned to `alice-mbp`.
- Dispatches feature-builder to implement Story 410.

**Person B** (laptop, runner-id `bob-laptop`), running at the same time:

```sh
# Also drain the board
"Work the backlog"
```

Orchestrator:
- Queries `New` + `agent-ready` Stories.
- Selects Story 410 (same priority).
- Claims Story 410: `claim_item 410 bob-laptop` → **already-claimed** (exit 1), because Alice claimed it first.
- Skips Story 410, selects the next ready Story: Story 411.
- Claims Story 411: success, Story 411 now `InDevelopment`, assigned to `bob-laptop`.

Result: Alice works Story 410, Bob works Story 411, no race.

## Recurring drains and CI runners

To make the orchestrator regularly check the board, wrap it on a cadence:

- **`/loop`** (same machine, long-running session): `/loop 10m work the backlog`
- **`/schedule`** (scheduled remote routine / cron): run the orchestrator every 30 min with no session open.

Each tick is **stateless against the board**: it re-queries `New` + `agent-ready` Stories, so anything picked up in a prior tick (now `InDevelopment` / `Deployed` / `Released`) is naturally excluded — that state transition **is** what prevents re-processing.

You can run multiple recurring drains in parallel (e.g., one on your laptop, one in CI) — the atomic claim protocol keeps them coordinated.

## Related

- [Single-person parallel workflow](parallel-single.md) — the basics when you're the only runner
- [Board flow](board-flow.md) — how the board is the source of truth
- [Install and setup](install.md) — clone and configure the repo
