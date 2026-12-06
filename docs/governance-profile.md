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
- **A `protected` array that holds anything but non-empty strings.** `[""]`,
  `[1]`, `[null]` and `[{}]` are a non-empty array, so a resolver that counted
  elements would call the repo gated, while the edit gate protects only through
  non-empty string globs and finds none. The two must read a file alike, so the
  file is refused. "Gated" means at least one glob, as the edit gate reads it.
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

`templates/gate.json.example` ships with `"governance": "adopting"` — the rung
onboarding proposes for a fresh repo, written only once the Operator has chosen
it (next section). `scripts/validate-config.sh` requires that
template, and this repository's own `.claude/gate.json`, to carry a valid
`governance` key, and validates any `dials` values through the resolver rather
than against a second hand-kept list.

## Choosing the rung at onboarding — the record

REQ-1034. The rung a repository starts on is the Operator's choice, made with
every rung's consequences shown (`onboard-project` § 2), and the choice is
**recorded** in the target repository's `.claude/onboarding.json`:

```json
{
  "schema": "onboarding/v1",
  "harness_release": "v0.72.0",
  "governance": { "rung": "adopting", "chosen_by": "A. Operator", "chosen_at": "2026-11-15T10:00:00Z" },
  "legacy": []
}
```

- `governance.rung` is `ungated` (R0) or a profile name from the table above.
  It is absent until the Operator has chosen; an absent key is how the record
  says *undecided*.
- `chosen_by` is the target repository's git `user.name`; `chosen_at` is a real
  UTC time. Both are **self-asserted labels, not proof**: anyone can set
  `user.name`, and nothing in the record shows that a person rather than an
  agent ran the script. The assurance is that only the Operator's own answer,
  given interactively in that session, counts as a choice, and that the record
  is a protected path reviewed together with the declaration.
- `harness_release` is `git describe --tags --always` of the harness checkout
  the record was written from (`unknown` when it cannot be read).
- `legacy` is kept as found; no other key is accepted.

The record has one writer,
[`scripts/onboard/record.sh`](../scripts/onboard/record.sh), run from the
harness checkout against the target's git toplevel, in the order **check →
declare → record**:

```sh
bash scripts/onboard/record.sh show --repo <target>                    # the record AND the declared posture, with "consistent"
bash scripts/onboard/record.sh rungs                                   # the vocabulary, lowest first
bash scripts/onboard/record.sh check --repo <target> --rung adopting   # judges the choice; writes nothing
#   ... declare it in <target>/.claude/gate.json (nothing, for ungated) ...
bash scripts/onboard/record.sh set-rung --repo <target> --rung adopting
bash scripts/onboard/record.sh validate --repo <target>                # shape only; silent when valid
```

It reads the rung vocabulary from the resolver (`--with-vocabulary`) rather
than keeping its own list, and it refuses:

- a rung **lower than the floor** (exit 3). The floor is the highest level of
  the recorded rung and of what the target's `gate.json` enforces, each read in
  the work tree *and* as committed — at HEAD, at every local branch tip
  (`refs/heads/*`) and, when `refs/remotes/origin/HEAD` exists, at the remote
  default branch. A `gate.json` enforces its
  explicit `governance` profile when it declares protected paths, the
  resolver's most-governed default when it declares protected paths but no
  profile, and `ungated` (R0) when it declares no protected path — the edit
  gate is then off, whatever the key says. The committed versions are judged by
  the same validators as the working ones; one that does not validate, or a
  HEAD git cannot read, is a refusal (exit 1), never a zero. So an uncommitted
  deletion or lowering of either file lowers nothing until a lowering is
  committed. The floor follows what is committed — whoever committed it, on
  whichever refs hold it; whether a commit was reviewed is the process's
  concern, which `record.sh` cannot see. Moving HEAD does not lower it: an
  orphan or unborn branch, a detached HEAD on a commit from before onboarding
  and a replace ref (`git replace`, which every git call here ignores) leave the
  other refs where they were, and the refusal names the ref that set the floor.
  The floor falls only once the lowering is on every one of those refs — a
  branch that still holds the higher rung is the one to merge or delete. An
  unborn HEAD is a repository with nothing committed only when it has no refs
  at all (a brand-new one); with refs it takes the floor from them, and with
  nothing among them to read it from it is a refusal (exit 1). Committed names
  are matched with ASCII case folded, and with the two non-ASCII letters whose
  Unicode case folding is a single ASCII letter, U+017F (`ſ`, folds to `s`) and
  U+212A (the Kelvin sign, folds to `k`), which macOS's APFS folds as well — so
  a committed `gate.jſon` is read as `gate.json`. A committed non-directory
  named exactly `.claude` is always a refusal; one that matches only after case
  folding (`.CLAUDE`) is a refusal only where the repository's filesystem folds
  case, and an unrelated file elsewhere. The floor is decided before anything
  else, so a record that fell behind a later promotion cannot be used to
  re-declare the lower rung (the refusal says the record is stale). Choosing
  the recorded rung again, at or above the floor, rewrites nothing;
- a rung below the **most-governed default** a gated `gate.json` without a
  `governance` key resolves to (exit 3), naming it ("effective `regulated` (R3,
  by default) → chosen `adopting` (R1)"). The default is what that repository's
  edits run under today, so going below it is a lowering and follows the rule
  for lowering a rung (next section); once the lower profile is declared and
  committed (by the tracked work item that rule requires), onboarding records
  it like any other rung;
- in `set-rung`, a rung the declaration does not already hold (exit 1), so a
  declaration that is refused, blocked or abandoned never leaves a record ahead
  of the posture;
- in `set-rung`, a write the **edit gate** refuses (exit 1). Whether the record
  may be written is asked of `home/hooks/gate-tracked-edit.sh` itself, run on a
  would-be Write of the record, so its whole predicate applies with no copy:
  the protected-path match (fold-aware for non-ASCII names), the work-item
  marker `.claude/wi-context.json` read as its first JSON value with a
  non-empty string `id`, the one-writer `runner` rule, and its only exemption —
  a write made while no `gate.json` exists. `record.sh` is stricter in two
  ways: a symlinked marker is refused, and `CLAUDE_GATE_OVERRIDE` is not
  honoured. The gate is run with `--verdict`, which makes its last stderr line
  one `VERDICT: allow|deny|fault <reason>` from a closed vocabulary, and only
  that line is read: `allow` (for the record's own path) is allowed, `deny
  protected-no-marker` is a refusal for want of the marker, any other `deny`
  (another runner holds the workspace, a name the gate cannot judge) is a
  refusal for that reason, and everything else — a `fault` (the gate allows
  what it cannot judge: no `jq` in a project that declares nothing — in a gated
  project the gate refuses without `jq`, a `deny` — no toplevel, a `gate.json`
  it cannot parse), no line, a line outside the vocabulary, an exit code that disagrees
  with the line — means the gate could not be asked, and is a refusal. `record.sh`
  also checks that, in the gate's environment, git names the repository it
  means as the toplevel. The gate's own process runs under `env -i` with an
  allowlist (`PATH`, `TMPDIR`, the locale, `RUNNER_ID`, `CLAUDE_SESSION_ID`,
  and `HOME`, `CLAUDE_CONFIG_DIR`, `XDG_CONFIG_HOME` as set by `record.sh`), so
  nothing the caller exported — `BASH_ENV`, exported functions,
  `GIT_CEILING_DIRECTORIES`, any `GIT_*` — steers the gate. `record.sh`'s own
  shell, which starts the gate, reads its verdict and writes the evidence, is
  the caller's: before its first ordinary command it enters posix mode (whose
  special builtins no function can replace), switches `xtrace` and `verbose`
  off, clears the `DEBUG`, `RETURN`, `ERR` and `CHLD` traps, drops `builtin`,
  then drops every function and alias it inherited, and refuses — "nothing
  was done" — if any function is still defined afterwards (a `readonly -f`
  one cannot be dropped). That scrub is complete for exported functions
  (`BASH_FUNC_*`) and for functions and aliases a `BASH_ENV` merely defines,
  a `DEBUG` trap that defines one included (it is dropped with the rest). It
  is not a boundary against a `BASH_ENV`, or the caller's shell variables and
  options, which can defeat it: `enable -n unset`, `extdebug` turned on from
  a `DEBUG` trap that then returns non-zero (which skips the scrub's own
  commands), `readonly POSIXLY_CORRECT` with a readonly `_scrub_ok`, and an
  exported `SHELLOPTS=xtrace` with a `PS4` that runs commands (until tracing
  is switched off); a signal trap other than `CHLD` is not stopped either.
  What the caller's `BASH_ENV`, an alias, a trap or a `PS4` ran before the
  commands that clear them is the caller's own code running before the
  scrub. All of that stays inside the declared trust, like any script a
  runner calls — a caller who controls the shell controls `record.sh` — and a
  caller who defeats the scrub can also leave no evidence entry. The scrub
  does not undo two effects of its posix round trip: bash 5 leaves
  `inherit_errexit` on, and a caller's `POSIXLY_CORRECT` is not passed on to
  children. It trusts the rest of its
  caller's shell too (`PATH`, `IFS`, `SHELLOPTS`). `protects` answers
  yes only on `deny protected-no-marker`. `check`'s dry run logs nowhere but
  sees the user's own global git configuration, so it answers as `set-rung`
  will. Unless the scrub is defeated, every record written is in the gate's
  evidence log before it takes effect: the entry is written and read back
  first, and a log that cannot take it means nothing is recorded. The
  marker is a process guard the runner can satisfy, not a boundary:
  `record.sh` runs through Bash, where writing a marker is neither gated nor
  logged, so review of the change remains the control;
- a rung that is not in the vocabulary, and a repository whose git `user.name`
  is empty once invisible characters are stripped and whitespace trimmed
  (exit 1);
- a `--repo` that is not the git toplevel, a `.claude` that is a symlink,
  resolves outside the repository, or is a repository of its own (a nested
  `git init`, a submodule, a planted `.git`), a `.claude` committed as
  anything but a directory (a gitlink, say), and a `.claude/gate.json` that is
  a symlink (exit 1) — the floor never comes from a file outside the
  repository's review, and the edit gate judges the record by this
  repository's `gate.json`;
- a record that does not read the way it parses: a symlink, not exactly one
  JSON object, a repeated key, an unknown key, a wrong schema, or a malformed
  value — a control or format character (tag characters included), a line or
  paragraph separator, a private-use character, a noncharacter or a Hangul
  filler (each listed by code point, so validity does not depend on the
  Unicode version of the `jq` at hand; an unassigned code point and a
  variation selector after a visible character are accepted), a `chosen_by`
  that is blank or nothing but variation selectors,
  a trailing newline, a time that is not a real calendar time (exit 1). Such a
  record is never overwritten: restore it from version control or repair it
  under a tracked work item. Deleting it is no remedy — that erases the
  recorded floor.

`check` judges the choice before anything is declared, and refuses what
`set-rung` would refuse after the declaration — no usable `user.name`, no
marker the edit gate accepts — so a declaration is never written ahead of a
record that cannot follow it. When `gate.json` already declares the rung it
says so: there is nothing to declare, only to record.

The write is a temporary file in the same `.claude` directory renamed over the
record (atomic), under a lock directory (`.claude/.onboarding.json.lock`)
holding the writer's PID, so neither an interrupted nor a concurrent onboarding
leaves a torn record or loses a higher choice. The lock is released on HUP,
INT, PIPE and TERM as well as on exit, and only by the process whose PID it
holds. A lock whose process is gone, or an empty one more than two seconds old
(a run killed between creating it and writing its PID), is broken by moving it
aside — one rename, so of several waiters exactly one breaks it — and removing
it only if what was moved still holds what was judged stale; a live lock moved
by mistake is put back. A lock directory holding anything but a PID is
refused.

It never edits `gate.json`. `templates/gate.json.example` protects
`.claude/onboarding.json` beside `.claude/gate.json`, and
`scripts/validate-config.sh` holds `record.sh validate` to built-in fixtures
and `record.sh protects` to the template. Refusing a lower rung keeps
onboarding from being a demotion route; noticing a lowered profile that
reached `gate.json` some other way is still AB#745's (next section).

## Demotion and promotion

Both are meant to be *tracked changes*, not configuration drift. **The rule for
lowering a rung:** a rung is lowered only by a tracked work item whose reviewed
change edits the self-protected `.claude/gate.json` under that item's marker;
never by an onboarding answer, and never by an edit made without the marker.
`scripts/onboard/record.sh` refuses to lower a record, and nobody writes the
record by hand — that would bypass its validation and put a `chosen_by` on a
choice no Operator made interactively. So the demotion item removes the record
in the same reviewed change (`git rm .claude/onboarding.json`, under its
marker), and the posture stays undecided until the next interactive onboarding
asks the Operator, who chooses at or above the new, committed floor. No
mechanical, Operator-only lowering path exists yet, and nothing yet notices a
demotion that skipped review (AB#745). One half ships today:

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
