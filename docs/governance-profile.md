# Governance profile — the ladder, the dials, and how they resolve

REQ-644. A repository declares **how governed it is** in one place — the
`governance` key of its `.claude/gate.json` — and every governance dial resolves
from that declaration. Before this, each dial was decided somewhere else: a
hard-coded default, a per-drain judgement, or an inference from which files the
repo happened to have. Inference is the failure mode this page exists to
remove — an undeclared dial resolved to whatever the code path defaulted to,
which was almost always the *least* governed value, and nothing said so.

The resolver is [`scripts/governance-profile.sh`](../scripts/governance-profile.sh).
It is read-only: it reports a posture, it never blocks on one. Blocking belongs
to the consumers that resolve a dial and act on it; the first of them is
[`scripts/verify-requirement-adoption.sh`](../scripts/verify-requirement-adoption.sh)
(REQ-636), which reads `dials.adoption` and refuses or merely announces
accordingly — see [`docs/requirement-adoption.md`](requirement-adoption.md).

```sh
bash scripts/governance-profile.sh --repo .        # resolved posture, as JSON
bash scripts/governance-profile.sh --validate      # declaration only; silent when valid
bash scripts/governance-profile.sh --print-table   # the table below
```

## The rungs

| Rung | Profile | What it is |
| --- | --- | --- |
| **R0** | *(none)* | **Ungated.** No `.claude/gate.json`, or one with an empty `protected` list. Every edit proceeds unchecked. A legitimate choice for a scratch repo, never a silent one — see `onboard-project` § 2. R0 is not a profile you declare; it is what a repo *is* when it declares no protected paths. |
| **R1** | `adopting` | The fresh-onboarding rung. Gates announce rather than deny, falsification evidence is recorded rather than required, and a change lands as a PR with required checks. |
| **R2** | `governed` | Most-governed, with two concessions to a trusted operator: batches may run unattended, and a throwaway-home containment floor is accepted where full sandboxing is unavailable. |
| **R3** | `regulated` | Every dial at its most-governed value. Nothing is waived. This repository is R3. |

## The dials

Rendered from the resolver's own table — the single place the vocabulary is
written down. Regenerate with
`bash scripts/governance-profile.sh --print-table`; `scripts/validate-config.sh`
fails if this block has drifted.

<!-- Generated block. Do not edit by hand. -->
<!-- dial-table:begin -->
### Dials

| Dial | Values (most governed first) | What it controls |
| --- | --- | --- |
| `tracking` | `board` > `file` > `ephemeral` | where the durable work-item record lives |
| `adoption` | `enforce` > `warn` | whether a gate denies the action or only announces it |
| `coverage` | `gate` > `record` | whether falsification evidence is required or merely recorded |
| `landing` | `queue` > `pr-ci` > `none` | how a change reaches the default branch |
| `containment` | `sandbox-exec` > `throwaway-home` > `none` | how much of the machine a headless runner can reach |
| `batch_approval` | `interactive` > `auto-allowed` | whether an operator approves a batch before it runs |
| `runtime_currency` | `gate` > `advisory` | what happens when the installed runtime is stale |

### Profiles

| Rung | Profile | tracking | adoption | coverage | landing | containment | batch_approval | runtime_currency |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| R3 | `regulated` | `board` | `enforce` | `gate` | `queue` | `sandbox-exec` | `interactive` | `gate` |
| R2 | `governed` | `board` | `enforce` | `gate` | `queue` | `throwaway-home` | `auto-allowed` | `gate` |
| R1 | `adopting` | `file` | `warn` | `record` | `pr-ci` | `throwaway-home` | `auto-allowed` | `advisory` |

- **R3 `regulated`** — every dial at its most-governed value; nothing is waived
- **R2 `governed`** — most-governed except that a trusted operator may run batches unattended and accept a throwaway-home containment floor
- **R1 `adopting`** — the fresh-onboarding rung: gates announce rather than deny, evidence is recorded rather than required, and landing is a PR plus required checks
<!-- dial-table:end -->

## Resolution rules

Each rule exists because its absence has a specific silent failure.

1. **A declared override wins** — `dials.<name>` in `gate.json`, reported with
   `source: "override"`.
2. **An undeclared dial takes its profile's value** — `source: "profile"`.
   Never a code default: that is the inference this whole mechanism replaces.
   Because every profile's value for a dial is the most-governed value *that
   profile* allows, "undeclared" can never resolve lower than the rung the repo
   claimed.
3. **No `governance` key at all → the most-governed profile applies**, reported
   with `source: "default-most-governed"` and a named entry in `.warnings`. A
   *gated* repo (non-empty `protected`) that never declared a profile is the
   case REQ-644 calls out by name; an *ungated* repo gets the same secure
   default, so "forgot to declare" can never resolve lower than "declared the
   strictest rung".
4. **An override below its profile's value is a deviation** — `deviation: true`
   on that dial and its name in the top-level `.deviations` array. An override
   that *tightens* a dial is not a deviation; it is simply a stricter repo.
   Deviations are reported here and announced at batch approval; the resolver
   itself never blocks.
5. **An unknown profile, dial name, or dial value is a hard error** — non-zero
   exit and a named message. A typo must not resolve to anything.
   "Unrecognized, therefore ignored" is how a posture quietly stops being
   enforced, and it is the one outcome this resolver will not produce.

Value ordering inside each dial is what makes rule 4 mechanical rather than a
judgement call: the values are listed most-governed first, and an override whose
position is further down the list than the profile's is below it.

The file must also **read the way it resolves**, which is why these shapes are
refused outright rather than interpreted. Each is a non-zero exit with a named
message, in `--validate` as well as in resolution:

- **A duplicate key.** JSON allows it and parsers keep the *last* occurrence,
  while a reviewer, a diff and a grep all see the first —
  `{"governance":"regulated","governance":"adopting"}` is a silent downgrade
  that reviews clean. Occurrences are counted **per key**, which also covers the
  duplicated key whose value is an *object* with non-overlapping children
  (`"dials":{"adoption":"enforce"},"dials":{"landing":"queue"}` drops the first
  block whole) and the duplicated `protected` whose last, empty occurrence
  silently un-gates the repo. Scope: top-level keys and `dials.*` — exactly what
  this resolver reads.
- **More than one top-level JSON value.** `{…} {…}` is a valid jq stream; only
  the last would be read.
- **An empty or whitespace-only file.** It holds no JSON value at all, and a
  shape probe over no input succeeds vacuously.
- **A top-level value that is not a JSON object**, and a path that exists but is
  not a readable regular file.

### A note for downstream consumers

**Key off `.rung`, not `.deviations` alone.** An empty `.deviations` means "this
repo is where it said it would be", *not* "this repo is well governed": an R1
`adopting` repo with no overrides produces zero deviations while every alarm
channel it has is off by design (adoption warns, coverage records). To keep that
case from reading as silence, a **gated** repo that resolves to R1 emits an
informational entry in `.warnings`. The full picture is the triple
`rung` + `deviations` + `warnings`; any one of them alone is misleading.

## Declaring it

```jsonc
{
  "governance": "adopting",
  "dials": { "landing": "none" },
  "protected": ["src/**", ".claude/gate.json"]
}
```

`templates/gate.json.example` ships with `"governance": "adopting"` — the rung a
freshly onboarded repo starts on. `scripts/validate-config.sh` requires that
template, and this repository's own `.claude/gate.json`, to carry a valid
`governance` key, and validates any `dials` values through the resolver rather
than against a second hand-kept list.

## Demotion and promotion

Both are meant to be *tracked changes*, not configuration drift. One half
ships today:

- **Promotion is verifiable and tracked — shipped.**
  [`scripts/governance-promotion.sh`](../scripts/governance-promotion.sh)
  answers each criterion declared for the next rung mechanically, from
  observable state, and prints the move up as a *proposed* work item — it never
  edits `gate.json` and never creates the item (`/audit-board` § 4 runs it;
  the operator files it through `/refine`; the drain delivers it, reviewed).
  Criteria are declared for `governed` (R2) only: requirements adopted, a
  real forge port and the integration queue provisioned, the last **3** drains
  of the repo's component recorded clean on the board (the `[drain-batch]` markers,
  `home/skills/drain/references/board-ops.md` § Batch outcome markers), and
  `coverage` already at `gate`. A rung with no declared criteria is never
  eligible. Anyone who can comment on a board item can forge a marker (and
  anyone who can delete comments can suppress one); the consequence is bounded
  to a proposal a human reviews.
- **Demotion is loud — not shipped; tracked in AB#745.** Nothing yet compares
  the posture a drain runs under with the one the previous drain ran under, so
  a lowered profile simply takes effect. The resolver supplies the raw material
  — `profile`, `profile_source`, `deviations`, `warnings` — and marks a dial
  overridden below its profile as a deviation, but no earlier posture is
  recorded to compare against.

So read a resolved posture as *what this repo says about itself*, mechanically
derived — not as *what has been approved*.
