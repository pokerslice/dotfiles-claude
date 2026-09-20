# Forge Port Interface

Contract-Version: 1.0.0

A platform-neutral contract for code-host ("forge") operations: open a branch,
propose a change, read the checks, read the reviews, land or enqueue it. Callers
call the port, never a vendor CLI directly; the port dispatches to the active
platform's adapter.

This is the sibling of [`docs/board-port.md`](board-port.md). The board port made
*work items* pluggable; this one makes the *code host* pluggable. It is
deliberately structured the same way — a maintainer who has understood one
understands the other — with one addition the board contract does not need:
**capability declaration** (see below), because code hosts differ not only
between vendors but between licence tiers of the same vendor.

## Platform selection

The environment variable `FORGE_PLATFORM` selects the adapter:

```sh
FORGE_PLATFORM=github      # or: azuredevops, mock
```

Adapters live at `scripts/forge/<platform>.sh`. The dispatcher
(`scripts/forge/port.sh`) sources the selected adapter and delegates every
operation to it. The dispatcher contains no vendor-specific logic.

**Requires bash.** `port.sh` and every adapter use `BASH_SOURCE` and other
bashisms, so they must be sourced or executed from bash — running them under
zsh/dash exits 64 with an actionable message rather than a bash-internals error.

**Supported platforms:**

- `github` — GitHub pull requests, via the `gh` CLI
- `azuredevops` — Azure DevOps Repos pull requests, via `az repos` / `az devops`
- `mock` — the reference adapter: file-backed, offline, no credentials

**Deferred platform: GitLab.** The contract below is complete enough to
determine what a GitLab adapter must answer, but no adapter exists. Naming a
platform with no adapter **fails closed**: the port refuses the operation and
names the platforms that are available. The absence of an adapter is not the
absence of a specification.

## Configuration

Configuration is read from `forge.env`, resolved in this order:

1. `$FORGE_CONFIG` (explicit path)
2. `forge.env` at the git repo root
3. `./forge.env`

A missing file or a missing required variable **fails closed** — there are no
hardcoded defaults for platform coordinates. Environment variables that are
already set take precedence over the file (12-factor).

| Platform | Required variables |
|---|---|
| `github` | `FORGE_GITHUB_OWNER`, `FORGE_GITHUB_REPO` |
| `azuredevops` | `FORGE_AZDO_ORG`, `FORGE_AZDO_PROJECT`, `FORGE_AZDO_REPO` |
| `mock` | none (state file path defaults; override with `FORGE_MOCK_STATE`) |

Optional, all platforms:

| Variable | Meaning |
|---|---|
| `FORGE_REMOTE` | git remote to publish branches to (default `origin`) |
| `FORGE_DRY_RUN` | `1` forces no-write mode (see Authorization) |

**Why the coordinates are `FORGE_`-prefixed** rather than reusing the board
port's `GITHUB_OWNER` / `AZDO_ORG`: the two ports are independent, and a
project's board and its code host are frequently *different platforms* — this
repository's own board is Azure DevOps while its code is on GitHub. Sharing
variable names would make `board.env` and `forge.env` collide in any shell that
loaded both.

**Configuration carries coordinates, never credentials** (REQ-524). No token,
key or password appears in `forge.env`, and no adapter reads one from
configuration. Where authority comes from instead is the next section.

## Authorization

Every adapter obtains its authority at runtime from the **ambient identity** of
the invoking actor. Nothing is stored.

### Resolution order

1. **Federated workload identity** — a per-repository OIDC identity supplied by
   the CI platform, where the platform supports federation.
2. **Platform-native sign-in session** — the human's own session
   (`gh auth login`, `az login`).
3. **Scoped, expiring credential from the environment** — used *only* where no
   federation exists, never taken from configuration, and always announced as a
   fallback carrying a rotation obligation.
4. **No identity at all** — the run enters *no-write mode* (below). It never
   prompts, never blocks on input, never borrows another actor's identity.

### Auth capability declaration

`get_auth_capability` answers with **exactly one** of:

| Value | Meaning |
|---|---|
| `federated` | authority is a per-repository federated workload identity; no stored secret |
| `user-session` | authority is the invoking human's platform sign-in session; no stored secret |
| `token-fallback` | authority is a scoped, expiring credential from the environment; **carries a credential-rotation obligation**, which the adapter announces on stderr |

The answer is *resolved at runtime from the identity actually in force*, not
declared statically per vendor: the GitHub adapter answers `federated` inside a
workflow using an OIDC-minted token, `token-fallback` when authority comes from
`GH_TOKEN`/`GITHUB_TOKEN` in the environment, and `user-session` when it comes
from an interactive `gh auth login`.

### Least authority

`get_required_authority` states the smallest set of platform permissions the
adapter's operations need, one per line. No operation the adapter offers may
require authority beyond that stated set.

### No-write mode

With no identity available, the port runs in an **announced no-write mode**:

- Write operations (`create_branch`, `propose_change`, `land_proposal`) report
  the intended action, perform nothing, and exit `0`. Identifiers they return
  are prefixed `DRYRUN-` so a caller cannot mistake them for real ones.
- Read operations (`get_proposal`, `get_checks`, `get_reviews`) **fail** — they
  cannot be performed, and fabricating "the checks passed" is precisely the
  failure this contract exists to prevent.
- `get_capability` answers `false` for every optional capability, with the
  reason `no-identity` on stderr. Capability is resolved from the platform's
  answers; with no identity there are no answers, so the declaration fails
  closed and no caller will attempt the feature.

Every no-write run names the mode and gives absence of identity as the reason.
A **rejected** identity (expired, revoked, insufficiently authorised) is a hard
failure naming the identity and how to restore it — it is never quietly
downgraded into no-write mode.

## Exit vocabulary

| Exit | Meaning |
|---|---|
| `0` | success — the operation was performed (or announced, in no-write mode) |
| `2` | **not supported on this platform** — reserved; never used for a failure |
| `64` | usage error — missing or invalid arguments (e.g. `propose_change` without `--base`) |
| `65` | configuration error — no `forge.env`, unknown platform, missing adapter (fail closed) |
| any other non-zero | failure — the operation was attempted and did not succeed |

Exit `2` is reserved in the same way the board port reserves it: it means "this
platform cannot express this operation", and an adapter must return it rather
than faking a result. **An adapter never reports success without performing the
operation.**

## Operation set

Every adapter exposes each operation below as a shell function named
`_adapter_<operation>`, or omits it — in which case the dispatcher returns the
reserved exit `2`. The CLI form is:

```sh
bash scripts/forge/port.sh <operation> [args...]
```

The conformance suite enumerates the operations **from the headings in this
section**, so an operation added to this contract and not implemented by an
adapter fails immediately.

<!-- operations:begin -->

### create_branch

Create a branch for a change and publish it to the platform.

```sh
create_branch <name> [--from <ref>]
# name    — branch name
# --from  — base ref (default: the platform's reported default branch)

# Returns: the branch name on stdout
# Exit: 0 created, 64 usage, non-zero failure (e.g. the branch already exists)
```

### propose_change

Propose a change for merge.

```sh
propose_change <branch> --base <branch> --title <t> --body-file <f>
# branch       — the source branch holding the change
# --base       — REQUIRED target branch; there is NO default
# --title      — proposal title
# --body-file  — file containing the proposal body

# Returns: the proposal id on stdout
# Exit: 0 proposed, 64 usage, non-zero failure
```

`--base` is required and has no default. This is REQ-488's "state the target
branch before proposing" made mechanical: omitting it is a usage error, not a
silent default onto the default branch. The port validates this *before* any
adapter call, so an omitted `--base` never reaches the platform.

### get_proposal

Read the state of an existing proposal.

```sh
get_proposal <id>

# Returns on stdout:
#   {"id":…,"title":…,"source_branch":…,"target_branch":…,"state":…,"url":…}
#   state ∈ draft | open | merged | closed
# Exit: 0 success, 2 not supported, non-zero failure (including "no such proposal")
```

### get_checks

Read the results of the checks on a proposal.

```sh
get_checks <id>

# Returns on stdout:
#   {"id":…,"verdict":…,"checks":[{"name":…,"verdict":…}]}
#   per-check verdict ∈ passing | failing | pending | skipped
#   aggregate verdict ∈ passing | failing | pending | none
#     failing  — at least one check failed
#     pending  — no failures, at least one still running
#     passing  — at least one check, all concluded, none failed
#     none     — the platform reports no checks for this proposal
# Exit: 0 success, 2 not supported, non-zero failure
```

The aggregate verdict is the contract's vocabulary, not the platform's: a
non-zero exit from the vendor CLI because checks are *failing* is a successful
read of a `failing` verdict, not an operation failure.

### get_reviews

Read the review verdicts on a proposal.

```sh
get_reviews <id>

# Returns on stdout:
#   {"id":…,"verdict":…,"reviews":[{"reviewer":…,"verdict":…}]}
#   per-review verdict ∈ approved | changes_requested | commented
#   aggregate verdict ∈ approved | changes_requested | pending | none
#     changes_requested — at least one reviewer asked for changes (wins)
#     approved          — at least one approval and no changes requested
#     pending           — reviews exist but none is an approval or a rejection
#     none              — no reviews
# Exit: 0 success, 2 not supported, non-zero failure
```

Only each reviewer's latest verdict counts.

### land_proposal

Land a proposal, or place it in the platform's merge queue.

```sh
land_proposal <id> --strategy squash|rebase [--enqueue]
# --strategy  — REQUIRED merge strategy
# --enqueue   — prefer the platform's native merge queue over an immediate land

# Returns on stdout:
#   {"id":…,"outcome":…,"strategy":…,"requested":…,"substituted":true|false}
#   outcome ∈ landed | enqueued
# Exit: 0 success, 2 the platform declares no way to do this, 64 usage,
#       non-zero failure
```

This operation is **capability-gated at the port boundary** — see
"Capability gating" below. The port will not pass an undeclared capability
through to an adapter.

### get_capability

Ask what the platform can actually do under the authorization in force.

```sh
get_capability <key>     # prints "true" or "false"
get_capability --all     # prints a JSON object of every declared key

# Exit: 0 success, 64 unknown key, non-zero failure
```

### get_auth_capability

Ask which class of authority the adapter provides.

```sh
get_auth_capability
# Returns: exactly one of federated | user-session | token-fallback
# Exit: 0 success, non-zero failure
```

When the answer is `token-fallback`, the adapter also reports the
credential-rotation obligation on stderr.

### get_required_authority

Ask for the least authority the adapter's operations require.

```sh
get_required_authority
# Returns: one platform permission per line (non-empty)
# Exit: 0 success, non-zero failure
```

<!-- operations:end -->

## Capability declaration

A harness that infers capability from the vendor's name will confidently use a
feature the customer has not paid for and fail at the moment it matters. So what
a platform can do is **not knowledge encoded in the harness**; it is an answer
the adapter obtains from the platform, and every caller asks before relying on
it.

Every adapter must answer every key below. The conformance suite enumerates the
keys **from this table**.

<!-- capabilities:begin -->

| Key | Question it answers |
|---|---|
| `native_merge_queue` | Can a proposal be placed in a platform-native merge queue for this branch, right now? |
| `batched_merging` | Can that queue merge more than one proposal per train? |
| `required_checks_enforcement` | Does the platform enforce required checks on the target branch, so a proposal cannot land red? |
| `auto_merge_on_green` | Can a proposal be marked to land automatically once its checks pass? |
| `strategy_squash` | Is squash permitted as a landing strategy? |
| `strategy_rebase` | Is rebase permitted as a landing strategy? |

<!-- capabilities:end -->

Answers are `true` / `false`. `true` means **available to use now under the
authorization in force** — not "purchasable", and not "exists somewhere in the
vendor's product line".

### How each adapter resolves them

Every adapter resolves capabilities by **asking the platform** and deriving from
its answers. None of them consults a table keyed by vendor name.

**`github`** — from `gh api repos/{owner}/{repo}` and the queue/protection
resources:

| Key | Derived from |
|---|---|
| `strategy_squash` | repository setting `allow_squash_merge` |
| `strategy_rebase` | repository setting `allow_rebase_merge` |
| `auto_merge_on_green` | repository setting `allow_auto_merge` |
| `required_checks_enforcement` | the default branch's `…/protection` resource reports `required_status_checks`, or an active ruleset declares required status checks |
| `native_merge_queue` | the GraphQL `repository.mergeQueue(branch:)` resource answers non-null for the default branch |
| `batched_merging` | that queue's `configuration.maximumEntriesToMerge` is greater than 1 |

GitHub exposes merge-queue availability only through the queue's own resource. A
plan that *offers* a queue but has none configured for the branch answers null,
which this adapter declares as unavailable — consistent with the contract's
meaning of `true` ("available to use now").

**`azuredevops`** — from `az repos show`, the branch's policy configurations and
the project's *offered policy types*:

| Key | Derived from |
|---|---|
| `strategy_squash` / `strategy_rebase` | the branch's "merge strategy" policy settings; if the project configures no such policy, the platform imposes no restriction and both are permitted |
| `required_checks_enforcement` | an enabled, blocking Build/Status policy exists on the default branch |
| `native_merge_queue` / `batched_merging` | the project's policy-type catalogue (`az devops invoke --area policy --resource types`) contains a merge-queue/train type |
| `auto_merge_on_green` | the installed client exposes PR auto-complete **and** required-checks enforcement is in force (auto-complete without a blocking policy does not mean "on green") |

The merge-queue answer is the platform's own catalogue, not an assumption about
Azure DevOps. If Azure DevOps ships a merge queue, the same query starts
answering `true` with no change to this adapter.

**`mock`** — the state file separates the *simulated platform* from the
*adapter*. Functions named `_mockapi_*` stand in for the remote service: they
apply the licence/visibility gating a real service applies, and may refuse a
resource. The `_adapter_*` half only calls those and derives, exactly as the
live adapters derive from `gh`/`az` answers. The licence rules therefore live in
the simulated service (the stand-in for the vendor's servers), never in the
capability logic. This is what makes the licence-dependent scenario provable:
two state files differing **only** in `account.plan` — or only in
`account.visibility` — produce different capability sets.

## Capability gating at the port boundary

> Given a capability that the declaration reports as unavailable, when a caller
> needs that capability, the caller shall not attempt it, and shall choose a
> declared alternative or report that it cannot proceed. *(REQ-511)*

The port enforces this so that **no caller can get it wrong**. In
`land_proposal`:

1. The requested `--strategy` is checked against `strategy_squash` /
   `strategy_rebase`.
   - Declared → use it.
   - Not declared, but the other strategy is → use that one, announce the
     substitution on stderr, and report `"substituted":true`.
   - Neither declared → **exit 2** ("cannot proceed"), with no adapter call
     made.
2. `--enqueue` is checked against `native_merge_queue`.
   - Declared → enqueue.
   - Not declared → land directly with the resolved strategy, announce the
     substitution, report `"requested":"enqueue"` and `"substituted":true`. No
     enqueue call is ever made.

Both branches are proved negatively in the conformance suite: the mock records
every call reaching the simulated platform, and the suite asserts the skipped
capability produced **no attempt**.

## Conformance

`tests/harness/forge-conformance.bats` is parameterized by adapter:

```sh
FORGE_CONFORMANCE_ADAPTER=mock bats tests/harness/forge-conformance.bats
```

- The **mock** run needs no network and no credentials, and gates every pull
  request (it is the default when `FORGE_CONFORMANCE_ADAPTER` is unset, and runs
  under CI's existing `bats tests/harness/` invocation).
- **Live** adapter runs (`github`, `azuredevops`) are an integration lane: they
  are skipped unless `FORGE_INTEGRATION_LANE=1` is set, because they write to a
  real code host.

Operations and capability keys are enumerated from *this document*, not from a
list inside the suite. An operation added here that an adapter does not
implement fails the suite immediately, and the failure names the operation.

## Adapter implementation checklist

To add a platform adapter:

1. Create `scripts/forge/<platform>.sh`.
2. Implement `_adapter_<operation>` for every operation in the operation set, or
   omit it deliberately and accept the reserved exit `2`.
3. Resolve every capability key from the platform's own answers. A table keyed
   by vendor name is a review rejection.
4. Declare exactly one auth capability and a non-empty least-authority set.
5. Take authority from ambient identity only; never read a credential from
   configuration; never prompt.
6. Add the platform's required coordinates to `scripts/forge/load-config.sh` and
   to the configuration table above.
7. Run the conformance suite against it.

## Version history

| Version | Change |
|---|---|
| 1.0.0 | Initial contract: six delivery-surface operations plus capability and auth declaration; github / azuredevops / mock adapters; GitLab specified and deferred. |
