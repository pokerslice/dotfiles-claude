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

## Orchestration Protocol
When asked to "work the backlog", "start the sprint", or similar:
1. Read work items from the active source (see above)
2. Classify each item by type (feature, bug, chore, docs, infra)
3. Identify required skills for each item
4. Invoke the appropriate subagent(s) from ~/.claude/agents/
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
