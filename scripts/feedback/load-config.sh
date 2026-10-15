#!/usr/bin/env bash
# load-config.sh — load and validate feedback.env, the feedback port's per-project
# configuration. See docs/feedback-port.md § feedback.env.
#
# feedback.env selects a TRANSPORT and nothing else. It cannot say where a
# report goes: the destination of every remote transport is pinned by the
# harness itself (a constant in the adapter, e.g. github-issues.sh), so a
# consuming project, or anyone who can write its files, cannot point the port
# at an address of their choosing. It is the one harness file a consuming
# project carries that concerns outward traffic, so it is validated as hostile
# input:
#
#   - PARSED as data, never sourced: no expansion, no substitution, nothing in
#     it can execute (the forge.env lesson, scripts/forge/load-config.sh).
#   - ONE allowlisted key, FEEDBACK_TRANSPORT. An unknown key stops the load.
#   - DESTINATION keys (FEEDBACK_GITHUB_OWNER / FEEDBACK_GITHUB_REPO, the keys an
#     earlier draft accepted) are refused by name with their own message: the
#     destination is the harness's to pin.
#   - BOARD-SHAPED keys and values are refused by name (board.env / forge.env
#     vocabulary, an Azure DevOps organisation or project URL, a GitHub Projects
#     identity). The maintainer's work board must be unreachable from a
#     consuming project; a feedback.env that names it is refused, not ignored.
#   - CREDENTIALS are refused: a credential-named key whatever its value, and a
#     credential-shaped value whatever its key. Authority for a remote transport
#     comes from the reporter's own session at send time, never from this file.
#   - Each refusal is a single-line guard marked `# falsify:<class>`. The value
#     checks run BEFORE the allowlist, so each line is refused AS what it is (a
#     credential is reported as a credential, not as "unknown key"), and the
#     falsification suite deletes exactly one guard and shows that
#     classification disappear (REQ-543).
#
# Resolution: $FEEDBACK_CONFIG (must exist), else feedback.env at the git root
# of the working directory, else ./feedback.env. No file at all is a valid
# state: the port uses the bundle transport and says so.
#
# Library: defines feedback_load_config; sets no shell options of its own.

# shellcheck source=/dev/null
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

FEEDBACK_ALLOWED_KEYS="FEEDBACK_TRANSPORT"

# Keys that would choose a destination. Refused by name: the harness pins it.
FEEDBACK_DESTINATION_KEYS="FEEDBACK_GITHUB_OWNER FEEDBACK_GITHUB_REPO"

# _fb_cfg_reject <file-label> <line> <message...> — one refusal.
_fb_cfg_reject() {
  local label="$1" n="$2"
  shift 2
  echo "ERROR: ${label} line ${n}: $*" >&2
  echo "       feedback.env selects a transport and nothing else (docs/feedback-port.md § feedback.env)." >&2
}

# _fb_destination_key <key> — 0 for a key that would choose where reports go.
_fb_destination_key() {
  case " $FEEDBACK_DESTINATION_KEYS " in
    *" ${1-} "*) return 0 ;;
  esac
  return 1
}

# feedback_resolve_config — print the config path, or nothing when there is
# none. Returns 65 when FEEDBACK_CONFIG names a file that does not exist.
feedback_resolve_config() {
  local root
  if [ -n "${FEEDBACK_CONFIG:-}" ]; then
    if [ ! -f "$FEEDBACK_CONFIG" ]; then
      echo "ERROR: FEEDBACK_CONFIG names a file that does not exist: $(_fb_flatten "$FEEDBACK_CONFIG")" >&2
      return 65
    fi
    printf '%s\n' "$FEEDBACK_CONFIG"
    return 0
  fi
  if root="$(git rev-parse --show-toplevel 2>/dev/null)" && [ -f "${root}/feedback.env" ]; then
    printf '%s\n' "${root}/feedback.env"
  elif [ -f "./feedback.env" ]; then
    printf '%s\n' "./feedback.env"
  fi
  return 0
}

# feedback_parse_config <file> — parse and validate one file. On success sets
# FEEDBACK_TRANSPORT (and ONLY from the file: any value inherited from the
# environment is cleared first, so the file is the single source). Returns 65
# on any refusal, setting nothing useful.
feedback_parse_config() {
  local file="$1" n=0 line key val seen=" " k label
  local key_re='^[A-Za-z_][A-Za-z0-9_]*$'
  for k in $FEEDBACK_ALLOWED_KEYS $FEEDBACK_DESTINATION_KEYS; do unset "$k"; done
  label="$(_fb_flatten "$file")"

  if [ ! -f "$file" ] || [ ! -r "$file" ]; then
    echo "ERROR: feedback configuration not readable: $(_fb_flatten "$file")" >&2
    return 65
  fi

  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    line="${line%$'\r'}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    case "$line" in ''|'#'*) continue ;; esac
    case "$line" in
      'export '*)     line="${line#export }" ;;
      'declare -x '*) line="${line#declare -x }" ;;
    esac

    key="${line%%=*}"
    if [ "$key" = "$line" ] || ! [[ "$key" =~ $key_re ]]; then
      _fb_cfg_reject "$label" "$n" "not a KEY=value assignment: $(_fb_flatten "$line")"
      return 65
    fi
    val="${line#*=}"

    # One layer of matching quotes, else an unquoted trailing comment. The value
    # is taken literally either way — nothing is expanded.
    case "$val" in
      '"'*'"') val="${val#\"}"; val="${val%\"}" ;;
      "'"*"'") val="${val#\'}"; val="${val%\'}" ;;
      *)
        case "$val" in *' #'*) val="${val%% #*}" ;; esac
        val="${val%"${val##*[![:space:]]}"}" ;;
    esac

    if _fb_credential_named_key "$key"; then _fb_cfg_reject "$label" "$n" "assigns '$key', a credential-named key. No credential is ever stored in feedback.env; a remote transport uses the reporter's own session at send time."; return 65; fi  # falsify:credential-key
    if _fb_board_shaped_key "$key"; then _fb_cfg_reject "$label" "$n" "assigns '$key', a board-shaped key (board.env/forge.env vocabulary). The maintainer's board is not reachable from a consuming project; feedback.env must not name it."; return 65; fi  # falsify:board-shape
    if _fb_board_shaped_value "$val"; then _fb_cfg_reject "$label" "$n" "the value of '$key' is board-shaped (a work-board organisation, project or REST coordinate). feedback.env never names a board."; return 65; fi  # falsify:board-shape
    if _fb_credential_shaped_value "$val"; then _fb_cfg_reject "$label" "$n" "the value of '$key' is credential-shaped. No credential is ever stored in feedback.env."; return 65; fi  # falsify:credential-value
    if _fb_destination_key "$key"; then _fb_cfg_reject "$label" "$n" "sets '$key'. Where a report goes is pinned by the harness, not chosen by a project: feedback.env may only set FEEDBACK_TRANSPORT. Remove the line."; return 65; fi  # falsify:destination-key

    case " $FEEDBACK_ALLOWED_KEYS " in
      *" $key "*) ;;
      *) _fb_cfg_reject "$label" "$n" "sets unknown key '$key'. Accepted keys: $FEEDBACK_ALLOWED_KEYS"
         return 65 ;;
    esac
    case "$seen" in
      *" $key "*) _fb_cfg_reject "$label" "$n" "sets '$key' a second time; a declaration that says two things is not a declaration."
                  return 65 ;;
    esac
    seen="${seen}${key} "

    printf -v "$key" '%s' "$val"
  done <"$file"

  if [ -z "${FEEDBACK_TRANSPORT:-}" ]; then
    echo "ERROR: $(_fb_flatten "$file") does not set FEEDBACK_TRANSPORT." >&2
    echo "       Available transports: $(feedback_adapter_names 2>/dev/null | tr '\n' ' ')" >&2
    return 65
  fi
  if ! _fb_transport_known "$FEEDBACK_TRANSPORT"; then
    echo "ERROR: $(_fb_flatten "$file"): no feedback transport named '$(_fb_flatten "$FEEDBACK_TRANSPORT")'." >&2
    echo "       Available transports: $(feedback_adapter_names 2>/dev/null | tr '\n' ' ')" >&2
    return 65
  fi
  return 0
}

# feedback_load_config — resolve and load. Sets FEEDBACK_CONFIG_FILE to the
# file used (empty when there is none, in which case the transport is bundle).
feedback_load_config() {
  local k rc=0
  FEEDBACK_CONFIG_FILE="$(feedback_resolve_config)" || return 65
  if [ -z "$FEEDBACK_CONFIG_FILE" ]; then
    for k in $FEEDBACK_ALLOWED_KEYS $FEEDBACK_DESTINATION_KEYS; do unset "$k"; done
    FEEDBACK_TRANSPORT="bundle"
    return 0
  fi
  feedback_parse_config "$FEEDBACK_CONFIG_FILE" || rc=$?
  return "$rc"
}
