# Board Port Interface

A platform-neutral contract for work-item operations. Agents call the port, never
a vendor API directly; the port dispatches to the active platform's adapter.

## Platform selection

The environment variable `BOARD_PLATFORM` selects the adapter:

```sh
BOARD_PLATFORM=azuredevops  # default
```

Adapters live at `scripts/boards/<platform>.sh`. The dispatcher
(`scripts/boards/port.sh`) sources the selected adapter and delegates all
operations to it.

**Requires bash.** `port.sh` (and every adapter) uses `BASH_SOURCE` and other
bashisms throughout, so it must be sourced or executed from bash — `source
scripts/boards/port.sh` under zsh or dash exits 64 with an actionable "port.sh
requires bash" message rather than a confusing internals error.

**Supported platforms:**

- `azuredevops` (default) — Azure DevOps REST API
- `github` — GitHub Issues + Projects v2 (via the `gh` CLI / GraphQL)

JIRA adapter is deferred; this contract is designed to accommodate it when needed.

### GitHub adapter (`github`)

Config lives in `board.env` (`GITHUB_OWNER`, `GITHUB_REPO`, `GITHUB_PROJECT_ID`,
`GH_FIELD_*` ids); see `templates/board.env.github.example`. Process names come from
`scripts/boards/github-process.json` (selected automatically when `BOARD_PLATFORM=github`).

Mapping:

| Port concept | GitHub mechanism |
|---|---|
| work item id | **issue number** (per `GITHUB_REPO`) |
| type (Requirement/Epic/Feature/Story) | native org **Issue Types** |
| state / priority | Project v2 **State** (single-select) + **Priority** (number) fields |
| tags (`agent-ready`, `blocked`) | labels |
| Parent/Child | native **sub-issues** |
| Satisfies | the Project v2 **Satisfies** text field (`#<n>` refs) |
| Related | a cross-reference comment |
| add_comment | `gh issue comment` |

**Auth / dry-run:** uses the `gh` CLI's token; DRY-RUN when `gh` is absent /
unauthenticated or `BOARD_DRY_RUN=1`.

**Claim caveat (REQ-337):** GitHub has no conditional write, so `claim_item` is
*best-effort* — it verifies `State == ready` (and honours existing assignment), then
flips to `InDevelopment` + assigns + comments. Correct for a single runner, small
race window for a few. True fleet-scale atomic claims need an external authority
(e.g. a Firestore transactional lock) swapped in behind the claim; the function is
structured for that.

Raw `query` (WIQL) is **not supported** on GitHub — it warns and returns an empty
set; use the structured operations (`query_ready` / `get_item` / `get_relations`).

---

## Operation set

Every adapter must expose the following shell functions. The dispatcher
(`port.sh`) delegates to them by name.

### create_item

Create a new work item.

```sh
create_item <type> <title> [field=value ...]
# type   — work item type (Story, Requirement, etc.)
# title  — System.Title
# fields — optional key=value pairs for additional fields

# Returns: work item ID on stdout
# Exit: 0 success, 1 skip (e.g., dry-run), 2 error
```

### update_item

Update fields or state on an existing work item.

```sh
update_item <id> [--state <s>] [--field k=v ...]
# id      — work item ID
# --state — new System.State value (e.g., InDevelopment)
# --field — repeatable key=value pairs for additional fields

# Exit: 0 success, 1 skip (404 not found), 2 error
```

### link_items

Create a relationship between two work items.

```sh
link_items <from_id> <to_id> <link_type>
# from_id   — source work item ID
# to_id     — target work item ID
# link_type — relationship type:
#             - Parent      (from is parent of to)
#             - Child       (from is child of to)
#             - Related     (bidirectional)
#             - Satisfies   (from satisfies to)

# Exit: 0 success, 1 skip (404), 2 error
```

### query_ready

Query for Stories ready to be claimed by an agent.

```sh
query_ready [filter ...]
# filter — optional key=value filters (e.g., Component=dotfiles-claude)

# Returns: newline-separated list of work item IDs on stdout
#          Each ID represents a Story that is:
#            - State = New
#            - Tagged agent-ready
#            - Linked to an Approved Requirement
# Exit: 0 success (empty list is valid), 1 skip, 2 error
```

### claim_item

Atomically claim a work item for processing. Prevents concurrent agents from
picking the same item (REQ-337 concurrency hook).

```sh
claim_item <id> <owner>
# id    — work item ID
# owner — claiming agent identifier

# Exit: 0 success (claimed), 1 already-claimed, 2 error
```

The adapter must implement atomic claim semantics. For Azure DevOps, this means
a conditional PATCH that fails if the item is no longer in `New` state or is
already assigned.

**AzDO owner semantics:** `owner` is written to `System.AssignedTo`, which
Azure DevOps identity-validates server-side — it must be a resolvable platform
identity (a project member's email/UPN or display name), **not** an arbitrary
runner id like `"orchestrator-1"` or a hostname. A non-identity owner is
rejected with HTTP 400; the adapter surfaces this as an explicit diagnostic
(exit 2) explaining the identity requirement rather than a generic error.
Attribution for non-identity runner ids is recorded separately via
`System.History` ("Claimed by `$RUNNER_ID`"), which has no such restriction.

### query_stale_claims

Query for Stories with stale claims (stuck in `InDevelopment` beyond a threshold).
Used to detect abandoned work that can be reclaimed.

```sh
query_stale_claims [minutes]
# minutes — threshold in minutes (default: 60)
#           Stories unchanged in InDevelopment longer than this are stale

# Returns: newline-separated list of work item IDs on stdout
# Exit: 0 success (empty list is valid), 1 skip, 2 error
```

Reclamation: call `update_item <id> --state New` to return a stale Story to the
ready pool so another runner can claim it.

### list_items

Enumerate existing items of a work-item type (optionally filtered by state) in the
configured project. This is the platform-neutral way to read the board for
plan-matching — use it instead of a raw `query` (WIQL), which is AzDO-specific and
unsupported on GitHub.

```sh
list_items <wit> [state]
# wit   — work item type (Story, Requirement, Epic, ...)
# state — optional state filter (e.g. New, Approved)

# Returns: JSON array of {id, title, state} on stdout
# Exit: 0 success (empty array is valid), 1 skip, 2 error
```

### delete_item

Retire an item the plan dropped. **Guarded** — callers confirm before invoking (see
the refinement agent). Default is a reversible retire; `--destroy` is permanent.

```sh
delete_item <id> [--destroy]
# default    — reversible retire:
#              AzDO   → soft-delete to the recycle bin (~30-day restore)
#              GitHub → close the issue + archive its Project v2 item
# --destroy  — permanent, irreversible:
#              AzDO   → destroy=true (no recycle bin)
#              GitHub → deleteIssue

# Exit: 0 success, 1 skip (404), 2 error
```

Retire semantics differ per platform by necessity (GitHub has no recycle bin), but
both defaults are reversible and both `--destroy` paths are permanent.

### add_comment

Add a discussion comment to a work item — for recording a decision (e.g. a
supersession) without reaching for platform-specific API access.

```sh
add_comment <id> <text>
# id   — work item ID
# text — comment body

# Exit: 0 success, 1 skip (404), 2 error — INCLUDING "not implemented" on an
#       adapter that cannot express comments on its platform. The port never
#       fakes success for an operation it can't perform; callers must treat
#       exit 2 from add_comment as "not supported here", not a transient error.
```

- **AzDO** — implemented via the work-item comments REST API
  (`api-version=7.1-preview.3`); the text is passed through `jq --arg` so
  quotes/newlines round-trip.
- **GitHub** — implemented via `gh issue comment`.

An adapter that omits `_adapter_add_comment` entirely gets the standard
"Adapter does not implement _adapter_add_comment" dispatch error (exit 2) from
`port.sh` — this is the "not supported on this platform" outcome referenced
above, not a bug.

---

## Error handling and resilience

Adapters implement the `classify_http_status` pattern proven in the Azure DevOps
adapter:

| Status | Outcome | Exit code |
|--------|---------|-----------|
| 200, 201, 204 | Success | 0 |
| 404 | Skip (not found) | 1 |
| 401, 403 | Auth failure | 2 |
| 5xx | Server error | 2 |
| Other | Unexpected | 2 |

**404 = skip, not fail.** Missing work items are logged and skipped; the release
does not fail because a single item was deleted.

### Dry-run mode

When credentials are absent (e.g., `AZURE_DEVOPS_EXT_PAT` unset for the AzDO
adapter), operations log intended actions and return success. This keeps CI
green without requiring secrets.

---

## Record verification

The existing `record_verification` function (used by `scripts/record-verification.sh`)
is a specialized update operation. It remains in the Azure DevOps adapter for
now; the port interface may absorb it once the full adapter is complete
(Story 330).

---

## Adapter implementation checklist

To add a new platform adapter:

1. Create `scripts/boards/<platform>.sh`
2. Implement the full function set: `create_item`, `update_item`, `link_items`,
   `query_ready`, `claim_item`, `query_stale_claims`, `query`, `get_item`,
   `get_relations`, `list_items`, `delete_item`, `add_comment` (or omit the
   last to get the standard "not implemented" exit-2 if the platform truly
   cannot express it)
3. Follow the exit-code contract (0/1/2)
4. Support dry-run when credentials are absent
5. Add tests in `tests/requirements/`
