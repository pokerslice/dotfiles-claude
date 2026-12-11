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
# AB#984 at its 2026-11-11 triage).
#
# Process step (orchestrator-checked): SKILL.md § 2c tells the orchestrator to
# run the HARNESS checkout's copy on every writer hand-back and to re-dispatch
# the round on exit 3. Nothing forces that step to run, and no later step
# reads its result: this script judges a report it is given, it does not stop
# a report it is never given.
#
# The tag below makes scripts/validate-config.sh's REQ-543 meta-check discover
# this script as the gate script:check-completion-report, which then needs a
# row in tests/gate-falsification.manifest.
# @enforcement-gate
#
# ---------------------------------------------------------------------------
# I/O
# ---------------------------------------------------------------------------
#   check-completion-report.sh --handoff FILE --changed-files FILE --round N \
#     < hand-back
#
#   stdin            the writer's hand-back: text holding exactly one
#                    ```completion-report``` fenced block.
#   --handoff        the ```handoff``` block the drain dispatched for this
#                    round (a file holding it). Only its column-0 `round:`,
#                    `finding_ids:`, `findings:` and `spec_pass:` fields are
#                    read; every untrusted part of a handoff is indented inside
#                    a frame, so it cannot pass for one of them.
#   --changed-files  the files the change touches, AS GIT LISTS THEM: one
#                    repo-relative path per line, from
#                    `git diff --name-only --no-renames --diff-filter=d
#                    <base> <head>` (SKILL.md § 2c: base from the item's § 2b
#                    record, head the item branch's commit, so the whole
#                    item's committed change). This list, not the
#                    report's own `changed_files`, decides which test files and
#                    hooks need an entry (change-flow.md takes the file list
#                    "from git, never from the completion report's
#                    changed_files" for the same reason): the writer's text is
#                    not trusted to name its own obligations. The report's
#                    `changed_files` is not read at all. A line that is not a
#                    bare repo-relative path ([A-Za-z0-9._@+-], `/` between
#                    segments; no leading `/` or `./`, no `.`/`..` segment, no
#                    empty segment) is a STOP (65), never skipped: a path git
#                    printed in quotes, or with a space, cannot be judged.
#   --round          the dispatch round the drain sent (1 for the first
#                    dispatch); the handoff's `round:` must equal it.
#
# stdout: the finding, as JSON — {accepted, round, violations: [..]}.
# stderr: the operator-facing summary.
#
# Exit codes:
#   0   accepted
#   3   refused: the report breaks a rule below — re-dispatch the writer
#   64  usage error (a missing argument, a --round that is not a number)
#   65  cannot judge (fail closed): jq missing or not runnable with
#       HOME=/dev/null, home/hooks/jq-neutral.sh missing, the handoff or the
#       changed-files list unreadable or not the shape above (no single round,
#       a round other than --round, finding_ids that disagree with the
#       findings lines, a fix round with no ids, a changed-files line that is
#       not a bare path) — the drain's own input is wrong, so this is a STOP,
#       never "accepted"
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
#   live <hook file>: <rule> => gate-log {"ts":"…","event":"deny","hook":"…","reason":"…"}
#   live <hook file>: <rule> => pending: <why>
#   none: <why>                       (only as the one entry)
# A FORGED verdict is refused (a forged trace is fixed before hand-back, never
# reported), as is any `<placeholder>` copied from the template.
#
# `awaiting binding <n>` is accepted only when the handoff's spec_pass carries
# the trusted line `<n> red` or `<n> pre-satisfied` and its framed line for
# test <n> names the same file; with spec_pass `n/a` or absent it is refused.
#
# A `live … => gate-log` entry's object must be exactly the four fields ts,
# event, hook and reason: event "deny" (a fault, an ask or an override is not
# a live-fire denial), hook the changed hook's own name (its file name without
# .sh), ts an ISO-8601 UTC second (YYYY-MM-DDTHH:MM:SSZ), reason a string. A
# gate-log line's project, path and detail fields can hold a credential
# (docs/security.md § Gate-decision logging), so they are refused.
#
# A refusal never quotes the report, on stdout or stderr: any report line can
# hold a pasted gate-log object or a secret, and a refusal travels on to the
# next writer. It cites the line by position — `self_review line <n>` or
# `class_inventory line <n>`, the n-th non-blank line of that field, its
# inline value counted — with a fixed description. The only names a violation
# carries come from the drain's own inputs: a path from the git list, a
# finding id or class from the handoff, the round.
#
# The git list (--changed-files) — every TEST file in it needs at least one
# `test <file>:` entry naming that exact path; every Claude Code HOOK file in
# it needs a `live <file>:` entry naming that exact path.
#   test file  basename *.bats, *.test.*, *.spec.*, *_test.*, *_spec.*,
#              test_*.*, *Test.*, *Tests.*, *Spec.*
#   hook file  home/hooks/*.sh (lib.sh excepted, a library) or .claude/hooks/*.sh
#
# class_inventory — checked when the handoff's `round:` is 2 or more (a fix
# round; the first writer dispatch is round 1, SKILL.md § 2c). Every line:
#   <finding id> <class>: <instance> => fixed[: <how>] | not-applicable: <why>
# Every id in `finding_ids` has at least one line, with the class the
# handoff's `findings` line gave it; a line for an id not dispatched is
# refused.
#
# ---------------------------------------------------------------------------
# WHAT THIS DOES NOT CHECK (unenforced: nothing checks these)
# ---------------------------------------------------------------------------
# It reads the report and the git file list, not the diff's content: it cannot
# see a `@verifies` tag the diff added that the report leaves out, or a docs
# claim it leaves out. It does not re-run a falsify.sh command, so a `test`
# entry's run may never have happened. It does not open the gate log, so a
# `live` entry's line may be made up; and the gate log is no proof even when
# opened: docs/security.md says it is on the sandbox allowWrite list and not
# tamper-proof, so a sandboxed writer can append a matching line. No reviewer
# step checks any of these either: reviewer.md and SKILL.md § 2e give the
# reviewer no self_review to compare (§ 2e step 4's annotation audit lists the
# diff's tags on its own and never reads self_review). A `live … => pending`
# entry is accepted as it stands and is never escalated: nothing later asks
# for the live-fire it defers. Whether an inventory names EVERY instance of
# its class is a judgement no shape check makes.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "check-completion-report.sh requires bash" >&2
  exit 64
fi

set -euo pipefail
set -f  # nothing here globs; word-split lists must not expand a '*' in a path

_ccr_usage() {
  echo "usage: check-completion-report.sh --handoff FILE --changed-files FILE --round N < hand-back" >&2
  exit 64
}
_ccr_stop() {
  echo "  drain[report]: CANNOT JUDGE — $1" >&2
  echo "  drain[report]: this is NOT 'accepted' — fix the drain's input and re-run" >&2
  exit 65
}

_ccr_handoff="" _ccr_changed="" _ccr_round=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --handoff) [ "$#" -ge 2 ] || _ccr_usage; _ccr_handoff="$2"; shift 2 ;;
    --changed-files) [ "$#" -ge 2 ] || _ccr_usage; _ccr_changed="$2"; shift 2 ;;
    --round) [ "$#" -ge 2 ] || _ccr_usage; _ccr_round="$2"; shift 2 ;;
    -h|--help) _ccr_usage ;;
    *) echo "check-completion-report.sh: unknown argument '$1'" >&2; _ccr_usage ;;
  esac
done
[ -n "$_ccr_handoff" ] && [ -n "$_ccr_changed" ] && [ -n "$_ccr_round" ] || _ccr_usage
if [[ ! $_ccr_round =~ ^[1-9][0-9]{0,3}$ ]]; then
  echo "check-completion-report.sh: --round is not a round number" >&2
  _ccr_usage
fi

# Every jq here runs without the user's ~/.jq (AB#1054): see home/hooks/jq-neutral.sh.
# Unlike the `[ ! -f P ] || . P` guard of the other drain scripts, a missing
# file is a STOP here, not a run on the bare jq: a ~/.jq could otherwise turn a
# refusal into "accepted", and this script fails closed on what it cannot judge.
[ -f "$(dirname -- "${BASH_SOURCE[0]}")/../../home/hooks/jq-neutral.sh" ] \
  || _ccr_stop "home/hooks/jq-neutral.sh is missing, so jq cannot run without the user's ~/.jq"
# shellcheck source=/dev/null
. "$(dirname -- "${BASH_SOURCE[0]}")/../../home/hooks/jq-neutral.sh"
[ "$(type -t jq)" = function ] || _ccr_stop "home/hooks/jq-neutral.sh did not define the neutral jq"
# "Installed" is the neutral jq RUNNING, after the source (AB#1054).
{ type -P jq >/dev/null 2>&1 && jq -n true >/dev/null 2>&1; } || _ccr_stop "jq is required"
[ -f "$_ccr_handoff" ] && [ -r "$_ccr_handoff" ] || _ccr_stop "the handoff '$_ccr_handoff' is not a readable file"
[ -f "$_ccr_changed" ] && [ -r "$_ccr_changed" ] || _ccr_stop "the changed-files list '$_ccr_changed' is not a readable file"

ID_RE='^[A-Z]{1,4}-?[0-9]{1,3}$'        # review-comment.jq's ID
CLASS_RE='^[a-z]+(-[a-z]+){0,4}$'       # review-comment.jq's CLASS
# A bare repo-relative path, as `git diff --name-only` prints a plain one.
PATH_RE='^[A-Za-z0-9._@+-]+(/[A-Za-z0-9._@+-]+)*$'
DOTSEG_RE='(^|/)\.\.?(/|$)'
# spec_pass lines: the trusted `<n> red|pre-satisfied`, and the framed
# `| <n> <file>: <name>` (handoff.md; SKILL.md § 2c's second block).
SP_VERDICT_RE='^([1-9][0-9]{0,3}) (red|pre-satisfied)$'
SP_NAME_RE='^[|] ([1-9][0-9]{0,3}) ([^ :]+): '

# The entry shapes (THE RULES, above). Held in single-quoted variables so the
# shell passes each to the regex engine exactly as written.
PLACEHOLDER_RE='<[A-Za-z][^<>]*>'
TAG_RE='^tag ([^ :]+): .+ => REQ-[0-9]{1,18} (GENUINE|WEAK)$'
TAG_FORGED_RE='^tag .* FORGED$'
TEST_FALSIFIED_RE='^test ([^ :]+): .+ => (.*falsify\.sh.*) => falsified, exit_on_base ([0-9]{1,3})$'
TEST_AWAITING_RE='^test ([^ :]+): .+ => awaiting binding ([1-9][0-9]{0,3})$'
TEST_ANY_RE='^test '
DOC_RE='^doc ([^ :]+): .+ => [^[:space:]].*$'
LIVE_ANY_RE='^live '
LIVE_PATH_RE='^live ([^ :]+): '
LIVE_GATELOG_RE='^live ([^ :]+): .+ => gate-log (\{.*\})$'
LIVE_PENDING_RE='^live ([^ :]+): .+ => pending: [^[:space:]].*$'
NONE_RE='^none: [^[:space:]]'
INVENTORY_RE='^([A-Z]{1,4}-?[0-9]{1,3}) ([a-z]+(-[a-z]+){0,4}): [^[:space:]].* => (fixed(: [^[:space:]].*)?|not-applicable: [^[:space:]].*)$'

# A live entry's gate-log object, judged against the hook it names: "ok", or
# what is wrong with it. Exactly ts/event/hook/reason, so a pasted line cannot
# carry project, path or detail (docs/security.md: detail can hold a credential).
# shellcheck disable=SC2016  # a jq program: its $o and $hook are jq's
JQ_LIVE='(try fromjson catch null) as $o
  | if ($o | type) != "object" then "is not one JSON object"
    elif ($o | keys) != ["event", "hook", "reason", "ts"]
      then "is not exactly the fields ts, event, hook and reason (paste only those: project, path and detail can hold a credential)"
    elif $o.event != "deny" then "is not a deny event (a fault, ask or override is not a live-fire denial)"
    elif $o.hook != $hook then "is not an entry of the hook that line names"
    elif ($o.ts | type) != "string" then "has no well-formed ts (YYYY-MM-DDTHH:MM:SSZ)"
    elif ($o.ts | test("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z") | not)
      then "has no well-formed ts (YYYY-MM-DDTHH:MM:SSZ)"
    elif ($o.reason | type) != "string" then "has a reason that is not a string"
    else "ok" end'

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

# is_path <s> — a bare repo-relative path.
is_path() { [[ $1 =~ $PATH_RE ]] && [[ ! $1 =~ $DOTSEG_RE ]]; }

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
[ "$round" -eq "$_ccr_round" ] \
  || _ccr_stop "the handoff's round: $round is not the dispatch round $_ccr_round (--round)"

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

# spec_pass: which spec-pass test numbers exist, and the file each names. A
# handoff with spec_pass `n/a` or none has neither, so no test is awaiting
# binding.
frc=0
spec_pass="$(field spec_pass <<<"$hblock")" || frc=$?
[ "$frc" -eq 0 ] || [ "$frc" -eq 5 ] || _ccr_stop "the handoff carries spec_pass: twice"
sp_nums=() sp_files=()
while IFS= read -r l; do
  if [[ $l =~ $SP_VERDICT_RE ]]; then
    sp_nums+=("${BASH_REMATCH[1]}")
  elif [[ $l =~ $SP_NAME_RE ]]; then
    sp_files+=("${BASH_REMATCH[1]} ${BASH_REMATCH[2]}")
  fi
done <<<"$spec_pass"

# spec_test <n> <file> — is <n> a spec-pass test of this item, in <file>?
spec_test() {
  local x hit=0
  for x in "${sp_nums[@]+"${sp_nums[@]}"}"; do [ "$x" != "$1" ] || hit=1; done
  [ "$hit" -eq 1 ] || return 1
  for x in "${sp_files[@]+"${sp_files[@]}"}"; do [ "$x" != "$1 $2" ] || return 0; done
  return 1
}

# class_of <id> — the class the handoff's findings line gave <id>.
class_of() {
  local i
  for i in "${!f_ids[@]}"; do
    [ "${f_ids[$i]}" != "$1" ] || { printf '%s' "${f_classes[$i]}"; return 0; }
  done
  return 1
}

# --- the changed files (trusted: git listed them, the drain wrote the file) --

changed=()
ln=0
while IFS= read -r p || [ -n "$p" ]; do
  ln=$((ln + 1))
  [ -n "$p" ] || continue
  is_path "$p" || _ccr_stop "line $ln of the changed-files list is not a bare repo-relative path (git quotes a path it cannot print plainly; such a path cannot be judged)"
  changed+=("$p")
done <"$_ccr_changed"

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
      # Every refusal below names the line by its position, never by its text.
      at="self_review line $n_entries"
      if [[ $e =~ $LIVE_ANY_RE ]]; then
        lp="" what="$at (a live entry)"
        if [[ $e =~ $LIVE_PATH_RE ]]; then
          c="${BASH_REMATCH[1]}"   # is_path's own match resets BASH_REMATCH
          if is_path "$c"; then lp="$c"; fi
        fi
        if [ -z "$lp" ]; then
          refuse "$what names no bare repo-relative hook file"
        elif [[ $e =~ $LIVE_GATELOG_RE ]]; then
          h="${lp##*/}"; h="${h%.sh}"
          verdict="$(printf '%s\n' "${BASH_REMATCH[2]}" | jq -Rr --arg hook "$h" "$JQ_LIVE")" || verdict="could not be read"
          if [ "$verdict" = ok ]; then
            live_paths+=("$lp")
          else
            refuse "$what: its gate-log object ${verdict:-could not be read}"
          fi
        elif [[ $e =~ $PLACEHOLDER_RE ]]; then
          refuse "$what holds a template placeholder"
        elif [[ $e =~ $LIVE_PENDING_RE ]]; then
          live_paths+=("$lp")
        else
          refuse "$what is neither '=> gate-log {ts, event, hook, reason}' nor '=> pending: <why>'"
        fi
        continue
      fi
      if [[ $e =~ $PLACEHOLDER_RE ]]; then
        refuse "$at holds a template placeholder"
        continue
      fi
      if [[ $e =~ $TAG_RE ]]; then
        :
      elif [[ $e =~ $TAG_FORGED_RE ]]; then
        refuse "$at reports a FORGED tag — fix or remove it before hand-back"
      elif [[ $e =~ $TEST_FALSIFIED_RE ]]; then
        p="${BASH_REMATCH[1]}" rc="${BASH_REMATCH[3]}"
        if [ "$rc" -ge 1 ] && [ "$rc" -le 125 ]; then
          test_paths+=("$p")
        else
          refuse "$at is a test entry whose exit_on_base is not a test failure (1-125)"
        fi
      elif [[ $e =~ $TEST_AWAITING_RE ]]; then
        p="${BASH_REMATCH[1]}" n="${BASH_REMATCH[2]}"
        if spec_test "$n" "$p"; then
          test_paths+=("$p")
        else
          refuse "$at is awaiting binding a test number the handoff's spec_pass does not carry for that file"
        fi
      elif [[ $e =~ $TEST_ANY_RE ]]; then
        refuse "$at is a test entry that names no falsifying run (a falsify.sh command and 'falsified, exit_on_base <n>')"
      elif [[ $e =~ $DOC_RE ]]; then
        :
      elif [[ $e =~ $NONE_RE ]]; then
        n_none=$((n_none + 1))
      else
        refuse "$at is not a self_review entry (tag / test / doc / live / none)"
      fi
    done <<<"$sr"
    if [ "$n_none" -gt 0 ] && [ "$n_entries" -gt 1 ]; then
      refuse "self_review 'none:' is only valid as its one entry"
    fi
  fi

  # the git list: every test file and hook file has its entry -----------------
  for p in "${changed[@]+"${changed[@]}"}"; do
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
        [ "$hit" -eq 1 ] || refuse "changed hook $p has no self_review live entry (a gate-log deny line of that hook, or pending: <why>)"
        ;;
    esac
  done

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
    covered=() n_inv=0
    if [ "$irc" -eq 0 ]; then
      while IFS= read -r e; do
        [ -n "$e" ] || continue
        n_inv=$((n_inv + 1))
        at="class_inventory line $n_inv"
        if [[ $e =~ $PLACEHOLDER_RE ]]; then
          refuse "$at holds a template placeholder"
          continue
        fi
        if [[ $e =~ $INVENTORY_RE ]]; then
          iid="${BASH_REMATCH[1]}" icl="${BASH_REMATCH[2]}"
          if want="$(class_of "$iid")"; then
            if [ "$icl" = "$want" ]; then
              covered+=("$iid")
            else
              refuse "$at gives $iid a class other than the one the handoff dispatched it as, '$want'"
            fi
          else
            refuse "$at names a finding this round did not dispatch"
          fi
        else
          refuse "$at is not a class_inventory entry ('<id> <class>: <instance> => fixed | not-applicable: <why>')"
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
