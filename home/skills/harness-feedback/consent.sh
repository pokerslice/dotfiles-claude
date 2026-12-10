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
#   - `show` runs the port's preview with the text on stdin into a staging
#     record, `.showing-<id>`, a name `send` never accepts. Only once the
#     preview's token and its text have been checked there is it renamed to the
#     pending record `<id>`, and the Reporter view printed: the destination, the
#     origin, the port's notes, the size of the title and body, and the title
#     and body byte-for-byte as the port renders them, between a start line and
#     an end line that carry the preview id, then an approval line that carries
#     it too. It prints a preview id, never the token.
#   - The id is the real binding: it is random and unknown until `show` runs, so
#     report text cannot carry the real frame, nor the approval line, which
#     carries the id too. Refusing report text with a frame-like line (one that
#     starts with a common spelling of "end of preview" or "harness feedback
#     preview", or opens with a run of frame symbols and mentions a preview) is
#     best effort on top of that, and fails closed: text that cannot be checked
#     is refused. Lookalike letters from other scripts are not folded: a line
#     spelled with them is not caught, and the id is what tells it apart.
#   - `send <id>` submits with the token of THAT record; there is no way to pass
#     a token in. It first claims the record by renaming it, so of two sends of
#     one id at most one reaches the port, and a claimed record that has been
#     declined is discarded unsent. A record that does not exist (never shown,
#     declined, already sent) or is older than FEEDBACK_PREVIEW_TTL seconds
#     (default 3600) is refused with nothing sent, and a payload changed after
#     it was shown no longer matches its token, so the port refuses it.
#     FEEDBACK_PREVIEW_TTL is read at send time, so whoever runs `send` can
#     raise it: the TTL is instructed, not enforced.
#   - `decline <id>` discards the record and leaves a `.declined-<id>` marker,
#     so a send of it already in flight that does not deliver discards its
#     record instead of putting it back. A preview declined before any send of
#     it makes zero transport calls: no bundle, no issue, no network, and it
#     cannot be sent later. A send in flight, or one already made, cannot be
#     recalled: decline then says so, and exits 4. A send that filed or bundled
#     the report leaves a `.sent-<id>` note of the time, outcome and location
#     for HF_KEPT_DAYS days, which is how decline knows.
#   - A send that may have filed the report (UNCERTAIN: no location, or the
#     transport was attempted and failed, whether or not a bundle was saved
#     after) is never pending again, and is offered no route to file it. Its
#     approved copy, unless a bundle holds it, is kept as `.sending-<id>-*` for
#     HF_KEPT_DAYS days; `show` then discards it and says so.
#   - The origin is opt-in: without --origin, the port gets none and the report
#     carries none.
#
# What this does NOT enforce: that a PERSON saw the view and approved it. `send`
# requires a `show` record for the exact payload, and nothing more: an agent can
# run `show` then `send` back to back. That a person saw and approved the view
# is the skill's instruction (SKILL.md § 5), stated as such; so is never calling
# the port's `submit` directly.
# Follow-up AB#775: settings `ask` permission rules for `consent.sh send` and
# `port.sh submit`, so Claude Code itself asks the person before each send
# instead of the agent relaying the question.
#
# Exit codes: 0 done · 1 not delivered for a declared reason (the port's
# DECLINED: preserved as a bundle, or a dry run) · 3 refused or failed, nothing
# sent · 4 UNCERTAIN: the transport may have filed the report (from `send`; or
# from a `decline` that came too late: a send of it is in flight, was already
# made, or ended uncertain); never send it again · 64 usage. Any other code is
# the port's, passed through.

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
# Every jq here runs without the user's ~/.jq (AB#1054), _hf_jq's included.
# shellcheck source=/dev/null
[ ! -f "${HF_ROOT}/home/hooks/jq-neutral.sh" ] \
  || . "${HF_ROOT}/home/hooks/jq-neutral.sh"
HF_PORT="${HF_ROOT}/scripts/feedback/port.sh"

HF_ID_RE='^[0-9a-f]{16}$'
HF_TOKEN_RE='^[0-9a-f]{64}$'
HF_IDENT_RE='^[a-z0-9][a-z0-9_-]{0,63}$'
HF_EPOCH_RE='^[0-9]{1,12}$'
HF_TTL_RE='^[1-9][0-9]{0,8}$'
HF_TTL_DEFAULT=3600
# How long the approved copy of a send that may have filed the report is kept.
HF_KEPT_DAYS=30
HF_KEPT_SECS=$((HF_KEPT_DAYS * 86400))

# The adapter's own line when its transport acted but returned no location
# (scripts/feedback/github-issues.sh), and the port's own line when an adapter's
# send was attempted and failed (scripts/feedback/port.sh). Both are anchored at
# the start of a line, which no report text can occupy in the port's stderr.
# The port has no machine-readable signal for either yet (AB#763), so both are
# pinned by tests against the real port and adapter.
HF_UNCERTAIN_RE='^ERROR: gh reported success but returned no issue URL; the report may or may not have been filed\.'
HF_ATTEMPTED_RE="^  feedback: '[a-z0-9_-]+' could not send \\(the send failed"

_hf_say() { echo "  harness-feedback: $*" >&2; }

# jq never loads a ~/.jq here (the port's own rule, docs/feedback-port.md § jq
# runs only the harness's code): the jq is the neutral function sourced above,
# which sets jq's HOME to /dev/null itself. No HOME prefix here: under bash's
# POSIX mode a prefix assignment on a FUNCTION call persists in the caller, and
# it would no longer be jq's HOME anyway (AB#1054).
_hf_jq() { jq "$@"; }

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

# _hf_age_since <epoch> — seconds since that time; 1 when it is not a time, or
# in the future.
_hf_age_since() {
  local now
  [[ "$1" =~ $HF_EPOCH_RE ]] || return 1
  now="$(date +%s)"
  [ "$now" -ge "$1" ] || return 1
  printf '%s' "$((now - $1))"
}

# _hf_age_of <stamp-file> — seconds since the epoch time the file holds; 1 when
# it is unreadable or in the future.
_hf_age_of() {
  local stamp
  stamp="$(cat -- "$1" 2>/dev/null)" || return 1
  _hf_age_since "$stamp"
}

# _hf_age <record-dir> — seconds since `show` wrote the record.
_hf_age() { _hf_age_of "$1/created"; }

# _hf_stamp <file> — write the time now into a file of ours, never through a
# link someone left at that name.
_hf_stamp() {
  (umask 077 && rm -f -- "$1" && set -C && date +%s >"$1") 2>/dev/null
}

# _hf_fresh <id> <record-dir> <ttl> — 0 while the record is no older than the
# TTL. An expired record, or one whose age cannot be told, is discarded: it can
# no longer be approved.
_hf_fresh() {
  local age
  if age="$(_hf_age "$2")"; then
    [ "$age" -gt "$3" ] || return 0
    rm -rf -- "$2"
    echo "ERROR: refused: preview $1 expired (a preview waits at most $3 seconds for an approval; FEEDBACK_PREVIEW_TTL). It was discarded and nothing was sent; show the report again." >&2
    return 1
  fi
  rm -rf -- "$2"
  echo "ERROR: refused: preview $1 has an unreadable or future timestamp, so its age cannot be told. It was discarded and nothing was sent; show the report again." >&2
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

# _hf_declined <pending-dir> <id> — 0 when that preview has a decline marker.
_hf_declined() {
  [ -e "$1/.declined-$2" ] || [ -L "$1/.declined-$2" ]
}

# _hf_unclaim <claimed> <record> — put a record that was not delivered back
# where `send` finds it, unless it was declined meanwhile: then discard it and
# return 1. The marker sits beside the record: <pending>/.declined-<id>. It is
# checked again after the rename: a decline that landed between the first check
# and the rename found neither the record nor, once renamed, the claim.
_hf_unclaim() {
  local pend="${2%/*}" id="${2##*/}"
  if _hf_declined "$pend" "$id"; then rm -rf -- "$1"; return 1; fi  # falsify:declined-wins
  [ "$1" = "$2" ] || [ -e "$2" ] || mv -- "$1" "$2" 2>/dev/null || true
  if _hf_declined "$pend" "$id"; then rm -rf -- "$1" "$2"; return 1; fi  # falsify:declined-after-putback
}

# _hf_sent <pending-dir> <id> <outcome> <location> — a send consumed the record
# (filed, or bundled, or UNCERTAIN with a bundle): leave a note of the time,
# the outcome and the location, so a later `decline` says it was sent instead
# of that nothing was. Written before the record goes, so that at every moment
# after the claim one of the two is there. Swept after HF_KEPT_DAYS days.
_hf_sent() {
  local t="$1/.sent-$2" loc
  loc="$(printf '%s' "$4" | tr -d '[:cntrl:]')"
  (umask 077 && rm -f -- "$t" && set -C && printf '%s\n%s\n%s\n' "$(date +%s)" "$3" "$loc" >"$t") 2>/dev/null || _hf_say "WARNING: cannot record that preview $2 was sent; a later decline of it will not know."  # falsify:sent-tombstone
}

# _hf_keep <claimed> — a send that may have filed the report: the claimed copy
# stays where `send` never looks again, stamped so `show` ages it out.
_hf_keep() {
  _hf_stamp "$1/kept" || true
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
      # DEFERRED: AB#877 (edit-history wording overstates permanence)
      if [ "$1" = "github-issues" ]; then
        printf "PUBLISHED as a public GitHub issue that anyone can read, under your own gh login; you can close or edit it but not delete it, and its edit history stays public"
      else
        printf 'sent over the network to the destination above'
      fi ;;
    *) printf "delivery path unknown: the port did not say how '%s' delivers, so assume it may be sent over the network" "$1" ;;
  esac
}

# _hf_no_markers <record-dir> — refuse report text with a line that reads like
# the view's own frame: it could fake the end of the preview and put words
# after it that read as the skill's. Best effort, behind the id (the header).
# Checked on every line of the report text, and on the title, which the port
# cuts from it; never on the rest of the rendered body, whose class, context
# and version lines are the port's, not the Reporter's. A line is also checked
# piece by piece where a CR, VT, FF, NEL or a Unicode line or paragraph
# separator breaks it, since a display may break it there too. A line (or
# piece) is refused when
#   - lowercased with everything but a-z deleted, it STARTS with "endofpreview"
#     or "harnessfeedbackpreview": the common spellings, with any spacing,
#     punctuation, case, accent or digit between the letters. Only at the
#     start: "the weekend of previews" is ordinary text, and so is any line that
#     only mentions the frame in a sentence;
#   - or it mentions "preview" (spelled as above) and, with combining marks and
#     invisible format and control characters deleted, opens with a run of
#     three or more of one frame symbol (= - _ * # ~ + and their dash,
#     box-drawing and fullwidth lookalikes, spaces allowed between them), or
#     with a run of two or more that a run of two or more also closes, each set
#     off by a space ("~~ Final preview ~~"). Ordinary markdown is not a frame:
#     a heading (# to ######, then a space), bold or italic markers glued to a
#     word (**Preview**, ***Preview***), a list item, a quote, a comment.
# Lookalike letters from other scripts are not folded (common spellings only):
# the random id on the frame and approval lines is what binds the view. Any id
# is refused, not only this preview's: the id is unknown until show runs. jq 1.6
# compatible. Fails CLOSED: jq exit 1 is the one pass; 0 names the frame-like
# line, anything else is a check that did not run.
_hf_no_markers() {
  local rc=0 where
  # shellcheck disable=SC2016  # $p, $r, $l and $i are jq variables, not shell ones
  where="$(_hf_jq -r -e -n '
    def letters: ascii_downcase | explode | map(select(. >= 97 and . <= 122)) | implode;
    def visible: [scan("[^\\p{M}\\p{Cf}\\p{Cc}]")] | join("");
    def fc: "[=\\-_*#~+\u2010-\u2015\u2212\u2261\u2500-\u259f\u2e3a\u2e3b\u3013\ufe66\uff03\uff0a\uff0b\uff0d\uff1d\uff3f\uff5e]";
    def spelled: letters | test("^(endofpreview|harnessfeedbackpreview)");
    def opening_run:
      test("^\\s*(" + fc + ")(?:\\s*\\1){2,}")
      and (test("^\\s*#{1,6}\\s") | not)
      and (test("^\\s*([*_])\\1{0,2}[^\\s*_]") | not);
    def closed_run: test("^\\s*(" + fc + ")\\1+\\s.*\\s(" + fc + ")\\2+\\s*$");
    def drawn: (letters | contains("preview")) and (visible | opening_run or closed_run);
    def framed: . as $l | [$l] + ($l | split("[\r\u000b\u000c\u0085\u2028\u2029]"; null)) | any(spelled or drawn);
    input as $p | input as $r
    | if [$p.title, $p.body, $r.text] | all(type == "string")
      then ([ ($r.text | split("\n") | range(0; length) as $i | select(.[$i] | framed) | "line \($i + 1) of the report text"),
              ($p.title | select(framed) | "the title") ] | .[0]) // false
      else error("the preview carries no title, body or text") end' \
    "$1/preview.json" "$1/report.json" 2>/dev/null)" || rc=$?
  case "$rc" in
    1) return 0 ;;
    0)
      rm -rf -- "$1"
      echo "ERROR: refused: ${where} reads like the preview's own '=== Harness feedback preview' or '=== End of preview' line (in a common spelling, or drawn with frame symbols), which could fake the end of what the Reporter is shown. Reword that line; nothing was sent and nothing is pending." >&2
      return 1 ;;
    *)
      rm -rf -- "$1"
      echo "ERROR: refused: the report text cannot be checked for a line that fakes the preview's frame (jq exit ${rc}). Nothing was sent and nothing is pending." >&2
      return 1 ;;
  esac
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
  # The id here too: report text cannot carry it, so this line cannot be faked.
  printf 'Approve to send exactly this (preview %s), or decline. Any change is a new preview.\n' "$id"
}

# _hf_in_use <pending-dir> <id> — 0 while that preview's record, or a claimed
# copy of it (a send in flight, or a kept copy), is still there.
_hf_in_use() {
  local s
  if [ -e "$1/$2" ] || [ -L "$1/$2" ]; then return 0; fi
  for s in "$1/.sending-$2-"*; do
    if [ -e "$s" ] || [ -L "$s" ]; then return 0; fi
  done
  return 1
}

# _hf_sweep <pending-dir> <ttl> — discard what can no longer be used: shown
# previews older than the TTL; staged shows that crashed (older than the TTL, or
# with no readable timestamp); decline markers older than the TTL once neither
# the record they guard nor a claimed copy of it is left (a send can outlast
# the TTL, and its record must not come back undeclined); notes of sends made,
# after HF_KEPT_DAYS days; and, with a notice, kept copies of sends that may
# have filed the report, after HF_KEPT_DAYS days. A claimed record with no
# `kept` stamp is a send in flight, or one that died: it goes only once its
# preview is HF_KEPT_DAYS days past the TTL, which no send in flight can be
# (send refuses a record past the TTL).
_hf_sweep() {
  local r name age kid
  for r in "$1"/* "$1"/.showing-* "$1"/.declined-* "$1"/.sent-* "$1"/.sending-*; do
    [ -e "$r" ] || [ -L "$r" ] || continue
    name="${r##*/}"
    case "$name" in
      .showing-*)
        if ! age="$(_hf_age "$r")" || [ "$age" -gt "$2" ]; then rm -rf -- "$r"; fi ;;
      .declined-*)
        kid="${name#.declined-}"
        if [[ "$kid" =~ $HF_ID_RE ]] && _hf_in_use "$1" "$kid"; then continue; fi  # falsify:marker-kept
        if ! age="$(_hf_age_of "$r")" || [ "$age" -gt "$2" ]; then rm -rf -- "$r"; fi ;;
      .sent-*)
        if ! age="$(_hf_age_since "$(sed -n 1p <"$r" 2>/dev/null)")" || [ "$age" -gt "$HF_KEPT_SECS" ]; then rm -rf -- "$r"; fi ;;
      .sending-*)
        kid="${name#.sending-}"
        kid="${kid%%-*}"
        if age="$(_hf_age_of "$r/kept")"; then
          [ "$age" -gt "$HF_KEPT_SECS" ] || continue
        elif age="$(_hf_age "$r")"; then
          [ "$age" -gt "$(($2 + HF_KEPT_SECS))" ] || continue
        fi
        rm -rf -- "$r"  # falsify:kept-ages-out
        _hf_say "NOTE: discarded the kept copy of preview ${kid}, a send that may have filed the report, after ${HF_KEPT_DAYS} days." ;;
      *)
        [[ "$name" =~ $HF_ID_RE ]] || continue
        _hf_record_ok "$r" || continue
        if age="$(_hf_age "$r")" && [ "$age" -gt "$2" ]; then rm -rf -- "$r"; fi ;;
    esac
  done
}

# _hf_relay <bundle-path> <uncertain> [<claimed> <record>|<claimed> ""] — the
# port's messages (stdin), with its refile commands (`port.sh preview
# --from-bundle`, then `port.sh submit`) replaced by the one route back through
# this gate, `consent.sh show --from-bundle`; under <uncertain>=1 no refile
# route at all, as a refile could file the report twice, and none of the
# port's bundle lines that say the report was not sent or can be filed later.
# With <claimed>, the claimed path the port named is rewritten to <record>,
# where the record now is, or the line naming it is dropped when <record> is ""
# (discarded).
_hf_relay() {
  local refile=""
  [ -z "$1" ] || [ "$2" -eq 1 ] || refile="  feedback:   bash $(printf '%q' "${HF_DIR}/consent.sh") show --from-bundle $(printf '%q' "$1")"
  HF_REFILE="$refile" HF_UNCERTAIN="$2" HF_FROM="${3:-}" HF_TO="${4:-}" awk '
    BEGIN { from = ENVIRON["HF_FROM"]; to = ENVIRON["HF_TO"] }
    /^  feedback:   bash .* preview --from-bundle / { if (ENVIRON["HF_REFILE"] != "") print ENVIRON["HF_REFILE"]; next }  # falsify:refile-rewrite
    /^  feedback:   bash .* submit --payload / { next }
    ENVIRON["HF_UNCERTAIN"] == "1" && /^  feedback: (Once a channel exists|When the intake is reachable), file it by previewing it again/ { next }
    ENVIRON["HF_UNCERTAIN"] == "1" && /^  feedback: The report was NOT sent\. It is saved, complete, at:$/ { print "  feedback: The report MAY HAVE BEEN FILED. A copy is saved, complete, at:"; next }
    ENVIRON["HF_UNCERTAIN"] == "1" && /^  feedback: (It can be filed on the harness.s public intake |There is no public intake channel )/ { next }
    ENVIRON["HF_UNCERTAIN"] == "1" && /^       Check the issues of / { next }
    from != "" && index($0, from) > 0 {
      if (to == "") next
      out = ""; s = $0
      while ((i = index(s, from)) > 0) { out = out substr(s, 1, i - 1) to; s = substr(s, i + length(from)) }
      print out s; next
    }
    { print }' >&2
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
  # Staged under a name `send` never accepts: the record gets its sendable name
  # only after the token and the text are checked, just before the view prints.
  local stage="${pend}/.showing-${id}"
  rec="${pend}/${id}"
  (umask 077 && mkdir -- "$stage" && date +%s >"${stage}/created") 2>/dev/null || {
    rm -rf -- "$stage"; echo "ERROR: cannot create the pending preview ${stage}." >&2; return 3; }

  local args
  if [ -n "$from_bundle" ]; then
    args=(preview --from-bundle "$from_bundle" --out "${stage}/report.json")
  else
    args=(preview --class "$class" --skill "$skill" --phase "$phase" --text-file - --out "${stage}/report.json")
    # Opt-in only: the port is asked for an origin only when --origin was given.
    [ "$origin" = "none" ] || args+=(--origin "$origin")
  fi
  [ -z "$transport" ] || args+=(--transport "$transport")
  (umask 077 && bash "$HF_PORT" "${args[@]}" >"${stage}/preview.json" 2>"${stage}/notes.txt") || rc=$?
  if [ "$rc" -ne 0 ]; then
    cat -- "${stage}/notes.txt" >&2 2>/dev/null || true
    rm -rf -- "$stage"
    _hf_say "the preview failed (port exit ${rc}); nothing was sent and nothing is pending."
    return "$rc"
  fi
  if ! [[ "$(_hf_jq -r '.approval' "${stage}/preview.json" 2>/dev/null || true)" =~ $HF_TOKEN_RE ]]; then
    rm -rf -- "$stage"
    echo "ERROR: the port's preview carried no approval token; nothing is pending." >&2
    return 3
  fi
  _hf_no_markers "$stage" || return 3  # falsify:marker-refusal
  if [ -e "$rec" ] || [ -L "$rec" ] || ! mv -- "$stage" "$rec" 2>/dev/null; then
    rm -rf -- "$stage"
    echo "ERROR: cannot make the preview ${id} pending; nothing was sent and nothing is pending." >&2
    return 3
  fi
  # A directory (or a link to one) that appeared at the record's name between
  # the check and the rename took the staging record inside it: what sits at
  # the record's name is then not the one checked. Discard both.
  if [ -e "${rec}/.showing-${id}" ] || [ -L "${rec}/.showing-${id}" ]; then
    rm -rf -- "${rec}/.showing-${id}" "$rec"
    echo "ERROR: refused: something appeared at the name of preview ${id} while it was being made pending; both were discarded. Nothing was sent and nothing is pending." >&2
    return 3
  fi
  _hf_view "$id" "$rec" "${from_bundle:+bundle}"
}

# -----------------------------------------------------------------------------
# send — submit a SHOWN preview, with that preview's token. Reporter approval only.
# -----------------------------------------------------------------------------
hf_send() {
  if [ $# -ne 1 ]; then _hf_usage; return 64; fi
  _hf_valid_id "$1" || return 64
  local id="$1" pend rec work err errtext ttl approval requested out rc=0 outcome location bundle=""
  local uncertain=0 attempted=0
  ttl="$(_hf_ttl)" || return 64
  pend="$(_hf_pending)" || return 3
  rec="${pend}/${id}"
  if ! _hf_record_ok "$rec"; then
    echo "ERROR: refused: there is no shown preview ${id} (declined, already sent, or never shown); this send sent nothing." >&2
    return 3
  fi
  # One record, one send: from here on only the call whose rename won works on
  # the record.
  work="$rec"
  work="$(_hf_claim "$pend" "$id")" || { echo "ERROR: refused: preview ${id} is already being sent, or is gone; this send sent nothing." >&2; return 3; }  # falsify:claim
  # Declined between the check above and the claim: the decline found neither
  # the record (already claimed) nor, perhaps, the claim yet. It wins.
  if _hf_declined "$pend" "$id"; then rm -rf -- "$work"; echo "ERROR: refused: preview ${id} was declined; it is discarded and nothing was sent." >&2; return 3; fi  # falsify:declined-claim
  if ! _hf_record_ok "$work"; then
    _hf_unclaim "$work" "$rec" || true
    echo "ERROR: refused: there is no shown preview ${id} (declined, already sent, or never shown); this send sent nothing." >&2
    return 3
  fi
  _hf_fresh "$id" "$work" "$ttl" || return 3  # falsify:ttl
  approval="$(_hf_jq -r '.approval' "${work}/preview.json" 2>/dev/null || true)"
  requested="$(_hf_jq -r '.requested' "${work}/preview.json" 2>/dev/null || true)"
  # The port's messages go to a new file of ours that mktemp creates (O_EXCL),
  # never through a link left at a fixed name in the record. Only this send's:
  # those of an earlier send that put the record back go first.
  rm -f -- "${work}"/send.err.* 2>/dev/null || true
  err="$(mktemp "${work}/send.err.XXXXXX" 2>/dev/null)" || err=""
  if ! [[ "$approval" =~ $HF_TOKEN_RE ]] || ! [[ "$requested" =~ $HF_IDENT_RE ]] || [ -z "$err" ]; then
    _hf_unclaim "$work" "$rec" || true
    echo "ERROR: refused: the record of preview ${id} is damaged, or cannot be written. Nothing was sent; show the report again." >&2
    return 3
  fi
  # The same transport the preview was built for: a token names one destination.
  out="$(bash "$HF_PORT" submit --payload "${work}/report.json" --approve "$approval" --transport "$requested" 2>"$err")" || rc=$?
  outcome="$(printf '%s\n' "$out" | _hf_jq -r 'objects | .outcome // empty' 2>/dev/null || true)"
  location="$(printf '%s\n' "$out" | _hf_jq -r 'objects | .location // empty' 2>/dev/null || true)"
  [ "$outcome" != "bundled" ] || bundle="$location"
  if [ "$outcome" != "dry-run" ] && grep -qE -- "$HF_UNCERTAIN_RE" "$err" 2>/dev/null; then uncertain=1; fi  # falsify:uncertain
  if grep -qE -- "$HF_ATTEMPTED_RE" "$err" 2>/dev/null; then attempted=1; fi  # falsify:attempted
  errtext="$(cat -- "$err" 2>/dev/null || true)"

  # Never pending again once the report may have been filed: a second send
  # could file it twice. That is so when the transport gave no location, and
  # when it was asked to file the report and then failed, whether or not the
  # port then saved a bundle: the failure may have come after the issue was
  # made. No route to file it is offered: the Reporter checks the intake.
  if [ "$uncertain" -eq 1 ] || { [ "$attempted" -eq 1 ] && [ "$outcome" != "filed" ]; }; then
    [ -z "$errtext" ] || printf '%s\n' "$errtext" | _hf_relay "$bundle" 1
    [ -z "$out" ] || printf '%s\n' "$out"
    if [ "$outcome" = "filed" ] || [ "$outcome" = "bundled" ]; then
      _hf_sent "$pend" "$id" uncertain "$location"
      rm -rf -- "$work"
      _hf_say "a copy is in the bundle at ${location}; it cannot be sent again as preview ${id}."
    else
      _hf_keep "$work"
      _hf_say "the approved report is kept at ${work}/report.json for ${HF_KEPT_DAYS} days, then discarded; it cannot be sent again as preview ${id}."
    fi
    if [ "$uncertain" -eq 1 ]; then
      _hf_say "UNCERTAIN: the transport reported success but gave no location, so preview ${id} MAY HAVE BEEN FILED. Do not send it again, by this or any route. Check the intake first; if the report is not there, contact the harness maintainer rather than filing it again."
    else
      _hf_say "UNCERTAIN: the transport was asked to file the report and then failed, so preview ${id} MAY HAVE BEEN FILED. Do not send it again, by this or any route. Check the intake first; if the report is not there, contact the harness maintainer rather than filing it again."
    fi
    return 4
  fi
  case "$outcome" in
    filed|bundled)
      _hf_sent "$pend" "$id" "$outcome" "$location"
      rm -rf -- "$work"
      [ -z "$errtext" ] || printf '%s\n' "$errtext" | _hf_relay "$bundle" 0
      [ -z "$out" ] || printf '%s\n' "$out" ;;
    *)
      if _hf_unclaim "$work" "$rec"; then
        [ -z "$errtext" ] || printf '%s\n' "$errtext" | _hf_relay "$bundle" 0 "$work" "$rec"
        [ -z "$out" ] || printf '%s\n' "$out"
        _hf_say "preview ${id} was not delivered (port exit ${rc}); it is still pending, and the approved report is kept at ${rec}/report.json."
      else
        [ -z "$errtext" ] || printf '%s\n' "$errtext" | _hf_relay "$bundle" 0 "$work" ""
        [ -z "$out" ] || printf '%s\n' "$out"
        _hf_say "preview ${id} was not delivered (port exit ${rc}), and it was declined while this send was in flight, so it is discarded: nothing is pending and nothing was kept."
      fi ;;
  esac
  return "$rc"
}

# -----------------------------------------------------------------------------
# decline — the Reporter did not approve. Discard the preview; call nothing.
# -----------------------------------------------------------------------------
hf_decline() {
  if [ $# -ne 1 ]; then _hf_usage; return 64; fi
  _hf_valid_id "$1" || return 64
  local id="$1" pend rec claimed sent outcome location marked=1 had=0 rc=0
  pend="$(_hf_pending)" || return 3
  rec="${pend}/${id}"
  # The marker first: a send that claims the record from here on, or puts it
  # back after not delivering it, discards it on seeing the marker. A marker
  # that cannot be written does not keep the record: it is discarded all the
  # same, and only the exit code and the message change.
  _hf_stamp "${pend}/.declined-${id}" || marked=0
  if [ -e "$rec" ] || [ -L "$rec" ]; then
    rm -rf -- "$rec"  # falsify:decline-discards
    had=1
  fi
  # The claim before the note of a send made: a send writes its note before it
  # lets go of its claim, so a send that got the record is found by one of them.
  claimed="$(find "$pend" -mindepth 1 -maxdepth 1 -name ".sending-${id}-*" -print 2>/dev/null | head -n 1)"
  sent="${pend}/.sent-${id}"
  if [ -n "$claimed" ]; then
    _hf_say "UNCERTAIN: declined too late: a send of preview ${id} is in flight, or ended UNCERTAIN, and a decline cannot recall it. The report MAY HAVE BEEN FILED: check the harness's intake. It will not be pending again."
    rc=4
  elif [ -e "$sent" ] || [ -L "$sent" ]; then
    outcome="$(sed -n 2p <"$sent" 2>/dev/null | tr -d '[:cntrl:]')" || outcome=""
    location="$(sed -n 3p <"$sent" 2>/dev/null | tr -d '[:cntrl:]')" || location=""
    case "$outcome" in filed|bundled|uncertain) ;; *) outcome="outcome not recorded" ;; esac
    [ -n "$location" ] || location="(no location recorded)"
    _hf_say "declined too late: preview ${id} was already sent (${outcome}): ${location}; this decline cannot recall it."
    case "$outcome" in
      bundled) _hf_say "a bundle is a file on this machine: nothing went over the network, and the file can be deleted." ;;
      uncertain) _hf_say "UNCERTAIN: the report MAY HAVE BEEN FILED: check the harness's intake." ;;
    esac
    rc=4
  fi
  # Again, last: a record a send put back after the checks above goes too.
  if [ -e "$rec" ] || [ -L "$rec" ]; then
    rm -rf -- "$rec"  # falsify:decline-discards-late
    had=1
  fi
  if [ "$marked" -eq 0 ]; then
    echo "ERROR: cannot record the decline of preview ${id} in ${pend}; its pending record was discarded all the same, if it was there; this decline sent nothing. Do not send that preview." >&2
    [ "$rc" -eq 4 ] || rc=3
  elif [ "$rc" -eq 0 ]; then
    if [ "$had" -eq 1 ]; then
      _hf_say "declined: preview ${id} is discarded. Nothing was sent and nothing was saved."
    else
      _hf_say "declined: there is no pending preview ${id} (never shown, expired, or already sent); this decline sent nothing."
    fi
  fi
  return "$rc"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  case "${1:-}" in
    show|send|decline)
      _hf_cmd="$1"; shift
      "hf_${_hf_cmd}" "$@" ;;
    *) _hf_usage || exit $? ;;
  esac
fi
