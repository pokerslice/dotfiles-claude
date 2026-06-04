<!--
  docs/exec-plan.md template — the per-repo backlog for projects not on Azure
  DevOps. It mirrors the split model (docs/work-item-schema.md): Requirements hold
  the BDD behavior; Stories hold the plan and link to the Requirement(s) they
  satisfy. The orchestrator parses Stories marked [New] (agent-ready) when no AzDO
  source is available.
-->
# Exec Plan — <project>

## Requirements
<!-- Business-level, technology-agnostic. Behavior is the acceptance contract. -->

### REQ-<id>: <one-line requirement statement>

#### Context
<!-- The business reason this requirement exists. -->

#### Behavior
```gherkin
Scenario: <behavior name>
  Given <business precondition>
  When <business action>
  Then <observable outcome>
```

---

## Stories
<!-- The worked units. State one of: New | InDevelopment | Deployed | Released.
     The orchestrator picks up Stories marked [New] (agent-ready). -->

### [New] STORY-<id>: <one-line goal>

#### Satisfies
- REQ-<id>

#### Approach
<!-- The implementation plan. -->

#### Target files
- <path/glob>

#### Verify
`<exact command, e.g. bats tests/requirements/<file>.bats>`

#### Feature toggle
<!-- Toggle key, or `none`. -->

#### Dependencies
<!-- Other STORY ids, or `none`. -->

#### Routing
<!-- Specialist agent, e.g. feature-builder. -->

---
<!-- Repeat the Requirement and Story blocks per item. -->
