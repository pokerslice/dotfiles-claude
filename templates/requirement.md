<!--
  Agent Enabled Requirement template. Copy the three sections below into a
  Requirement's System.Description (HTML). Schema: docs/work-item-schema.md (§1).
  A Requirement is business-level and technology-agnostic: NO file paths, NO
  commands, NO agent names. Those belong on the delivering Story.
  Governance (State, ValidFrom, Component link) lives in fields, not prose.
-->

## Context
<!-- The business reason this requirement exists. No solution detail. -->

## Behavior
<!-- One or more BDD scenarios. These ARE the acceptance contract. -->
```gherkin
Scenario: <behavior name>
  Given <business precondition>
  When <business action>
  Then <observable outcome>
```

## Governance
<!-- Owner; rationale for ValidFrom; links to any requirement this supersedes. -->
