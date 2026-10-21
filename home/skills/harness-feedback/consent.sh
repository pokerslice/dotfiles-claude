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
# skill's send to a `show` record of that exact payload:
#
#   - `show` runs the port's preview with the text on stdin, keeps the payload
#     and the preview's output (which holds the token) in a private pending
#     record, and prints the Reporter view: the destination, the origin, the
#     port's notes, the size of the title and body, and the title and body
#     byte-for-byte as the port renders them, between a start line and an end
#     line that carry the preview id. Report text containing such a line is
#     refused, so the text cannot fake the end of the view. It prints a preview
#     id, never the token.
#   - `send <id>` submits with the token of THAT record; there is no way to pass
#     a token in. It first claims the record by renaming it, so of two sends of
#     one id at most one reaches the port. A record that does not exist (never
#     shown, declined, already sent) or is older than FEEDBACK_PREVIEW_TTL
#     seconds (default 3600) is refused with nothing sent, and a payload changed
#     after it was shown no longer matches its token, so the port refuses it.
#   - `decline <id>` discards the record. The port is never called, so a
#     declined preview makes zero transport calls: no bundle, no issue, no
#     network. It cannot be sent later either.
#   - The origin is opt-in: without --origin, the port gets none and the report
#     carries none.
#
# What this does NOT enforce: that a PERSON saw the view and approved it. `send`
# requires a `show` record for the exact payload, and nothing more: an agent can
# run `show` then `send` back to back. That a person saw and approved the view
# is the skill's instruction (SKILL.md § 5), stated as such; so is never calling
# the port's `submit` directly.
# Follow-up (to be filed): settings `ask` permission rules for `consent.sh send`
# and `port.sh submit`, so Claude Code itself asks the person before each send
# instead of the agent relaying the question.
#
# Exit codes: 0 done · 1 not delivered for a declared reason (the port's
# DECLINED: preserved as a bundle, or a dry run) · 3 refused or failed, nothing
# sent · 4 UNCERTAIN: the transport may have filed the report; never send it
# again before checking the intake · 64 usage. Any other code is the port's,
# passed through.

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
HF_EPOCH_RE='^[0-9]{1,12}$'
HF_TTL_RE='^[1-9][0-9]{0,8}$'
HF_TTL_DEFAULT=3600

# The adapter's own words when its transport acted but returned no location
# (scripts/feedback/github-issues.sh). The port has no machine-readable signal
# for this yet, so this text is pinned by a test against the real adapter.
HF_UNCERTAIN_TEXT='may or may not have been filed'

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

# _hf_ttl — how long, in seconds, a shown preview may wait for its approval.
_hf_ttl() {
  local t="${FEEDBACK_PREVIEW_TTL:-$HF_TTL_DEFAULT}"
  if ! [[ "$t" =~ $HF_TTL_RE ]]; then
    echo "ERROR: FEEDBACK_PREVIEW_TTL must be a whole number of seconds, at least 1." >&2
    return 64
  fi
  printf '%s' "$t"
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
  for f in preview.json report.json created; do
    [ -f "$1/$f" ] && [ ! -L "$1/$f" ] || return 1
  done
}

# _hf_age <record-dir> — seconds since `show` wrote the record; 1 when its
# timestamp is unreadable or in the future.
_hf_age() {
  local created now
  created="$(cat -- "$1/created" 2>/dev/null)" || return 1
  [[ "$created" =~ $HF_EPOCH_RE ]] || return 1
  now="$(date +%s)"
  [ "$now" -ge "$created" ] || return 1
  printf '%s' "$((now - created))"
}

# _hf_fresh <id> <record-dir> <ttl> — 0 while the record is no older than the
# TTL. An expired record is discarded: it can no longer be approved.
_hf_fresh() {
  local age
  if age="$(_hf_age "$2")" && [ "$age" -le "$3" ]; then return 0; fi
  rm -rf -- "$2"
  echo "ERROR: refused: preview $1 expired (a preview waits at most $3 seconds for an approval; FEEDBACK_PREVIEW_TTL). It was discarded and nothing was sent; show the report again." >&2
  return 1
}

# _hf_claim <pending-dir> <id> — take the record with one rename(2), which only
# one of two concurrent sends can win. Prints the claimed path, a name `send`
# never accepts as an id.
_hf_claim() {
  local to
  to="${1}/.sending-${2}-$$-${RANDOM}${RANDOM}"
  [ ! -e "$to" ] && [ ! -L "$to" ] || return 1
  mv -- "${1}/${2}" "$to" 2>/dev/null || return 1
  printf '%s' "$to"
}

# _hf_unclaim <claimed> <record> — put a record that was not delivered back
# where `send` finds it.
_hf_unclaim() {
  [ "$1" = "$2" ] || [ -e "$2" ] || mv -- "$1" "$2" 2>/dev/null || true
}

_hf_valid_id() {
  if ! [[ "${1:-}" =~ $HF_ID_RE ]]; then
    echo "ERROR: a preview id is the 16 hex characters 'show' printed." >&2
    return 64
  fi
}

# _hf_explain <transport> <delivery> — what happens to a report on this
# transport, in words: only what the port declared, never reassuring by default.
_hf_explain() {
  case "$2" in
    local) printf 'saved as a file on this machine; nothing is sent over the network' ;;
    remote)
      if [ "$1" = "github-issues" ]; then
        printf "sent over the network and filed on the harness's public intake, as your own gh login"
      else
        printf 'sent over the network to the destination above'
      fi ;;
    *) printf "delivery path unknown: the port did not say how '%s' delivers, so assume it may be sent over the network" "$1" ;;
  esac
}

# _hf_no_markers <record-dir> — refuse report text that carries a line of the
# view's own frame: it could fake the end of the preview and put words after it
# that read as the skill's. Decision: ANY id, case-insensitively, not only this
# preview's. The id is random and unknown until show runs, so a check for this
# id alone would match nothing a sender could prepare, and a way to choose the
# id would be the attack itself. A report has no need to quote the frame.
_hf_no_markers() {
  if _hf_jq -e '[.title, .body] | any(test("={3}\\s*(harness feedback preview|end of preview)"; "i"))' \
       "$1/preview.json" >/dev/null 2>&1; then
    rm -rf -- "$1"
    echo "ERROR: refused: the report text contains a line like the preview's own '=== Harness feedback preview' or '=== End of preview' line, which could fake the end of what the Reporter is shown. Reword it; nothing was sent and nothing is pending." >&2
    return 1
  fi
}

# _hf_view <id> <record-dir> [bundle] — the Reporter view, on stdout. Everything
# in it is read from the bytes the port wrote; title and body are printed
# verbatim. The third argument is `bundle` for a report rebuilt from a bundle.
_hf_view() {
  local id="$1" rec="$2" source="${3:-}" transport delivery origin explain notes
  transport="$(_hf_jq -r '.transport' "$rec/preview.json")"
  delivery="$(bash "$HF_PORT" transports 2>/dev/null | awk -F '\t' -v t="$transport" '$1 == t { print $2 }' || true)"
  explain="$(_hf_explain "$transport" "$delivery")"
  # States where an origin came from; it cannot know who chose the flag.
  # shellcheck disable=SC2016  # $why and $src are jq variables, not shell ones
  origin="$(_hf_jq -r --arg src "$source" '
    (if $src == "bundle" then "included, carried by the bundle (not chosen in this session)"
     else "included, because --origin \(.origin.mode // "") was given" end) as $why
    | if .origin == null then "not included"
      elif .origin.mode == "fingerprint" then "\($why): a salted fingerprint of the repo origin, \(.origin.value)"
      else "\($why): the origin itself, \(.origin.value)" end' "$rec/report.json")"
  notes="$(grep -E '^  feedback: (NOTE|WARNING):' "$rec/notes.txt" 2>/dev/null | sed 's/^  feedback: /  /' || true)"

  printf '=== Harness feedback preview %s: NOTHING HAS BEEN SENT ===\n' "$id"
  printf 'Destination: %s\n' "$(_hf_jq -r '.destination' "$rec/preview.json")"
  printf '             (%s)\n' "$explain"
  _hf_jq -r '"Class:       \(.class)",
             "Context:     skill \(.context.skill), phase \(.context.phase)",
             "Harness:     \(.harness.version)"' "$rec/report.json"
  printf 'Origin:      %s\n' "$origin"
  _hf_jq -r '"Size:        title \(.title | length) characters; body \(.body | split("\n") | length) lines, \(.body | length) characters"' \
    "$rec/preview.json"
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

# _hf_sweep <pending-dir> <ttl> — discard shown previews older than the TTL.
_hf_sweep() {
  local r age
  for r in "$1"/*; do
    [[ "${r##*/}" =~ $HF_ID_RE ]] || continue
    _hf_record_ok "$r" || continue
    if age="$(_hf_age "$r")" && [ "$age" -gt "$2" ]; then rm -rf -- "$r"; fi
  done
}

# _hf_relay <stderr-file> <bundle-path> — the port's messages, with its refile
# commands (`port.sh preview --from-bundle`, then `port.sh submit`) replaced by
# the one route back through this gate: `consent.sh show --from-bundle`.
_hf_relay() {
  local refile=""
  [ -z "$2" ] || refile="  feedback:   bash $(printf '%q' "${HF_DIR}/consent.sh") show --from-bundle $(printf '%q' "$2")"
  HF_REFILE="$refile" awk '
    /^  feedback:   bash .* preview --from-bundle / { if (ENVIRON["HF_REFILE"] != "") print ENVIRON["HF_REFILE"]; next }  # falsify:refile-rewrite
    /^  feedback:   bash .* submit --payload / { next }
    { print }' "$1" >&2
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

  local pend id rec ttl rc=0
  ttl="$(_hf_ttl)" || return 64
  pend="$(_hf_pending)" || return 3
  _hf_sweep "$pend" "$ttl"
  id="$(od -An -N8 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')" || id=""
  if ! [[ "$id" =~ $HF_ID_RE ]]; then
    echo "ERROR: cannot create a preview id." >&2; return 3
  fi
  rec="${pend}/${id}"
  (umask 077 && mkdir -- "$rec" && date +%s >"${rec}/created") 2>/dev/null || {
    rm -rf -- "$rec"; echo "ERROR: cannot create the pending preview ${rec}." >&2; return 3; }

  local args
  if [ -n "$from_bundle" ]; then
    args=(preview --from-bundle "$from_bundle" --out "${rec}/report.json")
  else
    args=(preview --class "$class" --skill "$skill" --phase "$phase" --text-file - --out "${rec}/report.json")
    # Opt-in only: the port is asked for an origin only when --origin was given.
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
  _hf_no_markers "$rec" || return 3  # falsify:marker-refusal
  _hf_view "$id" "$rec" "${from_bundle:+bundle}"
}

# -----------------------------------------------------------------------------
# send — submit a SHOWN preview, with that preview's token. Reporter approval only.
# -----------------------------------------------------------------------------
hf_send() {
  if [ $# -ne 1 ]; then _hf_usage; return 64; fi
  _hf_valid_id "$1" || return 64
  local id="$1" pend rec work ttl approval requested out rc=0 outcome location bundle="" uncertain=0
  ttl="$(_hf_ttl)" || return 64
  pend="$(_hf_pending)" || return 3
  rec="${pend}/${id}"
  if ! _hf_record_ok "$rec"; then
    echo "ERROR: refused: there is no shown preview ${id} (declined, already sent, or never shown). Nothing was sent." >&2
    return 3
  fi
  # One record, one send: from here on only the call whose rename won works on
  # the record.
  work="$rec"
  work="$(_hf_claim "$pend" "$id")" || { echo "ERROR: refused: preview ${id} is already being sent, or is gone. Nothing was sent by this call." >&2; return 3; }  # falsify:claim
  if ! _hf_record_ok "$work"; then
    _hf_unclaim "$work" "$rec"
    echo "ERROR: refused: there is no shown preview ${id} (declined, already sent, or never shown). Nothing was sent." >&2
    return 3
  fi
  _hf_fresh "$id" "$work" "$ttl" || return 3  # falsify:ttl
  approval="$(_hf_jq -r '.approval' "${work}/preview.json" 2>/dev/null || true)"
  requested="$(_hf_jq -r '.requested' "${work}/preview.json" 2>/dev/null || true)"
  if ! [[ "$approval" =~ $HF_TOKEN_RE ]] || ! [[ "$requested" =~ $HF_IDENT_RE ]]; then
    _hf_unclaim "$work" "$rec"
    echo "ERROR: refused: the record of preview ${id} is damaged. Nothing was sent; show the report again." >&2
    return 3
  fi
  # The same transport the preview was built for: a token names one destination.
  out="$(bash "$HF_PORT" submit --payload "${work}/report.json" --approve "$approval" --transport "$requested" 2>"${work}/send.err")" || rc=$?
  outcome="$(printf '%s\n' "$out" | _hf_jq -r 'objects | .outcome // empty' 2>/dev/null || true)"
  location="$(printf '%s\n' "$out" | _hf_jq -r 'objects | .location // empty' 2>/dev/null || true)"
  [ "$outcome" != "bundled" ] || bundle="$location"
  if grep -qF -- "$HF_UNCERTAIN_TEXT" "${work}/send.err" 2>/dev/null; then uncertain=1; fi  # falsify:uncertain
  _hf_relay "${work}/send.err" "$bundle"
  [ -z "$out" ] || printf '%s\n' "$out"
  if [ "$uncertain" -eq 1 ]; then
    # Never pending again: a second send could file the report twice.
    if [ "$outcome" = "filed" ] || [ "$outcome" = "bundled" ]; then
      rm -rf -- "$work"
    else
      _hf_say "the approved report is kept at ${work}/report.json; it cannot be sent again as preview ${id}."
    fi
    _hf_say "UNCERTAIN: the transport reported success but gave no location, so preview ${id} MAY HAVE BEEN FILED. Do not send it again. Check the intake first, and file the kept copy only if the report is not there."
    return 4
  fi
  case "$outcome" in
    filed|bundled)
      # Consumed: the report is filed, or complete in its bundle.
      rm -rf -- "$work" ;;
    *)
      _hf_unclaim "$work" "$rec"
      _hf_say "preview ${id} was not delivered (port exit ${rc}); it is still pending, and the approved report is kept at ${rec}/report.json." ;;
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
