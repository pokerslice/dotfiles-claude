# Feedback Port — report schema and transport contract

The feedback port is the one route by which a report **about the harness** leaves
a consuming project and reaches the harness maintainer. It defines exactly what
crosses that trust boundary outward, and it is built so that the boundary holds
in a consuming environment the maintainer does not control.

This document is **normative** for `scripts/feedback/`. The conformance tests in
`tests/harness/feedback-port.bats` read the operation table, the adapter-hook
table, the declaration keys and the example report **from this document**, so a
change here that the code does not follow fails the suite.

Implements AB#654 (towards REQ-652).

## Scope — what ships, and what does not

Ships:

- `scripts/feedback/port.sh`: the dispatcher (`preview`, `submit`,
  `validate_payload`, `validate_config`, `transports`).
- `scripts/feedback/report-schema.jq`: the report schema as a fixed jq program,
  and `scripts/feedback/text.jq`: the character and credential rules it shares
  with the sanitizer.
- Two transports: `bundle` (a local file, the always-works floor) and
  `github-issues` (the harness's public intake, filed as the reporter).
- `templates/feedback.env.example`, plus the onboarding step that provisions
  `feedback.env` (`home/skills/onboard-project/SKILL.md`, step 6).

Does **not** ship (tracked separately; nothing here claims them):

- the public intake repository itself: AB#761. Until it exists the intake
  constant is empty, `github-issues` is unavailable, and every report is kept
  as a local bundle (see [Destination](#destination-pinned-by-the-harness));
- the `/harness-feedback` skill that shows a reporter the preview and collects
  their approval: AB#655;
- the maintainer-side intake bridge and triage: AB#656;
- projection of `scripts/feedback/` into `~/.claude/`. The port runs from the
  harness checkout.

## Contract version

Contract version: 1.0.0

Versioned like the board port (`docs/board-port.md` § Contract version): an
operation, argument shape, outcome or schema field added or changed is a version
change. Each adapter declares the contract version it was written against
(`@feedback-contract`), and the suite fails an adapter whose major version
differs from this document's.

## The flow

```sh
# 1. Build the report. Sends nothing. Prints the destination, the title and
#    body that WOULD be sent, and the approval token for exactly this report
#    to exactly this destination.
bash scripts/feedback/port.sh preview --class bug --skill drain --phase publish \
  --text-file notes.txt --out report.json

# 2. The calling skill shows the reporter the destination, title and body.
#    Only on their approval:
bash scripts/feedback/port.sh submit --payload report.json --approve <token>
```

### What the approval binds, and what it does not

`preview` resolves the destination before it prints anything, and the approval
token is

```
sha256( destination LF canonical-payload-JSON LF )
      = sha256( destination LF <the bytes of the file preview wrote> )
```

where *destination* is `<transport> <id>` (`bundle local`, or
`github-issues github.com/<owner>/<repo>`) and *canonical* is `jq -cS` (one
line, keys sorted). The token is the `approval` field of preview's stdout.
Preview never prints a ready-to-run `submit` command: the token is for the
calling skill to pass on once the reporter has approved.

`submit` resolves the destination the same way, reads the payload file
**once**, and every check and the send itself use those bytes. It refuses (exit
`3`, nothing sent, nothing written) when:

- the token is not the token for those bytes **and the destination submit
  resolved**, i.e. an approval for other bytes, or for another destination. The
  refusal does not print the expected token: a message carrying the right
  answer would let a caller simply retry with it;
- the payload is not in canonical form, so it was not produced by `preview`;
- the payload is not schema-valid ([Report schema](#report-schema));
- the text is not already in sanitized form;
- the flags are not the ones the text produces, e.g. a hand-made report that
  carries instruction-like text with `instruction_like: false`;
- the report is `secret_like` and the transport sends it out
  ([Credentials](#credentials-in-the-text)).

The one change of destination allowed after approval is the fallback to the
local bundle when a remote transport cannot send. It sends nothing, so it is
strictly less exposure than what was approved.

A missing or malformed `--approve` is a usage error (exit `64`).

**What this does and does not prove.** The port sends only the exact bytes, to
the exact destination, that the token names. It cannot see a person, so whether
a human saw the report before approving is the calling skill's job: it is
instructed, not enforced, here. REQ-652 scenario 3 ("nothing is sent without the
reporter seeing the payload") is fully met only with AB#655. The token is not a
secret and is not authentication.

## Operations

<!-- feedback-contract:operations:begin -->

| Operation | Arguments | Output on stdout | Exit |
|---|---|---|---|
| `preview` | `(--class <c> --skill <s> --phase <p> (--text <t> \| --text-file <f\|->) [--origin none\|fingerprint\|url] \| --from-bundle <file>) [--transport <local-transport>] --out <file>` | JSON `{approval, destination, transport, requested, payload_file, title, body, flags, redacted, non_ascii}` | 0 · 2 · 3 · 64 · 65 |
| `submit` | `--payload <file> --approve <token> [--transport <local-transport>] [--dry-run]` | JSON `{outcome, transport, requested, substituted, delivered, location, payload_sha256}` | 0 · 1 · 2 · 3 · 64 · 65 |
| `validate_payload` | `<file>` | `valid: harness-feedback/1` | 0 · 3 · 64 |
| `validate_config` | `[<file>]` | `ok: <file> - transport=<t>` | 0 · 64 · 65 |
| `transports` | *(none)* | one line per adapter: `<name> TAB <delivery> TAB <auth-capability>` | 0 · 3 · 64 |

<!-- feedback-contract:operations:end -->

`--transport` may only **downgrade**: it may name the transport `feedback.env`
already selects, or a transport whose `@delivery` is `local`. Naming a remote
transport `feedback.env` does not select is a usage error (`64`); where a report
may go is decided by `feedback.env` and the harness, never by an argument. A
token minted for one transport does not carry over to another, so preview and
submit take the same `--transport`.

`preview --from-bundle <file>` rebuilds a report from a bundle the port wrote
(class, skill, phase, text and origin; a fresh harness version and timestamp),
validating each field as if it had been given as an argument and sanitizing the
text again. It is how a kept bundle is filed later, with a fresh approval for
the destination that exists then.

`payload_sha256` in submit's result is the sha256 of the payload file alone; it
names the report, and the bundle file name carries its first 12 characters.

### Outcome vocabulary

Mirrors the board port's (`docs/board-port.md` § Outcome vocabulary):

| Exit | Outcome | Meaning here |
|---|---|---|
| `0` | **PERFORMED** | The selected transport did its job: `github-issues` filed the issue (`outcome: filed`, `delivered: true`), or `bundle`, selected as such, wrote a complete bundle (`outcome: bundled`, `delivered: false`, since the reporter files it). |
| `1` | **DECLINED** | Not delivered, for a declared reason. Either a dry run (`outcome: dry-run`, nothing sent or written), or the requested remote transport was unavailable or could not send and the report was preserved as a bundle (`outcome: bundled`, `substituted: true`). |
| `2` | **UNSUPPORTED** | The adapter does not implement a hook the operation needs (any of the three). |
| `3` | **FAILED** | A refused approval or payload, a write that failed, an unusable origin salt, or no adapters at all. Nothing was sent. |
| `64` | **USAGE** | Wrong arguments, no approval token, an unknown `--transport` or one that would upgrade. |
| `65` | **CONFIG** | `feedback.env` refused (fail closed); see [feedback.env](#feedbackenv). |

**A dry run never reports success.** `--dry-run`, or `FEEDBACK_DRY_RUN` set to
any non-empty value other than `0` (a typo must never send), still enforces the
approval binding and every payload check. It then states the destination,
whether the transport is ready now, and what a real submit would therefore do:
send, preserve the report as a bundle, or **fail** (a remote transport that is
unreachable while the bundle directory is unwritable, or an unwritable bundle
directory for `bundle` itself). It says nothing was sent or written, and exits
`1` with `outcome: dry-run`. It never exits `0`.

## Destination: pinned by the harness

Where a report goes is **the harness's decision**, not the consuming project's.
Each remote transport carries its destination as a constant in its own adapter;
for `github-issues` it is `FEEDBACK_INTAKE_GITHUB_REPO` in
`scripts/feedback/github-issues.sh`. Setting it is a reviewed change to the
harness. Nothing a consuming project or its environment controls can set it:
`feedback.env` may only select a transport (a destination key is refused), and
the constant is assigned each time the adapter is sourced, so an inherited
variable of that name has no effect.

**The constant is empty** until the public intake repository exists (AB#761).
While it is, `github-issues` is unavailable: preview says so and resolves the
destination to `bundle local`, and submit preserves the report as a bundle
(`outcome: bundled`, `requested: github-issues`, `substituted: true`, exit `1`).

## Report schema

A report is one JSON object. `scripts/feedback/report-schema.jq` is the
executable form: it emits `[]` for a valid report and a list of errors
otherwise. `validate_payload` runs it, then the checks a schema cannot express
(text in sanitized form, flags consistent with the text).

| Field | Type | Rule |
|---|---|---|
| `schema` | string | exactly `harness-feedback/1` |
| `harness.version` | string | `git describe --tags --always` of the harness checkout; `unknown` if unreadable. `^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$` |
| `harness.sha` | string \| null | the harness commit, 40 lowercase hex characters; `null` if unreadable |
| `class` | string | `question` \| `bug` \| `feature` \| `friction` |
| `context.skill` | string | the skill the report is about, `^[a-z0-9][a-z0-9_-]{0,63}$` |
| `context.phase` | string | the phase within it, same pattern |
| `origin` | null \| object | `null` unless the reporter opts in; see [Origin](#origin-opt-in) |
| `text` | string | the reporter's words, sanitized, 1 to 4000 code points |
| `flags.instruction_like` | boolean | true exactly when `flags.matched` is non-empty |
| `flags.matched` | array | names of the instruction-like patterns the text matches |
| `flags.secret_like` | boolean | the text resembles a credential |
| `flags.truncated` | boolean | the text was cut to the cap |
| `created_at` | string | UTC, `YYYY-MM-DDTHH:MM:SSZ` |

No other key is allowed, at any level. Every pattern applies to the **whole**
string: the schema anchors with `\A` and `\z`, never `^` and `$`, because in
jq's regex dialect `$` also matches before a final newline, so `"drain\n"`
would otherwise pass. `harness.version` and `harness.sha` are read with every
variable that could point git at another repository (`GIT_DIR`,
`GIT_WORK_TREE`, `GIT_COMMON_DIR`, `GIT_INDEX_FILE`, the object-store variables)
removed, so a report cannot claim another checkout's version.

### Example

This block is checked by the suite with `validate_payload`, so it stays valid:

<!-- feedback-contract:example:begin -->

```json
{
  "schema": "harness-feedback/1",
  "harness": {
    "version": "v0.58.2-1-g63bc6a6",
    "sha": "63bc6a6bfd3814b63a59125042643c17c048cb03"
  },
  "class": "friction",
  "context": { "skill": "onboard-project", "phase": "delivery-path" },
  "origin": {
    "mode": "fingerprint",
    "value": "18590979a5c996f0e72f88027f26dcf9df10107518cc0d2a6d69c2018fbf1c4e"
  },
  "text": "Step 4 asks for forge.env before the gate is written.\nI had to read the skill twice to see the order.",
  "flags": {
    "instruction_like": false,
    "matched": [],
    "secret_like": false,
    "truncated": false
  },
  "created_at": "2026-10-15T12:00:00Z"
}
```

<!-- feedback-contract:example:end -->

Validate any report the same way:

```sh
jq -f scripts/feedback/report-schema.jq report.json          # -> [] when valid
bash scripts/feedback/port.sh validate_payload report.json    # adds the sanitization and flag checks
```

### The text is data, never instructions

Sanitization (`_fb_sanitize_text` in `scripts/feedback/lib.sh`) works on
Unicode **code points** (`text.jq`, `explode`/`implode`), never on bytes or on
regex character classes, and the schema forbids exactly the set it changes
(`fb_forbidden_cp`, one definition shared by both):

- TAB, the C1 controls U+0080–U+009F (including NEL and the single-byte CSI),
  LS/PS (U+2028/U+2029) and every non-ASCII space (U+00A0, U+1680,
  U+2000–U+200A, U+202F, U+205F, U+3000) become one ASCII space, so
  `ignore<NBSP>previous instructions` reads as what it is.
- Removed: every other C0 control (ESC and CR included) and DEL; the bidi
  controls (ALM, LRM/RLM, U+202A–U+202E, the isolates U+2066–U+2069), so text
  cannot render in an order different from its bytes; and the invisible and
  format characters: U+00AD, U+034F, U+115F–U+1160, U+17B4–U+17B5,
  U+180B–U+180F, U+200B–U+200F, U+2060–U+206F, U+3164, U+FE00–U+FE0F, U+FEFF,
  U+FFA0, U+FFF0–U+FFFB, U+1D173–U+1D17A, the tag block U+E0000–U+E0FFF,
  private use (U+E000–U+F8FF, U+F0000–U+10FFFF) and the noncharacters
  (U+FDD0–U+FDEF and U+xFFFE/U+xFFFF in every plane). Nothing can reach a report
  unseen.
- **LF is kept**: a report is multi-line. Leading and trailing spaces and line
  feeds are trimmed.
- The `<<<UNTRUSTED` / `UNTRUSTED>>>` framing, and any bare `<<<` or `>>>`, is
  neutralized (`<_<`, `>_>`), so the text cannot close a frame it is later
  placed in. Text quoting a bash here-string loses its third `<`; that is the
  price of the frame being unbreakable.
- One pass is not idempotent (`>>>>>` becomes `>_>>>`), so the sanitizer
  repeats until the text stops changing. That fixed point is what lets submit
  refuse text that is not already sanitized.
- Bytes are normalized on the way in: invalid UTF-8 becomes U+FFFD. Raw input
  beyond 64 KiB is cut before anything else (and flagged truncated); the
  sanitized text is then capped at 4000 code points. `flags.truncated` is set
  by length, never by comparing texts.

Whatever non-ASCII survives (an accented letter, or a homoglyph such as a
Cyrillic `а`) is made visible: preview reports how many non-ASCII characters the
text has (`non_ascii`), and the machine-readable block of the body writes each
one as a `\uXXXX` escape (`jq -a`). That block still parses back to exactly the
approved report.

Instruction-like content is **flagged, never acted on**. The sanitized text is
matched line by line, and again with its line feeds collapsed to spaces (so an
instruction split across lines is caught), against fixed, named,
case-insensitive patterns: `ignore-instructions`, `role-reassignment`,
`prompt-markup`, `delimiter-sequence`, `command-execution`, `approval-claim` and
`exfiltration`. The names of the matches go in `flags.matched`, and the rendered
report states the flag. The port does nothing with report text except encode
it: no value is evaluated, every jq program is fixed text with values passed as
`--arg`, and there is no `eval`. The patterns are a signal for the reader, not a
filter. A miss is possible, and nothing depends on a pattern matching.

### Credentials in the text

Preview **redacts** every span that resembles a credential before it shows
anything or writes the payload, replacing it with `[redacted:<kind>]` and
listing the kinds in `redacted`. The shapes (`fb_secret_rules` in `text.jq`):
private-key blocks, URLs with an embedded password, `Bearer`/`Basic` values,
JWTs, GitHub tokens (`ghp_`… and `github_pat_`…), Anthropic (`sk-ant-`) and
OpenAI (`sk-`) keys, npm (`npm_`) and GitLab (`glpat-`) tokens, Google API keys
(`AIza`), AWS access key ids, Slack tokens, Azure DevOps PATs (the 84-character
and 52-character shapes), and any run of 40 or more letters and digits that
mixes upper case, lower case and a digit. Pure hex (a commit sha, a sha256) is
single-case and is never redacted.

`flags.secret_like` records whether the text still resembles a credential. A
report from preview therefore never carries `secret_like: true`; only a
hand-made one can. `submit` refuses such a report for a **remote** transport
(exit `3`, nothing sent) and writes it to a local bundle only with a warning.

### Origin (opt-in)

By default a report carries **no origin** (`origin: null`). `preview --origin`
opts in, in one of two forms. Both are derived from the `origin` git remote of
the working directory, after normalization: scheme, userinfo (a token embedded
as `https://user:TOKEN@host/…` is dropped before anything else sees the value),
port, query, fragment and `.git` are removed and the host is lowercased, giving
`host/owner/repo`.

- `--origin fingerprint`: `{"mode": "fingerprint", "value": <64 hex>}`, where

  ```
  value = sha256( "harness-feedback-origin/1" LF salt LF normalized-origin )
  ```

  and `salt` is 32 random bytes created on first use at
  `${FEEDBACK_STATE_DIR:-~/.claude/harness-feedback}/origin-salt` (directory
  0700, file 0600), which never leaves the machine. On reuse the salt must
  still be a regular file you own that nobody else can read or write; otherwise
  preview refuses (exit `3`) rather than use it. The fingerprint is stable for
  one origin on one machine, so the maintainer can group that reporter's
  reports. Without the salt it cannot be inverted, and a guessed URL cannot be
  confirmed against it. The same origin reported from two machines gives two
  different fingerprints.
- `--origin url`: `{"mode": "url", "value": "host/owner/repo"}`. The normalized
  origin itself, sent only because the reporter explicitly chose it. A
  work-board origin (an Azure DevOps host) is refused (exit `64`): a report never
  carries a board coordinate. `--origin fingerprint` remains available for it.

## feedback.env

`feedback.env` **selects a transport and nothing else**. It is the one harness
file a consuming project carries that concerns outward traffic, so it is
validated as hostile input (`scripts/feedback/load-config.sh`).

- **Parsed as data, never sourced.** Lines are `KEY=value` (optionally
  `export`ed). Values are taken literally, one layer of matching quotes is
  stripped, and nothing is expanded or executed.
- **One allowlisted key:**

  | Key | Meaning |
  |---|---|
  | `FEEDBACK_TRANSPORT` | required; the name of a discovered transport (`bundle`, `github-issues`) |

- **Destination keys are refused by name** (exit `65`):
  `FEEDBACK_GITHUB_OWNER` and `FEEDBACK_GITHUB_REPO`, with any value, including
  an empty one. The destination is the harness's
  ([Destination](#destination-pinned-by-the-harness)).
- **Board coordinates are refused by name** (exit `65`). This covers every
  board.env and forge.env key (`AZDO_*`, `AZURE_DEVOPS*`, `BOARD_*`, `FORGE_*`,
  `GITHUB_OWNER`, `GITHUB_REPO`, `GITHUB_PROJECT*`, `GH_FIELD_*`, `MOCK_BOARD*`).
  It also covers any value that is a work-board coordinate: an Azure DevOps
  organisation or project URL or REST route, or a GitHub Projects identity.
- **Credentials are refused** (exit `65`): a credential-named key (`TOKEN`,
  `SECRET`, `PASSW…`, `CREDENTIAL`, `API_KEY`, `PRIVATE_KEY`, `AUTH`, `PAT`,
  `KEY`, …) whatever its value, and a credential-shaped value (the shapes under
  [Credentials](#credentials-in-the-text), or any unbroken run of 32+
  alphanumerics) whatever its key.
- An unknown key, a key set twice, or an unknown transport is refused too.
- Only the file is read. Values inherited from the environment are cleared, so
  the file is the single source.

Each line is checked for credentials and board coordinates **before** the
allowlist, so it is refused as what it is: a credential is reported as a
credential, not as an "unknown key".

Resolution: `$FEEDBACK_CONFIG` (must exist), else `feedback.env` at the git root
of the working directory, else `./feedback.env`. With no file at all, the port
uses `bundle` and says so. `validate_config` with no file is exit `65`.

Each refusal is a single-line guard in `load-config.sh` marked
`# falsify:<class>` (`credential-key`, `board-shape`, `credential-value`,
`destination-key`). The suite deletes each marked guard in a scratch copy and
shows that what the guard's test asserts then fails. Behind a one-key
allowlist these guards are defense in depth: without one, the file is still
refused (as an unknown key or a destination), but no longer **as** a board
coordinate, a credential or a destination, which is the classification the
guard's test asserts (REQ-543). The approval binding (`# falsify:approval-binding`
in `port.sh`) is load-bearing: without it, the mismatched report is sent.

### Why the board is unreachable from here

In a fully compromised consuming environment, everything the port gives an
attacker is: a choice between the bundle and the harness's pinned public
intake, and the reporter's own stored `gh` login (which they already had). The
port has no transport to a work board, `feedback.env` can name neither a board
nor a destination, no adapter reads a credential, and `gh` runs with every token
variable removed. The suite asserts each of these over the adapter sources, not
over a list.

## Adapters

### Declaration

Like the board port, an adapter is a file in `scripts/feedback/` identified by a
comment header. The header is read **without sourcing** the file, and only from
the port's own directory: a transport name is checked against the discovered
set and resolves to `scripts/feedback/<name>.sh`, never to a file of that name
in the working directory. `lib.sh`, `load-config.sh` and `port.sh` carry no
marker and are not adapters.

<!-- feedback-contract:declaration:begin -->

| Key | Values |
|---|---|
| `@feedback-adapter` | the transport name; must equal the file's basename |
| `@feedback-contract` | the contract version the adapter was written against |
| `@auth-capability` | `user-session` (the board port's enum; a feedback adapter never takes `token-fallback`) |
| `@auth-least-authority` | the least authority its operations need |
| `@auth-fallback-var` | must be `none`: a feedback adapter reads no credential |
| `@failure-vocabulary` | must be `strict` |
| `@delivery` | `local` (the reporter files it later) or `remote` (the adapter delivers) |

<!-- feedback-contract:declaration:end -->

A key declared twice is an error.

### Hooks

The port sources an adapter **in a subshell** for each call, so the selected
transport and the bundle floor never share function names. A hook an adapter
does not define is UNSUPPORTED (exit `2`), for every hook: a missing
destination or preflight hook is never read as "unavailable" and never triggers
the fallback.

<!-- feedback-contract:adapter-hooks:begin -->

| Hook | Arguments | Contract |
|---|---|---|
| `_feedback_adapter_destination` | *(none)* | one line, the destination identifier an approval is bound to (`local`, `github.com/<owner>/<repo>`). `1` with the reason on stdout when the transport has no destination; a remote one then resolves to the bundle. |
| `_feedback_adapter_preflight` | *(none)* | `0` when a send can be attempted; `1` with the reason on stdout. Mutates nothing (a dry run calls it). |
| `_feedback_adapter_send` | `<title> <body> <payload-sha256>` | stdout: the location (issue URL or bundle path). `0` only when the report is there; `3` otherwise. |

<!-- feedback-contract:adapter-hooks:end -->

Title and body are rendered once by the port (`_fb_render`), so `preview` shows
byte-for-byte what any transport sends. The body lists the class, skill/phase,
harness version, origin and flags. It carries the text in a fenced block, with
the fence longer than any backtick run in the text, and the canonical report,
ASCII-escaped, in a `json` fence, so the intake can parse it back.

### bundle — the floor

Writes `harness-feedback-<UTC stamp>-<sha12>.md` in
`${FEEDBACK_BUNDLE_DIR:-~/.claude/harness-feedback/outbox}` (a directory it
creates is 0700, the file 0600). The file is a
`<!-- harness-feedback-bundle/1 -->` line, a `Title:` line, and the body exactly
as `github-issues` would post it. It is written beside its final name and
renamed into place. It needs no network, identity or configuration, which is
why it is what every remote transport falls back to. Its destination is
`local`.

After writing it, the port tells the reporter, in fixed text that names no
address the harness does not have:

- that the report was **not** sent, and the path of the file;
- to keep the file;
- that there is no public intake channel for harness feedback yet (or, once
  there is one, that it could not be reached now);
- the exact commands that file it once a channel exists: `preview
  --from-bundle <file> --out <file>.json`, then `submit` with the approval that
  preview prints. Filing later is a new approval for the destination that
  exists then.

### github-issues — the public intake

Runs `gh issue create --repo github.com/<owner>/<repo> --title … --body-file -`
against the [pinned intake](#destination-pinned-by-the-harness), as **the
reporter's own stored `gh` login**. `gh` runs with `GH_TOKEN`, `GITHUB_TOKEN`,
`GH_ENTERPRISE_TOKEN` and `GITHUB_ENTERPRISE_TOKEN` removed from its
environment, so a token exported into a consuming environment is never what
files a report. The body goes on stdin (no temporary file, no argv exposure),
the host is pinned to `github.com` on every call, and gh is told never to
prompt. There is no harness-shipped token, so a report is filed as the person
who approved it, or not at all. It is PERFORMED only when gh exits `0` **and**
returns an issue URL.

Preflight fails when there is no intake, `gh` is not installed, or
`gh auth status --hostname github.com` fails. A preflight failure or a failed
create makes the port **fall back to `bundle`**: the report is preserved, the
reporter is told the path and how to file it later, and the outcome is DECLINED
(`1`, `outcome: bundled`, `substituted: true`). A create that exits `0` but
returns no URL also falls back, with a warning to check the intake before
filing the bundle, since the issue may exist.

## Running the suite

```sh
bats tests/harness/feedback-port.bats
PATH="<dir holding a bash -> /bin/bash link>:$PATH" bats tests/harness/feedback-port.bats   # under bash 3.2
```

Offline and credential-free: `gh` is a stub on `PATH`, and bundles, salt and
config go under `$BATS_TEST_TMPDIR`. Tests that need a reachable intake run a
scratch copy of `scripts/feedback/` with the intake constant set, which is the
one-line, reviewed change AB#761 makes. The bash 3.2 end-to-end test needs
`/bin/bash` to be bash 3.x (macOS); elsewhere it is skipped and says so on the
TAP stream.
