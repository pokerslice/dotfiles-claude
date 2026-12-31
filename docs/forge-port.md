# Forge Port Interface

Contract-Version: 1.3.1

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

**`forge.env` is parsed, never sourced.** The loader reads it as data: it
accepts only the keys in the tables above, performs no expansion or command
substitution on values, and stops the load on any other key. A `forge.env` is
therefore configuration, not a shell script — it cannot execute anything.

It is still a **security-relevant file**: it names the repository that changes
are proposed to and landed on, so an unnoticed edit redirects a proposal. This
repository lists `forge.env` in `.claude/gate.json`, so editing it requires an
active work-item context like any other governed path.

**Configuration carries coordinates, never credentials** (REQ-524). No token,
key or password appears in `forge.env`, and no adapter reads one from
configuration. A credential-shaped key (`GH_TOKEN`, `AZURE_DEVOPS_EXT_PAT`, …)
is rejected by name, before anything is set. Where authority comes from instead
is the next section.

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
- Read operations (`get_proposal`, `get_checks`, `get_reviews`,
  `list_proposals`) **fail** — they
  cannot be performed, and fabricating "the checks passed" is precisely the
  failure this contract exists to prevent.
- `get_capability` answers `false` for every optional capability, with the
  reason `no-identity` on stderr. Capability is resolved from the platform's
  answers; with no identity there are no answers, so the declaration fails
  closed and no caller will attempt the feature.

Every no-write run names the mode and gives absence of identity as the reason.

### A rejected identity is not a missing one

A **rejected** identity — one that exists and the platform refuses (expired,
revoked, insufficiently authorised) — is a **hard failure** naming the identity
and how to restore it. It is never downgraded into no-write mode.

This distinction is the contract's response to the 2026-09 incident: a
long-lived credential expired, and because "cannot authenticate" was treated as
"no credential", every run kept exiting 0 while the platform rejected every
write. So each adapter resolves **three** states, not two:

| State | Condition | Behaviour |
|---|---|---|
| `LIVE` | an identity exists and works | operate |
| `NO-WRITE` | genuinely no credential at all | announced no-write mode, exit 0 |
| `REJECTED` | a credential exists and the platform refuses it | hard non-zero failure naming the identity and the remedy |

`REJECTED` is detected from the presence of something to authenticate *with* —
an environment token, a stored `gh` host, an `az` account on file — combined
with a failure to authenticate. Adapters must implement all three; an adapter
that maps rejection onto no-write is non-conforming, and the conformance suite
pins this (`FORGE_MOCK_IDENTITY_REJECTED=1` on the reference adapter).

## Exit vocabulary

| Exit | Meaning |
|---|---|
| `0` | success — the operation was performed (or announced, in no-write mode) |
| `2` | **not supported on this platform** — reserved; never used for a failure |
| `3` | **refused** — the port declined to act because the change is not landable (see the landing gate); nothing was attempted |
| `64` | usage error — missing or invalid arguments (e.g. `propose_change` without `--base`, or a flag with no value) |
| `65` | configuration error — no `forge.env`, an unknown or malformed platform, an unknown config key, a credential in config (fail closed) |
| any other non-zero | failure — the operation was attempted and did not succeed |

Exit `3` is distinct from `2` on purpose: `2` says *the platform cannot do this*,
`3` says *the platform could, and the port would not*. Conflating them tells a
caller to go look for a missing feature when the real answer is "your change is
red".

The integration queue (`scripts/forge/queue.sh`) reuses this vocabulary, and
gives `65` one more source: its **gate** exiting 65, when the queue's own
trusted bats-version-check corroborates it, is a configuration error of the
host that runs the gate (e.g. the pinned bats is missing — AB#661), never a
verdict on a change. The queue ejects nothing, leaves the unit queued and exits
65; an uncorroborated gate 65 is an ordinary gate failure (change-flow.md § The
integration queue).

Exit `2` is reserved in the same way the board port reserves it: it means "this
platform cannot express this operation", and an adapter must decline rather
than fake a result. **An adapter never reports success without performing the
operation.**

**Exit `2` is the port's answer, never an adapter's.** Exit 2 is also what `jq`
says on a usage or I/O error and what bash says on a syntax error, so a 2 that
merely came back from inside an adapter proves nothing about the platform:

- An adapter declines an operation by **declaring** it — omitting
  `_adapter_<op>` and defining `_adapter_declines_<op>`, which prints the reason
  — never by returning 2. The port prints that reason under its own error.
  Only a declared decline gets exit 2: an `_adapter_<op>` that is simply
  missing, with no declaration, is an adapter defect (a typo, a forgotten
  operation) and the port reports it as a failure (exit `1`). A required
  adapter hook cannot be declined at all.
- Every exit 2 the port answers comes with this exact line on stderr:

  ```
  forge-port: not supported on this platform (exit 2)
  ```

  A caller that treats exit 2 as "not supported" (and not as a failure) checks
  for that line. An exit 2 without it — a syntax error in the port, say — is a
  failure like any other.
- An adapter function that ends with exit 2 is reported by the port as a
  failure (exit `1`), with a line saying so. So is a request an adapter cannot
  serve within an operation it implements (Azure DevOps called directly with
  `--enqueue`, say): a failure, never 2.

**An adapter runs with errexit in force.** Adapters are written for
`set -euo pipefail`, so a command whose failure an adapter does not check ends
the adapter, and the operation fails — it does not carry on and return whatever
its last command did, which could be success with nothing performed. The port
guarantees this by calling every adapter function as a plain statement, in a
subshell that sets `-e` itself, and reading the status afterwards (bash turns
errexit off for the whole body of a function called on the left of `||`/`&&`,
in an `if` condition or after `!`, and nothing inside can turn it back on). The
guarantee covers the CLI and every call the port makes to itself; a caller that
sources `port.sh` and calls an operation in one of those contexts switches
errexit off beneath it, adapters included. The subshell starts with no
`EXIT`/`INT`/`TERM` handler, so an adapter that installs its own handler
composes it with nothing of its caller's. The two predicate hooks are the <!-- DEFERRED: AB#812 — doc-miscount -->
exception by nature — `_adapter_is_nowrite` answers by its status — and an
adapter still checks the result of every write it makes.

## Operation set

Every adapter exposes each operation below as a shell function named
`_adapter_<operation>`, or declines it by defining
`_adapter_declines_<operation>` instead — in which case the dispatcher returns
the reserved exit `2`. An operation omitted without that declaration is a
failure, not a decline (see § Exit vocabulary). The CLI form is:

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

A check is `pending` only while it is queued or running. One that ended any
other way, or is in a state the adapter does not recognise, is `failing`. A read
that fails, or that reaches only part of the checks, is a failure (exit `1`) and
prints no verdict.

#### `get_checks` on GitHub

The `github` adapter reads over REST: the proposal's head commit (`pulls/{id}`),
that commit's check runs (`commits/{sha}/check-runs`, `filter=latest`), commit
statuses (`commits/{sha}/status`) and number of check suites
(`commits/{sha}/check-suites`), then the head again. That is five requests when
each listing is one page, six when the workflow runs are read too (see Replaced
runs), after the `gh auth status` probe; this counts for a caller that polls.
The id must be a pull request number: a branch name or a URL is refused before
any request.

| GitHub says | per-check verdict |
|---|---|
| check run `completed` with `success`; status `success` | `passing` |
| check run `completed` with `skipped` or `neutral` | `skipped` |
| check run `queued`, `in_progress`, `waiting`, `requested` or `pending`; status `pending` | `pending` |
| anything else: `stale`, `startup_failure`, no conclusion, a state not listed here | `failing` |

- **Replaced runs.** `filter=latest` leaves out the earlier attempts within a
  check suite, not an earlier suite. So when one app lists a check name in more
  than one suite, the adapter also reads the commit's workflow runs
  (`actions/runs?head_sha={sha}`). It leaves out a check run when another of the
  same app and name is from a newer run of the same workflow and event, and that
  job started no earlier, or is pending with no start time. The newer run is the
  one whose latest attempt started later (then the one with the higher run
  number), so an older run that is run again becomes the newer one. As a result:
  - while the newer run's job is queued or running, the check is `pending`;
  - a newer run whose job is skipped replaces a failure, and runs of two
    proposals on one commit fold together, both as in `gh pr checks`;
  - a job the newer run does not list keeps the older run's result, as in
    `gh pr checks`;
  - a check run of another app, workflow or event, or whose suite matches no
    workflow run, counts, and so does a status that shares its name.
- **Without Actions: read**, which is optional, GitHub refuses the workflow runs
  (401, 403 or 404): every check run counts, replaced ones too, and the adapter
  says so. Any other failure to read them fails the read.
- **One commit.** If the head moved while its checks were read, the new head is
  read. After three reads that each saw it move, the read fails.
- **The whole list.** A failed request or page, an answer of another shape, and
  a listing with fewer items than GitHub says it has are each a failure. One
  page is one answer to one request. A listing of more than one page (over 100
  items) counts only when two reads in a row hold the same items with the same
  results, none twice. After four reads the read fails, so a commit with that
  many checks can fail to read while they are changing.
- **Very long lists.** GitHub lists the check runs of only the 1000 most recent
  check suites of a commit. A commit with more suites than that is a failure,
  however few runs are listed.
- **Names** of checks are text others choose. They appear only as JSON strings
  in the result, not in the read's messages.

**Transient failures are retried.** HTTP 500, 502, 503 or 504, and gh's
`error connecting to <host>`, are tried again; nothing else is, and no write is
ever retried. Two environment variables tune it (`forge.env` does not take them):

| Variable | Meaning | Default | Range |
|---|---|---|---|
| `FORGE_GH_READ_ATTEMPTS` | attempts per request | 3 | 1 to 5 |
| `FORGE_GH_RETRY_SLEEP` | seconds before the second attempt, doubled each time | 2 | 0 to 10 |

A value that is not a whole number in range is replaced by the default, or by
the upper limit when it is above it, and announced. One `get_checks` waits at
most 30 seconds in all; that bound is on the waiting, not on how long gh takes
over a request. When the attempts run out the error names the HTTP status (or
says gh could not connect) and the number of attempts made, and says that this
is a transient platform failure and not a check verdict.

A rate limit (HTTP 429, or a 403 that says so) is named as one: it is neither a
verdict nor a refused identity, and it is not retried. HTTP 401, and any other
403, is a [rejected identity](#a-rejected-identity-is-not-a-missing-one), except
on the workflow runs (see Replaced runs).

**Authority.** The read needs read access to the repository's pull requests,
checks and commit statuses (a classic token: the `repo` scope on a private
repository; a fine-grained token or a GitHub App: Pull requests, Checks and
Commit statuses, read). Optional: Actions, read (part of the classic `repo`
scope), used only to leave out replaced runs.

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

### list_proposals

List proposals, open or merged, each with its aggregate check verdict.

```sh
list_proposals --state open|merged [--merged-since YYYY-MM-DD] [--limit N] [--no-checks]
# --state         — REQUIRED: open (not yet merged or closed; drafts included) | merged
# --merged-since  — merged proposals only: merged on or after this calendar date (UTC)
# --limit         — at most N proposals (1–99999, default 100)
# --no-checks     — do not read check results; every checks is null

# Returns on stdout:
#   {"state":…,"truncated":true|false,
#    "proposals":[{"number":…,"title":…,"url":…,"merged_at":…,"updated_at":…,
#                  "head_ref":…,"is_cross_repository":true|false,"checks":…}]}
#   checks ∈ passing | failing | pending | none   (the get_checks aggregate rule);
#            null under --no-checks
#   truncated — the platform had more than --limit proposals to give, or may
#               have had (see the GitHub adapter below)
#   merged_at — a UTC timestamp (…T…Z) on every merged proposal; null on an open one
#   updated_at — a UTC timestamp, or null
# Exit: 0 success, 2 not supported, 64 usage, non-zero failure
```

This is a **read**. It needs authority to read proposals and, unless
`--no-checks`, their check results (on GitHub: commit statuses too — see the
adapter's `get_required_authority`). Like every read it fails in no-write mode:
a list nobody asked the platform for is no more fakeable than a verdict.

**Truncation is the port's answer, not the caller's guess.** An adapter asks the
platform for one more than `--limit` and reports `truncated` when it got it, so
"exactly N proposals exist" and "there were more" stay distinguishable. Where
the platform itself stops answering short of that (a search with a result
ceiling), a full ceiling's worth is reported `truncated`: an answer that may be
short is never reported complete.

**The aggregate verdict is computed once, by the port.** An adapter translates
its platform's per-check states into the per-check vocabulary of `get_checks`
(`passing | failing | pending | skipped`) and the port applies the aggregate
rule of `get_checks` to them. Only a check still queued or running is
`pending`; a state that ended any other way, or one the adapter does not
recognise, is `failing`. On GitHub a check that ended as `STARTUP_FAILURE`,
`ACTION_REQUIRED` or `STALE` is `failing`: none of them is a pass.

**The verdict is advisory: for showing, never for landing.** A platform may cap
the check results it returns per proposal in a list (GitHub's rollup does), so
a proposal with many checks can list as `passing` while a check past the cap
failed. `land_proposal` never reads it: the landing gate reads `get_checks` for
the one proposal it lands. On GitHub the list also counts
[replaced runs](#get_checks-on-github), so its verdict can differ from that of
`get_checks`.

**The port validates the adapter's answer.** A document that is not the shape
above — not exactly one JSON document, a non-boolean `truncated` or
`is_cross_repository`, a non-integer number, a merged proposal whose `merged_at`
is not a UTC timestamp, an open one whose `merged_at` is not null, more
proposals than `--limit`, a per-check verdict outside the vocabulary, check
results under `--no-checks` — is a failure (exit `1`), never a partial list.
A `--merged-since` that is not a calendar date (`2026-02-31`) is a usage error.

| Adapter | `list_proposals` |
|---|---|
| `github` | `gh pr list` with the pull requests' `statusCheckRollup` (left out under `--no-checks`), besides the `gh auth status` identity probe every operation makes; no other `gh` subcommand. `--merged-since` is the `merged:>=` search qualifier, and GitHub's search answers at most 1000 results: the adapter asks for no more, and reports a full 1000 as `truncated` unless `--limit` is below 1000 |
| `mock` | from the simulated platform's proposals; a test seeds them into the state file's `proposals` (with `merged_at`, `updated_at`, `is_cross_repository`, `checks`). Like every mock read it records the call in the state file |
| `azuredevops` | **declined (exit `2`)** — Azure DevOps reports check results per pull request rather than in a list, and has no merged-since filter, so no single read answers the operation |

### land_proposal

Land a proposal, or place it in the platform's merge queue.

```sh
land_proposal <id> --strategy squash|rebase [--enqueue]
# --strategy  — REQUIRED merge strategy
# --enqueue   — prefer the platform's native merge queue over an immediate land

# Returns on stdout:
#   {"id":…,"outcome":…,"strategy":…,"requested":…,"substituted":true|false}
#   outcome ∈ landed | enqueued | dry-run
#   requested ∈ land | enqueue   (the route the caller asked for)
# Exit: 0 success, 2 the platform declares no way to do this,
#       3 refused — the change is not landable, 64 usage, non-zero failure
```

`dry-run` is the no-write outcome: the intention is announced, nothing is
landed, and the exit is `0`. No-write is resolved **before** any capability
question, because an adapter with no identity correctly fail-closes every
capability to `false`, and reading that as "this platform supports no merge
strategy" would report exit `2` — the *not-supported* code — for a platform
that supports both.

This operation carries two gates, both at the port boundary: the **landing
gate** immediately below, and **capability gating** further down. Neither can
be skipped by a caller, and there is no override flag.

**This is the only sanctioned route onto a default branch**, so it is also a
permission-gated command: `home/settings.base.json` lists every spelling of
`port.sh land_proposal` under `permissions.ask`. `Bash(gh pr merge:*)` does not
match a port invocation, so without those entries routing merges through the
port would have quietly removed the prompt that guarded them.

**Who is allowed to call it (REQ-512).** Since AB#516 the only caller is
`scripts/forge/queue.sh`, the **integration queue**, which sits above this port
and gates the *prospective merged result* before invoking this operation.
This operation gates the proposal's **own head**, which is a claim about a base
that may have moved since — so it makes one landing safe, not many parallel
ones. `scripts/validate-config.sh` § *Integration queue: nothing lands outside
it* fails the build on any other call site — spelled with a path, with a
variable, or by sourcing this file and calling `land_proposal` bare — and the
same four permission spellings exist for `bash scripts/forge/queue.sh
integrate`, because the queue calls this function in-process and no `port.sh
land_proposal` command string is ever produced for the permission system to
match. The queue's **eligibility check mirrors the landing gate below** rather
than inventing a stricter bar: it refuses `changes_requested` and an unreadable
review, and accepts `none`/`pending`/`approved`, because this gate is the
platform truth and accepting what it will refuse only defers the refusal until
after a gate execution has been spent. The queue is documented in
`home/skills/drain/references/change-flow.md` § The integration queue; it is a
*caller*, not part of this contract, which is why it adds no operation here.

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

## Required adapter hooks

These are **not** CLI operations — no caller invokes them — but every adapter
must define them, because the port asks them questions it cannot answer itself.
They are listed here rather than left implicit for a concrete reason: the port
originally *probed* for `_adapter_is_nowrite` with `declare -F … &&`, so an
adapter that simply lacked it silently skipped the no-write branch and fell
back into the bug that branch exists to prevent. A missing obligation must fail
loudly, so the port now requires them (a failure, exit `1`, when absent —
whatever the adapter declares, since a hook cannot be declined) and the
conformance suite enumerates this list and asserts every adapter defines each
one.

<!-- adapter-hooks:begin -->

| Hook | Question it answers |
|---|---|
| `_adapter_is_nowrite` | Is this adapter in no-write mode right now? (A **rejected** identity is not no-write.) |
| `_adapter_enforcement_for_branch` | Does the platform enforce required status checks on *this* branch? Prints `true`/`false`. |

<!-- adapter-hooks:end -->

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

Only the second half of `auto_merge_on_green` is a platform answer: Azure DevOps
exposes no server-side toggle for auto-complete, so the first half is a
client-version probe of the installed `az`. The adapter says so rather than
dressing it up as metadata.

**Scope note.** Azure DevOps pull-request ids are *organisation-wide*, and
`az repos pr show` / `az repos pr policy list` accept only `--id` and `--org`
(verified against azure-cli 2.78.0 — they reject `--project`/`--repository`),
while completion is repo-scoped. Left alone, the port could read verdicts about
one pull request and land another. The adapter therefore resolves every id
through one scoped read that asserts `repository.name` and
`repository.project.name` against the configured coordinates and fails loudly on
a mismatch, and passes `--detect false` so `az` cannot silently adopt an
organisation inferred from the local git remote.

**`mock`** — the state file separates the *simulated platform* from the
*adapter*. Functions named `_mockapi_*` stand in for the remote service: they
apply the licence/visibility gating a real service applies, and may refuse a
resource. The `_adapter_*` half only calls those and derives, exactly as the
live adapters derive from `gh`/`az` answers. The licence rules therefore live in
the simulated service (the stand-in for the vendor's servers), never in the
capability logic. This is what makes the licence-dependent scenario provable:
two state files differing **only** in `account.plan` — or only in
`account.visibility` — produce different capability sets.

The simulated platform also **enforces what it declares**: when the account's
tier offers branch protection and required checks are configured, it refuses to
merge a proposal whose checks are failing or pending, exactly as a real service
would. A reference platform that advertised protection it did not apply would
hide the red-merge bug class the integration queue exists to catch.

Test knobs (reference adapter only): `FORGE_MOCK_STATE`,
`FORGE_MOCK_AUTH_CAPABILITY`, `FORGE_MOCK_NO_IDENTITY=1` (no credential at all)
and `FORGE_MOCK_IDENTITY_REJECTED=1` (a credential the platform refuses — a hard
failure, never no-write).

The simulated platform also models a branch **tip that moves when something
merges into it** (AB#516). Without that, "the gates ran against what will
actually merge" would be asserted against a constant: a result gated against a
base the queue had already left would be indistinguishable from a fresh one,
and the staleness check would be untestable. There is deliberately no
`branch_tip` **read** operation — it is not in this contract, and the queue
resolves a base tip through git (or through `FORGE_QUEUE_BASE_TIP`), never
through the port. Adding one would mean a contract entry and a conformance
test, not an adapter-private function nothing calls.

Known limitation: the state file is read-then-written without locking, so the
reference platform models licence gating, branch protection and a moving branch
tip but **not** concurrency. The integration queue holds its own lock around
its own state; rehearsing racing *landings* against this platform needs a lock
added here first.

## The landing gate

> Extends REQ-480: the default branch is protected from direct changes, and this
> port is the only sanctioned route by which a change lands on one.

Before landing anything, `land_proposal` reads the proposal, then its checks and
its reviews, and refuses to proceed when it is not landable.

**The two verdicts are gated separately**, because only one of them is something
a checks answer can speak to.

A verdict is **read** only from exactly one JSON document whose `verdict` is in
the operation's vocabulary (and a target branch only from exactly one
`get_proposal` document). An empty answer, two documents one after the other,
or a word outside the vocabulary is "could not be read" below — never a
verdict that matches no row and so blocks nothing.

### Review verdicts — never waived

| Condition | Outcome |
|---|---|
| reviews `changes_requested` | **refused, exit `3` — unconditionally** |
| reviews could not be read | **refused, exit `3` — unconditionally** |
| reviews `approved`, `pending` or `none` | not a blocker — the contract does not require an approval to land |

A review verdict is a **human decision**, and no machine answer waives it.
`required_checks_enforcement` describes *status checks*: GitHub's
`required_status_checks` says nothing whatsoever about
`required_pull_request_reviews`, and on most well-governed repositories a merge
with changes requested succeeds. Waiving a reviewer's veto on the strength of a
checks answer silently replaces a human decision with a machine one, and
announces a delegation that is false for reviews. If a platform's review
enforcement ever needs consulting, that is its own capability — not this one.

### Check verdicts — waivable only by the platform that will enforce them

| Condition | Outcome |
|---|---|
| checks `failing` or `pending` | refused, exit `3`, unless enforcement is declared for the target branch |
| checks could not be read | refused, exit `3`, unless enforcement is declared — an unreadable verdict is not a green one |
| checks `none` | refused, exit `3`, unless enforcement is declared |
| checks `passing` | proceeds to the capability gate |

`none` is a block, not a pass. It is what "no CI configured" looks like — and
equally what "CI has not started yet" looks like on a branch pushed seconds ago,
since GitHub maps no-checks-reported onto `none` for both. So it is waivable
only by a platform that will hold the merge until checks arrive, which is
exactly the enforcement question.

**The single exception is explicit delegation, and it covers checks only.**
When the platform declares enforcement **for the branch being landed onto**, the
platform is the authority on whether the checks permit the merge and will refuse
if they do not. The port announces, in full, that the change is not green on
checks and that it is handing the *checks* decision to the platform, then
proceeds.

### Enforcement is asked per branch

Enforcement is a property of a **branch**, not of a repository: a project can
protect `main` and leave `release/1.2` open. The gate therefore resolves the
proposal's **target branch** and asks about *that* branch, through the required
adapter hook `_adapter_enforcement_for_branch`. The `required_checks_enforcement`
*capability* still answers for the default branch, because a capability
declaration describes the repository — the two are different questions, and the
gate must not substitute one for the other.

If the proposal cannot be read at all, its target branch is unknown and the
landing is refused (exit `3`): nothing about its state is known, so nothing
about it is safe to assume.

There is deliberately **no override flag**. A silent bypass is how a red change
reaches a protected branch, and an override nobody can see is the same thing
with an extra step. A change that must land despite a red signal is a human
decision made through the platform, not a switch on this command.

Every branch above is covered in the conformance suite, and the reference
platform *enforces per branch* the protection it declares — so the delegation
path is tested against something that actually refuses rather than something
that merely claims it would.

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
   omit it deliberately, say why in `_adapter_declines_<operation>`, and accept
   the reserved exit `2` the port then answers. Never return 2 from an adapter
   function: the port reports it as a failure. An operation omitted without the
   declaration is a failure too.
3. Implement **every required adapter hook** (see that section). These are not
   optional and there is no graceful degradation: the port requires them and the
   conformance suite asserts them.
4. Resolve every capability key from the platform's own answers. A table keyed
   by vendor name is a review rejection.
5. Declare exactly one auth capability and a non-empty least-authority set.
6. Take authority from ambient identity only; never read a credential from
   configuration; never prompt. Resolve three identity states, not two — a
   rejected credential is a failure, not a no-write run.
7. Add the platform's required coordinates to `scripts/forge/load-config.sh` and
   to the configuration table above.
8. Run the conformance suite against it.

## Version history

| Version | Change |
|---|---|
| 1.3.1 | Clarification (AB#1065): no operation, argument or output shape changes. `get_checks` states that only a queued or running check is `pending`, and that a failed or partial read is a failure with no verdict. The `github` adapter now reads it over REST and retries transient platform failures. It reports a refused identity and a rate limit as what they are. It fails (exit `1`) on an id that is not a pull request number, such as a branch name or a URL, which it used to pass to `gh` and could answer with exit `0`; it also fails on a listing that does not hold still across its pages and on a commit with more than 1000 check suites. It lists checks that share a name apart, leaving out only a run that a newer run of the same workflow replaced (needs the optional Actions: read), and answers `failing` (not `pending`) for a check that ended as `stale` or `startup_failure`. |
| 1.3.0 | Adds the read operation `list_proposals` (AB#800): open or merged proposals with the port-computed, advisory aggregate check verdict (`--no-checks` leaves it out), and a port-carried `truncated` flag; the port validates the adapter's document as exactly one. Implemented by `github` and `mock`; `azuredevops` declines it. Exit `2` becomes the port's answer only: it carries the `forge-port: not supported on this platform (exit 2)` line, adapters decline through `_adapter_declines_<op>`, and an adapter's own exit 2 is reported as a failure. Only a declared decline gets exit 2: an operation or required hook simply missing is a failure (exit `1`). Adapters run with errexit in force: the port calls each as a plain statement in a subshell that sets `-e` and starts with no exit handler. A refused `list_proposals` document is named — the proposal and the field that failed. The landing gate reads exactly one `get_proposal` / `get_checks` / `get_reviews` document with a verdict in the vocabulary, else refuses as unreadable. <!-- DEFERRED: AB#812 — unrecorded-exit-change --> |
| 1.2.0 | Landing-gate review. Review verdicts are gated separately from check verdicts and are **never** waived by `required_checks_enforcement` (a human veto is not a machine-checks question); enforcement is resolved for the proposal's **target** branch via the new required adapter hook `_adapter_enforcement_for_branch`, not for the default branch; `checks: none` is a block waivable only by a platform that will hold the merge; the required adapter hooks are declared and conformance-enumerated. |
| 1.1.0 | Security review. Adds the landing gate (exit `3`) and the `dry-run` land outcome; makes the three-state identity resolution (`LIVE` / `NO-WRITE` / `REJECTED`) normative; states that `forge.env` is parsed rather than sourced and restricted to declared keys; requires the port-invocation permission entries. |
| 1.0.0 | Initial contract: six delivery-surface operations plus capability and auth declaration; github / azuredevops / mock adapters; GitLab specified and deferred. |
