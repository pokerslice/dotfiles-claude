# Board Port — normative interface contract

A platform-neutral contract for work-item operations. Agents call the port, never
a vendor API directly; the port dispatches to the active platform's adapter.

This document is **normative**. It is the single source of truth for which
operations exist, what each one takes, what it returns, and which outcomes it may
report. The adapter-conformance suite (`tests/harness/port-conformance.bats`)
**enumerates the operations from this document**, not from a list of its own, so
declaring an operation here and implementing it nowhere fails immediately. The
static checks in `scripts/validate-config.sh` bind this document to the
dispatcher and to the adapters on disk.

Satisfies REQ-509 (normative port contract + conformance suite) and carries the
adapter clauses of REQ-524 (authority resolved at runtime from ambient identity).

## Contract version

Contract version: 1.2.0

The version is a property of *this document*: the operation set, the argument
shapes, the outcome vocabulary and the configuration contract below. A change to
any of them is a change to the version.

- **Patch** — wording, examples, clarification that changes no obligation.
- **Minor** — an operation added, or an obligation relaxed, in a way that leaves
  every conforming adapter still conforming.
- **Major** — an operation removed or renamed, an argument shape changed, or an
  outcome's meaning changed. Every adapter must be revisited.

Each adapter declares the contract version it was written against (see
[Adapter declaration](#adapter-declaration)); the conformance suite fails an
adapter whose declared major version differs from this document's.

## Platform selection

The environment variable `BOARD_PLATFORM` selects the adapter:

```sh
BOARD_PLATFORM=azuredevops  # default
```

Adapters live at `scripts/boards/<platform>.sh`. The dispatcher
(`scripts/boards/port.sh`) sources the selected adapter and delegates all
operations to it. Selecting a platform with no adapter fails closed (exit `65`),
naming the platforms that do have one. `BOARD_PLATFORM` is a platform name, never
a path, and only a file carrying a `# @port-adapter:` marker is an adapter (see
§ Configuration contract, `board.env` format).

**Requires bash.** `port.sh` (and every adapter) uses `BASH_SOURCE` and other
bashisms throughout, so it must be sourced or executed from bash — `source
scripts/boards/port.sh` under zsh or dash exits 64 with an actionable "port.sh
requires bash" message rather than a confusing internals error.

**No platform-specific board access may exist outside `scripts/boards/`.** A
caller that reaches `az boards`, `dev.azure.com`, or `gh issue` directly has
bypassed the port and re-introduced the per-platform special-casing the port
exists to prevent. `validate-config.sh` scans for this.

## Supported platforms

| Platform | Adapter | Status |
|---|---|---|
| `azuredevops` | `scripts/boards/azuredevops.sh` | supported (default) |
| `github` | `scripts/boards/github.sh` | supported |
| `mock` | `scripts/boards/mock.sh` | reference adapter — offline, file-backed, no credentials |
| `jira` | *(none)* | **specified, not implemented** — see `docs/board-setup/jira.md` |

The absence of a JIRA adapter is not the absence of a JIRA specification. Its
board-structure mapping and setup definition exist and are complete enough to
build the adapter from; only the adapter is missing.

The `mock` adapter is the reference target of the conformance suite. It is the
one adapter whose state the suite can inspect directly, so it is where
"success implies the operation was performed" is verified by observation rather
than by trust.

A fresh mock board is provisioned with every item-type and state role of the
resolved process profile (the closed role set of the board-structure
declaration; a profile naming any of them with a control character is refused
before any board is touched). A board an older mock provisioned (one file
holding exactly one JSON object with all of the pre-AB#738 vocabulary but not
the later roles) is upgraded additively the first time the port reads it: the
missing types and states are appended, one stderr line names them, and nothing
else in the file changes. A read makes one attempt at the board lock and never
waits; if it cannot take it, or in no-write mode, the upgrade is used in
memory and the file is left alone (retried on the next read). A board missing
part of the older vocabulary is treated as deliberately deficient and is
never upgraded, so the readiness check can still name what it lacks.

---

## Outcome vocabulary

Every port operation reports exactly one outcome, as a process exit status.
This vocabulary is pinned; an adapter may not invent codes or reuse these for
other meanings.

| Exit | Outcome | Meaning |
|---|---|---|
| `0` | **PERFORMED** | The operation was carried out, or (for reads) the answer on stdout is the board's answer. An empty result is a PERFORMED read, not a failure. |
| `1` | **DECLINED** | The operation was deliberately not carried out for a declared, expected reason — the target does not exist, a claim is already held, or the run is in announced no-write mode. The caller may proceed. |
| `2` | **UNSUPPORTED** | *Reserved.* This platform cannot express this operation. Not an error, not a success: the caller decides whether to proceed without it. Never returned for any other reason. |
| `3` | **FAILED** | A genuine failure — rejected identity, server error, malformed input, a write the platform refused. The caller must not treat the board as updated. |
| `64` | **USAGE** | The port itself was invoked wrongly (`EX_USAGE`): no command, unknown command, wrong shell. |
| `65` | **CONFIG** (`EX_DATAERR`) | `board.env` was refused, missing or incomplete, or `BOARD_PLATFORM` is not a shipped adapter. Emitted by the dispatcher before any adapter runs; never a skip. |

Scripts that **source** `port.sh` inherit `65` on a configuration failure,
because `port.sh` exits the shell it runs in: `scripts/boards/check-board-readiness.sh`,
`scripts/board-audit.sh` and `scripts/detect-candidates.sh` exit `65`, not the
code their own `if ! source …` branch names, when `board.env` is the problem.

Three obligations follow from the table and are asserted by the conformance
suite:

1. **An adapter must never report PERFORMED without performing the operation.**
   Returning `0` with an empty result *and* a message saying the platform cannot
   do this is the specific violation this clause exists to forbid: that is
   UNSUPPORTED, and it must exit `2`.
2. **UNSUPPORTED is distinguishable from FAILED.** A caller must be able to tell
   "this board cannot do that" from "that went wrong" without parsing prose.
3. **DECLINED is not FAILED.** A missing work item is skipped and logged; a
   release does not fail because one item was deleted.

### Not-implemented is UNSUPPORTED

An adapter that omits an operation's `_adapter_<operation>` function entirely
gets the dispatcher's standard diagnostic and exit `2`:

```
Error: Adapter <platform> does not implement _adapter_<operation>
```

This is the intended way to decline an operation a platform cannot express. It
is a first-class outcome, not a bug — but it is also the *only* way: an adapter
may not stub the function out and return `0`.

### Failure-vocabulary declaration

`azuredevops.sh` and `github.sh` predate this contract and return `2` for
genuine failures as well as for not-implemented, so on those two adapters
FAILED and UNSUPPORTED are not yet distinguishable. That is a declared,
bounded deviation, not a silent one: every adapter declares
`@failure-vocabulary` as either

- `strict` — FAILED is `3`, UNSUPPORTED is `2`, as the table above requires; or
- `legacy-exit2` — transitional; FAILED collapses onto `2`.

`validate-config.sh` permits `legacy-exit2` only for the two adapters that
predate contract 1.0.0 and fails any new adapter that declares it. The
conformance suite runs the full outcome assertions against `strict` adapters and
reports an explicit, named skip for the collapsed assertion on `legacy-exit2`
ones — a visible gap rather than a quiet pass. See
[Known deviations](#known-deviations).

---

## Authority (REQ-524)

How an adapter obtains authority is part of this contract, not an implementation
detail of any one adapter. Adapters act on a trust boundary: they write the
system of record for requirements, delivery and release evidence.

### Normative clauses

1. **Configuration carries coordinates, never credentials.** `board.env`, every
   committed example and every template names the platform, organisation,
   project and item identifiers. It never contains, and never needs to contain,
   a token, key or password. It states where authority comes from instead.
2. **Authority is resolved at runtime from the invoking actor's ambient
   identity.** A person authenticates through a platform-native sign-in session;
   automation authenticates through a per-repository federated workload identity
   where the platform supports federation. The reference implementation is
   `azuredevops.sh`'s `_resolve_auth`.
3. **Ambient identity outranks a stored credential.** Where both exist, the
   ambient identity is used.
4. **A fallback credential is announced.** Only where federation does not exist
   may an adapter fall back to a scoped, expiring credential supplied by the
   environment, and the run must report both that it is on a fallback credential
   and that the credential carries a rotation obligation.
5. **No identity fails safe, and says so.** With no identity at all the run
   completes without error, performs no writes, reports every intended write as
   an intention, and names the no-write mode and the absence of identity as its
   reason. The board is unchanged.
6. **Resolution never becomes a prompt.** No credential prompt is presented, the
   run never waits for input, and no shared or borrowed identity is used.
7. **A rejected identity is a reported failure, never a silent skip.** An
   expired, revoked or insufficiently-authorised identity produces a FAILED
   outcome that names the rejection, states which identity was used, and says
   how to restore it. It must not degrade into the no-write mode of clause 5 —
   that conflation is precisely the 2026-09 incident this clause exists for.
8. **Every adapter declares its authority class and its least authority.** See
   below. An adapter that takes authority from configuration, that prompts, or
   that declares no capability, is rejected by the conformance suite.

### Adapter declaration

The declaration mechanism is a **required comment header block** in the adapter
source. It is machine-readable, it cannot change the adapter's runtime
behaviour, and it is readable by `scripts/boards/contract.sh` without sourcing
(and therefore without executing) the adapter:

```sh
# @port-adapter: <platform>
# @port-contract: <version this adapter was written against>
# @auth-capability: federated | user-session | token-fallback
# @auth-least-authority: <the least set of platform permissions its operations require>
# @auth-fallback-var: <the ONE environment variable its announced fallback reads> | none
# @failure-vocabulary: strict | legacy-exit2
```

`@auth-fallback-var` is what makes clause 1 checkable. Configuration carries no
credentials, so the only place a credential may come from is the environment,
and an adapter may read exactly one such variable — the one it declares. The
conformance suite reads every adapter's source and fails any credential-shaped
variable it consults that is not its declared fallback; `none` means the adapter
reads no credential at all.

`@port-adapter` is also what *identifies* a file as an adapter: the conformance
suite and `validate-config.sh` discover adapters by this marker, so a platform
added later is checked without being enumerated by hand anywhere. A file in
`scripts/boards/` without the marker (`port.sh`, `load-config.sh`,
`contract.sh`, …) is not an adapter and is not checked as one.

Query it with:

```sh
source scripts/boards/contract.sh
board_adapter_declaration github auth-capability     # -> user-session
board_adapter_declaration github auth-least-authority
```

`@auth-capability` takes exactly one of REQ-524's three values. The enum was
**not** extended for the offline reference adapter: `mock`'s ambient identity is
the invoking OS user, and its "no identity available" state is "the invoking user
cannot write the state path", which is a genuine `user-session` — a fourth
`none`/`offline` value would have described the platform rather than the class of
authority, which is what the enum is for.

**`@auth-capability` names the PRIMARY path; `@auth-fallback-var` carries the
rotation obligation. The two are not alternatives.** An adapter that resolves a
federated identity first and a long-lived credential second is `federated` *and*
has a credential to rotate, and reading the rotation obligation off the
capability alone gets that exactly backwards: it exempts the one adapter in this
repo that actually holds a rotatable secret. So the obligation is keyed on the
fallback variable, not the capability —

> **an adapter whose `@auth-fallback-var` is anything other than `none` needs a
> credential-rotation runbook, whatever its declared capability.**

`token-fallback` says something narrower and still useful: that the platform has
*no* federated or session path at all, so the credential is not a fallback but
the only way in.

### Per-adapter authority

The table between the anchors is machine-readable:
`board_authority_row <platform>` returns a platform's row, and the conformance
suite requires the **Rotation obligation** cell of any adapter with a fallback
credential to state one. Checking the document as a whole is not enough — the
word "rotation" appears in several places here, and a rule satisfied by any of
them would pass while this table said nothing.

<!-- contract:authority:begin -->

| Adapter | Capability | Ambient identity | Fallback | Rotation obligation | Least authority |
|---|---|---|---|---|---|
| `azuredevops` | `federated` | AAD access token from the invoking `az` session or the CI workload identity (`az account get-access-token`) | `AZURE_DEVOPS_EXT_PAT`, scoped and expiring | **Yes.** The `azuredevops` fallback PAT is long-lived, expires, and carries a rotation obligation: it must be scoped to Work Items (read & write), given the shortest workable expiry, rotated on that schedule, and removed entirely once federation covers every caller. An expired one is what silently broke write-back in 2026-09. | Work Items read & write on the configured project. No repository, build, release or service-connection scope. |
| `github` | `user-session` | the `gh` CLI's logged-in session; under GitHub Actions that is the workflow's own per-repository token, so automation needs no stored secret either | none | None — nothing stored to rotate. | Issues read & write and Projects v2 read & write on the configured repository and project. No admin, no org-wide write, no packages. |
| `mock` | `user-session` | the invoking OS user's write access to the state file | none | None — nothing stored to rotate. | Write access to `$MOCK_BOARD_STATE` (default `.claude/mock-board.json`) and nothing else. It makes no network call. |

<!-- contract:authority:end -->

With no identity, every adapter enters announced no-write mode: it prints a
`DRY-RUN` line per intended write, exits `0`, and mutates nothing. `BOARD_DRY_RUN=1`
forces that mode explicitly on the `github` and `mock` adapters. **Known exception:**
`azuredevops` does **not** read `BOARD_DRY_RUN` at all — its writes enter no-write
mode only when no credential is available, so `BOARD_DRY_RUN=1` does not suppress an
`azuredevops` write when a credential is present (pre-existing; tracked as AB#688).
Do not rely on `BOARD_DRY_RUN=1` to make an `azuredevops` run non-mutating.

No-write mode gates **writes only**. A read needs an identity but no write
authority, so `get_item`, `get_relations` and `get_comments` never gate on
`BOARD_DRY_RUN`: with a usable identity they return the board's real answer even
under `BOARD_DRY_RUN=1`. A read that genuinely cannot be performed — no usable
identity at all — is **FAILED** (see the [outcome vocabulary](#outcome-vocabulary)),
with a stderr message naming the cause; it is never a stub or empty document with
exit `0`, because that is indistinguishable from "the board has nothing". On the two
live adapters, which declare `@failure-vocabulary: legacy-exit2`, that FAILED outcome
is exit **`2`** (not `3`); see [Failure-vocabulary declaration](#failure-vocabulary-declaration).
A work-item id that is not a plain non-negative integer is likewise FAILED (exit
`2`) before any request is made.

Reads outside those three are not yet covered by this rule. On the live adapters
`query_ready`, `query_stale_claims` and `list_items` still announce a dry-run and
return an empty result in no-write mode, and `azuredevops`'s `query` does the same
when it has no credential. `github`'s `query` is different: it is always
UNSUPPORTED (exit `2`, WIQL has no GitHub equivalent), never a dry-run empty.
Bringing the list/query reads under the same rule is tracked separately.

---

## Operation set

Every adapter must answer every operation below, either by performing its
declared behaviour or by reporting UNSUPPORTED. The dispatcher exposes each one
as a shell function of the same name and delegates to `_adapter_<name>`.

The table between the anchors below is the **machine-readable enumeration** that
the conformance suite and `validate-config.sh` parse. Every row must have a
matching `### <operation>` section, and the set must equal the dispatcher's
`_PORT_PUBLIC_FNS`.

<!-- contract:operations:begin -->

| Operation | Arguments | Output on stdout | PERFORMED means |
|---|---|---|---|
| `create_item` | `<type> <title> [--field k=v ...] [--parent <id>] [--description-html <s>]` | the new work-item id | an item of that type exists on the board with that title |
| `update_item` | `<id> [--state <s>] [--field k=v ...]` | *(none)* | the item's state and/or fields hold the supplied values |
| `link_items` | `<from_id> <to_id> <link_type>` | *(none)* | the relationship exists on the board |
| `query_ready` | `[filter ...]` | newline-separated work-item ids | the list is the board's current ready set (empty is a valid answer) |
| `claim_item` | `<id> [owner]` | *(none)* | the item is now held by `owner` and by no one else |
| `query_stale_claims` | `[minutes]` | newline-separated work-item ids | the list is the board's current stale set (empty is a valid answer) |
| `query` | `<wiql>` | JSON result set | the query ran on the board and the result is its answer |
| `get_item` | `<id>` | JSON object for the item | the object is the board's current record |
| `get_relations` | `<id>` | JSON array of relations | the array is the board's current relation set |
| `list_items` | `<wit> [state]` | JSON array of `{id,title,state}` | the array is the board's current item set for that type |
| `delete_item` | `<id> [--destroy]` | *(none)* | the item is retired (reversibly) or destroyed (irreversibly) |
| `add_comment` | `<id> <text>` | *(none)* | the comment is on the item's discussion |
| `get_comments` | `<id>` | JSON array of `{text,author,date}` | the array is the item's discussion comments, comment text sanitized |
| `remove_tag` | `<id> <tag>` | *(none)* | the tag is no longer on the item, and every other tag still is |
| `unlink_items` | `<from_id> <to_id> <link_type>` | *(none)* | the named relationship no longer exists, and every other one still does |

<!-- contract:operations:end -->

Fifteen operations: the eleven named when this contract was commissioned, plus
`add_comment` (the adapter-defect fixes, AB#517), its read mirror `get_comments`
(AB#628), and the two removals `remove_tag` and `unlink_items` (AB#989, contract
1.1.0). The set is not "eleven plus special cases" — it is fifteen, and the
conformance suite makes no distinction between them.

### create_item

Create a new work item.

```sh
create_item <type> <title> [--field k=v ...] [--parent <id>] [--description-html <s>]
# type     — work item type (Story, Requirement, ...), as named by the platform's
#            process profile (scripts/boards/*-process.json)
# title    — the item's title
# --field  — repeatable key=value pairs for additional fields
# --parent — create the item as a child of this item
#
# stdout: the new work-item id
# 0 PERFORMED · 2 UNSUPPORTED · 3 FAILED
```

An adapter may accept further platform-specific options (GitHub's `--label`,
for example). Portable callers must not depend on them, and an unrecognised
option is FAILED, not silently ignored.

A type the board does not host is FAILED, not DECLINED: the board is not
provisioned for the workflow, and `scripts/boards/check-board-readiness.sh`
exists to say so before a drain finds out mid-flight.

#### Component default (AB#665)

A **delivery item** is stamped with this board's component. A delivery item is
one of the process profile's `workItemTypes.story`, `.feature` or `.epic`
(`WIT_STORY` / `WIT_FEATURE` / `WIT_EPIC`). The type is matched
case-insensitively, as AzDO accepts it. Before this, an item from a bare
`create_item` had no component, and `scripts/drain/check-batch-belongs.sh`
fails closed on an unset component, so the drain could never pick it up.

- **What is stamped.** The field `fields.targetComponentId` (default profile:
  `Custom.targetComponentID`) is set to `AZDO_COMPONENT`, and a Related link to
  the Component item `AZDO_COMPONENT_ID` is added. On `azuredevops` both go in
  the **same create request**, so an item never ends up with one and not the
  other.
- **An explicit `--field` wins.** If the caller passes the component field
  under its **resolved field name**, no default is added. The resolved names
  are the profile values of `fields.targetComponentId` and
  `fields.componentId` (`FIELD_TARGET_COMPONENT_ID` / `FIELD_COMPONENT_ID`;
  in the default profile both are `Custom.targetComponentID`), and the key is
  matched case-insensitively. The profile's logical key names
  (`targetComponentId`, `componentId`) are not field names and are not
  recognised as `--field` keys. If that value is a foreign component or empty, the Related
  link is left out too, so an item is never linked to a component its own
  field disowns. If the value names this board's component, the link is kept.
- **Never stamped:** Component (no self-link), Requirement, and Requirement
  Delivery. An RD gets its component from `record_verification`.
- **A wrong `AZDO_COMPONENT_ID` now fails the create** on `azuredevops`
  (FAILED; exit 2 on that `legacy-exit2` adapter). This is deliberate: fail
  loudly rather than create an item that cannot be drained.
  - A **non-numeric** value is a configuration error. Every operation refuses
    it before any request, because the id is spliced into relation URLs.
  - A **numeric id with no such item** is refused by AzDO, since the relation
    target does not exist. Whatever error status AzDO returns, including a 404,
    the create reports FAILED: a create that produced no item, or answered
    without a work-item id, is never a DECLINED skip. This mapping is checked
    against stubbed transport; the exact status a live board returns has not
    been observed.
- **`mock`** follows the same rules, but only when `AZDO_COMPONENT` is
  configured (opt-in; see the configuration table). Without it, the mock does
  not stamp. The mock board hosts the Component type (it is provisioned with
  every item type and state the process profile declares), but when the
  configured component item is not on the board, the item gets the field and
  a named WARN, and no link to the missing item.
- **`github`** does not stamp. The repository (`GITHUB_REPO`) *is* the
  component, so membership comes from where the issue lives. The profile also
  maps `targetComponentId` onto the shared `Verification` field, which a
  component value would overwrite.

In DRY-RUN, `azuredevops` and `mock` print the default field and the link they
would add.

### update_item

Update fields or state on an existing work item.

```sh
update_item <id> [--state <s>] [--field k=v ...]
# --state — new state value (e.g. InDevelopment)
# --field — repeatable key=value pairs
#
# 0 PERFORMED · 1 DECLINED (item not found) · 2 UNSUPPORTED · 3 FAILED
```

### link_items

Create a relationship between two work items.

```sh
link_items <from_id> <to_id> <link_type>
# link_type — a type from the table below, matched ignoring case
#
# 0 PERFORMED · 1 DECLINED (either end not found) · 2 UNSUPPORTED · 3 FAILED
```

The table between the anchors is machine-readable, and it is the one place the
link types are declared. `tests/harness/board-port-links.bats` reads it and, for
every adapter carrying the `@port-adapter` marker, requires each type to create
exactly that link, or, where the last column names the platform, to report
UNSUPPORTED and write nothing. The live adapters are run against
request-recording stubs there, never a real board.

<!-- contract:link-types:begin -->

| Link type | Meaning | UNSUPPORTED on |
|---|---|---|
| `Parent` | from is the parent of to | *(none)* |
| `Child` | from is a child of to: the same link as `Parent` with the ends swapped | *(none)* |
| `Related` | bidirectional | *(none)* |
| `Satisfies` | from (a Story) satisfies to (a Requirement) | `azuredevops` |
| `Predecessor` | from must land before to | *(none)* |
| `Successor` | from must land after to: the same link as `Predecessor` with the ends swapped | *(none)* |

<!-- contract:link-types:end -->

An unknown `link_type` is FAILED — the caller asked for a relationship the
contract does not define.

**`Satisfies` per platform.** Azure DevOps has no Satisfies relation type (the
relation types API of this project's organisation, read 2026-12-28, lists none).

- **`azuredevops`** reports UNSUPPORTED before any request, and in no-write mode
  too. It never writes another link in its place. The convention there is a
  `Related` link from the Story to the Requirement, which the **caller** asks
  for by name (`link_items <story> <requirement> Related`). That this is what a
  Related link between the two means is a convention; nothing on the board
  enforces it. The adapter is `legacy-exit2`, so UNSUPPORTED and FAILED are both
  exit `2` there, and only stderr tells them apart: an `UNSUPPORTED:` line for
  the first, an `Error:` or `ERROR:` line for the second.
- **`github`** appends the reference to the Story's `Satisfies` Project field,
  so `GH_FIELD_SATISFIES_ID` must be configured there. When it cannot read what
  the field holds, the call is FAILED and the field is not written. It is read by
  its name, so the same goes when the field with that id is not a text field
  named `Satisfies`. `get_relations` has only the name to go by and does not
  notice a rename: it then answers without the `Satisfies` relations (from
  GitHub's schema, not verified on a live Project). Best-effort: when two runners
  add a reference to one Story at the same time, one of the two can be lost.
- **`mock`** stores the relation under its own name.

**`Predecessor` and `Successor` (AB#1135, contract 1.2.0)** record the order in
which two items must land. As with `Parent`, the type says what `from_id` is to
`to_id`: `link_items 4 5 Predecessor` means that 4 lands first, and it is the
link that `link_items 5 4 Successor` names.

**Nothing acts on these links yet.** Until AB#1137 lands, the **Dependencies**
section of a Story stays the only thing the drain reads, and `/refine` does not
write these links. <!-- DEFERRED: AB#1137 -->

A link from an item to itself, or one that would close a circle directly or
through other items, is FAILED and nothing is written. A self-link is refused
before any request, in no-write mode too. An id that is not a plain integer is
FAILED the same way. No-write mode does not look for a circle. On `azuredevops`
the refusal of a circle is the platform's, see below.

When the write itself fails, by a timeout or a server error for example, the call
is FAILED too, but on `azuredevops` and `github` the link may be there all the
same: read the relations again before retrying. `github` treats an answer that
does not name the changed issue as such a failure.

- **`azuredevops`** writes `System.LinkTypes.Dependency-Forward` on `from_id`
  for `Predecessor` and `System.LinkTypes.Dependency-Reverse` for `Successor`
  (names and direction from the relation types API of this project's
  organisation, read 2026-12-28). The adapter does not look for a circle: it
  relies on Azure DevOps to refuse one, and reports a refusal as FAILED.
  Microsoft documents for this link type that "an error appears when you attempt
  to create circular relationships"
  ([link type reference](https://learn.microsoft.com/en-us/azure/devops/boards/queries/link-type-reference?view=azure-devops)).
  Not verified on a live board: that the REST API gives that error too, with
  which status, and for a circle through how many items.
- **`github`** uses issue dependencies: the issue that lands later is "blocked
  by" the earlier one (GraphQL `addBlockedBy`, `removeBlockedBy`, `blockedBy`
  and `blocking`, as in
  [GitHub's public schema](https://docs.github.com/public/fpt/schema.docs.graphql)).
  GitHub's documentation does not say whether it refuses a circle, so before it
  writes, the adapter follows the order back from the earlier issue, through what
  each issue is blocked by, one read per issue. The call is FAILED and nothing is
  written when more than 200 issues come before it, or when one of those lists,
  or that of the later issue, is not whole: malformed, shorter than its
  `totalCount`, or with a `null` for an issue. So an issue with a hidden blocker
  cannot be given another one through this adapter, and neither it nor an issue
  that comes after it can be made to come before another one. For a link that is
  already there nothing is followed: the call is PERFORMED when the lists of both
  ends are whole, and FAILED when either is not. Best-effort: a link that another
  runner adds between the reads and the write is not seen. Checked against stubs,
  never on a live repository. Not verified: how GitHub answers a blocker that the
  token may not see. One that it left out of the list and of the count would go
  unnoticed.
- **`mock`** looks for a circle in the stored relations, under the board lock.

**Idempotent on `azuredevops` and `mock` (AB#665).** If the identical relation
is already on the board, `link_items` writes nothing, prints a note on stderr,
and returns PERFORMED. PERFORMED means "the relationship exists", and it does.
This matters because `create_item` now adds the component link itself, so a
caller that applies the same link afterwards (`/refine`) must not fail. AzDO
would otherwise reject the duplicate relation.

- **`azuredevops`** first reads the source item's relations (the `get_relations`
  path). It matches on the same relation type and the same target id. `Parent`
  is read and written as `System.LinkTypes.Hierarchy-Forward` and `Child` as
  `System.LinkTypes.Hierarchy-Reverse`, both on `from_id`; Azure DevOps keeps
  the other end, so `Child(a,b)` finds a link made as `Parent(b,a)`. The URL
  match ignores case, because AzDO answers with `workItems` and the project
  GUID. Both ids must be plain integers; anything else is FAILED (exit 2)
  before any request. How the pre-read's answer is treated:
  - **Not found** (404): DECLINED, nothing written.
  - **FAILED (exit 2), nothing written:** any other read error (401, 5xx,
    transport), and any answer that is not exactly one work-item JSON object
    whose `relations` is an array or absent. That covers an empty or
    whitespace-only body, non-JSON, several JSON documents, a top-level
    `null`, array or string, and a string-typed `relations`. `get_relations`
    applies the same rule and reports FAILED rather than a relation set.
    `link_items` also refuses relations it cannot search, one that is not an
    object for example.
  - **Read as "no relations" (`[]`), so the link IS written:** a work-item object
    with no `relations` key (`{}`) or with `"relations": null`. This is the safe
    direction: at worst it writes a link that already exists, and AzDO's own
    duplicate rejection then makes the call FAILED. It never wrongly reports
    PERFORMED.

  `Predecessor` and `Successor` are read and matched the same way, through their
  own two relation types.
- **`mock`** treats Related as symmetric, and treats `Parent(a,b)` and
  `Child(b,a)` as the same link, and `Predecessor(a,b)` and `Successor(b,a)`.
  It matches `link_type` ignoring case, as the
  live adapters do and as `unlink_items` does, and stores the canonical
  spelling.
- **`github`** is not idempotent: a repeated Related adds another cross-reference
  comment. A repeated Satisfies, though, is already deduplicated, and a repeated
  Predecessor or Successor writes nothing (it can be FAILED, see above).
  Both ids must be plain integers for every link type; anything else is FAILED
  before any request. A `to_id` that does not exist is not noticed for `Satisfies`
  and `Related`, and a `Related` from an issue that does not exist is FAILED, not
  DECLINED.

### query_ready

Query for Stories ready to be claimed by an agent.

```sh
query_ready [filter ...]
# filter — optional key=value filters (e.g. Component=dotfiles-claude)
#
# stdout: newline-separated work-item ids, each a Story that is
#           - in the ready state, and
#           - carrying the readiness marker, and
#           - linked to an approved Requirement
#         in backlog order (below)
# 0 PERFORMED (empty list is valid) · 2 UNSUPPORTED · 3 FAILED
```

**Order (AB#988).** The list is the order the drain works in. The rule is the
process profile's optional `fields.rank` field, ascending, then the id; an item
with no rank comes after every ranked one. That placement is an explicit rule
in the adapter, never the platform's ordering of empty values. A profile with
no `fields.rank` gets id order, and the adapter prints one `NOTE` line on stderr
saying so. A board where no ready Story carries a rank also gets id order,
with no `NOTE`: every Story is unranked, so the id decides. Rank the backlog,
or "highest priority" means "lowest id". Per platform:

- **`azuredevops`** — `fields.rank` is `Microsoft.VSTS.Common.StackRank` in the
  shipped profile. The WIQL keeps `ORDER BY [<rank>] ASC, [System.Id] ASC`, but
  that clause does not decide the result: the adapter re-sorts the returned ids
  by the rule above, and that re-sort is the order printed. Ranks are read in
  one batched request (`POST wit/workitemsbatch`) per 200 ids, never one
  request per item. A rank read that does not return every ready item is
  FAILED, never a partial list. So is every other failure of that read: an HTTP
  error of any status (a 404 included, which `classify_http_status` otherwise
  reports as a skip), a malformed batch answer, an invalid `fields.rank` name,
  or a WIQL answer that is not exactly one JSON document whose `workItems` is
  an array. This adapter declares `@failure-vocabulary: legacy-exit2`, so
  FAILED is exit `2` here (not `3`), with nothing on stdout. A 404 on the WIQL
  request itself still exits `1`, as it did before AB#988.
- **`mock`** — the rank is the item's value for the `fields.rank` field. A
  number or a decimal numeral is a rank; an absent, empty or non-numeric value
  (a numeral with a trailing newline included) is unranked.
- **`github`** — no rank. `github-process.json` declares no `fields.rank`, and
  the order is the adapter's own, unchanged: the Project's `Priority` number
  field ascending (an item with no `Priority` sorts as 9999), ties in the
  Project's item order.

`fields.size` and `fields.value` are recorded for `/refine` and `/retro`; no
adapter orders by them. Nor does any adapter order by work-item kind: the
secondary order "Bugs > Features > Chores > Docs" that `board-ops.md` once
listed was never implemented (`query_ready` returns only Stories) and is
retired. Ties on rank go to the lower id.

### claim_item

Claim a work item for processing, so two runners cannot pick the same one.

```sh
claim_item <id> [owner]
# owner — claiming actor identifier; defaults to the adapter's runner identity
#
# 0 PERFORMED (claimed) · 1 DECLINED (already claimed, or not in the ready state)
# 2 UNSUPPORTED · 3 FAILED
```

The adapter must make the claim as atomic as its platform allows, and must
document where that falls short. **Atomicity is a property of the whole
compare-and-set — read, claimability test, write — not of the write at the end
of it.** An adapter that serialises only its write still lets two runners read
"unclaimed", both decide they have won, and both report PERFORMED.

- **Azure DevOps** — a conditional PATCH that fails if the item has left the
  ready state or is already assigned.
- **GitHub** — best-effort (REQ-337): GitHub has no conditional write, so the
  adapter verifies the state, then flips and assigns. Correct for a single
  runner, small race window for a few; fleet-scale atomicity needs an external
  transactional lock, and the function is structured for one to be swapped in.
- **mock** — atomic: a board lock (a directory made with `mkdir` on the state
  path, whose owner is decided by an exclusive create of a `claim` file inside it
  — `mkdir` alone is not exclusive on every platform, e.g. uutils coreutils,
  AB#774 — with pid-and-age stale takeover) is held across the read, the test and the write,
  and the write itself is a rename so a reader never sees a half-written board.
  Both halves are load bearing, and the reference adapter is where that is
  demonstrated — the conformance suite races two claims on one item and
  requires exactly one PERFORMED.

**Owner identity (Azure DevOps).** `owner` is written to `System.AssignedTo`,
which Azure DevOps identity-validates server-side, so it must be a resolvable
platform identity (a project member's email/UPN or display name) — **not** an
arbitrary runner id such as `orchestrator-1` or a hostname. A non-identity owner
is rejected by the platform and surfaced as an explicit diagnostic naming the
identity requirement. Attribution for non-identity runner ids is recorded
separately in the item's history, which carries no such restriction.

### query_stale_claims

Find Stories whose claim has gone stale — stuck in the in-progress state beyond a
threshold — so abandoned work can be reclaimed.

```sh
query_stale_claims [minutes]
# minutes — staleness threshold, default 60
#
# stdout: newline-separated work-item ids
# 0 PERFORMED (empty list is valid) · 2 UNSUPPORTED · 3 FAILED
```

Reclamation is `update_item <id> --state <ready state>`, which returns the Story
to the ready pool.

### query

Execute a free-form query in the platform's own query language (WIQL on Azure
DevOps). Read-only.

```sh
query <wiql>
#
# stdout: the platform's JSON result set
# 0 PERFORMED · 2 UNSUPPORTED · 3 FAILED
```

This is the one operation that is deliberately *not* platform-neutral, and the
one most platforms cannot express. **A platform with no free-form query language
must return UNSUPPORTED.** Returning an empty result set with exit `0` is the
violation named in obligation 1 above: the caller cannot distinguish "nothing
matched" from "this board cannot be queried that way", and silently treats the
board as empty. Portable callers use `query_ready`, `list_items`, `get_item` and
`get_relations` instead.

### get_item

Fetch a single work item with its fields. Read-only.

```sh
get_item <id>
#
# stdout: a JSON object — the board's record for the item
# 0 PERFORMED · 1 DECLINED (not found) · 2 UNSUPPORTED · 3 FAILED
```

### get_relations

Fetch an item's relations. Read-only.

```sh
get_relations <id>
#
# stdout: a JSON array of relations
# 0 PERFORMED · 1 DECLINED (not found) · 2 UNSUPPORTED · 3 FAILED
```

**The shape differs per platform**, and so does what a type describes: the item
asked about, or the other one. AB#804 records that for `Parent`. For an order
link, after `link_items 4 5 Predecessor` (4 lands first):

| Platform | `get_relations 4` | `get_relations 5` | The type or `rel` says |
|---|---|---|---|
| `azuredevops` | `{"rel":"System.LinkTypes.Dependency-Forward","url":"…/5"}` | `{"rel":"System.LinkTypes.Dependency-Reverse","url":"…/4"}` | what the **other** item is: `-Reverse` points at an item that lands first |
| `github` | `{"type":"Successor","number":5}` | `{"type":"Predecessor","number":4}` | what the **other** issue is: `Predecessor` names an issue that lands first |
| `mock` | `{"type":"Predecessor","id":5}` | `{"type":"Successor","id":4}` | what the item **asked about** is: `Successor` names an item that lands first |

On `github` the parent, the sub-issues and the order links are the issue's own;
only `Satisfies` needs the issue to be in the configured Project. A parent or
sub-issue in another repository is left out, only the first 50 sub-issues are
read, and a `Related` cross-reference, being a comment, is not answered. An order
link to an issue in another repository, or one that GitHub answers as `null`, has
`"number": null`, and so has one extra entry when a list holds fewer issues than
its `totalCount`. Such an entry means "there is an order link here that cannot be
resolved", never "none". An answer without the issue or without its order lists
is FAILED, and so is one that holds the issue but comes with an error. That
GitHub answers `null` for an issue the token may not see is not verified on a
live repository.

### list_items

Enumerate existing items of a type, optionally filtered by state. Read-only.
This is the platform-neutral way to read the board for plan-matching; use it
rather than `query`.

```sh
list_items <wit> [state]
#
# stdout: a JSON array of {id, title, state}
# 0 PERFORMED (empty array is valid) · 2 UNSUPPORTED · 3 FAILED
```

### delete_item

Retire an item the plan dropped. **Guarded**: destructive operations are not
reachable by accident. The default is a reversible retire; `--destroy` is
permanent and callers must confirm before invoking it.

```sh
delete_item <id> [--destroy]
# default    — reversible retire:
#              AzDO   → soft-delete to the recycle bin (~30-day restore)
#              GitHub → close the issue + archive its Project v2 item
#              mock   → mark retired; the record stays in the state file
# --destroy  — permanent, irreversible
#
# 0 PERFORMED · 1 DECLINED (not found) · 2 UNSUPPORTED · 3 FAILED
```

Retire semantics differ per platform by necessity (GitHub has no recycle bin),
but every default is reversible and every `--destroy` is permanent.

### add_comment

Add a discussion comment to a work item — for recording a decision (for example a
supersession) without reaching for platform-specific API access.

```sh
add_comment <id> <text>
#
# 0 PERFORMED · 1 DECLINED (not found) · 2 UNSUPPORTED · 3 FAILED
```

- **Azure DevOps** — the work-item comments REST API
  (`api-version=7.1-preview.3`); text passes through `jq --arg`, so quotes and
  newlines round-trip.
- **GitHub** — `gh issue comment`.
- **mock** — appended to the item's `comments` array.

### get_comments

Read a work item's discussion comments — the read mirror of `add_comment`, so a
caller can retrieve them through the port instead of platform-specific API
access. For example, the drain's review-copy check and `/retro` read the
`Independent review (round N)` comments this way: untrusted copies of the
drain's local review record, never its source.

```sh
get_comments <id>
# -> JSON array of {text, author, date} on stdout
#
# 0 PERFORMED · 1 DECLINED (not found) · 2 UNSUPPORTED · 3 FAILED
```

Comment text is board-controlled and therefore **untrusted**: each `text` is run
through `sanitize_untrusted_text` before it is returned. `author` and `date` are
`null` where the platform does not supply them.

- **Azure DevOps** — the work-item comments REST API (`api-version=7.1-preview.3`).
- **GitHub** — `gh issue view --json comments`.
- **mock** — read from the item's `comments` array.

### remove_tag

Remove one tag from a work item and leave every other tag as it was (AB#989).
The mirror of setting `--field Tags=…` on create or update, for the case where a
caller must take one tag off without knowing or rewriting the rest — for
example, the readiness marker.

```sh
remove_tag <id> <tag>
# tag — one tag name, matched ignoring ASCII case
#
# 0 PERFORMED (removed) · 1 DECLINED (the tag is not on the item, or the item
#   is not found) · 2 UNSUPPORTED · 3 FAILED
```

A tag that is not on the item is DECLINED, and nothing is written. A `<tag>`
that is not one tag name — empty, containing `,` or `;` (the separators of a
tag list), a control character, or leading or trailing whitespace — is FAILED
before any request. So is a `<tag>` that is not already terminal-inert, because
an adapter echoes an accepted tag as it is: one that `sanitize_untrusted_text`
would rewrite (C0 or C1 controls, DEL, NEL, U+2028/U+2029, a run of
whitespace), or one carrying an invisible or bidi formatting character
(U+061C, U+200B–U+200F, U+202A–U+202E, U+2066–U+2069). The check is on bytes,
whatever the caller's locale. Every message shows the tag as one JSON string
(`"agent-ready"`, with a `"` or `\` in it escaped), so a quote inside the tag
cannot end it early and make the rest of the line read as the adapter's own
words; a refused tag is shown the same way, with the characters above
replaced by `?`. A link type `unlink_items` does not know is shown in the same
form. `<id>` is a plain integer; leading zeros are ignored (`09` names item 9),
on `unlink_items` too.

- **Azure DevOps** — reads the item with its revision, splits `System.Tags` on
  `;`, drops every tag equal to `<tag>` ignoring ASCII case, and writes the rest
  in one PATCH: `test /rev`, `replace /fields/System.Tags`, and a
  `System.History` entry naming the runner (the tag name in it is
  HTML-escaped: `System.History` is an HTML field). If the item changed after
  it was read, the `test` fails the write: FAILED (exit `2` on this
  `legacy-exit2` adapter), and the concurrent change is not overwritten. A
  transport or server error on the write is FAILED too, but then whether the
  write landed is unknown, and the diagnostic says so. A read that is not
  one work item with an integer `rev` and a string (or absent) `System.Tags` is
  FAILED, with nothing written. With no credential it announces a `DRY-RUN`
  and exits `0`.
- **GitHub** — removes the label (`gh issue edit --remove-label`) under the
  spelling the issue carries. GitHub caps an issue at 100 labels, so one read
  is the whole set. Best-effort, like every write on this adapter: GitHub has
  no conditional write. `gh` parses the `--remove-label` value as one CSV
  record, so a `<tag>` containing `"` is FAILED before any call, as `,` is. A
  missing issue is DECLINED (GitHub's `NOT_FOUND`); an answer that succeeds
  but carries no issue object is FAILED, never "not found".
- **mock** — removes the tag from the item's `tags` array under the board
  lock.

### unlink_items

Remove one relationship between two work items: the mirror of `link_items`
(AB#989). The same `<from_id> <to_id> <link_type>` names the same link, and no
other link between the two items is touched.

```sh
unlink_items <from_id> <to_id> <link_type>
# link_type — Parent      (from is parent of to)
#             Related     (bidirectional)
#             Predecessor (from lands before to)
#             Successor   (from lands after to)
#             matched ignoring case
#
# 0 PERFORMED (removed) · 1 DECLINED (no such link, or an end not found)
# 2 UNSUPPORTED · 3 FAILED
```

Any other `link_type` (`Child`, `Satisfies`, …) is FAILED: unlinking it is not
part of the contract. A link made as `Child(a,b)` is the link `Parent(b,a)`, so
remove it as `unlink_items <b> <a> Parent`. An order link can be named from
either end: `Predecessor(a,b)` and `Successor(b,a)` remove the same link. A link
that does not exist is DECLINED, and nothing is written.

| Platform | `Parent` | `Related` | `Predecessor`, `Successor` |
|---|---|---|---|
| `azuredevops` | supported | supported | supported |
| `github` | supported (sub-issue removal) | **UNSUPPORTED** (exit `2`) | supported (issue dependency removal) |
| `mock` | supported | supported | supported |

GitHub's `Related` UNSUPPORTED falls under the registered `legacy-exit2`
deviation (see *Known deviations*): on that adapter FAILED is exit `2`
too, so the exit code alone does not tell "the platform cannot" from "the call
failed". Only stderr does — an `UNSUPPORTED:` line for the first, `ERROR:` for
the second. A caller that cannot read stderr treats every non-zero exit as
"not removed".

- **Azure DevOps** — reads `from_id`'s relations with its revision, finds the
  relation whose `rel` is the type (`System.LinkTypes.Hierarchy-Forward`,
  `System.LinkTypes.Related`, or for `Predecessor` and `Successor`
  `System.LinkTypes.Dependency-Forward` and `-Reverse`) and whose target is
  `to_id` (matched as `link_items` matches it), and removes it in one PATCH: `test /rev`,
  `remove /relations/<index>`, and a `System.History` entry. Azure DevOps keeps
  the reverse end itself, so both ends go. A stale revision is FAILED (exit `2`)
  and nothing is overwritten. A read that is not one work item with an integer
  `rev` and a relation array (or none) is FAILED, with nothing written. Ids
  must be plain integers. Every relation that matches is removed, highest
  index first. The `System.History` entry carries only the two ids, the
  canonical type name and the runner. With no credential it announces a
  `DRY-RUN`.
- **GitHub** — `Parent` removes the native sub-issue relation (`removeSubIssue`)
  when `from_id` is the parent of `to_id`. `Predecessor` and `Successor` remove
  the issue dependency (`removeBlockedBy`) when the later issue is blocked by the
  earlier one. The parent, or the earlier issue, is looked for in the repository
  that GitHub says the other issue is in, so a rename does not hide a link.
  `Related`
  is UNSUPPORTED: `link_items` records it as a cross-reference comment, and a
  comment is not a link that can be removed. The caller decides whether to
  proceed without it. An answer that succeeds but carries no issue object is
  FAILED, never "no link". When the later issue's list is not whole (what that
  means is under `link_items`), an order link that is not in it is FAILED too,
  and one that is in it is removed. After a failed write, or one that GitHub's
  answer does not confirm, read the relations again: its outcome is unknown.
- **mock** — removes the relation under the board lock. Related is symmetric,
  `Parent(a,b)` is the same link as `Child(b,a)`, and `Predecessor(a,b)` as
  `Successor(b,a)`, as in `link_items`.

---

## Configuration contract

Each platform requires the configuration below in `board.env` (resolved by
`scripts/boards/load-config.sh` from `$BOARD_CONFIG`, the repo root, or the
current directory; missing config fails closed). **Every key below is a
coordinate. None of them is a credential**, and `validate-config.sh` fails any
committed config, example or template that carries credential-shaped material.

### `board.env` format (AB#742)

`load-config.sh` parses `board.env` as data, line by line, and never sources it.
Reading the file never executes anything in it: a `$(…)`, a backtick or a
`; cmd` in a branch's `board.env` is refused before any variable is set. The
values still mean something to the code that uses them, so the two values that
select code or a write target are also constrained (below). The file is still
security-relevant, and reviewed as such.

- **Bytes.** A file containing a NUL or any control byte other than TAB, LF and
  a CR at the end of a line is refused.
- **Lines.** Blank lines and `# comments` are ignored. Every other line is
  `KEY=VALUE`, optionally prefixed `export `, `declare -x ` or `readonly `.
  **The prefixes are accepted but ignored**: the variable is assigned as a plain
  shell variable, never exported or made read-only.
  <!-- DEFERRED: AB#756 --> Giving `export` its shell meaning (and sharing one
  parser with `forge.env`) is AB#756.
- **Keys.** `KEY` must be one of the keys in the table below, `BOARD_PLATFORM`,
  `AZDO_READY_TAG` (the readiness tag `query_ready` keys on), `BOARD_DRY_RUN`,
  or `OPERATOR_ID` (the drain's claim owner). Any other key is refused. A
  credential-shaped key (`*_TOKEN`, `*_PAT`, `*_SECRET`, `*_PASSWORD`,
  `*_API_KEY`) is refused as a credential. `BOARD_PROFILE`, `BOARD_CONFIG`,
  `RUNNER_ID`, `STALE_CLAIM_THRESHOLD_MINUTES` and `MOCK_LOCK_STALE_SECONDS` are
  environment variables, and the refusal says so.
- **Values** are taken literally. Nothing is expanded or unescaped.
  - `'single-quoted'`: anything except a single quote.
  - `"double-quoted"`: no `$`, `\` or backtick.
  - Unquoted: runs to the first whitespace-then-`#`. It may not contain
    whitespace, a quote, or `$ \ | & < > ( )`, and may not have a `~` at its
    start or after a colon.
  - After a closing quote, only whitespace and a `# comment` may follow.
    `"x"#c` is refused because the shell reads it as `x#c`.
  - A value containing `$(`, a backtick or `;` is refused however it is
    quoted. Only the value is scanned, so a `;` in a trailing comment is fine.
- **Values that select code or a write target.**
  - `BOARD_PLATFORM` must be a platform name (`[a-z0-9][a-z0-9_-]*`), never a
    path. `port.sh` and `record-verification.sh` re-check the final value,
    including one from the environment or `--platform`. It must name a shipped
    adapter: a regular file directly in `scripts/boards/` carrying a matching
    `# @port-adapter:` marker.
  - `MOCK_BOARD_STATE` set in the file must be a relative path, with no `..`
    component and no symlink along it. It is resolved against the `board.env`'s
    directory. Export it in the environment for any other location. This
    confines only the **`board.env` spelling** of the path.
    <!-- DEFERRED: AB#759 --> `mock.sh`'s own write path (its temporary file
    name, the default `.claude/mock-board.json`, and how it treats symlinks when
    it writes) is AB#759.
- **Refusals.** Every refusal returns `65`, names the file and line, and sets
  nothing. `port.sh` and `record-verification.sh` exit `65` for every load
  failure: a refused file, a missing file, or a missing required key. Exit `1` is
  DECLINED in the outcome vocabulary, and a configuration failure is never a skip.
- **Precedence.** A variable already set (non-empty) in the shell wins over the
  file for every accepted key. The file fills in the rest. This is an
  **intentional deviation**: before AB#742 the file overrode the operator for
  `AZDO_READY_TAG`, `AZDO_DISABLE_AAD`, `MOCK_BOARD_STATE`, `BOARD_DRY_RUN` and
  `OPERATOR_ID`. "Set" includes unexported shell variables, so
  `BOARD_PLATFORM=x; source scripts/boards/port.sh` still works. As a result,
  re-sourcing `load-config.sh` in the same shell with a different
  `BOARD_CONFIG` keeps the values the first load assigned. Load a second board
  in a new process.
- **`OPERATOR_ID` is now environment-first** inside the loader. The drain's
  board-ops reference still describes reading it "from `board.env`, else the
  environment". <!-- DEFERRED: AB#757 --> A single accessor for skills, so that
  nothing reads or sources `board.env` directly, is AB#757.
  <!-- DEFERRED: AB#754 --> Whether the file may set `AZDO_DISABLE_AAD` or
  `BOARD_DRY_RUN` at all is AB#754. <!-- DEFERRED: AB#755 --> A value charset for
  keys that reach WIQL/JSON (`AZDO_COMPONENT`, `AZDO_READY_TAG`) is AB#755.

Each value refusal covers a spelling the shell would have read differently from
its literal text (expanded, unescaped, joined, or partly run as a command), or a
path the loader will not guess about. The loader stops and names the line rather
than assign a different string than the file appears to hold.

The table between the anchors is machine-readable: the conformance suite builds
its fixture configuration from it, and `validate-config.sh` checks it against
`load-config.sh`'s own required-variable list.

<!-- contract:config:begin -->

| Platform | Required keys | Optional keys |
|---|---|---|
| `azuredevops` | `AZDO_ORG`, `AZDO_PROJECT`, `AZDO_COMPONENT`, `AZDO_COMPONENT_ID` | `AZDO_DISABLE_AAD` |
| `github` | `GITHUB_OWNER`, `GITHUB_REPO`, `GITHUB_PROJECT_ID` | `GITHUB_PROJECT_NUMBER`, `GH_FIELD_STATE_ID`, `GH_FIELD_PRIORITY_ID`, `GH_FIELD_SATISFIES_ID`, `GH_FIELD_VERIFICATION_ID` |
| `mock` | *(none)* | `MOCK_BOARD_STATE`, `AZDO_COMPONENT`, `AZDO_COMPONENT_ID` |

<!-- contract:config:end -->

`BOARD_PLATFORM` is required for every platform and so is not repeated per row.

Environment knobs that apply to every adapter:

| Variable | Effect |
|---|---|
| `BOARD_PLATFORM` | selects the adapter (default `azuredevops`) |
| `BOARD_CONFIG` | explicit path to `board.env` |
| `BOARD_DRY_RUN=1` | forces announced no-write mode on `github` and `mock` (writes only; `get_item` / `get_relations` / `get_comments` still read the real board). **Not honoured by `azuredevops`** (AB#688) |
| `BOARD_PROFILE` | explicit path to a process profile JSON (environment variable, not a board.env key) |
| `RUNNER_ID` | attribution for claims where the platform allows a non-identity string |

## Board structure

An adapter that speaks a platform's API is only half of portability; the other
half is the board providing the item types, states, fields and readiness marker
the workflow needs. That requirement is declared platform-neutrally in
`scripts/boards/board-structure.schema.json`, each platform maps onto it in its
process profile, and `scripts/boards/check-board-readiness.sh` reports what a
board is missing. See `docs/board-setup/` for per-platform provisioning.

## Per-project process profile

The item types, states, fields and readiness marker a project uses are declared
in a **process profile** JSON, so the agent docs and the drain reference states
by role (ready state, done state) rather than hard-coding one board's names. A
project on a **different process** — different WIT names, a different field, a
different state model — overrides the shipped default without touching code.

**Resolution order** (first hit wins):

1. `$BOARD_PROFILE` — an explicit path to a process-profile JSON, if set.
2. `board-process.json` at the git repo root — the per-project override.
3. `scripts/boards/default-process.json` — the shipped default for this project,
   which also serves as the schema/template to copy when writing a custom
   profile.

To adopt a custom process, copy `scripts/boards/default-process.json` to
`board-process.json` at your project root (or point the `BOARD_PROFILE`
environment variable — not a board.env key — at it) and
edit the WIT/field/state names to match your board.

---

## Error handling and resilience

Adapters that speak HTTP classify status codes as follows (the
`classify_http_status` pattern in the Azure DevOps adapter):

| Status | Outcome |
|---|---|
| 200, 201, 204 | PERFORMED |
| 404 | DECLINED (not found) |
| 401, 403 | FAILED — rejected identity; names the identity and the remedy (REQ-524 clause 7) |
| 5xx | FAILED |
| other | FAILED |

**404 is DECLINED, not FAILED.** Missing work items are logged and skipped; a
release does not fail because a single item was deleted.

**401/403 is FAILED, never no-write.** A rejected identity must not be mapped
onto the no-write mode a *missing* identity produces. The two look similar from
inside an adapter and are opposites from outside it: one is a legitimate
credential-free run, the other is a silent loss of write-back.

---

## Known deviations

Observed non-conformance in the adapters this contract was written around.
These are documented, not waived: the conformance suite reports them, each
carries a tracked work item, and none of them is permitted in a new adapter.

The table between the anchors is machine-readable: `validate-config.sh` parses
it (gating on parseability, not on content) so a broken anchor or a mangled
row fails CI rather than silently documenting nothing. It is human and CI
documentation, not a runtime gate — no caller consults it to decide whether to
proceed. `scripts/detect-candidates.sh`'s AB#526 postmortem is why: its
refusal used to be one upfront call to `board_deviation_registered`, keyed to
this table, and fixing the github adapter's registered defect silently deleted
the row the guard depended on and disabled it for every platform without
anyone touching the caller. Runtime refusal now lives at each call site,
checking the adapter's actual exit code — the thing this table describes,
not the table itself.

<!-- contract:deviations:begin -->

| Adapter | Operation | Contract requires | Observed | Disposition |
|---|---|---|---|---|
| `azuredevops`, `github` | all | FAILED is `3` | FAILED collapses onto `2`, so FAILED and UNSUPPORTED are indistinguishable | Declared `@failure-vocabulary: legacy-exit2`. Permitted only for these two by `validate-config.sh`; a new adapter declaring it fails the gate. |

<!-- contract:deviations:end -->

A row whose **Operation** cell names a specific operation marks that operation
as not trustworthy on that platform, and `board_deviation_registered` reports
it. A row whose Operation cell is `all` or `*(auth)*` is a cross-cutting
caveat — `all` here means "this applies across the adapter", not "every
operation is broken" — and is deliberately **not** matched by the lookup, so
registering the exit-code collapse does not stop every caller on both adapters.

---

## Adding a platform

1. Create `scripts/boards/<platform>.sh` with the declaration header block from
   [Adapter declaration](#adapter-declaration). The `@port-adapter` marker is
   what enrolls it in every check below — nothing else enumerates adapters.
2. Implement `_adapter_<operation>` for every operation in the table above, or
   omit the function to report UNSUPPORTED. Never stub one out to return `0`.
   A link type the platform cannot express is UNSUPPORTED too: name the platform
   in the last column of the [link_items](#link_items) table.
3. Follow the outcome vocabulary. Declare `@failure-vocabulary: strict`;
   `legacy-exit2` is closed to new adapters.
4. Resolve authority per the [Authority](#authority-req-524) clauses, and
   degrade to announced no-write when there is no identity.
5. Add the platform's required configuration to the configuration-contract table
   above and to `load-config.sh`; they are checked against each other.
6. Add a process profile (`scripts/boards/<platform>-process.json`) that
   validates against `board-structure.schema.json`, and a setup definition at
   `docs/board-setup/<platform>.md`. `validate-config.sh` requires both for
   every supported platform.
7. Run the conformance suite against it:

   ```sh
   BOARD_CONFORMANCE_ADAPTER=<platform> bats tests/harness/port-conformance.bats
   ```

## Running the conformance suite

The reference run gates every pull request — CI's `bats tests/harness/` picks it
up, and it needs no credentials and no network:

```sh
bats tests/harness/port-conformance.bats                       # mock, the default
BOARD_CONFORMANCE_ADAPTER=mock bats tests/harness/port-conformance.bats
```

The live lane runs the same suite against a real board and is **skipped by
default**. It mutates the board it points at, so point it at a scratch project:

```sh
PORT_CONFORMANCE_LIVE=1 BOARD_CONFORMANCE_ADAPTER=azuredevops \
  BOARD_CONFIG=/path/to/scratch-board.env bats tests/harness/port-conformance.bats

PORT_CONFORMANCE_LIVE=1 BOARD_CONFORMANCE_ADAPTER=github \
  BOARD_CONFIG=/path/to/scratch-board.env bats tests/harness/port-conformance.bats
```

The declaration and authority assertions run against **every** adapter on every
invocation, including the live ones — they are offline checks, so they need no
guard.

## Record verification

`record_verification` (used by `scripts/record-verification.sh`) is a
specialized update operation. It remains in the Azure DevOps adapter and is not
part of the port's operation set at contract 1.2.0.
