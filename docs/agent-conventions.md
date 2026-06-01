# Agent Consumption Contract

How every specialist agent in `agents/**` consumes a work item and reports back.
This is the shared contract referenced by each agent file and enforced by the
orchestrator. Work items follow [work-item-schema.md](work-item-schema.md).

## What an agent receives (handoff)

The orchestrator dispatches each item with the **handoff block** defined in
`agents/orchestration/orchestrator.md`. It carries: the work-item id and title,
the six Description sections (Context, Target files, Acceptance, Verify,
Definition of Done, Routing), the explicit acceptance statements, the target
files/globs, and the exact verify command.

## What an agent returns (completion report)

On finishing, an agent returns the **completion report block** (also defined in
the orchestrator): the work-item id, a status (`done` / `blocked` / `needs-review`),
the changed files, the verify command and its result, test evidence, and notes.

## Standards every agent honors

- **Verify before done.** Run the item's `Verify` command; report real output —
  never claim green without running it.
- **Tests required** for non-trivial changes; requirement work uses a tagged
  BATS test named `@test "REQ-<id>: ..."`.
- **Scope discipline.** Touch only the item's Target files; surface anything else.
- **Routing wins.** The item's `Routing` section overrides the classifier.
- **Secrets.** Never read, echo, or commit secrets; stop and report if an item
  needs credentials that aren't available.

## Per-agent specialization

| Agent | Consumes | Produces |
|-------|----------|----------|
| feature-builder | feature items + acceptance | implementation + changed files |
| test-writer | implemented change | tagged tests, coverage |
| debugger | failing test / error | fix + passing test |
| refactor-advisor | chore/refactor items | refactor plan / edits, no behavior change |
| docs-writer | docs items | documentation matching repo style |
| devops-engineer | infra/ci items | pipeline / infra changes |
| security-reviewer | auth/PII/payment changes | findings, second-pass sign-off |
