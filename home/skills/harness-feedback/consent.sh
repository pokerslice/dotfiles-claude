#!/usr/bin/env bash
# consent.sh — the show-before-send gate of the /harness-feedback skill.
# DEFERRED: AB#770 — CI's lint-shell.sh does not cover home/skills/**; shellcheck this file by hand until it does.
#
#   bash consent.sh show --class <c> --skill <s> --phase <p> \
#        [--origin none|fingerprint|url] [--transport <local-transport>] <text-file
#   bash consent.sh show --from-bundle <bundle-file> [--transport <local-transport>]
#   bash consent.sh send <preview-id>       # ONLY on the Reporter's approval
#   bash consent.sh decline <preview-id>    # anything that is not an approval
#
# The feedback port (scripts/feedback/port.sh, docs/feedback-port.md) sends only
# the exact bytes, to the exact destination, that a preview's approval token
# names. It cannot know whether a person saw that preview. This script binds the
# skill's send to a preview the Reporter was SHOWN:
#
#   - `show` runs the port's preview with the text on stdin, keeps the payload
#     and the preview's output (which holds the token) in a private pending
#     record, and prints the Reporter view: the destination, the origin choice,
#     the port's notes, and the title and body byte-for-byte as the port renders
#     them. It prints a preview id, never the token.
#   - `send <id>` submits with the token of THAT preview, read from its record;
#     there is no way to pass a token in. A record that does not exist (never
#     shown, declined, already sent) is refused with nothing sent, and a payload
#     changed after it was shown no longer matches its token, so the port
#     refuses it. A record is consumed once the report is filed or bundled: one
#     approval, one send.
#   - `decline <id>` discards the record. The port is never called, so a
#     declined preview makes zero transport calls: no bundle, no issue, no
#     network. It cannot be sent later either.
#   - The origin is opt-in: without --origin, the port gets none and the report
#     carries none.
#
# What this does NOT prove: that the reply the agent acted on came from a
# person. That is the skill's instruction (SKILL.md § 5), stated as such.
#
# Exit codes: 0 done · 1 not delivered for a declared reason (the port's
# DECLINED: preserved as a bundle, or a dry run) · 3 refused or failed, nothing
# sent · 64 usage. Any other code is the port's, passed through.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "consent.sh requires bash (run with bash or from a bash shell)" >&2
  exit 64
fi

set -euo pipefail

# Resolved through the projection symlink (~/.claude/skills/harness-feedback ->
# <harness>/home/skills/harness-feedback), so the port is always the one in the
# same harness checkout as this script, never one the environment points at.
HF_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HF_ROOT="$(cd -P "${HF_DIR}/../../.." && pwd)"
HF_PORT="${HF_ROOT}/scripts/feedback/port.sh"

HF_ID_RE='^[0-9a-f]{16}$'
HF_TOKEN_RE='^[0-9a-f]{64}$'
HF_IDENT_RE='^[a-z0-9][a-z0-9_-]{0,63}$'

_hf_say() { echo "  harness-feedback: $*" >&2; }

# jq never loads a ~/.jq here (the port's own rule, docs/feedback-port.md § jq
# runs only the harness's code).
_hf_jq() { HOME="$HF_DIR" jq "$@"; }

_hf_usage() {
  echo "usage: consent.sh show --class <c> --skill <s> --phase <p> [--origin none|fingerprint|url] [--transport <t>] <text-file" >&2
  echo "       consent.sh show --from-bundle <bundle-file> [--transport <t>]" >&2
  echo "       consent.sh send <preview-id>      (only on the Reporter's approval)" >&2
  echo "       consent.sh decline <preview-id>" >&2
  return 64
}

# _hf_pending — the directory pending previews live in, created private. Refused
# when it is a symlink, not ours, or writable by group or others: someone else
# could then plant or swap a record between show and send.
_hf_pending() {
  local d="${FEEDBACK_STATE_DIR:-${HOME}/.claude/harness-feedback}/pending" loose
  (umask 077 && mkdir -p -- "$d") 2>/dev/null || {
    echo "ERROR: cannot create the pending-preview directory ${d}." >&2; return 3; }
  if [ -L "$d" ] || [ ! -d "$d" ] || [ ! -O "$d" ]; then
    echo "ERROR: refused: ${d} is not a directory you own; nothing was sent." >&2; return 3
  fi
  if ! loose="$(find "$d" -prune \( -perm -020 -o -perm -002 \) -print)" || [ -n "$loose" ]; then
    echo "ERROR: refused: ${d} is writable by group or others (or its permissions cannot be checked); nothing was sent." >&2
    return 3
  fi
  printf '%s' "$d"
}

# _hf_record_ok <record-dir> — the record `show` wrote, and nothing else.
_hf_record_ok() {
  local f
  [ -d "$1" ] && [ ! -L "$1" ] && [ -O "$1" ] || return 1
  for f in preview.json report.json; do
    [ -f "$1/$f" ] && [ ! -L "$1/$f" ] || return 1
  done
}

_hf_valid_id() {
  if ! [[ "${1:-}" =~ $HF_ID_RE ]]; then
    echo "ERROR: a preview id is the 16 hex characters 'show' printed." >&2
    return 64
  fi
}

# _hf_view <id> <record-dir> — the Reporter view, on stdout. Everything in it is
# read from the bytes the port wrote; title and body are printed verbatim.
_hf_view() {
  local id="$1" rec="$2" transport delivery origin explain notes
  transport="$(_hf_jq -r '.transport' "$rec/preview.json")"
  delivery="$(bash "$HF_PORT" transports 2>/dev/null | awk -F '\t' -v t="$transport" '$1 == t { print $2 }')"
  if [ "$delivery" = "remote" ]; then
    explain="sent over the network and filed on the harness's public intake, as your own gh login"
  else
    explain="saved as a file on this machine; nothing is sent over the network"
  fi
  origin="$(_hf_jq -r '
    if .origin == null then "not included"
    elif .origin.mode == "fingerprint" then "included (you opted in): a salted fingerprint of this repo origin, \(.origin.value)"
    else "included (you opted in): the origin itself, \(.origin.value)" end' "$rec/report.json")"
  notes="$(grep -E '^  feedback: (NOTE|WARNING):' "$rec/notes.txt" 2>/dev/null | sed 's/^  feedback: /  /' || true)"

  printf '=== Harness feedback preview %s: NOTHING HAS BEEN SENT ===\n' "$id"
  printf 'Destination: %s\n' "$(_hf_jq -r '.destination' "$rec/preview.json")"
  printf '             (%s)\n' "$explain"
  _hf_jq -r '"Class:       \(.class)",
             "Context:     skill \(.context.skill), phase \(.context.phase)",
             "Harness:     \(.harness.version)"' "$rec/report.json"
  printf 'Origin:      %s\n' "$origin"
  if [ -n "$notes" ]; then
    printf 'Notes:\n%s\n' "$notes"
  fi
  printf -- '--- Title ---\n'
  _hf_jq -r '.title' "$rec/preview.json"
  printf -- '--- Body (exactly what will be sent) ---\n'
  _hf_jq -r '.body' "$rec/preview.json"
  printf '=== End of preview %s ===\n' "$id"
  printf 'Approve to send exactly this, or decline. Any change is a new preview.\n'
}

# -----------------------------------------------------------------------------
# show — preview a report (sends nothing) and print what the Reporter must see.
# -----------------------------------------------------------------------------
hf_show() {
  local class="" skill="" phase="" origin="none" origin_set=0 transport="" from_bundle=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --class|--skill|--phase|--origin|--transport|--from-bundle)
        if [ $# -lt 2 ]; then echo "ERROR: $1 requires a value" >&2; return 64; fi
        case "$1" in
          --class) class="$2" ;;
          --skill) skill="$2" ;;
          --phase) phase="$2" ;;
          --origin) origin="$2"; origin_set=1 ;;
          --transport) transport="$2" ;;
          --from-bundle) from_bundle="$2" ;;
        esac
        shift 2 ;;
      --text|--text-file)
        echo "ERROR: the report text is read from stdin only (an argument is visible to every user in the process list)." >&2
        return 64 ;;
      *) _hf_usage; return 64 ;;
    esac
  done
  if [ -n "$from_bundle" ]; then
    # A kept bundle carries its own class, context, text and origin; the port
    # rebuilds and re-checks all of them, and the Reporter approves afresh.
    if [ -n "${class}${skill}${phase}" ] || [ "$origin_set" -eq 1 ]; then
      echo "ERROR: --from-bundle takes the class, skill, phase, text and origin from the bundle; give none of them." >&2
      return 64
    fi
  else
    if [ -z "$class" ] || [ -z "$skill" ] || [ -z "$phase" ]; then _hf_usage; return 64; fi
    case "$origin" in
      none|fingerprint|url) ;;
      *) echo "ERROR: --origin must be none, fingerprint or url" >&2; return 64 ;;
    esac
    if [ -t 0 ]; then
      echo "ERROR: give the report text on stdin (consent.sh show ... <text-file)." >&2
      return 64
    fi
  fi

  local pend id rec rc=0
  pend="$(_hf_pending)" || return 3
  id="$(od -An -N8 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')" || id=""
  if ! [[ "$id" =~ $HF_ID_RE ]]; then
    echo "ERROR: cannot create a preview id." >&2; return 3
  fi
  rec="${pend}/${id}"
  (umask 077 && mkdir -- "$rec") 2>/dev/null || {
    echo "ERROR: cannot create the pending preview ${rec}." >&2; return 3; }

  local args
  if [ -n "$from_bundle" ]; then
    args=(preview --from-bundle "$from_bundle" --out "${rec}/report.json")
  else
    args=(preview --class "$class" --skill "$skill" --phase "$phase" --text-file - --out "${rec}/report.json")
    # Opt-in only: the port is asked for an origin only when the Reporter chose one.
    [ "$origin" = "none" ] || args+=(--origin "$origin")
  fi
  [ -z "$transport" ] || args+=(--transport "$transport")
  (umask 077 && bash "$HF_PORT" "${args[@]}" >"${rec}/preview.json" 2>"${rec}/notes.txt") || rc=$?
  if [ "$rc" -ne 0 ]; then
    cat -- "${rec}/notes.txt" >&2 2>/dev/null || true
    rm -rf -- "$rec"
    _hf_say "the preview failed (port exit ${rc}); nothing was sent and nothing is pending."
    return "$rc"
  fi
  if ! [[ "$(_hf_jq -r '.approval' "${rec}/preview.json" 2>/dev/null || true)" =~ $HF_TOKEN_RE ]]; then
    rm -rf -- "$rec"
    echo "ERROR: the port's preview carried no approval token; nothing is pending." >&2
    return 3
  fi
  _hf_view "$id" "$rec"
}

# -----------------------------------------------------------------------------
# send — submit a SHOWN preview, with that preview's token. Reporter approval only.
# -----------------------------------------------------------------------------
hf_send() {
  if [ $# -ne 1 ]; then _hf_usage; return 64; fi
  _hf_valid_id "$1" || return 64
  local id="$1" pend rec approval requested out rc=0 outcome
  pend="$(_hf_pending)" || return 3
  rec="${pend}/${id}"
  if ! _hf_record_ok "$rec"; then
    echo "ERROR: refused: there is no shown preview ${id} (declined, already sent, or never shown). Nothing was sent." >&2
    return 3
  fi
  approval="$(_hf_jq -r '.approval' "${rec}/preview.json" 2>/dev/null || true)"
  requested="$(_hf_jq -r '.requested' "${rec}/preview.json" 2>/dev/null || true)"
  if ! [[ "$approval" =~ $HF_TOKEN_RE ]] || ! [[ "$requested" =~ $HF_IDENT_RE ]]; then
    echo "ERROR: refused: the record of preview ${id} is damaged. Nothing was sent; show the report again." >&2
    return 3
  fi
  # The same transport the preview was built for: a token names one destination.
  out="$(bash "$HF_PORT" submit --payload "${rec}/report.json" --approve "$approval" --transport "$requested")" || rc=$?
  [ -z "$out" ] || printf '%s\n' "$out"
  outcome="$(printf '%s\n' "$out" | _hf_jq -r 'objects | .outcome // empty' 2>/dev/null || true)"
  case "$outcome" in
    filed|bundled)
      # Consumed: the report is filed, or complete in its bundle.
      rm -rf -- "$rec" ;;
    *)
      _hf_say "preview ${id} was not delivered (port exit ${rc}); the approved report is kept at ${rec}/report.json." ;;
  esac
  return "$rc"
}

# -----------------------------------------------------------------------------
# decline — the Reporter did not approve. Discard the preview; call nothing.
# -----------------------------------------------------------------------------
hf_decline() {
  if [ $# -ne 1 ]; then _hf_usage; return 64; fi
  _hf_valid_id "$1" || return 64
  local id="$1" pend rec
  pend="$(_hf_pending)" || return 3
  rec="${pend}/${id}"
  if [ -e "$rec" ] || [ -L "$rec" ]; then
    rm -rf -- "$rec"  # falsify:decline-discards
    _hf_say "declined: preview ${id} is discarded. Nothing was sent and nothing was saved."
  else
    _hf_say "declined: there is no pending preview ${id}. Nothing was sent."
  fi
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  case "${1:-}" in
    show|send|decline)
      _hf_cmd="$1"; shift
      "hf_${_hf_cmd}" "$@" ;;
    *) _hf_usage || exit $? ;;
  esac
fi
