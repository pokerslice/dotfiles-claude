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
| feature | feature-builder, test-writer | Always — new behavior needs proving tests. |
| bug | debugger, test-writer | Always — reproduce with a failing-first test. |
| chore / refactor | refactor-advisor | Only if observable behavior changes; a pure refactor is proven by the existing suite staying green. |
| docs | docs-writer | No — unless the docs describe a behavior that is not yet covered. |
| infra / ci | devops-engineer | Only if the change alters what the pipeline enforces. |
| security | security-reviewer | No — this row is for items whose deliverable *is* a review or a hardening finding. |

**How to classify.** Read the item's type field first (Bug vs Story vs Task); if
the source has no type, classify by the deliverable, not the file paths: new
observable behavior ⇒ feature; something that worked and stopped ⇒ bug; same
behavior, better shape ⇒ chore/refactor; prose only ⇒ docs; the pipeline, the
release, or the environment ⇒ infra/ci.

**Ambiguous items get asked about, not guessed.** An item that reads as two
classifications is usually two items — record the split for a future batch.

## 3. Review is dispatched separately, always

Classification picks who *builds*. It never picks who *reviews*: the `pr-reviewer`
agent runs on every item, and `security-reviewer` additionally whenever the diff
intersects a `gate.json` protected path. Neither is optional, and neither is
satisfied by the implementer's own read of its work. See SKILL.md § 2e.

## 4. TODO-Phase-5 — the roster merges (AB#502)

The table above names **today's** roster. AB#502 consolidates fifteen agents into
five; when it lands, update the table to the successors below **in that PR** —
the validator will fail this file the moment the old names leave disk, which is
the intended forcing function.

| Today's agent | Successor after AB#502 |
|---------------|------------------------|
| feature-builder | implementer |
| refactor-advisor | implementer |
| docs-writer | implementer |
| devops-engineer | implementer |
| debugger | debugger (unchanged) |
| test-writer | test-writer (unchanged) |
| pr-reviewer | reviewer (renamed) |
| security-reviewer | security-reviewer (unchanged) |

The classification rows do not change — only the agent each one resolves to. The
"add test-writer?" column survives the merge unchanged: it is a property of the
work, not of the roster.
