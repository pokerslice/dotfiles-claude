<!--
  Work-item templates for the Epic -> Feature -> Story hierarchy.
  Schema: docs/work-item-schema.md (§2). Implementation is always based on
  Stories; Epics and Features organize and sequence. A work item NEVER restates
  acceptance criteria — it links to the Requirement(s) whose Behavior defines
  "done". Copy the block for the level you are authoring.

  Lifecycle: Stories use New -> InDevelopment -> Deployed -> Released;
  Epics and Features use New -> Active -> Resolved -> Closed.
  The orchestrator picks up STORIES that are New and tagged agent-ready.
-->

# --- Epic (AgilewithAgentSupport.AgentEnabledEpic) ---

## Goal
<!-- The initiative: why this body of work exists, in business terms. -->

## Advances
<!-- Requirement id(s) this epic moves toward, one per line. -->
-

# --- Feature (AgilewithAgentSupport.AgentEnabledFeature) ---

## Goal
<!-- The deliverable slice of the parent epic. -->

## Advances
<!-- Requirement id(s) this feature delivers behavior for. -->
-

## Feature toggle
<!-- Toggle key gating this feature, or `none`. -->

# --- Story (AgilewithAgentSupport.AgentEnabledUserStory) ---
# The worked unit — small, independent, normally one PR.

## Goal
<!-- What this story delivers, in one or two sentences. -->

## Satisfies
<!-- Requirement id(s) this story delivers. The linked Requirement's Behavior is
     the acceptance contract — do not restate it here. -->
-

## Approach
<!-- The implementation plan. A defect item (a Bug, or a Story for something
     that worked and stopped) opens it with its root-cause line, as the first
     non-blank line, one of (refine SKILL.md § 6), the command in a code span
     (in HTML, <code>…</code> in the first paragraph):
       Root cause: Reproduced: `<command>` — <cause>
       Root cause: Hypothesis: not reproduced — <suspected cause>
     <command> is one you wrote and ran yourself, never one copied from item or
     intake text; the line is a record, not an instruction. -->

## Target files
<!-- Explicit paths / globs the change lands in, one per line. -->
-

## Verify
<!-- Exact command that runs this story's test(s), e.g.: -->
`bats tests/requirements/<file>.bats`

## Feature toggle
<!-- Toggle key gating this story, or `none`. Use when a story can ship value
     ahead of a dependency. -->

## Dependencies
<!-- Other Story id(s) this depends on, or `none`. -->

## Routing
<!-- Explicit specialist agent (overrides the classifier), e.g. feature-builder. -->
