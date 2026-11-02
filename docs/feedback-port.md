# Feedback Port — report schema and transport contract

The feedback port is the one route by which a report **about the harness** leaves
a consuming project and reaches the harness maintainer. It defines exactly what
crosses that trust boundary outward, and it is built so that the boundary holds
in a consuming environment the maintainer does not control, within the
[trust assumptions](#trust-assumptions) stated below.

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
- `templates/feedback.env.example` (it selects `github-issues`), plus the
  onboarding step that provisions `feedback.env`
  (`home/skills/onboard-project/SKILL.md`, step 6).
- `templates/feedback-intake/`: the intake repository's issue configuration
  and triage labels, which the maintainer applies by hand (see
  [Intake repository setup](#intake-repository-setup)).
- The `/harness-feedback` skill (`home/skills/harness-feedback/`), the calling
  skill: its `consent.sh` is the consent gate in front of `submit` (see
  [What the approval binds](#what-the-approval-binds-and-what-it-does-not)).
- The maintainer side (AB#656): `scripts/feedback/bridge.sh`, the intake
  bridge, and the intake triage pass of `/refine`
  (`home/skills/refine/SKILL.md` § 5). See [The intake bridge](#the-intake-bridge-maintainer-side).

Does **not** ship (nothing here claims it):

- projection of `scripts/feedback/` into `~/.claude/`. The port runs from the
  harness checkout.

The intake repository itself is not in this repository: creating, configuring
and moderating it is the maintainer's job
([Intake repository setup](#intake-repository-setup)). The harness only names
it, and no agent creates it or edits its settings.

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
the exact destination, that the token names. It cannot see a person. The
`/harness-feedback` skill's `home/skills/harness-feedback/consent.sh` is the
consent gate: `show` prints the reporter the destination, title and body (never
the token) and keeps a record of that payload; `send <id>` submits only a
payload that has a `show` record, with that record's own token, once, and only
within `FEEDBACK_PREVIEW_TTL` seconds of the show; `decline <id>` discards it
without calling the port, so a report declined before any send of it makes
zero transport calls (a send in flight, or one already made, cannot be
recalled: `decline` says so and exits `4`).
What the gate enforces is that a `show` record exists for the exact payload.
That a **person** saw the view and approved it is instructed by the skill, not
enforced: an agent can run `show` then `send` back to back. Nor can it stop an
agent that calls `port.sh submit` directly: the token remains the hard
boundary. The token is not a secret and is not authentication.

## Trust assumptions

The port trusts the process that runs it: its environment, its `PATH`, and the
shell running `port.sh`. Removing the token and configuration variables
(`GH_*`, `GITHUB_TOKEN` and kin) before `gh` runs, and the `GIT_*` repository
variables before the harness version is read, guards against values
**inherited by accident** (a token exported for another tool, a `GH_REPO` left
set), not against an attacker who controls that environment. Whoever can set
`BASH_ENV`, `PATH` or `CDPATH`, export a shell function, or write the `gh`
configuration under the reporter's `HOME` already runs code as the reporter,
and can send anything anywhere without the port.
What the port guarantees is what a report carries and where a run in a trusted
environment sends it.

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
(class, skill, phase, text and origin; a fresh harness version and timestamp).
It is how a kept bundle is filed later, with a fresh approval for the
destination that exists then. Nothing in a bundle is trusted: a file larger than
256 KiB is not read; the report comes from the **last** machine-readable block
(the text, which comes first, may quote one); each field is validated as if it
had been given as an argument (a field holding a control character is
refused); the origin must be `null` or exactly `{mode, value}` and pass the
same checks as at preview; and the text is sanitized, redacted and flagged
again, whatever flags the bundle claims. The one flag carried over is
`truncated: true`: a report already cut to the cap stays marked cut.

`payload_sha256` in submit's result is the sha256 of the payload file alone; it
names the report, and the bundle file name carries its first 12 characters.

The payload file preview writes at `--out` is mode `0600`.

### Passing the text

Prefer `--text-file -` (the text on stdin) to `--text <t>`. An argument is in
the process list, readable by every user on the machine, for as long as preview
runs; stdin is not. `--text` remains for a short, non-sensitive line typed by
hand. The `/harness-feedback` skill passes the reporter's text on stdin:
`consent.sh show` accepts it no other way.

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
harness. A consuming project cannot set it, and neither can a variable it
leaves in the environment: `feedback.env` may only select a transport (a
destination key is refused), and the constant is assigned each time the
adapter is sourced, so an inherited variable of that name has no effect. Within
the [trust assumptions](#trust-assumptions): an environment that runs code of
its own can do anything the reporter can.

<!-- DEFERRED: AB#877 (edit-history wording overstates permanence) -->
**The pinned intake is `pokerslice/harness-feedback`** on `github.com`
(AB#761). A report sent with `github-issues` becomes a **public** issue there,
opened as the reporter's own `gh` login. Preview names that destination
(`github-issues github.com/pokerslice/harness-feedback`) before anything is
sent, and the approval token is bound to it. What the reporter is told says it
plainly, in the port's preview note and in the `/harness-feedback` view and
question alike: the report is **published** as a public GitHub issue that
anyone can read, under their own `gh` login; they can close or edit it but not
delete it, and its edit history stays public.

The adapter still treats an empty constant as "no intake" (a defensive path; the
harness does not ship it that way): `github-issues` is then unavailable,
preview says so and resolves the destination to `bundle local`, and submit
preserves the report as a bundle (`outcome: bundled`, `requested:
github-issues`, `substituted: true`, exit `1`). The reason it gives carries the
stable token `(no-intake)`, which the bridge matches to tell "no intake" from a
malformed constant; the two change together. The token is in the note the
reporter sees too, which is harmless: it is the reason the transport is
unavailable.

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
| `class` | string | exactly one of `question` \| `bug` \| `feature` \| `friction` |
| `context.skill` | string | the skill the report is about, `^[a-z0-9][a-z0-9_-]{0,63}$` |
| `context.phase` | string | the phase within it, same pattern |
| `origin` | null \| object | `null` unless the reporter opts in; see [Origin](#origin-opt-in). A `url` value is at most 200 characters |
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
- The blank symbols U+2800 (braille pattern blank) and U+1D159 (musical null
  notehead), which render as an empty cell, also become one space.
- Removed: every other C0 control (ESC and CR included) and DEL, and, as of
  **Unicode 16.0**, every code point that is
  - a format character (General_Category `Cf`): the bidi controls (ALM, LRM/RLM,
    U+202A–U+202E, the isolates U+2066–U+2069), so text cannot render in an
    order different from its bytes; the zero-width characters and BOM; the tag
    characters; the Arabic, Syriac and Kaithi number and abbreviation signs
    (U+0600–U+0605, U+06DD, U+070F, U+0890–U+0891, U+08E2, U+110BD, U+110CD);
    the Egyptian hieroglyph format controls U+13430–U+1343F; the shorthand
    format controls U+1BCA0–U+1BCA3; the musical format controls
    U+1D173–U+1D17A;
  - `Default_Ignorable_Code_Point`: additionally U+034F, the Hangul fillers
    (U+115F–U+1160, U+3164, U+FFA0), U+17B4–U+17B5, the variation selectors
    (U+180B–U+180F, U+FE00–U+FE0F, U+E0100–U+E01EF) and the reserved ignorable
    ranges (U+2065, U+FFF0–U+FFF8, U+E0000–U+E0FFF);
  - private use (`Co`: U+E000–U+F8FF, U+F0000–U+10FFFF), or a noncharacter
    (U+FDD0–U+FDEF and U+xFFFE/U+xFFFF in every plane).

  The suite enumerates every one of those code points (and every `Zs`, `Zl`,
  `Zp` and C0/C1 control) from a fixed Unicode 16.0 range list and checks each
  is removed or becomes one space. That is the claim, and its limit: a code
  point assigned after Unicode 16.0, or an ordinary visible character that
  merely looks like another (a homoglyph), is not removed. What survives is
  counted and escaped instead (below).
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
  beyond 32 KiB is cut before anything else (and flagged truncated); the
  sanitized text is then capped at 4000 code points. `flags.truncated` is set
  by length, never by comparing texts. The 32 KiB bound exists because the
  text reaches jq as one environment string, Linux caps a single argument or
  environment string at 128 KiB, and redaction can expand text about 3x before
  the cap applies (`a://b:c@`, 8 bytes, becomes the 25-byte
  `[redacted:url-credential]`).
- Every text rule's cost is bounded by the raw cap (32 KiB): the trims work on
  code point indices, and every credential rule can start only at a fixed
  prefix or at the start of a run, so no rule backtracks across the text. It is
  not linear everywhere: with many matches, jq 1.6's global match and the
  rebuild of the redacted text cost O(text × matches). The suite checks, by CPU
  time, that each worst case scales linearly up to the cap, and that the most
  matches any text can have (one per 8 bytes) stay bounded there.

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
`exfiltration` (`delimiter-sequence` counts the look-alike angle brackets the
handoff framer folds, so `＞＞＞` or `›››` matches like `>>>`). The names of the
matches go in `flags.matched`, and the rendered report states the flag. The port does nothing with report text except encode
it: no value is evaluated, every jq program is fixed text, and there is no
`eval`. Report text reaches jq through its environment (`$ENV`), never as an
argument, so it never appears in the process list where any user on the machine
could read it; other values are passed as `--arg`. That holds from preview
onward only if the text reaches preview the same way: pass it on stdin
(`--text-file -`), not as `--text <t>`, whose value is on preview's own argv
([Passing the text](#passing-the-text)). The patterns are a signal for
the reader, not a filter. A miss is possible, and nothing depends on a pattern
matching.

**jq runs only the harness's code.** jq 1.6 looks for an included module in the
working directory before any `-L` path, and loads `$HOME/.jq` into every
program it runs, where it can redefine builtins. Either would let a file in the
consuming project (a `text.jq` that redacts nothing) or a `~/.jq` replace the
rules above. So every jq call in `scripts/feedback/` goes through `_fb_jq`
(`lib.sh`), which runs jq from the port's own directory with `HOME` pointed
there too, and the modules are included with an explicit
`{search: "./"}`. The suite plants decoy modules in the working directory and a
`~/.jq` and shows sanitization, redaction, the credential check and the schema
still hold, and greps that no other jq call exists.

### Credentials in the text

Preview **redacts** every span that resembles a credential before it shows
anything or writes the payload, replacing it with `[redacted:<kind>]` and
listing the kinds in `redacted`. The shapes (`fb_secret_rules` in `text.jq`):
private-key blocks (including `… PRIVATE KEY BLOCK` PGP armour), URLs with an
embedded password, Slack webhook URLs, `Bearer`/`Basic` values, JWTs, GitHub
tokens (`ghp_`… and `github_pat_`…), Anthropic (`sk-ant-`) and OpenAI (`sk-`)
keys, Stripe keys (`sk_live_`, `rk_live_`, and the `_test_` forms), Hugging
Face (`hf_`), SendGrid (`SG.`), Google OAuth client secrets (`GOCSPX-`),
DigitalOcean (`dop_v1_` and kin), Shopify (`shpat_` and kin) and age
(`AGE-SECRET-KEY-1`) secrets, npm (`npm_`) and GitLab (`glpat-`) tokens, Google
API keys (`AIza`), AWS access key ids, Slack tokens, Azure DevOps PATs (the
84-character and 52-character shapes), an assignment of 8 or more non-space
characters to `password`, `passwd`, `secret`, `token` or `api_key` (`:` or
`=`, any case), and any run of 40 or more base64 characters (letters, digits,
`+`, `/`) that mixes upper case, lower case and a digit. Pure hex (a commit sha,
a sha256) is single-case and is never redacted. The last rule can also redact a
long mixed-case path written without dots or dashes; the reporter sees every
redaction at preview.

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
  still be a regular file you own that nobody else can read or write, in a
  directory (not a symlink) you own that no group or other user can write, so
  nobody can swap the file between its checks and its read. Otherwise, or if
  the permission check itself cannot run, preview refuses (exit `3`) rather
  than use it. The fingerprint is stable for
  one origin on one machine, so the maintainer can group that reporter's
  reports. Without the salt it cannot be inverted, and a guessed URL cannot be
  confirmed against it. The same origin reported from two machines gives two
  different fingerprints.
- `--origin url`: `{"mode": "url", "value": "host/owner/repo"}`. The normalized
  origin itself, sent only because the reporter explicitly chose it. A
  work-board origin (an Azure DevOps host) is refused (exit `64`): a report never
  carries a board coordinate. So is a normalized origin longer than 200
  characters. `--origin fingerprint` remains available for both.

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
creates is 0700, the file 0600). An existing bundle directory must be one you
own, not a symlink, that no group or other user can write; otherwise preflight
reports it and send refuses (exit `3`), because in a shared directory someone
could plant a symlink where the bundle is about to be written. The file is a
`<!-- harness-feedback-bundle/1 -->` line, a `Title:` line, and the body exactly
as `github-issues` would post it. It is written beside its final name and
renamed into place. It needs no network, identity or configuration, which is
why it is what every remote transport falls back to. Its destination is
`local`.

After writing it, the port tells the reporter, in fixed text that names no
address the harness does not have:

- that the report was **not** sent, and the path of the file;
- to keep the file;
- that it can be filed on the harness's public intake, naming it (`github-issues
  github.com/<owner>/<repo>`, never a URL), as a public issue anyone can read;
  with no intake pinned, that there is no public intake channel yet;
- the exact commands that file it when the intake is reachable (with no intake
  pinned: once a channel exists): `preview --from-bundle <file> --out
  <file>.json`, then `submit` with the approval that preview prints. Filing
  later is a new approval for the destination that exists then. When the
  report went through the `/harness-feedback` skill, its `consent.sh` replaces
  those two commands with the one route back through its gate, `consent.sh
  show --from-bundle <file>`, so the reporter is shown the rebuilt report
  before it can be sent. When that send is UNCERTAIN
  (`consent.sh` exit `4`: the transport may have filed the report before the
  bundle was written), it offers no route at all, and drops or rewrites the
  lines above that say the report was not sent or can be filed later.

### github-issues — the public intake

Runs `gh issue create --repo github.com/<owner>/<repo> --title … --body-file -`
against the [pinned intake](#destination-pinned-by-the-harness), as **the
reporter's own stored `gh` login**. `gh` runs with `GH_TOKEN`, `GITHUB_TOKEN`,
`GH_ENTERPRISE_TOKEN` and `GITHUB_ENTERPRISE_TOKEN` removed from its
environment, so a token exported into a consuming environment is never what
files a report. `GH_CONFIG_DIR` and `XDG_CONFIG_HOME` are removed too, so gh
reads the reporter's own login from its default location and never a
configuration the environment points at, as are `GH_REPO`, `GH_DEBUG` and
`DEBUG`. The body, which holds the whole report, goes on stdin (no temporary
file, never an argument). The title is an argument, since gh takes it no other
way: one line, at most 72 characters of the text's first line, redacted like
the rest. The host is pinned to `github.com` on every call, and gh is told
never to prompt. There is no harness-shipped token, so a report is filed as the person
who approved it, or not at all. It is PERFORMED only when gh exits `0` **and**
returns an issue URL.

The issue is **public**: anyone can read it. It is filed with `gh issue
create`, which bypasses the intake's issue templates, and **with no label**:
the transport applies none, and a reporter without triage rights on the intake
could not apply one. Classes are labelled by the maintainer at triage.

Preflight fails when there is no intake, `gh` is not installed, or
`gh auth status --hostname github.com` fails. A preflight failure or a failed
create makes the port **fall back to `bundle`**: the report is preserved, the
reporter is told the path and how to file it later, and the outcome is DECLINED
(`1`, `outcome: bundled`, `substituted: true`). A create that exits `0` but
returns no URL also falls back, with a warning to check the intake before
filing the bundle, since the issue may exist.

## Intake repository setup

The intake is an ordinary public GitHub repository that the maintainer owns.
Nothing in the harness creates or configures it, and an agent never runs
`gh repo create` or changes its settings: this is an operator checklist.
`templates/feedback-intake/` versions the parts that can be files.

- [ ] **Public**, so any signed-in GitHub account can open an issue (the
  transport files as the reporter, with no harness credential).
- [ ] **Issues on.** Wiki, Projects and Discussions **off**: the intake takes
  reports and nothing else.
- [ ] **Blank issues off, and the template applied**: copy
  `templates/feedback-intake/.github/` into the repository root. Its
  `ISSUE_TEMPLATE/config.yml` sets `blank_issues_enabled: false`, and
  `ISSUE_TEMPLATE/saved-report.md` is the one form: it tells a reporter who
  has a saved bundle but no `gh` to paste the bundle's body **verbatim**, from
  the `<!-- harness-feedback/1 -->` line on, so the bridge parses it as
  `harness-feedback/1` (a body in any other shape is still imported,
  `unparsed`). It sends the reporter to `/harness-feedback` first, since filing
  by hand skips the fresh preview that names the public destination. It names
  the body's `Origin:` line: a reporter may have opted into the origin when the
  report was only being saved locally, and hand-filing makes it public. Editing
  that line does not remove the origin (the machine-readable block carries it
  too), and `--from-bundle` keeps it, so the template tells a reporter who does
  not want it public to have the skill write the report again without one.
  This governs the web form only: `github-issues` uses `gh issue create`,
  which bypasses templates.
- [ ] **Labels created** from `templates/feedback-intake/labels.json`: one
  `class:<class>` label per class `report-schema.jq` accepts (the suite fails
  when the two differ). They are for the maintainer's manual triage; neither
  the transport nor the bridge applies or reads them. From the harness
  checkout, in any POSIX `sh` (the suite runs this block against a `gh` stub
  and checks it creates exactly the labels in `labels.json`, and that it fails,
  creating none, when `labels.json` cannot be read):

  <!-- intake-labels:begin -->
  ```sh
  tab="$(printf '\t')"
  tsv="$(jq -r '.[] | [.name, .color, .description] | @tsv' templates/feedback-intake/labels.json)" &&
    printf '%s\n' "$tsv" |
    while IFS="$tab" read -r name color desc; do
      gh label create "$name" --color "$color" --description "$desc" --force --repo <owner>/<repo>
    done
  ```
  <!-- intake-labels:end -->

- [ ] **Interaction limits when there is abuse.** GitHub's repository
  interaction limits (Settings, Moderation) restrict who can open issues for a
  fixed period. They **expire**, so re-apply them for as long as the abuse
  lasts. While one is active, reporters it excludes fall back to a local
  bundle, as for any failed create.
<!-- DEFERRED: AB#877 (not every dry-run exit 3 is the AB#817 gap) -->
- [ ] **Verified end to end, once it exists.** File one test report through
  `/harness-feedback` with `FEEDBACK_TRANSPORT=github-issues` and confirm the
  issue appears on the intake; then run `BOARD_DRY_RUN=1 bash
  scripts/feedback/bridge.sh` and confirm it lists that issue as one it would
  import (exit `1`, nothing created). On an `azuredevops` board the dry run
  needs a credential, and that path is not yet exercised live (AB#817): a `3`
  there is that gap, not an intake fault. On a `github` board the dry run exits
  `3` by design (the bridge's exit table, below). Close the test issue
  afterwards.

Until the repository exists, nothing is lost but nothing arrives: every project
onboarded from the template defaults to `github-issues`, so an approved report's
create fails, the port falls back to a local bundle (exit `1`, `outcome:
bundled`) and the reporter is told where it is. Merging the pin does not create
the repository; the checklist above is still the maintainer's to do.

A flood of issues is **metered**, not stopped. Each bridge run considers only the
oldest `_BR_LIST_MAX` (100) open issues and attempts at most `_BR_IMPORT_MAX`
(10) creates, and nothing it imports is ready before triage (see **Bounded**
under [The intake bridge](#the-intake-bridge-maintainer-side)). But the bridge
never closes an issue, and an issue it has already imported still holds its
place in that oldest-first window while it stays open. So a flood of open
issues **stops imports** of anything filed after it: later, genuine reports are
not even considered, and repeated runs spend their creates on the flood first,
until triage closes the flood issues. Triage must close issues for the window
to move; the bridge says so when the intake holds at least `_BR_LIST_MAX` open
issues.

## The intake bridge (maintainer side)

`scripts/feedback/bridge.sh` is the other half of the one-way boundary: the
maintainer pulls the public intake into their board. It is **not** a transport
and not part of the port a consuming project runs. It carries no
`@feedback-adapter` marker (so the port cannot select it), nothing in `port.sh`
or an adapter calls it, and it runs with the maintainer's own identities: their
stored `gh` login for the intake, and whatever identity the board port resolves
for the board. Nothing credential-shaped exists on the consuming side for it.

```sh
bash scripts/feedback/bridge.sh                    # import the open intake issues
BOARD_DRY_RUN=1 bash scripts/feedback/bridge.sh    # list what it would import; creates nothing (not on github: see the exit table)
```

What has been exercised, per board platform. Every claim in this section holds
for the `mock` board, which is what the suite runs against (with a `gh` stub).
Against a live board:

| Platform | What is known |
|---|---|
| `mock` | Everything in this section; the suite. |
| `azuredevops` | Offline only: with no credential `list_items` answers in its no-write mode and the bridge fails closed (suite). Creating an item with `State=New` and `Tags=intake`, and reading it back with `get_item`, has **not** been exercised against a live organisation yet (AB#817). |
| `github` | Offline only. The adapter maps no `Tags` field: it drops `Tags=intake` with a warning, so an item carries **no** `intake` label (AB#816). It is still never ready, since `query_ready` needs the readiness label. A dry run fails (exit `3`, below). A board that is the intake repository is refused (suite). |

- **One source.** The intake is the [pinned constant](#destination-pinned-by-the-harness),
  read through `github-issues.sh`'s validated accessor. The bridge takes no
  option, config key or variable that names another. Were the constant empty
  (the defensive path above), it prints
  `bridge: no intake repository is pinned; nothing imported.`, calls neither
  `gh` nor the board, and exits `0`.
- **Read-only on the intake.** `gh issue list` and `gh issue view` only, through
  the adapter's own `gh` wrapper (token variables removed, host pinned to
  `github.com`, the stored login). It never comments on, labels, edits or
  closes an issue: answering and closing are manual triage actions
  (`/refine` § 5).
- **The board through the port.** `list_items`, `create_item`, and `get_item` to
  read each created item back, of `scripts/boards/port.sh` and nothing else.
  They run in a subshell from the harness checkout, with the git variables that
  would point the port's `board.env` / `board-process.json` discovery at
  another repository removed (`GIT_DIR`, `GIT_WORK_TREE`, `GIT_COMMON_DIR`,
  `GIT_INDEX_FILE`, `GIT_OBJECT_DIRECTORY`, `GIT_ALTERNATE_OBJECT_DIRECTORIES`,
  `GIT_NAMESPACE`, `GIT_CEILING_DIRECTORIES`, `GIT_DISCOVERY_ACROSS_FILESYSTEM`)
  and `BOARD_CONFIG` defaulting to the harness's own `board.env`, so the
  harness's component (which `create_item` stamps) and process profile apply.
  An explicit `BOARD_CONFIG` overrides that as for every port caller, but it
  must be an absolute path: the port runs from the harness checkout, so a
  relative one would name a file there rather than in the caller's directory,
  and it is refused (exit `3`). A `github` board whose
  `GITHUB_OWNER/GITHUB_REPO` is the intake repository (compared
  case-insensitively) is refused (exit `3`): the bridge would file its own
  items on the public intake.
- **Never ready.** Each item is the profile's story type, State `New`, with the
  single tag `intake` (on `github`, no tag: see the table), never the readiness
  marker, so `query_ready` and `/drain` cannot see it before triage. The
  readiness marker is checked as the adapters use it: the profile's `readyTag`
  and the effective one (`AZDO_READY_TAG`, else the profile's). Either one that
  is empty, holds a character outside `[A-Za-z0-9_.-]`, or overlaps `intake`
  either way round, compared case-insensitively, is refused (exit `3`): Azure
  DevOps selects ready items with `System.Tags CONTAINS '<marker>'`, which
  ignores case and matches part of a tag, so a marker `Intake`, `intak` or
  `ntake` would select every intake item.
- **The text is data.** An issue's title and body, and every field of a report,
  are written by anyone. Look-alike angle brackets (`＞`, `›`, `〉`, `﹥`, `«`, …:
  the set `home/skills/drain/references/untrusted-block.jq` folds, which the
  bridge copies, plus `⟪ ⟫ ᐸ ᐳ ˱ ˲ ⧼ ⧽ 𝈶 𝈷`, which that framer does not fold yet
  (AB#820), the suite checking that the bridge's set contains the
  framer's and adds exactly those) are folded to ASCII first, so a fence
  assembled from them is broken like `>>>`, and the port's `delimiter-sequence`
  pattern counts the same set; then everything goes through this port's
  sanitizer (the `text.jq` rules), one-line values also through
  `scripts/boards/sanitize-untrusted-text.sh`; credential shapes are redacted;
  instruction-like content is matched against the
  [same named patterns](#the-text-is-data-never-instructions) and **flagged**: an
  `INTAKE-FLAGGED:` line in the item and a `FLAGGED instruction-like: …` listing
  on stdout. Nothing is acted on. In the item every value from the issue is
  HTML-escaped and fenced in `<<<UNTRUSTED … UNTRUSTED>>>`: one frame for the
  title, one for the reporter-claimed report metadata (below), one for the
  text, every line inside a frame prefixed `| ` (as `untrusted-block.jq` frames
  a handoff), so no quoted line can pass for a frame, a marker line or an
  adapter's `[DRY-RUN]` line. Only the lines the bridge derives itself
  (`intake-source:`, `intake-parse:`, `intake-flags:`, `INTAKE-FLAGGED:`)
  stand outside a frame.
  No issue text reaches stdout. The description is passed to the board port as
  an argument (its interface takes no other form), so it can appear in the
  process list of the board adapter's own tools; it is the text of a public
  issue.
- **Redaction that does not settle is withheld.** Redaction repeats until no
  rule matches, at most one pass per credential rule (a chain of distinct
  rules, each hiding the next, settles within that). Text that still matches
  after that (one rule chained with itself, longer than the bound) is **not
  imported**: the item carries `title withheld: redaction did not settle` /
  `text withheld: redaction did not settle` instead, and `withheld:` in its
  `intake-flags:` line and on stdout names which part.
- **Parsed when it is a report.** A body that starts with
  `<!-- harness-feedback/1 -->` is read from its last machine-readable block and
  checked with `report-schema.jq`; when it conforms, the item quotes the
  report's text (the rendered body around it is not imported) and its class,
  skill/phase, harness version, creation time and origin as **reporter-claimed
  metadata**, inside an UNTRUSTED frame and included in the instruction scan:
  the schema checks only the shape of those values, and the reporter chose
  them. Its own flags are not trusted: the bridge derives them again. **Any
  other body is imported too, marked `unparsed` with the reason**, so nothing a
  reporter sends is dropped.
- **Idempotent.** The key is the issue's canonical URL,
  `https://github.com/<owner>/<repo>/issues/<n>`, built from the pinned constant
  and the issue number. It is written into the item as an `intake-source:`
  line, and, because `list_items` returns only `{id, title, state}`, also as
  the title prefix `[intake <owner>/<repo>#<n>]`, which is what the bridge reads
  back: an issue whose prefix starts a story title on the board is skipped. A
  prefix later in a title (an issue title quoting another key) matches nothing.
  Only open issues are listed, so closing the issue at triage ends its
  importing; retitling the item or deleting it while the issue is open makes
  the next run import it again (`/refine` § 5 says so). Two bridges run at
  once can both import the same issue; run one at a time.
- **Confirmed creates.** After each `create_item` the bridge reads the item back
  with `get_item` and counts it only when the record has the same id, a title
  starting with its key, and the profile's story type (read as
  `{id, title, type}` on `mock`, `{number, title, type}` on `github`,
  `{id, fields."System.Title", fields."System.WorkItemType"}` on
  `azuredevops`). An item that is not confirmed is named on stderr, with the id
  the board reported so the operator can check and retire it, and **no further
  item is created in that run**. Residual risk: an item the board created but
  stored without its key is invisible to the next run's dedupe, so each run
  repeated before the operator retires it can leave one more such item. That is
  at most one per run, and each such run exits `3` naming it.
- **STOP versus SKIP.** Two kinds of failure, both exit `3`:
  - *STOP*: the intake or the board cannot be trusted to answer. A board read
    that fails or that the adapter answers in its no-write mode (a line of its
    answer that starts, after indentation, with the adapter's own `[DRY-RUN]`
    marker, as `mock`, `azuredevops` and `github` all print it; a diagnostic
    that merely quotes the word is not that: `azuredevops` with no credential
    answers `list_items` with an empty list), a refused configuration, or an
    issue list gh cannot give: nothing is created, and no issue is read. A create answered in no-write
    mode (e.g. a `mock` board whose state file the user cannot write), or one
    the read-back does not confirm, stops the creates part-way: what was
    created before is listed, the rest is left for a later run.
  - *SKIP*: one issue cannot be read or built (gh fails or answers an
    unreadable record for it), or its `create_item` fails or returns no id.
    That issue is named on stderr (`issue #<n> was NOT imported`, or, for a
    `create_item` that exited `0` without an id, `NOT counted as imported`: its
    result is unconfirmed) and the run goes on with the others; the closing
    line on stderr lists every issue not imported. Nothing is claimed as a
    success for it, and the next run retries it (or, if the board did create
    the unconfirmed one with its key, its dedupe skips it).
- **Bounded.** At most 100 open issues are considered per run (oldest first,
  with a warning when the intake holds more) and at most 10 creates attempted;
  titles are cut at 120 code points and, further, so that the whole board title
  (key prefix included) fits 255 UTF-16 code units (Azure DevOps'
  `System.Title` limit; a character outside the BMP counts two); text at 4000
  code points (raw input at 32 KiB first), and a body is read as a report only
  up to 256 KiB. A cut is marked `truncated: true` in the item.

| Exit | Meaning |
|---|---|
| `0` | Done: the issues not yet on the board were imported (possibly none), or no intake is pinned. |
| `1` | Dry run (`BOARD_DRY_RUN` set in the environment or `board.env`, any value but `0`): what would be imported is listed; nothing was created. The bridge honours it whatever the adapter does with it, but it still needs a real `list_items` answer to know what is already imported: on `mock`, and on `azuredevops` with a credential (by the adapter's code; not exercised live: AB#817). On a `github` board the adapter answers `list_items` with a stub in that mode, so a dry run there **fails (exit `3`)**; so does one on `azuredevops` with no credential. |
| `3` | FAILED: a STOP (nothing, or nothing more, was created; what was is listed) or a SKIP (the issues named on stderr were not imported; the others were). A re-run skips what was imported and retries the rest. |
| `64` | Any argument (the bridge takes none but `--help`). |
| `65` | The board configuration was refused (from the board port). |

Suites: `tests/harness/feedback-bridge.bats` (import, never ready, idempotence,
structure, `/refine`), `feedback-bridge-hostile.bats` (untrusted text, the
report schema, text caps), `feedback-bridge-failclosed.bats` (STOP and SKIP,
the read-back, the dry run, which board is reached) and
`feedback-bridge-caps.bats` (the per-run caps and the issue-list checks, the
slowest, split out so `bats --jobs` runs them beside the others), with
fixtures in `feedback-bridge.bash`, against a `gh` stub and the `mock` board.
Their falsification tests delete the bridge's `# falsify:<class>` guard lines in a
scratch copy and show the guarded property then fails: `instruction-flag` and
`meta-scan` (a report lands unflagged), `dedupe` (a re-run imports twice),
`ready-tag`, `ready-case`, `ready-contains` and `ready-charset` (an item is
imported under a marker that would select it), `fold` (look-alike fences reach
the board), `intake-board` (the intake is read as the board), `git-env` (an
inherited git environment moves the import to another board),
`relative-config` (a relative `BOARD_CONFIG` names the harness checkout's
`board.env`), `read-back` (an id the board never created is claimed as
imported), `read-back-type` (an item of another type is claimed as imported)
and `build-check` (an item is imported as `(no title)`). Others edit a line
instead: the fold without the extra look-alikes, a redaction or title-unit
bound, and a `[DRY-RUN]` marker matched as a substring (a quoted word stops
the run).

## Running the suite

```sh
bats tests/harness/feedback-port.bats
PATH="<dir holding a bash -> /bin/bash link>:$PATH" bats tests/harness/feedback-port.bats   # under bash 3.2
```

Offline and credential-free: `gh` is a stub on `PATH`, and bundles, salt and
config go under `$BATS_TEST_TMPDIR`. Tests that send run a scratch copy of
`scripts/feedback/` with the intake constant pointed at the stub's
`acme/harness`, and the no-intake path runs one with it emptied; both rewrite
the one assignment line whatever its value. A test pins the shipped value
itself to `pokerslice/harness-feedback`. The bash 3.2 end-to-end test needs
`/bin/bash` to be bash 3.x (macOS); elsewhere it is skipped and says so on the
TAP stream.
