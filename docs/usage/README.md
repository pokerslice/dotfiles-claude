# Usage Guide: Team Adoption and Workflows

This guide shows how to adopt and use dotfiles-claude as a team, from install through daily backlog work.

## Quickstart path

1. **[Install](install.md)** — clone the repo, run `scripts/install.sh`, fill secrets (PAT), create a per-project `board.env`.
2. **[Board flow](board-flow.md)** — understand the plan → refinement → orchestrator → release loop, and how the board is the source of truth.
3. **[Single-person parallel workflow](parallel-single.md)** — work multiple Stories in parallel when you're the only person draining the board.
4. **[Multi-person parallel workflow](parallel-multi.md)** — atomic claim and assignment-aware selection for teams, stale-claim reclamation.
5. **[Project integration](project-integration.md)** — layer verification onto existing ACA requirement-test pipelines (Java/JUnit, .NET/xUnit, React/Jest).
6. **[Feedback](feedback.md)** — gather feedback efficiently via board work items (dogfood the pipeline).

## Topics

### [Install and Setup](install.md)

How to install dotfiles-claude and make it your global agent/skill set. Covers:

- Clone the repo as `~/.claude` per person.
- Run `bash scripts/install.sh` (makes `~/.claude` a real directory and symlinks the authored config under `home/` into it; migrates a legacy whole-repo symlink on first run).
- Fill secrets (PAT) in `secrets.env`.
- Create a per-project `board.env` from the template.
- Update via `git pull`.
- Restore prior local skills/agents from backup.

### [Board Flow: How the Board is the Source of Truth](board-flow.md)

The board is not just a tracking tool — it is the backlog. Work items flow through the plan → refinement → orchestrator → release loop. Covers:

- The work-item model: Requirement → Epic → Feature → Story → RD.
- Right-sizing: hierarchy depth matches scope.
- The loop: plan → refinement → orchestrator → release.
- How human or agent board edits are picked up (detector, bidirectional refinement, orchestrator drain, release write-back).

### [Single-Person Parallel Workflow](parallel-single.md)

How to work multiple Stories in parallel when you're the only person draining the board. Covers:

- The board is your backlog.
- Two-step process: refine, then drain.
- Priority-driven cross-plan selection.
- Claim-before-work even solo.
- State lifecycle: New → InDevelopment → Deployed → Released.
- Parent roll-up at end-of-drain.

### [Multi-Person / Multi-Runner Parallel Workflow](parallel-multi.md)

How to work the same board when multiple people or runners are draining it in parallel. Covers:

- The board is shared, claims are atomic.
- Runner-id convention.
- Assignment-aware selection (skip Stories assigned to others).
- Stale-claim reclamation (default 60 min).
- Per-person credentials and shared `board.env`.
- Recurring drains and CI runners.

### [Project Integration: Layer Verification onto Existing Pipelines](project-integration.md)

How to integrate Java, .NET, or React projects with the board verification loop, without changing your existing build/deploy pipeline. Covers:

- Add a `board.env` to the project root.
- Write requirement tests carrying `# @verifies REQ-<id>` annotations.
- Add a `record-verification` step to your release pipeline.
- Stack-specific notes: Java (JUnit), .NET (xUnit), React (Jest).
- Board-agnostic port (`BOARD_PLATFORM` selects adapter).

### [Feedback via Board Work Items](feedback.md)

The efficient feedback loop is the board. File bugs and feature requests as work items, and they flow through the same refinement → orchestrator → release pipeline. Covers:

- Why file feedback on the board?
- What to file as a work item (Requirement vs Story).
- How to file via the CLI (`az boards work-item create`).
- How to file via the board UI.
- What happens next (detector → refinement → orchestrator → release).

### [Team Boards: One Board per Team via Area Path](team-boards.md)

How to give each team its own board in a shared project by mapping team → Area Path, without
forking the process or the agent backlog. Covers the Area-Path-as-team rule, adding a team,
authoring items into a team's area, cross-team rollups, and how team scoping combines with
component filtering.

### [Component Filtering: The Cross-Cutting "What" Axis](component-filtering.md)

How to filter boards and backlogs by component (a CMDB CI), treated as a cross-cutting dimension
via `Custom.targetComponentID` rather than Area Path. Covers saved queries, board filters/columns,
the optional `comp:<id>` tag, and combining the team (who) and component (what) axes.

### [Observability and Audit Logging](observability.md)

How to enable and interpret agent activity observability for security, debugging, and traceability. Covers enabling Claude Code OpenTelemetry, what gets captured (tool calls, timing, attribution via RUNNER_ID and System.History), and what's deferred to platform/external SIEM.

### [Governance: Centrally-Enforced Managed Settings](governance.md)

How to deploy non-overridable security policy for Claude Code in enterprise or team environments. Covers:

- What managed settings are and how they override user/project settings.
- OS-level deployment paths (macOS, Linux/WSL, Windows).
- The enforced policy: mandatory credential-file denies, bypass mode disabled, MCP servers restricted, marketplace sources restricted.
- How to deploy the template via MDM (Jamf, Intune, Group Policy, Ansible).
- Stricter options (allowManagedPermissionRulesOnly, strictPluginOnlyCustomization) and why they're not enabled by default.
- Acceptable and prohibited agent actions.
- Shadow AI policy (use the sanctioned config; no unmanaged side installs).

### [Incident Response: Agent Compromise or Security Event](incident-response.md)

Actionable runbook for responding to a suspected agent compromise or security incident. Covers:

- Detection signals (unauthorized board updates, credential-file access attempts, anomalous tool invocations).
- Immediate containment (revoke/rotate PAT, sign out az/kill tokens, disable the runner, stop scheduled workflows, reclaim active claims).
- Scope assessment (review board History attribution, git/PR history, telemetry traces).
- Recovery (revert commits, roll back board state, restore from backup, re-run verification tests).
- Postmortem template and prevention checklist.

### [Sandboxing: Blast-Radius Containment](sandboxing.md)

How to restrict Claude Code's filesystem and network access to contain the blast radius if an agent is compromised or makes a mistake. Covers:

- What sandboxing does (filesystem + network isolation).
- Filesystem and network allowlists.
- How the workflow's hosts (Azure DevOps, GitHub, GitHub CDN) are covered.
- The autonomy caveat (incomplete allowlists break runs).
- Managed enforcement options (allowManagedDomainsOnly, allowManagedReadPathsOnly).

### [Config and Memory Integrity](integrity.md)

How dotfiles-claude ensures the integrity and trustworthiness of agent configuration and persistent memory. Covers config integrity (version control + PR/CI + managed settings), memory integrity (background-context-not-instructions + untrusted + rollback), and what's guidance-grade vs enforced.

### [Enforced Approval for High-Risk Actions](../agent-conventions.md#standards-every-agent-honors)

How enforced approval gates for high-risk operations (merge to main, permanent deletes, force-push) preserve autonomy for routine work. See agent-conventions.md and orchestrator.md.

### [Supply-Chain Security and Integrity](supply-chain.md)

How dotfiles-claude secures its supply chain through dependency pinning, automated health scanning, AI-BOM lineage, and MCP verification. Covers dependency pinning policy, OpenSSF Scorecard integration, AI Bill of Materials concept, and third-party MCP server verification.

## Additional resources

- [Work-item schema](../work-item-schema.md) — authoritative WIT/field/state definitions.
- [Agent conventions](../agent-conventions.md) — shared contract for specialist agents.
- [Board port interface](../board-port.md) — platform-neutral board operations.
- [Top-level README](../../README.md) — repo structure, setup, quality gate, releases.

## Team adoption checklist

- [ ] Each person clones the repo and runs `bash scripts/install.sh`.
- [ ] Each person runs `az login` (MCP auth is `AZURE_DEVOPS_AUTH_METHOD=azure-cli`; a PAT in `~/.claude/secrets.env` is only a legacy fallback where `az` is unavailable).
- [ ] The team creates a shared `board.env` at the project root and commits it.
- [ ] The team defines the work-item model (Requirement → Epic → Feature → Story → RD) for their projects.
- [ ] The team configures the release pipeline to run `scripts/record-verification.sh` on every release.
- [ ] The team starts filing feedback as board work items (dogfood the pipeline).
- [ ] The team schedules the orchestrator to regularly check the board (`/loop` or cron).

When all checklist items are done, the team is draining the board autonomously.
