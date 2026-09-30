# Project: [PROJECT NAME]

## Stack
<!-- e.g. Node.js 20, PostgreSQL 15, React 18 -->

## Work Item Source
<!-- Choose one: -->
<!-- AzDO: org=your-org project=your-project team=your-team -->
<!-- exec-plan: docs/exec-plan.md -->

## Board / Iteration
<!-- AzDO team name and current iteration path if applicable -->
<!-- e.g. team=Payments iteration="Payments\Sprint 12" -->

## Auth (Azure DevOps)
<!-- Default: short-lived AAD tokens from `az login` — do NOT use a PAT. -->
<!-- The board scripts call `az account get-access-token`; just keep `az login` current. -->
<!-- A PAT is a CI-only legacy fallback (secret variable), never a local file. -->
<!-- If a tool asks for a PAT locally, the fix is `az login`, not creating a PAT. -->

## Repo Hosting & Git
<!-- Where the CODE lives — this changes which git/PR tooling to use: -->
<!-- GitHub:  use `gh` CLI for PRs; git auth via gh/ssh. -->
<!-- Azure DevOps (dev.azure.com/<org>/<project>/_git/<repo>): -->
<!--   - PRs: `az repos pr create` (NOT `gh pr create`). -->
<!--   - git push/clone auth: Git Credential Manager does AAD/OAuth — no PAT. -->
<!--   - This overrides the global "prefer gh CLI" default for this repo. -->

## Delivery Path
<!-- How a drain publishes and lands a change here. Fill BOTH lines. -->
<!-- Port:    forge.env present (FORGE_PLATFORM=...), or "none — this repo does -->
<!--          not publish from a drain". The port itself is projected to -->
<!--          ~/.claude/forge/port.sh; no copy belongs in this repo. -->
<!-- Landing: "PR + required checks" | "none". Those are the only two an -->
<!--          onboarding sets. Integration-queue adoption is a separate tracked -->
<!--          undertaking (AB#666), not an option here — and never copy -->
<!--          scripts/forge/queue.sh in from elsewhere: it runs the gate of the -->
<!--          repo it lands on, so a copy gates the wrong repository. -->
<!-- An unrecorded delivery path is not a default; /drain stops and asks. -->

## Test Command
<!-- e.g. npm test, dotnet test, pytest -->

## Lint Command
<!-- e.g. npm run lint, dotnet format --verify-no-changes -->

## Local Dev Setup
<!-- How to start the project locally -->

## Deploy
<!-- How to deploy, or which pipeline to trigger -->

## Gotchas & Patterns
<!-- Filled in by /capture-learning over time -->

## Agent Overrides
<!-- Any project-specific agent behavior, e.g.: -->
<!-- Use security-reviewer on ALL PRs, not just auth/payment changes -->
<!-- Skip test-writer for files under src/generated/ -->
