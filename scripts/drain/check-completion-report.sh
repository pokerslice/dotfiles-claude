#!/usr/bin/env bash
#
# check-completion-report.sh — is a writer's completion report one the drain
# may accept?
#
# The writer hands back a ```completion-report``` block (home/skills/drain/
# references/handoff.md § Specialist → drain). Two parts of it used to be
# checked by the orchestrator reading prose, which is how they were skipped:
#
#   self_review      (AB#984) the writer's own pass against the reviewer's
#                    standard (home/agents/implementer.md § Before you hand
#                    back): every changed test file has a falsifying run, every
#                    trace tag it lists carries a GENUINE or WEAK verdict, every
#                    docs claim names its mechanism or says it is unenforced,
#                    and every changed hook says whether it has been live-fired.
#   class_inventory  (AB#709, absorbed into AB#984) on a fix round, every
#                    finding id the handoff dispatched has an inventory entry
#                    with the finding's class.
#
# This is the first check of the script AB#709 planned; AB#709's own
# `round:`/`finding_ids:` check is delivered here too (AB#709 was absorbed into
# AB#984 at its 2026-11-11 triage). The drain runs the HARNESS checkout's copy
# on every writer hand-back (SKILL.md § 2c) and re-dispatches on exit 3.
#
# The tag below makes scripts/validate-config.sh's REQ-543 meta-check discover
# this script as the gate script:check-completion-report, which then needs a
# row in tests/gate-falsification.manifest.
# @enforcement-gate
#
# ---------------------------------------------------------------------------
# I/O
# ---------------------------------------------------------------------------
#   check-completion-report.sh --handoff FILE < hand-back
#
#   stdin      the writer's hand-back: text holding exactly one
#              ```completion-report``` fenced block.
#   --handoff  the ```handoff``` block the drain dispatched for this round (a
#              file holding it). Only its column-0 `round:`, `finding_ids:` and
#              `findings:` fields are read; every untrusted part of a handoff
#              is indented inside a frame, so it cannot pass for one of them.
#
# stdout: the finding, as JSON — {accepted, round, violations: [..]}.
# stderr: the operator-facing summary.
#
# Exit codes:
#   0   accepted
#   3   refused: the report breaks a rule below — re-dispatch the writer
#   64  usage error
#   65  cannot judge (fail closed): jq missing, the handoff unreadable or not
#       the shape below (no single round, finding_ids that disagree with the
#       findings lines, a fix round with no ids) — the drain's own handoff is
#       wrong, so this is a STOP, never "accepted"
#
# ---------------------------------------------------------------------------
# THE RULES (allowlist polarity: a line that is not an entry is a violation)
# ---------------------------------------------------------------------------
# self_review — required on every report, at least one entry, one per line
# (`→` is accepted for `=>`):
#   tag <file>: <test> => REQ-<n> GENUINE|WEAK
#   test <file>: <test> => <command naming falsify.sh> => falsified, exit_on_base <1-125>
#   test <file>: <test> => awaiting binding <n>
#   doc <file>: <claim> => <mechanism>|unenforced
#   live <hook file>: <rule> => gate-log {"ts":"…","event":"…","hook":"…",…}
#   live <hook file>: <rule> => pending: <why>
#   none: <why>                       (only as the one entry)
# A FORGED verdict is refused (a forged trace is fixed before hand-back, never
# reported), as is any `<placeholder>` copied from the template.
#
# changed_files — every TEST file in it needs at least one `test <file>:`
# entry; every Claude Code HOOK file in it needs a `live <file>:` entry.
#   test file  basename *.bats, *.test.*, *.spec.*, *_test.*, *_spec.*,
#              test_*.*, *Test.*, *Tests.*, *Spec.*
#   hook file  home/hooks/*.sh (lib.sh excepted, a library) or .claude/hooks/*.sh
# Entries are split on commas, whitespace and YAML list marks, so a path
# holding a space is not supported.
#
# class_inventory — checked when the handoff's `round:` is 2 or more (a fix
# round; the first writer dispatch is round 1, SKILL.md § 2c). Every line:
#   <finding id> <class>: <instance> => fixed[: <how>] | not-applicable: <why>
# Every id in `finding_ids` has at least one line, with the class the
# handoff's `findings` line gave it; a line for an id not dispatched is
# refused.
#
# ---------------------------------------------------------------------------
# WHAT THIS DOES NOT CHECK (unenforced, stated rather than implied)
# ---------------------------------------------------------------------------
# It reads the report, not the diff: it cannot see a `@verifies` tag the diff
# added that the report leaves out, a docs claim it leaves out, or a test file
# missing from changed_files; it does not re-run a falsify.sh command or open
# the gate log to confirm an entry it is shown. Those stay with § 2e's review
# and annotation audit. Whether an inventory names EVERY instance of its class
# is a judgement no shape check makes.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "check-completion-report.sh requires bash" >&2
  exit 64
fi

set -euo pipefail
set -f  # nothing here globs; word-split lists must not expand a '*' in a path

_ccr_usage() {
  echo "usage: check-completion-report.sh --handoff FILE < hand-back" >&2
  exit 64
}
_ccr_stop() {
  echo "  drain[report]: CANNOT JUDGE — $1" >&2
  echo "  drain[report]: this is NOT 'accepted' — fix the handoff and re-run" >&2
  exit 65
}

_ccr_handoff=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --handoff) [ "$#" -ge 2 ] || _ccr_usage; _ccr_handoff="$2"; shift 2 ;;
    -h|--help) _ccr_usage ;;
    *) echo "check-completion-report.sh: unknown argument '$1'" >&2; _ccr_usage ;;
  esac
done
[ -n "$_ccr_handoff" ] || _ccr_usage

command -v jq >/dev/null 2>&1 || _ccr_stop "jq is required"
[ -f "$_ccr_handoff" ] && [ -r "$_ccr_handoff" ] || _ccr_stop "the handoff '$_ccr_handoff' is not a readable file"

ID_RE='^[A-Z]{1,4}-?[0-9]{1,3}$'        # review-comment.jq's ID
CLASS_RE='^[a-z]+(-[a-z]+){0,4}$'       # review-comment.jq's CLASS

# The entry shapes (THE RULES, above). Held in single-quoted variables so the
# shell passes each to the regex engine exactly as written.
PLACEHOLDER_RE='<[A-Za-z][^<>]*>'
TAG_RE='^tag ([^ :]+): .+ => REQ-[0-9]{1,18} (GENUINE|WEAK)$'
TAG_FORGED_RE='^tag .* FORGED$'
TEST_FALSIFIED_RE='^test ([^ :]+): .+ => (.*falsify\.sh.*) => falsified, exit_on_base ([0-9]{1,3})$'
TEST_AWAITING_RE='^test ([^ :]+): .+ => awaiting binding [1-9][0-9]*$'
TEST_ANY_RE='^test '
DOC_RE='^doc ([^ :]+): .+ => [^[:space:]].*$'
LIVE_RE='^live ([^ :]+): .+ => (gate-log \{.*"ts":"[^"]+".*"hook":"[^"]+".*\}|pending: [^[:space:]].*)$'
NONE_RE='^none: [^[:space:]]'
INVENTORY_RE='^([A-Z]{1,4}-?[0-9]{1,3}) ([a-z]+(-[a-z]+){0,4}): [^[:space:]].* => (fixed(: [^[:space:]].*)?|not-applicable: [^[:space:]].*)$'

# fenced <name> — the body of the one ```<name> block on stdin; prints nothing
# and returns 2 when there is none, 3 when there are several.
fenced() {
  awk -v open="^\`\`\`$1[[:space:]]*\$" '
    $0 ~ open { n++; inside = (n == 1); next }
    inside && /^```[[:space:]]*$/ { inside = 0; closed = 1; next }
    inside { print }
    END { if (n == 0 || !closed) exit 2; if (n > 1) exit 3 }'
}

# field <name> — the value of a column-0 field of a block on stdin: its inline
# part (when it is not a `|`/`>` marker), then each indented continuation line
# with its indent stripped. Returns 4 when the field appears twice, 5 when it
# is absent.
field() {
  awk -v name="$1" '
    function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }
    /^[A-Za-z_][A-Za-z0-9_]*:/ {
      key = $0; sub(/:.*/, "", key)
      cur = (key == name)
      if (cur) {
        seen++
        v = $0; sub(/^[^:]*:/, "", v); v = trim(v)
        if (v != "" && v !~ /^[|>][-+]?([[:space:]]+#.*)?$/) print v
      }
      next
    }
    cur && /^[[:space:]]/ { v = trim($0); if (v != "") print v; next }
    cur && /^$/ { next }
    { cur = 0 }
    END { if (seen > 1) exit 4; if (seen == 0) exit 5 }'
}

violations=()
refuse() { violations+=("$1"); }

# --- the handoff (trusted: the drain wrote it) ------------------------------

hrc=0
hblock="$(fenced handoff <"$_ccr_handoff")" || hrc=$?
case $hrc in
  0) ;;
  2) _ccr_stop "the handoff file holds no closed \`\`\`handoff block" ;;
  *) _ccr_stop "the handoff file holds more than one \`\`\`handoff block" ;;
esac

frc=0
round="$(field round <<<"$hblock")" || frc=$?
[ "$frc" -eq 0 ] || _ccr_stop "the handoff carries no single column-0 round: field"
round="${round%%#*}"; round="${round//[[:space:]]/}"
[[ $round =~ ^[1-9][0-9]{0,3}$ ]] || _ccr_stop "the handoff's round: is not a round number"

frc=0
fids_raw="$(field finding_ids <<<"$hblock")" || frc=$?
[ "$frc" -eq 0 ] || _ccr_stop "the handoff carries no single column-0 finding_ids: field"
fids_raw="${fids_raw%%#*}"
fids=()
if [[ ! $fids_raw =~ ^[[:space:]]*none[[:space:]]*$ ]]; then
  for t in $(tr ',[]' '   ' <<<"$fids_raw"); do
    [[ $t =~ $ID_RE ]] || _ccr_stop "the handoff's finding_ids holds '$t', not a finding id"
    for s in "${fids[@]+"${fids[@]}"}"; do
      [ "$s" != "$t" ] || _ccr_stop "the handoff's finding_ids lists '$t' twice"
    done
    fids+=("$t")
  done
fi

# The findings lines are `<id> <severity> <class>[ …] → <disposition>`
# (review-comment.jq); the breadcrumb line is not a finding.
frc=0
findings="$(field findings <<<"$hblock")" || frc=$?
[ "$frc" -eq 0 ] || [ "$frc" -eq 5 ] || _ccr_stop "the handoff carries findings: twice"
f_ids=() f_classes=()
while IFS= read -r l; do
  [ -n "$l" ] || continue
  case "$l" in breadcrumb:*) continue ;; esac
  read -r fid _sev fclass _rest <<<"$l"
  [[ $fid =~ $ID_RE ]] && [[ ${fclass:-} =~ $CLASS_RE ]] \
    || _ccr_stop "a findings line of the handoff is not '<id> <severity> <class> → <disposition>'"
  f_ids+=("$fid"); f_classes+=("$fclass")
done <<<"$findings"

if [ "$round" -eq 1 ]; then
  [ "${#fids[@]}" -eq 0 ] && [ "${#f_ids[@]}" -eq 0 ] \
    || _ccr_stop "round 1 is the first dispatch: its finding_ids must be none and it carries no findings"
else
  [ "${#fids[@]}" -gt 0 ] || _ccr_stop "round $round is a fix round, but its finding_ids is none"
  [ "$(printf '%s\n' "${fids[@]}" | LC_ALL=C sort)" = "$(printf '%s\n' "${f_ids[@]+"${f_ids[@]}"}" | LC_ALL=C sort)" ] \
    || _ccr_stop "the handoff's finding_ids and its findings lines name different findings"
fi

# class_of <id> — the class the handoff's findings line gave <id>.
class_of() {
  local i
  for i in "${!f_ids[@]}"; do
    [ "${f_ids[$i]}" != "$1" ] || { printf '%s' "${f_classes[$i]}"; return 0; }
  done
  return 1
}

# --- the report (untrusted: the writer wrote it) ----------------------------

report="$(cat)"
rrc=0
rblock="$(fenced completion-report <<<"$report")" || rrc=$?
case $rrc in
  0) ;;
  2) refuse "no closed \`\`\`completion-report block in the hand-back" ;;
  *) refuse "more than one \`\`\`completion-report block in the hand-back" ;;
esac

if [ "$rrc" -eq 0 ]; then
  # self_review ---------------------------------------------------------------
  src=0
  sr="$(field self_review <<<"$rblock")" || src=$?
  sr="${sr//→/=>}"
  case $src in
    0) [[ $sr =~ [^[:space:]] ]] || refuse "self_review is empty" ;;
    4) refuse "self_review appears twice" ;;
    *) refuse "self_review is missing" ;;
  esac

  n_entries=0 n_none=0
  test_paths=() live_paths=()
  if [ "$src" -eq 0 ]; then
    while IFS= read -r e; do
      [ -n "$e" ] || continue
      n_entries=$((n_entries + 1))
      if [[ $e =~ $PLACEHOLDER_RE ]]; then
        refuse "self_review entry holds a template placeholder: $e"
        continue
      fi
      if [[ $e =~ $TAG_RE ]]; then
        :
      elif [[ $e =~ $TAG_FORGED_RE ]]; then
        refuse "self_review reports a FORGED tag — fix or remove it before hand-back: $e"
      elif [[ $e =~ $TEST_FALSIFIED_RE ]]; then
        p="${BASH_REMATCH[1]}" rc="${BASH_REMATCH[3]}"
        if [ "$rc" -ge 1 ] && [ "$rc" -le 125 ]; then
          test_paths+=("$p")
        else
          refuse "self_review test entry's exit_on_base $rc is not a test failure (1-125): $e"
        fi
      elif [[ $e =~ $TEST_AWAITING_RE ]]; then
        test_paths+=("${BASH_REMATCH[1]}")
      elif [[ $e =~ $TEST_ANY_RE ]]; then
        refuse "self_review test entry names no falsifying run (a falsify.sh command and 'falsified, exit_on_base <n>'): $e"
      elif [[ $e =~ $DOC_RE ]]; then
        :
      elif [[ $e =~ $LIVE_RE ]]; then
        live_paths+=("${BASH_REMATCH[1]}")
      elif [[ $e =~ $NONE_RE ]]; then
        n_none=$((n_none + 1))
      else
        refuse "not a self_review entry (tag / test / doc / live / none): $e"
      fi
    done <<<"$sr"
    if [ "$n_none" -gt 0 ] && [ "$n_entries" -gt 1 ]; then
      refuse "self_review 'none:' is only valid as its one entry"
    fi
  fi

  # changed_files: every test file and hook file has its entry ----------------
  crc=0
  cf="$(field changed_files <<<"$rblock")" || crc=$?
  case $crc in
    0) ;;
    4) refuse "changed_files appears twice" ;;
    *) refuse "changed_files is missing" ;;
  esac
  if [ "$crc" -eq 0 ]; then
    for p in $(tr ',[]' '   ' <<<"$cf"); do
      [ "$p" != "-" ] || continue   # a YAML list mark
      b="${p##*/}"
      case "$b" in
        *.bats|*.test.*|*.spec.*|*_test.*|*_spec.*|test_*.*|*Test.*|*Tests.*|*Spec.*)
          hit=0
          for t in "${test_paths[@]+"${test_paths[@]}"}"; do [ "$t" != "$p" ] || hit=1; done
          [ "$hit" -eq 1 ] || refuse "changed test file $p has no self_review test entry with its falsifying run"
          ;;
      esac
      case "$p" in
        home/hooks/lib.sh) ;;
        home/hooks/*.sh|.claude/hooks/*.sh)
          hit=0
          for t in "${live_paths[@]+"${live_paths[@]}"}"; do [ "$t" != "$p" ] || hit=1; done
          [ "$hit" -eq 1 ] || refuse "changed hook $p has no self_review live entry (a gate-log denial, or pending: <why>)"
          ;;
      esac
    done
  fi

  # class_inventory, on a fix round -------------------------------------------
  if [ "$round" -ge 2 ]; then
    irc=0
    inv="$(field class_inventory <<<"$rblock")" || irc=$?
    inv="${inv//→/=>}"
    case $irc in
      0) ;;
      4) refuse "class_inventory appears twice" ;;
      *) refuse "class_inventory is missing on fix round $round" ;;
    esac
    covered=()
    if [ "$irc" -eq 0 ]; then
      while IFS= read -r e; do
        [ -n "$e" ] || continue
        if [[ $e =~ $PLACEHOLDER_RE ]]; then
          refuse "class_inventory entry holds a template placeholder: $e"
          continue
        fi
        if [[ $e =~ $INVENTORY_RE ]]; then
          iid="${BASH_REMATCH[1]}" icl="${BASH_REMATCH[2]}"
          if want="$(class_of "$iid")"; then
            if [ "$icl" = "$want" ]; then
              covered+=("$iid")
            else
              refuse "class_inventory gives $iid class '$icl'; the handoff dispatched it as '$want'"
            fi
          else
            refuse "class_inventory names $iid, which this round did not dispatch"
          fi
        else
          refuse "not a class_inventory entry ('<id> <class>: <instance> => fixed | not-applicable: <why>'): $e"
        fi
      done <<<"$inv"
    fi
    for fid in "${fids[@]}"; do
      hit=0
      for c in "${covered[@]+"${covered[@]}"}"; do [ "$c" != "$fid" ] || hit=1; done
      [ "$hit" -eq 1 ] || refuse "dispatched finding $fid has no class_inventory entry"
    done
  fi
fi

viol_json="$(printf '%s\n' "${violations[@]+"${violations[@]}"}" | jq -Rsc 'split("\n") | map(select(length > 0))')"
if [ "${#violations[@]}" -eq 0 ]; then
  jq -n --argjson round "$round" '{accepted: true, round: $round, violations: []}'
  echo "  drain[report]: accepted (round $round)" >&2
  exit 0
fi
jq -n --argjson round "$round" --argjson v "$viol_json" '{accepted: false, round: $round, violations: $v}'
echo "  drain[report]: REFUSED (round $round) — re-dispatch the writer:" >&2
for v in "${violations[@]}"; do echo "  drain[report]:   - $v" >&2; done
exit 3
