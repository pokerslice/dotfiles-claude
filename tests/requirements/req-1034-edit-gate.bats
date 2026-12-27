#!/usr/bin/env bats
#
# AB#1055: how record.sh uses the edit gate (REQ-478) and the gate evidence
# log (REQ-479), and reads only the gate's explicit verdict.
#
# One of the tests/requirements/req-1034-*.bats files (AB#1099 split the one
# req-1034.bats by area so the bar's --jobs pool runs them in parallel). The
# setup, the target-repository helpers and every helper more than one file uses
# are in tests/lib/req-1034.bash.

load '../lib/req-1034'

# ---------------------------------------------------------------------------
# SPEC PASS (AB#1055): how record.sh uses the edit gate (REQ-478) and the gate
# evidence log (REQ-479) when it records the Operator's rung (REQ-1034).
# Scenarios left to other Stories: the rung-offering text and the proposal
# (REQ-1034 "rungs are offered"), which req-1034-rungs.bats's skill-text tests already
# cover; REQ-478's gate-internal scenarios (unprotected paths, a project that
# declares nothing, inherited workspace, context not leaking between projects)
# and REQ-479's gate-internal logging, which belong to the gate's own tests.
# ---------------------------------------------------------------------------

# (AB#1055 round 2: not a scenario test — it does not demonstrate the scenario it was tagged for)
@test "hardening (supporting, proves no scenario): record.sh does not read the gate's fault as permission: a gate.json the gate cannot understand records nothing, even with a marker" {
  mk_target
  put_gate '{"protected":"x"}'
  mark
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  put_gate '{"protected": ['
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
}

# @verifies REQ-479
@test "REQ-479: Each decision that is not a plain allowance is recorded - a fault in the gate's own inputs, met while recording, is in the evidence log with the project and the path" {
  spec_log_needed
  mk_target
  put_gate '{"protected":"x"}'
  mark
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -ne 0 ]
  [ -f "$(spec_log)" ]
  local top; top="$(cd -P "$TARGET" && pwd -P)"
  # jq -e on a log with no line at all exits 0 (the filter never runs), so the
  # entry is asked for with `any(inputs; ...)`, which is false on an empty log.
  jq -en --arg p "$top" 'any(inputs; select(.event == "fault" and .project == $p and .path == ".claude/onboarding.json" and (.reason | length) > 0 and (.ts | test("^[0-9]{4}-.*Z$"))) | true)' \
    "$(spec_log)" >/dev/null
}

# (AB#1055 round 2: not a scenario test — it does not demonstrate the scenario it was tagged for)
@test "hardening (supporting, proves no scenario): the caller's BASH_ENV cannot make the gate answer 'allowed' without judging" {
  mk_target
  declare_posture adopting
  commit_all
  # no marker. A BASH_ENV that makes only the gate's own bash exit 0 at start.
  printf 'case "$0" in *gate-tracked-edit.sh) exit 0;; esac\n' >"${BATS_TEST_TMPDIR}/be.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/be.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
}

# (AB#1055 round 2: not a scenario test — it does not demonstrate the scenario it was tagged for)
@test "hardening (supporting, proves no scenario): not through the caller's environment into record.sh: CLAUDE_GATE_OVERRIDE and a git ceiling change nothing about the gate's decision" {
  mk_target
  declare_posture adopting
  commit_all
  CLAUDE_GATE_OVERRIDE=1 run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  # refused for want of the marker, not on the gate's "override" allowance
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
  GIT_CEILING_DIRECTORIES="$TARGET" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  GIT_DIR="${BATS_TEST_TMPDIR}/nowhere" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  # With the marker, the same environment records (the decision is the gate's).
  mark
  CLAUDE_GATE_OVERRIDE= run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ]
  [ -e "$(rec_file)" ]
}

# @verifies REQ-478
@test "REQ-478: A protected edit without work-item context is denied - a refusal for another reason (another runner's marker) is not reported as a missing marker or as protection" {
  mk_target
  declare_posture adopting
  commit_all
  printf '%s' '{"id":"AB#1","runner":"someone-else"}' >"$TARGET/.claude/wi-context.json"
  export RUNNER_ID=me
  rec check --repo "$TARGET" --rung adopting
  local c_status="$status" c_out="$output"
  rec set-rung --repo "$TARGET" --rung adopting
  unset RUNNER_ID
  [ "$c_status" -ne 0 ]
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  local o
  for o in "$c_out" "$output"; do
    grep -q 'already has a writer' <<<"$o"
    # the marker exists: advice to write one, or a claim of a protected path,
    # would misname the cause
    ! grep -qiE 'write the marker|under its work-item marker|protected path' <<<"$o" || { echo "$o" >&2; return 1; }
  done
}

# (AB#1055 round 2: not a scenario test — it does not demonstrate the scenario it was tagged for)
@test "hardening (supporting, proves no scenario): a record that takes effect leaves an entry with when, project, path and reason" {
  spec_log_needed
  mk_target
  onboard adopting
  [ "$status" -eq 0 ]
  local top; top="$(cd -P "$TARGET" && pwd -P)"
  run jq -c --arg p "$top" 'select(.hook == "onboard-record" and .event == "context" and .project == $p and .path == ".claude/onboarding.json" and (.reason | length) > 0 and (.ts | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$")))' "$(spec_log)"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c .)" -eq 1 ]
}

# (AB#1055 round 2: not a scenario test — it does not demonstrate the scenario it was tagged for)
@test "hardening (supporting, proves no scenario): a record whose evidence cannot be written is not made: with the evidence log unwritable, nothing is recorded" {
  mk_target
  declare_posture adopting
  commit_all
  mark
  mkdir -p "$HOME/.claude/gate-log.jsonl"   # a directory where the log must be a file
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -qi 'evidence' <<<"$output"
}

# @verifies REQ-479
@test "REQ-479: The record survives the session that produced it and is machine-readable - a denial then a record, in that order, one JSON object per line, told apart by event" {
  spec_log_needed
  mk_target
  declare_posture adopting
  commit_all
  printf '%s' '{"id":"AB#1","runner":"someone-else"}' >"$TARGET/.claude/wi-context.json"
  export RUNNER_ID=me
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  printf '%s' '{"id":"AB#1","runner":"me"}' >"$TARGET/.claude/wi-context.json"
  choose adopting
  unset RUNNER_ID
  [ "$status" -eq 0 ]
  # every line parses; the denial precedes the record; the events differ
  jq -e . "$(spec_log)" >/dev/null
  [ "$(jq -r 'select(.hook == "gate-tracked-edit" or .hook == "onboard-record") | .event' "$(spec_log)" | paste -sd, -)" = "deny,context" ]
}

# ---------------------------------------------------------------------------
# AB#1055, binding pass — record.sh reads the edit gate's explicit verdict, and
# nothing else, as the answer to "may the record be written".
# ---------------------------------------------------------------------------

@test "REQ-478: A gate.json the gate reports as a fault is not an allowance - '{}', a null or false 'protected' record nothing, with a marker, for set-rung and check alike" {
  local g
  for g in '{}' '{"protected":null}' '{"protected":false}' '{"protected":{}}' '[]'; do
    rm -rf "$TARGET"
    mk_target
    put_gate "$g"
    mark
    rec set-rung --repo "$TARGET" --rung ungated
    [ "$status" -ne 0 ] || { echo "$g: recorded: $output" >&2; return 1; }
    [ ! -e "$(rec_file)" ] || { echo "$g: a record was written" >&2; return 1; }
    rec check --repo "$TARGET" --rung ungated
    [ "$status" -ne 0 ] || { echo "$g: check agreed: $output" >&2; return 1; }
  done
}

@test "REQ-478: Only an explicit allowance from the gate is one - a gate that exits 0 without a VERDICT line, with two, or whose exit disagrees with its line, records nothing" {
  mk_target
  put_gate '{"protected":[]}'
  mark
  local body
  for body in \
    'exit 0' \
    'echo "VERDICT: allow marker-ok" >&2; echo "VERDICT: allow marker-ok" >&2; exit 0' \
    'echo "VERDICT: allow marker-ok" >&2; echo "trailing" >&2; exit 0' \
    'echo "VERDICT: allow marker-ok" >&2; exit 2' \
    'echo "VERDICT: deny protected-no-marker" >&2; exit 0' \
    'echo "VERDICT: allow marker-ok please" >&2; exit 0' \
    'echo "VERDICT: allow anything" >&2; exit 0' \
    'echo "VERDICT: allow marker-write" >&2; exit 0' \
    'echo "VERDICT: fault bad-gate-json" >&2; exit 0'; do
    gate_fixture "$body"
    run bash "$FXREC" set-rung --repo "$TARGET" --rung ungated
    [ "$status" -ne 0 ] || { echo "'$body' was read as an allowance: $output" >&2; return 1; }
    [ ! -e "$(rec_file)" ] || { echo "'$body': a record was written" >&2; return 1; }
  done
  # the control: the same stub with a verdict of the gate's own records
  gate_fixture 'echo "VERDICT: allow not-protected" >&2; exit 0'
  run bash "$FXREC" set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ -e "$(rec_file)" ]
}

@test "REQ-478: A gate that denies for another reason than the marker is not a missing marker - the gate's own words, no advice to write one" {
  mk_target
  put_gate '{"protected":[]}'
  mark
  gate_fixture 'echo "BLOCKED: the stub holds this workspace." >&2; echo "VERDICT: deny workspace-held" >&2; exit 2'
  run bash "$FXREC" set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  [ ! -e "$(rec_file)" ]
  grep -qF 'the stub holds this workspace' <<<"$output"
  if grep -qiE 'marker' <<<"$output"; then echo "$output" >&2; return 1; fi
}

# (AB#1037, SR-34)
@test "hardening (supporting, proves no scenario): the edit gate's refusal of a write into the release store is reported as that refusal, in the gate's words, not as an unusable verdict" {
  TARGET="$HOME/.claude-harness/target"
  mk_target
  put_gate '{"protected":[]}'
  mark
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  [ ! -e "$(rec_file)" ]
  grep -qF 'refused by the edit gate: ' <<<"$output" || { echo "$output" >&2; return 1; }
  grep -qF 'lies in the release store' <<<"$output" || { echo "$output" >&2; return 1; }
  if grep -qE 'no usable verdict|marker' <<<"$output"; then echo "$output" >&2; return 1; fi
}

# (AB#1037, SR-34)
# A comparison of the two sources, not 20 runs of a stub gate (over a minute);
# the test above and the REQ-478 ones here run the reading itself.
@test "hardening (supporting, proves no scenario): every verdict the edit gate can end with is in record.sh's closed vocabulary" {
  local calls verdicts vocabulary kind reason n=0
  # the calls: neither a comment nor the function's own definition
  calls="$(grep -vE '^[[:space:]]*#|^gate_exit\(\)' "${REPO_ROOT}/home/hooks/gate-tracked-edit.sh")"
  verdicts="$(grep -oE 'gate_exit [0-9]+ (allow|deny|fault) [a-z]+(-[a-z]+)*' <<<"$calls" | sort -u)"
  # every call names its verdict literally, so none is missed here
  [ "$(grep -oE 'gate_exit [^ ]+ [^ ]+ [^ ;]+' <<<"$calls" | sort -u)" = "$verdicts" ]
  # the vocabulary: the patterns of the `case "$kind:$reason"`, one per line
  vocabulary="$(sed -n '/^  case "\$kind:\$reason" in$/,/^  esac$/p' "$RECORD_SH" \
    | sed -nE 's/^ +((allow|deny|fault):.*)\) ;;$/\1/p' | tr '|' '\n')"
  while read -r _ _ kind reason; do
    n=$((n + 1))
    grep -qxF "$kind:$reason" <<<"$vocabulary" \
      || { echo "the edit gate's '$kind $reason' is not in record.sh's vocabulary" >&2; return 1; }
  done <<<"$verdicts"
  [ "$n" -ge 20 ]
}

@test "REQ-478: protects answers 'protected' only on the gate's deny for the missing marker - a TMPDIR the gate cannot resolve is no answer" {
  local nl="${BATS_TEST_TMPDIR}/nl"$'\n'"dir"
  mkdir -p "$nl"
  printf '%s' '{"protected":["docs/**"]}' >"${BATS_TEST_TMPDIR}/narrow.json"
  printf '%s' '{"protected":[".claude/onboarding.json"]}' >"${BATS_TEST_TMPDIR}/wide.json"
  run bash "$RECORD_SH" protects --gate-file "${BATS_TEST_TMPDIR}/narrow.json"
  [ "$status" -eq 1 ]
  grep -q 'declares no protected pattern' <<<"$output"
  run bash "$RECORD_SH" protects --gate-file "${BATS_TEST_TMPDIR}/wide.json"
  [ "$status" -eq 0 ]
  # the gate cannot resolve a path with a newline in it and refuses it: that
  # is not "the record is protected"
  TMPDIR="$nl" run bash "$RECORD_SH" protects --gate-file "${BATS_TEST_TMPDIR}/narrow.json"
  [ "$status" -ne 0 ]
  ! grep -q 'declares no protected pattern' <<<"$output" || { echo "$output" >&2; return 1; }
  grep -q 'cannot judge' <<<"$output" || { echo "$output" >&2; return 1; }
  TMPDIR="$nl" run bash "$RECORD_SH" protects --gate-file "${BATS_TEST_TMPDIR}/wide.json"
  [ "$status" -ne 0 ]
}

@test "REQ-478: A toplevel the gate would find elsewhere is no judgement of this repository - where git names another, nothing is recorded" {
  mk_target
  declare_posture adopting
  commit_all
  mark
  local real shim="${BATS_TEST_TMPDIR}/shim"
  real="$(command -v git)"
  mkdir -p "$shim"
  # git answers a different toplevel to the bare `rev-parse --show-toplevel`
  # the precondition asks in the gate's environment (every other call, the
  # gate's own included, goes to the real git)
  printf '#!/bin/sh\nif [ "$1" = rev-parse ] && [ "$2" = --show-toplevel ]; then echo /nonexistent; exit 0; fi\nexec %s "$@"\n' "$real" >"$shim/git"
  chmod +x "$shim/git"
  PATH="$shim:$PATH" rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'does not name' <<<"$output"
  PATH="$shim:$PATH" rec check --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  grep -q 'does not name' <<<"$output"
  # without the shim the same repository records
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ]
}

@test "REQ-479: A record's evidence is in the log before the record is - the entry names the work item, and a refused write leaves no entry for a record that was not made" {
  spec_log_needed
  mk_target
  declare_posture adopting
  commit_all
  mark
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ]
  [ "$(jq -r 'select(.hook == "onboard-record" and .event == "context" and (.reason | test("work item: AB#1"))) | .event' "$(spec_log)")" = context ]
  # a refusal before the write (no marker) leaves no onboard-record entry
  rm -f "$(rec_file)" "$TARGET/.claude/wi-context.json"
  : >"$(spec_log)"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  [ "$(jq -r 'select(.hook == "onboard-record") | .event' "$(spec_log)" | grep -c .)" -eq 0 ]
}

# (AB#1055 round 2: not a scenario test — it does not demonstrate the scenario it was tagged for)
@test "hardening (supporting, proves no scenario): a function the caller exported (BASH_FUNC_*) cannot make the gate answer without judging" {
  mk_target
  declare_posture adopting
  commit_all
  # no marker. An exported `cat` that hands the gate an empty tool call, which
  # the gate allows ("no path") at exit 0 - if the gate's shell inherits it.
  cat() { printf '{}'; }
  export -f cat
  run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  unset -f cat
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
}
