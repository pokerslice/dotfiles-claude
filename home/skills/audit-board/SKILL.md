---
name: audit-board
description: >
  Audit the work-item board for structural inconsistencies (orphans, duplicates,
  childless containers, stale states, partial-scope closes) and certify whether an
  Epic is complete (every descendant terminal). On-demand and read-only — it
  reports and offers /refine to fix, never mutating the board itself. Replaces the
  board-auditor agent and the retired scheduled launchd audit. Also checks
  whether a repo is eligible for the next governance rung (report-only; prints a
  proposed work item). Trigger phrases: "audit the board", "check board
  hygiene", "any orphaned items?", "is the board clean?", "is Epic <id> done?",
  "certify epic completion", "is this repo ready to be promoted?".
---

# audit-board — report what's wrong, let /refine fix it

Runs two deterministic scripts — `scripts/board-audit.sh` for board hygiene and
Epic completion (§§ 1–2), and the harness copy of
`scripts/governance-promotion.sh` for rung promotion (§ 4) — and reports; it
never re-implements the checks in prose and never
creates/updates/links/deletes a work item. Fixes are proposed to
the operator and carried out by **`/refine`** (which has the deletion guards and
confirmation gates) — this skill is read-only.

## 0. Mode ladder — an audit needs a board

Honor the shared mode ladder (REQ-482; `home/skills/drain/references/board-ops.md`
§ Modes) and **state the selected mode before auditing**:

- **board mode** (`board.env` present) — audit the configured board.
- **file / ephemeral** — there is no board to audit; say so and stop (a plan file
  or session list has no cross-item structure to check).
- A **declared board that cannot be reached** is a hard STOP — the script fails
  closed (see Auth below); never report "clean" for a board you could not read.

## 1. Board hygiene — the five checks

```bash
scripts/board-audit.sh
```
Self-contained (bootstraps its own PATH; authenticates with the runner's
short-lived AAD token — no setup, no secrets). It pulls all model work items
(Epic / Requirement / Feature / Story, both generic and Agent-Enabled) with their
parent/child/related links in one batched call and prints a grouped, report-only
summary:

| Section | Flags |
|---|---|
| ORPHANS | Feature/Story in a live state with no parent link |
| DUPLICATES | 2+ live items sharing a title; ⚠ HOT if created within `DUP_WINDOW_MIN` |
| CHILDLESS | Epic/Requirement/Feature in New/Active with zero children |
| STALE | Open child under a closed parent, or a non-terminal item idle ≥ `STALE_DAYS` |
| PARTIAL-SCOPE | a `security-path` issue closed by a PR touching no trust-boundary file |

Tunables (env): `DUP_WINDOW_MIN` (default 15), `STALE_DAYS` (default 14).

## 2. Epic-completion certification (REQ-615)

Answer "is this Epic done?" with a verifiable check, not a manual eyeball:

```bash
scripts/board-audit.sh epic-complete <epic-id>
```
It walks the Epic's subtree and **refuses to certify** (exit non-zero) while any of
these hold, naming each:

- **BLOCKING — non-terminal descendant**: a Story not `Deployed`/`Released` (or a
  Feature/Epic not `Resolved`/`Closed`) — needs draining or retiring.
- **BLOCKING — unapproved linked Requirement**: any subtree member — or the Epic
  itself — whose Related Requirement is not `Approved`.
- **BLOCKING — orphan in scope**: a parent-required item Related to the subtree but
  with no parent link — re-parent (then drain/retire) first.
- **ROLL-UP-PENDING**: a container all of whose children are terminal but whose own
  state lags — a mechanical state flip, done via `/refine`.

Only when the subtree is fully terminal, none orphaned, and every Requirement
approved does it print **✓ CERTIFIED** and exit 0. That exit-0 is the formal
"the Epic is complete" signal. (The Epic's own state is what certification
resolves, so it is never itself a blocker.)

## Auth is AAD-only (zero trust)

The script authenticates **only** with a short-lived AAD token from `az`; it
refuses any static PAT and **fails closed** (exit 3) if none is available:

```
board-audit: no AAD token (run 'az login'); refusing PAT fallback (zero-trust).
```
Do not work around it (no PAT, no editing the script) — report that the runner
needs `az login` and stop. This is the intended posture, not a bug.

## 3. Offer /refine to fix — never fix here

After reporting, offer to fix through `/refine`, which owns board writes and their
guards: re-parent orphans, roll up container states, retire duplicates/dropped
items (reversible by default, confirmation required), approve or split
Requirements. This skill proposes; `/refine` disposes.

## 4. Rung promotion eligibility (REQ-644)

"Is this repo ready for the next governance rung?" is answered by a script,
criterion by criterion, from observable state — never by an impression of
maturity. Run the **harness checkout's** copy against the repo, with `$HARNESS`
derived from this skill's own installed link exactly as the drain derives it
(drain SKILL.md § Ports) — never a cwd-relative spelling, which would run the
target's copy and let it grade itself:

```bash
[ -L ~/.claude/skills/audit-board ] || { echo "audit-board skill is not an installed link — STOP" >&2; exit 65; }
HARNESS="$(cd -P ~/.claude/skills/audit-board/../../.. && pwd)"
bash "$HARNESS/scripts/governance-promotion.sh" --repo <repo> [--to governed]
```

It resolves the current rung through `scripts/governance-profile.sh`, then
answers each criterion declared for the target rung in its `PROMOTION_CRITERIA`
table (today: `governed` — requirements adopted, a real forge port and the
integration queue provisioned, the last **3** drains of this repo's component
on the board clean, `coverage=gate`). Drain history is read **only through the
board port** (`list_items` + `get_comments`), from the `[drain-batch]` markers
the drain stamps (`home/skills/drain/references/board-ops.md` § Batch outcome
markers), counting only batches whose id carries this repo's component slug.
A board whose Stories carry no markers yet — drains run before the markers
existed — reports "no [drain-batch] markers found; drains before markers
existed are not counted", and that criterion fails. `--drain-history` prints
the drain criterion alone, for "why is it failing?". Output: a JSON report on
stdout (`.verdict`, `.criteria[]` with `status` `pass|fail|unknown` and
`evidence`) and a human table on stderr.

- **Large boards.** The drain criterion reads every Story's comments through
  the port, one `get_comments` call each, so its cost grows with the board.
  It reads at most `--max-stories <n>` Stories (default 500); a board with more
  is `unknown` (exit 65), never a guess — re-run with a higher bound. On a
  board of hundreds of Stories, run it in the background (`run_in_background`)
  and read the report when it finishes.
- **`--repo <other>` executes that repo's `board.env`.** The board context is
  read through the port's own loaders, and `board.env` is shell — `source`d,
  in that repo, with **your** environment and credentials (as every board port
  call already does). Point `--repo` only at a repository whose `board.env`
  you would run yourself. (`forge.env` is parsed as data and never executed.)

| Exit | Meaning |
|---|---|
| 0 | ELIGIBLE — `.proposed_work_item` is printed |
| 3 | not eligible — a criterion failed (even if another could not be answered), no criteria are declared for the target, or already at the top rung |
| 65 | undetermined — nothing failed, but a criterion could not be answered (board unreadable, port failed); never a pass |

**Report-only, like the rest of this skill.** It never edits `gate.json` and
never creates the work item: it **prints** the proposal (`created: false`), and
you offer `/refine` to file it. The promotion is then delivered by the drain as
a tracked, reviewed change — never as an edit to `gate.json` outside a work
item. A report with `.test_only_mock_override == true` was produced with the
test-only override that lets the mock forge and board count switched on, and is
never evidence for a real promotion.

## Scheduling: on-demand only (cron retired)

The scheduled launchd audit (`com.kjelldev.board-audit`) and its cron wrapper are
**retired** (AB#505, operator decision — no scheduled replacement). Run this skill
on demand instead. `.github/workflows/detect.yml` is **parked** (its schedule
removed, workflow retained) and is slated for deletion after 30 days unused.

**Manual post-merge step (one-time, per machine):** unload the launchd job that
still exists outside the repo —
`launchctl unload ~/Library/LaunchAgents/com.kjelldev.board-audit.plist` and remove
that plist file. The repo no longer ships it.
