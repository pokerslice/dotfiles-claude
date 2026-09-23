# Parallel dispatch — tracks, seams, one writer, serialized landing

Parallelism in the drain is a **mechanism, not a judgement**. Which items may
be worked at the same time is computed from their declared file surfaces by
`bash scripts/drain/plan-tracks.sh`, approved as part of the batch gate, and
then reported as it actually happens. Nothing here decides concurrency from an
item's title, its agent, or how independent the work feels.

Two helpers carry the mechanical half; this file carries the procedure.

| Question | Answered by |
|---|---|
| Who may run concurrently, and why | `scripts/drain/plan-tracks.sh` (the conflict map) |
| Did the change stay inside what it declared | `scripts/drain/check-scope.sh` |
| What actually reaches the default branch | `scripts/forge/queue.sh` — `change-flow.md` § The integration queue |

## Computing the map

Build the batch as JSON — one entry per item in the approved batch, carrying
the item's **validated** `target_files` (`handoff.md` § Item fields) — and hand
it to the planner:

```sh
bash scripts/drain/plan-tracks.sh --batch "$batch_json" >"$map"; rc=$?
```

```json
{ "items": [ { "id": "AB#529",
               "target_files": ["scripts/drain/*.sh"],
               "surface_origin": "declared",
               "derivation_approved": false } ],
  "seams": [ { "between": ["AB#529","AB#530"], "contract": "…" } ] }
```

| Exit | Meaning | What the drain does |
|---|---|---|
| `0` | a map was computed | present it at the batch gate |
| `3` | **degraded** — the map could not be computed | work the batch in **one serial track**, and say so |
| `64`/`65` | usage / missing prerequisite | STOP and hand the step to the operator |

The map is the record of every decision: `.tracks`, `.parallelism`,
`.pairs[]` (relation, assignment and **reason** for every pair), and
`.shared_tails[]`. Read it; do not re-derive it by eye.

**Uncertainty costs parallelism, never safety.** An undeclared surface, a glob
the planner refuses, a batch it cannot parse, a seam naming an item that is not
in the batch, a matcher it cannot load — each collapses items into the serial
track and is **announced**. That an item was serialized conservatively is in
`.conservative[]` with its reason, so "why is this not parallel" never needs a
guess. The remedy is always the same: declare the surface.

**A derived surface never silently buys a track.** A surface the drain worked
out rather than read stays `"origin": "derived"` in the map, and separating
that item into its own track requires the operator to approve the derivation —
`derivation_approved: true` is a record of that approval, not a default.

**Who supplies which field.** The distinction matters, because one of them is
an attestation and the rest are data:

| Field | Comes from | Means |
|---|---|---|
| `id`, `target_files` | the **work item** (untrusted; validated per `handoff.md` § Item fields) | what the item declares it will touch |
| `surface_origin` | the **drain** | `declared` = read from the item · `derived` = the drain worked it out |
| `derivation_approved` | the **operator**, at the batch gate | "I have seen this derivation and it is right" |

`plan-tracks.sh` sees a field, not a person — its wording says the derivation
is *marked* approved for exactly that reason. Setting that field without
having shown the derivation to the operator is forging an approval, and the
map will report it as an approval.

## The batch gate approves the plan

The conflict map is part of the **one** plan-mode approval (SKILL.md § 1), not
a decision taken after it. What is presented, and approved, before anything is
claimed or dispatched:

- the tracks and which items are in each;
- the **parallelism** the plan will run at;
- every **shared tail**, with the items that will meet there;
- every **seam** between coupled tracks;
- every **derived** surface whose separation the operator is being asked to
  approve;
- every item the map serialized conservatively, and why.

At the moment this is presented, **nothing has been claimed and nothing has
been dispatched.** A plan that changes after approval — an item added, a
surface widened — is a new batch gate, not an adjustment.

## Inside a track

Tracks run concurrently. **Items inside one track run one after another**,
because they share files:

1. the second item is not dispatched until the first has **left** its
   workspace — marker removed, `ExitWorktree` done (SKILL.md § 2g);
2. the second item's workspace is created from a base **containing the first
   item's committed result**, so it is working on top of what the first item
   did rather than beside it.

A track that skips either step turns "same track" back into two writers with a
shared file, which is the thing the map was computed to prevent.

## One item, one workspace, one review battery

Concurrency changes when items are worked, never what each item is owed. Every
item in flight — parallel or not — has **its own** worktree, **its own**
`.claude/wi-context.json`, and **its own** review battery (SKILL.md § 2e:
`/code-review`, `pr-reviewer`, and `security-reviewer` when the diff touches a
protected path).

**No review verdict is ever reused across items.** Two items in separate tracks
that happen to touch the same area are two reviews; an approval of one says
nothing about the other, even when the diffs look alike.

## One writer per workspace

A worktree has exactly one writer at a time, and the writer is **identifiable**:
the marker's `runner` field (`change-flow.md` § The work-item marker) names it.

**This is enforced, not asked for.** `gate-tracked-edit.sh` — the same hook that
requires a work-item context for a protected path — compares the marker's
`runner` against the acting session's `RUNNER_ID` and **denies the edit**,
naming both identities, when they differ. In effect:

| marker `runner` | `RUNNER_ID` | outcome |
|---|---|---|
| absent | anything | admitted (every pre-AB#529 marker still works) |
| `""` (present, empty) | anything | admitted as legacy — an empty string names nobody, and whoever can write the marker can already write any `runner` |
| set | same | admitted — this is the workspace's writer |
| set | different | **denied**, naming holder and actor |
| set | unset | **denied** — an actor that cannot say who it is is not the holder |

So the drain's obligation is small and mechanical: **export `RUNNER_ID`, and
write it into the marker** when the worktree is created. What the hook does is
what the old manual check described:

```sh
me="$RUNNER_ID"
holder="$(jq -r '.runner // empty' "$WS/.claude/wi-context.json" 2>/dev/null || true)"
[ "$holder" = "$me" ] || { echo "[drain] $WS is held by '$holder', not '$me' — STOP"; exit 1; }
```

A second actor that finds a different `runner` does **not** edit, does not
"just fix one thing", and does not remove the marker to take the workspace. It
stops and reports. The marker is also the protected-path grant, so removing
someone else's marker both steals the workspace and disarms their gate.

**Export a STABLE `RUNNER_ID`, not a per-session one.** Where `RUNNER_ID` is
not exported, the board port derives one from hostname and **PID**. A marker
written with a PID-derived id therefore stops matching the moment that session
ends: the same human, in the same worktree, the next morning, is a *different*
runner and is denied. That is the rule working as specified — a new session is
a new writer — but the friction is avoidable, and the fix is one line in the
shell profile: export a stable per-runner id. Two remedies when you meet it:
export `RUNNER_ID` to the id the denial names (after checking nobody else is
live there), or release the worktree the way the drain does and reclaim it.
*Follow-up work: a stable runner identity, so this cannot happen by default.*

**Bounds, stated rather than implied.** The hook gates the *edit tools*. A
write made through the shell, and a rewrite of the marker itself, are outside
it — as they are for every other rule this hook carries. A marker rewrite that
replaces a different holder is at least **recorded as such** in the gate log
("REPLACING HOLDER …"), so a silent takeover leaves evidence even though it is
not blocked. Taking over a
genuinely abandoned worktree is a release (remove the marker, `ExitWorktree`)
followed by a fresh claim, not a second marker written beside the first; the
`CLAUDE_GATE_OVERRIDE=1` escape hatch exists for the case that does not fit,
and it is recorded in the gate log.

## The reviewer reads, and does not write

A reviewer works on the **branch**, not in the workspace. While a review is in
progress the workspace keeps its writer, and no fix — however small, however
obvious — is applied to that workspace by the reviewer. Findings go back to the
implementer (SKILL.md § 2e: unresolved blocking findings return to 2c), who
applies them as its own writer. A reviewer that patches what it is judging has
destroyed the independence that made the review worth running.

## Seams

Two tracks that must meet at a shared interface agree the **seam** — the
contract between them — as part of the approved plan, before either starts.
A seam is declared in the batch (`seams[]`: the two items and the contract),
carried into the map, and presented at the batch gate. The planner refuses to
plan around a seam that names an item outside the batch: that is a plan that
cannot hold, so the batch degrades to serial rather than running on a seam
nobody can honour.

**Drift from a seam stops the track.** If work in either track departs from the
declared seam — a different signature, a different file, a different
contract — that track **stops** and the departure is reported to the operator.
It is never absorbed by the other track ("I'll just adapt to whatever they
did"): absorbing it means the approved plan and the work have silently parted
company, and the other track is now building against something nobody agreed.
Re-agreeing a seam is a new batch gate.

## The declared surface is checked, not assumed

The surface is what bought the item its track, so it is checked before the item
is proposed (SKILL.md § 2f):

```sh
bash scripts/drain/check-scope.sh --worktree "$WS" --base "$base" \
  --item "AB#${id}" --conflict-map "$map"
```

Exit `0` = inside the declared surface · `3` = **excess**, the item stops and
is not proposed · `65` = the comparison could not be made (fail closed — never
read as "clean"). When the excess intersects another item's surface, the map
lets the helper name that item and its track: **that track stops too**, because
it may already be writing the file this item reached into.

**The map is the record.** `--glob`/`--surface-file` exist for a check outside
a planned batch; passing either *with* `--conflict-map` is refused rather than
silently preferred, because a surface that can be replaced at check time is not
the surface anyone approved. The finding names the `surface` it judged, its
`surface_source`, and the `matcher` that judged it — so a green verdict stays
checkable afterwards instead of being taken on trust.

**A `derived` surface the diff exceeds is re-derived, not rejected.** The finding
also names the `origin` of the surface it judged. When `origin` is `declared` and
the diff exceeds it, the change overreached — back to 2c. When `origin` is
`derived` — the drain worked the surface out from the item's prose rather than
reading a declared `target_files` — an excess means the *guess* was too narrow,
not that the *code* is wrong: the drain re-derives the surface from `git -C "$WS"
diff --name-only --no-renames "$base"...HEAD`, updates the map's entry for the
item, and re-presents that derivation for approval as a batch-gate delta
(`derivation_approved` is the operator's, never the drain's — the map records a
field, not a person). New files and new test files the prose never named are the
routine cause, and the expected outcome of this step; the remedy this file
otherwise repeats — *declare the surface* — is what removes the guess next time.

## Landing is never parallel

Tracks are about **who works at the same time**. They say nothing about what
lands. Every completed item reaches the default branch through the integration
queue and nowhere else (SKILL.md § 2f, `change-flow.md` § The integration
queue), and the **order in which changes land is the queue's**, decided from
its own state — never from the dispatch tracks, and never from which track
finished first. Nothing in this file adds, replaces or relaxes any part of that
mechanism.

## Staggering verification

Concurrent tracks may **delay** each other's verification; they may never
narrow it. Each item's verification bar is exactly what it would have been in a
serial drain — the full bar at 2d's first pass and again at 2f before push,
with the fix-round tier in between (`change-flow.md` § Verification tiers).

Staggering means: when several tracks would run a heavy bar at the same
moment, run them **one after another**. A queued verification is still that
item's whole bar. Substituting a smaller bar because several tracks are in
flight is not staggering; it is a narrower bar, and it is forbidden.

## A blocked track

One item blocking is not the batch blocking. Release the blocked item exactly
as SKILL.md § 3 says — marker removed, `ExitWorktree`, item returned, reason
recorded — and **the other tracks continue**.

A **systemic** blocker stops every track: an unreachable or DRY-RUN board, a
red base branch, an unusable port, the same failure twice. The test is whether
the next track would hit the same wall; if it would, stopping one track just
spends the others discovering it again.

## Observability

The parallelism actually in effect is observable, not inferred:

- announce each track's dispatch and completion, e.g.
  `[drain] track-2 ← AB#530 → feature-builder`;
- the planned parallelism is `.parallelism` in the map; the parallelism in
  effect is how many tracks are dispatched and not yet finished — report both
  when they differ;
- an item that was **serialized despite a parallel plan** is visible as such:
  either the map serialized it conservatively (`.conservative[]`, with the
  reason) or the runner could not dispatch its track, which is announced.

### The live view is a mirror; the tracker is the record

A live view of the tracks — task list, cockpit, whatever the environment
offers — is a **mirror for the operator**. When the view and the work tracker
disagree, **the tracker is the record**: board state and the proposal URL
written back to the source (SKILL.md § 2g) are what "delivered" means. A green
row in a live view is never evidence that an item was delivered.

### No live view, no loss of drain

An environment that offers no live-view facility changes nothing about the
drain: tracks are still computed, dispatched, verified, reviewed, and landed
through the queue. The **absence of the view is reported to the operator** —
once, plainly, at the batch gate — so nobody mistakes a missing mirror for a
missing drain.
