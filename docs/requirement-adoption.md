# Requirement adoption — the gate, the manifest, and what counts as adopted

REQ-636. Every governance mechanism in this harness assumes a repository where
a requirement can be traced to the test that proves it: the drain's verification
bar, [`scripts/record-verification.sh`](../scripts/record-verification.sh)'s
release write-back, [`tests/gate-falsification.manifest`](../tests/gate-falsification.manifest),
the whole Requirements-to-Release model in
[`docs/work-item-schema.md`](work-item-schema.md).

**Nothing checked that assumption.** A repo with no requirements manifest at
all, or with a suite whose tests name no requirement, drained exactly like one
that had both — the harness just quietly produced evidence nothing could be
mapped back to. "Adopt the model" was prose in an onboarding document, and prose
is not a control: an agent that skipped it was indistinguishable from one that
followed it.

The checker is
[`scripts/verify-requirement-adoption.sh`](../scripts/verify-requirement-adoption.sh),
run in the drain's preflight (`home/skills/drain/SKILL.md` § 0, step 4) **before
the batch gate**.

```sh
bash scripts/verify-requirement-adoption.sh --repo .                  # check
bash scripts/verify-requirement-adoption.sh --repo . --print-manifest # regenerate
```

## The two artifacts

| Artifact | Where | What it is |
| --- | --- | --- |
| **Requirements manifest** | `.claude/requirements.json` | The requirement ids this component commits to verify. |
| **`@verifies` annotations** | the repo's test roots | The same annotation `docs/work-item-schema.md` § 3 defines and the release write-back harvests: `# @verifies REQ-<id>`. |

`.claude/` rather than `tests/` or `docs/` because it is the one directory a
harness-onboarded repo is guaranteed to have, and because the manifest is a
governance declaration — it belongs next to `.claude/gate.json`, which is read
by the same preflight. In this repository both files are excepted from the
`.claude/*` ignore rule and both are declared `protected`: an untracked
declaration governs only the machine that happens to have a copy.

### Manifest schema

```jsonc
{
  "component": "dotfiles-claude",          // optional, informational
  "test_roots": ["tests"],                 // optional; default: tests, test, spec
  "requirements": [                        // REQUIRED, non-empty
    { "id": "REQ-275" },
    { "id": "REQ-276", "title": "free-form; nothing reads it" }
  ]
}
```

Only `requirements` and `test_roots` are read. Each entry must be an **object**
with a string **`id`** of exactly `REQ-<digits>`; extra keys are ignored, which
is what lets the manifest carry titles, owners or notes for humans without the
checker growing an opinion about them.

## Adoption is a set comparison, in BOTH directions

Each direction alone is gameable, so both are checked and both are named:

- **`unmapped_requirements`** — declared in the manifest, proven by no test.
  This is the honest onboarding gap: the repo has written down what it must
  verify and has not verified it yet.
- **`undeclared_requirements`** — annotated in a test, absent from the manifest.
  This is the anti-drift direction, and it is why **declaring nothing cannot
  satisfy the gate**: a manifest that stops describing the suite is as broken as
  one that was never written.

A manifest that declares **zero** requirements, and a suite with **zero**
annotations, are both adoption-**incomplete**. Emptiness is the state this check
exists to catch, so it can never be the state that passes it.

### Is the manifest just the annotation harvest?

Partly, and the distinction matters. `--print-manifest` **derives** a manifest
from the annotations currently in the tree, which is how a repo bootstraps one
(and how this repository's own was produced). But the committed file is then a
**declaration**, not a projection:

- a repo mid-adoption writes down requirements it has **not yet** tested, and
  `unmapped_requirements` names them until it has;
- once committed, removing a test's annotation makes the manifest **stale** and
  the gate goes red — the same anti-drift discipline the generated README
  inventory and `gate-falsification.manifest` already use here.

So `--print-manifest` is a starting point and a regeneration aid; it is not the
gate's source of truth. It deliberately omits `component`: a worktree is named
after its work item, and a manifest silently claiming the wrong component is
worse than an incomplete one.

## Severity comes from the posture, never from a flag

There is no `--enforce` / `--warn`. The severity is the repo's resolved
`dials.adoption` from [`docs/governance-profile.md`](governance-profile.md), so
the same tree cannot produce a refusal or a shrug depending on how the check was
invoked:

| Resolved `dials.adoption` | Incomplete adoption | Exit |
| --- | --- | --- |
| `enforce` (R2 `governed`, R3 `regulated`, **and anything undeclared**) | **REFUSED** | `3` |
| `warn` (R1 `adopting`) | announced, work proceeds | `0` |

An **undeclared** posture resolves to the most-governed profile, so "forgot to
declare" gets `enforce`. That secure default is the resolver's guarantee and is
not repeated here — there is no code default in this script to drift from it.

### Exit codes

| Exit | Meaning |
| --- | --- |
| `0` | Adopted — or incomplete under `adoption=warn`, announced on stderr. The report's `.adopted` / `.missing` still show the gap, so exit 0 never has to be read as "all clear". |
| `3` | Incomplete under `adoption=enforce` — the governed work is refused, and the missing artifacts are named. |
| `64` | Usage error. |
| `65` | **Could not determine**: no jq, an unreadable `--repo`, a missing resolver, or a posture the resolver refuses to resolve. This is not "nothing to check, proceed" — it stops the caller exactly like a refusal. |

## It never fails open

Every way this check can fail to reach an answer ends in a refusal or a stop,
with a named message. A manifest that is absent, a directory, unreadable,
unparseable, empty, whitespace-only, several concatenated JSON values, a
non-object root, or carrying duplicate keys is **adoption-incomplete** — not
"nothing to check".

The manifest must also **read the way it resolves**, the same shapes
`governance-profile.sh` refuses and for the same reason:

- **Duplicate keys.** JSON permits them and jq keeps the *last*, while a
  reviewer, a diff and a grep all see the *first*. Scope: top-level keys and the
  keys inside each `requirements[]` entry — exactly what is read. Array
  *indices* are not counted, so two legitimate requirements are never mistaken
  for a duplicate.
- **More than one top-level JSON value.** `{…} {…}` is a valid jq stream; only
  the last would be read.
- **An empty or whitespace-only file.** It holds no JSON value at all, and every
  shape probe over no input succeeds vacuously.
- **A non-object root, a directory, an unreadable file** — each says which,
  rather than blaming the syntax for a permission problem.

## The target repo is untrusted

The point of the check is that it may be pointed at a repository nobody has
reviewed, so:

- **The resolver that decides the severity is the harness's own copy**,
  addressed from the checker's location — never the target's. A target that
  could supply the resolver could choose how governed it is, the same defect
  class as a queue gate running the tree it is judging.
- **Declared `test_roots` are untrusted paths.** Each must be relative, free of
  control characters, free of `..` segments, an existing directory, and must
  **resolve** (`pwd -P`) inside the repo — so a root reached through a symlink
  cannot present somebody else's annotated suite as this repo's evidence. An
  invalid root is a *named finding*, never a silently dropped one: dropping it
  would shrink the scanned surface to nothing and read as "no annotations".
- **Nothing read from the manifest is interpolated into a shell command.** Roots
  reach `find` as argv elements; every jq call passes values with `--arg`.
- **Values echoed into a diagnostic are sanitized** — control characters
  stripped and length bounded — so a crafted key cannot forge a second
  `drain[adoption]:` line, repaint a terminal, or bury the rest of the message.

## Onboarding a repo

1. `bash scripts/verify-requirement-adoption.sh --repo <dir> --print-manifest >
   <dir>/.claude/requirements.json`, then add `component`, review it, and commit
   it. Un-ignore and protect it the way this repo does.
2. Annotate tests with `# @verifies REQ-<id>` and name them
   `REQ-<id>: <assertion>` (the release write-back's parser requires the leading
   token — `scripts/validate-config.sh` lints that contract).
3. While the repo is on R1 `adopting`, the gate **announces**. Promotion to R2
   is a tracked change, not an edit nobody reviewed — see
   `docs/governance-profile.md` § Demotion and promotion.
