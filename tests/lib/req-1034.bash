#!/usr/bin/env bash
# tests/lib/req-1034.bash — AB#1099
# DEFERRED: AB#1084 (R14, CR-4)
# DEFERRED: AB#1107 (R1, R6, comment-inaccuracy, weak-annotations)
#
# The setup and helpers shared by the tests/requirements/req-1034-*.bats files,
# which were one req-1034.bats until AB#1099 split it by area (the DEFERRED line
# above was that file's, and covers the suite as a whole). Each of those files
# loads this one (load '../lib/req-1034'). A helper only one file uses is defined
# in that file instead, next to its tests.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
SKILL="${REPO_ROOT}/home/skills/onboard-project/SKILL.md"

# The posture section, flattened to one line so phrases may wrap across lines.
posture() {
  awk '/^###? .*[Gg]overnance profile/{f=1;next} f&&/^## /{exit} f' "$SKILL" | tr '\n' ' '
}

# PATTERN must appear in the posture section.
has() { posture | grep -qiE "$1"; }

# PATTERN must appear in the posture section with every run of spaces squeezed
# to one — so a step's OWN sentence can be matched across its line wrapping,
# rather than a phrase that happens to occur somewhere in the section.
sentence() { posture | tr -s ' ' | grep -qE "$1"; }

# row LEVEL RUNG — the ladder table has a row for that rung whose consequence
# column says something (at least 40 characters), not just a header.
row() {
  awk '/^###? .*[Gg]overnance profile/{f=1;next} f&&/^## /{exit} f' "$SKILL" \
    | grep -qE "^\| \*\*$1\*\* \| \`$2\` \| [^|]{40,} \|\$"
}

# ===========================================================================
# BEHAVIOUR — scripts/onboard/record.sh against a throwaway target repository.
#
# The first tests of req-1034-rungs.bats read the skill's prose. The rest of the
# req-1034-*.bats tests drive the script that is the ONE writer of the record
# (.claude/onboarding.json, schema onboarding/v1), in the order the skill
# prescribes — check, declare, record —
# and assert what an Operator can observe: the posture the RESOLVER reports for
# the declaration, the rung recorded, who chose it, when, what `show` reports,
# and that a refused choice leaves the record and the declaration byte for byte
# as they were.
#
# The script never writes gate.json; the declare step here (declare_posture)
# writes exactly what the skill's "Declare the chosen rung" step prescribes:
# nothing for ungated, the template for adopting, the template with that
# profile and the `landing` override for a higher rung.
#
# HERMETIC: target repos live under BATS_TEST_TMPDIR; HOME and git's global and
# system config are pointed away, so the operator's identity never leaks in.
# ===========================================================================

RECORD_SH="${REPO_ROOT}/scripts/onboard/record.sh"
RESOLVER_SH="${REPO_ROOT}/scripts/governance-profile.sh"
TEMPLATE="${REPO_ROOT}/templates/gate.json.example"
SEAM_GATE='Onboarding record is well-formed (.claude/onboarding.json, REQ-1034)'
SEAM_HEADER="echo \"== ${SEAM_GATE} ==\""
SEAM_END='[ "$obr_fail" -eq 0 ] || fail=1'

setup() {
  export HOME="${BATS_TEST_TMPDIR}/home"
  mkdir -p "$HOME"
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
  # The edit gate's one-writer rule reads these; none may leak in from the
  # session running the tests.
  unset RUNNER_ID CLAUDE_SESSION_ID CLAUDE_CONFIG_DIR CLAUDE_GATE_OVERRIDE
  TARGET="${BATS_TEST_TMPDIR}/target"
}

# mk_target [NAME] — a git repo at $TARGET whose local user.name is NAME
# (default "Ola Operator"); NAME="" leaves it unset.
mk_target() {
  mkdir -p "$TARGET"
  # A repository already there (a reftable one the test made) is not initialised
  # again: a plain `git init` over it fails on newer git (R16).
  [ -e "$TARGET/.git" ] || git -C "$TARGET" init -q
  if [ "${1-Ola Operator}" != "" ]; then git -C "$TARGET" config user.name "${1-Ola Operator}"; fi
}

# put_gate JSON — write the target's .claude/gate.json.
put_gate() {
  mkdir -p "$TARGET/.claude"
  printf '%s\n' "$1" >"$TARGET/.claude/gate.json"
}

# put_record RUNG — a hand-written, valid record that names RUNG: the Given
# "a project with a recorded rung", with no declaration behind it.
put_record() {
  mkdir -p "$TARGET/.claude"
  printf '{"schema":"onboarding/v1","harness_release":"v1","governance":{"rung":"%s","chosen_by":"Ola Operator","chosen_at":"2026-01-02T03:04:05Z"},"legacy":[]}' "$1" \
    >"$TARGET/.claude/onboarding.json"
}

# declare_posture RUNG — what the skill's "Declare the chosen rung" step writes.
declare_posture() {
  case "$1" in
    ungated) rm -f "$TARGET/.claude/gate.json" ;;
    adopting) mkdir -p "$TARGET/.claude"; cp "$TEMPLATE" "$TARGET/.claude/gate.json" ;;
    *) mkdir -p "$TARGET/.claude"
       jq --arg r "$1" '.governance = $r | .dials = {"landing": "pr-ci"}' "$TEMPLATE" >"$TARGET/.claude/gate.json" ;;
  esac
}

# mark — the work-item marker a tracked edit carries.
mark() {
  mkdir -p "$TARGET/.claude"
  printf '%s\n' '{"id":"AB#1","title":"t","branch":"b"}' >"$TARGET/.claude/wi-context.json"
}

# commit_all — commit the target's tree (so its gate.json is at HEAD).
commit_all() {
  git -C "$TARGET" add -A
  git -C "$TARGET" -c user.email=o@example.invalid -c commit.gpgsign=false commit -qm c
}

rec() { run bash "$RECORD_SH" "$@"; }
rec_file() { printf '%s/.claude/onboarding.json' "$TARGET"; }

# mk_bash_spy — a `bash` on PATH that records, for every run of the governance
# resolver, the startup-relevant variables the resolver was handed (SPY_LOG, one
# line per run), then runs the real bash. It makes "the resolver ran" and "this
# is what it was given" observable without a process listing (ps is not always
# there). The paths are baked in: the resolver's environment is `env -i`.
mk_bash_spy() {
  SPY_BIN="${BATS_TEST_TMPDIR}/spy-bin"
  SPY_LOG="${BATS_TEST_TMPDIR}/spy.log"
  mkdir -p "$SPY_BIN"
  : >"$SPY_LOG"
  {
    printf '#!/bin/sh\n'
    printf 'case "$*" in *governance-profile*)\n'
    printf '  env | grep -E "^(HOME|BASH_ENV|ENV|SHELLOPTS|BASHOPTS)=" | sort | tr "\\n" " " >>"%s"; echo >>"%s" ;;\n' "$SPY_LOG" "$SPY_LOG"
    printf 'esac\n'
    printf 'exec "%s" "$@"\n' "$(command -v bash)"
  } >"$SPY_BIN/bash"
  chmod +x "$SPY_BIN/bash"
}

# run_bounded SECONDS COMMAND... — `run`, but a command still running after
# SECONDS is killed (status 137), so a hang is a failed test, not a stuck suite.
# (No `timeout` on macOS.) The command runs in a process group of its own and the
# whole group is killed: a hung record.sh is a subshell spinning in a loop, and
# killing only its parent leaves it running (and bats waiting for it). The
# command gets no stdin and none of bats's descriptors. The watcher polls, so it
# is gone a second after the command is.
run_bounded() {
  local secs="$1" pid wd out="${BATS_TEST_TMPDIR}/bounded.out"; shift
  set -m
  ( exec "$@" >"$out" 2>&1 </dev/null 3>&- ) &
  pid=$!
  set +m
  ( i=0; while [ "$i" -lt "$secs" ] && kill -0 "$pid" 2>/dev/null; do sleep 1; i=$((i+1)); done
    kill -9 -- "-$pid" 2>/dev/null || kill -9 "$pid" 2>/dev/null ) >/dev/null 2>&1 3>&- &
  wd=$!
  status=0; wait "$pid" || status=$?
  wait "$wd" 2>/dev/null || true
  output="$(cat "$out")"
}
posture_of() { bash "$RESOLVER_SH" --repo "$TARGET" | jq -c "$1"; }
inode() { ls -i "$1" | awk '{print $1}'; }

# snapshot — a digest of the record and gate.json (or their absence).
snapshot() {
  local f
  for f in "$TARGET/.claude/onboarding.json" "$TARGET/.claude/gate.json"; do
    if [ -e "$f" ]; then cksum <"$f"; else echo absent; fi
  done
}

# rung_is RUNG — the record names RUNG, the target's git user, and a UTC time
# between $T0 and $T1 (set by `choose` around the set-rung).
rung_is() {
  local f at; f="$(rec_file)"
  [ "$(jq -r '.schema' "$f")" = "onboarding/v1" ] || return 1
  [ "$(jq -r '.governance.rung' "$f")" = "$1" ] || return 1
  [ "$(jq -r '.governance.chosen_by' "$f")" = "Ola Operator" ] || return 1
  at="$(jq -r '.governance.chosen_at' "$f")"
  [[ "$at" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || return 1
  [[ ! "$at" < "$T0" ]] && [[ ! "$at" > "$T1" ]]
}

choose() {
  T0="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  rec set-rung --repo "$TARGET" --rung "$1"
  T1="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}

# onboard RUNG — the skill's order: check, declare, record. Leaves set-rung's
# status and output. A gated rung's declaration protects the record, so — as
# the skill says — the onboarding's work-item marker is written first (and
# removed afterwards, when this helper wrote it).
onboard() {
  local made=0
  if [ "$1" != ungated ] && [ ! -e "$TARGET/.claude/wi-context.json" ]; then mark; made=1; fi
  rec check --repo "$TARGET" --rung "$1"
  if [ "$status" -ne 0 ]; then
    echo "check $1: exit $status: $output" >&2
    [ "$made" -eq 0 ] || rm -f "$TARGET/.claude/wi-context.json"
    return 1
  fi
  declare_posture "$1"
  choose "$1"
  [ "$made" -eq 0 ] || rm -f "$TARGET/.claude/wi-context.json"
}

# ---------------------------------------------------------------------------
# Helpers of the later review rounds that more than one req-1034-*.bats file
# uses, in the order req-1034.bats defined them. Each round's own header
# comment stays in the file that holds its tests.
# ---------------------------------------------------------------------------

# bad_record NAME BODY WHY — a malformed record is refused by validate, show and
# set-rung alike, named in the diagnostic, and never overwritten; the diagnostic
# points at restoring it, never at deleting it.
bad_record() {
  mk_target
  mkdir -p "$TARGET/.claude"
  printf '%s' "$2" >"$(rec_file)"
  local before; before="$(cksum <"$(rec_file)")"
  rec validate --repo "$TARGET"
  [ "$status" -eq 1 ] || { echo "validate of $1: status $status: $output" >&2; return 1; }
  grep -qF "$3" <<<"$output" || { echo "validate of $1: want '$3' in: $output" >&2; return 1; }
  rec show --repo "$TARGET"
  [ "$status" -eq 1 ]
  rec set-rung --repo "$TARGET" --rung regulated
  [ "$status" -eq 1 ]
  grep -qF 'never overwritten' <<<"$output"
  grep -qF 'Restore it from version control' <<<"$output"
  ! grep -qiE 'or remove it|remove the record' <<<"$output" || return 1
  [ "$(cksum <"$(rec_file)")" = "$before" ]
}

obr_seam_build() {
  {
    printf '%s\n' 'set -uo pipefail' 'fail=0'
    CS_H="$SEAM_HEADER" CS_E="$SEAM_END" \
      awk '$0 == ENVIRON["CS_H"] { on = 1 } on { print } on && $0 == ENVIRON["CS_E"] { on = 0 }' \
      "${REPO_ROOT}/scripts/validate-config.sh"
    # shellcheck disable=SC2016  # expanded by the seam, not here
    printf '%s\n' 'echo "verdict: fail=$fail"'
  } >"${BATS_TEST_TMPDIR}/obr-seam.sh"
  grep -qxF "$SEAM_HEADER" "${BATS_TEST_TMPDIR}/obr-seam.sh" \
    && grep -qxF "$SEAM_END" "${BATS_TEST_TMPDIR}/obr-seam.sh" \
    || { echo "the onboarding-record section was not found in validate-config.sh" >&2; return 1; }
}

obr_fixture() {
  FX="${BATS_TEST_TMPDIR}/fx"
  rm -rf "$FX"
  mkdir -p "$FX/scripts/onboard" "$FX/scripts/feedback" "$FX/home/hooks" "$FX/templates" "$FX/.claude"
  cp "$RECORD_SH" "$FX/scripts/onboard/record.sh"
  cp "${REPO_ROOT}/scripts/feedback/text.jq" "$FX/scripts/feedback/text.jq"
  cp "$RESOLVER_SH" "$FX/scripts/governance-profile.sh"
  cp "${REPO_ROOT}/home/hooks/lib.sh" "$FX/home/hooks/lib.sh"
  cp "${REPO_ROOT}/home/hooks/gate-tracked-edit.sh" "$FX/home/hooks/gate-tracked-edit.sh"
  cp "${REPO_ROOT}/templates/gate.json.example" "$FX/templates/gate.json.example"
}

# obr_run — run the cut-out section in the fixture; sets status and output.
obr_run() {
  obr_seam_build || return 1
  cd "$FX" || return 1
  run bash "${BATS_TEST_TMPDIR}/obr-seam.sh"
  cd "$BATS_TEST_DIRNAME" || return 1
}

# committed_governed — a target whose governed gate.json (protecting the
# record) and governed record are both committed, with no marker left behind.
committed_governed() {
  mk_target
  onboard governed
  [ "$status" -eq 0 ] || return 1
  commit_all
}

DOCS="${REPO_ROOT}/docs/governance-profile.md"

# gate_log_writable — whether a process here may write a gate evidence log
# under $HOME. A sandbox can forbid that file name outright (this harness's own
# does), and then the log assertions cannot run; everywhere else they do.
gate_log_writable() {
  mkdir -p "$HOME/.claude" && { : >>"$HOME/.claude/gate-log.jsonl"; } 2>/dev/null
}

# assert_lowering_refused — the Given of AB#1068 (set up by each test): the committed governed rung is
# on a branch of the project, HEAD is then moved off it, and the work tree
# carries the lowered declaration with the record deleted. The work-item marker
# is present, so the edit gate is no obstacle: only the floor can refuse.
assert_lowering_refused() {
  local before posture; before="$(snapshot)"
  posture="$(bash "$RESOLVER_SH" --repo "$TARGET" | jq -S -c 'del(.gate_file)')"
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  grep -q 'Demotion and promotion' <<<"$output"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  [ "$(snapshot)" = "$before" ]
  [ ! -e "$(rec_file)" ]
  [ "$(bash "$RESOLVER_SH" --repo "$TARGET" | jq -S -c 'del(.gate_file)')" = "$posture" ]
}

# floor_history — one branch: a README commit, then the governed onboarding
# committed on top of it (GOV). The branch is BRANCH.
floor_history() {
  mk_target
  : >"$TARGET/README"
  commit_all
  onboard governed
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  commit_all
  GOV="$(git -C "$TARGET" rev-parse HEAD)"
  BRANCH="$(git -C "$TARGET" symbolic-ref --short HEAD)"
}

# lowered_in_tree — the work tree carries the lowered declaration, no record, and the marker.
lowered_in_tree() {
  declare_posture adopting
  rm -f "$(rec_file)"
  mark
}

# assert_refused_exit CODE — check and set-rung both exit CODE and write nothing.
assert_refused_exit() {
  local before; before="$(snapshot)"
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq "$1" ] || { echo "check exited $status: $output" >&2; return 1; }
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq "$1" ] || { echo "set-rung exited $status: $output" >&2; return 1; }
  [ "$(snapshot)" = "$before" ]
  [ ! -e "$(rec_file)" ]
}

# git_calls_of_check — the number of git processes one `check` starts, counted
# by a wrapper first on PATH.
git_calls_of_check() {
  local real bin="${BATS_TEST_TMPDIR}/gitbin"
  real="$(command -v git)"
  mkdir -p "$bin"
  : >"${BATS_TEST_TMPDIR}/gitcalls"
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s"\nexec "%s" "$@"\n' "${BATS_TEST_TMPDIR}/gitcalls" "$real" >"$bin/git"
  chmod +x "$bin/git"
  PATH="$bin:$PATH" run bash "$RECORD_SH" check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ] || { echo "check exited $status: $output" >&2; return 1; }
  wc -l <"${BATS_TEST_TMPDIR}/gitcalls" | tr -d ' '
}

FEEDBACK_DIR="${REPO_ROOT}/scripts/feedback"

# cp_utf8 HEX — that code point, as UTF-8.
cp_utf8() { jq -nj --argjson c "$((16#$1))" '[$c] | implode'; }

# record_hiding NAME — a record whose chosen_by is NAME, at $TARGET.
record_hiding() {
  mkdir -p "$TARGET/.claude"
  jq -n --arg n "$1" '{schema:"onboarding/v1",harness_release:"v1",legacy:[],governance:{rung:"adopting",chosen_by:$n,chosen_at:"2026-01-02T03:04:05Z"}}' >"$(rec_file)"
}

fx_rec() { run bash "$FX/scripts/onboard/record.sh" "$@"; }

# spec_log — the gate evidence log of the test's HOME.
spec_log() { printf '%s/.claude/gate-log.jsonl' "$HOME"; }

# spec_log_needed — the evidence-log tests need a writable log; where it cannot
# be written they FAIL, naming why, rather than skip.
spec_log_needed() {
  gate_log_writable || { echo "the gate evidence log under \$HOME cannot be written here (a sandbox?) — run these outside it" >&2; return 1; }
}

# gate_fixture STUB_BODY — a copy of the harness at $FX whose edit gate is a
# stub running STUB_BODY (the real hook library stays); sets FXREC.
gate_fixture() {
  FX="${BATS_TEST_TMPDIR}/fx-gate"
  rm -rf "$FX"
  mkdir -p "$FX/scripts/onboard" "$FX/home/hooks"
  cp -R "${REPO_ROOT}/scripts/feedback" "$FX/scripts/feedback"
  cp "$RECORD_SH" "$FX/scripts/onboard/record.sh"
  cp "$RESOLVER_SH" "$FX/scripts/governance-profile.sh"
  cp "${REPO_ROOT}/home/hooks/lib.sh" "$FX/home/hooks/lib.sh"
  { printf '#!/usr/bin/env bash\n'; printf '%s\n' "$1"; } >"$FX/home/hooks/gate-tracked-edit.sh"
  FXREC="$FX/scripts/onboard/record.sh"
}
