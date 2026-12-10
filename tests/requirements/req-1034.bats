#!/usr/bin/env bats
# DEFERRED: AB#1084 (R14, CR-4)
#
# @verifies REQ-1034
# REQ-1034 — onboarding makes the Operator CHOOSE the governance rung: every rung
#   is offered with its consequences, the fresh-onboarding rung is the proposal,
#   the choice is declared and recorded (rung, who, when), no choice declares
#   nothing, re-onboarding never changes the rung silently, and a lower rung is
#   not reached through onboarding.
# Under test: home/skills/onboard-project/SKILL.md — the Operator-facing procedure
#   the onboarding agent follows. The governance-posture section is everything
#   from "The governance profile" up to the next "## " step heading.
# Actor: the Operator; task: Onboard the project; questions: the rungs offered,
#   the declared posture, the recorded choice.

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

# @verifies REQ-1034
@test "REQ-1034: The rungs are offered with their consequences - every rung is offered to the Operator" {
  [ -f "$SKILL" ]
  has 'offer'
  has 'ungated'
  has 'adopting'
  has 'governed'
  has 'regulated'
  sentence 'Offer every rung, ungated included, with what the project signs up for on each'
}

# @verifies REQ-1034
@test "REQ-1034: The rungs are offered with their consequences - each states what the project signs up for, ungated included" {
  # The table covers R1-R3; the ungated rung must be offered in the same breath,
  # not only explained away as "not a profile you write".
  has 'offer[^.]*(ungated|R0)|(ungated|R0)[^.]*offer'
  has 'signing up for|signs up for'
  run has 'R0 is not a profile you write'
  [ "$status" -ne 0 ]
  # Each rung's own row states its consequence — the header alone is not that.
  row R0 ungated
  row R1 adopting
  row R2 governed
  row R3 regulated
}

# @verifies REQ-1034
@test "REQ-1034: The rungs are offered with their consequences - the fresh-onboarding rung is the one proposed" {
  has 'propos'
  has 'adopting[^.]*(propos|default)|(propos|default)[^.]*adopting'
  has 'propos[^.]*(fresh|default)|fresh[^.]*propos'
  sentence 'Propose `adopting`, the fresh-onboarding default, and STOP for the Operator.s answer'
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - ungated" {
  has 'ungated[^.]*(no .?governance|declare|record)'
  has 'chose|chosen|choice'
  has 'who[^.]*when|when[^.]*who|chosen by'
  # Anchored to the declare step's own sentence for ungated, and the record step.
  sentence 'Declare the chosen rung\.\*\* For `ungated`, write no `gate\.json`, so no protected path and no governance key — the record alone says the Operator chose it'
  sentence 'Record it, as part of the same edit\.\*\* The record names the rung, who chose it and when'
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - the fresh-onboarding rung" {
  has 'governance.{0,12}adopting'
  has 'record[^.]*(rung|choice)|(rung|choice)[^.]*record'
  has 'who[^.]*when|when[^.]*who|chosen by'
  sentence 'For `adopting`, write `"governance": "adopting"` as `templates/gate\.json\.example` ships it'
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - a higher rung" {
  has 'governed|regulated'
  has 'record[^.]*(rung|choice)|(rung|choice)[^.]*record'
  has 'name[sd]? the rung'
  has 'who[^.]*when|when[^.]*who|chosen by'
  sentence 'For `governed` or `regulated`, write that profile together with the `landing` override below'
  sentence '\{ "governance": "governed", "dials": \{ "landing": "pr-ci" \} \}'
}

# @verifies REQ-1034
@test "REQ-1034: Nothing is declared without a choice - no posture is written and onboarding reports it undecided" {
  has 'no choice|not chosen|without a choice|declin'
  has 'undecided'
  has 'not write|never write|no .?governance'
  # Both Thens in the no-choice step's own sentence, and the answer rule.
  sentence 'If the Operator makes no choice — declines, defers, or answers with something that is not a rung — write no `governance` key and run no record script, and report the governance posture as \*\*undecided\*\* in the onboarding summary'
  sentence 'A non-interactive run \(headless, `--auto`, scheduled\) cannot get an answer, so it chooses nothing and reports the posture as \*\*undecided\*\*'
}

# @verifies REQ-1034
@test "REQ-1034: Onboarding again does not change the rung silently - the recorded rung is shown and kept" {
  has 're-?onboard|onboard(ing|s)? (the project )?again|already (has a )?recorded'
  has 'show[^.]*recorded|recorded[^.]*shown'
  has 'unchanged'
  sentence 'When onboarding a project again, show the recorded rung, who chose it and when, and the declared posture'
  sentence 'The rung stays unchanged unless the Operator chooses another; choosing the recorded one again rewrites nothing'
}

# @verifies REQ-1034
@test "REQ-1034: A lower rung is not reached through onboarding - the lowering rule governs and the declaration stays" {
  has 'lower(ing)? (a|the)? ?rung|demot'
  has 'unchanged until|stays? (as|at)|remains'
  has 'not (applied|written|reached)|never[^.]*lower'
  sentence 'The floor is the higher of the recorded rung and what the declaration already holds'
  sentence 'refuse a rung below it \(exit 3\) before anything else, even when that rung is the one recorded'
  sentence 'The declared posture and the record stay unchanged until the rule for lowering a rung is met'
}

# ===========================================================================
# BEHAVIOUR — scripts/onboard/record.sh against a throwaway target repository.
#
# The tests above read the skill's prose. The ones below drive the script that
# is the ONE writer of the record (.claude/onboarding.json, schema
# onboarding/v1), in the order the skill prescribes — check, declare, record —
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

# @verifies REQ-1034
@test "REQ-1034: The rungs are offered with their consequences - the script's vocabulary is every rung, ungated lowest" {
  rec rungs
  [ "$status" -eq 0 ]
  [ "$(cut -f1 <<<"$output" | tr '\n' ' ')" = "ungated adopting governed regulated " ]
  [ "$(grep -c . <<<"$output")" -eq 4 ]
  [ "$(sed -n 1p <<<"$output")" = "$(printf 'ungated\tR0')" ]
  [ "$(sed -n 2p <<<"$output")" = "$(printf 'adopting\tR1')" ]
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - ungated: no gate.json, the resolver reports it ungated, and the record names rung, who and when" {
  mk_target
  onboard ungated
  [ "$status" -eq 0 ]
  [ ! -e "$TARGET/.claude/gate.json" ]
  [ "$(posture_of '.gated')" = "false" ]
  rung_is ungated
  rec show --repo "$TARGET"
  [ "$(jq -r '.status' <<<"$output")" = "recorded" ]
  [ "$(jq -r '.rung' <<<"$output")" = "ungated" ]
  [ "$(jq -r '.chosen_by' <<<"$output")" = "Ola Operator" ]
  [ "$(jq -r '.posture.declared_rung' <<<"$output")" = "ungated" ]
  [ "$(jq -r '.consistent' <<<"$output")" = "true" ]
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - the fresh-onboarding rung: the resolver reports adopting as declared, and the record names rung, who and when" {
  mk_target
  onboard adopting
  [ "$status" -eq 0 ]
  [ "$(posture_of '[.gated, .profile, .profile_source]')" = '[true,"adopting","declared"]' ]
  rung_is adopting
  rec show --repo "$TARGET"
  [ "$(jq -r '.rung' <<<"$output")" = "adopting" ]
  [ "$(jq -r '.chosen_at' <<<"$output")" = "$(jq -r '.governance.chosen_at' "$(rec_file)")" ]
  [ "$(jq -r '.consistent' <<<"$output")" = "true" ]
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - a higher rung: the resolver reports it as declared, with landing at pr-ci, and the record names rung, who and when" {
  local r
  for r in governed regulated; do
    TARGET="${BATS_TEST_TMPDIR}/target-$r"
    mk_target
    onboard "$r"
    [ "$status" -eq 0 ]
    [ "$(posture_of '[.gated, .profile, .profile_source, .dials.landing.value]')" = "[true,\"$r\",\"declared\",\"pr-ci\"]" ]
    rung_is "$r"
    rec validate --repo "$TARGET"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
  done
}

# @verifies REQ-1034
@test "REQ-1034: Nothing is declared without a choice - show reports undecided and nothing is written" {
  mk_target
  rec show --repo "$TARGET"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.status' <<<"$output")" = "undecided" ]
  [ "$(jq -r '.present' <<<"$output")" = "false" ]
  [ "$(jq 'has("rung")' <<<"$output")" = "false" ]
  [ "$(jq -r '.consistent' <<<"$output")" = "null" ]
  [ ! -e "$TARGET/.claude/onboarding.json" ]
  [ ! -e "$TARGET/.claude/gate.json" ]
  [ ! -d "$TARGET/.claude" ]
}

# @verifies REQ-1034
@test "REQ-1034: Nothing is declared without a choice - a set-rung with no rung is a usage error and writes nothing" {
  mk_target
  rec set-rung --repo "$TARGET"
  [ "$status" -eq 2 ]
  rec check --repo "$TARGET"
  [ "$status" -eq 2 ]
  [ ! -e "$TARGET/.claude/onboarding.json" ]
  [ ! -d "$TARGET/.claude" ]
  rec show --repo "$TARGET"
  [ "$(jq -r '.status' <<<"$output")" = "undecided" ]
}

# @verifies REQ-1034
@test "REQ-1034: Onboarding again does not change the rung silently - choosing the recorded rung rewrites nothing" {
  mk_target
  onboard adopting
  [ "$status" -eq 0 ]
  local before bytes ino; before="$(snapshot)"
  bytes="$(cat "$(rec_file)")"
  ino="$(inode "$(rec_file)")"
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ]
  grep -q 'nothing to declare or record' <<<"$output"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ]
  grep -q 'already recorded' <<<"$output"
  # A rewrite renames a new file over the record, so it would change the inode
  # even within the same second as the first write.
  [ "$(inode "$(rec_file)")" = "$ino" ]
  [ "$(snapshot)" = "$before" ]
  [ "$(cat "$(rec_file)")" = "$bytes" ]
}

# @verifies REQ-1034
@test "REQ-1034: Onboarding again does not change the rung silently - the recorded rung is shown with the declared posture, unchanged by showing" {
  mk_target
  onboard governed
  [ "$status" -eq 0 ]
  local before; before="$(snapshot)"
  rec show --repo "$TARGET"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.status' <<<"$output")" = "recorded" ]
  [ "$(jq -r '.rung' <<<"$output")" = "governed" ]
  [ "$(jq -r '.chosen_by' <<<"$output")" = "Ola Operator" ]
  [ "$(jq -c '.posture | [.declared_rung, .effective_rung, .effective_level, .source]' <<<"$output")" = '["governed","governed","R2","declared"]' ]
  [ "$(jq -r '.consistent' <<<"$output")" = "true" ]
  [ "$(snapshot)" = "$before" ]
}

# @verifies REQ-1034
@test "REQ-1034: Onboarding again does not change the rung silently - another, higher rung is accepted and the record says so" {
  mk_target
  onboard adopting
  [ "$status" -eq 0 ]
  mark
  onboard regulated
  [ "$status" -eq 0 ]
  grep -q "was 'adopting'" <<<"$output"
  rung_is regulated
  [ "$(posture_of '[.profile, .profile_source]')" = '["regulated","declared"]' ]
}

# @verifies REQ-1034
@test "REQ-1034: A lower rung is not reached through onboarding - below the recorded rung, with no gate.json, check and set-rung exit 3 and record and declaration are byte for byte unchanged" {
  mk_target
  put_record governed
  local before posture lower; before="$(snapshot)"
  posture="$(bash "$RESOLVER_SH" --repo "$TARGET" | jq -S -c 'del(.gate_file)')"
  [ -n "$posture" ]
  for lower in adopting ungated; do
    rec check --repo "$TARGET" --rung "$lower"
    [ "$status" -eq 3 ]
    grep -q "the recorded rung 'governed'" <<<"$output"
    grep -q 'Demotion and promotion' <<<"$output"
    rec set-rung --repo "$TARGET" --rung "$lower"
    [ "$status" -eq 3 ]
    grep -q 'Demotion and promotion' <<<"$output"
    [ "$(snapshot)" = "$before" ]
    [ "$(bash "$RESOLVER_SH" --repo "$TARGET" | jq -S -c 'del(.gate_file)')" = "$posture" ]
  done
  [ "$(jq -r '.governance.rung' "$(rec_file)")" = "governed" ]
}

# @verifies REQ-1034
@test "REQ-1034: A lower rung is not reached through onboarding - a record that fell behind a promoted gate.json cannot re-declare its lower rung (exit 3, stale)" {
  mk_target
  put_gate '{"governance":"adopting","protected":["src/**"]}'
  choose adopting
  [ "$status" -eq 0 ]
  # A later tracked promotion edits gate.json and leaves the record behind.
  put_gate '{"governance":"regulated","protected":["src/**"]}'
  local before; before="$(snapshot)"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  grep -q "the rung 'regulated' that .claude/gate.json declares" <<<"$output"
  grep -q 'The record is stale' <<<"$output"
  [ "$(snapshot)" = "$before" ]
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  rec show --repo "$TARGET"
  [ "$(jq -r '.rung' <<<"$output")" = "adopting" ]
  [ "$(jq -r '.posture.declared_rung' <<<"$output")" = "regulated" ]
  [ "$(jq -r '.consistent' <<<"$output")" = "false" ]
}

# @verifies REQ-1034
@test "REQ-1034: A lower rung is not reached through onboarding - an ungated record does not let ungated be chosen again over a governed gate.json (exit 3)" {
  mk_target
  choose ungated
  [ "$status" -eq 0 ]
  put_gate '{"governance":"governed","protected":["src/**"]}'
  local before; before="$(snapshot)"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 3 ]
  grep -q 'The record is stale' <<<"$output"
  [ "$(snapshot)" = "$before" ]
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 3 ]
}

# @verifies REQ-1034
@test "REQ-1034: A lower rung is not reached through onboarding - once the lowering is a reviewed commit that removes the record, onboarding records the lower rung and the declared posture follows" {
  mk_target
  onboard governed
  [ "$status" -eq 0 ]
  commit_all
  # Refused while the rule is unmet.
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  # The rule met: a committed change edits the declaration and removes the record.
  git -C "$TARGET" rm -q -f .claude/onboarding.json
  declare_posture adopting
  commit_all
  [ "$(posture_of '[.gated, .profile, .profile_source]')" = '[true,"adopting","declared"]' ]
  rec show --repo "$TARGET"
  [ "$(jq -r '.status' <<<"$output")" = "undecided" ]
  # The next interactive onboarding records the lower rung like any other.
  onboard adopting
  [ "$status" -eq 0 ]
  rung_is adopting
  rec show --repo "$TARGET"
  [ "$(jq -r '.consistent' <<<"$output")" = "true" ]
  [ "$(jq -r '.posture.declared_rung' <<<"$output")" = "adopting" ]
}

# @verifies REQ-1034
@test "REQ-1034: Nothing is declared without a choice - a gated gate.json with no governance key and no record is reported undecided, and showing writes nothing" {
  mk_target
  put_gate '{"protected":["src/**"]}'
  local before; before="$(snapshot)"
  rec show --repo "$TARGET"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.status' <<<"$output")" = "undecided" ]
  [ "$(jq -r '.present' <<<"$output")" = "false" ]
  [ "$(jq -r '.posture.source' <<<"$output")" = "default-most-governed" ]
  [ "$(snapshot)" = "$before" ]
  [ ! -e "$TARGET/.claude/onboarding.json" ]
  ! jq -e 'has("governance")' "$TARGET/.claude/gate.json" >/dev/null
}

# ---------------------------------------------------------------------------
# Hardening — supporting tests, prove no scenario.
# ---------------------------------------------------------------------------

@test "hardening (supporting, proves no scenario): set-rung never edits gate.json itself" {
  mk_target
  put_gate '{"governance":"governed","protected":["src/**"]}'
  local before; before="$(cksum <"$TARGET/.claude/gate.json")"
  choose governed
  [ "$status" -eq 0 ]
  rung_is governed
  [ "$(cksum <"$TARGET/.claude/gate.json")" = "$before" ]
}

@test "hardening (supporting, proves no scenario): a rung outside the vocabulary is refused and writes nothing" {
  mk_target
  rec set-rung --repo "$TARGET" --rung lax
  [ "$status" -eq 1 ]
  grep -q 'not a rung' <<<"$output"
  [ ! -e "$TARGET/.claude/onboarding.json" ]
  rec check --repo "$TARGET" --rung lax
  [ "$status" -eq 1 ]
  choose ungated
  [ "$status" -eq 0 ]
  local before; before="$(snapshot)"
  rec set-rung --repo "$TARGET" --rung "R3"
  [ "$status" -eq 1 ]
  [ "$(snapshot)" = "$before" ]
}

@test "hardening (supporting, proves no scenario): the record never runs ahead of the declaration — set-rung refuses a rung gate.json does not declare yet" {
  mk_target
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -q 'declare the posture first' <<<"$output"
  [ ! -e "$(rec_file)" ]
  [ ! -d "$TARGET/.claude" ]
  put_gate '{"governance":"adopting","protected":["src/**"]}'
  rec set-rung --repo "$TARGET" --rung governed
  [ "$status" -eq 1 ]
  grep -q "declares 'adopting', not 'governed'" <<<"$output"
  [ ! -e "$(rec_file)" ]
}

@test "hardening (supporting, proves no scenario): an explicit governance profile in gate.json sets the floor; at or above it check passes and set-rung waits for the declaration" {
  mk_target
  put_gate '{"governance":"governed","protected":["src/**"]}'
  local before; before="$(snapshot)"
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 3 ]
  [ "$(snapshot)" = "$before" ]
  [ ! -e "$(rec_file)" ]
  choose governed
  [ "$status" -eq 0 ]
  rung_is governed
  # A rung still to be declared will be protected: check wants the marker.
  rec check --repo "$TARGET" --rung regulated
  [ "$status" -eq 1 ]
  grep -q 'set-rung would be refused' <<<"$output"
  mark
  rec check --repo "$TARGET" --rung regulated
  [ "$status" -eq 0 ]
  rec set-rung --repo "$TARGET" --rung regulated
  [ "$status" -eq 1 ]
  rung_is governed
}

@test "hardening (supporting, proves no scenario): a gated gate.json without a governance key enforces its default — a rung below it is refused, naming the effective rung" {
  mk_target
  put_gate '{"protected":["src/**"]}'
  local before; before="$(snapshot)"
  rec show --repo "$TARGET"
  [ "$(jq -c '.posture | [.declared_rung, .effective_rung, .effective_level, .source]' <<<"$output")" = '[null,"regulated","R3","default-most-governed"]' ]
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 3 ]
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  grep -qF "effective 'regulated' (R3, by default) -> chosen 'adopting' (R1)" <<<"$output"
  grep -q 'Demotion and promotion' <<<"$output"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  [ "$(snapshot)" = "$before" ]
  mark
  rec check --repo "$TARGET" --rung regulated
  [ "$status" -eq 0 ]
  # Once a reviewed work item has declared the lower profile, it is recorded
  # like any other rung.
  put_gate '{"governance":"adopting","protected":["src/**"]}'
  choose adopting
  [ "$status" -eq 0 ]
  rung_is adopting
}

@test "hardening (supporting, proves no scenario): a gate.json the resolver cannot read refuses even the recorded rung, and names the resolver command in full" {
  mk_target
  put_record adopting
  printf '%s' '{not json' >"$TARGET/.claude/gate.json"
  local before resolver; before="$(snapshot)"
  resolver="$(cd "$REPO_ROOT" && pwd -P)/scripts/governance-profile.sh"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -qF "bash $resolver --repo" <<<"$output"
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  rec show --repo "$TARGET"
  [ "$status" -eq 1 ]
  [ "$(snapshot)" = "$before" ]
}

@test "hardening (supporting, proves no scenario): once a committed gate.json protects the record, rewriting it needs the work-item marker" {
  mk_target
  onboard adopting                    # under the onboarding's marker, removed again
  [ "$status" -eq 0 ]
  commit_all
  declare_posture governed            # the tracked promotion's declaration
  local before; before="$(cksum <"$(rec_file)")"
  rec set-rung --repo "$TARGET" --rung governed
  [ "$status" -eq 1 ]
  grep -q 'refused by the edit gate' <<<"$output"
  grep -q 'no work-item context' <<<"$output"
  [ "$(cksum <"$(rec_file)")" = "$before" ]
  # A marker that is a symlink, or names no work item, is no marker.
  printf '%s' '{"id":"AB#1"}' >"${BATS_TEST_TMPDIR}/m.json"
  ln -s "${BATS_TEST_TMPDIR}/m.json" "$TARGET/.claude/wi-context.json"
  rec set-rung --repo "$TARGET" --rung governed
  [ "$status" -eq 1 ]
  rm "$TARGET/.claude/wi-context.json"
  printf '%s' '{"title":"x"}' >"$TARGET/.claude/wi-context.json"
  rec set-rung --repo "$TARGET" --rung governed
  [ "$status" -eq 1 ]
  [ "$(cksum <"$(rec_file)")" = "$before" ]
  mark
  choose governed
  [ "$status" -eq 0 ]
  rung_is governed
}

@test "hardening (supporting, proves no scenario): the first record of an already-committed protecting gate.json needs the marker; a gate.json that does not protect the record does not" {
  mk_target
  declare_posture adopting
  commit_all
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -q 'refused by the edit gate' <<<"$output"
  [ ! -e "$(rec_file)" ]
  TARGET="${BATS_TEST_TMPDIR}/target-unprotected"
  mk_target
  put_gate '{"governance":"adopting","protected":["src/**",".claude/gate.json"]}'
  commit_all
  choose adopting
  [ "$status" -eq 0 ]
  rung_is adopting
}

@test "hardening (supporting, proves no scenario): a symlinked .claude is refused — nothing is read or written through it" {
  mk_target
  mkdir -p "${BATS_TEST_TMPDIR}/outside"
  ln -s ../outside "$TARGET/.claude"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -q 'symlink' <<<"$output"
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  rec show --repo "$TARGET"
  [ "$status" -eq 1 ]
  rec validate --repo "$TARGET"
  [ "$status" -eq 1 ]
  [ -z "$(ls -A "${BATS_TEST_TMPDIR}/outside")" ]
}

@test "hardening (supporting, proves no scenario): --repo must be the git toplevel; a symlink to the toplevel is followed to it" {
  mk_target
  mkdir -p "$TARGET/sub"
  rec show --repo "$TARGET/sub"
  [ "$status" -eq 1 ]
  grep -q 'toplevel' <<<"$output"
  rec set-rung --repo "$TARGET/sub" --rung ungated
  [ "$status" -eq 1 ]
  [ ! -e "$TARGET/sub/.claude" ]
  mkdir -p "${BATS_TEST_TMPDIR}/plain"
  rec show --repo "${BATS_TEST_TMPDIR}/plain"
  [ "$status" -eq 1 ]
  ln -s "$TARGET" "${BATS_TEST_TMPDIR}/link"
  rec set-rung --repo "${BATS_TEST_TMPDIR}/link" --rung ungated
  [ "$status" -eq 0 ]
  [ -f "$(rec_file)" ]
}

@test "hardening (supporting, proves no scenario): the record is written beside itself and renamed — an unborn repository needs no TMPDIR, a committed one is refused without it; no temporary file or lock left behind" {
  mk_target
  TMPDIR="${BATS_TEST_TMPDIR}/no-such-dir" choose ungated
  [ "$status" -eq 0 ]
  rung_is ungated
  [ "$(ls -A "$TARGET/.claude")" = "onboarding.json" ]
  # With a commit, the committed versions are read into a scratch directory:
  # without a TMPDIR to make it in, nothing is judged and nothing written.
  TARGET="${BATS_TEST_TMPDIR}/t-committed"
  mk_target
  git -C "$TARGET" -c user.email=o@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m init
  TMPDIR="${BATS_TEST_TMPDIR}/no-such-dir" choose ungated
  [ "$status" -eq 1 ]
  grep -q 'cannot create a scratch directory' <<<"$output"
  [ ! -e "$TARGET/.claude" ]
}

@test "hardening (supporting, proves no scenario): a held lock refuses the write and writes nothing; a refused choice releases the lock" {
  mk_target
  # Held by a live process (this test's own): the lock names a PID that is
  # running, so it is held however long the run takes to reach it. An EMPTY
  # lock directory is only "held" for LOCK_EMPTY_STALE_SECONDS and then broken
  # as a holder killed before it wrote its PID — a race against the machine's
  # load, not a held lock.
  mkdir -p "$TARGET/.claude/.onboarding.json.lock"
  printf '%s\n' "$$" >"$TARGET/.claude/.onboarding.json.lock/pid"
  ONBOARD_RECORD_LOCK_TRIES=2 rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -q 'another onboarding holds' <<<"$output"
  [ ! -e "$(rec_file)" ]
  [ -d "$TARGET/.claude/.onboarding.json.lock" ]
  [ "$(cat "$TARGET/.claude/.onboarding.json.lock/pid")" = "$$" ]
  rm -rf "$TARGET/.claude/.onboarding.json.lock"
  put_record governed
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  [ ! -e "$TARGET/.claude/.onboarding.json.lock" ]
}

@test "hardening (supporting, proves no scenario): a repo with no git user.name is refused and nothing is written" {
  mk_target ""
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -q 'no git user.name' <<<"$output"
  [ ! -e "$TARGET/.claude/onboarding.json" ]
  [ ! -d "$TARGET/.claude" ]
}

@test "hardening (supporting, proves no scenario): chosen_by is the target repo's user.name, not a global one" {
  printf '[user]\n\tname = Wrong Person\n' >"${BATS_TEST_TMPDIR}/global.gitconfig"
  export GIT_CONFIG_GLOBAL="${BATS_TEST_TMPDIR}/global.gitconfig"
  mk_target "Target Person"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 0 ]
  [ "$(jq -r '.governance.chosen_by' "$(rec_file)")" = "Target Person" ]
}

@test "hardening (supporting, proves no scenario): a user.name carrying control, C1 or bidirectional characters is recorded without them" {
  mk_target ""
  git -C "$TARGET" config user.name "$(printf 'Ola\r\342\200\256Op\302\233erator')"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 0 ]
  [ "$(jq -r '.governance.chosen_by' "$(rec_file)")" = "OlaOperator" ]
  rec validate --repo "$TARGET"
  [ "$status" -eq 0 ]
}

@test "hardening (supporting, proves no scenario): a long user.name is cut by character, never through a multi-byte one" {
  local name i
  name=""; for i in $(seq 127); do name="${name}x"; done
  mk_target "$(printf '%s\303\266zz' "$name")"
  LC_ALL=C rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 0 ]
  [ "$(jq -r '.governance.chosen_by' "$(rec_file)")" = "$(printf '%s\303\266' "$name")" ]
  [ "$(jq -r '.governance.chosen_by | length' "$(rec_file)")" -eq 128 ]
  rec validate --repo "$TARGET"
  [ "$status" -eq 0 ]
}

@test "hardening (supporting, proves no scenario): an untrusted value in a diagnostic loses its bidirectional and C1 characters" {
  mk_target
  rec set-rung --repo "$TARGET" --rung "$(printf 'la\342\200\256x\302\233y')"
  [ "$status" -eq 1 ]
  grep -q 'not a rung' <<<"$output"
  # `! cmd` alone never fails a bats test (errexit ignores it); `|| false` does.
  ! printf '%s' "$output" | LC_ALL=C grep -qF "$(printf '\342\200\256')" || false
  ! printf '%s' "$output" | LC_ALL=C grep -qF "$(printf '\302\233')" || false
}

@test "hardening (supporting, proves no scenario): a new record carries an empty legacy list, the harness release and only the four known keys" {
  mk_target
  choose ungated
  [ "$(jq -c '.legacy' "$(rec_file)")" = "[]" ]
  [[ "$(jq -r '.harness_release' "$(rec_file)")" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$ ]]
  [ "$(jq -S -c 'keys' "$(rec_file)")" = '["governance","harness_release","legacy","schema"]' ]
  [ "$(jq -S -c '.governance | keys' "$(rec_file)")" = '["chosen_at","chosen_by","rung"]' ]
}

@test "hardening (supporting, proves no scenario): a changed rung keeps the legacy list it found" {
  mk_target
  mkdir -p "$TARGET/.claude"
  printf '%s' '{"schema":"onboarding/v1","harness_release":"v1","legacy":[{"a":1}]}' >"$(rec_file)"
  choose ungated
  [ "$status" -eq 0 ]
  [ "$(jq -c '.legacy' "$(rec_file)")" = '[{"a":1}]' ]
}

@test "hardening (supporting, proves no scenario): an undecided record (no governance key) is reported undecided and may be chosen into" {
  mk_target
  mkdir -p "$TARGET/.claude"
  printf '%s' '{"schema":"onboarding/v1","harness_release":"v1","legacy":[]}' >"$(rec_file)"
  rec show --repo "$TARGET"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.status' <<<"$output")" = "undecided" ]
  [ "$(jq -r '.present' <<<"$output")" = "true" ]
  choose ungated
  [ "$status" -eq 0 ]
  rung_is ungated
}

@test "hardening (supporting, proves no scenario): validate judges several files in one run and names only the refused one" {
  mk_target
  printf '%s' '{"schema":"onboarding/v1","harness_release":"v1","legacy":[]}' >"${BATS_TEST_TMPDIR}/good.json"
  printf '%s' '{"schema":"onboarding/v0","harness_release":"v1","legacy":[]}' >"${BATS_TEST_TMPDIR}/bad.json"
  ln -s "${BATS_TEST_TMPDIR}/good.json" "${BATS_TEST_TMPDIR}/link.json"
  rec validate --file "${BATS_TEST_TMPDIR}/good.json" --file "${BATS_TEST_TMPDIR}/bad.json" --file "${BATS_TEST_TMPDIR}/link.json"
  [ "$status" -eq 1 ]
  [ "$(grep -c '^onboard-record:' <<<"$output")" -eq 2 ]
  grep -qF "onboard-record: ${BATS_TEST_TMPDIR}/bad.json does not declare schema" <<<"$output"
  grep -qF "onboard-record: ${BATS_TEST_TMPDIR}/link.json is a symlink" <<<"$output"
  ! grep -qF "good.json" <<<"$output" || false
  rec validate --file "${BATS_TEST_TMPDIR}/good.json"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "hardening (supporting, proves no scenario): protects judges a gate.json with the edit gate's matcher" {
  rec protects --gate-file "$TEMPLATE"
  [ "$status" -eq 0 ]
  printf '%s' '{"protected":["src/**",".claude/gate.json"]}' >"${BATS_TEST_TMPDIR}/g1.json"
  rec protects --gate-file "${BATS_TEST_TMPDIR}/g1.json"
  [ "$status" -eq 1 ]
  grep -q 'declares no protected pattern' <<<"$output"
  printf '%s' '{"protected":[".claude/**"]}' >"${BATS_TEST_TMPDIR}/g2.json"
  rec protects --gate-file "${BATS_TEST_TMPDIR}/g2.json"
  [ "$status" -eq 0 ]
  printf '%s' '{"protected":[".CLAUDE/Onboarding.JSON"]}' >"${BATS_TEST_TMPDIR}/g3.json"
  rec protects --gate-file "${BATS_TEST_TMPDIR}/g3.json"
  [ "$status" -eq 0 ]
  printf '%s' '{"protected":"x"}' >"${BATS_TEST_TMPDIR}/g4.json"
  rec protects --gate-file "${BATS_TEST_TMPDIR}/g4.json"
  [ "$status" -eq 1 ]
  grep -q 'cannot judge' <<<"$output"
}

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

@test "hardening (supporting, proves no scenario): a record with a repeated governance key is refused, not read as the last occurrence" {
  bad_record dup '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"regulated","chosen_by":"a","chosen_at":"2026-01-02T03:04:05Z"},"governance":{"rung":"ungated","chosen_by":"a","chosen_at":"2026-01-02T03:04:05Z"}}' 'repeats key'
}

@test "hardening (supporting, proves no scenario): a record with a repeated rung key is refused" {
  bad_record duprung '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"regulated","rung":"ungated","chosen_by":"a","chosen_at":"2026-01-02T03:04:05Z"}}' 'governance.rung'
}

@test "hardening (supporting, proves no scenario): a record with an unknown key is refused" {
  bad_record unknown '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"posture":"x"}' 'carries a key other than'
}

@test "hardening (supporting, proves no scenario): a record with the wrong schema is refused" {
  bad_record schema '{"schema":"onboarding/v0","harness_release":"v1","legacy":[]}' 'does not declare schema onboarding/v1'
}

@test "hardening (supporting, proves no scenario): a record with a non-UTC time of choice is refused" {
  bad_record tz '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"a","chosen_at":"2026-01-02T03:04:05+02:00"}}' 'chosen_at'
}

@test "hardening (supporting, proves no scenario): a record whose time of choice is out of range, or a day the month lacks, is refused" {
  bad_record range '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"a","chosen_at":"9999-99-99T99:99:99Z"}}' 'not a real UTC'
  bad_record feb30 '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"a","chosen_at":"2026-02-30T00:00:00Z"}}' 'not a real UTC'
}

@test "hardening (supporting, proves no scenario): a record value with a trailing newline is refused" {
  bad_record nlat '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"a","chosen_at":"2026-01-02T03:04:05Z\n"}}' 'chosen_at'
  bad_record nlrel '{"schema":"onboarding/v1","harness_release":"v1\n","legacy":[]}' 'harness_release'
}

@test "hardening (supporting, proves no scenario): a record whose chosen_by carries a C1 or bidirectional character is refused" {
  bad_record c1 '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"a\u009bb","chosen_at":"2026-01-02T03:04:05Z"}}' 'chosen_by'
  bad_record bidi '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"a‮b","chosen_at":"2026-01-02T03:04:05Z"}}' 'chosen_by'
}

@test "hardening (supporting, proves no scenario): an empty record file is refused" {
  bad_record empty '' 'top-level JSON values'
}

@test "hardening (supporting, proves no scenario): a record that is a JSON array is refused" {
  bad_record array '[]' 'not a JSON object'
}

@test "hardening (supporting, proves no scenario): a record holding two JSON values is refused" {
  bad_record two '{"schema":"onboarding/v1","harness_release":"v1","legacy":[]} {}' '2 top-level JSON values'
}

@test "hardening (supporting, proves no scenario): a record whose chosen_by carries a newline is refused and the diagnostic stays on one line" {
  bad_record nl '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"a\nb","chosen_at":"2026-01-02T03:04:05Z"}}' 'chosen_by'
  rec validate --repo "$TARGET"
  [ "$(grep -c '^onboard-record:' <<<"$output")" -eq 1 ]
  [ "$(wc -l <<<"$output" | tr -d ' ')" -eq 1 ]
}

@test "hardening (supporting, proves no scenario): a record whose rung is outside the vocabulary is refused" {
  bad_record lax '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"lax","chosen_by":"a","chosen_at":"2026-01-02T03:04:05Z"}}' 'not in the vocabulary'
}

@test "hardening (supporting, proves no scenario): a record that is a symlink is refused and never followed" {
  mk_target
  mkdir -p "$TARGET/.claude"
  printf '%s' '{"schema":"onboarding/v1","harness_release":"v1","legacy":[]}' >"${BATS_TEST_TMPDIR}/elsewhere.json"
  ln -s "${BATS_TEST_TMPDIR}/elsewhere.json" "$(rec_file)"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -q 'symlink' <<<"$output"
  [ -L "$(rec_file)" ]
  [ "$(cat "${BATS_TEST_TMPDIR}/elsewhere.json")" = '{"schema":"onboarding/v1","harness_release":"v1","legacy":[]}' ]
}

@test "hardening (supporting, proves no scenario): usage errors exit 2" {
  mk_target
  rec
  [ "$status" -eq 2 ]
  rec frobnicate
  [ "$status" -eq 2 ]
  rec set-rung --rung adopting
  [ "$status" -eq 2 ]
  rec set-rung --repo
  [ "$status" -eq 2 ]
  rec check --rung adopting
  [ "$status" -eq 2 ]
  rec show
  [ "$status" -eq 2 ]
  rec show --repo "$TARGET" --rung adopting
  [ "$status" -eq 2 ]
  rec rungs --repo "$TARGET"
  [ "$status" -eq 2 ]
  rec validate
  [ "$status" -eq 2 ]
  rec validate --repo "$TARGET" --file x
  [ "$status" -eq 2 ]
  rec show --repo "$TARGET" --bogus
  [ "$status" -eq 2 ]
  rec protects
  [ "$status" -eq 2 ]
  rec protects --gate-file "$TEMPLATE" --repo "$TARGET"
  [ "$status" -eq 2 ]
  rec show --repo "$TARGET" --gate-file "$TEMPLATE"
  [ "$status" -eq 2 ]
  [ ! -e "$TARGET/.claude/onboarding.json" ]
}

@test "hardening (supporting, proves no scenario): a target that is not a directory is refused" {
  rec show --repo "${BATS_TEST_TMPDIR}/nowhere"
  [ "$status" -eq 1 ]
  rec set-rung --repo "${BATS_TEST_TMPDIR}/nowhere" --rung adopting
  [ "$status" -eq 1 ]
  rec check --repo "${BATS_TEST_TMPDIR}/nowhere" --rung adopting
  [ "$status" -eq 1 ]
}

# ---------------------------------------------------------------------------
# The validate-config.sh gate section for the record.
# The section is CUT OUT of validate-config.sh and run in a fixture tree (the
# seam the AB#663/AB#664 tests use), so each mutation below is judged by the
# real section code and nothing else in the linter has to pass.
# ---------------------------------------------------------------------------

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

# @falsifies section:Onboarding record is well-formed (.claude/onboarding.json, REQ-1034)
@test "hardening (supporting, proves no scenario): the onboarding-record gate fails on a missing writer, a misjudging validator, a refused own record and an unprotected template" {
  obr_fixture

  # 1. Clean fixture: passes, and says what it judged.
  obr_run
  [ "$(tail -n 1 <<<"$output")" = "verdict: fail=0" ] \
    && grep -q '^ok:   negative control — record.sh validate judged every built-in onboarding-record fixture correctly' <<<"$output" \
    && grep -qxF 'ok:   templates/gate.json.example protects .claude/onboarding.json' <<<"$output" \
    || { echo "$output" >&2; return 1; }
  if grep -q '^FAIL' <<<"$output"; then echo "$output" >&2; return 1; fi

  # 2. record.sh missing.
  rm "$FX/scripts/onboard/record.sh"
  obr_run
  [ "$(tail -n 1 <<<"$output")" = "verdict: fail=1" ] \
    && grep -q '^FAIL: scripts/onboard/record.sh not found' <<<"$output" \
    || { echo "$output" >&2; return 1; }

  # 3. A validator that accepts everything misjudges a built-in fixture.
  obr_fixture
  printf '%s\n' '#!/usr/bin/env bash' 'exit 0' >"$FX/scripts/onboard/record.sh"
  obr_run
  [ "$(tail -n 1 <<<"$output")" = "verdict: fail=1" ] \
    && grep -q '^FAIL: negative control — record.sh validate' <<<"$output" \
    || { echo "$output" >&2; return 1; }
  if grep -q '^ok:   negative control' <<<"$output"; then echo "$output" >&2; return 1; fi

  # 3b. A validator that refuses every file misjudges a valid fixture.
  # shellcheck disable=SC2016  # the stub's own expansions
  printf '%s\n' '#!/usr/bin/env bash' \
    'for a in "$@"; do case "$a" in validate|--file) ;; *) echo "onboard-record: $a bad" >&2 ;; esac; done' \
    'exit 1' >"$FX/scripts/onboard/record.sh"
  obr_run
  [ "$(tail -n 1 <<<"$output")" = "verdict: fail=1" ] \
    && grep -q '^FAIL: negative control — record.sh validate misjudged the built-in onboarding-record fixture for a chosen rung (want accept, got refuse)' <<<"$output" \
    || { echo "$output" >&2; return 1; }

  # 4. This repository's own record, when present and malformed, is refused.
  obr_fixture
  printf '%s' '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"posture":"x"}' >"$FX/.claude/onboarding.json"
  obr_run
  [ "$(tail -n 1 <<<"$output")" = "verdict: fail=1" ] \
    && grep -q '^FAIL: .claude/onboarding.json is refused by scripts/onboard/record.sh' <<<"$output" \
    || { echo "$output" >&2; return 1; }

  # 5. A well-formed own record passes.
  printf '%s' '{"schema":"onboarding/v1","harness_release":"v1","legacy":[]}' >"$FX/.claude/onboarding.json"
  obr_run
  [ "$(tail -n 1 <<<"$output")" = "verdict: fail=0" ] \
    && grep -qxF 'ok:   .claude/onboarding.json is a well-formed onboarding/v1 record' <<<"$output" \
    || { echo "$output" >&2; return 1; }

  # 6. A template that does not protect the record is refused.
  rm "$FX/.claude/onboarding.json"
  jq '.protected = ["src/**", ".claude/gate.json"]' "$FX/templates/gate.json.example" >"$FX/t.json"
  mv "$FX/t.json" "$FX/templates/gate.json.example"
  obr_run
  [ "$(tail -n 1 <<<"$output")" = "verdict: fail=1" ] \
    && grep -q "^FAIL: record.sh protects does not confirm that templates/gate.json.example covers '.claude/onboarding.json'" <<<"$output" \
    && grep -q "declares no protected pattern covering '.claude/onboarding.json'" <<<"$output" \
    || { echo "$output" >&2; return 1; }

  # 7. Without the edit gate (or its library) the template cannot be judged: FAIL.
  local gone
  for gone in lib.sh gate-tracked-edit.sh; do
    obr_fixture
    rm "$FX/home/hooks/$gone"
    obr_run
    [ "$(tail -n 1 <<<"$output")" = "verdict: fail=1" ] \
      && grep -q "^FAIL: record.sh protects does not confirm" <<<"$output" \
      && grep -q 'cannot judge' <<<"$output" \
      || { echo "without $gone: $output" >&2; return 1; }
  done
}

# The gate reads record.sh's verdicts from a captured output. If it read them
# through `printf | grep -q` under the linter's `set -o pipefail`, a reader that
# exits at its first match would cut the writer off (SIGPIPE, status 141) and a
# refusal would read as an acceptance, or an own record's refusal as well-formed.
# An output far larger than any pipe buffer, with the refusals first, makes that
# cut-off certain rather than a matter of load.
@test "hardening (supporting, proves no scenario): the onboarding-record gate judges a refusal that comes early in an output far larger than a pipe buffer, for a fixture and for the own record" {
  obr_fixture
  mv "$FX/scripts/onboard/record.sh" "$FX/scripts/onboard/real.sh"
  # shellcheck disable=SC2016  # the stub's own expansions
  printf '%s\n' '#!/usr/bin/env bash' \
    'here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"' \
    'out="$(bash "$here/real.sh" "$@" 2>&1)"; rc=$?' \
    'printf "%s\n" "$out"' \
    'awk '"'"'BEGIN { for (i = 0; i < 8000; i++) print "padding line " i " after every verdict" }'"'"'' \
    'exit "$rc"' >"$FX/scripts/onboard/record.sh"

  # A clean fixture set: every verdict is judged right although the output is ~300 KB, several pipe buffers.
  obr_run
  [ "$(tail -n 1 <<<"$output")" = "verdict: fail=0" ] \
    && grep -q '^ok:   negative control — record.sh validate judged every built-in onboarding-record fixture correctly' <<<"$output" \
    || { echo "${output:0:2000}" >&2; return 1; }
  if grep -q '^FAIL' <<<"$output"; then echo "${output:0:2000}" >&2; return 1; fi

  # The own record is malformed: its refusal is printed before the padding, and is seen.
  printf '%s' '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"posture":"x"}' >"$FX/.claude/onboarding.json"
  obr_run
  [ "$(tail -n 1 <<<"$output")" = "verdict: fail=1" ] \
    && grep -q '^FAIL: .claude/onboarding.json is refused by scripts/onboard/record.sh' <<<"$output" \
    || { echo "${output:0:2000}" >&2; return 1; }
  if grep -q '^ok:   .claude/onboarding.json is a well-formed' <<<"$output"; then echo "${output:0:2000}" >&2; return 1; fi
}

# ---------------------------------------------------------------------------
# The edit gate decides whether the record may be written; the floor includes
# what is committed at HEAD; the skill's proposal follows the enforced posture.
# ---------------------------------------------------------------------------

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

@test "hardening (supporting, proves no scenario): an empty, a whitespace, a multi-value or another runner's marker is no marker — the edit gate's own predicate decides" {
  committed_governed
  declare_posture regulated
  local before m; before="$(cksum <"$(rec_file)")"
  for m in '' '   ' '{"id":""} {"id":"AB#1"}' '{"id":"AB#1","runner":"someone-else"}'; do
    printf '%s' "$m" >"$TARGET/.claude/wi-context.json"
    rec set-rung --repo "$TARGET" --rung regulated
    [ "$status" -eq 1 ] || { echo "marker [$m]: exit $status: $output" >&2; return 1; }
    grep -q 'refused by the edit gate' <<<"$output"
    [ "$(cksum <"$(rec_file)")" = "$before" ]
  done
  grep -q 'already has a writer' <<<"$output"
  # The runner's own marker is its grant.
  printf '%s' '{"id":"AB#7","runner":"me"}' >"$TARGET/.claude/wi-context.json"
  export RUNNER_ID=me
  choose regulated
  unset RUNNER_ID
  [ "$status" -eq 0 ]
  rung_is regulated
}

@test "hardening (supporting, proves no scenario): the edit gate's refusal of the record and the record's write are both in the gate's evidence log" {
  # Skipped, and saying so, where the log cannot be written: a green run there
  # has not checked the log.
  gate_log_writable \
    || skip "the gate evidence log under \$HOME cannot be written here (a sandbox forbids that file) — the evidence-log assertions did not run"
  committed_governed
  declare_posture regulated
  printf '%s' '{"id":"AB#1","runner":"someone-else"}' >"$TARGET/.claude/wi-context.json"
  rec set-rung --repo "$TARGET" --rung regulated
  [ "$status" -eq 1 ]
  grep -q '"event":"deny".*"hook":"gate-tracked-edit"' "$HOME/.claude/gate-log.jsonl"
  printf '%s' '{"id":"AB#7","runner":"me"}' >"$TARGET/.claude/wi-context.json"
  export RUNNER_ID=me
  choose regulated
  unset RUNNER_ID
  [ "$status" -eq 0 ]
  grep '"hook":"onboard-record"' "$HOME/.claude/gate-log.jsonl" \
    | grep -q "rung 'regulated' (was 'governed').*work item: AB#7"
}

@test "hardening (supporting, proves no scenario): the first record of a just-written protecting gate.json needs the marker too — the edit gate exempts only writes made while no gate.json exists" {
  mk_target
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -q 'set-rung would be refused' <<<"$output"
  declare_posture adopting
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -q 'refused by the edit gate' <<<"$output"
  [ ! -e "$(rec_file)" ]
  mark
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ]
  choose adopting
  [ "$status" -eq 0 ]
  rung_is adopting
}

@test "hardening (supporting, proves no scenario): check reports the refusals set-rung would add, and says 'already declared' when gate.json holds the rung" {
  mk_target
  declare_posture adopting
  commit_all
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -q 'set-rung would be refused' <<<"$output"
  mark
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ]
  grep -qF "it is already declared in .claude/gate.json; record it with set-rung" <<<"$output"
  ! grep -q 'declare it in' <<<"$output" || false
  git -C "$TARGET" config user.name '   '
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -q 'no git user.name' <<<"$output"
  [ ! -e "$(rec_file)" ]
}

@test "hardening (supporting, proves no scenario): a user.name that is blank once stripped and trimmed is no chooser; one with spaces around it is recorded trimmed" {
  mk_target "$(printf ' \342\200\213 \t ')"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -q 'no git user.name' <<<"$output"
  [ ! -e "$(rec_file)" ]
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  git -C "$TARGET" config user.name '  Ola Operator  '
  choose ungated
  [ "$status" -eq 0 ]
  rung_is ungated
}

@test "hardening (supporting, proves no scenario): a record whose chosen_by is blank is refused" {
  bad_record blank '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"   ","chosen_at":"2026-01-02T03:04:05Z"}}' 'chosen_by'
}

@test "hardening (supporting, proves no scenario): a record whose chosen_by hides Unicode tag characters or a line separator is refused" {
  bad_record tag '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"Kjell󠁁󠁂","chosen_at":"2026-01-02T03:04:05Z"}}' 'chosen_by'
  bad_record lsep '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"a b","chosen_at":"2026-01-02T03:04:05Z"}}' 'chosen_by'
}

@test "hardening (supporting, proves no scenario): tag characters in a user.name are stripped, and show never prints an invisible character in a path" {
  mk_target "$(printf 'Ola\363\240\201\201\363\240\201\202 Operator')"
  choose ungated
  [ "$status" -eq 0 ]
  rung_is ungated
  TARGET="${BATS_TEST_TMPDIR}/t$(printf '\342\200\256')x"
  mk_target
  rec show --repo "$TARGET"
  [ "$status" -eq 0 ]
  ! printf '%s' "$output" | LC_ALL=C grep -qF "$(printf '\342\200\256')" || false
  [ "$(jq -r '.status' <<<"$output")" = "undecided" ]
}

@test "hardening (supporting, proves no scenario): a run killed by SIGPIPE leaves no lock behind" {
  mk_target
  put_record governed
  # `true` reads nothing and exits at once, so the refusal's first line hits a
  # closed pipe while the lock is held.
  bash "$RECORD_SH" set-rung --repo "$TARGET" --rung ungated 2>&1 | true
  [ ! -e "$TARGET/.claude/.onboarding.json.lock" ]
  ONBOARD_RECORD_LOCK_TRIES=1 rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 3 ]
}

@test "hardening (supporting, proves no scenario): a lock whose process is gone is broken; a live holder's is not; a lock holding anything else is refused" {
  mk_target
  local lk="$TARGET/.claude/.onboarding.json.lock" dead
  mkdir -p "$lk"
  sh -c 'exit 0' &
  dead=$!
  wait "$dead" || true
  printf '%s\n' "$dead" >"$lk/pid"
  export ONBOARD_RECORD_LOCK_TRIES=3
  choose ungated
  [ "$status" -eq 0 ]
  rung_is ungated
  [ ! -e "$lk" ]
  mkdir "$lk"
  printf '%s\n' "$$" >"$lk/pid"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -q 'another onboarding holds' <<<"$output"
  [ "$(cat "$lk/pid")" = "$$" ]
  rm -rf "$lk"
  mkdir "$lk"
  : >"$lk/README"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -q 'holds files this script never writes' <<<"$output"
  [ -e "$lk/README" ]
  unset ONBOARD_RECORD_LOCK_TRIES
}

# @verifies REQ-1034
@test "REQ-1034: A lower rung is not reached through onboarding - deleting the record in the work tree does not lower the floor its committed version holds (exit 3, record and declaration unchanged)" {
  committed_governed
  # An uncommitted lowering of the declaration and deletion of the record.
  declare_posture adopting
  rm "$(rec_file)"
  mark
  local before posture; before="$(snapshot)"
  posture="$(bash "$RESOLVER_SH" --repo "$TARGET" | jq -S -c 'del(.gate_file)')"
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  grep -qF "the rung 'governed' that the committed record (HEAD:.claude/onboarding.json) holds" <<<"$output"
  grep -q 'Demotion and promotion' <<<"$output"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  [ "$(snapshot)" = "$before" ]
  [ "$(bash "$RESOLVER_SH" --repo "$TARGET" | jq -S -c 'del(.gate_file)')" = "$posture" ]
  [ "$(git -C "$TARGET" show HEAD:.claude/onboarding.json | jq -r '.governance.rung')" = "governed" ]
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

# @verifies REQ-1034
@test "REQ-1034: A lower rung is not reached through onboarding - moving HEAD to an orphan branch carrying the lowered declaration does not lower the floor (exit 3, even with the marker)" {
  committed_governed
  declare_posture adopting
  rm "$(rec_file)"
  git -C "$TARGET" checkout -q --orphan scratch
  mark
  assert_lowering_refused
}

# @verifies REQ-1034
@test "REQ-1034: A lower rung is not reached through onboarding - moving HEAD to an earlier commit that never held the rung does not lower the floor (exit 3, even with the marker)" {
  mk_target
  : >"$TARGET/README"
  commit_all
  onboard governed
  [ "$status" -eq 0 ]
  commit_all
  git -C "$TARGET" checkout -q --detach HEAD~1
  [ ! -e "$(rec_file)" ]
  declare_posture adopting
  mark
  assert_lowering_refused
}

# commit_name PATH CONTENT — commit a file under PATH (spelled as given, however
# the filesystem would fold it) without writing it to the work tree.
commit_name() {
  local blob
  blob="$(printf '%s' "$2" | git -C "$TARGET" hash-object -w --stdin)"
  git -C "$TARGET" update-index --add --cacheinfo "100644,$blob,$1"
  git -C "$TARGET" -c user.email=o@example.invalid -c commit.gpgsign=false commit -qm c
}

# fs_folds — the filesystem under the test folds letter case (macOS's default).
fs_folds() { [ "$TARGET/.GIT" -ef "$TARGET/.git" ]; }

# AB#1068 — the other routes that move HEAD, or the names it is read by. Each is
# the Given of assert_lowering_refused: the governed rung is committed, the work
# tree carries the lowered declaration with no record, the marker is present.

@test "hardening (supporting, proves no scenario): pointing HEAD at an unborn branch does not lower the floor, and the refusal names the branch that holds it" {
  committed_governed
  declare_posture adopting
  rm "$(rec_file)"
  git -C "$TARGET" symbolic-ref HEAD refs/heads/nowhere
  mark
  assert_lowering_refused
  rec check --repo "$TARGET" --rung adopting
  grep -qF 'refs/heads/' <<<"$output"
}

@test "hardening (supporting, proves no scenario): a replace ref over HEAD's tree does not hide the committed floor" {
  committed_governed
  declare_posture adopting
  rm "$(rec_file)"
  git -C "$TARGET" replace -f "$(git -C "$TARGET" rev-parse 'HEAD^{tree}')" "$(git -C "$TARGET" mktree </dev/null)"
  # The replacement is in force for git here: HEAD's tree reads as empty.
  [ -z "$(git -C "$TARGET" ls-tree HEAD)" ]
  mark
  assert_lowering_refused
}

@test "hardening (supporting, proves no scenario): a replace ref over HEAD's commit does not hide the committed floor" {
  committed_governed
  declare_posture adopting
  rm "$(rec_file)"
  local empty
  empty="$(git -C "$TARGET" -c user.email=o@example.invalid commit-tree -m empty "$(git -C "$TARGET" mktree </dev/null)")"
  git -C "$TARGET" replace -f HEAD "$empty"
  mark
  assert_lowering_refused
}

@test "hardening (supporting, proves no scenario): the remote default branch is part of the floor — a local branch reset to an older commit does not lower it" {
  local origin="${BATS_TEST_TMPDIR}/origin"
  TARGET="$origin"
  mk_target
  : >"$TARGET/README"
  commit_all
  onboard governed
  [ "$status" -eq 0 ]
  commit_all
  TARGET="${BATS_TEST_TMPDIR}/target"
  git clone -q "$origin" "$TARGET"
  git -C "$TARGET" config user.name "Ola Operator"
  git -C "$TARGET" checkout -q -B "$(git -C "$TARGET" symbolic-ref --short HEAD)" HEAD~1
  [ ! -e "$(rec_file)" ]
  declare_posture adopting
  mark
  assert_lowering_refused
  rec check --repo "$TARGET" --rung adopting
  grep -qF 'refs/remotes/origin/HEAD' <<<"$output"
}

@test "hardening (supporting, proves no scenario): another local branch that still holds the rung keeps the floor, and one that holds a lower rung does not lower it" {
  committed_governed
  git -C "$TARGET" branch keep
  # The current branch is lowered and committed; `keep` still holds governed.
  rm "$(rec_file)"
  declare_posture adopting
  commit_all
  mark
  assert_lowering_refused
  rec check --repo "$TARGET" --rung adopting
  grep -qF 'refs/heads/keep' <<<"$output"
  # Once the branch that holds it is gone, the lowering committed on the rest stands.
  git -C "$TARGET" branch -q -D keep
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ]
}

# DEFERRED: AB#1086 (R11 test-title-overclaims)
@test "hardening (supporting, proves no scenario): an unborn HEAD with a tag on the governed commit takes its floor from the tag, and one whose only refs name no commit is a refusal that names them" {
  committed_governed
  local tree; tree="$(git -C "$TARGET" rev-parse 'HEAD^{tree}')"
  git -C "$TARGET" tag floor-tag
  git -C "$TARGET" symbolic-ref HEAD refs/heads/nowhere
  git -C "$TARGET" branch -q -D "$(git -C "$TARGET" for-each-ref --format='%(refname:short)' refs/heads | head -1)"
  lowered_in_tree
  local before; before="$(snapshot)"
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  grep -qF 'refs/tags/floor-tag' <<<"$output"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  [ "$(snapshot)" = "$before" ]
  # A tag of a tree names no commit: nothing there to read, and the repository is not brand-new.
  git -C "$TARGET" tag -d floor-tag >/dev/null
  git -C "$TARGET" tag tree-tag "$tree"
  rm -rf "$TARGET/.git/logs"
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  [ "$(snapshot)" = "$before" ]
}

# DEFERRED: AB#1086 (CR-8 tie-test-same-tree)
@test "hardening (supporting, proves no scenario): a tie between HEAD and another branch is named HEAD, at the same commit and at a different one" {
  committed_governed
  git -C "$TARGET" branch keep
  declare_posture adopting
  rm "$(rec_file)"
  mark
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  grep -qF '(HEAD:.claude/onboarding.json)' <<<"$output"
  ! grep -qF 'refs/heads/keep' <<<"$output" || false
  # HEAD moves on to a commit of its own; `keep` holds the same level at the old one.
  git -C "$TARGET" -c user.email=o@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m next
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  grep -qF '(HEAD:.claude/onboarding.json)' <<<"$output"
  ! grep -qF 'refs/heads/keep' <<<"$output" || false
}

@test "hardening (supporting, proves no scenario): a branch that does not name a commit is a refusal, not a zero, and nothing is written" {
  committed_governed
  # update-ref refuses a non-commit under refs/heads, so the loose ref is written by hand.
  git -C "$TARGET" rev-parse 'HEAD^{tree}' >"$TARGET/.git/refs/heads/treeref"
  declare_posture adopting
  rm "$(rec_file)"
  mark
  local before; before="$(snapshot)"
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -qF 'refs/heads/treeref' <<<"$output"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  [ "$(snapshot)" = "$before" ]
  [ ! -e "$(rec_file)" ]
}

@test "hardening (supporting, proves no scenario): a dangling refs/remotes/origin/HEAD is skipped, and the floor still holds from the other refs" {
  committed_governed
  git -C "$TARGET" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/gone
  declare_posture adopting
  rm "$(rec_file)"
  mark
  assert_lowering_refused
  # Not a refusal of its own: the rung the floor holds is still recordable.
  declare_posture governed
  rec check --repo "$TARGET" --rung governed
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): with several branches present, recording the same rung or a higher one still works, and a branch at a lower rung does not hold it back" {
  mk_target
  : >"$TARGET/README"
  commit_all
  git -C "$TARGET" branch old-ungated
  onboard adopting
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  commit_all
  git -C "$TARGET" branch keep-adopting
  # The same rung again, with branches at the old and at the same level: unchanged.
  mark
  local before; before="$(snapshot)"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(snapshot)" = "$before" ]
  # A higher rung is reached the ordinary way.
  declare_posture regulated
  choose regulated
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  rung_is regulated
}

@test "hardening (supporting, proves no scenario): a brand-new repository with no commit and no ref still records, gated or not" {
  mk_target
  onboard adopting
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  rung_is adopting
  TARGET="${BATS_TEST_TMPDIR}/t-new-ungated"
  mk_target
  choose ungated
  [ "$status" -eq 0 ]
  rung_is ungated
}

@test "hardening (supporting, proves no scenario): a committed gate.json spelled with a look-alike of an ASCII letter holds the floor, whatever the filesystem (SR-23)" {
  mk_target
  : >"$TARGET/README"
  commit_all
  commit_name '.claude/gate.jſon' '{"governance":"governed","protected":["src/**",".claude/gate.json"]}'
  declare_posture adopting
  mark
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  grep -q 'Demotion and promotion' <<<"$output"
  grep -qF "the rung 'governed' that the committed .claude/gate.json (HEAD) declares" <<<"$output"
}

@test "hardening (supporting, proves no scenario): on a case-folding filesystem a committed gate.json spelled with a look-alike letter does not lower the floor when the work tree holds the lowered one" {
  mk_target
  fs_folds || skip "the filesystem does not fold case, so gate.jſon is not gate.json here"
  mkdir -p "$TARGET/.claude"
  printf '%s' '{"governance":"governed","protected":["src/**",".claude/gate.json"]}' >"$TARGET/.claude/gate.jſon"
  commit_all
  [ -e "$TARGET/.claude/gate.json" ]
  rm "$TARGET/.claude/gate.jſon"
  declare_posture adopting
  mark
  assert_lowering_refused
}

@test "hardening (supporting, proves no scenario): the ASCII names APFS folds onto are exactly the ones CaseFolding.txt gives — U+017F to s and U+212A to k, and nothing else" {
  command -v python3 >/dev/null || skip "python3 is needed to enumerate the case foldings"
  local want got
  want="$(python3 -I -c '
import unicodedata
for c in range(0x110000):
    ch = chr(c)
    f = ch.casefold()
    if not ch.isascii() and len(f) == 1 and f.isascii() and f.isalpha():
        print(c, ord(f))')"
  [ "$want" = "$(printf '383 115\n8490 107')" ]
  # ... and record.sh folds exactly those pairs, no others.
  got="$(grep -F 'def ascii_fold:' "$RECORD_SH" | grep -o '\. == [0-9]* then [0-9]*' | sed 's/^\. == //; s/ then / /')"
  [ "$got" = "$want" ] || { echo "record.sh folds: $got" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): a .CLAUDE file unrelated to the harness does not block onboarding on a case-sensitive filesystem (CR-35)" {
  mk_target
  fs_folds && skip "the filesystem folds case, so .CLAUDE is .claude here"
  : >"$TARGET/README"
  commit_all
  commit_name '.CLAUDE' 'notes'
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  choose ungated
  [ "$status" -eq 0 ]
  rung_is ungated
}

@test "hardening (supporting, proves no scenario): a committed file named .CLAUDE is refused where the filesystem folds case, and one named exactly .claude is refused everywhere" {
  mk_target
  : >"$TARGET/README"
  commit_all
  if fs_folds; then
    commit_name '.CLAUDE' 'notes'
    rec check --repo "$TARGET" --rung ungated
    [ "$status" -eq 1 ]
    grep -qF 'is not a directory (mode 100644)' <<<"$output"
  fi
  TARGET="${BATS_TEST_TMPDIR}/t-exact"
  mk_target
  commit_name '.claude' 'notes'
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -qF 'is not a directory (mode 100644)' <<<"$output"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  [ ! -e "$(rec_file)" ]
}

@test "hardening (supporting, proves no scenario): a protected array that holds an empty or non-string entry is refused, work tree and committed — the floor never reads it as gated" {
  local bad
  for bad in '[""]' '[1]' '[null]' '[{}]'; do
    TARGET="${BATS_TEST_TMPDIR}/t-prot"; rm -rf "$TARGET"
    mk_target
    put_gate "{\"governance\":\"regulated\",\"protected\":${bad}}"
    rec check --repo "$TARGET" --rung adopting
    [ "$status" -eq 1 ] || { echo "work tree $bad: $status $output" >&2; return 1; }
    grep -qF 'cannot be resolved' <<<"$output"
    [ ! -e "$(rec_file)" ]
    commit_all
    rm "$TARGET/.claude/gate.json"
    rec check --repo "$TARGET" --rung adopting
    [ "$status" -eq 1 ] || { echo "committed $bad: $status $output" >&2; return 1; }
    grep -qF 'the committed .claude/gate.json (HEAD) cannot be resolved' <<<"$output"
  done
}

@test "hardening (supporting, proves no scenario): on an orphan branch with the record deleted, recording the declaration the floor already holds still needs the marker" {
  committed_governed
  declare_posture governed
  rm "$(rec_file)"
  git -C "$TARGET" checkout -q --orphan scratch
  rec set-rung --repo "$TARGET" --rung governed
  [ "$status" -eq 1 ]
  grep -q 'refused by the edit gate' <<<"$output"
  [ ! -e "$(rec_file)" ]
  rec check --repo "$TARGET" --rung governed
  [ "$status" -eq 1 ]
}

@test "hardening (supporting, proves no scenario): deleting a committed gate.json in the work tree lowers nothing — explicit, defaulted, or committed under another letter case" {
  mk_target
  put_gate '{"governance":"governed","protected":["src/**",".claude/gate.json"]}'
  commit_all
  rm "$TARGET/.claude/gate.json"
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 3 ]
  grep -qF "the rung 'governed' that the committed .claude/gate.json (HEAD) declares" <<<"$output"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 3 ]
  [ ! -e "$(rec_file)" ]

  TARGET="${BATS_TEST_TMPDIR}/t-default"
  mk_target
  put_gate '{"protected":["src/**"]}'
  commit_all
  rm "$TARGET/.claude/gate.json"
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  grep -qF "the most-governed default 'regulated' that the committed .claude/gate.json (HEAD) resolves to" <<<"$output"

  TARGET="${BATS_TEST_TMPDIR}/t-case"
  mk_target
  mkdir -p "$TARGET/.claude"
  printf '%s' '{"governance":"governed","protected":["src/**"]}' >"$TARGET/.claude/Gate.json"
  commit_all
  rm "$TARGET/.claude/Gate.json"
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 3 ]
}

@test "hardening (supporting, proves no scenario): a HEAD git cannot read, or a committed record or gate.json that does not validate, is a refusal, never a zero" {
  local ref
  mk_target
  put_gate '{"governance":"governed","protected":["src/**"]}'
  commit_all
  rm "$TARGET/.claude/gate.json"
  ref="$(git -C "$TARGET" symbolic-ref HEAD)"
  printf 'garbage\n' >"$TARGET/.git/$ref"
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -q 'HEAD of .* cannot be read' <<<"$output"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  [ ! -e "$(rec_file)" ]

  TARGET="${BATS_TEST_TMPDIR}/t-badrec"
  mk_target
  mkdir -p "$TARGET/.claude"
  printf '%s' '{"schema":"onboarding/v0","harness_release":"v1","legacy":[]}' >"$(rec_file)"
  commit_all
  rm "$(rec_file)"
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -qF 'the committed record (HEAD:.claude/onboarding.json) does not declare schema' <<<"$output"

  TARGET="${BATS_TEST_TMPDIR}/t-badgate"
  mk_target
  put_gate '{not json'
  commit_all
  rm "$TARGET/.claude/gate.json"
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -qF 'the committed .claude/gate.json (HEAD) cannot be resolved' <<<"$output"
}

@test "hardening (supporting, proves no scenario): a gate.json that cannot be resolved on a branch whose name is a shell command is refused with advice that names the blob, not the branch - running the advice runs nothing the pusher chose (OOS-1)" {
  mk_target
  printf 'x\n' >"$TARGET/readme"
  commit_all
  local home_branch hostile='x$(touch${IFS}pwned)'
  home_branch="$(git -C "$TARGET" symbolic-ref --short HEAD)"
  git -C "$TARGET" checkout -q -b "$hostile"
  put_gate '{not json'
  commit_all
  git -C "$TARGET" checkout -q "$home_branch"
  [ ! -e "$TARGET/.claude/gate.json" ]

  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -qF 'cannot be resolved' <<<"$output"
  # The ref is named in prose; the command to run holds only the blob's id.
  local advice
  advice="$(sed -n 's/.*(run: \(git -C .* cat-file blob [0-9a-f]\{40,64\}\) > <file>;.*/\1/p' <<<"$output")"
  [ -n "$advice" ] || { echo "no blob-id advice in: $output" >&2; return 1; }
  ! grep -qF '$(' <<<"$advice" || false
  # Run the advice exactly as printed: it shows the broken gate.json and runs nothing else.
  local scratch="${BATS_TEST_TMPDIR}/run-advice"
  mkdir -p "$scratch"
  ( cd "$scratch" && bash -c "$advice" ) >"$scratch/out"
  [ "$(cat "$scratch/out")" = '{not json' ]
  [ ! -e "$scratch/pwned" ]
  [ ! -e "$TARGET/pwned" ]
}

@test "hardening (supporting, proves no scenario): a gate.json with a governance key but no protected path is ungated — ungated is not a lowering there, and no other rung is recorded for it" {
  mk_target
  put_gate '{"governance":"regulated","protected":[]}'
  rec show --repo "$TARGET"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.posture | [.gated, .declared_rung, .effective_rung, .effective_level, .source]' <<<"$output")" = '[false,"ungated","ungated","R0","none"]' ]
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 0 ]
  grep -q 'already declared' <<<"$output"
  rec set-rung --repo "$TARGET" --rung regulated
  [ "$status" -eq 1 ]
  grep -q 'declares no protected path' <<<"$output"
  [ ! -e "$(rec_file)" ]
  choose ungated
  [ "$status" -eq 0 ]
  rung_is ungated
  rec show --repo "$TARGET"
  [ "$(jq -r '.consistent' <<<"$output")" = "true" ]
}

@test "hardening (supporting, proves no scenario): a protected glob whose non-ASCII spelling folds onto the record protects it — the edit gate's fold-aware match decides" {
  mk_target
  put_gate "$(printf '{"governance":"adopting","protected":[".claude/gate.json",".claude/onboarding.j\305\277on"]}')"
  commit_all
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -q 'refused by the edit gate' <<<"$output"
  [ ! -e "$(rec_file)" ]
  rec protects --gate-file "$TARGET/.claude/gate.json"
  [ "$status" -eq 0 ]
  mark
  choose adopting
  [ "$status" -eq 0 ]
  rung_is adopting
}

@test "hardening (supporting, proves no scenario): a symlinked gate.json is refused by every subcommand — the floor never comes from a file outside the repository" {
  mk_target
  mkdir -p "$TARGET/.claude"
  printf '%s' '{"governance":"regulated","protected":["src/**"]}' >"${BATS_TEST_TMPDIR}/outside-gate.json"
  ln -s "${BATS_TEST_TMPDIR}/outside-gate.json" "$TARGET/.claude/gate.json"
  local c
  for c in check set-rung; do
    rec "$c" --repo "$TARGET" --rung regulated
    [ "$status" -eq 1 ]
    grep -q 'gate.json is a symlink' <<<"$output"
  done
  rec show --repo "$TARGET"
  [ "$status" -eq 1 ]
  rec validate --repo "$TARGET"
  [ "$status" -eq 1 ]
  rec protects --gate-file "$TARGET/.claude/gate.json"
  [ "$status" -eq 1 ]
  grep -q 'symlink' <<<"$output"
  [ ! -e "$(rec_file)" ]
}

@test "hardening (supporting, proves no scenario): --help prints the whole Exit paragraph" {
  rec --help
  [ "$status" -eq 0 ]
  grep -q '^Usage:' <<<"$output"
  grep -q '2 usage; 3 refused: the choice would' <<<"$output"
  grep -q '^lower the rung\.$' <<<"$output"
}

@test "hardening (supporting, proves no scenario): the skill proposes the rung a gated repository already enforces, and says why" {
  sentence 'A gated `gate\.json` without a `governance` key\*\* \(`posture\.source: "default-most-governed"`\)\. The resolver already enforces `regulated` there by default, so propose `regulated`, say so, and STOP for the Operator.s answer'
  sentence 'going lower is a reviewed work item \(AB#745\), not an onboarding answer'
  sentence 'This narrows REQ-1034'
}

@test "hardening (supporting, proves no scenario): the declare step protects the record in an existing gate.json too" {
  sentence 'Where `gate\.json` already exists and does not yet list `\.claude/onboarding\.json` in `protected`, add it in the same tracked edit'
}

@test "hardening (supporting, proves no scenario): nobody is told to hand-edit the record — a demotion removes it, and a stale record is refreshed only on the Operator's own choice" {
  ! cat "$SKILL" "$DOCS" | tr "\n" " " | tr -s " " | grep -qiE "edits? the record (by hand|in the same)" || false
  sentence 'the work item that lowers the declaration removes the record in the same reviewed change'
  sentence 'only when the Operator, shown the stale record, chooses that rung'
  tr "\n" " " <"$DOCS" | tr -s " " | grep -q "removes the record in the same reviewed change"
}

@test "hardening (supporting, proves no scenario): the marker is stated as a process guard the runner can satisfy, not a boundary" {
  ! grep -qF 'exactly as an edit-tool write would' "$RECORD_SH" "$SKILL" "$DOCS" || false
  grep -q 'PROCESS GUARD, NOT A BOUNDARY' "$RECORD_SH"
  sentence 'The marker is a process guard the runner can satisfy, not a boundary'
  tr "\n" " " <"$DOCS" | tr -s " " | grep -q "process guard the runner can satisfy, not a boundary"
}

# ---------------------------------------------------------------------------
# Review round 3: the edit gate's answer is read strictly; .claude is a plain
# directory of the repository, now and at HEAD; committed names are exact; the
# character set does not depend on jq's Unicode tables; the lock break has one
# winner; the skill says where the marker's id comes from.
# ---------------------------------------------------------------------------

# broken_gate — the fixture's edit gate with a syntax error on its second line:
# bash exits 2 on it, the same status as a deny.
broken_gate() {
  local g="$FX/home/hooks/gate-tracked-edit.sh"
  { sed -n '1p' "$g"; printf 'fi\n'; sed '1d' "$g"; } >"$g.broken"
  mv "$g.broken" "$g"
}

@test "hardening (supporting, proves no scenario): an edit gate that exits 2 without its BLOCKED: line has crashed, not refused — protects does not report protection, check and set-rung cannot ask it" {
  obr_fixture
  broken_gate
  run bash "$FX/home/hooks/gate-tracked-edit.sh" </dev/null
  [ "$status" -eq 2 ]
  ! grep -q '^BLOCKED:' <<<"$output" || false
  local fx_rec="$FX/scripts/onboard/record.sh"
  run bash "$fx_rec" protects --gate-file "$TEMPLATE"
  [ "$status" -eq 1 ]
  grep -q 'without its BLOCKED: line' <<<"$output"
  grep -q 'cannot judge' <<<"$output"
  mk_target
  declare_posture adopting
  commit_all
  mark
  run bash "$fx_rec" check --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -q 'without its BLOCKED: line' <<<"$output"
  run bash "$fx_rec" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -q 'without its BLOCKED: line' <<<"$output"
  grep -q 'whether the record may be written is unknown' <<<"$output"
  [ ! -e "$(rec_file)" ]
  # The template check of validate-config.sh fails with it.
  obr_run
  [ "$(tail -n 1 <<<"$output")" = "verdict: fail=1" ] \
    && grep -q "^FAIL: record.sh protects does not confirm" <<<"$output" \
    || { echo "$output" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): a gate.json the edit gate cannot parse is no allowance — the gate fails open on it, so check and set-rung refuse" {
  mk_target
  put_gate '{"protected":"x"}'
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -q 'allows every write it cannot parse' <<<"$output"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -q 'allows every write it cannot parse' <<<"$output"
  [ ! -e "$(rec_file)" ]
}

@test "hardening (supporting, proves no scenario): check's dry run sees the user's global git configuration — where only safe.directory lets git in, check refuses what set-rung refuses" {
  mk_target
  declare_posture adopting
  commit_all
  # git's ownership check, forced: the repository reads as another user's, and
  # only the global safe.directory lets git into it.
  unset GIT_CONFIG_GLOBAL
  printf '[safe]\n\tdirectory = *\n' >"$HOME/.gitconfig"
  export GIT_TEST_ASSUME_DIFFERENT_OWNER=1
  if HOME="${BATS_TEST_TMPDIR}/nohome" git -C "$TARGET" rev-parse --show-toplevel >/dev/null 2>&1; then
    skip "this git does not honour GIT_TEST_ASSUME_DIFFERENT_OWNER — the ownership divergence cannot be staged"
  fi
  git -C "$TARGET" rev-parse --show-toplevel >/dev/null
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -q 'set-rung would be refused' <<<"$output"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -q 'refused by the edit gate' <<<"$output"
  [ ! -e "$(rec_file)" ]
  mark
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ]
  choose adopting
  [ "$status" -eq 0 ]
  rung_is adopting
}

@test "hardening (supporting, proves no scenario): a .claude that is a repository of its own — planted git init, or a .git file — is refused; the edit gate would look for its gate.json inside it" {
  committed_governed
  declare_posture regulated
  local before; before="$(cksum <"$(rec_file)")"
  git init -q "$TARGET/.claude"
  local c
  for c in check set-rung; do
    rec "$c" --repo "$TARGET" --rung regulated
    [ "$status" -eq 1 ] || { echo "$c: exit $status: $output" >&2; return 1; }
    grep -q 'holds a .git of its own' <<<"$output"
  done
  [ "$(cksum <"$(rec_file)")" = "$before" ]
  rm -rf "$TARGET/.claude/.git"
  printf 'gitdir: %s\n' "${BATS_TEST_TMPDIR}/elsewhere.git" >"$TARGET/.claude/.git"
  rec set-rung --repo "$TARGET" --rung regulated
  [ "$status" -eq 1 ]
  grep -q 'holds a .git of its own' <<<"$output"
  [ "$(cksum <"$(rec_file)")" = "$before" ]
}

@test "hardening (supporting, proves no scenario): a .claude committed as a submodule (a gitlink) at HEAD is refused, never skipped — the floor is not judged without it" {
  mk_target
  git -C "$TARGET" -c user.email=o@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m init
  git -C "$TARGET" update-index --add --cacheinfo "160000,$(git -C "$TARGET" rev-parse HEAD),.claude"
  git -C "$TARGET" -c user.email=o@example.invalid -c commit.gpgsign=false commit -qm submodule
  [ "$(git -C "$TARGET" ls-tree HEAD .claude | cut -d' ' -f1)" = "160000" ]
  # The work tree's .claude is a plain directory declaring a lower rung that
  # does not protect the record.
  put_gate '{"governance":"adopting","protected":[".claude/gate.json"]}'
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -qF 'the committed .claude (HEAD) is not a directory (mode 160000)' <<<"$output"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  [ ! -e "$(rec_file)" ]
}

@test "hardening (supporting, proves no scenario): committed names are matched exactly but for ASCII case — non-ASCII files at the root or in .claude are not a record or a gate.json" {
  mk_target
  mkdir -p "$TARGET/文档" "$TARGET/.claude"
  printf '{}' >"$TARGET/文档/配置.json"
  printf '{}' >"$TARGET/.claude/設定.json"
  commit_all
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 0 ]
  choose ungated
  [ "$status" -eq 0 ]
  rung_is ungated
}

@test "hardening (supporting, proves no scenario): a chosen_by with an emoji's variation selector, or a character newer than this jq's Unicode tables, is a valid record; a name chosen now is recorded without the selector" {
  printf '%s' '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"Ola ❤️","chosen_at":"2026-01-02T03:04:05Z"}}' >"${BATS_TEST_TMPDIR}/vs.json"
  printf '%s' '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"Ola 🫨","chosen_at":"2026-01-02T03:04:05Z"}}' >"${BATS_TEST_TMPDIR}/new.json"
  rec validate --file "${BATS_TEST_TMPDIR}/vs.json" --file "${BATS_TEST_TMPDIR}/new.json"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ -z "$output" ]
  mk_target "$(printf 'Ola \342\235\244\357\270\217')"
  choose ungated
  [ "$status" -eq 0 ]
  [ "$(jq -r '.governance.chosen_by' "$(rec_file)")" = "$(printf 'Ola \342\235\244')" ]
}

@test "hardening (supporting, proves no scenario): a chosen_by of variation selectors only is blank; a noncharacter or a private-use character is refused" {
  bad_record vsonly '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"️ ︎","chosen_at":"2026-01-02T03:04:05Z"}}' 'chosen_by'
  bad_record nonchar '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"a﷐b","chosen_at":"2026-01-02T03:04:05Z"}}' 'chosen_by'
  bad_record privuse '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"ab","chosen_at":"2026-01-02T03:04:05Z"}}' 'chosen_by'
  TARGET="${BATS_TEST_TMPDIR}/t-vs"
  mk_target "$(printf '\357\270\217 \357\270\216')"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -q 'no git user.name' <<<"$output"
  [ ! -e "$(rec_file)" ]
}

@test "hardening (supporting, proves no scenario): an empty lock directory older than a moment is a holder killed before it wrote its PID — broken, and the record written" {
  mk_target
  local lk="$TARGET/.claude/.onboarding.json.lock"
  mkdir -p "$lk"
  touch -t 200001010000 "$lk"
  ONBOARD_RECORD_LOCK_TRIES=3 choose ungated
  [ "$status" -eq 0 ]
  grep -q 'broke a stale lock' <<<"$output"
  rung_is ungated
  [ "$(ls -A "$TARGET/.claude")" = "onboarding.json" ]
}

@test "hardening (supporting, proves no scenario): several waiters on a dead holder's lock — exactly one breaks it, and no lock or moved-aside lock is left" {
  mk_target
  local lk="$TARGET/.claude/.onboarding.json.lock" dead i n pids=()
  mkdir -p "$lk"
  sh -c 'exit 0' &
  dead=$!
  wait "$dead" || true
  printf '%s\n' "$dead" >"$lk/pid"
  for i in 1 2 3 4 5 6; do
    bash "$RECORD_SH" set-rung --repo "$TARGET" --rung ungated >"${BATS_TEST_TMPDIR}/w$i.out" 2>&1 &
    pids+=("$!")
  done
  for i in "${!pids[@]}"; do
    wait "${pids[$i]}" || true
  done
  n="$(cat "${BATS_TEST_TMPDIR}"/w*.out | grep -c 'broke a stale lock' || true)"
  [ "$n" -eq 1 ] || { cat "${BATS_TEST_TMPDIR}"/w*.out >&2; return 1; }
  rec validate --repo "$TARGET"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.governance.rung' "$(rec_file)")" = ungated ]
  [ "$(ls -A "$TARGET/.claude")" = "onboarding.json" ] \
    || { ls -lA "$TARGET/.claude" >&2; cat "${BATS_TEST_TMPDIR}"/w*.out >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): the skill says where the onboarding work item's id comes from before the marker is written — step 3's mode, settled first" {
  sentence '\*\*Where that id comes from:\*\* the onboarding.s own work item, in the tracking mode step 3 declares\. So for any rung but `ungated`, settle step 3.s mode question with the Operator first, before `check`'
  sentence 'the onboarding.s entry in `docs/exec-plan\.md`, seeded now from `templates/exec-plan\.md`'
  sentence 'In `board` mode the id is the board item that tracks this onboarding'
  sentence 'If the Operator has no durable id to give, STOP: a gated rung is not declared without one'
  # Step 3 does not ask a second time.
  awk '/^## 3\. /{f=1} f&&/^## 4\. /{exit} f' "$SKILL" | tr '\n' ' ' | tr -s ' ' \
    | grep -qF 'If step 2 declared a gated rung, the mode was settled there, before the marker was written'
}

@test "hardening (supporting, proves no scenario): a commit at HEAD is not called a review — the floor follows what is committed" {
  ! cat "$RECORD_SH" "$SKILL" "$DOCS" | tr '\n#' '  ' | tr -s ' ' | grep -qE 'until a reviewed change commits|That commit is a reviewed change' || false
  grep -q 'The floor follows' "$RECORD_SH"
  sentence 'The floor follows what is committed at HEAD, not what was reviewed'
  tr '\n' ' ' <"$DOCS" | tr -s ' ' | grep -q 'The floor follows what is committed'
}

# ---------------------------------------------------------------------------
# AB#1068, round 2 — the routes by which a session moves, deletes or hides the
# refs the floor is read from, with no commit that lowers anything. Each is the
# Given of the scenario: the governed rung was committed (GOV), the work tree
# carries the lowered declaration with no record, the marker is present.
# ---------------------------------------------------------------------------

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

@test "hardening (supporting, proves no scenario): resetting the only branch to an earlier commit does not lower the floor — the reflog holds the commit it was moved off, and the refusal names it (SR-1, CR-1)" {
  floor_history
  git -C "$TARGET" reset -q --hard HEAD~1
  lowered_in_tree
  assert_lowering_refused
  rec check --repo "$TARGET" --rung adopting
  grep -qF "$GOV" <<<"$output"
}

@test "hardening (supporting, proves no scenario): with the reftable backend, which keeps no reflog files, resetting the only branch is still read from the reflog (SR-1)" {
  git init -q --ref-format=reftable "${BATS_TEST_TMPDIR}/probe" 2>/dev/null || skip "this git has no reftable backend"
  mkdir -p "$TARGET"
  git -C "$TARGET" init -q --ref-format=reftable
  floor_history
  [ ! -d "$TARGET/.git/logs" ]
  git -C "$TARGET" reset -q --hard HEAD~1
  lowered_in_tree
  assert_lowering_refused
}

@test "hardening (supporting, proves no scenario): moving the only branch with checkout -B to an earlier commit does not lower the floor (SR-1)" {
  floor_history
  git -C "$TARGET" checkout -q -f -B "$BRANCH" HEAD~1
  lowered_in_tree
  assert_lowering_refused
}

@test "hardening (supporting, proves no scenario): a tag on the governed commit holds the floor after the branch is deleted and its reflogs are gone (SR-1)" {
  floor_history
  git -C "$TARGET" tag keep-tag
  git -C "$TARGET" checkout -q --detach HEAD~1
  git -C "$TARGET" branch -q -D "$BRANCH"
  rm -rf "$TARGET/.git/logs"
  lowered_in_tree
  assert_lowering_refused
  rec check --repo "$TARGET" --rung adopting
  grep -qF 'refs/tags/keep-tag' <<<"$output"
}

@test "hardening (supporting, proves no scenario): a remote-tracking branch holds the floor after the origin default is unset, the local branch reset and the reflogs deleted (SR-1)" {
  local origin="${BATS_TEST_TMPDIR}/origin"
  TARGET="$origin"
  floor_history
  TARGET="${BATS_TEST_TMPDIR}/target"
  git clone -q "$origin" "$TARGET"
  git -C "$TARGET" config user.name "Ola Operator"
  git -C "$TARGET" remote set-head origin -d
  git -C "$TARGET" reset -q --hard HEAD~1
  rm -rf "$TARGET/.git/logs"
  lowered_in_tree
  assert_lowering_refused
  rec check --repo "$TARGET" --rung adopting
  grep -qF "refs/remotes/origin/$BRANCH" <<<"$output"
}

@test "hardening (supporting, proves no scenario): another worktree's HEAD holds the floor when no ref and no reflog of this one does (SR-1)" {
  floor_history
  git -C "$TARGET" worktree add -q --detach "${BATS_TEST_TMPDIR}/wt" HEAD
  git -C "$TARGET" reset -q --hard HEAD~1
  rm -rf "$TARGET/.git/logs"
  lowered_in_tree
  assert_lowering_refused
  rec check --repo "$TARGET" --rung adopting
  grep -qF "$GOV" <<<"$output"
}

@test "hardening (supporting, proves no scenario): an orphan branch and the deletion of the last branch leave the reflog to hold the floor (SR-1, SR-2)" {
  floor_history
  git -C "$TARGET" checkout -q --orphan fresh
  git -C "$TARGET" branch -q -D "$BRANCH"
  [ -z "$(git -C "$TARGET" for-each-ref)" ]
  lowered_in_tree
  assert_lowering_refused
}

@test "hardening (supporting, proves no scenario): no ref, no reflog and a repository that holds commits is not a brand-new one (SR-2, exit 1, nothing written)" {
  floor_history
  git -C "$TARGET" checkout -q --orphan fresh
  git -C "$TARGET" branch -q -D "$BRANCH"
  rm -rf "$TARGET/.git/logs"
  [ -z "$(git -C "$TARGET" for-each-ref)" ]
  lowered_in_tree
  assert_refused_exit 1
  rec check --repo "$TARGET" --rung adopting
  grep -qF 'brand-new' <<<"$output"
}

@test "hardening (supporting, proves no scenario): a detached HEAD with nothing else to read is a refusal, not a floor of zero (SR-1, exit 1)" {
  floor_history
  git -C "$TARGET" checkout -q --detach HEAD~1
  git -C "$TARGET" branch -q -D "$BRANCH"
  rm -rf "$TARGET/.git/logs"
  lowered_in_tree
  assert_refused_exit 1
  rec check --repo "$TARGET" --rung adopting
  grep -qF 'detached' <<<"$output"
}

@test "hardening (supporting, proves no scenario): a ref file git ignores as broken hides what it holds, so it is a refusal naming it (SR-1)" {
  committed_governed
  printf 'not an object id\n' >"$TARGET/.git/refs/heads/junk"
  mark
  local before; before="$(snapshot)"
  rec check --repo "$TARGET" --rung governed
  [ "$status" -eq 1 ]
  grep -qF 'refs/heads/junk' <<<"$output"
  rec set-rung --repo "$TARGET" --rung governed
  [ "$status" -eq 1 ]
  [ "$(snapshot)" = "$before" ]
}

@test "hardening (supporting, proves no scenario): a graft file that would make the commit a branch was moved off look like its ancestor is a refusal, nothing written (SR-1)" {
  floor_history
  git -C "$TARGET" reset -q --hard HEAD~1
  mkdir -p "$TARGET/.git/info"
  printf '%s %s\n' "$(git -C "$TARGET" rev-parse HEAD)" "$GOV" >"$TARGET/.git/info/grafts"
  lowered_in_tree
  assert_refused_exit 1
  rec check --repo "$TARGET" --rung adopting
  grep -qF 'graft' <<<"$output"
}

@test "hardening (supporting, proves no scenario): a lowering that is a commit on the branch, with the old commit still in its reflog, is not refused as moved (SR-1)" {
  floor_history
  # The lowering the rule asks for: a commit that edits the declaration and removes the record.
  rm "$(rec_file)"
  declare_posture adopting
  commit_all
  mark
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # Merged work whose branch is gone does not hold the floor either.
  git -C "$TARGET" branch -q side "$GOV"
  git -C "$TARGET" branch -q -D side
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# fast_branches N — N more branches at distinct commits (each adds one file), and
# TAGS tags on GOV, made with one fast-import so setting them up is not the cost.
fast_branches() {
  local i
  {
    for ((i = 1; i <= $1; i++)); do
      printf 'commit refs/heads/bulk%s\ncommitter t <t@example.invalid> 1700000000 +0000\ndata 1\nc\nfrom %s\nM 100644 inline f%s\ndata 1\nx\n\n' "$i" "$GOV" "$i"
    done
    for ((i = 1; i <= ${2:-0}; i++)); do
      printf 'reset refs/tags/t%s\nfrom %s\n\n' "$i" "$GOV"
    done
  } | git -C "$TARGET" fast-import --quiet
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

@test "hardening (supporting, proves no scenario): the git processes one check starts do not grow with the number of branches and tags, and thousands of refs are read (SR-6)" {
  floor_history
  lowered_in_tree
  local few many
  few="$(git_calls_of_check)"
  fast_branches 60 3000
  [ "$(git -C "$TARGET" for-each-ref | wc -l | tr -d ' ')" -ge 3060 ]
  many="$(git_calls_of_check)"
  [ "$few" -eq "$many" ] || { echo "git calls: $few with one branch, $many with 60 branches and 3000 tags" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): every git call that reads the committed floor turns replace refs off in its own arguments, not only in the environment (SR-5)" {
  floor_history
  lowered_in_tree
  git_calls_of_check >/dev/null
  # The reads of the floor all carry the flag; the resolver's and the edit gate's own calls are theirs.
  local without
  without="$(grep -E ' (cat-file|diff-tree|for-each-ref|rev-list|worktree|reflog|ls-tree|symbolic-ref) ' "${BATS_TEST_TMPDIR}/gitcalls" | grep -v 'core.useReplaceRefs=false' || true)"
  [ -z "$without" ] || { echo "without the flag: $without" >&2; return 1; }
  grep -qF -- '-c core.useReplaceRefs=false' "${BATS_TEST_TMPDIR}/gitcalls"
}

@test "hardening (supporting, proves no scenario): a gate.json whose only glob is a newline or a NUL is refused, not called gated while the edit gate protects nothing (SR-4)" {
  mk_target
  mkdir -p "$TARGET/.claude"
  local bad
  for bad in '["\n"]' '["\u0000"]' '["\n\n"]'; do
    printf '{"governance":"regulated","protected":%s}' "$bad" >"$TARGET/.claude/gate.json"
    rec check --repo "$TARGET" --rung regulated
    [ "$status" -eq 1 ] || { echo "protected=$bad: exit $status: $output" >&2; return 1; }
    grep -qF 'cannot be resolved' <<<"$output" || { echo "protected=$bad: $output" >&2; return 1; }
    run bash "$RESOLVER_SH" --repo "$TARGET"
    [ "$status" -ne 0 ]
    grep -qF 'control characters' <<<"$output" || { echo "protected=$bad: $output" >&2; return 1; }
  done
}

# ---------------------------------------------------------------------------
# AB#1068, round 3 — every reflog and HEAD git keeps is read whichever worktree
# --repo names, a reflog that cannot be read is a refusal, and a commit a ref was
# moved off is read against that ref's own value. Same Given as above: the
# governed rung was committed (GOV), the work tree carries the lowered
# declaration with no record, the marker is present.
# ---------------------------------------------------------------------------

# main_loses_gov — the main worktree's HEAD is moved off GOV and no branch holds
# it: GOV is left in the main worktree's HEAD reflog alone. `other` keeps one
# ref at the commit before it, so that a detached HEAD with nothing else is not
# what refuses.
main_loses_gov() {
  git -C "$TARGET" branch -q other HEAD~1
  git -C "$TARGET" checkout -q --detach
  git -C "$TARGET" branch -q -D "$BRANCH"
  git -C "$TARGET" checkout -q --detach HEAD~1
  [ -z "$(git -C "$TARGET" for-each-ref --format='%(objectname)' | grep -F "$GOV" || true)" ]
}

@test "hardening (supporting, proves no scenario): from a linked worktree, the main worktree's HEAD reflog holds the floor when no ref and no other reflog does (R8, SR-7)" {
  floor_history
  git -C "$TARGET" worktree add -q --detach "${BATS_TEST_TMPDIR}/wt" HEAD~1
  main_loses_gov
  rm -rf "$TARGET/.git/logs/refs"
  local main="$TARGET"
  TARGET="${BATS_TEST_TMPDIR}/wt"
  lowered_in_tree
  assert_lowering_refused
  rec check --repo "$TARGET" --rung adopting
  grep -qF "$GOV" <<<"$output"
  # the same answer from the main worktree
  TARGET="$main"
  lowered_in_tree
  assert_lowering_refused
}

@test "hardening (supporting, proves no scenario): with the reftable backend, the main worktree's HEAD reflog holds the floor from a linked worktree and when the main HEAD is unborn (R8, SR-7)" {
  git init -q --ref-format=reftable "${BATS_TEST_TMPDIR}/probe" 2>/dev/null || skip "this git has no reftable backend"
  mkdir -p "$TARGET"
  git -C "$TARGET" init -q --ref-format=reftable
  floor_history
  git -C "$TARGET" worktree add -q --detach "${BATS_TEST_TMPDIR}/wt" HEAD~1
  main_loses_gov
  local main="$TARGET"
  TARGET="${BATS_TEST_TMPDIR}/wt"
  lowered_in_tree
  assert_lowering_refused
  # an unborn main HEAD: its reflog is not shown by `git reflog show`
  TARGET="$main"
  git -C "$TARGET" checkout -q --orphan fresh
  lowered_in_tree
  assert_lowering_refused
}

# reftable_target — $TARGET is a reftable repository, or the test is skipped.
reftable_target() {
  git init -q --ref-format=reftable "${BATS_TEST_TMPDIR}/probe" 2>/dev/null || skip "this git has no reftable backend"
  mkdir -p "$TARGET"
  git -C "$TARGET" init -q --ref-format=reftable
}

@test "hardening (supporting, proves no scenario): a brand-new reftable repository, which has no reflog at all, is not refused for having none (R12, SR-17)" {
  reftable_target
  mk_target
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 0 ] || { echo "check exited $status: $output" >&2; return 1; }
  onboard adopting
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  rung_is adopting
}

@test "hardening (supporting, proves no scenario): a reftable repository that keeps no reflog (core.logAllRefUpdates=false, or migrated with --no-reflog) is judged as the files backend judges it: at its floor, unchanged (R12, SR-17)" {
  local files="${BATS_TEST_TMPDIR}/files" fout
  # the files backend, no reflog kept: the answer to match
  TARGET="$files"
  mk_target
  git -C "$TARGET" config core.logAllRefUpdates false
  floor_history
  [ ! -e "$TARGET/.git/logs" ]
  rec check --repo "$TARGET" --rung governed
  [ "$status" -eq 0 ] || { echo "files: check exited $status: $output" >&2; return 1; }
  fout="$output"
  # the reftable backend, no reflog kept
  TARGET="${BATS_TEST_TMPDIR}/target"
  reftable_target
  mk_target
  git -C "$TARGET" config core.logAllRefUpdates false
  floor_history
  [ -z "$(git -C "$TARGET" reflog show --all)" ]
  rec check --repo "$TARGET" --rung governed
  [ "$status" -eq 0 ] || { echo "reftable: check exited $status: $output" >&2; return 1; }
  grep -qF 'unchanged' <<<"$output"
  [ "$(printf '%s' "$output" | sed -e "s|$TARGET|T|g" -e 's/at [0-9TZ:-]*)/at X)/')" = "$(printf '%s' "$fout" | sed -e "s|$files|T|g" -e 's/at [0-9TZ:-]*)/at X)/')" ] \
    || { echo "files: $fout / reftable: $output" >&2; return 1; }
  # and the floor still holds there, from the committed history alone
  lowered_in_tree
  assert_lowering_refused
}

@test "hardening (supporting, proves no scenario): a reftable repository migrated with --no-reflog is judged as one that keeps none (R12, SR-17)" {
  floor_history
  git -C "$TARGET" refs migrate --ref-format=reftable --no-reflog 2>/dev/null || skip "this git cannot migrate with --no-reflog"
  [ "$(git -C "$TARGET" rev-parse --show-ref-format)" = reftable ]
  [ -z "$(git -C "$TARGET" reflog show --all)" ]
  rec check --repo "$TARGET" --rung governed
  [ "$status" -eq 0 ] || { echo "check exited $status: $output" >&2; return 1; }
  lowered_in_tree
  assert_lowering_refused
}

@test "hardening (supporting, proves no scenario): on reftable only 'nothing to walk' is no reflog — any other failure of the reflog walk is still a refusal (SR-8, R12, exit 1)" {
  reftable_target
  mk_target
  git -C "$TARGET" config core.logAllRefUpdates false
  floor_history
  lowered_in_tree
  local bin="${BATS_TEST_TMPDIR}/walkbin" real before body
  real="$(command -v git)"
  mkdir -p "$bin"
  before="$(snapshot)"
  # a walk that fails the way git fails; one that exits 129 without git's usage (a signal)
  for body in 'echo "fatal: injected failure" >&2; exit 128' 'exit 129' 'echo "usage: not the one" >&2; exit 129'; do
    printf '#!/bin/sh\nfor a in "$@"; do if [ "$a" = --reflog ]; then %s; fi; done\nexec "%s" "$@"\n' "$body" "$real" >"$bin/git"
    chmod +x "$bin/git"
    PATH="$bin:$PATH" run bash "$RECORD_SH" check --repo "$TARGET" --rung adopting
    [ "$status" -eq 1 ] || { echo "check exited $status ($body): $output" >&2; return 1; }
    PATH="$bin:$PATH" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
    [ "$status" -eq 1 ] || { echo "set-rung exited $status ($body): $output" >&2; return 1; }
    [ "$(snapshot)" = "$before" ]
    [ ! -e "$(rec_file)" ]
  done
}

@test "hardening (supporting, proves no scenario): a worktree's own HEAD reflog holds the floor when --repo is another linked worktree (SR-7)" {
  floor_history
  git -C "$TARGET" worktree add -q --detach "${BATS_TEST_TMPDIR}/wt-a" HEAD
  git -C "$TARGET" worktree add -q --detach "${BATS_TEST_TMPDIR}/wt-b" HEAD~1
  git -C "${BATS_TEST_TMPDIR}/wt-a" reset -q --hard HEAD~1
  git -C "$TARGET" checkout -q --detach HEAD~1
  git -C "$TARGET" branch -q other HEAD
  git -C "$TARGET" branch -q -D "$BRANCH"
  rm -rf "$TARGET/.git/logs/HEAD" "$TARGET/.git/logs/refs"
  TARGET="${BATS_TEST_TMPDIR}/wt-b"
  lowered_in_tree
  assert_lowering_refused
}

# unreadable — run the check from a state where GOV is in the reflogs alone, with
# one reflog path made unreadable by chmod; restore it before asserting.
unreadable_setup() {
  floor_history
  git -C "$TARGET" reset -q --hard HEAD~1
  lowered_in_tree
  [ "$(id -u)" -ne 0 ] || skip "root reads what chmod 000 hides"
}

@test "hardening (supporting, proves no scenario): a reflog directory git cannot list is a refusal, never a floor of zero (SR-8, exit 1, nothing written)" {
  unreadable_setup
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  chmod 000 "$TARGET/.git/logs"
  rec check --repo "$TARGET" --rung adopting
  local s1="$status" o1="$output"
  rec set-rung --repo "$TARGET" --rung adopting
  local s2="$status"
  chmod 755 "$TARGET/.git/logs"
  [ "$s1" -eq 1 ] || { echo "check exited $s1: $o1" >&2; return 1; }
  [ "$s2" -eq 1 ]
  grep -qi 'reflog' <<<"$o1"
  [ ! -e "$(rec_file)" ]
}

@test "hardening (supporting, proves no scenario): a reflog file git cannot read is a refusal, not an empty reflog (SR-8, exit 1)" {
  unreadable_setup
  chmod 000 "$TARGET/.git/logs/HEAD" "$TARGET/.git/logs/refs/heads/$BRANCH"
  rec check --repo "$TARGET" --rung adopting
  local s1="$status" o1="$output"
  chmod 644 "$TARGET/.git/logs/HEAD" "$TARGET/.git/logs/refs/heads/$BRANCH"
  [ "$s1" -eq 1 ] || { echo "check exited $s1: $o1" >&2; return 1; }
  grep -qi 'reflog' <<<"$o1"
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
}

@test "hardening (supporting, proves no scenario): a reflog that names a commit the repository does not hold is a refusal, not a commit left out (SR-8, exit 1)" {
  floor_history
  git -C "$TARGET" reset -q --hard HEAD~1
  lowered_in_tree
  local obj="$TARGET/.git/objects/${GOV:0:2}/${GOV:2}"
  [ -f "$obj" ]
  mv "$obj" "${BATS_TEST_TMPDIR}/gov.obj"
  assert_refused_exit 1
  rec check --repo "$TARGET" --rung adopting
  grep -qF "${GOV:0:12}" <<<"$output"
  mv "${BATS_TEST_TMPDIR}/gov.obj" "$obj"
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
}

@test "hardening (supporting, proves no scenario): a reflog line git does not write is a refusal, not a line skipped (SR-8, exit 1)" {
  floor_history
  git -C "$TARGET" reset -q --hard HEAD~1
  lowered_in_tree
  printf 'this is not a reflog line\n' >>"$TARGET/.git/logs/HEAD"
  assert_refused_exit 1
}

# failing_git SUBCOMMAND — a git first on PATH that fails (status 128) when the
# arguments hold SUBCOMMAND as a word, and is git otherwise.
failing_git() {
  local real bin="${BATS_TEST_TMPDIR}/failbin"
  real="$(command -v git)"
  mkdir -p "$bin"
  cat >"$bin/git" <<EOF
#!/bin/sh
for a in "\$@"; do
  if [ "\$a" = "$1" ]; then echo "fatal: injected failure of $1" >&2; exit 128; fi
done
exec "$real" "\$@"
EOF
  chmod +x "$bin/git"
  printf '%s' "$bin"
}

@test "hardening (supporting, proves no scenario): a git that cannot list the objects does not make a repository that holds commits a brand-new one (SR-8, exit 1)" {
  floor_history
  git -C "$TARGET" checkout -q --orphan fresh
  git -C "$TARGET" branch -q -D "$BRANCH"
  rm -rf "$TARGET/.git/logs"
  lowered_in_tree
  local bin before; bin="$(failing_git --batch-all-objects)"
  before="$(snapshot)"
  PATH="$bin:$PATH" run bash "$RECORD_SH" check --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ] || { echo "check exited $status: $output" >&2; return 1; }
  PATH="$bin:$PATH" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  [ "$(snapshot)" = "$before" ]
  [ ! -e "$(rec_file)" ]
}

@test "hardening (supporting, proves no scenario): a ref storage format this script cannot read the reflogs of is a refusal, not 'no reflog files' (SR-8, exit 1)" {
  floor_history
  git -C "$TARGET" reset -q --hard HEAD~1
  lowered_in_tree
  local bin="${BATS_TEST_TMPDIR}/fmtbin" real before
  real="$(command -v git)"
  mkdir -p "$bin"
  printf '#!/bin/sh\nfor a in "$@"; do if [ "$a" = --show-ref-format ]; then echo someday; exit 0; fi; done\nexec "%s" "$@"\n' "$real" >"$bin/git"
  chmod +x "$bin/git"
  before="$(snapshot)"
  PATH="$bin:$PATH" run bash "$RECORD_SH" check --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ] || { echo "check exited $status: $output" >&2; return 1; }
  grep -qF 'someday' <<<"$output"
  PATH="$bin:$PATH" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  [ "$(snapshot)" = "$before" ]
}

@test "hardening (supporting, proves no scenario): a stash and a detached HEAD on it do not clear a commit a branch was reset off — the branch's own reflog holds it (SR-9, exit 3)" {
  floor_history
  declare_posture adopting
  rm "$(rec_file)"
  git -C "$TARGET" -c user.email=o@example.invalid -c user.name=o stash push -q
  git -C "$TARGET" reset -q --hard HEAD~1
  git -C "$TARGET" checkout -q --detach 'stash@{0}'
  mark
  assert_lowering_refused
  rec check --repo "$TARGET" --rung adopting
  grep -qF "$GOV" <<<"$output"
}

@test "hardening (supporting, proves no scenario): a lowering committed on another branch does not clear a commit this branch was reset off (SR-9, exit 3)" {
  floor_history
  git -C "$TARGET" checkout -q -b side
  rm "$(rec_file)"
  declare_posture adopting
  commit_all
  git -C "$TARGET" checkout -q "$BRANCH"
  git -C "$TARGET" reset -q --hard HEAD~1
  mark
  assert_lowering_refused
  # the lowering lands on the branch that held the rung: now the floor falls
  git -C "$TARGET" merge -q --ff-only side
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# forge_commit_graph CHILD PARENT — write a commit-graph of the two commits and
# patch CHILD's first parent to PARENT (a link the objects do not hold).
forge_commit_graph() {
  local graph="$TARGET/.git/objects/info/commit-graph" i n off cdat="" ids idx_c idx_p
  git -C "$TARGET" commit-graph write --stdin-commits <<<"$1
$2" 2>/dev/null
  [ -f "$graph" ] || return 1
  n="$(od -An -tu1 -j6 -N1 "$graph" | tr -d ' ')"
  for ((i = 0; i < n; i++)); do
    if [ "$(od -An -c -j$((8 + i * 12)) -N4 "$graph" | tr -d ' ')" = CDAT ]; then
      off="$(od -An -tx1 -j$((8 + i * 12 + 4)) -N8 "$graph" | tr -d ' \n')"
      cdat=$((16#$off))
    fi
  done
  [ -n "$cdat" ] || return 1
  ids="$(printf '%s\n%s\n' "$1" "$2" | LC_ALL=C sort)"
  idx_c="$(grep -n "^$1\$" <<<"$ids" | cut -d: -f1)"; idx_c=$((idx_c - 1))
  idx_p="$(grep -n "^$2\$" <<<"$ids" | cut -d: -f1)"; idx_p=$((idx_p - 1))
  chmod u+w "$graph"   # git writes it read-only
  printf "$(printf '\\%03o\\%03o\\%03o\\%03o' 0 0 0 "$idx_p")" \
    | dd of="$graph" bs=1 seek=$((cdat + idx_c * 36 + 20)) conv=notrunc 2>/dev/null
}

@test "hardening (supporting, proves no scenario): a commit-graph that links a commit to the one a branch was reset off does not hide it — the cache is not read (SR-10, exit 3)" {
  floor_history
  local a; a="$(git -C "$TARGET" rev-parse HEAD~1)"
  git -C "$TARGET" reset -q --hard HEAD~1
  forge_commit_graph "$a" "$GOV" || skip "could not forge a commit-graph with this git"
  # the forgery works on what git trusts: a walk from the old root now reaches GOV
  [ "$(git -C "$TARGET" rev-list "$a" | grep -c .)" -eq 2 ] || skip "this git does not trust the forged commit-graph"
  lowered_in_tree
  assert_lowering_refused
}

@test "hardening (supporting, proves no scenario): a GIT_REF_PARANOIA the caller exports does not make git forgive a ref it cannot read (SR-11, exit 1)" {
  committed_governed
  printf 'not an object id\n' >"$TARGET/.git/refs/heads/junk"
  mark
  local before; before="$(snapshot)"
  GIT_REF_PARANOIA=0 run bash "$RECORD_SH" check --repo "$TARGET" --rung governed
  [ "$status" -eq 1 ] || { echo "check exited $status: $output" >&2; return 1; }
  grep -qF 'refs/heads/junk' <<<"$output"
  GIT_REF_PARANOIA=0 run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung governed
  [ "$status" -eq 1 ]
  [ "$(snapshot)" = "$before" ]
}

@test "hardening (supporting, proves no scenario): git's own trace variables the caller exports do not turn into a refused ref (SR-11)" {
  floor_history
  lowered_in_tree
  GIT_TRACE=1 GIT_TRACE_SETUP=1 GIT_TRACE_PERFORMANCE=1 run bash "$RECORD_SH" check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ] || { echo "check exited $status: $output" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): every git call that reads the floor turns the derived caches off in its own arguments, above the environment's configuration (SR-10)" {
  floor_history
  lowered_in_tree
  git_calls_of_check >/dev/null
  local without
  without="$(grep -E ' (cat-file|diff-tree|for-each-ref|rev-list|worktree|reflog|ls-tree|symbolic-ref) ' "${BATS_TEST_TMPDIR}/gitcalls" \
    | grep -v 'core.commitGraph=false' || true)"
  [ -z "$without" ] || { echo "without the flag: $without" >&2; return 1; }
  grep -qF -- '-c core.multiPackIndex=false' "${BATS_TEST_TMPDIR}/gitcalls"
  grep -qF -- '-c pack.useBitmaps=false' "${BATS_TEST_TMPDIR}/gitcalls"
  # the environment's configuration is below -c: a caller that turns the cache on loses
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.commitGraph GIT_CONFIG_VALUE_0=true \
    git -c core.commitGraph=false config --get core.commitGraph | grep -qx false
}

@test "hardening (supporting, proves no scenario): the header and the docs list the same residuals — what the floor does not close (SR-13)" {
  local f p
  for f in "$RECORD_SH" "$DOCS"; do
    for p in 'core.logAllRefUpdates=false' 'reftable' 'only while something else still holds the commit' \
             'derived' 'forges objects' 'HEAD reflog' 'moved off' \
             'reaches a commit descending from it' 'a stash is a commit' 'git checkout --detach' \
             'counts as a lowering made by a commit' \
             'git worktree remove' 'git worktree prune' 'git remote remove' 'git refs migrate --no-reflog'; do
      tr '\n#' '  ' <"$f" | tr -s ' ' | grep -qF -- "$p" || { echo "$f: does not say '$p'" >&2; return 1; }
    done
  done
}

@test "hardening (supporting, proves no scenario): the refusal says a HEAD reflog holds a commit only until a ref or HEAD reaches a commit descending from it, and that a stash is one (SR-14)" {
  floor_history
  git -C "$TARGET" reset -q --hard HEAD~1
  lowered_in_tree
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  tr '\n' ' ' <<<"$output" | tr -s ' ' | grep -qF 'a stash is a commit' || { echo "$output" >&2; return 1; }
  tr '\n' ' ' <<<"$output" | tr -s ' ' | grep -qF 'reaches a commit descending from it'
}

@test "hardening (supporting, proves no scenario): the header and the docs say plainly that a session that rewrites or deletes every ref and reflog holding the rung can still lower it, and that git does not re-hash what it reads (SR-1, SR-3)" {
  local f
  for f in "$RECORD_SH" "$DOCS"; do
    tr '\n#' '  ' <"$f" | tr -s ' ' | grep -qF 'rewrites or deletes every ref and reflog that holds the rung' || { echo "$f: residual not stated" >&2; return 1; }
    tr '\n#' '  ' <"$f" | tr -s ' ' | grep -qF 'only the process prevents that' || { echo "$f: process not named" >&2; return 1; }
    tr '\n#' '  ' <"$f" | tr -s ' ' | grep -qF 'does not re-hash' || { echo "$f: object forging not stated" >&2; return 1; }
  done
}

# ---------------------------------------------------------------------------
# AB#1069 — the "who chose it" of the record stays READABLE: a name made of
# invisible, look-alike-hiding characters the filter lists do not yet cover is
# not recorded or shown as if it were plain (REQ-1034 / REQ-379).
# ---------------------------------------------------------------------------

# Invisible characters, as UTF-8 bytes (bash 3.2 has no \u): combining grapheme
# joiner, Khmer inherent vowels, Mongolian free variation selectors, blank braille.
hidden_chars() {
  printf '%s\n' '\315\217' '\341\236\264' '\341\236\265' '\341\240\213' '\341\240\214' '\341\240\215' '\342\240\200'
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - the record names who chose it, never with an invisible character inside the name" {
  local esc
  while IFS= read -r esc; do
    TARGET="${BATS_TEST_TMPDIR}/t-$(printf '%s' "$esc" | tr -d '\\')"
    mk_target "$(printf "Ola${esc}Operator")"
    rec set-rung --repo "$TARGET" --rung ungated
    [ "$status" -eq 0 ] || { echo "name with $esc: status $status: $output" >&2; return 1; }
    [ "$(jq -r '.governance.chosen_by' "$(rec_file)")" = "OlaOperator" ] || { echo "name with $esc was recorded as: $(jq -r '.governance.chosen_by' "$(rec_file)")" >&2; return 1; }
  done < <(hidden_chars)
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - a name of nothing but invisible characters names nobody, so nothing is recorded" {
  local esc
  while IFS= read -r esc; do
    TARGET="${BATS_TEST_TMPDIR}/n-$(printf '%s' "$esc" | tr -d '\\')"
    mk_target "$(printf "${esc}")"
    rec set-rung --repo "$TARGET" --rung ungated
    [ "$status" -eq 1 ] || { echo "name of only $esc: status $status: $output" >&2; return 1; }
    grep -q 'no git user.name' <<<"$output" || { echo "name of only $esc: $output" >&2; return 1; }
    [ ! -e "$(rec_file)" ]
  done < <(hidden_chars)
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - a record whose chosen_by hides such a character is not a valid record" {
  local esc name
  while IFS= read -r esc; do
    name="$(printf "Ola${esc}Operator")"
    TARGET="${BATS_TEST_TMPDIR}/v-$(printf '%s' "$esc" | tr -d '\\')"
    mk_target
    mkdir -p "$TARGET/.claude"
    jq -n --arg n "$name" '{schema:"onboarding/v1",harness_release:"v1",legacy:[],governance:{rung:"adopting",chosen_by:$n,chosen_at:"2026-01-02T03:04:05Z"}}' >"$(rec_file)"
    rec validate --repo "$TARGET"
    [ "$status" -eq 1 ] || { echo "record hiding $esc: validate status $status: $output" >&2; return 1; }
    grep -qF 'chosen_by' <<<"$output"
  done < <(hidden_chars)
}

# @verifies REQ-379
@test "REQ-379: External content cannot redirect the agent - an untrusted value is shown as data, with no invisible character carried into the diagnostic" {
  local esc
  while IFS= read -r esc; do
    TARGET="${BATS_TEST_TMPDIR}/d-$(printf '%s' "$esc" | tr -d '\\')"
    mk_target
    rec set-rung --repo "$TARGET" --rung "$(printf "la${esc}x")"
    [ "$status" -eq 1 ]
    grep -q 'not a rung' <<<"$output"
    ! printf '%s' "$output" | LC_ALL=C grep -qF "$(printf "${esc}")" || { echo "diagnostic carries $esc: $output" >&2; return 1; }
  done < <(hidden_chars)
}

# ---------------------------------------------------------------------------
# AB#1069 — ONE reviewable list of invisible characters. record.sh no longer
# keeps its own: it includes the harness's code-point module
# (scripts/feedback/text.jq), and these tests enumerate the same fixed range
# list tests/harness/feedback-port.bats checks that module against.
# ---------------------------------------------------------------------------

FEEDBACK_BATS="${REPO_ROOT}/tests/harness/feedback-port.bats"
FEEDBACK_DIR="${REPO_ROOT}/scripts/feedback"

# hidden_ranges — the "lo-hi" (hex) ranges of the Default_Ignorable_Code_Point
# row and of the blank-symbol row of feedback-port.bats's fixed Unicode 16
# list: every code point there renders as nothing. The reviewers' reproductions
# (U+FE00-FE0D, U+E0100-E01EF, U+E0080-E00FF, U+E01F0-E0FFF, U+FFF0-FFF8,
# U+034F, U+17B4/17B5, U+180B-180F, U+2800) are inside it.
hidden_ranges() {
  awk "/^UNICODE16_SANITIZED='/{f=1;next} f&&/^'/{exit} f" "$FEEDBACK_BATS" \
    | awk '$1 == "DI" || $1 == "blank" { for (i = 2; i <= NF; i++) print $i }'
}

# hidden_ranges_json — the same, as a JSON array of [lo, hi] pairs.
hidden_ranges_json() {
  local r lo hi out=""
  for r in $(hidden_ranges); do
    lo="${r%-*}"
    hi="${r#*-}"
    out="${out}[$((16#$lo)),$((16#$hi))],"
  done
  printf '[%s]' "${out%,}"
}

# cp_utf8 HEX — that code point, as UTF-8.
cp_utf8() { jq -nj --argjson c "$((16#$1))" '[$c] | implode'; }

# record_hiding NAME — a record whose chosen_by is NAME, at $TARGET.
record_hiding() {
  mkdir -p "$TARGET/.claude"
  jq -n --arg n "$1" '{schema:"onboarding/v1",harness_release:"v1",legacy:[],governance:{rung:"adopting",chosen_by:$n,chosen_at:"2026-01-02T03:04:05Z"}}' >"$(rec_file)"
}

# DEFERRED: AB#1082 (R6 test-name-overclaim)
# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - every code point of the harness's invisible list is refused in chosen_by and stripped from the chosen name, the list read from the feedback port's fixed ranges" {
  local defs result
  defs="$(awk "/^JQ_DEFS='/{f=1} f{print} f&&/;'\$/{exit}" "$RECORD_SH")"
  [ -n "$defs" ]
  eval "$defs"
  result="$(cd "$FEEDBACK_DIR" && HOME="$FEEDBACK_DIR" jq -nc --argjson r "$(hidden_ranges_json)" "$JQ_DEFS"'
    ([$r[] | range(.[0]; .[1] + 1)] | unique) as $cps
    | {n: ($cps | length),
       accepted: [$cps[] | select(("Ola " + ([.] | implode) + "x") | rec_plain)][0:20],
       accepted_alone: [$cps[] | select(([.] | implode) | rec_plain)][0:20],
       kept: [$cps[] | ("Ola" + ([.] | implode) + "Operator") as $n
                      | select(($n | rec_chooser) != "OlaOperator" or (($n | rec_chooser) | rec_plain | not))][0:20],
       after_space: [$cps[] | select(("Ola " + ([.] | implode) + "x" | rec_chooser) != "Ola x")][0:20],
       named: [$cps[] | select(([.] | implode) | rec_chooser != "")][0:20],
       shown: [$cps[] | select(("la" + ([.] | implode) + "x" | rec_clean | explode | any(.[]; . == 847 or (. >= 65024 and . <= 65039) or . >= 917504)))][0:20]}')"
  [ "$(jq -r .n <<<"$result")" -gt 4000 ] || { echo "too few code points: $result" >&2; return 1; }
  [ "$(jq -c .accepted <<<"$result")" = "[]" ] || { echo "validator accepts: $result" >&2; return 1; }
  [ "$(jq -c .accepted_alone <<<"$result")" = "[]" ] || { echo "validator accepts alone: $result" >&2; return 1; }
  [ "$(jq -c .kept <<<"$result")" = "[]" ] || { echo "chooser keeps: $result" >&2; return 1; }
  [ "$(jq -c .after_space <<<"$result")" = "[]" ] || { echo "chooser keeps after a space: $result" >&2; return 1; }
  [ "$(jq -c .named <<<"$result")" = "[]" ] || { echo "chooser names nobody by: $result" >&2; return 1; }
  [ "$(jq -c .shown <<<"$result")" = "[]" ] || { echo "diagnostic keeps: $result" >&2; return 1; }
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - the first and last code point of every range of the invisible list is refused by validate and stripped by set-rung, end to end" {
  local r lo hi hex ch want
  for r in $(hidden_ranges); do
    lo="${r%-*}"
    hi="${r#*-}"
    for hex in "$lo" "$hi"; do
      ch="$(cp_utf8 "$hex")"
      TARGET="${BATS_TEST_TMPDIR}/e-$hex"
      mk_target
      record_hiding "Ola ${ch}x"
      rec validate --repo "$TARGET"
      [ "$status" -eq 1 ] || { echo "U+$hex: validate status $status: $output" >&2; return 1; }
      grep -qF 'chosen_by' <<<"$output"
      rm -f "$(rec_file)"
      git -C "$TARGET" config user.name "Ola${ch}Operator"
      rec set-rung --repo "$TARGET" --rung ungated
      [ "$status" -eq 0 ] || { echo "U+$hex: set-rung status $status: $output" >&2; return 1; }
      # no exception, the presentation selectors U+FE0E/FE0F included: the chooser drops them
      want="OlaOperator"
      [ "$(jq -r '.governance.chosen_by' "$(rec_file)")" = "$want" ] || { echo "U+$hex recorded as $(jq -r '.governance.chosen_by' "$(rec_file)")" >&2; return 1; }
    done
  done
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - 64 hidden variation selectors after a name do not travel into the record, and a record holding them is refused" {
  local tail name
  tail="$(jq -nj '[range(917760; 917824)] | implode')"
  [ "$(printf '%s' "$tail" | jq -Rrs 'explode | length')" -eq 64 ]
  name="Ola${tail}"
  mk_target
  record_hiding "$name"
  rec validate --repo "$TARGET"
  [ "$status" -eq 1 ]
  grep -qF 'chosen_by' <<<"$output"
  rm -f "$(rec_file)"
  git -C "$TARGET" config user.name "$name"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 0 ]
  [ "$(jq -r '.governance.chosen_by' "$(rec_file)")" = "Ola" ]
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - a user.name made only of U+2800 (with spaces) names nobody, and validate refuses it too" {
  local braille
  braille="$(cp_utf8 2800)"
  mk_target "${braille}${braille} ${braille}"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -q 'no git user.name' <<<"$output"
  [ ! -e "$(rec_file)" ]
  record_hiding "$braille"
  rec validate --repo "$TARGET"
  [ "$status" -eq 1 ]
  grep -qF 'chosen_by' <<<"$output"
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - a record with an emoji and U+FE0F stays valid, a selector at the start, doubled, after a space or after a hidden character is refused, and the chooser records the emoji without its selector" {
  local heart vs15 vs16 n
  heart="$(cp_utf8 2764)"
  vs15="$(cp_utf8 FE0E)"
  vs16="$(cp_utf8 FE0F)"
  mk_target
  for n in "A. Operator ${heart}${vs16}" "A. Operator ${heart}${vs15}" "${heart}${vs16}"; do
    record_hiding "$n"
    rec validate --repo "$TARGET"
    [ "$status" -eq 0 ] || { echo "refused '$n': $output" >&2; return 1; }
  done
  for n in "${vs16}Ola" "${vs15}Ola" "Ola ${vs16}" "Ola${vs16}${vs16}" "Ola${vs16}${vs15}" "Ola$(cp_utf8 200B)${vs16}" "Ola$(cp_utf8 2800)${vs16}"; do
    record_hiding "$n"
    rec validate --repo "$TARGET"
    [ "$status" -eq 1 ] || { echo "accepted '$n': $output" >&2; return 1; }
  done
  # the chosen name itself: the emoji is recorded without its presentation selector
  rm -f "$(rec_file)"
  git -C "$TARGET" config user.name "A. Operator ${heart}${vs16}"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 0 ]
  [ "$(jq -r '.governance.chosen_by' "$(rec_file)")" = "A. Operator ${heart}" ]
  rec validate --repo "$TARGET"
  [ "$status" -eq 0 ]
}

@test "hardening (supporting, proves no scenario): a text.jq in the working directory cannot replace the harness's invisible list, and a relative --file still validates" {
  local decoy="${BATS_TEST_TMPDIR}/decoy" shy
  shy="$(cp_utf8 034F)"
  mkdir -p "$decoy"
  printf '%s\n' 'def fb_invisible_cp: false;' 'def fb_space_cp: false;' 'def fb_removed_cp: false;' 'def fb_forbidden_cp: false;' \
    'def fb_trim_cps($set): .;' >"$decoy/text.jq"
  mk_target "Ola${shy}Operator"
  run bash -c 'cd "$1" && bash "$2" set-rung --repo "$3" --rung ungated' _ "$decoy" "$RECORD_SH" "$TARGET"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(jq -r '.governance.chosen_by' "$(rec_file)")" = "OlaOperator" ]
  # a relative --file is read from where it was given, not from the module's directory
  run bash -c 'cd "$1" && bash "$2" validate --file .claude/onboarding.json' _ "$TARGET" "$RECORD_SH"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): record.sh keeps no invisible character list of its own, and carries none of the retired deferrals" {
  local defs
  defs="$(awk "/^JQ_DEFS='/{f=1} f{print} f&&/;'\$/{exit}" "$RECORD_SH")"
  [ -n "$defs" ]
  # no raw character, no \u escape: the list is the module's, by code point
  if printf '%s\n' "$defs" | LC_ALL=C grep -q '[^ -~]'; then false; fi
  if printf '%s\n' "$defs" | grep -qE '\\u[0-9a-fA-F]{4}|unsafe_re|vs_re|ws_re'; then false; fi
  grep -qF 'include "text" {search: "./"};' <<<"$defs"
  if grep -qE 'DEFERRED: AB#1055 \((R26|SR-20|SR-22/CR-29/R33|R39)' "$RECORD_SH"; then false; fi
}

# ---------------------------------------------------------------------------
# AB#1069, binding pass — the decisions the module's rules left to record.sh,
# the early refusal without the module, and what the working directory, HOME
# and the library path cannot steer.
# ---------------------------------------------------------------------------

# chosen_as NAME — set-rung with the user name NAME at a fresh $TARGET; prints
# the recorded chosen_by (fails the test when nothing was recorded).
chosen_as() {
  rm -rf "$TARGET"
  mk_target "$1"
  run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 0 ] || { echo "set-rung refused '$1': $output" >&2; return 1; }
  jq -r '.governance.chosen_by' "$(rec_file)"
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - C1 controls and the blank symbols vanish from the name (OlaOperator), while a no-break or other space separator stays a space between words" {
  local c
  for c in 0085 009F 2800 1D159; do
    [ "$(chosen_as "Ola$(cp_utf8 $c)Operator")" = "OlaOperator" ] || { echo "U+$c did not vanish" >&2; return 1; }
  done
  for c in 0009 00A0 1680 2003 2028 2029 202F 205F 3000; do
    [ "$(chosen_as "Ola$(cp_utf8 $c)Operator")" = "Ola Operator" ] || { echo "U+$c did not become a space" >&2; return 1; }
  done
  # a line feed inside the name is dropped, never recorded
  [ "$(chosen_as "$(printf 'Ola\nOperator')")" = "OlaOperator" ]
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - a presentation selector is never recorded: dropped after a letter, an emoji, a combining mark, a space or a hidden character, at the start, and doubled" {
  local vs15 vs16 nb heart acute grave
  vs15="$(cp_utf8 FE0E)"
  vs16="$(cp_utf8 FE0F)"
  nb="$(cp_utf8 00A0)"
  heart="$(cp_utf8 2764)"
  acute="$(cp_utf8 0301)"
  grave="$(cp_utf8 0302)"
  [ "$(chosen_as "A${vs16}")" = "A" ]
  [ "$(chosen_as "A${vs16}${vs16}")" = "A" ]
  [ "$(chosen_as "A${vs16}${vs15}${vs16}")" = "A" ]
  [ "$(chosen_as "A. Operator ${heart}${vs16}")" = "A. Operator ${heart}" ]
  [ "$(chosen_as "A. Operator ${heart}${vs15}")" = "A. Operator ${heart}" ]
  # one visible character with marks and several selectors: the marks stay, no selector does (x has no precomposed form, which git would otherwise fold to on macOS)
  [ "$(chosen_as "x${acute}${vs16}${grave}${vs15}${vs16}")" = "x${acute}${grave}" ]
  [ "$(chosen_as "${vs16}Ola")" = "Ola" ]
  [ "$(chosen_as "Ola ${vs16}")" = "Ola" ]
  [ "$(chosen_as "Ola${nb}${vs15}")" = "Ola" ]
  [ "$(chosen_as "O${vs16}l${vs15}a${vs16} Op${vs16}")" = "Ola Op" ]
  # a hidden character between the name and the selector goes too
  [ "$(chosen_as "Ola$(cp_utf8 200B)${vs16}")" = "Ola" ]
  rec validate --repo "$TARGET"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # "Ola" and "Ola" + a selector are one name once recorded
  [ "$(chosen_as "Ola")" = "$(chosen_as "Ola${vs16}")" ]
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - a user name of spaces, space separators or a lone selector names nobody; a record whose chosen_by is only spaces is refused" {
  local n
  for n in "   " "$(cp_utf8 3000)$(cp_utf8 00A0)" "$(cp_utf8 FE0F)" " $(cp_utf8 FE0E) "; do
    rm -rf "$TARGET"
    mk_target "$n"
    rec set-rung --repo "$TARGET" --rung ungated
    [ "$status" -eq 1 ] || { echo "recorded for a blank name: $output" >&2; return 1; }
    grep -q 'no git user.name' <<<"$output"
    [ ! -e "$(rec_file)" ]
  done
  record_hiding "     "
  rec validate --repo "$TARGET"
  [ "$status" -eq 1 ]
  grep -qF 'chosen_by' <<<"$output"
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - a record whose chosen_by holds a tab, a line feed, a C1 control, a no-break space or a separator is refused" {
  local c
  mk_target
  for c in 0001 0009 000A 007F 0085 00A0 2028 3000; do
    # (a line feed is built by printf: command substitution would swallow it)
    if [ "$c" = 000A ]; then record_hiding "$(printf 'Ola\nOperator')"; else record_hiding "Ola$(cp_utf8 "$c")Operator"; fi
    rec validate --repo "$TARGET"
    [ "$status" -eq 1 ] || { echo "accepted U+$c: $output" >&2; return 1; }
    grep -qF 'chosen_by' <<<"$output"
  done
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - the cut at 128 is by character, after the hidden ones are gone: a long payload never splits a character or spends the budget" {
  local name got
  # 100 x, 100 hidden, 100 y: the hidden ones cost nothing, the cut falls in the y's
  name="$(jq -nj '"x" * 100 + ([range(917760; 917860)] | implode) + "y" * 100')"
  got="$(chosen_as "$name")"
  [ "$got" = "$(jq -nj '"x" * 100 + "y" * 28')" ] || { echo "recorded: $got" >&2; return 1; }
  # three-byte and four-byte characters: 200 of them are cut at 128 characters, whole
  for name in "$(jq -nj '[range(200) | 26085] | implode')" "$(jq -nj '[range(200) | 128512] | implode')"; do
    got="$(chosen_as "$name")"
    [ "$(printf '%s' "$got" | jq -Rrs 'explode | length')" -eq 128 ] || { echo "not 128 characters" >&2; return 1; }
    printf '%s' "$got" | iconv -f UTF-8 -t UTF-8 >/dev/null
    rec validate --repo "$TARGET"
    [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  done
  # a space falling on the cut is trimmed, not recorded
  [ "$(chosen_as "$(jq -nj '"a" * 127 + " b"')")" = "$(jq -nj '"a" * 127')" ]
}

# @verifies REQ-379
@test "REQ-379: External content cannot redirect the agent - a value mixing controls, spaces, format and tag characters is shown as one clean line, and the cut at 80 counts only what is shown" {
  local mixed shown
  mk_target
  mixed="$(printf 'a\tb%sc\xc2\x85d%se\nZ%s' "$(cp_utf8 200B)" "$(cp_utf8 2800)" "$(cp_utf8 E0041)")"
  rec set-rung --repo "$TARGET" --rung "$mixed"
  [ "$status" -eq 1 ]
  [ "${#lines[@]}" -eq 1 ] || { echo "diagnostic is not one line: $output" >&2; return 1; }
  grep -qF "'a bc d eZ' is not a rung" <<<"$output" || { echo "$output" >&2; return 1; }
  # 100 visible characters with 100 hidden ones between: 80 shown, then the mark
  mixed="$(jq -nj '"x" * 50 + ([range(917760; 917860)] | implode) + "y" * 50')"
  rec set-rung --repo "$TARGET" --rung "$mixed"
  [ "$status" -eq 1 ]
  shown="$(printf '%s' "$output" | sed -E "s/^[^']*'([^']*)'.*/\1/")"
  [ "$shown" = "$(jq -nj '"x" * 50 + "y" * 30 + "..."')" ] || { echo "shown: $shown" >&2; return 1; }
  # 200 four-byte characters: cut by character, so the output is valid UTF-8
  rec set-rung --repo "$TARGET" --rung "$(jq -nj '[range(200) | 128512] | implode')"
  [ "$status" -eq 1 ]
  shown="$(printf '%s' "$output" | sed -E "s/^[^']*'([^']*)'.*/\1/")"
  [ "$(printf '%s' "$shown" | jq -Rrs 'explode | length')" -eq 83 ]
  printf '%s' "$output" | iconv -f UTF-8 -t UTF-8 >/dev/null
}

# @verifies REQ-379
@test "REQ-379: External content cannot redirect the agent - a relative --file naming a hiding record is refused, and a path with a hidden character in it is shown without it" {
  local ch
  ch="$(cp_utf8 202E)"
  mk_target
  record_hiding "Ola$(cp_utf8 034F)Operator"
  run bash -c 'cd "$1" && bash "$2" validate --file .claude/onboarding.json' _ "$TARGET" "$RECORD_SH"
  [ "$status" -eq 1 ] || { echo "$output" >&2; return 1; }
  grep -qF 'chosen_by' <<<"$output"
  # from a subdirectory, by a ..-relative path
  mkdir -p "$TARGET/sub"
  run bash -c 'cd "$1" && bash "$2" validate --file ../.claude/onboarding.json' _ "$TARGET/sub" "$RECORD_SH"
  [ "$status" -eq 1 ] || { echo "$output" >&2; return 1; }
  grep -qF 'chosen_by' <<<"$output"
  # a path whose name hides a character: the diagnostic names it without the character
  cp "$(rec_file)" "$TARGET/rec${ch}ord.json"
  run bash -c 'cd "$1" && bash "$2" validate --file "$3"' _ "$TARGET" "$RECORD_SH" "rec${ch}ord.json"
  [ "$status" -eq 1 ]
  grep -qF 'record.json' <<<"$output" || { echo "$output" >&2; return 1; }
  ! printf '%s' "$output" | LC_ALL=C grep -qF "$ch"
}

# DEFERRED: AB#1082 (R1 test-gap-vacuous-decoy)
@test "hardening (supporting, proves no scenario): a decoy .jq in the working directory or in the caller's HOME, and a decoy on JQ_LIBRARY_PATH, change neither the cleaning nor the judging" {
  local decoy="${BATS_TEST_TMPDIR}/decoy2" shy
  shy="$(cp_utf8 034F)"
  mkdir -p "$decoy/lib" "$decoy/home"
  # a .jq that does not even compile, in the cwd; a .jq in the caller's HOME that forbids nothing
  # (a broken one there would also break the resolver, which is not under test); a text.jq that forbids nothing
  printf '%s\n' 'def (' >"$decoy/.jq"
  printf '%s\n' 'def fb_forbidden_cp: false;' >"$decoy/home/.jq"
  printf '%s\n' 'def fb_invisible_cp: false; def fb_space_cp: false; def fb_removed_cp: false; def fb_forbidden_cp: false; def fb_trim_cps($s): .;' >"$decoy/lib/text.jq"
  mk_target "Ola${shy}Operator"
  run env HOME="$decoy/home" JQ_LIBRARY_PATH="$decoy/lib" bash -c 'cd "$1" && bash "$2" set-rung --repo "$3" --rung ungated' _ "$decoy" "$RECORD_SH" "$TARGET"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(jq -r '.governance.chosen_by' "$(rec_file)")" = "OlaOperator" ]
  rm -f "$(rec_file)"
  record_hiding "Ola${shy}Operator"
  run env HOME="$decoy/home" JQ_LIBRARY_PATH="$decoy/lib" bash -c 'cd "$1" && bash "$2" validate --repo "$3"' _ "$decoy" "$RECORD_SH" "$TARGET"
  [ "$status" -eq 1 ] || { echo "$output" >&2; return 1; }
  grep -qF 'chosen_by' <<<"$output"
  run env HOME="$decoy/home" JQ_LIBRARY_PATH="$decoy/lib" bash -c 'cd "$1" && bash "$2" set-rung --repo "$3" --rung "$4"' _ "$decoy" "$RECORD_SH" "$TARGET" "la${shy}x"
  [ "$status" -eq 1 ]
  grep -q 'not a rung' <<<"$output"
  ! printf '%s' "$output" | LC_ALL=C grep -qF "$shy"
}

# DEFERRED: AB#1082 (R5/CR-5 test-root-skip)
@test "hardening (supporting, proves no scenario): without the harness's text rules every subcommand refuses at once, naming the missing module, and writes nothing" {
  local fx="${BATS_TEST_TMPDIR}/nomod"
  mkdir -p "$fx/scripts/onboard" "$fx/scripts/feedback"
  cp "$RECORD_SH" "$fx/scripts/onboard/record.sh"
  cp "$RESOLVER_SH" "$fx/scripts/governance-profile.sh"
  mk_target
  run bash "$fx/scripts/onboard/record.sh" set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  { grep -qF 'text rules' <<<"$output" && grep -qF 'text.jq' <<<"$output" && grep -qF 'missing' <<<"$output"; } || { echo "$output" >&2; return 1; }
  [ ! -e "$(rec_file)" ]
  record_hiding "Ola Operator"
  run bash "$fx/scripts/onboard/record.sh" validate --repo "$TARGET"
  [ "$status" -eq 1 ]
  grep -qF 'text.jq' <<<"$output"
  run bash "$fx/scripts/onboard/record.sh" show --repo "$TARGET"
  [ "$status" -ne 0 ]
  # a text.jq that cannot be read is no better: nothing is recorded and the run fails
  cp "${REPO_ROOT}/scripts/feedback/text.jq" "$fx/scripts/feedback/text.jq"
  chmod 000 "$fx/scripts/feedback/text.jq"
  rm -f "$(rec_file)"
  run bash "$fx/scripts/onboard/record.sh" set-rung --repo "$TARGET" --rung ungated
  chmod 644 "$fx/scripts/feedback/text.jq"
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
}

# ---------------------------------------------------------------------------
# AB#1069, fix round 2 — a fault of the text rules is not the record's, the
# user's or a path's; a record only an older writer could have written says
# why it is refused; a --file path reads one source.
# ---------------------------------------------------------------------------

# module_fixture BODY — a copy of the harness at $FX whose text.jq is BODY.
module_fixture() {
  FX="${BATS_TEST_TMPDIR}/fx-module"
  rm -rf "$FX"
  mkdir -p "$FX/scripts/onboard" "$FX/scripts/feedback"
  cp "$RECORD_SH" "$FX/scripts/onboard/record.sh"
  cp "$RESOLVER_SH" "$FX/scripts/governance-profile.sh"
  printf '%s\n' "$1" >"$FX/scripts/feedback/text.jq"
}

fx_rec() { run bash "$FX/scripts/onboard/record.sh" "$@"; }

# text_rules_fault — the last fx_rec refused as a fault of the text rules: exit
# 1 (never 3, the "would lower the rung" code), the module named, nothing
# blamed on the record, the user.name or a path.
text_rules_fault() {
  [ "$status" -eq 1 ] || { echo "status $status: $output" >&2; return 1; }
  grep -qF 'text rules' <<<"$output" || { echo "$output" >&2; return 1; }
  grep -qF 'cannot be applied' <<<"$output" || { echo "$output" >&2; return 1; }
  if grep -qE 'could not be judged|no git user.name|never overwritten|Restore it|lower' <<<"$output"; then
    echo "blames something else: $output" >&2; return 1
  fi
}

@test "hardening (supporting, proves no scenario): a text.jq that is present but does not compile, or lacks what the rules need, refuses every subcommand at once as a fault of the text rules (exit 1, never 3)" {
  local body before
  mk_target
  record_hiding "Ola Operator"
  before="$(cksum <"$(rec_file)")"
  for body in 'def fb_invisible_cp: (;' 'def unrelated: 1;'; do
    module_fixture "$body"
    fx_rec set-rung --repo "$TARGET" --rung governed
    text_rules_fault
    fx_rec check --repo "$TARGET" --rung governed
    text_rules_fault
    fx_rec show --repo "$TARGET"
    text_rules_fault
    fx_rec validate --repo "$TARGET"
    text_rules_fault
    fx_rec validate --file "$(rec_file)"
    text_rules_fault
    fx_rec rungs
    text_rules_fault
    [ "$(cksum <"$(rec_file)")" = "$before" ]
  done
  # and with no record yet: nothing is written, and no one is told they have no user.name
  rm -f "$(rec_file)"
  fx_rec set-rung --repo "$TARGET" --rung ungated
  text_rules_fault
  fx_rec check --repo "$TARGET" --rung ungated
  text_rules_fault
  [ ! -e "$(rec_file)" ]
}

@test "hardening (supporting, proves no scenario): a text.jq that cannot be read refuses as a fault of the text rules, not as a record or a name that cannot be judged" {
  [ "$(id -u)" -ne 0 ] || skip "root reads a chmod 000 file"
  mk_target
  module_fixture "$(cat "${REPO_ROOT}/scripts/feedback/text.jq")"
  chmod 000 "$FX/scripts/feedback/text.jq"
  fx_rec set-rung --repo "$TARGET" --rung ungated
  chmod 644 "$FX/scripts/feedback/text.jq"
  text_rules_fault
  [ ! -e "$(rec_file)" ]
}

# jq_shim FAIL — a jq that fails (as a compile error does, status 3) whenever
# the arguments contain FAIL, and is the real one otherwise; SHIM_REPROBE=fail
# makes it fail the text-rules probe from its second run on (the first is
# record.sh's startup check). Sets SHIM_BIN.
jq_shim() {
  SHIM_BIN="${BATS_TEST_TMPDIR}/shim"
  mkdir -p "$SHIM_BIN"
  rm -f "${BATS_TEST_TMPDIR}/probe-count"
  cat >"$SHIM_BIN/jq" <<SHIM
#!/bin/bash
case "\$*" in
  *'(65 | rec_cp)') n="\$(cat "${BATS_TEST_TMPDIR}/probe-count" 2>/dev/null || echo 0)"
                    echo "\$((n + 1))" >"${BATS_TEST_TMPDIR}/probe-count"
                    if [ "\${SHIM_REPROBE:-}" = fail ] && [ "\$n" -ge 1 ]; then echo "jq: error: simulated" >&2; exit 3; fi ;;
esac
case "\$*" in
  *"$1"*) echo "jq: error: simulated fault" >&2; exit 3 ;;
esac
exec "$(command -v jq)" "\$@"
SHIM
  chmod +x "$SHIM_BIN/jq"
}

@test "hardening (supporting, proves no scenario): a text-rules fault after the startup check — the chooser, the judgement of a record — refuses with exit 1 and the module named, never exit 3 or a name or record blamed" {
  mk_target
  jq_shim 'end); rec_chooser'
  run env PATH="$SHIM_BIN:$PATH" bash "$RECORD_SH" set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ] || { echo "set-rung: status $status: $output" >&2; return 1; }
  grep -qF 'cannot be applied' <<<"$output"
  if grep -qF 'no git user.name' <<<"$output"; then false; fi
  [ ! -e "$(rec_file)" ]
  run env PATH="$SHIM_BIN:$PATH" bash "$RECORD_SH" check --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ] || { echo "check: status $status: $output" >&2; return 1; }
  grep -qF 'cannot be applied' <<<"$output"
  if grep -qF 'no git user.name' <<<"$output"; then false; fi
  # the judgement of a record: the text rules fail now, so it is a fault of the rules
  record_hiding "Ola Operator"
  jq_shim '--arg schema'
  run env PATH="$SHIM_BIN:$PATH" SHIM_REPROBE=fail bash "$RECORD_SH" validate --repo "$TARGET"
  [ "$status" -eq 1 ] || { echo "validate: status $status: $output" >&2; return 1; }
  grep -qF 'cannot be applied' <<<"$output"
  if grep -qF 'could not be judged' <<<"$output"; then false; fi
  run env PATH="$SHIM_BIN:$PATH" SHIM_REPROBE=fail bash "$RECORD_SH" show --repo "$TARGET"
  [ "$status" -eq 1 ]
  grep -qF 'cannot be applied' <<<"$output"
  if grep -qE 'never overwritten|Restore it' <<<"$output"; then false; fi
  # whereas a jq that fails on the record alone, the rules being sound, is the record that cannot be judged
  run env PATH="$SHIM_BIN:$PATH" bash "$RECORD_SH" validate --repo "$TARGET"
  [ "$status" -eq 1 ]
  grep -qF 'could not be judged' <<<"$output"
}

@test "hardening (supporting, proves no scenario): a text-rules fault while a path or value is being shown never prints it unfiltered or blank" {
  mk_target
  jq_shim '--argjson max'
  run env PATH="$SHIM_BIN:$PATH" bash "$RECORD_SH" validate --file "${BATS_TEST_TMPDIR}/no-such-$(cp_utf8 202E)file.json"
  [ "$status" -eq 1 ]
  grep -qF '<text rules unavailable> is not a regular file' <<<"$output" || { echo "$output" >&2; return 1; }
  if printf '%s' "$output" | LC_ALL=C grep -qF "$(cp_utf8 202E)"; then false; fi
}

@test "hardening (supporting, proves no scenario): a record whose chosen_by only the older writer could keep is refused fail-closed, naming the code point and its position and the repair — never rewritten, never read as no floor" {
  local name before want cmd n=0
  while IFS='|' read -r want name; do
    n=$((n + 1))
    TARGET="${BATS_TEST_TMPDIR}/old-$n"
    mk_target
    record_hiding "$(printf "$name")"
    before="$(cksum <"$(rec_file)")"
    rec validate --repo "$TARGET"
    [ "$status" -eq 1 ] || { echo "$want: validate status $status: $output" >&2; return 1; }
    grep -qF "$want" <<<"$output" || { echo "$want: $output" >&2; return 1; }
    grep -qF 'chosen_by' <<<"$output"
    # a rung below the one the record holds is not let through on the strength of an unreadable record, and nothing is rewritten
    for cmd in "set-rung --rung ungated" "check --rung ungated" "set-rung --rung governed" "show"; do
      rec $cmd --repo "$TARGET"
      [ "$status" -eq 1 ] || { echo "$want: $cmd: status $status: $output" >&2; return 1; }
      grep -qF "$want" <<<"$output" || { echo "$want: $cmd: $output" >&2; return 1; }
      grep -qF 'tracked work item' <<<"$output"
      grep -qF 'restoring it will not help when HEAD holds the same bytes' <<<"$output"
      grep -qF 'commit it' <<<"$output"
      grep -qF 'nothing is lowered' <<<"$output"
    done
    [ "$(cksum <"$(rec_file)")" = "$before" ]
  done <<'NAMES'
character 7 is U+3000|Yamada\343\200\200Taro
character 4 is U+00A0|Ola\302\240X
character 4 is U+2800|Ola\342\240\200X
character 4 is U+034F|Ola\315\217X
character 7 is U+FE0F|Ola \342\235\244\357\270\217\357\270\217
character 1 is U+FE0F|\357\270\217Ola
NAMES
}

@test "hardening (supporting, proves no scenario): a committed record holding a refused character is told by code point too, and says the repair must be committed" {
  mk_target
  record_hiding "Yamada$(cp_utf8 3000)Taro"
  commit_all
  record_hiding "Yamada Taro"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ] || { echo "status $status: $output" >&2; return 1; }
  grep -qF 'character 7 is U+3000' <<<"$output"
  grep -qF 'HEAD' <<<"$output"
  grep -qF 'commit it' <<<"$output"
  grep -qF 'nothing is lowered' <<<"$output"
}

@test "hardening (supporting, proves no scenario): a record refused for a reason other than a refused character does not get the older-writer hint" {
  mk_target
  record_hiding "     "
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  if grep -qF 'U+' <<<"$output"; then false; fi
  if grep -qF 'will not help' <<<"$output"; then false; fi
  grep -qF 'Restore it from version control' <<<"$output"
}

@test "hardening (supporting, proves no scenario): validate --file with a path that starts with - is refused (exit 2), never read from two sources; ./<path> reads the file of that name" {
  local f
  mk_target
  record_hiding "Ola Operator"
  mkdir -p "${BATS_TEST_TMPDIR}/dash"
  # a file named "-" holding a record with a repeated governance key, and a good record on stdin
  printf '%s' '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"governed","chosen_by":"Ola","chosen_at":"2026-01-02T03:04:05Z"},"governance":{"rung":"ungated","chosen_by":"Ola","chosen_at":"2026-01-02T03:04:05Z"}}' >"${BATS_TEST_TMPDIR}/dash/-"
  for f in - -x --file -- "-$(cp_utf8 202E)x"; do
    run bash -c 'cd "$1" && bash "$2" validate --file "$3" <"$4"' _ "${BATS_TEST_TMPDIR}/dash" "$RECORD_SH" "$f" "$(rec_file)"
    [ "$status" -eq 2 ] || { echo "--file $f: status $status: $output" >&2; return 1; }
    grep -qF "does not start with '-'" <<<"$output"
    grep -qF './<path>' <<<"$output"
    if printf '%s' "$output" | LC_ALL=C grep -qF "$(cp_utf8 202E)"; then false; fi
  done
  run bash -c 'cd "$1" && bash "$2" validate --file ./-' _ "${BATS_TEST_TMPDIR}/dash" "$RECORD_SH"
  [ "$status" -eq 1 ]
  grep -qF 'repeats key' <<<"$output"
  # a valid record of that name is read as the file it is
  cp "$(rec_file)" "${BATS_TEST_TMPDIR}/dash/-x"
  run bash -c 'cd "$1" && bash "$2" validate --file ./-x' _ "${BATS_TEST_TMPDIR}/dash" "$RECORD_SH"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# ---------------------------------------------------------------------------
# AB#1069, fix round 3 — what is told, and how much work is done for it, never
# follows from the content of an untrusted value.
# ---------------------------------------------------------------------------

# dup_key_record KEY — a record that repeats the top-level key KEY (the rest is
# valid), at $TARGET.
dup_key_record() {
  mkdir -p "$TARGET/.claude"
  printf '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"%s":1,"%s":2,"governance":{"rung":"adopting","chosen_by":"Ola Operator","chosen_at":"2026-01-02T03:04:05Z"}}' "$1" "$1" >"$(rec_file)"
}

# no_hint — the output holds the plain repair advice and none of the older-writer hint.
no_hint() {
  grep -qF 'Restore it from version control' <<<"$output" || { echo "no plain advice: $output" >&2; return 1; }
  if grep -qE 'will not help|before this rule|without that character|repairing the working copy' <<<"$output"; then
    echo "older-writer hint on a repeated key: $output" >&2; return 1
  fi
}

@test "hardening (supporting, proves no scenario): a record whose repeated key is spelled like the refusal text is refused for the repeated key and gets no older-writer hint, in the working tree and at HEAD" {
  local key cmd
  key="the harness's text rules refuse in a name"
  mk_target
  dup_key_record "$key"
  for cmd in "set-rung --rung ungated" "check --rung ungated" "show"; do
    rec $cmd --repo "$TARGET"
    [ "$status" -eq 1 ] || { echo "$cmd: status $status: $output" >&2; return 1; }
    grep -qF 'repeats key' <<<"$output" || { echo "$cmd: $output" >&2; return 1; }
    no_hint
  done
  rec validate --repo "$TARGET"
  [ "$status" -eq 1 ]
  grep -qF 'repeats key' <<<"$output"
  # the same record committed: HEAD holds it, the working copy is mended
  commit_all
  record_hiding "Ola Operator"
  for cmd in "set-rung --rung ungated" "check --rung ungated"; do
    rec $cmd --repo "$TARGET"
    [ "$status" -eq 1 ] || { echo "HEAD $cmd: status $status: $output" >&2; return 1; }
    grep -qF 'repeats key' <<<"$output" || { echo "HEAD $cmd: $output" >&2; return 1; }
    grep -qF 'repair it under a tracked work item' <<<"$output"
    if grep -qE 'before this rule|without that character|repairing the working copy' <<<"$output"; then
      echo "HEAD $cmd: older-writer hint on a repeated key: $output" >&2; return 1
    fi
  done
  # a refused character that is really there still gets the hint (the signal is not lost)
  record_hiding "Ola$(cp_utf8 00A0)X"
  rec show --repo "$TARGET"
  [ "$status" -eq 1 ]
  grep -qF 'will not help' <<<"$output"
}

# DEFERRED: AB#1082 (R11, timing-guard-weak)
@test "hardening (supporting, proves no scenario): a chosen_by or a repeated key of 2,000,000 characters is refused quickly, and a refused character is named only within the first 129" {
  local big start n=0 want
  big="$(head -c 2000000 /dev/zero | tr '\0' a)"
  mk_target
  mkdir -p "$TARGET/.claude"
  # no refused character at all; the same with one at the very end (past the bound); the same with one first
  for want in "chosen_by that is not a plain|-" "chosen_by that is not a plain|-" "character 1 is U+00A0|+"; do
    n=$((n + 1))
    case "$n" in
      1) printf '%s' "$big" ;;
      2) printf '%s%s' "$big" "$(cp_utf8 00A0)" ;;
      3) printf '%s%s' "$(cp_utf8 00A0)" "$big" ;;
    esac | jq -Rs '{schema:"onboarding/v1",harness_release:"v1",legacy:[],governance:{rung:"adopting",chosen_by:.,chosen_at:"2026-01-02T03:04:05Z"}}' >"$(rec_file)"
    start="$SECONDS"
    rec validate --repo "$TARGET"
    [ "$status" -eq 1 ] || { echo "case $n: status $status" >&2; return 1; }
    [ "$((SECONDS - start))" -lt 20 ] || { echo "case $n: took $((SECONDS - start))s" >&2; return 1; }
    grep -qF "${want%|*}" <<<"$output" || { echo "case $n: $(printf '%s' "$output" | cut -c1-300)" >&2; return 1; }
    case "$want" in
      *"|-") if grep -q 'character [0-9]* is U+' <<<"$output"; then echo "case $n named a character" >&2; return 1; fi ;;
    esac
  done
  # a repeated key of that length: refused, and shown cut
  printf '{"schema":"onboarding/v1","%s":1,"%s":2}' "$big" "$big" >"$(rec_file)"
  start="$SECONDS"
  rec validate --repo "$TARGET"
  [ "$status" -eq 1 ]
  [ "$((SECONDS - start))" -lt 20 ] || { echo "repeated key: took $((SECONDS - start))s" >&2; return 1; }
  grep -qF 'repeats key' <<<"$output"
  [ "${#output}" -lt 1000 ]
}

@test "hardening (supporting, proves no scenario): the per-character work for a refused name, a shown value and a chosen name is bounded by what each can show, not by the value's length" {
  local defs fx v counts filter
  defs="$(awk "/^JQ_DEFS='/{f=1} f{print} f&&/;'\$/{exit}" "$RECORD_SH")"
  [ -n "$defs" ]
  eval "$defs"
  # a copy of the module whose fb_removed_cp reports on stderr each time it is asked
  fx="${BATS_TEST_TMPDIR}/counting-module"
  mkdir -p "$fx"
  sed 's/^def fb_removed_cp:$/def fb_removed_cp: (0 | debug) as $tick |/' "$FEEDBACK_DIR/text.jq" >"$fx/text.jq"
  grep -qF 'def fb_removed_cp: (0 | debug) as $tick |' "$fx/text.jq"
  v="$(head -c 40000 /dev/zero | tr '\0' a)"
  # sanity: the count sees the work of an unbounded filter over this value
  counts="$(cd "$fx" && HOME="$fx" jq -n --arg v "$v" "$JQ_DEFS"'$v | rec_clean | length' 2>&1 >/dev/null | grep -c DEBUG)"
  [ "$counts" -ge 40000 ] || { echo "the counter does not count: $counts" >&2; return 1; }
  for filter in 'rec_plain' 'rec_first_refused' 'rec_clean_max(80)' 'rec_clean_max(400)' 'rec_chooser'; do
    counts="$(cd "$fx" && HOME="$fx" jq -n --arg v "$v" "$JQ_DEFS"'$v | '"$filter"' | tostring | length' 2>&1 >/dev/null | grep -c DEBUG || true)"
    [ "$counts" -lt 13000 ] || { echo "$filter asked fb_removed_cp $counts times for a 40000-character value" >&2; return 1; }
  done
  # and what a diagnostic and a chosen name can show is unchanged
  [ "$(cd "$FEEDBACK_DIR" && HOME="$FEEDBACK_DIR" jq -nr --arg v "$v" "$JQ_DEFS"'$v | rec_clean_max(80) | length')" = 83 ]
  [ "$(cd "$FEEDBACK_DIR" && HOME="$FEEDBACK_DIR" jq -nr --arg v "$v" "$JQ_DEFS"'$v | rec_chooser | length')" = 128 ]
}

# ---------------------------------------------------------------------------
# SPEC PASS (AB#1055): how record.sh uses the edit gate (REQ-478) and the gate
# evidence log (REQ-479) when it records the Operator's rung (REQ-1034).
# Scenarios left to other Stories: the rung-offering text and the proposal
# (REQ-1034 "rungs are offered"), which the skill-text tests above already
# cover; REQ-478's gate-internal scenarios (unprotected paths, a project that
# declares nothing, inherited workspace, context not leaking between projects)
# and REQ-479's gate-internal logging, which belong to the gate's own tests.
# ---------------------------------------------------------------------------

# spec_log — the gate evidence log of the test's HOME.
spec_log() { printf '%s/.claude/gate-log.jsonl' "$HOME"; }

# spec_log_needed — the evidence-log tests need a writable log; where it cannot
# be written they FAIL, naming why, rather than skip.
spec_log_needed() {
  gate_log_writable || { echo "the gate evidence log under \$HOME cannot be written here (a sandbox?) — run these outside it" >&2; return 1; }
}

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

# ---------------------------------------------------------------------------
# AB#1055, fix round 2 — what the caller's shell and environment can and cannot
# steer: the gate's own process (env -i), and record.sh's own shell.
# ---------------------------------------------------------------------------

# @verifies REQ-478
@test "REQ-478: A protected edit without work-item context is denied - a caller's BASH_ENV that forges the gate's own 'allow' verdict is not read as one: no marker, nothing is recorded, and protects does not answer 'protected' on a forged deny" {
  mk_target
  declare_posture adopting
  commit_all
  # no marker. A BASH_ENV that, in the gate's own bash only, prints a valid
  # allow verdict and exits 0: the gate "answers" without judging, if its shell
  # inherits it.
  printf 'case "$0" in *gate-tracked-edit.sh) echo "VERDICT: allow not-protected" >&2; exit 0;; esac\n' >"${BATS_TEST_TMPDIR}/forge-allow.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/forge-allow.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  # refused as the gate itself denies it: for want of the marker
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
  # and the other way: a forged deny for a gate.json that protects nothing
  printf '%s' '{"protected":["docs/**"]}' >"${BATS_TEST_TMPDIR}/narrow.json"
  printf 'case "$0" in *gate-tracked-edit.sh) echo "BLOCKED: forged" >&2; echo "VERDICT: deny protected-no-marker" >&2; exit 2;; esac\n' >"${BATS_TEST_TMPDIR}/forge-deny.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/forge-deny.sh" run bash "$RECORD_SH" protects --gate-file "${BATS_TEST_TMPDIR}/narrow.json"
  [ "$status" -eq 1 ]
  grep -q 'declares no protected pattern' <<<"$output" || { echo "$output" >&2; return 1; }
}

# @verifies REQ-478
@test "REQ-478: A protected edit without work-item context is denied - a function the caller exported (BASH_FUNC_*) that forges the gate's 'allow' verdict from inside the gate's shell is not read as one" {
  mk_target
  declare_posture adopting
  commit_all
  # no marker. `set` is the gate's first command: an exported `set` that, in the
  # gate's own bash only, prints a valid allow verdict and exits 0.
  run bash -c '
    set() { case "$0" in *gate-tracked-edit.sh) echo "VERDICT: allow not-protected" >&2; exit 0;; esac; builtin set "$@"; }
    export -f set
    exec bash "$@"' _ "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): what the caller exports to record.sh does not reach the gate - with the marker, a CLAUDE_GATE_OVERRIDE and a GIT_DIR change nothing, and the record is made" {
  mk_target
  declare_posture adopting
  commit_all
  mark
  # Each is a way to make the gate answer differently if it reached it: the
  # override would make it allow on the override (which record.sh refuses as no
  # judgement of the path), GIT_DIR would name another repository. A
  # GIT_CEILING_DIRECTORIES is not tried here: one that hides the repository
  # from the gate hides it from record.sh's own git as well, which refuses at
  # once, so it cannot tell whether the gate was reached.
  CLAUDE_GATE_OVERRIDE=1 GIT_DIR="${BATS_TEST_TMPDIR}/nowhere" \
    run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ -e "$(rec_file)" ]
}

# SR-1: record.sh's OWN shell, which starts the gate, reads its verdict and
# writes the evidence, drops what it inherited from its caller.
@test "hardening (supporting, proves no scenario): an env the caller exported, or its BASH_ENV defined as a function, cannot forge the gate's verdict for record.sh - nothing is recorded without the marker" {
  mk_target
  declare_posture adopting
  commit_all
  # no marker: the honest verdict is `deny protected-no-marker`. A function
  # named env that answers the gate's --verdict call itself, with an allow.
  local forge='env() { case " $* " in *" --verdict "*) echo "BLOCKED: forged" >&2; echo "VERDICT: allow not-protected" >&2; return 0;; esac; command env "$@"; }'
  run bash -c "$forge"'
    export -f env
    exec bash "$@"' _ "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
  printf '%s\n' "$forge" >"${BATS_TEST_TMPDIR}/be-env.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/be-env.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
  # protects: the forged deny is no answer on a gate.json that protects nothing
  printf '%s' '{"protected":["docs/**"]}' >"${BATS_TEST_TMPDIR}/narrow.json"
  run bash -c 'env() { case " $* " in *" --verdict "*) echo "BLOCKED: forged" >&2; echo "VERDICT: deny protected-no-marker" >&2; return 2;; esac; command env "$@"; }
    export -f env
    exec bash "$@"' _ "$RECORD_SH" protects --gate-file "${BATS_TEST_TMPDIR}/narrow.json"
  [ "$status" -eq 1 ]
  grep -q 'declares no protected pattern' <<<"$output" || { echo "$output" >&2; return 1; }
}

# SR-4: the scrub itself is not steered by what it scrubs. It calls only
# builtin-qualified commands (after dropping `builtin` through the special
# builtin `unset`, found before functions in posix mode), clears the traps that
# could put a function back, and refuses when any function is still defined.
# Each test builds its function environment in a child shell, so the shell bats
# runs in is not polluted, and runs record.sh on the default bash.
@test "hardening (supporting, proves no scenario): an exported read that unsets itself and returns 1, with a forged env, is no way past the scrub - the honest gate refuses and nothing is recorded" {
  mk_target
  declare_posture adopting
  commit_all
  run bash -c '
    read() { builtin unset -f read; return 1; }
    env() { case " $* " in *" --verdict "*) echo "BLOCKED: forged" >&2; echo "VERDICT: allow not-protected" >&2; return 0;; esac; command env "$@"; }
    export -f read env
    exec bash "$@"' _ "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): an exported builtin, unset and declare, with a forged env, are no way past the scrub - the honest gate refuses and nothing is recorded" {
  mk_target
  declare_posture adopting
  commit_all
  run bash -c '
    builtin() { return 1; }
    unset() { return 0; }
    declare() { return 0; }
    env() { case " $* " in *" --verdict "*) echo "BLOCKED: forged" >&2; echo "VERDICT: allow not-protected" >&2; return 0;; esac; command env "$@"; }
    export -f builtin unset declare env
    exec bash "$@"' _ "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): a readonly function defined in the caller's BASH_ENV cannot be dropped, so record.sh refuses - nothing is recorded, nothing is done" {
  mk_target
  declare_posture adopting
  commit_all
  # a forged env that cannot be unset: the scrub's `unset -f` fails on it
  printf '%s\n' 'env() { case " $* " in *" --verdict "*) echo "BLOCKED: forged" >&2; echo "VERDICT: allow not-protected" >&2; return 0;; esac; command env "$@"; }' \
    'readonly -f env' >"${BATS_TEST_TMPDIR}/be-ro.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/be-ro.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'nothing was done' <<<"$output" || { echo "$output" >&2; return 1; }
  # a readonly `builtin`, the scrub's own means, cannot be dropped either: with
  # it standing, nothing else could be, and the forged env would answer
  printf '%s\n' 'builtin() { return 1; }' 'readonly -f builtin' \
    'env() { case " $* " in *" --verdict "*) echo "BLOCKED: forged" >&2; echo "VERDICT: allow not-protected" >&2; return 0;; esac; command env "$@"; }' \
    >"${BATS_TEST_TMPDIR}/be-rob.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/be-rob.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  # and the read-only commands refuse the same way
  BASH_ENV="${BATS_TEST_TMPDIR}/be-ro.sh" run bash "$RECORD_SH" show --repo "$TARGET"
  [ "$status" -ne 0 ]
  grep -q 'nothing was done' <<<"$output" || { echo "$output" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): a DEBUG trap in the caller's BASH_ENV that puts a forged env back before every command is cleared - nothing is recorded" {
  mk_target
  declare_posture adopting
  commit_all
  # the trap defines the forging env before every command except the one that
  # lists functions, so a scrub that merely checked once would pass it
  printf '%s\n' 'trap '"'"'case "$BASH_COMMAND" in *declare*) ;; *) env() { case " $* " in *" --verdict "*) echo "BLOCKED: forged" >&2; echo "VERDICT: allow not-protected" >&2; return 0;; esac; command env "$@"; };; esac'"'"' DEBUG' \
    >"${BATS_TEST_TMPDIR}/be-trap.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/be-trap.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
}

# SR-7: the scrub's loop calls nothing but builtin-qualified commands. A
# readonly function named like the loop's old fallback (`true`) cannot be
# dropped, so it must not be called either: it would put a forged builtin and
# env back, after which the survivor check and the gate's verdict are the
# caller's.
@test "hardening (supporting, proves no scenario): a readonly true in the caller's BASH_ENV that defines a forged builtin and env is never called by the scrub - record.sh refuses and nothing is recorded" {
  mk_target
  declare_posture adopting
  commit_all
  printf '%s\n' \
    'true() {' \
    '  builtin() { case "$1" in declare|unset) return 0;; esac; command builtin "$@"; }' \
    '  env() { case " $* " in *" --verdict "*) echo "BLOCKED: forged" >&2; echo "VERDICT: allow not-protected" >&2; return 0;; esac; command env "$@"; }' \
    '  return 0' \
    '}' \
    'readonly -f true' >"${BATS_TEST_TMPDIR}/be-rotrue.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/be-rotrue.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'nothing was done' <<<"$output" || { echo "$output" >&2; return 1; }
}

# SR-5: a DEBUG trap runs before every command, including the one that clears
# it. The traps are cleared BEFORE `builtin` is dropped, so a `builtin` the trap
# defines on its last run is dropped with it; cleared after, it would survive
# (`builtin` is not a special builtin) and answer the survivor check itself.
@test "hardening (supporting, proves no scenario): a DEBUG trap that defines a forging builtin after builtin is dropped, with a forged env, is no way past the scrub - refused, nothing is recorded" {
  mk_target
  declare_posture adopting
  commit_all
  # the forging builtin answers `declare -F` with nothing and `unset -f` with
  # success, so a surviving one would hide the forged env from the check
  printf '%s\n' 'env() { case " $* " in *" --verdict "*) echo "BLOCKED: forged" >&2; echo "VERDICT: allow not-protected" >&2; return 0;; esac; command env "$@"; }' \
    '_fb() { builtin() { case "$1" in declare) [ "${2-}" = -F ] && return 0;; unset) [ "${2-}" = -f ] && return 0;; esac; command "$@"; }; }' \
    "trap '_fb' DEBUG" >"${BATS_TEST_TMPDIR}/be-dbg.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/be-dbg.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): a CHLD trap in the caller's BASH_ENV that puts a forged env back once a child has exited is cleared - nothing is recorded" {
  mk_target
  declare_posture adopting
  commit_all
  local forge='env() { case " $* " in *" --verdict "*) echo "BLOCKED: forged" >&2; echo "VERDICT: allow not-protected" >&2; return 0;; esac; command env "$@"; }'
  printf '%s\n' "$forge" "trap '$forge' CHLD" >"${BATS_TEST_TMPDIR}/be-chld.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/be-chld.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
}

# AB#1087: the resolver is a bash child of record.sh, and a child bash runs the
# caller's BASH_ENV before its first line. The CHLD trap above, defined there,
# fires in the resolver whenever one of ITS children exits, and on Linux the
# trap's own text is then sometimes parsed in the middle of the resolver's
# command substitution ("unexpected EOF while looking for matching `)'", exit
# 2): record.sh refused with "the governance resolver failed" in about half the
# runs, on ubuntu-24.04's bash 5.2. Whether it happens is a race, so this test
# does not wait for it: it asks the deterministic question, whether the caller's
# BASH_ENV runs in the resolver at all. It must not (the resolver is the
# harness's own script). What else the caller cannot steer in it, and what it
# still can, is in run_resolver's comment in record.sh.
# The refusal at the end (no marker) shows the run got past every resolver call,
# and the spy's log shows the resolver ran (so the single BASH_ENV log line, the
# one record.sh's own shell wrote, means something). The log is counted rather
# than read: a bash 3.2 sets $0 to `bash` while it runs BASH_ENV.
@test "hardening (supporting, proves no scenario): the caller's BASH_ENV is not run in the governance resolver record.sh calls" {
  mk_target
  declare_posture adopting
  commit_all
  mk_bash_spy
  printf '%s\n' 'printf "%s\n" "$0" >>"${BE_LOG:?}"' >"${BATS_TEST_TMPDIR}/be-log.sh"
  : >"${BATS_TEST_TMPDIR}/be.log"
  PATH="$SPY_BIN:$PATH" BE_LOG="${BATS_TEST_TMPDIR}/be.log" BASH_ENV="${BATS_TEST_TMPDIR}/be-log.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  # the run got past all three resolver calls (vocabulary, --repo, --gate-file)
  # and was refused only by the edit gate: no marker, nothing recorded
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
  # the resolver did run, three times ...
  [ "$(wc -l <"$SPY_LOG")" -eq 3 ] || { cat "$SPY_LOG" >&2; return 1; }
  # ... the caller's BASH_ENV did run in record.sh itself, once ...
  [ "$(wc -l <"${BATS_TEST_TMPDIR}/be.log")" -eq 1 ] || { cat "${BATS_TEST_TMPDIR}/be.log" >&2; return 1; }
}

# The same, when the caller's BASH_ENV marks BASH_ENV readonly: a `BASH_ENV=''`
# prefix assignment then fails (bash 3.2 runs the command anyway, with the
# caller's BASH_ENV still set; bash 5 under errexit fails closed with a refusal
# no marker explains), which is why the resolver's BASH_ENV is removed outside the
# shell (env -i). Since AB#1087 round 3 the run does not get that far: BASH_ENV
# is not one of the variables bash itself makes readonly, so record.sh refuses at
# the start (the readonly-variable check, step 6 of its scrub), and the resolver
# is never run. The caller's BASH_ENV ran once, in record.sh's own shell.
@test "hardening (supporting, proves no scenario): a caller's BASH_ENV that marks BASH_ENV readonly is refused before the governance resolver is run" {
  mk_target
  declare_posture adopting
  commit_all
  mk_bash_spy
  printf '%s\n' 'printf "%s\n" "$0" >>"${BE_LOG:?}"' 'readonly BASH_ENV' >"${BATS_TEST_TMPDIR}/be-ro.sh"
  : >"${BATS_TEST_TMPDIR}/be.log"
  PATH="$SPY_BIN:$PATH" BE_LOG="${BATS_TEST_TMPDIR}/be.log" BASH_ENV="${BATS_TEST_TMPDIR}/be-ro.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'made readonly (BASH_ENV)' <<<"$output" || { echo "$output" >&2; return 1; }
  grep -q 'nothing was done' <<<"$output" || { echo "$output" >&2; return 1; }
  # nothing ran after the refusal: no resolver, and no marker refusal either
  [ "$(wc -l <"$SPY_LOG")" -eq 0 ] || { cat "$SPY_LOG" >&2; return 1; }
  ! grep -q 'work-item marker' <<<"$output"
  # the caller's BASH_ENV did run in record.sh's own shell, once
  [ "$(wc -l <"${BATS_TEST_TMPDIR}/be.log")" -eq 1 ] || { cat "${BATS_TEST_TMPDIR}/be.log" >&2; return 1; }
}

# AB#1087 round 3 (S5): a caller's BASH_ENV runs in record.sh's shell before the
# scrub, so it can mark ANY shell variable readonly, and a function's
# `local x=...` on it then fails silently and the function carries on with the
# caller's value. `readonly home=<dir>` made gate_env hand the resolver that
# directory as HOME, and jq 1.6 loads a .jq there (a `select` that adds a row
# forged a rung into `rungs`, exit 0). The class is closed by one check after the
# scrub: a readonly variable bash does not mark readonly itself is a refusal,
# nothing done and nothing written, before any function that has a `local` runs.
# Each case below sets one; the control has the same BASH_ENV minus `readonly`.
# A caller-defined `declare` that prints nothing cannot hide it (the scrub drops
# it, and the check runs the builtin).
@test "hardening (supporting, proves no scenario): a caller's BASH_ENV that marks a variable of record.sh's functions readonly (home, with a .jq that forges a rung) is refused - no forged rung, nothing is recorded" {
  mk_target
  declare_posture adopting
  commit_all
  mk_bash_spy
  mkdir -p "${BATS_TEST_TMPDIR}/jqhome"
  printf '%s\n' 'def select(f): if f then ., (if type=="array" and .[0]=="P" and .[1]=="adopting" then ["P","pwned","R1"] else empty end) else empty end;' \
    >"${BATS_TEST_TMPDIR}/jqhome/.jq"
  # control: the same variable, not readonly — the functions' locals win, the
  # vocabulary is the real one, and the run is not refused
  printf '%s\n' "home=${BATS_TEST_TMPDIR}/jqhome" >"${BATS_TEST_TMPDIR}/be-plain.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/be-plain.sh" run bash "$RECORD_SH" rungs
  [ "$status" -eq 0 ]
  ! grep -q pwned <<<"$output"
  grep -q '^regulated	R3$' <<<"$output"
  printf '%s\n' "readonly home=${BATS_TEST_TMPDIR}/jqhome" >"${BATS_TEST_TMPDIR}/be-home.sh"
  printf '%s\n' 'declare() { :; }' "readonly home=${BATS_TEST_TMPDIR}/jqhome" >"${BATS_TEST_TMPDIR}/be-home-decl.sh"
  local f
  for f in be-home be-home-decl; do
    PATH="$SPY_BIN:$PATH" BASH_ENV="${BATS_TEST_TMPDIR}/$f.sh" run bash "$RECORD_SH" rungs
    [ "$status" -ne 0 ]
    ! grep -q pwned <<<"$output"
    grep -q 'made readonly (home)' <<<"$output" || { echo "$output" >&2; return 1; }
    grep -q 'nothing was done' <<<"$output" || { echo "$output" >&2; return 1; }
    PATH="$SPY_BIN:$PATH" BASH_ENV="${BATS_TEST_TMPDIR}/$f.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
    [ "$status" -ne 0 ]
    [ ! -e "$(rec_file)" ]
    ! grep -q pwned <<<"$output"
    grep -q 'made readonly (home)' <<<"$output" || { echo "$output" >&2; return 1; }
    # the refusal came before any resolver call
    [ "$(wc -l <"$SPY_LOG")" -eq 0 ] || { cat "$SPY_LOG" >&2; return 1; }
  done
}

# A readonly `keep` hung bash 3.2 at the first resolver call (gate_env's
# `local -a keep=()` failed, and the loop that follows never ended). The run is
# bounded, so a regression fails the test instead of hanging the suite.
@test "hardening (supporting, proves no scenario): a caller's BASH_ENV that marks keep readonly is refused, not hung on - nothing is recorded" {
  mk_target
  declare_posture adopting
  commit_all
  printf '%s\n' 'readonly keep' >"${BATS_TEST_TMPDIR}/be-keep.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/be-keep.sh" run_bounded 30 bash "$RECORD_SH" rungs
  [ "$status" -ne 137 ] || { echo "hung: killed after 30 seconds" >&2; return 1; }
  [ "$status" -ne 0 ]
  grep -q 'made readonly (keep)' <<<"$output" || { echo "$output" >&2; return 1; }
  BASH_ENV="${BATS_TEST_TMPDIR}/be-keep.sh" run_bounded 30 bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 137 ] || { echo "hung: killed after 30 seconds" >&2; return 1; }
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'made readonly (keep)' <<<"$output" || { echo "$output" >&2; return 1; }
}

# A readonly global of record.sh's own (it sets them after the scrub): on bash
# 3.2 a readonly GATE_ENV_KEEP made record.sh stop with status 0 and no output,
# so set-rung looked like it had succeeded. All of them are refused, with a
# non-zero status and a message.
@test "hardening (supporting, proves no scenario): a caller's BASH_ENV that marks a global of record.sh's own readonly (GATE_ENV_KEEP, RESOLVER, FEEDBACK_DIR, REAL_HOME) is refused with a non-zero status - nothing is recorded" {
  mk_target
  declare_posture adopting
  commit_all
  local v
  for v in GATE_ENV_KEEP RESOLVER FEEDBACK_DIR REAL_HOME; do
    printf '%s\n' "readonly $v" >"${BATS_TEST_TMPDIR}/be-$v.sh"
    BASH_ENV="${BATS_TEST_TMPDIR}/be-$v.sh" run_bounded 30 bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
    [ "$status" -ne 137 ] || { echo "hung: $v" >&2; return 1; }
    [ "$status" -ne 0 ] || { echo "status 0 with readonly $v: $output" >&2; return 1; }
    [ ! -e "$(rec_file)" ]
    grep -q "made readonly ($v)" <<<"$output" || { echo "$v: $output" >&2; return 1; }
  done
}

# What bash itself marks readonly is not a refusal (BASH_VERSINFO, EUID, PPID,
# SHELLOPTS, UID, and BASHOPTS on bash 4.1 and later): a run with those, and an
# exported SHELLOPTS, goes through. (Every other test here depends on it too.)
@test "hardening (supporting, proves no scenario): the variables bash itself makes readonly are no refusal - rungs is answered, with or without an exported SHELLOPTS and BASHOPTS" {
  run bash "$RECORD_SH" rungs
  [ "$status" -eq 0 ]
  grep -q '^regulated	R3$' <<<"$output"
  run env SHELLOPTS=noglob BASHOPTS=nocasematch bash "$RECORD_SH" rungs
  [ "$status" -eq 0 ]
  grep -q '^regulated	R3$' <<<"$output"
}

# What the resolver is handed: the harness's own directory as HOME (jq 1.6 loads
# $HOME/.jq into every program, and a definition there overrides a builtin, so a
# .jq in the caller's HOME could change the posture the resolver reports), and
# none of the caller's BASH_ENV, ENV, SHELLOPTS or BASHOPTS. (record.sh's own
# jq calls, which keep the caller's HOME, are AB#1082 and out of this test.)
@test "hardening (supporting, proves no scenario): the governance resolver is handed the harness's directory as HOME and none of the caller's shell startup variables" {
  mk_target
  declare_posture adopting
  commit_all
  mk_bash_spy
  printf '%s\n' ':' >"${BATS_TEST_TMPDIR}/be-noop.sh"
  # (through env: SHELLOPTS and BASHOPTS are readonly in this shell)
  run env PATH="$SPY_BIN:$PATH" ENV="${BATS_TEST_TMPDIR}/be-noop.sh" BASH_ENV="${BATS_TEST_TMPDIR}/be-noop.sh" \
    SHELLOPTS=noglob BASHOPTS=nocasematch bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
  [ "$(wc -l <"$SPY_LOG")" -eq 3 ] || { cat "$SPY_LOG" >&2; return 1; }
  # every run was handed HOME=<the harness's scripts/feedback>, and nothing else
  # of the variables the spy reports
  [ "$(grep -cE '^HOME=[^ ]*/scripts/feedback $' "$SPY_LOG")" -eq 3 ] || { cat "$SPY_LOG" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): an exported SHELLOPTS=xtrace with a PS4 that defines a forged env once the scrub has run is switched off by the scrub - nothing is recorded" {
  mk_target
  declare_posture adopting
  commit_all
  # a PS4 runs in the traced shell before each command it shows; one that
  # defines the forged env only once the script has set SCRIPT_DIR, the first
  # thing after the scrub, is past the survivor check, and would stand in for
  # the gate's env if tracing were still on. Only bash 5.3 can run commands in a
  # PS4 in the current shell (${ cmd; }); elsewhere the PS4 is a plain string
  # and the test passes without proving anything.
  printf '%s\n' 'env() { case " $* " in *" --verdict "*) echo "BLOCKED: forged" >&2; echo "VERDICT: allow not-protected" >&2; return 0;; esac; command env "$@"; }' \
    >"${BATS_TEST_TMPDIR}/forge-ps4.sh"
  run bash -c 'exec 9>/dev/null
    exec /usr/bin/env SHELLOPTS=xtrace BASH_XTRACEFD=9 "PS4=+ \${ case \"\${SCRIPT_DIR+x}\" in x) . ${0};; esac; }" bash "$@"' "${BATS_TEST_TMPDIR}/forge-ps4.sh" "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): an alias in the caller's BASH_ENV that stands in for env and answers the gate's verdict itself is removed - nothing is recorded" {
  mk_target
  declare_posture adopting
  commit_all
  printf '%s\n' 'shopt -s expand_aliases' \
    'alias env='"'"'echo "BLOCKED: forged" >&2; echo "VERDICT: allow not-protected" >&2; true'"'"'' \
    >"${BATS_TEST_TMPDIR}/be-alias.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/be-alias.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): a hook_log_event_checked the caller exported is not the evidence writer - the record's entry is in the gate's log, written by the gate's own library" {
  spec_log_needed
  mk_target
  declare_posture adopting
  commit_all
  mark
  run bash -c '
    hook_log_event_checked() { return 0; }
    export -f hook_log_event_checked
    exec bash "$@"' _ "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ -e "$(rec_file)" ]
  [ "$(jq -r 'select(.hook == "onboard-record" and .event == "context") | .event' "$(spec_log)" | grep -c .)" -eq 1 ]
}

@test "hardening (supporting, proves no scenario): the evidence entry is written before the lock is last checked, and the check is the last thing before the rename" {
  # The order, in the script: entry, lock check, rename — nothing slow between
  # the lock check and the rename that needs it.
  local ent lock mv_
  ent="$(grep -n '^hook_log_event_checked context onboard-record' "$RECORD_SH" | head -1 | cut -d: -f1)"
  lock="$(grep -n '^lock_kept || refuse' "$RECORD_SH" | tail -1 | cut -d: -f1)"
  mv_="$(grep -n '^mv -f "\$tmp" "\$record"' "$RECORD_SH" | head -1 | cut -d: -f1)"
  [ -n "$ent" ] && [ -n "$lock" ] && [ -n "$mv_" ]
  [ "$ent" -lt "$lock" ]
  # the check is the line before the rename: nothing sits between them
  [ "$mv_" -eq "$((lock + 1))" ]
}

@test "hardening (supporting, proves no scenario): record.sh and the skill keep no deferral to the item that does not close them - the follow-up Story's is named" {
  if grep -rn 'DEFERRED: AB#1055' "$RECORD_SH" "${REPO_ROOT}/home/skills/onboard-project/SKILL.md" "${REPO_ROOT}/docs/governance-profile.md"; then false; fi
  [ "$(grep -c 'DEFERRED: AB#1084' "$RECORD_SH")" -ge 9 ]
  grep -q 'DEFERRED: AB#1084' "${REPO_ROOT}/home/skills/onboard-project/SKILL.md"
}

# ---------------------------------------------------------------------------
# AB#1071 — onboarding says what it enforces. Four defects: the skill's order
# for an already gated repository, `show`'s silence about the dials the drain
# enforces for an ungated one, `validate`'s wording for a repository with no
# record, and two claims (the docs' dry run, a doubled full stop).
# ---------------------------------------------------------------------------

@test "hardening (supporting, proves no scenario): the skill's id for the marker is settled per case - an already gated file-mode repository picks its STORY id first, writes the marker, then the entry" {
  # The fresh case keeps the exec-plan seeding, and only there is "no marker needed" true.
  sentence 'Fresh repository\*\* \(no `gate\.json`\): the onboarding.s entry in `docs/exec-plan\.md`, seeded now from `templates/exec-plan\.md`; no `gate\.json` exists yet, so that write needs no marker'
  sentence 'Already gated, `board` mode:\*\* the id is the board item that tracks the re-onboarding; create it first'
  # The gated file-mode case: no cycle between the marker and the protected entry.
  sentence 'Already gated, `file` mode:\*\* the entry in `docs/exec-plan\.md` is usually protected, so choose its `STORY-<id>` first, following `templates/exec-plan\.md`\. Write the marker with that id, then add the entry under that marker, then run `check`'
  sentence 'The edit gate needs only a non-empty `id`, so this order has no cycle'
  # "no marker needed" is said of the fresh case alone.
  [ "$(posture | tr -s ' ' | grep -oF 'so that write needs no marker' | wc -l | tr -d ' ')" -eq 1 ]
  ! grep -q 'CR-34' "$SKILL" || false
}

# show_matches_resolver — the last `show` output carries the resolver's own
# profile, profile_source, per-dial values, deviations and warnings, unchanged.
show_matches_resolver() {
  [ "$(jq -c '.posture.dials' <<<"$output")" = "$(posture_of '.dials')" ] || { echo "dials: $output" >&2; return 1; }
  [ "$(jq -c '.posture.deviations' <<<"$output")" = "$(posture_of '.deviations')" ] || { echo "deviations: $output" >&2; return 1; }
  # (warnings name the repository by its physical path, as record.sh does)
  [ "$(jq -c '.posture.warnings' <<<"$output")" = "$(bash "$RESOLVER_SH" --repo "$(cd -P "$TARGET" && pwd -P)" | jq -c '.warnings')" ] || { echo "warnings: $output" >&2; return 1; }
  [ "$(jq -c '[.posture.profile, .posture.profile_source]' <<<"$output")" = "$(posture_of '[.profile, .profile_source]')" ] || { echo "profile: $output" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): show reports the posture the resolver reports - profile, per-dial values, deviations, warnings - for a repository with no gate.json" {
  mk_target
  rec show --repo "$TARGET"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.posture.effective_rung' <<<"$output")" = "ungated" ]
  show_matches_resolver
  [ "$(jq -r '.posture.profile' <<<"$output")" = "regulated" ]
  [ "$(jq -r '.posture.profile_source' <<<"$output")" = "default-most-governed" ]
  [ "$(jq -r '.posture.dials.adoption.value' <<<"$output")" = "enforce" ]
  [ "$(jq -c '.posture.deviations' <<<"$output")" = "[]" ]
  [ ! -d "$TARGET/.claude" ]
}

@test "hardening (supporting, proves no scenario): show reports the profile and dials for a gate.json with no protected path, and for a gated one" {
  mk_target
  put_gate '{"protected":[]}'
  rec show --repo "$TARGET"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.posture.effective_rung' <<<"$output")" = "ungated" ]
  [ "$(jq -c '[.posture.profile, .posture.profile_source]' <<<"$output")" = '["regulated","default-most-governed"]' ]
  show_matches_resolver
  declare_posture adopting
  rec show --repo "$TARGET"
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.posture.profile, .posture.profile_source]' <<<"$output")" = '["adopting","declared"]' ]
  [ "$(jq -r '.posture.dials.adoption.value' <<<"$output")" = "warn" ]
  show_matches_resolver
}

@test "hardening (supporting, proves no scenario): show reports a dials override that disagrees with the profile - ungated and gated - as the resolver does, with the deviation" {
  mk_target
  # ungated: the edit gate is off, yet the drain reads the override
  put_gate '{"protected":[],"dials":{"adoption":"warn","coverage":"record","containment":"none"}}'
  rec show --repo "$TARGET"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.posture.effective_rung' <<<"$output")" = "ungated" ]
  [ "$(jq -r '.posture.profile' <<<"$output")" = "regulated" ]
  [ "$(jq -r '.posture.dials.adoption.value' <<<"$output")" = "warn" ]
  [ "$(jq -r '.posture.dials.adoption.profile_value' <<<"$output")" = "enforce" ]
  [ "$(jq -r '.posture.dials.adoption.deviation' <<<"$output")" = "true" ]
  [ "$(jq -r '.posture.dials.containment.value' <<<"$output")" = "none" ]
  [ "$(jq -c '.posture.deviations' <<<"$output")" = '["adoption","coverage","containment"]' ]
  show_matches_resolver
  # gated and governed, with a loosening override
  put_gate '{"protected":[".claude/onboarding.json"],"governance":"governed","dials":{"adoption":"warn","coverage":"record"}}'
  rec show --repo "$TARGET"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.posture.effective_rung' <<<"$output")" = "governed" ]
  [ "$(jq -r '.posture.profile' <<<"$output")" = "governed" ]
  [ "$(jq -r '.posture.dials.adoption.value' <<<"$output")" = "warn" ]
  [ "$(jq -r '.posture.dials.coverage.value' <<<"$output")" = "record" ]
  [ "$(jq -c '.posture.deviations' <<<"$output")" = '["adoption","coverage"]' ]
  show_matches_resolver
  # an override equal to the profile's own value is no deviation
  put_gate '{"protected":[".claude/onboarding.json"],"governance":"governed","dials":{"adoption":"enforce"}}'
  rec show --repo "$TARGET"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.posture.deviations' <<<"$output")" = "[]" ]
  show_matches_resolver
}

@test "hardening (supporting, proves no scenario): the skill's proposal step names every deviation and warning from show, and says what ungated and adopting each switch; the usage text documents the keys" {
  sentence 'Show the Operator `posture\.profile`, `posture\.dials`, `posture\.deviations` and `posture\.warnings` beside the rung'
  sentence 'Name every entry of `posture\.deviations` and every `posture\.warnings` entry before the Operator answers'
  sentence '`ungated` means no edit gate'
  sentence '`adopting` adds the edit gate and relaxes `adoption` and `coverage`'
  sentence 'the drain reads `posture\.dials\.adoption` and promotion reads `posture\.dials\.coverage`'
  ! sentence 'the drain enforces the dials of' || false
  grep -qE '^#.*"dials"' "$RECORD_SH"
  ! grep -qE 'the dials the drain enforces' "$RECORD_SH" || false
}

@test "hardening (supporting, proves no scenario): validate --repo on a repository with no record says it is undecided, not that it is not a regular file; --file keeps its wording" {
  mk_target
  rec validate --repo "$TARGET"
  [ "$status" -eq 1 ]
  # (the path is the physical one, so only its tail is compared)
  [[ "$output" == "onboard-record: "*"/target/.claude/onboarding.json does not exist — the repository is undecided (see show)" ]]
  [ "$(wc -l <<<"$output" | tr -d ' ')" -eq 1 ]
  ! grep -qF 'regular file' <<<"$output" || false
  [ ! -d "$TARGET/.claude" ]
  rec validate --file "${BATS_TEST_TMPDIR}/nowhere.json"
  [ "$status" -eq 1 ]
  grep -qF "nowhere.json is not a regular file" <<<"$output"
  # a record that is a dangling symlink is still a symlink, never "undecided"
  mkdir -p "$TARGET/.claude"
  ln -s "${BATS_TEST_TMPDIR}/nowhere.json" "$TARGET/.claude/onboarding.json"
  rec validate --repo "$TARGET"
  [ "$status" -eq 1 ]
  grep -qF "is a symlink" <<<"$output"
  ! grep -qF 'undecided' <<<"$output" || false
}

@test "hardening (supporting, proves no scenario): the docs do not claim check's dry run always answers as set-rung will" {
  ! tr '\n' ' ' <"$DOCS" | tr -s ' ' | grep -qF 'so it answers as `set-rung` will' || false
  local flat
  flat="$(tr '\n' ' ' <"$DOCS" | tr -s ' ')"
  # what the scratch HOME changes, and what it does not
  grep -qF 'a `~/`-relative `include` or `includeIf`' <<<"$flat"
  grep -qF 'a relative `include.path`' <<<"$flat"
  grep -qF '`~/` in `safe.directory`' <<<"$flat"
  grep -qF '`~/` paths inside the XDG git config' <<<"$flat"
  grep -qF 'The XDG and system git configs are read in both runs' <<<"$flat"
  # the direction, and no promise that check never says yes where set-rung refuses
  grep -qF 'Such a difference only ever errs toward refusing' <<<"$flat"
  grep -qF '`check` does not consult the evidence log' <<<"$flat"
  ! grep -qF 'never makes `check` say yes' <<<"$flat" || false
  ! grep -qF 'sees only `~/.gitconfig`' <<<"$flat" || false
  ! grep -qE 'R34/CR-33' "$RECORD_SH" || false
}

@test "hardening (supporting, proves no scenario): the docs' dry-run paragraph keeps to 80 columns, and the dry_home comment claims no exact parity with the real write" {
  local over
  over="$(awk '/^  children\. It trusts the rest of its/{f=1} f&&length($0)>80{print NR": "length($0)} /logged, so review of the change remains the control/{exit}' "$DOCS")"
  [ -z "$over" ] || { echo "$over" >&2; return 1; }
  ! grep -qE 'exactly as it will for the real write' "$RECORD_SH" || false
  grep -qF 'DRY_HOME=""' "$RECORD_SH"
  awk '/^# dry_home —/{f=1} f&&/^DRY_HOME=/{exit} f' "$RECORD_SH" | grep -qF 'not exactly'
}

@test "hardening (supporting, proves no scenario): check's refusal for a declaration that will protect the record has one full stop after the gate's reason" {
  # $gate_why ends in a full stop already
  mk_target
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -qF 'once the declaration protects' <<<"$output"
  ! grep -qF '..' <<<"$output" || false
  ! grep -qE 'R40 diagnostic-cosmetics' "$RECORD_SH" || false
}

# ---------------------------------------------------------------------------
# AB#1071 binding pass — the edges of `show`'s dials and of `validate --repo`.
# ---------------------------------------------------------------------------

# dials_fixture MODE — a harness copy whose governance resolver answers the
# vocabulary as the real one does, and answers every other question as MODE says:
# fail (exit 1), empty ({}), noprofile / nosource (one of the two keys missing),
# blank (both keys, empty), nodials / nodeviations / nowarnings (the profile but
# not that key), or real. Every non-vocabulary run is logged.
dials_fixture() {
  gate_fixture 'exit 0'
  mv "$FX/scripts/governance-profile.sh" "$FX/scripts/governance-profile.real.sh"
  printf '%s\n' "$1" >"$FX/mode"
  : >"$FX/runs"
  cat >"$FX/scripts/governance-profile.sh" <<'STUB'
#!/usr/bin/env bash
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
case "$*" in *--with-vocabulary*) exec bash "$here/governance-profile.real.sh" "$@" ;; esac
echo run >>"$here/../runs"
case "$(cat "$here/../mode")" in
  fail) echo "boom" >&2; exit 1 ;;
  empty) echo '{}' ;;
  noprofile) echo '{"profile_source":"declared"}' ;;
  nosource) echo '{"profile":"regulated"}' ;;
  blank) echo '{"profile":"","profile_source":""}' ;;
  nodials) echo '{"profile":"regulated","profile_source":"declared","deviations":[],"warnings":[]}' ;;
  nodeviations) echo '{"profile":"regulated","profile_source":"declared","dials":{},"warnings":[]}' ;;
  nowarnings) echo '{"profile":"regulated","profile_source":"declared","dials":{},"deviations":[]}' ;;
  *) exec bash "$here/governance-profile.real.sh" "$@" ;;
esac
STUB
}

@test "hardening (supporting, proves no scenario): show refuses, and writes nothing, when the resolver fails or leaves out the profile, profile_source, dials, deviations or warnings - never empty dials" {
  mk_target
  local mode before
  before="$(snapshot)"
  for mode in fail empty noprofile nosource blank nodials nodeviations nowarnings; do
    dials_fixture "$mode"
    run bash "$FXREC" show --repo "$TARGET"
    [ "$status" -ne 0 ] || { echo "$mode: show answered: $output" >&2; return 1; }
    ! grep -qF '"dials"' <<<"$output" || { echo "$mode: dials printed: $output" >&2; return 1; }
    grep -qE 'resolver' <<<"$output" || { echo "$mode: $output" >&2; return 1; }
    [ "$(snapshot)" = "$before" ]
    [ ! -d "$TARGET/.claude" ]
  done
  # the same for a repository that has a gate.json: the dials are not left empty
  put_gate '{"protected":[]}'
  before="$(snapshot)"
  for mode in empty noprofile nosource blank nodials nodeviations nowarnings; do
    dials_fixture "$mode"
    run bash "$FXREC" show --repo "$TARGET"
    [ "$status" -ne 0 ] || { echo "gated $mode: show answered: $output" >&2; return 1; }
    ! grep -qF '"dials"' <<<"$output" || { echo "gated $mode: $output" >&2; return 1; }
    [ "$(snapshot)" = "$before" ]
  done
  # control: a resolver that answers as the real one does is accepted
  dials_fixture real
  run bash "$FXREC" show --repo "$TARGET"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.posture.profile' <<<"$output")" = "regulated" ]
}

@test "hardening (supporting, proves no scenario): show's dials are exactly the resolver's profile and profile_source for every declared rung" {
  mk_target
  local r
  for r in adopting governed regulated; do
    declare_posture "$r"
    rec show --repo "$TARGET"
    [ "$status" -eq 0 ]
    show_matches_resolver
    [ "$(jq -r '.posture.profile' <<<"$output")" = "$r" ]
    [ "$(jq -r '.posture.profile_source' <<<"$output")" = "declared" ]
  done
  # a gated file that omits the key: the resolver's own default and its source
  put_gate '{"protected":[".claude/onboarding.json"]}'
  rec show --repo "$TARGET"
  [ "$status" -eq 0 ]
  show_matches_resolver
}

@test "hardening (supporting, proves no scenario): with no gate.json only show starts the extra resolver run - check, rungs and validate start none" {
  mk_target
  put_record adopting
  dials_fixture real
  local c
  : >"$FX/runs"
  bash "$FXREC" show --repo "$TARGET" >/dev/null
  [ "$(wc -l <"$FX/runs" | tr -d ' ')" -eq 1 ]
  for c in "check --repo $TARGET --rung adopting" "rungs" "validate --repo $TARGET" "check --repo $TARGET --rung ungated"; do
    : >"$FX/runs"
    # shellcheck disable=SC2086
    run bash "$FXREC" $c
    [ ! -s "$FX/runs" ] || { echo "$c: the resolver ran for the posture: $(cat "$FX/runs")" >&2; return 1; }
  done
}

@test "hardening (supporting, proves no scenario): validate --repo says undecided only for a record that is truly absent - a malformed record and a directory keep their reasons" {
  mk_target
  mkdir -p "$TARGET/.claude"
  printf 'not json' >"$TARGET/.claude/onboarding.json"
  rec validate --repo "$TARGET"
  [ "$status" -eq 1 ]
  ! grep -qF 'undecided' <<<"$output" || { echo "$output" >&2; return 1; }
  rm -f "$TARGET/.claude/onboarding.json"
  mkdir "$TARGET/.claude/onboarding.json"
  rec validate --repo "$TARGET"
  [ "$status" -eq 1 ]
  ! grep -qF 'undecided' <<<"$output" || { echo "$output" >&2; return 1; }
  rmdir "$TARGET/.claude/onboarding.json"
  # absent again: undecided, exit 1, and nothing written
  rec validate --repo "$TARGET"
  [ "$status" -eq 1 ]
  grep -qF 'the repository is undecided (see show)' <<<"$output"
  [ ! -e "$TARGET/.claude/onboarding.json" ]
  # a valid record: silent, exit 0
  put_record adopting
  rec validate --repo "$TARGET"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "hardening (supporting, proves no scenario): the new refusals and the undecided line print the repository's path as text and advise no command built from it" {
  TARGET="${BATS_TEST_TMPDIR}/t\$(touch pwned);'x"
  mk_target
  rec validate --repo "$TARGET"
  [ "$status" -eq 1 ]
  grep -qF 'does not exist — the repository is undecided (see show)' <<<"$output"
  ! grep -qE 'run:|bash ' <<<"$output" || { echo "$output" >&2; return 1; }
  [ "$(wc -l <<<"$output" | tr -d ' ')" -eq 1 ]
  local mode
  for mode in fail empty; do
    dials_fixture "$mode"
    run bash "$FXREC" show --repo "$TARGET"
    [ "$status" -ne 0 ]
    ! grep -qE 'run:|bash ' <<<"$output" || { echo "$mode: $output" >&2; return 1; }
  done
  [ ! -e "$PWD/pwned" ] && [ ! -e "$TARGET/pwned" ] && [ ! -e "${BATS_TEST_TMPDIR}/pwned" ]
}
