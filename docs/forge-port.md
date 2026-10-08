# Forge Port Interface

Contract-Version: 1.3.0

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
- Read operations (`get_proposal`, `get_queue_entry`, `get_checks`,
  `get_reviews`) **fail** — they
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
#   {"id":…,"title":…,"source_branch":…,"target_branch":…,"state":…,"url":…,
#    "head_sha":…}        head_sha OPTIONAL: present only when the platform
#                         reports the proposal's head commit
#   state ∈ draft | open | merged | closed
# Exit: 0 success, 2 not supported, non-zero failure (including "no such proposal")
```

`head_sha` is how a caller binds "the commit that merged" to "the commit that
was gated". When present it must be a non-empty string — the port rejects
anything else (exit `1`) rather than pass it through. `github` reports
`headRefOid`; `mock` reports its record's head; `azuredevops` does not report
one.

The vocabulary is closed: an adapter never reports any other state. In
particular there is **no "enqueued" state** — a proposal handed to a native merge
queue reads `open` on every supported code host until it actually merges, so
queue membership is not a proposal state. It is read through `get_queue_entry`.
(Until 1.3.0 the reference adapter reported a mock-only `enqueued` here, which
no real platform does; it now reports only the four states above.)

### get_queue_entry

Read a proposal's standing in the platform's **native merge queue**, together
with the proposal facts a caller needs to attribute that standing, in **one**
platform read.

```sh
get_queue_entry <id>

# Returns on stdout exactly one JSON object:
#   {"id":…,               the id the PLATFORM reports (never the request echoed)
#    "state":…,            draft | open | merged | closed  (as get_proposal)
#    "target_branch":…,    the branch it is proposed onto, from the same read
#    "head_sha":…,         the commit at the proposal's head, from the same read
#    "viewer":…,           the identity this read was made as
#    "queue_state":…,      queued | unmergeable | armed | not_queued
#    "entry":       {"enqueued_at":…|null, "enqueuer":…|null} | null,
#    "auto_merge":  {"enabled_at":…|null,  "enabled_by":…|null} | null}
#
#   queue_state:
#     queued       — the platform holds an entry for it in its native queue
#     unmergeable  — it has an entry, but the platform reports that entry as
#                    unable to merge (it will not merge from there)
#     armed        — no entry yet, but auto-merge is armed: the platform will
#                    place it in the queue once its checks pass
#     not_queued   — neither (never queued, removed, or already merged — the
#                    `state` field says which)
#   entry is an object exactly when queue_state is queued|unmergeable;
#   auto_merge is an object whenever queue_state is armed, and null when it is
#   not_queued. Timestamps are ISO-8601 UTC; enqueuer/enabled_by are logins.
# Exit: 0 success, 2 not supported, non-zero failure (including "no such
#       proposal" and an answer the platform gave in no recognisable shape)
```

**One read, not two.** State, base, head and queue standing come from the same
platform answer, so a caller never combines a queue answer from one moment with
a proposal state from another (a retarget or a merge in between would otherwise
be misattributed).

**Support is declared by implementing the operation.** An adapter whose
platform has no per-proposal queue read omits `_adapter_get_queue_entry`, and
the port answers the reserved exit `2` — a declaration, not a guess. The port
asks for the adapter **before** checking arguments, so `2` is the answer on such
a platform however the operation is called.

**The port validates every answer** and fails (exit `1`), never passes through:
output that is not exactly one JSON document (empty, or a second document
appended); an `id` other than the one asked about; any field missing or outside
its vocabulary; or an inconsistent combination (e.g. `queued` with no `entry`).

| Adapter | Resolves it from |
|---|---|
| `github` | one GraphQL query: `viewer{login}` and `repository.pullRequest(number:){number state isDraft baseRefName headRefOid mergeQueueEntry{state enqueuedAt enqueuer{login}} autoMergeRequest{enabledAt enabledBy{login}}}`. A `mergeQueueEntry` whose `MergeQueueEntryState` is `UNMERGEABLE` is `unmergeable`, any other entry is `queued`; no entry but an `autoMergeRequest` is `armed` (`gh pr merge --auto` on a PR whose checks have not passed arms auto-merge instead of entering the queue). A GraphQL error, a missing pull request, a `PullRequestState` outside `OPEN`/`CLOSED`/`MERGED`, or a `mergeQueueEntry`/`autoMergeRequest` that is neither an object nor null is a failure. Every field was verified against GitHub's published schema (`docs.github.com/public/fpt/schema.docs.graphql`). |
| `azuredevops` | not supported — exit `2` (no per-proposal native-queue read is implemented) |
| `mock` | one snapshot of the simulated platform's proposal record: its queue entry (with `enqueuer`/`enqueued_at`, set by an enqueue) and its auto-merge request; the reading identity is `FORGE_MOCK_VIEWER` (default `mock-operator`) |

#### How the integration queue uses it (AB#634)

Its one caller is the integration queue (`scripts/forge/queue.sh`). The queue
never records a platform answer as **its own delivery** unless the answer is
bound to the land the queue made. "Bound" is defined once, and applies to every
`merged` and every `enqueued` it credits after a land that did not report
success.

**The gated commit.** When the gate runs, the queue resolves each change's
source branch to a commit (the built-in builder; an overridden builder must also
set `FORGE_QUEUE_SOURCE_SHA`, or integrate refuses to start) and records it on
the entry. That commit — not a later re-read of the proposal's head — is what
every rule below compares with.

**Before the land** (every mode), the proposal is re-read (`get_proposal`) and
nothing is written if it is not `open`, if it now targets another base, or if
its `head_sha` is not the gated commit. If it is already `merged`, the ejection
says that it **is merged on the platform, but not as this queue's land**
(`platform_live: true`). A platform that reports no `head_sha` is landed as
before, but its result can never be credited after an interruption.

In `native-batched` mode the queue also reads `get_queue_entry` before the land:

- `unreadable` — the change is **not landed this run**: it stays queued, the
  reason is recorded on the entry (`queue.sh status` shows it as `deferred`), and
  integrate stops with exit `1` so it can be retried.
- `unsupported` (exit `2`) — the change is enqueued, and the queue announces that
  an interruption could not be attributed and would be ejected.
- `queued`, `armed` or `unmergeable` — the platform already holds it. It is
  ejected without being landed or enqueued again, as `platform_live: true`,
  unless it is bound (below) to this queue's **own** earlier enqueue from a
  killed run, in which case it is recorded `enqueued`.
- `not_queued` — its `viewer` is the identity the land runs as.

**`merged` is credited only when** the land reached the platform (the port's
exit was not `2`, `3`, `64` or `65`), the proposal is `merged` **into the gated
base** and **at the gated commit**. A merge that fails any of these — merged
elsewhere, at another commit, after a land the port refused before writing, or
on a platform that reports no head — is ejected as `platform_live: true`
("merged on the platform, but not as this queue's land").

**`enqueued` is credited only when**, in one `get_queue_entry` answer:

1. the land reached the platform (as above);
2. the proposal is `open`, targets the gated base, and its `head_sha` is the
   gated commit;
3. it is `queued` — or `armed`, recorded as "auto-merge armed, awaiting queue";
   `unmergeable` is ejected (it will not merge from there);
4. the entry's `enqueuer` (or the auto-merge request's `enabled_by`) is the
   pre-land `viewer`. Logins are compared with one trailing `[bot]` removed on
   both sides, because GitHub reports an App/Actions identity as
   `github-actions[bot]` (viewer) but `github-actions` (Actor) — nothing else is
   normalised;
5. `enqueued_at` (or `enabled_at`) is at or after the land's start, written to
   the queue's state file **before** the platform call.

**Clock skew** fails closed. The start is the queue host's clock; the entry's
time is the platform's. A host clock running *ahead* of the platform by more
than the time the enqueue takes makes rule 5 fail — the change is ejected as
live, never wrongly credited. No tolerance is applied: any tolerance would
credit an entry the same identity made in the seconds *before* this land.

Every other answer ejects the change, naming the rule that failed. An ejection
after a land that reached the platform is `platform_live: true` with a tail
specific to the cause (in its queue unattributed; UNMERGEABLE in its queue;
merged elsewhere; request possibly still in flight; result unknown), because
the request may still take effect.

**Killed runs.** Before the platform call the queue writes a **land-attempt
marker** into the entry, inside its writer lock: route (`land` or `enqueue`),
gated base, gated tip, gated commit, start, and — for `enqueue` — the pre-land
identity and read (`not_queued` with an identity, or `unsupported` without
one; a `land` marker carries neither). If the whole integrate process is killed,
the next run validates **every** marker first — fields and that consistency —
and stops with nothing changed (printing the proposal id and recovery steps) if
any is unusable, or if it has no platform identity. It then settles each marked
entry with the rules above: a bound `merged` or `enqueued` is recorded. The entry
goes back through the full gate only when the platform shows no trace of the
land: for `land`, the proposal is `open` on the gated base; for `enqueue`, the
bound read is `not_queued` (open, gated base, gated commit, no entry, no
auto-merge). A re-gated enqueue keeps the earlier attempt's identity and start,
so if that enqueue reaches the platform's queue later, the next pre-land read
recognises it as the queue's own. Anything else is ejected.

**Scope limit — the `land` route never reads the native queue.** In
`harness-batched` or `serialized` mode the queue lands directly and reconciles
only through `get_proposal`. On a platform whose branch nonetheless routes a
direct merge into its merge queue, an interrupted land that became an enqueue
is not recognised as one: in the same run it is ejected as live (in flight);
after a killed run it is re-gated and landed again, and whatever that second
land reports is what is recorded (the reference platform refuses it, and it is
ejected as live).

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
loudly, so the port now requires them (exit `2` when absent) and the conformance
suite enumerates this list and asserts every adapter defines each one.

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
`FORGE_MOCK_AUTH_CAPABILITY`, `FORGE_MOCK_NO_IDENTITY=1` (no credential at all),
`FORGE_MOCK_IDENTITY_REJECTED=1` (a credential the platform refuses — a hard
failure, never no-write), `FORGE_MOCK_LAND_FAIL_AFTER_MERGE=1` (the platform
completes the merge *or the enqueue*, then the land exits non-zero — an
interrupted land), `FORGE_MOCK_QUEUE_ENTRY_UNREADABLE` (the queue-entry read
fails: `1` always, `queued` only for a proposal that has an entry, `first` only
for the first read against the state file), `FORGE_MOCK_ENQUEUE_ARMS=1` (an
enqueue arms auto-merge instead of entering the queue, as `gh pr merge --auto`
does before checks pass) and `FORGE_MOCK_VIEWER` (the identity the simulated
platform sees calling it; default `mock-operator`).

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
   omit it deliberately and accept the reserved exit `2`.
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
| 1.3.0 | Adds `get_queue_entry`: native-merge-queue standing (`queued` \| `unmergeable` \| `armed` \| `not_queued`) read in one platform answer together with the proposal's `state`, `target_branch`, `head_sha`, the reading `viewer`, the queue `entry` (`enqueued_at`, `enqueuer`) and any `auto_merge` request (`enabled_at`, `enabled_by`) — because a queued proposal reads `open`, and an answer can only be attributed to a land when all of these come from the same read. The port validates the answer's shape, its single-document form and its id. Support is declared by implementing it (exit `2` otherwise; `azuredevops` does not). Adds an optional `head_sha` to `get_proposal`, validated by the port when present. States that `get_proposal`'s state vocabulary is closed — the reference adapter no longer reports its former mock-only `enqueued` state. |
| 1.2.0 | Landing-gate review. Review verdicts are gated separately from check verdicts and are **never** waived by `required_checks_enforcement` (a human veto is not a machine-checks question); enforcement is resolved for the proposal's **target** branch via the new required adapter hook `_adapter_enforcement_for_branch`, not for the default branch; `checks: none` is a block waivable only by a platform that will hold the merge; the required adapter hooks are declared and conformance-enumerated. |
| 1.1.0 | Security review. Adds the landing gate (exit `3`) and the `dry-run` land outcome; makes the three-state identity resolution (`LIVE` / `NO-WRITE` / `REJECTED`) normative; states that `forge.env` is parsed rather than sourced and restricted to declared keys; requires the port-invocation permission entries. |
| 1.0.0 | Initial contract: six delivery-surface operations plus capability and auth declaration; github / azuredevops / mock adapters; GitLab specified and deferred. |
