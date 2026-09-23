# Board-hygiene audit

A read-only audit that flags structural inconsistencies on the Azure DevOps
board: orphaned items, duplicate work items, childless containers, and stale
states. It reports — it never modifies the board.

## How to run it

One self-contained command (bootstraps its own PATH, AAD-only auth, no setup):

```bash
scripts/board-audit.sh
```

It reads the board from [`board.env`](../board.env), pulls all model work items
(Epic / Requirement / Feature / Story) plus their parent/child links in one
batched call, and prints a grouped, report-only summary.

Invoke it on demand via the **`/audit-board`** skill
([`home/skills/audit-board/SKILL.md`](../home/skills/audit-board/SKILL.md)) —
trigger phrases like "audit the board" / "is the board clean?" / "is Epic <id>
done?". The skill reports and offers `/refine` to fix; it never mutates the board.

## The checks

| Section    | Flags |
|------------|-------|
| ORPHANS    | Feature/Story in a live state with no parent link |
| DUPLICATES | 2+ live items sharing a title; ⚠ HOT if created within `DUP_WINDOW_MIN` (15m) |
| CHILDLESS  | Epic/Requirement/Feature in New/Active with zero children |
| STALE      | Open child under a closed parent, or a non-terminal item idle ≥ `STALE_DAYS` (14d) |

State categories come from the board: `Released` / `Closed` / `Removed` are
terminal; `Resolved` / `Deployed` are **not**. Tunables: `DUP_WINDOW_MIN`,
`STALE_DAYS` (env vars).

## Epic-completion certification (REQ-615)

```bash
scripts/board-audit.sh epic-complete <epic-id>
```

Walks the Epic's whole subtree and **refuses to certify** (exit non-zero), naming
each blocker, while any descendant is non-terminal (a Story not `Deployed`/
`Released`, a Feature/Epic not `Resolved`/`Closed`), any descendant links an
unapproved Requirement, any in-scope item is orphaned (Related to the subtree but
unparented), or any container's state lags its terminal children (roll-up-pending).
It prints **✓ CERTIFIED** and exits `0` only when the whole subtree is terminal —
that exit-0 is the formal "the Epic is complete" signal. Here completion-terminal
is type-aware: Story = `Deployed`/`Released`, Feature/Epic = `Resolved`/`Closed`,
Requirement = `Approved`.

## Authentication — AAD-only (zero trust)

The audit authenticates **only** with a short-lived AAD token from `az`. It
unsets any `AZURE_DEVOPS_EXT_PAT`, never falls back to a static PAT, and **fails
closed** (exit code `3`) when no token is available:

```
board-audit: no AAD token (run 'az login'); refusing PAT fallback (zero-trust).
```

This matches the board's move off static PATs (REQ-377 / zero-trust). Keep the
runner's `az` session logged in (refresh tokens last ~90 days).

## Scheduling — retired, on-demand only (AB#505)

The scheduled launchd audit (`com.kjelldev.board-audit`) and its cron wrapper
(`scripts/board-audit-cron.sh`) are **retired** — an operator decision, with **no
scheduled replacement**. Run `scripts/board-audit.sh` (or the `/audit-board` skill)
on demand instead. `.github/workflows/detect.yml` is **parked** (its daily schedule
removed, workflow retained) and slated for deletion after 30 days unused.

**Manual one-time cleanup, per machine:** the launchd job still exists outside the
repo. Unload and remove it:

```bash
launchctl unload ~/Library/LaunchAgents/com.kjelldev.board-audit.plist
rm ~/Library/LaunchAgents/com.kjelldev.board-audit.plist
```

## Tests

[`tests/requirements/board-audit.bats`](../tests/requirements/board-audit.bats)
pins the read-only + AAD-only contract and verifies each check fires on
synthetic data (no network).
