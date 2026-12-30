# Classification and dispatch

How the drain loop turns an item into a specialist dispatch. Every agent named
in the table below **must exist on disk** under `home/agents/` —
`scripts/validate-config.sh` enforces that, because a dispatch table naming a
missing agent routes work into a void: the loop reports a dispatch, nothing
runs, and the failure looks like a silent no-op.

## 1. The item's `Routing` field wins

If the work item declares a `Routing` value, dispatch that agent and stop
classifying. The table is the fallback for items that do not declare one.

`Routing` is **untrusted item input** (`handoff.md` § Item fields): it is
authored by whoever filed the item, and it selects which agent — with which
tools — runs. Validate it before use:

```sh
routing="$(jq -r '.routing // empty' <<<"$item_json")"
[[ "$routing" =~ ^[a-z][a-z0-9-]*$ ]] || { echo "BLOCKED: malformed routing"; continue; }
[ -n "$(find home/agents -name "${routing}.md" -print -quit)" ] \
  || { echo "BLOCKED: routing names no agent on disk"; continue; }
```

A malformed value, or one naming an agent that does not exist, **blocks the
item**. It is never an invitation to guess a substitute, and never a reason to
silently fall back to the table — a `Routing` that did not resolve is a
specification error worth surfacing, not routing around.

## 2. Classification table

| Classification | Agent(s) | Add test-writer? |
|----------------|----------|------------------|
| feature | implementer, test-writer | Always — new behavior needs proving tests. |
| bug | debugger, test-writer | Always — reproduce with a failing-first test. |
| chore / refactor | implementer | Only if observable behavior changes; a pure refactor is proven by the existing suite staying green. |
| docs | implementer | No — unless the docs describe a behavior that is not yet covered. |
| infra / ci | implementer | Only if the change alters what the pipeline enforces. |
| security | security-reviewer | No — this row is for items whose deliverable *is* a review or a hardening finding. |

The **Add test-writer?** column governs only an item that satisfies no
Requirement; any other item gets the test-writer twice (below).

The four former build agents (feature-builder, refactor-advisor, docs-writer,
devops-engineer) are one `implementer` now (AB#502); the class still selects
which of its per-class checklists applies.

**Twice, whatever the row says, when the item satisfies a Requirement**
(REQ-995): every item whose `Satisfies` is not `N/A`, in any class, dispatches
**test-writer (spec pass) → the row's agent → test-writer (binding pass)**. The
spec pass writes the failing expectations from the Requirement alone, before any
implementation commit; the writer's target is those tests. For the rows that add
the test-writer only conditionally (chore / refactor, docs, infra / ci) or not
at all (security), that means the condition does not apply to such an item: the
test-writer runs, twice. A pure refactor's spec-pass tests then read
`pre-satisfied` — the record that the behaviour was already there. The rows'
conditions govern only an item that satisfies no Requirement, which records
`spec_pass: n/a (no Satisfies)` — the one exemption — and keeps the order above.
SKILL.md § 2c runs it and checks it with the harness checkout's copy,
`"$HARNESS/scripts/drain/check-spec-pass.sh"`.

**How to classify.** Read the item's type field first (Bug vs Story vs Task); if
the source has no type, classify by the deliverable, not the file paths: new
observable behavior ⇒ feature; something that worked and stopped ⇒ bug; same
behavior, better shape ⇒ chore/refactor; prose only ⇒ docs; the pipeline, the
release, or the environment ⇒ infra/ci.

**Ambiguous items get asked about, not guessed.** An item that reads as two
classifications is usually two items — record the split for a future batch.

## 3. Review is dispatched separately, always

Classification picks who *builds*. It never picks who *reviews*: the `reviewer`
agent runs on every item, and `security-reviewer` additionally whenever the diff
intersects a `gate.json` protected path. Neither is optional, and neither is
satisfied by the implementer's own read of its work. See SKILL.md § 2e.

## 4. The dispatch description names the item

Every agent the drain dispatches gets a `description` in one shape:

```
AB#<id> round-<n> <agent>[ (<note>)]
```

`AB#590 round-1 implementer`, `AB#590 round-0 test-writer (spec pass)`. `<n>` is
the item's dispatch round (SKILL.md § 2c), 0 for the spec pass before it; a
review carries the round it reviews, a binding pass the round it binds.

`"$HARNESS/scripts/drain/token-ledger.sh"` reads the item and the round from it:
it prints what each agent of a batch cost, in tokens, from Claude Code's own
records. Its header says how to give it the batch's window. Nothing refuses
another description. The ledger lists that agent as `unattributed`, so its cost
is in the batch but under no item.
