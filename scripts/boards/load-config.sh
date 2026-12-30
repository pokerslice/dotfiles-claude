#!/usr/bin/env bash
# load-config.sh — Load per-project board configuration and fail closed when missing.
#
# PARSES (never sources) a board.env file of KEY=value lines, e.g.:
#   BOARD_PLATFORM=azuredevops
#   AZDO_ORG=...
#   AZDO_PROJECT=...
#   AZDO_COMPONENT=...
#   AZDO_COMPONENT_ID=...
# Only the keys in the allowlist below are accepted, and no expansion or
# substitution is performed on any value (AB#742, REQ-384). The grammar is
# spelled out above _board_cfg_parse_line.
#
# Resolution order:
#   1. $BOARD_CONFIG if set (explicit path)
#   2. board.env at git repo root (git rev-parse --show-toplevel)
#   3. ./board.env in current directory
#
# FAIL CLOSED:
#   * config file missing, or a required variable unset  → returns 1
#   * the file is not valid board.env data                 → returns 65, naming
#     the file and line, and assigns NOTHING
# No fallback to any hardcoded defaults. Callers that are commands (port.sh,
# record-verification.sh) exit 65 for every load failure.
#
# What this does and does not promise. Reading board.env never executes
# anything in it, and a value is assigned exactly as the file spells it. The
# values still MEAN something to the code that uses them: BOARD_PLATFORM picks
# the adapter port.sh sources (port.sh checks it against the shipped adapters),
# MOCK_BOARD_STATE names a file the mock board writes (constrained below), and
# the coordinate keys reach platform API calls. board.env is data, but it is
# still security-relevant data and is reviewed as such.
#
# Usage: source this file before calling board adapters or port functions. It
# turns on `set -euo pipefail` in the caller (as it always has) and otherwise
# leaves behind only the configuration variables it assigned: every helper and
# temporary is function-local or unset before it returns, on every path.
#
# EXECUTED (not sourced) as `load-config.sh --accepted-keys` it reads no
# configuration: it prints the accepted keys, space-separated on one line, and
# exits 0. That is how a caller that must know the list (the intake bridge
# clears these from its environment, but for two values it keeps, AB#832) takes
# it from here instead of keeping a second copy. A sourcing shell never takes
# that path, whatever its own arguments are.
set -euo pipefail

# Accepted keys — each is read from board.env by a real consumer:
#   BOARD_PLATFORM                      port.sh adapter selection; validated below
#                                       and again by port.sh / record-verification.sh
#   AZDO_ORG AZDO_PROJECT AZDO_COMPONENT AZDO_COMPONENT_ID
#                                       azuredevops.sh coordinates; the last two
#                                       also mock.sh's component stamp (AB#665)
#   AZDO_READY_TAG                      azuredevops.sh query_ready (AB#597)
#   AZDO_DISABLE_AAD                    azuredevops.sh auth (contract optional key)
#   GITHUB_OWNER GITHUB_REPO GITHUB_PROJECT_ID GITHUB_PROJECT_NUMBER
#   GH_FIELD_STATE_ID GH_FIELD_PRIORITY_ID GH_FIELD_SATISFIES_ID GH_FIELD_VERIFICATION_ID
#                                       github.sh coordinates and field ids
#   MOCK_BOARD_STATE                    mock.sh state path (contract optional key);
#                                       from the FILE it must be a relative path,
#                                       resolved against the board.env's directory
#   BOARD_DRY_RUN                       github.sh / mock.sh no-write mode
#                                       (templates/board.env.mock.example)
#   OPERATOR_ID                         the drain's claim owner, read from
#                                       board.env (drain references/board-ops.md)
# Adding a key means adding a consumer first; docs/board-port.md § Configuration
# contract lists the per-platform keys and the suite checks every one loads.
# DEFERRED: AB#754 — AZDO_DISABLE_AAD and BOARD_DRY_RUN are still accepted from
#   the file, where a branch can set them; whether a file may lower or change
#   authority settings at all is that item's decision.
# DEFERRED: AB#755 — AZDO_COMPONENT and AZDO_READY_TAG reach WIQL / JSON-patch
#   bodies in azuredevops.sh; a per-key value charset belongs with that item.
_BOARD_CFG_ALLOWED_KEYS="BOARD_PLATFORM \
  AZDO_ORG AZDO_PROJECT AZDO_COMPONENT AZDO_COMPONENT_ID AZDO_READY_TAG AZDO_DISABLE_AAD \
  GITHUB_OWNER GITHUB_REPO GITHUB_PROJECT_NUMBER GITHUB_PROJECT_ID \
  GH_FIELD_STATE_ID GH_FIELD_PRIORITY_ID GH_FIELD_SATISFIES_ID GH_FIELD_VERIFICATION_ID \
  MOCK_BOARD_STATE BOARD_DRY_RUN OPERATOR_ID"

# --accepted-keys: only when this file is the program being run (see Usage).
if [ "${BASH_SOURCE[0]:-}" = "$0" ] && [ "${1:-}" = "--accepted-keys" ]; then
  printf '%s\n' "$_BOARD_CFG_ALLOWED_KEYS" | tr -s ' '
  exit 0
fi

# Explicit character sets, never ranges: a range in a glob bracket follows the
# collation of the active locale, and the platform name must mean the same
# thing under every locale. (Parsing runs under LC_ALL=C regardless.)
_BOARD_CFG_LOWER='abcdefghijklmnopqrstuvwxyz'
_BOARD_CFG_UPPER='ABCDEFGHIJKLMNOPQRSTUVWXYZ'
_BOARD_CFG_DIGIT='0123456789'

# _board_cfg_refuse <file> <line> <message> — report a refusal. The caller returns 65.
_board_cfg_refuse() {
  echo "ERROR: $1 line $2: $3" >&2
  echo "       board.env is configuration data, not a shell script; nothing from it was loaded." >&2
}

# board.env grammar (AB#742). board.env is PARSED, never sourced.
#
# Sourcing made this file executable code: a `$(…)`, a backtick or a `; cmd` in
# a branch's board.env ran at the next board operation — before any review
# looked at the change, and before anything could check it. It is now read as
# data, the way scripts/forge/load-config.sh reads forge.env.
# DEFERRED: AB#756 — this parser MIRRORS the forge loader's instead of sharing
#   it (different key sets, credential lists and exit codes, and each loader is
#   pinned by its own suite); a shared parser is that item.
#
# Whole file, before any line is parsed: a NUL byte, or any C0 control byte
# other than TAB / LF / CR (and DEL), refuses the file. bash 3.2 truncates a
# line at NUL, so such a file would be checked as something other than what it
# is. A CR is accepted only as the last byte of a line (Windows line endings).
#
# Per line, after the trailing CR and surrounding whitespace are stripped:
#   * blank, or `# comment`                → ignored
#   * [export |declare -x |readonly ]KEY=VALUE
#       The three prefixes are ACCEPTED BUT IGNORED: the variable is assigned
#       as a plain shell variable, never exported or made readonly.
#       DEFERRED: AB#756 — giving `export` its shell meaning.
#     KEY    a shell identifier, and on the allowlist above
#     VALUE  one of
#       'single quoted'   literal; must not contain a single quote
#       "double quoted"   literal; must not contain $, \, or a backtick
#                         (the shell would expand or unescape them)
#       unquoted          literal up to the first whitespace-then-#; must not
#                         contain whitespace, a quote, $ \ | & < > ( ) ` ;
#                         or a ~ at its start or after a colon (the shell
#                         would split, quote-join, expand, or run it)
#     After a closing quote: nothing, or whitespace and then a `# comment`.
#     `"x"#c` is refused — the shell reads that as the value x#c.
#   A VALUE containing `$(`, a backtick or `;` is refused in any quoting.
#   MOCK_BOARD_STATE from the file must be relative, with no `..` component and
#   no symlink along it; it is resolved against the board.env's directory.
#     (An absolute MOCK_BOARD_STATE is the operator's to give: export it.)
#
# Every refusal returns 65 and assigns nothing — the whole file is validated
# before the first variable is set. Key refusals enforce the allowlist and keep
# credentials out. Each VALUE refusal covers a spelling the shell would have
# read differently from its literal text, a byte the parser will not reason
# about, or a path that would select code or a write target; the loader stops
# and names the line rather than assign a different string than the file
# appears to hold.
#
# Precedence. An already-set, non-empty variable in the sourcing shell wins
# over the file for EVERY accepted key; the file fills in the rest (12-factor).
# Before AB#742 that held only for the coordinate keys; the remaining accepted
# keys (AZDO_READY_TAG, AZDO_DISABLE_AAD, MOCK_BOARD_STATE, BOARD_DRY_RUN,
# OPERATOR_ID) let the file override the operator — the wrong way round for a
# file a branch can change. This is an intentional deviation from the old
# behaviour. "Set" means set in the shell, exported or not: the documented
# `BOARD_PLATFORM=x; source scripts/boards/port.sh` form relies on it. The
# consequence: re-sourcing this file in the same shell with a different
# BOARD_CONFIG keeps the values the first load assigned. Load a second board in
# a fresh process (or unset the keys first).

# _board_cfg_parse_line — parse one line already known to be an assignment.
# Reads (dynamic scope) $file $lineno $line $cfg_dir; sets $key $val. Returns
# 0 when accepted, 65 after reporting a refusal.
_board_cfg_parse_line() {
  local inner rest q comp walk remaining

  case "$line" in
    'export '*)     line="${line#export }" ;;
    'declare -x '*) line="${line#declare -x }" ;;
    'readonly '*)   line="${line#readonly }" ;;
  esac

  key="${line%%=*}"
  if [ "$key" = "$line" ]; then
    _board_cfg_refuse "$file" "$lineno" "not a KEY=value assignment."
    return 65
  fi
  case "$key" in
    ''|[!_${_BOARD_CFG_LOWER}${_BOARD_CFG_UPPER}]*|*[!_${_BOARD_CFG_LOWER}${_BOARD_CFG_UPPER}${_BOARD_CFG_DIGIT}]*)
      _board_cfg_refuse "$file" "$lineno" "the key is not a valid variable name."
      return 65 ;;
  esac
  val="${line#*=}"

  # Credential-shaped keys are reported specifically: board configuration
  # carries coordinates, never authority (REQ-524). The value is not echoed.
  case "$key" in
    *_TOKEN|*_PAT|*_SECRET|*_PASSWORD|*_API_KEY|TOKEN|PAT|SECRET|PASSWORD)
      _board_cfg_refuse "$file" "$lineno" "assigns '$key' — board configuration must never carry a credential (docs/board-port.md § Authorization)."
      return 65 ;;
  esac
  case " $_BOARD_CFG_ALLOWED_KEYS " in
    *" $key "*) ;;
    *)
      case "$key" in
        BOARD_PROFILE|BOARD_CONFIG|RUNNER_ID|STALE_CLAIM_THRESHOLD_MINUTES|MOCK_LOCK_STALE_SECONDS)
          _board_cfg_refuse "$file" "$lineno" "'$key' is an environment variable, not a board.env key — export it in the environment instead." ;;
        *)
          _board_cfg_refuse "$file" "$lineno" "unknown key '$key'. Accepted keys: $(printf '%s' "$_BOARD_CFG_ALLOWED_KEYS" | tr -s ' ')" ;;
      esac
      return 65 ;;
  esac

  q="${val:0:1}"
  case "$q" in
    "'"|'"')
      inner="${val:1}"
      case "$inner" in
        *"$q"*) ;;
        *) _board_cfg_refuse "$file" "$lineno" "the value of $key has an unterminated quote."
           return 65 ;;
      esac
      rest="${inner#*"$q"}"
      inner="${inner%%"$q"*}"
      case "$rest" in
        '') ;;
        [[:space:]]*)
          rest="${rest#"${rest%%[![:space:]]*}"}"
          case "$rest" in
            ''|'#'*) ;;
            *) _board_cfg_refuse "$file" "$lineno" "the value of $key has text after its closing quote."
               return 65 ;;
          esac ;;
        *) _board_cfg_refuse "$file" "$lineno" "the value of $key has text directly after its closing quote; the shell would join it to the value."
           return 65 ;;
      esac
      val="$inner" ;;
    *)
      # A comment starts only at whitespace followed by `#`.
      val="${val%%[[:space:]]#*}"
      val="${val%"${val##*[![:space:]]}"}" ;;
  esac

  # The payload scan runs on the VALUE alone — a trailing comment is not part
  # of it — and applies in every quoting.
  # shellcheck disable=SC2016  # the literal two characters $( are the target
  case "$val" in
    *'$('*|*'`'*|*';'*)
      _board_cfg_refuse "$file" "$lineno" "the value of $key contains shell command syntax (\$(, a backtick or ;)."
      return 65 ;;
  esac

  case "$q" in
    '"')
      case "$val" in
        *'$'*|*\\*)
          _board_cfg_refuse "$file" "$lineno" "the value of $key contains \$ or \\ inside double quotes, which the shell would expand or unescape. Remove them, or single-quote the value if the literal characters are intended."
          return 65 ;;
      esac ;;
    "'") : ;;
    *)
      case "$val" in
        *[[:space:]]*|*\"*|*\'*|*\$*|*\\*|*\|*|*\&*|*\<*|*\>*|*\(*|*\)*)
          _board_cfg_refuse "$file" "$lineno" "the unquoted value of $key contains whitespace, a quote or one of \$ \\ | & < > ( ) — quote the literal value."
          return 65 ;;
        '~'*|*':~'*)
          _board_cfg_refuse "$file" "$lineno" "the unquoted value of $key has a ~ the shell would expand (at its start or after a colon); no tilde expansion is performed — write the full value, or quote it."
          return 65 ;;
      esac ;;
  esac

  # BOARD_PLATFORM selects a file port.sh SOURCES, so from the file it must be
  # a platform name, never a path. port.sh re-checks whatever value it ends up
  # with (the environment's included) against the shipped adapters.
  if [ "$key" = "BOARD_PLATFORM" ]; then
    case "$val" in
      [!${_BOARD_CFG_LOWER}${_BOARD_CFG_DIGIT}]*|*[!${_BOARD_CFG_LOWER}${_BOARD_CFG_DIGIT}_-]*)
        _board_cfg_refuse "$file" "$lineno" "BOARD_PLATFORM must be a platform name (lowercase letters, digits, _ and -, starting with a letter or digit), never a path."
        return 65 ;;
    esac
  fi

  # MOCK_BOARD_STATE names a file the mock board CREATES and WRITES. From the
  # file it is constrained to a relative path under the board.env's directory;
  # an operator who wants it elsewhere exports it (env wins, unconstrained).
  # This confines the board.env SPELLING of the path only.
  # DEFERRED: AB#759 — mock.sh's own write path (its temp file name, the
  #   default path, and symlink handling at write time) is that item.
  if [ "$key" = "MOCK_BOARD_STATE" ] && [ -n "$val" ]; then
    case "$val" in
      /*|'~'*)
        _board_cfg_refuse "$file" "$lineno" "MOCK_BOARD_STATE in board.env must be a relative path (resolved against the board.env's directory); export MOCK_BOARD_STATE for any other location."
        return 65 ;;
    esac
    case "/$val/" in
      */../*)
        _board_cfg_refuse "$file" "$lineno" "MOCK_BOARD_STATE in board.env must not contain a '..' component."
        return 65 ;;
    esac
    walk="$cfg_dir"
    remaining="$val"
    while [ -n "$remaining" ]; do
      comp="${remaining%%/*}"
      if [ "$comp" = "$remaining" ]; then remaining=""; else remaining="${remaining#*/}"; fi
      case "$comp" in ''|.) continue ;; esac
      walk="$walk/$comp"
      if [ -L "$walk" ]; then
        _board_cfg_refuse "$file" "$lineno" "MOCK_BOARD_STATE in board.env passes through a symlink ($walk); export MOCK_BOARD_STATE to choose a location outside the board.env's directory."
        return 65
      fi
    done
    val="$cfg_dir/$val"
  fi
  return 0
}

_board_cfg_load() {
  local LC_ALL=C
  local file="${BOARD_CONFIG:-}" git_root="" cfg_dir="" bad_line=""
  local line="" lineno=0 key="" val="" i=0 rc=0
  local -a keys=() vals=() pre=() _missing_vars=()

  if [ -z "$file" ]; then
    # Try to find git repo root
    if git rev-parse --show-toplevel >/dev/null 2>&1; then
      git_root="$(git rev-parse --show-toplevel)"
      file="${git_root}/board.env"
    else
      # Not in a git repo, try ./board.env
      file="./board.env"
    fi
  fi

  if [ ! -f "$file" ]; then
    echo "ERROR: Board configuration file not found: $file" >&2
    echo "" >&2
    echo "Board operations require a board.env file at your project root containing:" >&2
    echo "  BOARD_PLATFORM=azuredevops" >&2
    echo "  AZDO_ORG=your-org" >&2
    echo "  AZDO_PROJECT=your-project" >&2
    echo "  AZDO_COMPONENT=your-component" >&2
    echo "  AZDO_COMPONENT_ID=123" >&2
    echo "" >&2
    echo "See templates/board.env.example for a template." >&2
    echo "Set BOARD_CONFIG=/path/to/board.env to use a non-default location." >&2
    return 1
  fi

  if ! cfg_dir="$(cd "$(dirname "$file")" 2>/dev/null && pwd -P)"; then
    echo "ERROR: cannot resolve the directory of $file" >&2
    return 65
  fi

  # Control bytes (see the grammar above). Delete every allowed byte; whatever
  # survives on a line is a control byte, mapped to X so awk can see it even
  # when it is a NUL.
  if ! bad_line="$(LC_ALL=C tr -d '\011\015\040-\176\200-\377' <"$file" \
      | LC_ALL=C tr '\000-\010\013\014\016-\037\177' 'X' \
      | LC_ALL=C awk 'length($0) > 0 { print NR; exit }')"; then
    echo "ERROR: could not scan $file for control bytes" >&2
    return 65
  fi
  if [ -n "$bad_line" ]; then
    _board_cfg_refuse "$file" "$bad_line" "contains a NUL or control byte."
    return 65
  fi

  # shellcheck disable=SC2094  # $file is only NAMED in refusal messages, never written
  while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    line="${line%$'\r'}"
    case "$line" in
      *$'\r'*)
        _board_cfg_refuse "$file" "$lineno" "contains a carriage return inside the line."
        return 65 ;;
    esac
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    case "$line" in ''|'#'*) continue ;; esac

    rc=0
    _board_cfg_parse_line || rc=$?
    [ "$rc" -eq 0 ] || return 65

    keys+=("$key")
    vals+=("$val")
    # Precedence is decided against the shell as it was BEFORE the file, so a
    # key the file repeats still resolves last-assignment-wins.
    if [ -n "${!key:-}" ]; then pre+=(1); else pre+=(0); fi
  done <"$file"

  # The whole file is valid: assign. printf -v assigns without eval, and to the
  # global — none of these names is local here.
  i=0
  while [ "$i" -lt "${#keys[@]}" ]; do
    if [ "${pre[$i]}" = "0" ]; then
      printf -v "${keys[$i]}" '%s' "${vals[$i]}"
    fi
    i=$((i + 1))
  done

  # Validate required variables for the selected platform. Adding a platform
  # means adding a case here; validate-config.sh reads these _missing_vars
  # lines as the code-side statement of the configuration contract.
  [ -z "${BOARD_PLATFORM:-}" ] && _missing_vars+=("BOARD_PLATFORM")

  case "${BOARD_PLATFORM:-azuredevops}" in
    azuredevops)
      [ -z "${AZDO_ORG:-}" ] && _missing_vars+=("AZDO_ORG")
      [ -z "${AZDO_PROJECT:-}" ] && _missing_vars+=("AZDO_PROJECT")
      [ -z "${AZDO_COMPONENT:-}" ] && _missing_vars+=("AZDO_COMPONENT")
      [ -z "${AZDO_COMPONENT_ID:-}" ] && _missing_vars+=("AZDO_COMPONENT_ID")
      ;;
    github)
      [ -z "${GITHUB_OWNER:-}" ] && _missing_vars+=("GITHUB_OWNER")
      [ -z "${GITHUB_REPO:-}" ] && _missing_vars+=("GITHUB_REPO")
      [ -z "${GITHUB_PROJECT_ID:-}" ] && _missing_vars+=("GITHUB_PROJECT_ID")
      ;;
    *)
      # Unknown platform: nothing platform-specific to validate here. If no matching
      # scripts/boards/<platform>.sh exists, port.sh fails later with "adapter not
      # found" — which is the contract REQ-323 pins for an unrecognised platform.
      : ;;
  esac

  if [ ${#_missing_vars[@]} -gt 0 ]; then
    echo "ERROR: Board configuration is incomplete: $file" >&2
    echo "" >&2
    echo "Missing required variables:" >&2
    for i in "${_missing_vars[@]}"; do
      echo "  - $i" >&2
    done
    echo "" >&2
    echo "See templates/board.env.example for required configuration." >&2
    return 1
  fi
  return 0
}

# Run, then remove every helper and constant on EVERY exit path, so the caller's
# shell keeps only the configuration it asked for.
_board_cfg_run() {
  local rc=0
  _board_cfg_load || rc=$?
  unset -f _board_cfg_load _board_cfg_parse_line _board_cfg_refuse _board_cfg_run
  unset _BOARD_CFG_ALLOWED_KEYS _BOARD_CFG_LOWER _BOARD_CFG_UPPER _BOARD_CFG_DIGIT
  return "$rc"
}
# The failure status leaves this file through an explicit `return`, never as a
# failing top-level command. Under `set -e` (turned on above), bash 3.2 lets a
# failing simple command at the top level of a SOURCED file terminate the
# sourcing shell even when the caller wrote `if ! source …` or `source … ||` —
# so port.sh's `exit 65` was never reached and a missing or incomplete board.env
# exited 1 (DECLINED). bash 5 does not do this; macOS /bin/bash is 3.2.
_board_cfg_run || return $?
