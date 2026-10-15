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
- `scripts/feedback/report-schema.jq`: the report schema as a fixed jq program.
- Two transports: `bundle` (local file, the always-works floor) and
  `github-issues` (the harness's public tracker, filed as the reporter).
- `templates/feedback.env.example`, plus the onboarding step that provisions
  `feedback.env` (`home/skills/onboard-project/SKILL.md`, step 6).

Does **not** ship (tracked separately; nothing here claims them):

- the `/harness-feedback` skill that walks a reporter through preview and
  approval: AB#655;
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
# 1. Build the report. Sends nothing. Prints the title and body that WOULD be
#    sent, and the approval token for exactly this report.
bash scripts/feedback/port.sh preview --class bug --skill drain --phase publish \
  --text-file notes.txt --out report.json

# 2. Show the reporter the title and body. Only on their approval:
bash scripts/feedback/port.sh submit --payload report.json --approve <token>
```

### Show-before-send is mechanical

`submit` refuses unless `--approve` carries the token `preview` printed, which is

```
sha256( canonical payload JSON + "\n" )   # = sha256 of the file preview wrote
```

where *canonical* is `jq -cS` (one line, keys sorted). `submit` reads the
payload file **once**, and every check and the send itself use those bytes. It
refuses (exit `3`, nothing sent, nothing written) when:

- the token is not the sha256 of those bytes, i.e. an approval for different
  bytes. The refusal does not print the correct token: a message carrying the
  right answer would let a caller simply retry with it;
- the payload is not in canonical form, so it was not produced by `preview`;
- the payload is not schema-valid ([Report schema](#report-schema));
- the text is not already in sanitized form;
- the flags are not the ones the text produces, e.g. a hand-made report that
  carries instruction-like text with `instruction_like: false`.

A missing or malformed `--approve` is a usage error (exit `64`).

What this does and does not prove: the port cannot see a person. What it
enforces is that a submission names the exact bytes it carries, so whatever
showed the reporter the preview and collected their approval (AB#655) cannot
send anything other than what was shown. The token is not a secret and is not
authentication.

## Operations

<!-- feedback-contract:operations:begin -->

| Operation | Arguments | Output on stdout | Exit |
|---|---|---|---|
| `preview` | `--class <c> --skill <s> --phase <p> (--text <t> \| --text-file <f\|->) [--origin none\|fingerprint\|url] --out <file>` | JSON `{approval, payload_file, title, body, flags}` | 0 · 3 · 64 |
| `submit` | `--payload <file> --approve <sha256> [--transport <name>] [--dry-run]` | JSON `{outcome, transport, requested, substituted, delivered, location, payload_sha256}` | 0 · 1 · 2 · 3 · 64 · 65 |
| `validate_payload` | `<file>` | `valid: harness-feedback/1` | 0 · 3 · 64 |
| `validate_config` | `[<file>]` | `ok: <file> - transport=<t> [github=<owner>/<repo>]` | 0 · 64 · 65 |
| `transports` | *(none)* | one line per adapter: `<name> TAB <delivery> TAB <auth-capability>` | 0 · 64 |

<!-- feedback-contract:operations:end -->

### Outcome vocabulary

Mirrors the board port's (`docs/board-port.md` § Outcome vocabulary):

| Exit | Outcome | Meaning here |
|---|---|---|
| `0` | **PERFORMED** | The selected transport did its job: `github-issues` filed the issue (`outcome: filed`, `delivered: true`), or `bundle` wrote a complete bundle (`outcome: bundled`, `delivered: false`, since the reporter delivers it). |
| `1` | **DECLINED** | Not delivered, for a declared reason. Either a dry run (`outcome: dry-run`, nothing sent or written), or a remote transport could not send and the report was preserved as a bundle (`outcome: bundled`, `substituted: true`). |
| `2` | **UNSUPPORTED** | The adapter does not implement a hook the operation needs. |
| `3` | **FAILED** | A refused approval or payload, or a write that failed. Nothing was sent. |
| `64` | **USAGE** | Wrong arguments, no approval token, unknown `--transport`. |
| `65` | **CONFIG** | `feedback.env` refused (fail closed); see [feedback.env](#feedbackenv). |

**A dry run never reports success.** `--dry-run` (or `FEEDBACK_DRY_RUN=1`)
still enforces the approval binding and every payload check. It then says which
transport it would use and where, whether that transport is reachable now, and
that nothing was sent or written. It exits `1` with `outcome: dry-run`. It never
exits `0`.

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

No other key is allowed, at any level.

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

Sanitization (`_fb_sanitize_text` in `scripts/feedback/lib.sh`), applied by
`preview` before the cap and again after it:

- TAB becomes a space. CR, every other C0 control (ESC included) and DEL are
  removed. **LF is kept**: a report is multi-line.
- C1 controls U+0080–U+009F (including NEL and the single-byte CSI) and LS/PS
  (U+2028/U+2029) become a space.
- Bidirectional controls are removed: LRM/RLM, ALM, U+202A–U+202E and
  U+2066–U+2069. Text cannot render in an order different from its bytes.
- The `<<<UNTRUSTED` / `UNTRUSTED>>>` framing, and any bare `<<<` or `>>>`, is
  neutralized (`<_<`, `>_>`), so the text cannot close a frame it is later
  placed in. Text quoting a bash here-string loses its third `<`; that is the
  price of the frame being unbreakable.
- Leading and trailing whitespace is trimmed; the result is capped at 4000 code
  points.

Instruction-like content is **flagged, never acted on**. The text is matched
against fixed, named, case-insensitive patterns: `ignore-instructions`,
`role-reassignment`, `prompt-markup`, `delimiter-sequence`,
`command-execution`, `approval-claim` and `exfiltration`. The names of the
matches go in `flags.matched`, and the rendered report states the flag. The port
does nothing with report text except encode it: no value is evaluated, every jq
program is fixed text with values passed as `--arg`, and there is no `eval`. The
patterns are a signal for the reader, not a filter. A miss is possible, and
nothing depends on a pattern matching.

`flags.secret_like` warns at preview time when the text resembles a credential
(GitHub tokens, the Azure DevOps PAT shape, AWS key ids, private-key headers,
`Bearer` values, URLs with an embedded password). It does not redact. The
reporter sees the warning and the exact text before approving.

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
  `${FEEDBACK_STATE_DIR:-~/.claude/feedback}/origin-salt` (mode 0600), which
  never leaves the machine. The fingerprint is stable for one origin on one
  machine, so the maintainer can group that reporter's reports. Without the salt
  it cannot be inverted, and a guessed URL cannot be confirmed against it. The
  same origin reported from two machines gives two different fingerprints.
- `--origin url`: `{"mode": "url", "value": "host/owner/repo"}`. The normalized
  origin itself, sent only because the reporter explicitly chose it.

## feedback.env

`feedback.env` is the one harness file a consuming project carries that points
outward, so it is validated as hostile input (`scripts/feedback/load-config.sh`).

- **Parsed as data, never sourced.** Lines are `KEY=value` (optionally
  `export`ed). Values are taken literally, one layer of matching quotes is
  stripped, and nothing is expanded or executed.
- **Allowlisted keys only:**

  | Key | Meaning |
  |---|---|
  | `FEEDBACK_TRANSPORT` | required; the name of a discovered transport (`github-issues`, `bundle`) |
  | `FEEDBACK_GITHUB_OWNER` | the public tracker's GitHub account (required for `github-issues`) |
  | `FEEDBACK_GITHUB_REPO` | the public tracker's repository (required for `github-issues`) |

- **Board coordinates are refused by name** (exit `65`). This covers every
  board.env and forge.env key (`AZDO_*`, `AZURE_DEVOPS*`, `BOARD_*`, `FORGE_*`,
  `GITHUB_OWNER`, `GITHUB_REPO`, `GITHUB_PROJECT*`, `GH_FIELD_*`, `MOCK_BOARD*`).
  It also covers any value that is a work-board coordinate: an Azure DevOps
  organisation or project URL or REST route, or a GitHub Projects identity. The
  value check is the one that catches a board coordinate an allowlisted key's
  shape check would accept, e.g. `FEEDBACK_GITHUB_REPO=dev.azure.com`.
- **Credentials are refused** (exit `65`): a credential-named key (`TOKEN`,
  `SECRET`, `PASSW…`, `CREDENTIAL`, `API_KEY`, `PRIVATE_KEY`, `AUTH`, `PAT`,
  `KEY`, …) whatever its value, and a credential-shaped value (the shapes under
  `flags.secret_like`, or any unbroken run of 32+ alphanumerics) whatever its
  key.
- An unknown key, a key set twice, or a malformed GitHub name is refused too.
- Only the file is read. Values inherited from the environment are cleared, so
  the file is the single source.

Resolution: `$FEEDBACK_CONFIG` (must exist), else `feedback.env` at the git root
of the working directory, else `./feedback.env`. With no file at all, `submit`
uses `bundle` and says so. `validate_config` with no file is exit `65`.

Each refusal is a single-line guard in `load-config.sh` marked
`# falsify:<class>`. The suite deletes each marked guard in a scratch copy and
shows that the fixture it covers is then accepted (REQ-543).

### Why the board is unreachable from here

In a fully compromised consuming environment, everything the port gives an
attacker is: the harness's public intake coordinates, and the reporter's own
`gh` session (which they already had). The port has no transport to a work
board, `feedback.env` cannot name one, and no adapter reads a credential. The
suite asserts each of these over the adapter sources, not over a list.

## Adapters

### Declaration

Like the board port, an adapter is a file in `scripts/feedback/` identified by a
comment header. The header is read **without sourcing** the file. `lib.sh`,
`load-config.sh` and `port.sh` carry no marker and are not adapters.

<!-- feedback-contract:declaration:begin -->

| Key | Values |
|---|---|
| `@feedback-adapter` | the transport name; must equal the file's basename |
| `@feedback-contract` | the contract version the adapter was written against |
| `@auth-capability` | `user-session` (the board port's enum; a feedback adapter never takes `token-fallback`) |
| `@auth-least-authority` | the least authority its operations need |
| `@auth-fallback-var` | must be `none`: a feedback adapter reads no credential |
| `@failure-vocabulary` | must be `strict` |
| `@delivery` | `local` (the reporter delivers) or `remote` (the adapter delivers) |

<!-- feedback-contract:declaration:end -->

A key declared twice is an error.

### Hooks

The port sources an adapter **in a subshell** for each call, so the selected
transport and the bundle floor never share function names. A hook an adapter
does not define is UNSUPPORTED (exit `2`).

<!-- feedback-contract:adapter-hooks:begin -->

| Hook | Arguments | Contract |
|---|---|---|
| `_feedback_adapter_destination` | *(none)* | one human-readable line naming where a report would go |
| `_feedback_adapter_preflight` | *(none)* | `0` when a send can be attempted; `1` with the reason on stdout. Mutates nothing (a dry run calls it). |
| `_feedback_adapter_send` | `<title> <body> <payload-sha256>` | stdout: the location (issue URL or bundle path). `0` only when the report is there; `3` otherwise. |

<!-- feedback-contract:adapter-hooks:end -->

Title and body are rendered once by the port (`_fb_render`), so `preview` shows
byte-for-byte what any transport sends. The body lists the class, skill/phase,
harness version, origin and flags. It carries the text in a fenced block, with
the fence longer than any backtick run in the text, and the canonical report in
a `json` fence, so the intake can parse it back.

### bundle — the floor

Writes `harness-feedback-<UTC stamp>-<sha12>.md` in
`${FEEDBACK_BUNDLE_DIR:-~/.claude/feedback/outbox}` (a directory it creates is 0700, the file
0600). The file is a `<!-- harness-feedback-bundle/1 -->` line, a `Title:`
line, and the body exactly as `github-issues` would post it. It is written
beside its final name and renamed into place. It needs no network, identity or
configuration, which is why it is what every remote transport falls back to.
After writing it, the port tells the reporter where the file is and how to
deliver it: the tracker's new-issue URL when one is configured, otherwise any
channel to the maintainer.

### github-issues — the public tracker

Runs `gh issue create --repo github.com/<owner>/<repo> --title … --body-file -`
as **the reporter's own `gh` identity**. The body goes on stdin (no temporary
file, no argv exposure), the host is pinned to `github.com` on every call, and gh
is told never to prompt. It reads no credential and passes none. There is no
harness-shipped token, so a report is filed as the person who approved it, or not
at all. It is PERFORMED only when gh exits `0` **and** returns an issue URL.

Preflight fails when the coordinates are missing, `gh` is not installed, or
`gh auth status --hostname github.com` fails. A preflight failure or a failed
create makes the port **fall back to `bundle`**: the report is preserved, the
reporter is told the path and how to deliver it, and the outcome is DECLINED
(`1`, `outcome: bundled`, `substituted: true`). A create that exits `0` but
returns no URL also falls back, with a warning to check the tracker before
delivering, since the issue may exist.

## Running the suite

```sh
bats tests/harness/feedback-port.bats
```

Offline and credential-free: `gh` is a stub on `PATH`, and bundles, salt and
config go under `$BATS_TEST_TMPDIR`.
