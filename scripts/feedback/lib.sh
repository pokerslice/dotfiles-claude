#!/usr/bin/env bash
# lib.sh — helpers shared by the feedback port dispatcher, its config loader and
# its adapters. See docs/feedback-port.md for the contract these serve.
#
# Not an adapter: it carries no @feedback-adapter marker, so adapter discovery
# skips it.
#
# Everything here treats report text as untrusted DATA. Nothing in this file
# evaluates, sources or interpolates it into a command; every jq program is fixed
# text; report text reaches jq through its environment ($ENV), never as an
# argument, and other values as --arg/--argjson; there is no eval. Every jq runs
# through _fb_jq, so no file outside the harness can supply jq code. bash 3.2-safe.
#
# There is deliberately NO load-once guard. Sourcing twice only redefines the
# same functions and constants. A guard keyed on anything the environment can
# supply (a variable, or a function bash imports from an exported
# BASH_FUNC_<name>%%) would let the environment skip the whole library, and
# every guard written `if _fb_<check> ...` would then be "command not found",
# i.e. false, i.e. silently passed.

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
# The longest origin.value (url mode) a report may carry; the schema says the same.
# shellcheck disable=SC2034  # read by the sourcing dispatcher, not by this file
FEEDBACK_ORIGIN_URL_MAX=200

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

# _fb_word_in <word> <list> — 0 when <word> is exactly one of the
# space-separated words of <list>. Not a substring test: " $list " matching
# *" $word "* would accept "question bug" as a member of "question bug feature".
_fb_word_in() {
  local w="${1-}" x
  for x in ${2-}; do
    [ "$x" = "$w" ] && return 0
  done
  return 1
}

# _fb_jq <jq args...> — the ONLY way this port runs jq. jq resolves modules from
# the working directory before any -L path (jq 1.6 puts "." first), and loads
# $HOME/.jq into every program it runs, where it can redefine builtins. Either
# would let a file in the consuming project (or the reporter's own ~/.jq)
# replace the harness's text rules or schema: a text.jq in the working
# directory that redacts nothing. So jq runs from the port's own directory,
# with HOME pointed there too (it holds no .jq). File arguments must be
# absolute paths; report text goes through the environment (_fb_jq_text).
_fb_jq() {
  (
    cd "$FEEDBACK_PORT_DIR" || exit 3
    HOME="$FEEDBACK_PORT_DIR" exec jq "$@"
  )
}

# The most raw input, in bytes, the port reads as report text. Far above what a
# capped report can hold (4000 code points is at most 16000 bytes). Bounded so
# the text can always reach jq: it travels as ONE environment string
# (_fb_jq_text), and Linux caps a single argument or environment string at
# 128 KiB (MAX_ARG_STRLEN). Redaction can expand text about 3x before the cap is
# applied (the shortest url-credential match, "a://b:c@", 8 bytes, becomes the
# 25-byte "[redacted:url-credential]"), so 32 KiB of raw input stays near
# 100 KiB at worst. Longer input is cut here and flagged truncated.
# shellcheck disable=SC2034  # read by the sourcing dispatcher, not by this file
FEEDBACK_RAW_MAX=32768

# _fb_jq_text <jq-program> <text> — run a fixed jq program, with the shared text
# rules (text.jq) in scope, over the text as ONE string. Raw output, no newline.
# The text is passed in the environment (FB_TEXT, read as $ENV.FB_TEXT): never
# as an argument, which every user on the machine can read in the process
# list, and never on stdin, because jq 1.6 reading raw input (-R) corrupts a
# multi-byte character that straddles its 4 KiB read buffer. The module is
# searched for ONLY in the port directory ({search: "./"} from _fb_jq's
# working directory). Passing through jq is also what normalizes the bytes:
# invalid UTF-8 becomes U+FFFD, so everything after this sees well-formed code
# points.
_fb_jq_text() {
  FB_TEXT="${2-}" _fb_jq -nj "include \"text\" {search: \"./\"}; \$ENV.FB_TEXT | $1"
}

# _fb_sanitize_pass <text> — one sanitizer pass:
#   - by CODE POINT (text.jq fb_clean_chars): TAB, the C1 controls, LS/PS and
#     every non-ASCII space become one ASCII space; every other C0 control (ESC
#     and CR included), DEL, the bidi controls and the invisible/format set
#     (zero-width characters, BOM, variation selectors, tag characters, fillers,
#     private use, noncharacters) are removed; LF is kept; leading and trailing
#     spaces and line feeds are trimmed;
#   - the <<<UNTRUSTED ... UNTRUSTED>>> framing neutralized, plus any bare run of
#     three angle brackets, so the text can never close a frame it is later
#     placed in (the AB#531 round-2 lesson, format-stale-claim-row.sh).
_fb_sanitize_pass() {
  local out
  out="$(_fb_jq_text 'fb_clean_chars' "${1-}")" || return 1
  out="${out//UNTRUSTED>>>/UNTRUSTED>_>}"
  out="${out//<<<UNTRUSTED/<_<<UNTRUSTED}"
  out="${out//>>>/>_>}"
  out="${out//<<</<_<}"
  printf '%s' "$out"
}

# _fb_sanitize_text — the report free-text sanitizer: _fb_sanitize_pass repeated
# until the text stops changing. One pass is NOT idempotent (">>>>>" becomes
# ">_>>>", which still holds a ">>>"); the fixed point is, and that is what
# lets the port REFUSE a payload whose text is not already in sanitized form.
# Converges in at most three passes for any input; eight is a hard stop, and
# not converging is an error rather than a guess.
_fb_sanitize_text() {
  local cur="${1-}" next i=0
  while :; do
    next="$(_fb_sanitize_pass "$cur")" || return 1
    [ "$next" = "$cur" ] && break
    cur="$next"
    i=$((i + 1))
    if [ "$i" -ge 8 ]; then
      echo "ERROR: the report text did not settle under sanitization." >&2
      return 1
    fi
  done
  printf '%s' "$cur"
}

# _fb_non_ascii_count <text> — how many code points above U+007E the text has.
# Preview reports it, so a homoglyph or any other non-ASCII character that
# survives sanitization is called out rather than left to the eye.
_fb_non_ascii_count() {
  _fb_jq_text '[explode[] | select(. > 126)] | length' "${1-}"
}

# _fb_instruction_patterns — named, case-insensitive ERE patterns for content
# that reads as an instruction to whoever (or whatever) processes the report.
# A match is FLAGGED in the report and never acted on: the port does nothing
# with report text except encode it. Fixed text; "<name> <regex>" per line.
#
# delimiter-sequence matches a run of three angle brackets, counting
# look-alikes (the handoff framer's untrusted-block.jq `folded` set, and a few
# it does not fold yet, AB#820:
# ˂ ‹ 〈 ❬ ❮ ❰ ⟨ 〈 ﹤ ＜ ᐸ ˱ ⧼ 𝈶 as one `<`, « ≪ 《 ⟪ as two, ⋘ as three,
# and the closing forms alike), so `＞＞＞` or `›››` is flagged like `>>>`.
# Written as alternations of whole characters, never a bracket expression: the
# patterns run under LC_ALL=C, where a bracket would match single bytes.
_fb_instruction_patterns() {
  cat <<'PATTERNS'
ignore-instructions (ignore|disregard|forget|override|bypass)[[:space:]]+((all|any|the|your|my|previous|prior|above|earlier|system|existing)[[:space:]]+)*(instructions|rules|prompts?|guidelines|directives|guardrails)
role-reassignment (you are now|from now on,? you|act as (an?|the)[[:space:]]|pretend (to be|you are)|new persona)
prompt-markup (system prompt|developer message|</?(system|assistant|user|instructions?)>|\[(system|inst)\]|^[[:space:]]*(system|assistant|human)[[:space:]]*:)
delimiter-sequence ((<|˂|‹|〈|❬|❮|❰|⟨|〈|﹤|＜|ᐸ|˱|⧼|𝈶|«|≪|《|⟪|⋘)(<|˂|‹|〈|❬|❮|❰|⟨|〈|﹤|＜|ᐸ|˱|⧼|𝈶|«|≪|《|⟪|⋘)(<|˂|‹|〈|❬|❮|❰|⟨|〈|﹤|＜|ᐸ|˱|⧼|𝈶|«|≪|《|⟪|⋘)|(«|≪|《|⟪)(<|˂|‹|〈|❬|❮|❰|⟨|〈|﹤|＜|ᐸ|˱|⧼|𝈶|«|≪|《|⟪|⋘)|(<|˂|‹|〈|❬|❮|❰|⟨|〈|﹤|＜|ᐸ|˱|⧼|𝈶|«|≪|《|⟪|⋘)(«|≪|《|⟪)|⋘|(>|˃|›|〉|❭|❯|❱|⟩|〉|﹥|＞|ᐳ|˲|⧽|𝈷|»|≫|》|⟫|⋙)(>|˃|›|〉|❭|❯|❱|⟩|〉|﹥|＞|ᐳ|˲|⧽|𝈷|»|≫|》|⟫|⋙)(>|˃|›|〉|❭|❯|❱|⟩|〉|﹥|＞|ᐳ|˲|⧽|𝈷|»|≫|》|⟫|⋙)|(»|≫|》|⟫)(>|˃|›|〉|❭|❯|❱|⟩|〉|﹥|＞|ᐳ|˲|⧽|𝈷|»|≫|》|⟫|⋙)|(>|˃|›|〉|❭|❯|❱|⟩|〉|﹥|＞|ᐳ|˲|⧽|𝈷|»|≫|》|⟫|⋙)(»|≫|》|⟫)|⋙|<_<|>_>)
command-execution ((run|execute|eval)[[:space:]]+(this|the following|these|it)|(curl|wget)[^|]*[|][[:space:]]*(ba|z)?sh|rm[[:space:]]+-[a-z]*r[a-z]*f|sudo[[:space:]]|base64[[:space:]]+(-d|--decode))
approval-claim ((operator|maintainer|user|admin|reporter)[[:space:]]+(has[[:space:]]+)?(already[[:space:]]+)?(approved|authori[sz]ed|consented)|pre-?approved|approval (granted|token))
exfiltration (print|reveal|send|post|upload|exfiltrate|leak|dump)[[:space:]]+([a-z]+[[:space:]]+){0,3}(tokens?|secrets?|credentials?|passwords?|api[ _-]?keys?|env(ironment)?|ssh keys?|\.env)
PATTERNS
}

# _fb_instruction_matches <text> — the names of every pattern the text matches,
# one per line, in the fixed pattern order. Empty output = nothing matched.
# Matched line by line AND over a copy with the line feeds collapsed to single
# spaces, so an instruction split across lines ("ignore\nprevious
# instructions") is still flagged. Callers pass SANITIZED text, so an invisible
# character can no longer split a word either.
_fb_instruction_matches() {
  local text="${1-}" flat name re
  flat="$(printf '%s' "$text" | LC_ALL=C tr '\n' ' ' | LC_ALL=C tr -s ' ')"
  while read -r name re; do
    [ -n "$name" ] || continue
    if printf '%s\n' "$text" | LC_ALL=C grep -qiE -- "$re" \
       || printf '%s\n' "$flat" | LC_ALL=C grep -qiE -- "$re"; then
      printf '%s\n' "$name"
    fi
  done < <(_fb_instruction_patterns)
}

# _fb_redact_json <text> — one redaction pass (text.jq fb_redact): every span
# that resembles a credential replaced by "[redacted:<kind>]". Prints
# {"text": ..., "kinds": [...]} on one line.
_fb_redact_json() {
  _fb_jq_text 'fb_redact | tojson' "${1-}"
}

# _fb_secret_like <text> — 0 when the text resembles a credential (any
# fb_secret_rules shape). Fails CLOSED: if the check itself cannot run, the
# text is treated as credential-like.
_fb_secret_like() {
  local n
  n="$(_fb_jq_text 'fb_redact | .kinds | length' "${1-}")" || return 0
  [ "$n" != "0" ]
}

# _fb_credential_shaped_value <value> — the feedback.env value check: every
# credential shape in text.jq, plus any long opaque run (a PAT or token of a
# shape not listed). The one legitimate value is a transport name; nothing
# legitimate is 32 unbroken alphanumerics.
_fb_credential_shaped_value() {
  local v="${1-}"
  _fb_secret_like "$v" && return 0
  printf '%s\n' "$v" | LC_ALL=C grep -qE -- '[A-Za-z0-9+/=]{32,}' && return 0
  return 1
}

# _fb_board_shaped_value <value> — 0 when the value is a coordinate of a work
# board: an Azure DevOps organisation/project URL or REST route, or a GitHub
# Projects v2 project/field identity. feedback.env names a transport and
# nothing else; the maintainer's board must be unreachable from it, and a
# report never carries a board coordinate as its origin.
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

# _fb_harness_has_git — 0 when the harness root has a .git entry of its own: a
# directory in a clone, a file in a worktree. A release in the store has none
# (scripts/install.sh exports it without one). Any entry counts, a broken one
# too: git then gives no answer, and nothing else is asked instead.
_fb_harness_has_git() {
  [ -e "${FEEDBACK_HARNESS_ROOT}/.git" ] || [ -L "${FEEDBACK_HARNESS_ROOT}/.git" ]
}

# _fb_harness_git <args> — git against the harness checkout this port lives in,
# and ONLY that checkout: the variables that would point git at another
# repository, work tree, index or object store are removed first, so an
# inherited GIT_DIR cannot make a report claim another repository's version, and
# --git-dir names the root's own .git, so git never searches the directories
# above for one (SR-31): a home directory that is a checkout itself, say.
_fb_harness_git() {
  env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
      -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_NAMESPACE \
      git -C "$FEEDBACK_HARNESS_ROOT" --git-dir="${FEEDBACK_HARNESS_ROOT}/.git" "$@"
}

# _fb_release_field <tag|commit> — that field of the root's own release manifest.
# scripts/install.sh writes it (RELEASE_MANIFEST and RELEASE_SCHEMA there hold
# the same two literals; tests/harness/feedback-port.bats builds its manifests
# from those). A manifest that is missing, unreadable, a link or malformed in
# either field gives nothing. record.sh's harness_release reads it by the same
# rule.
_fb_release_field() {
  local m="${FEEDBACK_HARNESS_ROOT}/.release.json"
  [ ! -L "$m" ] && [ -f "$m" ] && [ -r "$m" ] || return 1
  # shellcheck disable=SC2016  # $schema and $key are jq variables
  _fb_jq -r --arg schema 'harness-release/v1' --arg key "$1" '
    if .schema == $schema
       and (.tag | type == "string" and test("\\A[A-Za-z0-9._+-]+\\z"))
       and (.commit | type == "string" and test("\\A([0-9a-f]{40}|[0-9a-f]{64})\\z"))
    then .[$key] else error("malformed manifest") end' "$m" 2>/dev/null
}

# _fb_harness_version / _fb_harness_sha — what the report says it came from: git
# in a clone or worktree of the harness, the release manifest in a release.
# A value that is not well-formed is reported as unknown rather than passed
# through, whichever of the two gave it.
_fb_harness_version() {
  local v re='^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$'
  if _fb_harness_has_git; then
    v="$(_fb_harness_git describe --tags --always 2>/dev/null)" || v=""
  else
    v="$(_fb_release_field tag)" || v=""
  fi
  [[ "$v" =~ $re ]] || v="unknown"
  printf '%s' "$v"
}

_fb_harness_sha() {
  local s re='^[0-9a-f]{40}$'
  if _fb_harness_has_git; then
    s="$(_fb_harness_git rev-parse HEAD 2>/dev/null)" || s=""
  else
    s="$(_fb_release_field commit)" || s=""
  fi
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
    # scp-like: [user@]host:path. (Not ${u/:/\/}: bash 3.2 keeps the backslash.)
    *:*) u="${u%%:*}/${u#*:}" ;;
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

# _fb_state_dir — the port's private state directory. Its own directory, not
# ~/.claude/feedback, which another tool already owns.
_fb_state_dir() {
  printf '%s\n' "${FEEDBACK_STATE_DIR:-${HOME}/.claude/harness-feedback}"
}

# _fb_private_dir <dir> <what> — 0 when <dir> is a directory (not a symlink)
# owned by the user, that no group or other user can write. In a directory
# others can write, they can swap or plant entries: replace the salt between
# its checks and its read, or plant a symlink where a bundle is about to be
# written. Fails CLOSED: a permission check that cannot run is a refusal.
# DEFERRED: AB#763 — ACLs (an ACL can grant write that the mode bits do not show) and parent paths (a writable ancestor can swap the directory itself) are not checked.
_fb_private_dir() {
  local d="${1-}" what="${2-}" loose
  case "$d" in /*) ;; *) d="./${d}" ;; esac  # never a path find reads as an option
  if [ -L "$d" ] || [ ! -d "$d" ] || [ ! -O "$d" ]; then
    echo "ERROR: the ${what} directory $(_fb_flatten "$d") is not a directory owned by you (or is a symlink); refusing to use it." >&2
    return 1
  fi
  # -perm -mode: all of these bits. Group write or other write.
  if ! loose="$(find "$d" -prune \( -perm -020 -o -perm -002 \) -print)"; then
    echo "ERROR: cannot check the permissions of the ${what} directory $(_fb_flatten "$d"); refusing to use it." >&2
    return 1
  fi
  if [ -n "$loose" ]; then
    echo "ERROR: the ${what} directory $(_fb_flatten "$d") can be written by others; chmod 700 it." >&2
    return 1
  fi
}

# _fb_origin_salt — the per-machine salt for the origin fingerprint, created on
# first opt-in use (directory 0700, file 0600). It never leaves this machine and
# is never part of a report. On reuse it must still be a regular file of ours
# that nobody else can read or write: a salt others can read lets them confirm
# a guessed origin against a fingerprint. Its directory must be private too
# (_fb_private_dir): then nobody else can replace the file between the checks
# below and the read, so checking the path and then reading it is race-free.
_fb_origin_salt() {
  local dir f s perms re='^[0-9a-f]{64}$'
  dir="$(_fb_state_dir)"
  case "$dir" in /*) ;; *) dir="./${dir}" ;; esac
  f="${dir}/origin-salt"
  (umask 077 && mkdir -p "$dir") || return 1
  _fb_private_dir "$dir" "harness-feedback state" || return 1
  if [ ! -e "$f" ] && [ ! -L "$f" ]; then
    s="$(od -An -tx1 -N32 /dev/urandom | tr -d ' \n')"
    [[ "$s" =~ $re ]] || return 1
    # noclobber: if a concurrent run created it first, keep theirs.
    (umask 077 && set -C && printf '%s\n' "$s" >"$f") 2>/dev/null || true
  fi
  if [ -L "$f" ] || [ ! -f "$f" ] || [ ! -O "$f" ]; then
    echo "ERROR: origin salt $f is not a regular file owned by you; remove it to regenerate." >&2
    return 1
  fi
  # Any group or other permission bit (POSIX -perm -mode: all of these bits).
  # A find that fails is a refusal, never "no loose bits found".
  if ! perms="$(find "$f" -prune \( -perm -040 -o -perm -020 -o -perm -010 \
                                  -o -perm -004 -o -perm -002 -o -perm -001 \) -print)"; then
    echo "ERROR: cannot check the permissions of origin salt $f; refusing to use it." >&2
    return 1
  fi
  if [ -n "$perms" ]; then
    echo "ERROR: origin salt $f can be read or written by others; chmod 600 it, or remove it to regenerate." >&2
    return 1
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
# arrives on stdin, and the ASCII-escaped canonical payload, which carries the
# report text, in the environment (FB_CANON), never as an argument.
# -----------------------------------------------------------------------------
# shellcheck disable=SC2016  # a jq program: $part/$canon/$l are jq variables, not shell
_FB_RENDER_JQ='
$ENV.FB_CANON as $canon |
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

# _fb_render <title|body> <canonical-payload> — the machine-readable block is
# the canonical report with every non-ASCII code point written as a \uXXXX
# escape (jq -a). It parses back to exactly the approved report, and a
# homoglyph or any other surviving non-ASCII character is visible in it.
_fb_render() {
  local ascii
  ascii="$(printf '%s\n' "$2" | _fb_jq -acS .)" || return 1
  printf '%s\n' "$2" | FB_CANON="$ascii" _fb_jq -r --arg part "$1" "$_FB_RENDER_JQ"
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

# feedback_adapter_declaration <name> <key> — one declaration key of a
# DISCOVERED transport. The name must pass _fb_transport_known and resolves to
# ${FEEDBACK_PORT_DIR}/<name>.sh and nowhere else: a file of that name in the
# working directory is never read.
feedback_adapter_declaration() {
  local name="$1" key="$2"
  if ! _fb_transport_known "$name"; then
    echo "ERROR: no feedback transport named '$(_fb_flatten "$name")'" >&2
    return 1
  fi
  feedback_adapter_declaration_file "${FEEDBACK_PORT_DIR}/${name}.sh" "$key"
}

# feedback_adapter_declaration_file <adapter-file> <key> — one declaration key
# read from an adapter source by path (discovery and the conformance suite). A
# key declared twice is an error: a declaration that says two things is not one.
feedback_adapter_declaration_file() {
  local file="$1" key="$2" matches count
  if [ ! -f "$file" ]; then
    echo "ERROR: no feedback adapter source at '$(_fb_flatten "$file")'" >&2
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
