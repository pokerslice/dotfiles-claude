# Requirement authoring — the Screenplay acceptance contract

The authority on Requirement **content**: which Requirements exist, how a
capability decomposes, the atomic `shall` statement, and the acceptance Behavior
expressed in the **Screenplay pattern**. `/refine` authors this, then writes it to
the source (board or file) per the schema in `docs/work-item-schema.md`.

## Why Screenplay

A Requirement's acceptance is a promise about **what an actor can accomplish**, not
which buttons exist. The Screenplay vocabulary (cucumber.io "Understanding
Screenplay" 1–4; serenity-js handbook) lets that promise read as business intent
*and* map one-to-one onto the test that proves it:

- **Actor** — a person or external system pursuing a goal (the Player, the Room
  Owner, an Anonymous Visitor, the RevenueCat webhook, the Scheduler).
- **Task** — a domain-language activity that advances the goal (`Sign in`, `Create a
  room`, `Join the tournament`). Tasks are the altitude your `When` steps live at.
- **Interaction** — a single low-level action a task is made of (tap, fill in, send
  request). **Requirements almost never mention interactions** — that is UI
  mechanics, and it belongs in the test layer.
- **Question** — an observable answer read back from the system (the current user,
  the listed rooms, the last response status). Your `Then` steps assert
  **questions**, never internal state.
- **Ability** — the tool an actor uses (browse the app, call the API, query the
  datastore). Purely a test-layer concern; keep it out of the Requirement.

**The rule of altitude:** write `Given/When/Then` at the level of *actors, tasks,
and questions*. If a step names a widget, a field, a tap, a collection path, or an
HTTP verb, it has dropped into interaction/ability altitude — pull it back up. "When
the Player joins the tournament", not "When the Player taps Join and a doc is
written to `/tournaments/{id}/members`".

## Read before authoring

1. **Enumerate existing Requirements** (read-only) so you reuse rather than
   duplicate — a new capability often *extends* an existing Requirement or shares
   its actors.
2. **Read the repo's Requirement body convention.** If the target repo defines one
   (`docs/requirements/linking-convention.md` or equivalent), that format **wins** —
   match it exactly. Author the Screenplay scenarios *inside* that format.
3. **Reuse the actor lexicon.** The same actor name means the same role everywhere;
   the test-writer keys its Screenplay `Actor`s off these names, so drift here
   becomes drift in the tests.

## Authoring rules

- **Atomic.** One Requirement = one capability with one `shall`. An "and" joining
  two capabilities → split into two.
- **Measurable.** Every `Then` asserts a **question** with a concrete expected
  answer.
- **Cover the shape, not just the happy path.** At minimum: the happy path; the
  denial / failure / empty-state; and — for any **trust boundary** (auth,
  visibility, payments, PII, data-access rules) — an explicit **server-side
  enforcement** scenario ("the exclusion shall not depend on client-side
  filtering"). Trust-boundary Requirements are where line-count is cheapest and
  escaped defects most expensive.
- **`Scenario Outline` + `Examples:`** wherever the Requirement enumerates variants
  (visibility levels, actor identities, entitlement tiers).
- **Name tasks the test can mirror.** The task phrases in your `When` steps become
  the `Task` classes the test-writer authors — choose stable domain names (`Join the
  tournament`, not `Press join`). This shared vocabulary is the seam that keeps
  Requirements and tests in sync.

## Worked shape (one project's Gherkin convention — illustrative)

```gherkin
@R-ROOM-DISCOVERY
Feature: Discover public poker rooms
  Players shall be able to browse and discover public poker rooms without an
  invite. Private and hidden rooms must remain excluded from discovery.

  # Actors: the Player, the Anonymous Visitor. Task: Discover rooms. Question: listed rooms.
  # Trust boundary — visibility enforced server-side, not by client filtering.

  Scenario Outline: A visitor discovers only public rooms
    Given rooms exist with public, private, and hidden visibility
      And the visitor has no invite
    When the <visitor> discovers rooms
    Then only the public rooms shall be listed
      And no private or hidden room shall be listed

    Examples:
      | visitor              |
      | Anonymous Visitor    |
      | authenticated Player |

  Scenario: Visibility is enforced beyond the client
    Given rooms exist with public, private, and hidden visibility
    When a Player requests discovery results directly from the backend
    Then only the public rooms shall be returned
      And the exclusion shall not depend on client-side filtering
```

Note the altitude: `discovers rooms` (task), `the public rooms shall be listed`
(question). No widgets, no collection paths.

## Output shape

For each Requirement authored, capture: a stable `@R-<TAG>`, the title, the one-line
`shall`, the actor + task lexicon it uses, the full Screenplay-Gherkin body in the
repo's format, and its disposition (`new` / `extends #<existing>` /
`N/A(<reason>)`). Then `/refine` performs the source write (§ 4 of SKILL.md): create
the Requirement, set its type, link the Component, and set `Satisfies` on the
delivery items — the Behavior is committed **verbatim**, never re-worded or
re-derived at write time.

When committing to a board, a Requirement's `System.Description` is HTML with
exactly three `<h2>` sections in order — **Context**, **Behavior** (the authored
`Given/When/Then` — this *is* the acceptance contract), **Governance** — unless the
repo convention overrides it (then that format wins). Set `validFrom` from the
process profile and `Related`-link the Component.
