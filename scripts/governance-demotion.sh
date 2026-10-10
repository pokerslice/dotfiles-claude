#!/usr/bin/env bash
#
# governance-demotion.sh — REQ-644 "Demotion is loud" (AB#648).
#
# THE PROBLEM. A repository's governance posture is whatever its tracked
# `.claude/gate.json` resolves to (scripts/governance-profile.sh). Lowering it —
# `"governance": "regulated"` -> `"adopting"`, or one dial set below its
# profile — is a one-line diff. Nothing compared the posture a drain was about
# to work under with the posture the previous drain worked under, so a demotion
# that merged took effect at the next drain with no announcement at all: the
# resolver faithfully reported the new, weaker posture as if it had always been
# the posture. "Silently" is the failure; this script makes it impossible for
# the change to go unannounced and unrecorded.
#
# WHAT IT DOES. At drain preflight (home/skills/drain/SKILL.md § 0 step 8) it
# resolves the CURRENT posture through the harness's own resolver and compares
# it with the LAST RECORDED posture for the same repository:
#   * no record yet          -> records a baseline and says so            (exit 0)
#   * same posture           -> nothing to record                          (exit 0)
#   * promotion / neutral    -> records the new posture and announces it   (exit 0)
#   * DEMOTION               -> announces every lowered dial, records a
#                               `demotion` gate-evidence event, and does NOT
#                               advance the recorded posture               (exit 3)
# A demotion stays a demotion — every later run re-announces it — until an
# operator approves it at the § 1 batch gate and the drain re-runs this with
# `--acknowledge <fingerprint>`. Only then is the lower posture recorded as the
# new baseline. The fingerprint binds the acknowledgement to the exact change
# the operator was shown: it is a hash of (repository, recorded posture,
# current posture), so an acknowledgement cannot be minted in advance for a
# demotion nobody has seen, nor reused for a different one.
#
# WHAT COUNTS AS A DEMOTION. Any of:
#   * the EFFECTIVE rung went down (an ungated repo is R0, whatever profile its
#     dials resolve as — removing `protected` is the largest demotion there is);
#   * any dial's resolved value moved DOWN its most-governed-first order;
#   * a recorded dial the resolver no longer knows, or a value it cannot rank
#     (the vocabulary changed under the record — "cannot rank" is never read as
#     "not lower").
# A mixed change (one dial up, another down) is a demotion. Rank comes from
# `governance-profile.sh --print-vocabulary`, never from a list kept here.
#
# WHERE THE RECORDED POSTURE LIVES, AND WHY IT CAN BE TRUSTED. In the gate
# evidence log, `$HOME/.claude/gate-log.jsonl`, as `event: "posture"` lines
# written by this script (`hook: "governance-demotion"`), keyed by repository
# identity (`project`: the origin remote URL with any userinfo stripped, or the
# checkout path when there is no origin). That location is chosen because a
# change under review CANNOT reach it:
#   * it is outside every repository — no diff, PR or merge can rewrite it, and
#     the comparison is made against it, not against anything in the tree;
#   * Write/Edit of it are denied in the shipped settings (settings.base.json),
#     it is created 0600, and every record is appended through
#     `hook_log_event_checked` (home/hooks/lib.sh), which refuses a symlinked or
#     non-regular log and verifies the exact line is in the file afterwards;
#   * keying by origin means a second clone of the same repository compares
#     against the same history rather than starting a fresh baseline.
# Its stated limit, the same one docs/security.md states for the whole log:
# append-only is a convention, not an enforced property — a process with the
# operator's shell can truncate the file. A truncated log loses the record and
# the next run records a BASELINE, which is announced (never silent) but is not
# a comparison. Hook-level enforcement of preflight is AB#684.
#
# WHAT THIS SCRIPT TRUSTS. Nothing it reads. gate.json is read only through the
# harness's resolver; the evidence log is parsed with fixed jq programs and
# every posture record is validated by shape before it is compared — a record
# that does not parse, or parses into the wrong shape, is a STOP (exit 65),
# never "no record, take a baseline", because that reading would let a
# corrupted record silently reset the comparison. Every value echoed to stderr
# is stripped of control characters and bounded.
#
# The resolver and the log helpers are the HARNESS's own copies, addressed from
# this script's real location (symlinks resolved), never the target's: a target
# that supplied the resolver would choose its own posture.
#
# Usage:
#   governance-demotion.sh [--repo <dir>] [--acknowledge <fingerprint>]
#       Compare the repo's current posture with its last recorded posture.
#       JSON report on stdout; announcements on stderr.
#       --acknowledge records a demotion as the new baseline, and ONLY the
#       demotion whose fingerprint is given (printed by the exit-3 run). It is
#       the § 1 gate's step, run after an operator approved the demotion.
#
# Exit:
#   0   baseline recorded, posture unchanged, promotion/neutral change recorded,
#       or a demotion acknowledged and recorded
#   3   DEMOTION detected — announced and recorded as gate evidence; the
#       recorded posture is NOT advanced (governed work must not proceed until
#       an operator approves it at the § 1 gate and it is acknowledged)
#   64  usage error, or the wrong shell (POSIX mode / not bash)
#   65  cannot compare (fail closed): jq/git/HOME missing, the harness's
#       resolver or log helpers missing, an unresolvable posture, an unreadable
#       or malformed evidence record, or a record that could not be written
#   Any other status is NOT a pass.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "governance-demotion.sh requires bash (run it with bash, not sh/dash/zsh)" >&2
  exit 64
fi
# macOS /bin/sh is bash 3.2 in POSIX mode: process substitution below would be
# a syntax error that exits 0 — the status callers read as "no demotion".
if shopt -qo posix 2>/dev/null; then
  echo "governance-demotion.sh requires bash, not POSIX mode (use 'bash governance-demotion.sh')" >&2
  exit 64
fi

set -euo pipefail

# -----------------------------------------------------------------------------
# Diagnostics. One line per message, control characters removed — values that
# reach stderr can come out of gate.json, the log or git config.
# -----------------------------------------------------------------------------
say() { printf 'governance-demotion: %s\n' "$(printf '%s' "$1" | tr -d '\000-\037\177')" >&2; }
stop() { say "CANNOT COMPARE — $1"; exit 65; }
usage_error() { say "$1"; exit 64; }

# san <string> — bounded, control-free rendering of an untrusted value (the
# same guarantee scripts/governance-profile.sh's san() makes).
san() {
  local s cut
  s="$(printf '%s' "$1" | tr -d '\000-\037\177')"
  cut="$(printf '%s' "$s" | cut -c1-80)"
  if [ "${#s}" -gt "${#cut}" ]; then printf '%s...' "$cut"; else printf '%s' "$cut"; fi
}

# resolve_self <path> — follow symlinks to the file actually executing, so the
# harness root is THIS checkout even when invoked through a link planted in a
# target (the AB#640 HIGH-2 shape; same walk as verify-requirement-adoption.sh).
resolve_self() {
  local src="$1" dir target n=0
  while [ -L "$src" ]; do
    n=$((n + 1))
    [ "$n" -le 40 ] || return 1
    target="$(readlink -n "$src" && printf x)" || return 1
    target="${target%x}"
    case "$target" in
      /*) src="$target" ;;
      *) dir="$(cd -P -- "$(dirname -- "$src")" 2>/dev/null && pwd -P)" || return 1
         src="$dir/$target" ;;
    esac
  done
  dir="$(cd -P -- "$(dirname -- "$src")" 2>/dev/null && pwd -P)" || return 1
  printf '%s/%s' "$dir" "$(basename -- "$src")"
}

# -----------------------------------------------------------------------------
# Fixed jq programs. Untrusted data reaches them only as --arg/--argjson values
# or as input, never as program text.
# -----------------------------------------------------------------------------

# A posture record's shape. Names are bounded identifiers; a record that fails
# this is malformed, and a malformed record is a STOP, not a baseline.
# shellcheck disable=SC2016  # jq program text, not shell
JQ_VALID_POSTURE='
  def okname: type == "string" and test("^[a-z][a-z0-9_-]{0,31}$");
  type == "object"
  and .v == 1
  and (.gated | type == "boolean")
  and (.profile | okname)
  and (.rung | type == "string" and test("^R[0-9]$"))
  and (.dials | type == "object" and length <= 32
       and (to_entries | all(.[]; (.key | okname) and (.value | okname))))
  and ((.commit // "") | type == "string" and test("^([0-9a-f]{40}|[0-9a-f]{64})?$"))'

# The last posture record for $key, scanning the log line by line. A line that
# does not parse is ignored UNLESS it carries the posture marker, in which case
# it is reported as malformed: an unreadable record must never be skipped over
# to an older, readable one.
# shellcheck disable=SC2016
JQ_SCAN_LOG='
  def candidate: type == "object" and .event == "posture" and .hook == "governance-demotion";
  reduce (inputs as $raw
          | (try ($raw | fromjson | [.]) catch null) as $p
          | if $p == null then
              (if ($raw | contains("\"event\":\"posture\"")) then {malformed: input_line_number} else empty end)
            elif ($p[0] | candidate) and ($p[0].project == $key) then {record: $p[0]}
            else empty end) as $e
    ({malformed: null, record: null};
     if $e.malformed != null then .malformed = $e.malformed else .record = $e.record end)'

# The change list between two validated postures, ranked by the resolver's
# vocabulary. direction: up | down | added | removed | unrankable.
# shellcheck disable=SC2016
JQ_COMPARE='
  def rungn($p): if $p.gated then ($p.rung | ltrimstr("R") | tonumber) else 0 end;
  def rungname($p): if $p.gated then $p.rung else "R0" end;
  def dialvals($d): ([$vocab.dials[] | select(.name == $d) | .values] | .[0]);
  def rank($d; $v): dialvals($d) as $vals | if $vals == null then null else ($vals | index($v)) end;
  [ (if rungn($rec) != rungn($cur) then
       { dial: "rung",
         from: (rungname($rec) + " (" + $rec.profile + ")"),
         to: (rungname($cur) + " (" + $cur.profile + ")"),
         direction: (if rungn($cur) < rungn($rec) then "down" else "up" end) }
     else empty end),
    ( ((($cur.dials | keys_unsorted) + ($rec.dials | keys_unsorted)) | reduce .[] as $k ([]; if index([$k]) then . else . + [$k] end))[]
      | . as $d
      | $rec.dials[$d] as $f | $cur.dials[$d] as $t
      | if $f == $t then empty
        elif $f == null then {dial: $d, from: null, to: $t, direction: "added"}
        elif $t == null then {dial: $d, from: $f, to: null, direction: "removed"}
        else (rank($d; $f)) as $rf | (rank($d; $t)) as $rt
          | if $rf == null or $rt == null then {dial: $d, from: $f, to: $t, direction: "unrankable"}
            elif $rt > $rf then {dial: $d, from: $f, to: $t, direction: "down"}
            else {dial: $d, from: $f, to: $t, direction: "up"} end
        end) ]'

# -----------------------------------------------------------------------------
# CLI
# -----------------------------------------------------------------------------
repo="."
ack=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo)
      [ "$#" -ge 2 ] || usage_error "--repo needs a directory"
      repo="$2"; shift 2 ;;
    --acknowledge)
      [ "$#" -ge 2 ] || usage_error "--acknowledge needs the fingerprint printed by the run that detected the demotion"
      ack="$2"; shift 2 ;;
    -h|--help)
      sed -n '/^# Usage:/,/^# Exit:/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    *) usage_error "unknown argument: $(san "$1")" ;;
  esac
done

if [ -n "$ack" ] && ! [[ "$ack" =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]]; then
  usage_error "--acknowledge expects a 40- or 64-character hex fingerprint, got '$(san "$ack")'"
fi

command -v jq >/dev/null 2>&1 || stop "jq is not on PATH"
command -v git >/dev/null 2>&1 || stop "git is not on PATH"
[ -n "${HOME:-}" ] || stop "HOME is unset, so the gate evidence log cannot be located"

self="$(resolve_self "${BASH_SOURCE[0]}")" \
  || stop "this script's own path could not be resolved — refusing to guess which tree the resolver comes from"
[ "$self" -ef "${BASH_SOURCE[0]}" ] \
  || stop "this script resolved to a file that is not the one executing — refusing to guess which tree the resolver comes from"
harness_root="$(cd -P -- "$(dirname -- "$self")/.." 2>/dev/null && pwd -P)" \
  || stop "the harness root could not be resolved"
resolver="$harness_root/scripts/governance-profile.sh"
loglib="$harness_root/home/hooks/lib.sh"
[ -f "$resolver" ] || stop "the harness resolver is missing: $(san "$resolver")"
[ -f "$loglib" ] || stop "the harness log helpers are missing: $(san "$loglib")"
# shellcheck source=/dev/null
. "$loglib"

[ -d "$repo" ] || stop "--repo '$(san "$repo")' is not a directory"
repo_abs="$(cd -P -- "$repo" 2>/dev/null && pwd -P)" || stop "--repo '$(san "$repo")' could not be entered"

top="$repo_abs"
in_git=false
if t="$(git -C "$repo_abs" rev-parse --show-toplevel 2>/dev/null)" && [ -n "$t" ]; then
  top="$t"
  in_git=true
fi

# -----------------------------------------------------------------------------
# Repository identity — the key the posture is recorded under.
# -----------------------------------------------------------------------------
key=""
if [ "$in_git" = true ]; then
  url="$(git -C "$top" remote get-url origin 2>/dev/null || true)"
  url="$(printf '%s' "$url" | tr -d '\000-\037\177')"
  if [ -n "$url" ]; then
    # Strip URL userinfo (https://user:token@host/...) — a credential must never
    # reach the evidence log — then the cosmetic differences between two clones
    # of the same remote (a trailing slash, a .git suffix).
    url="$(printf '%s' "$url" | sed -E 's#^([A-Za-z][A-Za-z0-9+.-]*://)[^/@]*@#\1#')"
    url="${url%/}"
    url="${url%.git}"
    key="remote:$url"
  fi
fi
[ -n "$key" ] || key="path:$top"
# The log helper bounds the project field; compare against the same bounded form.
key="$(hook_truncate "$key" "$HOOK_LOG_FIELD_MAX")"

commit=""
if [ "$in_git" = true ]; then
  commit="$(git -C "$top" rev-parse HEAD 2>/dev/null || true)"
  [[ "$commit" =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]] || commit=""
fi

# -----------------------------------------------------------------------------
# The current posture, through the harness's resolver.
# -----------------------------------------------------------------------------
vocab="$(bash "$resolver" --print-vocabulary)" \
  || stop "the resolver could not render its vocabulary"
rc=0
posture_json="$(bash "$resolver" --repo "$top")" || rc=$?
[ "$rc" -eq 0 ] || stop "the governance posture of $(san "$top") could not be resolved (resolver exit $rc) — a posture that cannot be read cannot be compared"

current="$(jq -c --arg commit "$commit" '
  {v: 1, gated: .gated, profile: .profile, rung: .rung,
   dials: (.dials | with_entries(.value = .value.value)), commit: $commit}' <<<"$posture_json")" \
  || stop "the resolved posture could not be read"
jq -e "$JQ_VALID_POSTURE" <<<"$current" >/dev/null 2>&1 \
  || stop "the resolved posture does not have the expected shape"
gate_file="$(jq -r '.gate_file' <<<"$posture_json")"

# -----------------------------------------------------------------------------
# The last recorded posture.
# -----------------------------------------------------------------------------
log="$HOME/.claude/gate-log.jsonl"

# read_last_record — sets rec_line ('' when there is none). Stops on anything
# that is not a clean answer.
read_last_record() {
  local scan malformed
  rec_line=""
  if [ -L "$log" ]; then
    stop "the evidence log $(san "$log") is a symlink — not a log this check can vouch for"
  fi
  [ -e "$log" ] || return 0
  [ -f "$log" ] || stop "the evidence log $(san "$log") exists but is not a regular file"
  [ -r "$log" ] || stop "the evidence log $(san "$log") is not readable"
  scan="$(jq -nRc --arg key "$key" "$JQ_SCAN_LOG" "$log" 2>/dev/null)" \
    || stop "the evidence log $(san "$log") could not be scanned"
  malformed="$(jq -r '.malformed // empty' <<<"$scan")"
  if [ -n "$malformed" ]; then
    stop "line $malformed of $(san "$log") is a posture record that does not parse — refusing to compare against (or skip past) a record that cannot be read; repair or remove that line"
  fi
  rec_line="$(jq -c '.record // empty' <<<"$scan")"
}

rec_line=""
read_last_record

recorded="null"
recorded_ts=""
if [ -n "$rec_line" ]; then
  recorded="$(jq -c 'try (.detail | fromjson) catch null' <<<"$rec_line" 2>/dev/null)" || recorded="null"
  if [ "$recorded" = "null" ] || ! jq -e "$JQ_VALID_POSTURE" <<<"$recorded" >/dev/null 2>&1; then
    stop "the last posture record for $(san "$key") in $(san "$log") is malformed — refusing to compare against a record that cannot be read"
  fi
  recorded_ts="$(jq -r '.ts // ""' <<<"$rec_line" | tr -d '\000-\037\177' | cut -c1-40)"
fi

# -----------------------------------------------------------------------------
# Recording.
# -----------------------------------------------------------------------------

# record_posture <reason> — append the CURRENT posture as the new baseline and
# prove it reads back as exactly that posture.
record_posture() {
  local reason="$1" back
  if [ "${#current}" -ge "$HOOK_LOG_DETAIL_MAX" ]; then
    stop "the posture record would exceed the log's detail bound and be truncated into an unreadable record"
  fi
  hook_log_event_checked posture governance-demotion "$key" "$gate_file" "$reason" "$current" \
    || stop "the posture could not be recorded in $(san "$log") — nothing is compared against a record that was never written"
  read_last_record
  back="$(jq -c 'try (.detail | fromjson) catch null' <<<"${rec_line:-null}" 2>/dev/null || true)"
  if [ -z "$back" ] || ! jq -e --argjson a "$current" '. == $a' <<<"$back" >/dev/null 2>&1; then
    stop "the posture was written but does not read back as written — the record cannot be trusted"
  fi
}

# record_demotion <reason> <detail-json> — the gate-evidence record of a
# DETECTED demotion. It does not move the baseline.
record_demotion() {
  hook_log_event_checked demotion governance-demotion "$key" "$gate_file" "$1" "$2"
}

# describe <changes-json> <direction-filter-program> — one human line.
describe() {
  jq -r "$2"' | map(.dial + " " + (.from // "(none)") + " -> " + (.to // "(none)")) | join("; ")' <<<"$1"
}

# report <verdict> <changes> <fingerprint> <recorded-event>
report() {
  jq -n \
    --arg repo "$top" --arg repo_key "$key" --arg gate_file "$gate_file" \
    --arg evidence_log "$log" --arg harness_root "$harness_root" \
    --arg verdict "$1" --argjson changes "$2" --arg fingerprint "$3" \
    --arg recorded_event "$4" --argjson current "$current" \
    --argjson recorded "$recorded" --arg recorded_ts "$recorded_ts" \
    '{repo: $repo, repo_key: $repo_key, gate_file: $gate_file,
      evidence_log: $evidence_log, harness_root: $harness_root,
      verdict: $verdict, current: $current, recorded: $recorded,
      recorded_ts: (if $recorded_ts == "" then null else $recorded_ts end),
      changes: $changes,
      fingerprint: (if $fingerprint == "" then null else $fingerprint end),
      recorded_event: (if $recorded_event == "" then null else $recorded_event end)}'
}

cur_label="$(jq -r 'if .gated then .rung else "R0" end + " (" + .profile + ")"' <<<"$current")"

# --- no prior record: baseline ------------------------------------------------
if [ "$recorded" = "null" ]; then
  record_posture "baseline: first recorded governance posture for this repository"
  say "no prior posture recorded for $(san "$key") — recorded $cur_label as the BASELINE. This run compared nothing; the next one compares against it."
  report baseline '[]' "" posture
  exit 0
fi

changes="$(jq -c -n --argjson rec "$recorded" --argjson cur "$current" --argjson vocab "$vocab" "$JQ_COMPARE")" \
  || stop "the recorded and current postures could not be compared"

demoted="$(jq -r 'any(.[]; .direction == "down" or .direction == "removed" or .direction == "unrankable")' <<<"$changes")"
promoted="$(jq -r 'any(.[]; .direction == "up")' <<<"$changes")"
nchanges="$(jq -r 'length' <<<"$changes")"

# --- demotion -----------------------------------------------------------------
if [ "$demoted" = true ]; then
  fp="$( { printf '%s\n' "$key"
           jq -cS 'del(.commit)' <<<"$recorded"
           jq -cS 'del(.commit)' <<<"$current"
         } | (cd / && git hash-object --stdin) )" || stop "the demotion fingerprint could not be computed"
  lowered="$(describe "$changes" 'map(select(.direction == "down" or .direction == "removed" or .direction == "unrankable"))')"

  if [ -n "$ack" ] && [ "$ack" = "$fp" ]; then
    record_posture "demotion acknowledged by the operator at the batch gate (fingerprint $fp): $lowered"
    say "DEMOTION ACKNOWLEDGED for $(san "$key"): $(san "$lowered") — recorded $cur_label as the new baseline."
    report demotion-acknowledged "$changes" "$fp" posture
    exit 0
  fi

  detail="$(jq -c -n --arg fp "$fp" --argjson ch "$changes" \
    '{fp: $fp, lowered: [$ch[] | select(.direction != "up" and .direction != "added") | .dial]}')"
  if ! record_demotion "demotion detected: $lowered" "$detail"; then
    say "DEMOTION DETECTED for $(san "$key"): $(san "$lowered")"
    stop "the demotion could not be recorded as gate evidence in $(san "$log") — governed work must not proceed on an unrecorded demotion"
  fi
  say "DEMOTION DETECTED for $(san "$key") since the posture recorded at ${recorded_ts:-an unknown time}:"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    say "  - $line"
  done < <(jq -r '.[] | select(.direction != "added") | "\(.dial): \(.from // "(none)") -> \(.to // "(none)") [\(.direction)]"' <<<"$changes")
  if [ -n "$ack" ]; then
    say "the --acknowledge fingerprint given does not match THIS demotion — it was not recorded as accepted."
  fi
  say "recorded as gate evidence (event 'demotion'). Governed work must NOT proceed: present this at the § 1 batch gate; once the operator approves, record the acceptance with --acknowledge $fp"
  report demotion "$changes" "$fp" demotion
  exit 3
fi

if [ -n "$ack" ]; then
  say "--acknowledge given, but there is no demotion to acknowledge — ignored."
fi

# --- unchanged ----------------------------------------------------------------
if [ "$nchanges" -eq 0 ]; then
  say "posture unchanged for $(san "$key"): $cur_label (recorded ${recorded_ts:-at an unknown time})."
  report unchanged '[]' "" ""
  exit 0
fi

# --- promotion, or a neutral change (a dial the record predates) --------------
if [ "$promoted" = true ]; then
  raised="$(describe "$changes" 'map(select(.direction == "up"))')"
  record_posture "promotion: $raised"
  say "PROMOTION recorded for $(san "$key"): $(san "$raised") — now $cur_label."
  report promotion "$changes" "" posture
else
  record_posture "posture changed without lowering any dial: $(describe "$changes" '.')"
  say "posture changed for $(san "$key") without lowering anything — recorded $cur_label."
  report changed "$changes" "" posture
fi
exit 0
