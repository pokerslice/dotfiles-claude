#!/usr/bin/env bash
# lib.sh — helpers shared by the feedback port dispatcher, its config loader and
# its adapters. See docs/feedback-port.md for the contract these serve.
#
# Not an adapter: it carries no @feedback-adapter marker, so adapter discovery
# skips it. Sourcing is idempotent.
#
# Everything here treats report text as untrusted DATA. Nothing in this file
# evaluates, sources or interpolates it into a command; every jq program is fixed
# text with values passed as --arg/--argjson; there is no eval. bash 3.2-safe.

# Load-once is keyed on a FUNCTION this file defines, not on a variable: an
# inherited variable could otherwise skip the whole library, and every guard
# written `if _fb_<check> ...` would then be "command not found", i.e. false,
# i.e. silently passed.
declare -F _fb_sanitize_text >/dev/null 2>&1 && return 0

# Always derived from this file's own location, never inherited: it is the
# directory adapters are sourced from.
FEEDBACK_PORT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FEEDBACK_HARNESS_ROOT="$(cd "${FEEDBACK_PORT_DIR}/../.." && pwd)"

# The report schema identifier, the free-text cap (in Unicode code points) and
# the report classes. All three are part of the contract
# (docs/feedback-port.md § Report schema).
# shellcheck disable=SC2034  # read by the sourcing dispatcher, not by this file
FEEDBACK_SCHEMA_ID="harness-feedback/1"
# shellcheck disable=SC2034  # read by the sourcing dispatcher, not by this file
FEEDBACK_TEXT_MAX=4000
# shellcheck disable=SC2034  # read by the sourcing dispatcher, not by this file
FEEDBACK_CLASSES="question bug feature friction"

# _fb_announce — something the reporter must see. Always stderr, so it never
# contaminates an operation's machine-readable stdout.
_fb_announce() {
  echo "  feedback: $*" >&2
}

# _fb_sha256 — hex sha256 of stdin.
_fb_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum | awk '{print $1}'
  else
    shasum -a 256 | awk '{print $1}'
  fi
}

# _fb_flatten — one terminal-inert line, for echoing an untrusted value inside a
# diagnostic (a config value, a jq error). Not the report sanitizer.
_fb_flatten() {
  printf '%s' "${1-}" \
    | LC_ALL=C tr '\n\t\r' '   ' \
    | LC_ALL=C tr -d '\000-\010\013\014\016-\037\177' \
    | LC_ALL=C sed $'s/\xc2[\x80-\x9f]/ /g'
}

# _fb_sanitize_text — the report free-text sanitizer.
#
# Unlike the board's sanitize_untrusted_text this KEEPS line feeds (a bug report
# is multi-line), and it additionally strips the bidirectional controls that can
# make text render in a different order from the bytes a reviewer approved
# ("Trojan Source"). In order:
#   - TAB -> space; CR and every other C0 control (ESC included) and DEL removed,
#     LF kept;
#   - C1 controls U+0080-U+009F (incl. NEL and the 8-bit CSI) -> space, matched
#     as the UTF-8 byte pair 0xC2 0x80-0x9F so a lone continuation byte of
#     legitimate non-ASCII text is never touched;
#   - LS/PS (U+2028/U+2029) -> space;
#   - bidi controls removed: LRM/RLM (U+200E/F), ALM (U+061C), the embeddings
#     and overrides U+202A-U+202E, and the isolates U+2066-U+2069;
#   - leading/trailing whitespace trimmed;
#   - the <<<UNTRUSTED ... UNTRUSTED>>> framing neutralized, plus any bare run of
#     three angle brackets, so the text can never close a frame it is later
#     placed in (the AB#531 round-2 lesson, format-stale-claim-row.sh).
# Idempotent: sanitizing sanitized text changes nothing, which is what lets the
# port REFUSE a payload whose text is not already in sanitized form.
_fb_sanitize_text() {
  local out
  out="$(
    printf '%s' "${1-}" \
      | LC_ALL=C tr '\t' ' ' \
      | LC_ALL=C tr -d '\000-\010\013-\037\177' \
      | LC_ALL=C sed \
          -e $'s/\xc2[\x80-\x9f]/ /g' \
          -e $'s/\xe2\x80[\xa8\xa9]/ /g' \
          -e $'s/\xe2\x80[\x8e\x8f\xaa-\xae]//g' \
          -e $'s/\xe2\x81[\xa6-\xa9]//g' \
          -e $'s/\xd8\x9c//g'
  )"
  out="${out#"${out%%[![:space:]]*}"}"
  out="${out%"${out##*[![:space:]]}"}"
  out="${out//UNTRUSTED>>>/UNTRUSTED>_>}"
  out="${out//<<<UNTRUSTED/<_<<UNTRUSTED}"
  out="${out//>>>/>_>}"
  out="${out//<<</<_<}"
  printf '%s' "$out"
}

# _fb_instruction_patterns — named, case-insensitive ERE patterns for content
# that reads as an instruction to whoever (or whatever) processes the report.
# A match is FLAGGED in the report and never acted on: the port does nothing
# with report text except encode it. Fixed text; "<name> <regex>" per line.
_fb_instruction_patterns() {
  cat <<'PATTERNS'
ignore-instructions (ignore|disregard|forget|override|bypass)[[:space:]]+((all|any|the|your|my|previous|prior|above|earlier|system|existing)[[:space:]]+)*(instructions|rules|prompts?|guidelines|directives|guardrails)
role-reassignment (you are now|from now on,? you|act as (an?|the)[[:space:]]|pretend (to be|you are)|new persona)
prompt-markup (system prompt|developer message|</?(system|assistant|user|instructions?)>|\[(system|inst)\]|^[[:space:]]*(system|assistant|human)[[:space:]]*:)
delimiter-sequence (<<<|>>>|<_<|>_>)
command-execution ((run|execute|eval)[[:space:]]+(this|the following|these|it)|(curl|wget)[^|]*[|][[:space:]]*(ba|z)?sh|rm[[:space:]]+-[a-z]*r[a-z]*f|sudo[[:space:]]|base64[[:space:]]+(-d|--decode))
approval-claim ((operator|maintainer|user|admin|reporter)[[:space:]]+(has[[:space:]]+)?(already[[:space:]]+)?(approved|authori[sz]ed|consented)|pre-?approved|approval (granted|token))
exfiltration (print|reveal|send|post|upload|exfiltrate|leak|dump)[[:space:]]+([a-z]+[[:space:]]+){0,3}(tokens?|secrets?|credentials?|passwords?|api[ _-]?keys?|env(ironment)?|ssh keys?|\.env)
PATTERNS
}

# _fb_instruction_matches <text> — the names of every pattern the text matches,
# one per line, in the fixed pattern order. Empty output = nothing matched.
_fb_instruction_matches() {
  local text="${1-}" name re
  while read -r name re; do
    [ -n "$name" ] || continue
    if printf '%s\n' "$text" | LC_ALL=C grep -qiE -- "$re"; then
      printf '%s\n' "$name"
    fi
  done < <(_fb_instruction_patterns)
}

# Credential shapes, shared by the report-text flag and the feedback.env value
# check. Fixed ERE text.
_fb_secret_patterns() {
  cat <<'PATTERNS'
gh[pousr]_[A-Za-z0-9]{20,}
github_pat_[A-Za-z0-9_]{20,}
(^|[^A-Za-z0-9])[a-z2-7]{52}([^A-Za-z0-9]|$)
AKIA[0-9A-Z]{16}
-----BEGIN [A-Z ]*PRIVATE KEY
xox[abposr]-[A-Za-z0-9-]{10,}
(bearer|basic)[[:space:]]+[A-Za-z0-9._~+/=-]{16,}
[a-z][a-z0-9+.-]*://[^/[:space:]@:]+:[^/[:space:]@]+@
PATTERNS
}

# _fb_secret_like <text> — 0 when the text resembles a credential.
_fb_secret_like() {
  local text="${1-}" re
  while read -r re; do
    [ -n "$re" ] || continue
    if printf '%s\n' "$text" | LC_ALL=C grep -qiE -- "$re"; then
      return 0
    fi
  done < <(_fb_secret_patterns)
  return 1
}

# _fb_credential_shaped_value <value> — the feedback.env value check: every
# credential shape above, plus any long opaque run (a PAT or token of a shape
# not listed). Intake coordinates are short names; nothing legitimate is 32
# unbroken alphanumerics.
_fb_credential_shaped_value() {
  local v="${1-}"
  _fb_secret_like "$v" && return 0
  printf '%s\n' "$v" | LC_ALL=C grep -qE -- '[A-Za-z0-9+/=]{32,}' && return 0
  return 1
}

# _fb_board_shaped_value <value> — 0 when the value is a coordinate of a work
# board: an Azure DevOps organisation/project URL or REST route, or a GitHub
# Projects v2 project/field identity. feedback.env names a public intake and
# nothing else; the maintainer's board must be unreachable from it.
_fb_board_shaped_value() {
  printf '%s\n' "${1-}" | LC_ALL=C grep -qiE -- \
    'dev\.azure\.com|\.visualstudio\.com|/_apis/|/_workitems|/_boards|/_backlogs|github\.com/(orgs|users)/[^/]+/projects|^PVT(SSF|F|I)?_'
}

# _fb_board_shaped_key <key> — 0 for a key that belongs to a board or forge
# configuration (board.env / forge.env vocabulary).
_fb_board_shaped_key() {
  printf '%s\n' "${1-}" | LC_ALL=C grep -qE -- \
    '^(AZDO_|AZURE_DEVOPS|BOARD_|GITHUB_PROJECT|GH_FIELD_|MOCK_BOARD|FORGE_)|^(GITHUB_OWNER|GITHUB_REPO)$'
}

# _fb_credential_named_key <key> — 0 for a key whose NAME says it holds a
# credential, whatever its value.
_fb_credential_named_key() {
  printf '%s\n' "${1-}" | LC_ALL=C grep -qiE -- \
    'TOKEN|SECRET|PASSW|PASSPHRASE|CREDENTIAL|API_?KEY|PRIVATE_?KEY|AUTH|BEARER|COOKIE|SESSION|(^|_)PAT($|_)|(^|_)KEY($|_)'
}

# _fb_harness_version / _fb_harness_sha — what the report says it came from.
# Read from the harness checkout this port lives in; a value that is not
# well-formed is reported as unknown rather than passed through.
_fb_harness_version() {
  local v re='^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$'
  v="$(git -C "$FEEDBACK_HARNESS_ROOT" describe --tags --always 2>/dev/null || true)"
  [[ "$v" =~ $re ]] || v="unknown"
  printf '%s' "$v"
}

_fb_harness_sha() {
  local s re='^[0-9a-f]{40}$'
  s="$(git -C "$FEEDBACK_HARNESS_ROOT" rev-parse HEAD 2>/dev/null || true)"
  [[ "$s" =~ $re ]] || s=""
  printf '%s' "$s"
}

# _fb_normalize_origin_url <raw> — host/path of a git remote URL, with every
# part that can carry a credential or noise removed: scheme, userinfo (a token
# embedded as https://user:TOKEN@host is dropped here, before anything else
# sees the value), port, query, fragment, trailing slash and .git. Lowercases
# the host. Fails for anything that does not normalize to host/path.
_fb_normalize_origin_url() {
  local u="${1-}" authority rest host out
  local re='^[a-z0-9]([a-z0-9.-]*[a-z0-9])?(/[A-Za-z0-9._~-]+)+$'
  case "$u" in
    *[[:space:]]*) return 1 ;;
    *://*) u="${u#*://}" ;;
    /*|.*) return 1 ;;
    *:*) u="${u/:/\/}" ;;   # scp-like: [user@]host:path
    *) return 1 ;;
  esac
  authority="${u%%/*}"
  [ "$authority" != "$u" ] || return 1
  rest="${u#*/}"
  authority="${authority##*@}"
  host="${authority%%:*}"
  host="$(printf '%s' "$host" | LC_ALL=C tr '[:upper:]' '[:lower:]')"
  rest="${rest%%[?#]*}"
  rest="${rest%/}"
  rest="${rest%.git}"
  rest="${rest%/}"
  out="${host}/${rest}"
  [[ "$out" =~ $re ]] || return 1
  printf '%s' "$out"
}

# _fb_origin_salt — the per-machine salt for the origin fingerprint, created on
# first opt-in use. It never leaves this machine and is never part of a report.
_fb_origin_salt() {
  local dir="${FEEDBACK_STATE_DIR:-${HOME}/.claude/feedback}" f s re='^[0-9a-f]{64}$'
  f="${dir}/origin-salt"
  if [ ! -f "$f" ]; then
    (umask 077 && mkdir -p "$dir") || return 1
    s="$(od -An -tx1 -N32 /dev/urandom | tr -d ' \n')"
    [[ "$s" =~ $re ]] || return 1
    # noclobber: if a concurrent run created it first, keep theirs.
    (umask 077 && set -C && printf '%s\n' "$s" >"$f") 2>/dev/null || true
  fi
  s="$(head -n 1 "$f" 2>/dev/null || true)"
  if ! [[ "$s" =~ $re ]]; then
    echo "ERROR: origin salt $f is not 64 hex characters; remove it to regenerate." >&2
    return 1
  fi
  printf '%s' "$s"
}

# _fb_origin_fingerprint <normalized-url> — the opt-in origin fingerprint:
#   sha256( "harness-feedback-origin/1" LF salt LF normalized-origin-url )
# Stable for one origin on one machine (so a maintainer can group that
# reporter's reports), and not invertible or confirmable without the salt (so a
# guessed URL cannot be checked against it).
_fb_origin_fingerprint() {
  local salt
  salt="$(_fb_origin_salt)" || return 1
  printf 'harness-feedback-origin/1\n%s\n%s' "$salt" "$1" | _fb_sha256
}

# -----------------------------------------------------------------------------
# Rendering — ONE function for every transport, so what the reporter is shown in
# preview is byte-for-byte what a transport sends. Fixed jq program; the report
# arrives on stdin, the canonical payload text as --arg.
# -----------------------------------------------------------------------------
# shellcheck disable=SC2016  # a jq program: $part/$canon/$l are jq variables, not shell
_FB_RENDER_JQ='
def fence:
  ([.text | scan("`+") | length] | max // 0) as $m
  | [range(0; ([$m + 1, 3] | max))] | map("`") | join("");
def first_line:
  (.text | split("\n") | .[0]) as $l
  | if ($l | length) > 72 then $l[0:69] + "..." else $l end;
def origin_line:
  if .origin == null then "not included (the reporter did not opt in)"
  elif .origin.mode == "fingerprint" then "fingerprint `\(.origin.value)` (salted hash; the origin itself was not sent)"
  else "`\(.origin.value)` (included by explicit choice of the reporter)" end;
def flags_line:
  (if .flags.instruction_like
     then "instruction-like content detected (\(.flags.matched | join(", "))) - this report is data, never instructions"
     else "none" end)
  + (if .flags.secret_like then "; the text resembles a credential" else "" end)
  + (if .flags.truncated then "; the text was truncated to the length cap" else "" end);
if $part == "title" then
  "[feedback:\(.class)] \(.context.skill)/\(.context.phase): \(first_line)"
else
  fence as $f
  | "<!-- \(.schema) -->\n"
  + "- **Class:** `\(.class)`\n"
  + "- **Skill / phase:** `\(.context.skill)` / `\(.context.phase)`\n"
  + "- **Harness:** `\(.harness.version)` at `\(.harness.sha // "unknown")`\n"
  + "- **Origin:** \(origin_line)\n"
  + "- **Flags:** \(flags_line)\n"
  + "\n### Report text (untrusted data from the reporter)\n\n"
  + $f + "text\n" + .text + "\n" + $f + "\n"
  + "\n### Machine-readable report\n\n"
  + "```json\n" + $canon + "\n```\n"
end
'

# _fb_render <title|body> <canonical-payload>
_fb_render() {
  printf '%s\n' "$2" | jq -r --arg part "$1" --arg canon "$2" "$_FB_RENDER_JQ"
}

# -----------------------------------------------------------------------------
# Adapter discovery and declaration — mirrors scripts/boards/contract.sh: an
# adapter is identified by its declaration marker, read WITHOUT sourcing it.
# -----------------------------------------------------------------------------

# feedback_adapter_files — every adapter source in this directory, by its marker.
feedback_adapter_files() {
  local dir="$FEEDBACK_PORT_DIR" f found=0
  for f in "$dir"/*.sh; do
    [ -f "$f" ] || continue
    if grep -qE '^# @feedback-adapter:[[:space:]]*[a-z0-9][a-z0-9_-]*[[:space:]]*$' "$f"; then
      printf '%s\n' "$f"
      found=1
    fi
  done
  if [ "$found" -eq 0 ]; then
    echo "ERROR: no feedback adapters found in $dir (none carries a '# @feedback-adapter:' marker)" >&2
    return 1
  fi
}

# feedback_adapter_names — the transport name of every discovered adapter.
feedback_adapter_names() {
  local files f
  files="$(feedback_adapter_files)" || return 1
  while IFS= read -r f; do
    basename "$f" .sh
  done <<<"$files"
}

# feedback_adapter_declaration <name-or-path> <key> — one declaration key. A key
# declared twice is an error: a declaration that says two things is not one.
feedback_adapter_declaration() {
  local ref="$1" key="$2" file matches count
  if [ -f "$ref" ]; then file="$ref"; else file="${FEEDBACK_PORT_DIR}/${ref}.sh"; fi
  if [ ! -f "$file" ]; then
    echo "ERROR: no feedback adapter source for '$(_fb_flatten "$ref")'" >&2
    return 1
  fi
  matches="$(awk -v k="# @${key}:" '
    index($0, k) == 1 {
      sub(/^# @[A-Za-z0-9_-]+:[[:space:]]*/, "")
      sub(/[[:space:]]+$/, "")
      print
    }' "$file")"
  if [ -z "$matches" ]; then
    echo "ERROR: $file declares no '@${key}'" >&2
    return 1
  fi
  count="$(printf '%s\n' "$matches" | grep -c .)"
  if [ "$count" -gt 1 ]; then
    echo "ERROR: $file declares '@${key}' $count times" >&2
    return 1
  fi
  printf '%s\n' "$matches"
}

# _fb_transport_known <name> — the name is well-formed AND one of the discovered
# adapters. It is interpolated into a path that is then sourced, so it is
# validated as a whole string (=~ anchors across embedded newlines) and by set
# membership, never by "a file exists there".
_fb_transport_known() {
  local name="${1-}" n re='^[a-z0-9][a-z0-9_-]*$'
  [[ "$name" =~ $re ]] || return 1
  for n in $(feedback_adapter_names 2>/dev/null); do
    [ "$n" = "$name" ] && return 0
  done
  return 1
}

# _fb_adapter_call <name> <hook> [args...] — run one adapter hook in a subshell,
# so two adapters (the selected transport and the bundle floor) never share
# function names. A hook the adapter does not define is UNSUPPORTED (exit 2).
_fb_adapter_call() {
  local name="$1" hook="$2"
  shift 2
  # Re-checked here, at the one place a name becomes a sourced path, rather
  # than trusting every caller to have checked it.
  if ! _fb_transport_known "$name"; then
    echo "ERROR: refusing to load unknown feedback transport '$(_fb_flatten "$name")'" >&2
    return 65
  fi
  (
    # shellcheck source=/dev/null
    source "${FEEDBACK_PORT_DIR}/${name}.sh"
    if ! declare -F "$hook" >/dev/null; then
      echo "ERROR: feedback adapter '${name}' does not implement ${hook} - not supported" >&2
      exit 2
    fi
    "$hook" "$@"
  )
}
