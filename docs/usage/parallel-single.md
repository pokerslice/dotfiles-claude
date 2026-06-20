# Single-Person Parallel Workflow

How to work multiple Stories in parallel when you're the only person draining the board.

## The board is your backlog

In this repo, the board is not just a tracking tool — it is the source of truth for what to work on next. Stories are refined to `New` + `agent-ready` state, and the orchestrator drains them in priority order across all plans.

## Two-step process: refine, then drain

**Refinement and execution are decoupled.** You do not author a Story and immediately execute it. Instead:

1. **Refinement** — the refinement agent authors Stories to the board in state `New`, tagged `agent-ready` when ready. It stops after authoring. Stories accumulate on the board as a standing backlog.

2. **Drain (separate step)** — run the orchestrator over the standing backlog. It drains `New` + `agent-ready` Stories in priority order until the ready set is empty, blocked, or the context window reaches 60%.

A single refinement session may author 10 Stories; a single orchestrator drain may pick up 5 of them (or 50, if they came from multiple refinement sessions). The board unifies work across plans.

## Priority-driven cross-plan selection

The orchestrator does **not** drain per-plan. It selects the highest-priority ready Story from the **full board** — across all Epics, all Features, all plans. Priority is determined by:

- `Microsoft.VSTS.Common.Priority` field (lower number = higher priority: `1` is highest)
- Secondary order: Bugs > Features > Chores > Docs
- Tertiary order: Story id or age

This means if you refine two unrelated plans, the orchestrator will interleave them based on priority, not plan boundaries.

## Claim-before-work even solo

Even when you're the only runner, the orchestrator **claims each Story atomically before working it**:

```sh
scripts/boards/port.sh claim_item <story-id> <runner-id>
```

The claim transitions the Story from `New` → `InDevelopment` and sets `System.AssignedTo` in a single conditional PATCH (revision-tested). This enforces clean state transitions and prepares your workflow to scale to multiple runners without changes (see [parallel-multi.md](parallel-multi.md)).

If you accidentally start two orchestrator sessions in parallel (or resume one while another is still running), the atomic claim prevents them from racing the same Story — the first claim wins, the second gets `already-claimed` and skips to the next item.

## State lifecycle: New → InDevelopment → Deployed → Released

Stories move through a four-state workflow:

| State | Meaning | Who sets it |
|-------|---------|-------------|
| `New` | Ready to build (carries `agent-ready` tag). The orchestrator picks up Stories in this state. | Refinement (or human) |
| `InDevelopment` | The agent is converting it to code and opening a PR. | Orchestrator (via claim) |
| `Deployed` | PR open and green; ready to merge and go to prod. | Agent on PR-ready |
| `Released` | In production. | Release workflow |

Never manually set a Story to `InDevelopment` unless you're working it yourself. That state means "claimed by an active runner."

## Parent roll-up at end-of-drain

When the orchestrator finishes a drain (ready set is empty, blocked, or context >60%), it **rolls up parent states** for every Story it updated:

- Recompute the parent Feature's state from all its child Stories.
- Recompute the parent Epic's state from all its child Features.

This keeps the board consistent without requiring you to manually update parent items. The mapping:

| Condition over a parent's children | Parent state |
|------------------------------------|--------------|
| All children Released (Story) / Closed (Feature) | Closed |
| All children Deployed+ but not all Released | Resolved |
| At least one child past New (not all Deployed) | Active |
| All children New | New |

For example, if an Epic has two Features, one with all Stories `Released` and one with a mix of `Deployed` and `Released` Stories, the first Feature becomes `Closed`, the second becomes `Resolved`, and the Epic becomes `Resolved`.

## Example workflow

1. **Refine the backlog**:
   ```sh
   # Claude session, invoke refinement agent
   "Refine the plan in docs/agent-backlog.md"
   ```
   Result: 5 Stories authored to the board, all in `New` + `agent-ready` state.

2. **Drain the board** (separate session):
   ```sh
   # Claude session, invoke orchestrator
   "Work the backlog"
   ```
   The orchestrator:
   - Queries the board for `New` + `agent-ready` Stories linked to `Approved` Requirements.
   - Selects the highest-priority Story (say, Story 400, priority `1`).
   - Claims Story 400 atomically (`New` → `InDevelopment`, assigns to `<runner-id>`).
   - Dispatches the feature-builder/test-writer agents to implement it.
   - On completion, moves Story 400 to `Deployed`.
   - Loops to the next Story (say, Story 403, priority `2`).
   - Drains until the ready set is empty or context >60%.
   - Rolls up parent Feature/Epic states.

3. **Resume if needed**:
   If the orchestrator stopped due to context limit, it wrote state to `PROGRESS.md`. Start a new session:
   ```sh
   "Resume the backlog drain"
   ```

## Related

- [Parallel workflow with multiple people](parallel-multi.md) — atomic claim and assignment-aware selection for teams
- [Board flow](board-flow.md) — how the board is the source of truth
- [Install and setup](install.md) — clone and configure the repo
