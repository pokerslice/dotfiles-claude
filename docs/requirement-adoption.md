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
HARNESS="$(cd -P ~/.claude/skills/drain/../../.. && pwd)"   # the harness checkout
ADOPT="$HARNESS/scripts/verify-requirement-adoption.sh"
bash "$ADOPT" --repo <dir>                   # check
bash "$ADOPT" --repo <dir> --print-manifest  # regenerate
```

Run it with **bash**, and from the **harness checkout** — derived as above from
the installed drain skill link (`SKILL.md` § Ports), because `install.sh`
projects no `scripts/` directory into `~/.claude`. `sh`/`zsh` exit `64` by
design; a cwd-relative spelling would resolve to the *target's* copy, and a repo
that supplies the checker grades itself. If `$ADOPT` does not exist, that is a
**STOP**, never a skip.

## Enforcement surface — what this is and is not

This is a **script the drain is instructed to run**, not a hook that fires
whether or not anybody remembers. An agent that skips § 0 step 4 is still
indistinguishable from one that ran it — which is a weaker form of the very
anti-pattern REQ-636 names. It is the same residual gap every other § 0
preflight check has (`check-batch-belongs.sh`, the live-board check), so it is
not a regression, but it is also not something this page will claim is closed.
**Hook-level enforcement is tracked as AB#684.** What *is* mechanical today:
once invoked, the refusal cannot be argued with, silenced (`--quiet` cannot
suppress a warning or a refusal), or satisfied by an empty or unreadable
manifest.

## The two artifacts

| Artifact | Where | What it is |
| --- | --- | --- |
| **Requirements manifest** | `.claude/requirements.json` | The requirement ids this component commits to verify. |
| **Tests that name their requirement** | test files under the repo's test roots | Either naming form the release write-back recognizes — see below for what release actually *scores*, which is narrower. |

`.claude/` rather than `tests/` or `docs/` because it is the one directory a
harness-onboarded repo is guaranteed to have, and because the manifest is a
governance declaration — it belongs next to `.claude/gate.json`, which is read
by the same preflight. In this repository both files are excepted from the
`.claude/*` ignore rule and both are declared `protected`: an untracked
declaration governs only the machine that happens to have a copy.

### How a test names its requirement — BOTH forms count

`scripts/record-verification.sh`'s **primary** harvest is the TAP *result name*,
`^(ok|not ok) N REQ-NNN:` — i.e. a test **declared** with a leading `REQ-NNN:`.
The `# @verifies` comment is only its *secondary* fallback. An earlier version of
this gate recognized only the comment, which made it refuse requirements this
repository's suite really does name: `tests/harness/forge-conformance.bats`
names **REQ-553** in three test declarations and carries no comment. Three forms
are recognized, and the grammar lives in exactly one place (`_ADOPT_ANNOTATION`
in the checker):

```
# @verifies REQ-553     // @verifies REQ-553     /* @verifies REQ-553     -- @verifies REQ-553
@test "REQ-553: the port rejects an unsupported capability" { ... }
it("REQ-553: ...")   test('REQ-553: ...')   describe("REQ-553: ...")
```

The **comment form counts only as a comment**: optional indentation, then a
comment leader — `#`, `//`, `/*`, `*` (a block-comment continuation), `--` or
`;`, each repeatable — then the token, anchored at **line start**. A string that
merely contains the token (`const s = "x @verifies REQ-7"`, or a JSON value) is
not an annotation, and there is one annotation per line. Forms 2 and 3 are
anchored to a test **declaration**, not to any quoted string starting
`REQ-NNN:` — an assertion inside a test that merely mentions an id must not mint
evidence for it. Form 3 must also **start its line** (after indentation): the
call shape anywhere else on a line — `name = 'it("REQ-7: x")'` in a TOML
fixture, or inside a string literal in a real test file — is not a
declaration. So `it.only(…)`, `await test(…)` or `x; it(…)` are not recognized
either; name such a test with a leader-prefixed `@verifies` comment.

**What the release write-back actually scores is narrower than what this gate
accepts.** `release.yml` passes no `--test-results`, so
`record-verification.sh` runs `bats tests/requirements/` only, and its fallback
harvest is anchored to `^# @verifies` under `tests/requirements/`.
`forge-conformance.bats` lives in `tests/harness/` and is therefore
**never scored at release**. So `adopted: true` can include requirements the
release write-back never posts a result for: adoption is a claim about the
suite, not a promise of a release Pass.

### Only test FILES are scanned, and never the manifest

The harvest is restricted to files whose names match the test-file contract —
`*.bats`, `*_test.*`, `*.test.*`, `test_*`, `*_spec.*`, `*.spec.*`, `*Test.*`,
`*Tests.*`, `*Spec.*` — **except** data and document extensions, which are never
scanned whatever the file is called: `.json .yaml .yml .md .txt .csv`, matched
case-insensitively. `.git/` and `.claude/` directories are pruned, and the
manifest file itself is excluded — by path **and by inode**, so a hard link to
the manifest under a test-file name is refused by name. **A manifest that is a
symlink is refused outright**, dangling or not. **A declared root that contains
the manifest is refused by name**, which is what refuses `test_roots: ["."]`
whenever the manifest sits at the default location.

None of these is tidiness; each one was a measured `adopted: true`:

- a repo containing **exactly one file** — its own manifest, whose entries
  carried `"note": "@verifies REQ-636"`, with `test_roots: ["."]`. Both set
  directions below were satisfied by the same attacker-authored file, so
  checking both could not help: the manifest was its own evidence;
- `tests/fixtures.test.json` holding `{"note": "@verifies REQ-7"}`,
  `tests/test_data.yaml` holding `it("REQ-7: fabricated", x)`, and
  `tests/NotesSpec.md` holding the prose "This repo @verifies REQ-7 by
  inspection." — each name satisfies the test-file contract, so only the
  extension exclusion and the line-start anchors refuse them. (An earlier
  version of this page and of the checker's header **described** those two
  controls before the code had them; an independent review caught it);
- `.claude/requirements.json` as a **symlink** to a real test file whose text is
  a valid manifest and also declares the id it lists — only the manifest's
  directory was resolved, so the path exclusions compared against the link and
  the target was harvested as its own evidence.

The report also lists `annotated_files`, so a reviewer can see at a glance when
the "evidence" is one data file.

### What the harvest is and is not — a FLOOR, not an authenticity proof

These constraints close the **self-referential** loop: the manifest can no
longer be read as proof of itself. They do **not** establish that the evidence
is authentic, and nothing here claims they do:

- **A forged annotation inside a correctly named test file still counts** —
  `// @verifies REQ-7` in `tests/anything.test.js`, or a declared
  `it("REQ-7: ...")` that asserts nothing.
- **The extension rule is a six-entry BLOCKLIST, and only that.** Any file whose
  name fits the contract and whose *final* extension is not `.json .yaml .yml
  .md .txt .csv` is scanned, and in it any line that fits the grammar counts.
  That includes a leader-prefixed line in a doc-like or data-like file the
  blocklist does not name: `# @verifies REQ-7` (a heading) or
  `* @verifies REQ-7` (a list item) in `tests/NotesSpec.rst` or
  `tests/NotesSpec.markdown`, the same in `tests/fixtures.test.jsonc`,
  `tests/fixtures.test.json.` (trailing dot) or `tests/test_data.yaml.bak`, and
  a line-start `it("REQ-7: x")` in any of them. Switching to an extension
  *allowlist* would close this; that is a policy decision this gate has not
  made.
- **A skipped test still counts** — `@test "REQ-7: x" { skip "later"; }` mints
  evidence here, because this checker never runs the suite.

The gate answers "does this repo's suite *claim* to cover these requirements",
not "do these tests pass" and not "is this claim honest".
`record-verification.sh` is what scores actual results, and it refuses to count
a TAP `SKIP`/`TODO` as a Pass (AB#538) — within the narrower scope above.

Vendored trees (`node_modules`, `vendor`, `.venv`) are **not** pruned: importing
a dependency's tests as evidence would require that dependency to use this
repo's `REQ-NNN` convention, so it is a cost-and-noise question rather than a
bypass. A repo with a large vendor tree should declare narrower `test_roots`.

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
with a string **`id`** of the form `REQ-<1 to 18 digits>`; extra keys are
ignored, which is what lets the manifest carry titles, owners or notes for
humans without the checker growing an opinion about them. The **digit bound** is
not cosmetic: shape alone (`REQ-[0-9]+`) accepted a 1.1-million-digit id as
"well formed", which then flowed into the report builder and overflowed its
argument list.

`test_roots` entries must be relative, must contain **only printable ASCII**,
must not traverse with `..`, must resolve inside the repo, must not contain the
manifest, and must not duplicate or nest inside one another. The printable-ASCII
rule is deliberately strict: a path this gate cannot safely echo in a diagnostic
is one it refuses rather than guesses about. At most 64 roots are accepted.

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

### `warn` means two different things, and they are said differently

Read **`.adoption_deviation`**, not just `.adoption`:

- `false` — the profile *prescribes* `warn` (R1 `adopting`). This is the
  declared adoption phase: "a rung somebody renews, not one a repo quietly
  stays on".
- `true` — `warn` is an **override below** the profile's prescribed `enforce`.
  An R3 `regulated` repo carrying `{"dials":{"adoption":"warn"}}` resolves this
  way, and calling it "the declared adoption phase" was false on both halves: it
  is a **single-dial downgrade of a stricter repo**, and a deviation the batch
  gate must present. The checker says exactly that, and surfaces
  `.adoption_profile_value` and the resolver's own `.posture_warnings` alongside
  it.

### Exit codes

| Exit | Meaning |
| --- | --- |
| `0` | Adopted — or incomplete under `adoption=warn`, announced on stderr. The report's `.adopted` / `.missing` still show the gap, so exit 0 never has to be read as "all clear". |
| `3` | Incomplete under `adoption=enforce` — the governed work is refused, and the missing artifacts are named. |
| `64` | Usage error, **or the wrong shell**: not bash, or bash in POSIX mode (`sh script`). |
| `65` | **Could not determine**: no jq, an unreadable `--repo`, a missing resolver, a posture the resolver refuses to resolve, or an internal step that failed. This is not "nothing to check, proceed" — it stops the caller exactly like a refusal. |
| anything else | **A STOP, never a pass.** `127` means the script is absent — the usual cause is a cwd-relative spelling resolving into the target repo or into `~/.claude/scripts/`, which does not exist. A crash is not an opinion about adoption. |

That last row is a rule because its absence has already cost twice: invoked as
`sh verify-requirement-adoption.sh`, bash ran in POSIX mode, the process
substitutions failed to parse, and bash 3.2 reported the error and **exited 0** —
the one status a caller reads as "adopted, proceed", for *any* repo. And an
oversized manifest overflowed the report builder's argument list and exited
`126`/`1` with empty stdout and no `drain[adoption]:` line at all. Both are
fixed; the written rule is what stops the next one being read as a pass.

`--quiet` suppresses **only** the success line. A warning, a refusal and a stop
are never silenceable — a flag that could delete them would delete the whole
point of `adoption=warn`.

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
  keys **directly** inside each `requirements[]` entry — exactly the two levels
  the checker reads, and no deeper. So
  `{"requirements":[{"id":"REQ-1","meta":{"k":1,"k":2}}]}` passes today. That is
  correct while nothing reads `meta`, and becomes a real hole the moment a
  consumer does (AB#647 is the first candidate): **widen the depth in the same
  change that starts reading a nested field.** Array *indices* are not counted,
  so two legitimate requirements are never mistaken for a duplicate.
- **More than one top-level JSON value.** `{…} {…}` is a valid jq stream; only
  the last would be read.
- **An empty or whitespace-only file.** It holds no JSON value at all, and every
  shape probe over no input succeeds vacuously.
- **A non-object root, a directory, an unreadable file** — each says which,
  rather than blaming the syntax for a permission problem.
- **A `test_roots` entry carrying a newline.** `["tests\n.claude"]` used to read
  as *two* roots — pulling `.claude`, where the manifest lives, into the scan —
  while a reviewer saw one. Roots are now read one jq call at a time (`read`
  consumes `\n` as a delimiter and drops `\0` outright, so no single-pipeline
  read can be correct here) and their shape is checked **in jq**, before the
  value reaches any shell construct that could mangle it.

### An incomplete scan is diagnosed, not reported as "no annotations"

If `find` cannot read a directory, or a candidate test file is unreadable, the
report carries `scan_incomplete: true` and `unreadable_candidate_count`, and the
message says the scan did not complete rather than claiming the suite names no
requirement. The distinction matters because the wrong message is *actionable in
the wrong direction*: an operator told "no test carries an annotation" might
plausibly go and edit the manifest. `scan_incomplete` also forces
`adopted: false`, so the ambiguity can never resolve to a pass.

(grep's own exit status is deliberately **not** consulted: `xargs` collapses
"no match" (1) and "error" (2) into 123, so it cannot tell them apart and must
not pretend to. Incompleteness is measured from `find`'s status and an explicit
readability check instead, both of which are unambiguous.)

## The target repo is untrusted

The point of the check is that it may be pointed at a repository nobody has
reviewed, so:

- **The resolver that decides the severity is the harness's own copy**,
  addressed from the checker's **symlink-resolved** real location. `BASH_SOURCE[0]`
  is whatever name the caller used and bash does not resolve it; `pwd -P`
  resolves the directory a script is reached *through*, not the script file. So
  a symlink at `<target>/scripts/verify-requirement-adoption.sh` pointing at the
  harness made the harness root resolve to the **target**, and the target's own
  `scripts/governance-profile.sh` was then *executed* — arbitrary code plus an
  attacker-chosen severity. The resolved `harness_root` is now reported, so a
  caller can see which tree answered.
- **Running out of the tree under judgement is legitimate but never silent.**
  `harness_is_target: true` is the self-check (this repo checking itself, or a
  repo that vendors the harness), and it is announced. It is *not* refused,
  because refusing it would refuse the dogfood; the control over *which copy
  runs* is the invocation path (`$ADOPT`, `SKILL.md` § Ports), and the drain
  **stops** when `harness_is_target` is `true` for a repo that is not the
  harness checkout itself, or when `harness_root` is not `$HARNESS`.
- **The checker's own path is resolved byte-exactly, then proved.** Link
  targets are read with `readlink -n` behind a sentinel, because `$(readlink …)`
  strips trailing newlines: a link to `decoy<LF>` used to resolve to a planted
  plain file `decoy`, which put the harness root — and so the resolver that
  runs — in the target. The resolved path must then be the running file (`-ef`),
  or the check stops (`65`) rather than choose a tree.
- **Declared `test_roots` are untrusted paths.** Each must be relative,
  printable-ASCII only, free of `..` segments, an existing directory, must
  **resolve** (`pwd -P`) inside the repo, must not contain the manifest, and must
  not duplicate or nest inside another root — so a root reached through a
  symlink cannot present somebody else's annotated suite as this repo's
  evidence, and a nested pair cannot double-count its own. An invalid root is a
  *named finding*, never a silently dropped one: dropping it would shrink the
  scanned surface to nothing and read as "no annotations".
- **Nothing read from the manifest is interpolated into a shell command.** Roots
  reach `find` as argv elements; every jq call passes values with `--arg`.
- **Large lists never reach an argv.** The report is built with `--slurpfile` /
  `--rawfile` from temp files. Passing a megabyte of attacker-chosen ids as
  `--argjson` overflowed `ARG_MAX` and crashed with an undocumented status, an
  empty stdout and no message. Only bounded scalars are arguments now, and every
  remaining top-level command substitution is routed through the named 65 stop.
- **Values echoed into a diagnostic are sanitized** — control characters
  stripped and length bounded — so a crafted key cannot forge a second
  `drain[adoption]:` line, repaint a terminal, or bury the rest of the message.
  The *message* is not truncated, only the untrusted values inside it.

## Onboarding a repo

1. `bash "$ADOPT" --repo <dir> --print-manifest > <dir>/.claude/requirements.json`
   (`$ADOPT` derived as at the top of this page), then add `component`, review
   it, and commit it as a regular file — a symlinked manifest is refused.
   Un-ignore and protect it the way this repo does.
2. Name each test `REQ-<id>: <assertion>` (the form the release write-back
   scores off the TAP line — `scripts/validate-config.sh` lints that contract
   for `tests/requirements/` only, never repo-wide, so a correctly named test
   elsewhere satisfies this gate without that lint ever seeing it), and/or
   carry a `# @verifies REQ-<id>` comment. Either satisfies this gate.
3. While the repo is on R1 `adopting`, the gate **announces**. Promotion to R2
   is a tracked change, not an edit nobody reviewed — see
   `docs/governance-profile.md` § Demotion and promotion.
