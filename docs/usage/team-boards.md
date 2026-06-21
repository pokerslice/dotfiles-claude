# Team Boards: One Board per Team via Area Path

When more than one team shares a project, give each team its **own board** by mapping
**team → Area Path**. This is the Azure DevOps-native way to scope a board, and it keeps the
agent model (one shared backlog, one process) intact while letting each team see only its work.

## The rule: Area Path = team

- An **Area Path** is the structural "who owns this" axis. A **Team** in AzDO has a default
  Area Path; its board and backlog show exactly the items under that path.
- Every work item carries `System.AreaPath = <owning team>`. The orchestrator and refinement
  don't care which team owns an item — they operate on the whole board — but humans get a
  clean, team-scoped view.

Do **not** use Area Path for components (a component is worked by many teams; see
[component-filtering.md](component-filtering.md)). Area Path answers *who*, the component field
answers *what*.

## Add a team (one-time setup)

```bash
ORG=https://dev.azure.com/<org>; PROJECT=<project>

# 1. Create the Area Path
az boards area project create --org "$ORG" --project "$PROJECT" --name "TeamA"

# 2. Create the Team (portal: Project Settings → Teams → New team,
#    set its Default Area to the path above; CLI support is limited)

# 3. The team's board is now scoped to KjellDev\TeamA automatically.
```

After this, the team's board (`Boards → Boards`, with the team selected) shows only items whose
Area Path is under `TeamA`. New items created from that board default to the team's area.

## Authoring items into the right team

Refinement sets the area when it authors. To make a project default its items to a team, add an
`areaPath` to the project's `board.env` (or the process profile) and have refinement stamp it on
create. Items can always be reassigned by editing `System.AreaPath`.

## Cross-team rollup

A program/portfolio view that spans teams is just a query without an area filter, or one that
lists several area paths:

```
WHERE [System.AreaPath] UNDER 'KjellDev\TeamA'
   OR [System.AreaPath] UNDER 'KjellDev\TeamB'
```

Pin it as a shared query or a dashboard widget. The shared process and the single agent backlog
mean rollups stay trivial — only the *view* is partitioned, not the data.

## How it combines with components

A work item carries **Area Path (team)** *and* **`targetComponentID` (component)**. Team boards
are scoped by area; within a team's board you filter to a component via the field or tag. One
Requirement for component X may be delivered by Stories owned by different teams — Area Path
tracks who, `targetComponentID` tracks what. See [component-filtering.md](component-filtering.md).

## Related

- [Component filtering](component-filtering.md) — the cross-cutting "what" axis.
- [AzDO optimization plan](../azdo-optimization-plan.md) — §3 (team boards), §4 (components).
- [Work-item schema](../work-item-schema.md) — fields and links.
