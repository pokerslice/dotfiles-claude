# Board setup — GitHub

Platform: github

How to provision a GitHub organisation, repository and Projects v2 board so
they satisfy the board-structure declaration
(`scripts/boards/board-structure.schema.json`). Following this on a fresh board
must leave `scripts/boards/check-board-readiness.sh` passing.

Mapping: `scripts/boards/github-process.json`.
Adapter: `scripts/boards/github.sh` (`BOARD_PLATFORM=github`).

GitHub needs an **organisation**: issue types are an org-level feature and are
not available on a personal account's repositories.

## 1. Issue types (organisation level)

**Organisation → Settings → Planning → Issue types.** Create:

| Neutral role | Issue type |
|---|---|
| `story` | `Story` |
| `requirement` | `Requirement` |
| `requirementDelivery` | `Requirement Delivery` |
| `epic` | `Epic` |
| `feature` | `Feature` |
| `component` | `Component` |

Names must match `github-process.json` exactly — the adapter sends
`-f type="<name>"` verbatim when creating an issue.

## 2. Project (Projects v2)

Create an **organisation-level** project (not repository-level) and add the
repository to it. Note two identifiers:

- the project **number**, from the URL
  (`github.com/orgs/<owner>/projects/<number>`);
- the project **node id** (`PVT_…`), which every field mutation needs:

```sh
gh api graphql -f query='
  query($o:String!,$n:Int!){organization(login:$o){projectV2(number:$n){id}}}' \
  -f o=<owner> -F n=<number>
```

## 3. Project fields

**Project → Settings → Fields.** Create:

| Neutral role(s) | Field | Type | Options |
|---|---|---|---|
| all ten states | `Delivery State` | Single select | `New`, `InDevelopment`, `Deployed`, `Released`, `Draft`, `Review`, `Approved`, `Active` |
| *(prioritisation)* | `Priority` | Number | — |
| *(Satisfies link)* | `Satisfies` | Text | `#<n>` references |
| every verification field role | `Verification` | Text | — |

Then collect the field node ids for `board.env`:

```sh
gh project field-list <number> --owner <owner> --format json \
  | jq -r '.fields[] | "\(.name)\t\(.id)"'
```

**The port's `State` is the `Delivery State` field, not the kanban `Status`
field.** They are different fields with different option sets; the adapter
resolves options by the *configured field id* precisely so the two cannot be
confused. A previous defect looked up a field literally named `State`, found
nothing, and every state write failed silently.

### The `Verification` collapse is deliberate

Projects v2 does not give the workflow nine places to record evidence, so all
nine verification-and-component field roles map onto the single `Verification`
text field. This is declared in `github-process.json`'s `fieldCollapse` block,
and `validate-board-structure.sh` fails the profile if it stops being declared.
It is a stated compromise, not a copy-paste error, and it has a consequence
worth knowing: a reader of the board sees one blob where Azure DevOps shows
structured fields, and machine consumers must parse it.

### State option mapping

| Neutral role | GitHub option |
|---|---|
| `storyReady` | `New` |
| `storyInProgress` | `InDevelopment` |
| `storyDeployed` | `Deployed` |
| `storyReleased` | `Released` |
| `requirementDraft` | `Draft` |
| `requirementReview` | `Review` |
| `requirementApproved` | `Approved` |
| `rdUnreleased` | `Deployed` |
| `rdReleased` | `Released` |
| `rdFailing` | `Active` |

`rdUnreleased` and `storyDeployed` share the `Deployed` option, and
`rdReleased`/`storyReleased` share `Released`: a single-select field is shared
by every item type on the board, and the two hierarchies' lifecycles overlap.
The item's type disambiguates.

## 4. Readiness marker

The marker is the **label** `agent-ready` on the repository
(**Issues → Labels → New label**). Create `blocked` and `needs-design` at the
same time; the harness uses both.

## 5. Hierarchy

Parent/child is GitHub's native **sub-issues** feature — no configuration
needed. `Satisfies` is the project's `Satisfies` text field, holding `#<n>`
references. `Related` is a cross-reference comment.

## 6. Configuration

`board.env` at the project root — coordinates only, never credentials. See
`templates/board.env.github.example`:

```sh
BOARD_PLATFORM=github
GITHUB_OWNER=your-org
GITHUB_REPO=your-repo
GITHUB_PROJECT_NUMBER=1
GITHUB_PROJECT_ID=PVT_…
GH_FIELD_STATE_ID=PVTSSF_…
GH_FIELD_PRIORITY_ID=PVTF_…
GH_FIELD_SATISFIES_ID=PVTF_…
GH_FIELD_VERIFICATION_ID=PVTF_…
```

## 7. Authority

Declared capability: `user-session`. Least authority: **Issues read & write and
Projects v2 read & write, on this repository and this project.** No admin, no
org-wide write, no packages.

- **A person** runs `gh auth login`; the adapter uses that session. It needs the
  `project` scope in addition to `repo`:
  `gh auth refresh -s project,read:project`.
- **CI** uses the workflow's own token — a per-repository identity, so
  automation needs no stored secret either. Grant it in the workflow:

  ```yaml
  permissions:
    issues: write
    repository-projects: write
  ```

  An org-level project needs a GitHub App installation token or a fine-grained
  token with organisation `Projects: read & write`; the default `GITHUB_TOKEN`
  cannot reach org projects.
- **No fallback credential**, and therefore no rotation runbook.
- **No identity at all:** `gh` absent or unauthenticated puts the adapter in
  announced no-write mode; it changes nothing and exits cleanly.

## 8. Known limitations

- **Claims are best-effort.** GitHub has no conditional write, so `claim_item`
  verifies the state and then writes. Correct for one runner, a small race
  window for a few. Fleet-scale atomicity needs an external transactional lock.
- **`query` is unsupported.** GitHub has no WIQL. Per the contract that must be
  reported as UNSUPPORTED (exit 2); the adapter currently returns an empty
  result set with exit 0, which is a registered deviation tracked as **AB#526**
  — see "Known deviations" in `docs/board-port.md`. Use `query_ready`,
  `list_items`, `get_item` and `get_relations`.

## 9. Verify

```sh
bash scripts/boards/check-board-readiness.sh
```

It must print `READY`.
