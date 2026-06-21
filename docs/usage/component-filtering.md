# Component Filtering: The Cross-Cutting "What" Axis

A **component** (a CMDB configuration item — an app, service, or repo) is *not* a team. One
component is worked by several teams; one team owns several components. So a component is a
**cross-cutting dimension**, filtered with a field — never mapped to an Area Path.

> Area Path answers *who owns this* (see [team-boards.md](team-boards.md)). The component field
> answers *what this is about*.

## The source of truth: `Custom.targetComponentID`

Every Requirement and RD carries `Custom.targetComponentID` (the component id, e.g.
`dotfiles-claude`), backed by a `Related` link to the **Component** work item. That field is the
durable, queryable handle for "everything about component X".

After the minimal-process trim (Epic 430), the Component WIT itself identifies its component by
`Custom.targetComponentID` too (the profile's `componentId` points there), alongside the CMDB
attributes `ComponentOwner`, `BusinessApplication`, and `RepoUrl`.

## Filter a board or backlog by component

**Option A — saved query (durable, structural).** Create a shared query and pin it:

```
SELECT [System.Id], [System.Title], [System.State], [System.AreaPath]
FROM workitems
WHERE [Custom.targetComponentID] = 'dotfiles-claude'
ORDER BY [System.WorkItemType]
```

Scope it to a team by adding `AND [System.AreaPath] UNDER 'KjellDev\TeamA'`.

```bash
az boards query --org https://dev.azure.com/<org> --project <project> \
  --wiql "SELECT [System.Id] FROM workitems WHERE [Custom.targetComponentID]='dotfiles-claude'"
```

**Option B — board filter / column.** Add `Target Component ID` as a board column, then use the
board's filter bar to narrow to one component. Good for ad-hoc focus inside a team's board.

**Option C — optional component tag.** Mirror the component as a tag (e.g. `comp:dotfiles-claude`)
for one-click board filtering. The tag is a convenience; `targetComponentID` remains the source
of truth, so keep them in sync (or let refinement set both).

## Recommended setup

1. Keep `Custom.targetComponentID` as the single source of truth (set by refinement and the
   release write-back).
2. Add one saved **"by component"** query per active component; pin the ones a team cares about.
3. Optionally mirror the component as a `comp:<id>` tag for quick board filtering.

## Combining team + component

| Axis | Field | Meaning |
|---|---|---|
| Team | `System.AreaPath` | who owns/works the item |
| Component | `Custom.targetComponentID` | what app/service it concerns |

A team board (scoped by Area Path) plus a component filter (field/tag) gives a team a focused
"our work on component X" view, while program rollups query `targetComponentID` across all teams.

## Related

- [Team boards](team-boards.md) — the "who" axis (Area Path).
- [AzDO optimization plan](../azdo-optimization-plan.md) — §4 (component filtering).
- [Work-item schema](../work-item-schema.md) — `targetComponentID`, Component WIT, links.
