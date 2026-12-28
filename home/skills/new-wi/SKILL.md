---
name: new-wi
description: >
  Start a fresh work item on a clean, up-to-date `main`. Run this when the
  previous WI has merged and you're beginning the next one — typically right
  after a `/clear`. It fetches, switches to `main`, and fast-forwards to
  `origin/main`, but ONLY when the working tree is clean. If the repo is dirty
  or mid-merge/rebase (it should not be after a normal merge), it STOPS and
  offers safe alternatives instead of clobbering work. Note: a skill cannot run
  the built-in `/clear` itself — pair them as `/clear` then `/new-wi` (order is
  interchangeable; git state survives a context clear).
---

# new-wi — land on latest main to begin a work item

Get the working tree onto a clean, current `main` so the next work item starts
from the source of truth. The previous WI merged through the normal PR/merge
flow, so `main` is authoritative and your tree should already be clean — this
skill's job is to *confirm* that and fast-forward, and to *refuse to guess* if
anything is unexpectedly dirty.

## The one guard that matters

**Clean tree → fast-forward. Dirty tree → stop and ask.** This skill never
stashes, resets, checks out over, or discards changes on its own. "There should
never be an unclean repo when starting a WI" is the expectation, so a dirty tree
is treated as an anomaly worth a human decision — not something to silently
paper over.

## Procedure

### 1. Inspect first — mutate nothing yet
Run, and read the results before acting:
- `git fetch origin --prune`
- `git branch --show-current`
- `git status --porcelain`  (empty output = clean)
- Check for an interrupted operation: existence of `.git/MERGE_HEAD`,
  `.git/rebase-merge`, or `.git/rebase-apply`.

### 2. Clean path (expected)
If `git status --porcelain` is empty AND no merge/rebase is in progress:
- `git checkout main`
- `git merge --ff-only origin/main`
  — fast-forward only; this NEVER creates a merge commit. If local `main` has
  diverged from `origin/main`, ff-only fails loudly (that is itself an anomaly —
  surface it, do not force).
- Report `git log -1 --oneline` and confirm: on latest `origin/main`, tree clean.
- **Check the runtime, not only the repo.** The agents, hooks, board scripts and
  skills that actually execute are the **release in effect** from the release
  store (`~/.claude-harness`), not any working tree: fast-forwarding `main`
  changes nothing that is in effect, and a newly landed skill reaches sessions
  only in a release the Operator rolls out.
  - In every repository: `bash ~/.claude-harness/current/scripts/install.sh --check`
    — the machine against the release in effect. It is the store's own sealed
    copy, which a sandboxed agent session cannot write. Never run a repository's
    `scripts/install.sh` in its place: an agent, or the repository, can write
    that one. It works inside the store, so run it **outside the sandbox**. It is
    the only `install.sh` mode an agent runs outside the sandbox; every mode that
    writes is the Operator's, in a terminal. (Where the Operator keeps the store
    elsewhere, with `CLAUDE_HARNESS_STORE`, it is that store's
    `current/scripts/install.sh`; never take the path from the repository.)
  - `bash scripts/install.sh --check-workspace`, from the clone and inside the sandbox,
    only when the repository being worked in is the harness repository itself —
    this clone: its `core.hooksPath` and no runtime entries in its tree.

  A non-zero `--check` is a **stop**, not a note, and so is a non-zero
  `--check-workspace`. If the store's copy is missing (nothing has been rolled out
  yet), or running it outside the sandbox is refused, that is a stop too, but not
  drift: ask the Operator to run the check in a terminal, and do not run another
  copy. The agent never runs a mode that writes: on any drift the
  Operator runs the `scripts/install.sh` of the release in effect in a terminal,
  `bash ~/.claude-harness/current/scripts/install.sh` (repair it) or the same with
  `--release <tag>` (roll another out), then re-check. A clone's
  `bash scripts/install.sh` is for two things only: the first rollout on a machine,
  after pinning where releases come from once with `--set-origin <url>`, and wiring
  this clone's `core.hooksPath`, which `--check-workspace` judges. Nothing that is
  in effect changes until a release is rolled out. Runtime entries that
  `--check-workspace` names are moved out of the tree or deleted by hand; no
  install removes them. Neither command says whether a newer release exists: an
  old release that is intact passes.
- Done — ready to pull the next WI.

### 3. Dirty / interrupted path (anomaly — STOP)
**A dirty tree blocks the fast-forward, not the harness.** The runtime is the
release in effect, whatever this tree holds, so waiting changes nothing sessions
run; what stays old is this clone, and with it any work started from it. Say
that when presenting the alternatives below.

If the tree is dirty OR a merge/rebase is in progress: **do not checkout, reset,
stash, or pull.** Instead:
- Show the user precisely what's there: `git status`, and if on a feature branch
  with unpushed commits, `git log --oneline origin/main..HEAD`.
- Present these alternatives and WAIT for an explicit choice:
  1. **Stash and land** — `git stash push -u -m "new-wi: <branch>"`, then take the
     clean path. Recoverable later with `git stash pop`.
  2. **Commit to the current branch** — if the changes are real WIP worth keeping
     on that branch.
  3. **Park on a throwaway branch** — `git switch -c wip/<slug>` then commit.
  4. **Discard** — `git reset --hard` / `git checkout -- .`. Destructive; require
     an explicit "yes, discard" before running.
  5. **Abort the in-progress op** — `git merge --abort` / `git rebase --abort`.
  6. **Cancel** — leave everything exactly as it is; do nothing.
- Only once the user has chosen and the tree is clean, run the clean path (step 2).

### 4. Report final state
Branch = `main`, HEAD = `<sha>`, working tree clean, `install.sh --check` clean
(naming the release in effect; in the harness repository `--check-workspace` too) —
"ready for the next work item." Report all four; three of them is not the state.

> Observed 2026-09-24 (v2 saga retro, AB#620): an uncommitted `PROGRESS.md`
> stopped this skill's fast-forward and nothing reconciled afterwards. The tree
> sat **24 commits behind `origin/main`**, so the retired 15-agent roster still
> dispatched, five landed skills had no link, `guard-default-branch.sh` ran
> without AB#541's fix, and two *already-landed* board-adapter fixes (AB#614,
> AB#525) presented to the operator as open defects. (The runtime was then linked
> into the clone; since AB#1037 it is a release from the store.)

## Scope notes
- **Not automatic clearing.** This skill can't invoke `/clear`. Recommended ritual
  after a WI merges: **`/clear`** (reset context) then **`/new-wi`** (land on main).
- **Landing only.** It deliberately does NOT pick or start the next work item. Once
  you're on a clean main, ask to "work the backlog" / "pick up the next WI" — that
  is `/drain`, which runs this procedure as its own preflight step.
