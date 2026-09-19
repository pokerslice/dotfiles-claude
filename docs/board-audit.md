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

Agents call the same command via the **`board-auditor`** subagent
([`agents/quality/board-auditor.md`](../home/agents/quality/board-auditor.md)) —
trigger phrases like "audit the board" / "is the board clean?".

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

## Authentication — AAD-only (zero trust)

The audit authenticates **only** with a short-lived AAD token from `az`. It
unsets any `AZURE_DEVOPS_EXT_PAT`, never falls back to a static PAT, and **fails
closed** (exit code `3`) when no token is available:

```
board-audit: no AAD token (run 'az login'); refusing PAT fallback (zero-trust).
```

This matches the board's move off static PATs (REQ-377 / zero-trust). Keep the
runner's `az` session logged in (refresh tokens last ~90 days).

## Daily schedule (launchd)

[`scripts/board-audit-cron.sh`](../scripts/board-audit-cron.sh) is the launchd
entrypoint: it runs the audit, tees a timestamped report to
`~/Library/Logs/board-audit/audit-*.log` (30-day retention), and prunes old logs.

Install the agent from the template:

```bash
cp templates/com.kjelldev.board-audit.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.kjelldev.board-audit.plist
launchctl kickstart  gui/$(id -u)/com.kjelldev.board-audit   # run once now
```

It fires at **07:00 local** daily. Check status with
`launchctl print gui/$(id -u)/com.kjelldev.board-audit`.

## Tests

[`tests/requirements/board-audit.bats`](../tests/requirements/board-audit.bats)
pins the read-only + AAD-only contract and verifies each check fires on
synthetic data (no network).
