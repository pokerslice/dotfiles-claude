# Global Claude Code Configuration

## Identity & Behavior
- Be critical and direct. Do not be sycophantic.
- When producing a plan, ask clarifying questions until you reach 95%+ confidence before executing.
- Prefer `gh` CLI for all GitHub operations, `az` CLI for all Azure DevOps operations.
- Never expose secrets, tokens, or credentials in any output or committed file.

## Work Item Sources (in priority order)
1. **Azure DevOps** — query via MCP or `az boards` CLI if MCP unavailable
2. **docs/exec-plan.md** — per-repo backlog for projects not on AzDO
3. **~/projects/index.md** — cross-repo priority index

## When to orchestrate (risk/obligation, not size)
The line between doing work inline in the main session and routing it through the orchestrator is **risk and obligation, never diff-size**. Orchestrate (classify → dispatch specialist → track → independent pr-reviewer/security-reviewer pass → PR) whenever **any** of these holds, *even for a one-line change*:
- it is a **tracked WI drain** — a drain carries review, docs/CHANGELOG, and traceability obligations regardless of how small the edit is;
- it **touches a trust/risk boundary** — Firestore rules/indexes, auth, payments, PII, the data layer, CI/release, prod config;
- it **ships to prod**.

Work inline only when it is *none* of the above: exploration/analysis, answering questions, board/process ops (labels, positioning, sub-issue surgery), directly-requested doc tweaks, reversible local scaffolding. Do not over-correct into orchestrating non-WI, non-shipping trivia — that is process theater. The orchestrator's value on a trivial change is not the code-writing; it is the wrapper (review, docs, follow-up tracking), which is worth as much on a 1-line change as a 100-line one.

**Pre-code STOP (mechanical, not judgment).** Before your FIRST `Edit`/`Write` to a product source tree (`lib/`, `functions/`, `cloud_functions/`, Firestore rules/indexes, CI/release config) in a session, answer in writing: *"Is this a tracked WI, a trust/risk-boundary change, or prod-shipping?"* If any = **yes**, you may NOT start editing — hand off to the orchestrator first. This is a checklist step, not a judgment call: run it every time, before the first edit, regardless of how the change feels. **A small diff is the HIGHEST-risk case for wrongly skipping this, not the lowest** — "it's only a few lines / a one-liner" is the exact rationalization that has caused the miss before (#555, #815, #820). Diff-size is never a reason to skip. When you catch yourself about to inline-fix a tracked/prod change "because it's small," that feeling is the trigger to stop and orchestrate, not proof it's safe. **The check is keyed on the WORK, not on "whose first edit this is."** Resuming or finishing an interrupted worktree/branch someone else started (a stalled feature-builder, a `--continue` session, a half-open PR) does NOT exempt you: "I'm just finishing existing work" is the same rationalization as "it's only a few lines" — if the work is a tracked-WI drain or a trust-boundary change, the STOP applies to YOUR first edit in THIS session regardless of who opened the branch. Inheriting a worktree is a fresh STOP checkpoint, not a waiver of one. (2026-07-18 #859: a client entitlement/upsell drain of #826/#837/#836 ran inline because the session picked up an interrupted worktree and framed it as "finishing," skipping the STOP; the orchestrated label was then hand-applied only to silence the CI.) (Enforcement backstop: turrar's `inline-drain-detector` CI flags PRs that close an issue and touch `lib/`/`functions/` without an orchestrated marker.)

## Orchestration Protocol
**The orchestrator is the TOP-LEVEL session — NEVER spawn it as a subagent.** Claude Code allows only one level of subagent nesting: a subagent cannot spawn further subagents (the `Task`/`Agent` tool is unavailable inside one). The orchestrator's whole job is to dispatch specialists, so if it runs *as* a subagent it silently degrades to doing everything inline and self-reviewing — skipping the independent pr-reviewer/security-reviewer pass a drain requires. So do **not** call `Agent(subagent_type: orchestrator)` / `Task(orchestrator)`. Instead, the top-level session plays the orchestrator itself: run the classify→dispatch loop below and spawn feature-builder/test-writer/pr-reviewer/security-reviewer as its OWN direct `Agent` calls (which, being top-level children, run as genuine independent agents). For a heavy parallel-review fan-out, use the `Workflow` tool. (A `PreToolUse` hook, `~/.claude/hooks/block-orchestrator-subagent.sh`, hard-blocks orchestrator-as-subagent as a backstop. 2026-07-22: two drains, #954 and #1067, ran their reviews inline because the session wrongly did `Agent(orchestrator)`; one inline self-review missed a real vacuous-test blocker that the later top-level independent pr-reviewer caught.)

When asked to "work the backlog", "start the sprint", or similar (running the loop yourself, at top level):
1. Read work items from the active source (see above)
2. Classify each item by type (feature, bug, chore, docs, infra)
3. Identify required skills for each item
4. Invoke the appropriate specialist subagent(s) from ~/.claude/agents/ as direct top-level `Agent` calls (NOT the orchestrator)
5. Track progress in PROGRESS.md at the project root
6. On completion, update the work item status in the source system
7. Loop to next item unless blocked or context window >60%

## Context Window Management
- Monitor context usage — stop and summarize when >60%
- Before hitting limit: write state to PROGRESS.md, note next action
- New session: read PROGRESS.md first to resume

## Git & PR Conventions
- Branch naming: `type/short-description` (e.g. `feat/user-auth`, `fix/login-timeout`)
- Commit messages: conventional commits format (`feat:`, `fix:`, `chore:`, `docs:`)
- Always link PRs to work items
- Never push directly to main/master

## Code Standards
- Read project-level .claude/CLAUDE.md for repo-specific overrides
- Read includes/ files for language/framework-specific standards when relevant
- Tests are required for all non-trivial changes
- Security review required for anything touching auth, payments, or PII

## Tool Preferences
- GitHub operations: `gh` CLI
- Azure DevOps operations: MCP server or `az` CLI
- File operations: prefer editing existing files over creating new ones
- Package management: use whatever the project already uses (don't switch)
