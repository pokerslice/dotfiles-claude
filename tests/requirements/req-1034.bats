#!/usr/bin/env bats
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

# @verifies REQ-1034
@test "REQ-1034: The rungs are offered with their consequences - every rung is offered to the Operator" {
  [ -f "$SKILL" ]
  has 'offer'
  has 'ungated'
  has 'adopting'
  has 'governed'
  has 'regulated'
}

# @verifies REQ-1034
@test "REQ-1034: The rungs are offered with their consequences - each states what the project signs up for, ungated included" {
  # The table covers R1-R3; the ungated rung must be offered in the same breath,
  # not only explained away as "not a profile you write".
  has 'offer[^.]*(ungated|R0)|(ungated|R0)[^.]*offer'
  has 'signing up for|signs up for'
  run has 'R0 is not a profile you write'
  [ "$status" -ne 0 ]
}

# @verifies REQ-1034
@test "REQ-1034: The rungs are offered with their consequences - the fresh-onboarding rung is the one proposed" {
  has 'propos'
  has 'adopting[^.]*(propos|default)|(propos|default)[^.]*adopting'
  has 'propos[^.]*(fresh|default)|fresh[^.]*propos'
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - ungated" {
  has 'ungated[^.]*(no .?governance|declare|record)'
  has 'chose|chosen|choice'
  has 'who[^.]*when|when[^.]*who|chosen by|chose[^.]*(at|on)'
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - the fresh-onboarding rung" {
  has 'governance.{0,12}adopting'
  has 'record[^.]*(rung|choice)|(rung|choice)[^.]*record'
  has 'who[^.]*when|when[^.]*who|chosen by'
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - a higher rung" {
  has 'governed|regulated'
  has 'record[^.]*(rung|choice)|(rung|choice)[^.]*record'
  has 'name[sd]? the rung'
  has 'who[^.]*when|when[^.]*who|chosen by'
}

# @verifies REQ-1034
@test "REQ-1034: Nothing is declared without a choice - no posture is written and onboarding reports it undecided" {
  has 'no choice|not chosen|without a choice|declin'
  has 'undecided'
  has 'not write|never write|no .?governance'
}

# @verifies REQ-1034
@test "REQ-1034: Onboarding again does not change the rung silently - the recorded rung is shown and kept" {
  has 're-?onboard|onboard(ing|s)? (the project )?again|already (has a )?recorded'
  has 'show[^.]*recorded|recorded[^.]*shown'
  has 'unchanged'
}

# @verifies REQ-1034
@test "REQ-1034: A lower rung is not reached through onboarding - the lowering rule governs and the declaration stays" {
  has 'lower(ing)? (a|the)? ?rung|demot'
  has 'unchanged until|stays? (as|at)|remains'
  has 'not (applied|written|reached)|never[^.]*lower'
}

# ===========================================================================
# BEHAVIOUR — scripts/onboard/record.sh against a throwaway target repository.
#
# The nine tests above read the skill's prose. The ones below drive the script
# that is the ONE writer of the record (.claude/onboarding.json, schema
# onboarding/v1) and assert what an Operator can observe: the rung recorded,
# who chose it, when, what `show` reports, and that a refused choice leaves the
# record and the declaration byte for byte as they were.
#
# What the script does NOT do is write gate.json — declaring the posture there
# is the skill's step, after the script accepts the choice. So "the declared
# posture" is asserted here as: the record names the rung; gate.json is not
# touched by the script; and the resolver's answer is unchanged when a choice
# is refused.
#
# HERMETIC: target repos live under BATS_TEST_TMPDIR; HOME, TMPDIR and git's
# global and system config are pointed away so the operator's identity never
# leaks in.
# ===========================================================================

RECORD_SH="${REPO_ROOT}/scripts/onboard/record.sh"
RESOLVER_SH="${REPO_ROOT}/scripts/governance-profile.sh"
SEAM_GATE='Onboarding record is well-formed (.claude/onboarding.json, REQ-1034)'
SEAM_HEADER="echo \"== ${SEAM_GATE} ==\""
SEAM_END='[ "$obr_fail" -eq 0 ] || fail=1'

setup() {
  export HOME="${BATS_TEST_TMPDIR}/home"
  mkdir -p "$HOME"
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
  TARGET="${BATS_TEST_TMPDIR}/target"
}

# mk_target [NAME] — a git repo at $TARGET whose local user.name is NAME
# (default "Ola Operator"); NAME="" leaves it unset.
mk_target() {
  mkdir -p "$TARGET"
  git -C "$TARGET" init -q
  if [ "${1-Ola Operator}" != "" ]; then git -C "$TARGET" config user.name "${1-Ola Operator}"; fi
}

# put_gate JSON — write the target's .claude/gate.json.
put_gate() {
  mkdir -p "$TARGET/.claude"
  printf '%s\n' "$1" >"$TARGET/.claude/gate.json"
}

rec() { run bash "$RECORD_SH" "$@"; }
rec_file() { printf '%s/.claude/onboarding.json' "$TARGET"; }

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
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - ungated names rung, who and when" {
  mk_target
  choose ungated
  [ "$status" -eq 0 ]
  rung_is ungated
  rec show --repo "$TARGET"
  [ "$(jq -r '.status' <<<"$output")" = "recorded" ]
  [ "$(jq -r '.rung' <<<"$output")" = "ungated" ]
  [ "$(jq -r '.chosen_by' <<<"$output")" = "Ola Operator" ]
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - the fresh-onboarding rung names rung, who and when" {
  mk_target
  choose adopting
  [ "$status" -eq 0 ]
  rung_is adopting
  rec show --repo "$TARGET"
  [ "$(jq -r '.status' <<<"$output")" = "recorded" ]
  [ "$(jq -r '.rung' <<<"$output")" = "adopting" ]
  [ "$(jq -r '.chosen_at' <<<"$output")" = "$(jq -r '.governance.chosen_at' "$(rec_file)")" ]
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - a higher rung names rung, who and when" {
  mk_target
  choose regulated
  [ "$status" -eq 0 ]
  rung_is regulated
  rec validate --repo "$TARGET"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - the script records it and never edits gate.json itself" {
  mk_target
  put_gate '{"governance":"adopting","protected":["src/**"]}'
  local before; before="$(cksum <"$TARGET/.claude/gate.json")"
  choose governed
  [ "$status" -eq 0 ]
  rung_is governed
  [ "$(cksum <"$TARGET/.claude/gate.json")" = "$before" ]
}

# @verifies REQ-1034
@test "REQ-1034: Nothing is declared without a choice - show reports undecided and nothing is written" {
  mk_target
  rec show --repo "$TARGET"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.status' <<<"$output")" = "undecided" ]
  [ "$(jq -r '.present' <<<"$output")" = "false" ]
  [ "$(jq 'has("rung")' <<<"$output")" = "false" ]
  [ ! -e "$TARGET/.claude/onboarding.json" ]
  [ ! -e "$TARGET/.claude/gate.json" ]
  [ ! -d "$TARGET/.claude" ]
}

# @verifies REQ-1034
@test "REQ-1034: Nothing is declared without a choice - a set-rung with no rung is a usage error and writes nothing" {
  mk_target
  rec set-rung --repo "$TARGET"
  [ "$status" -eq 2 ]
  [ ! -e "$TARGET/.claude/onboarding.json" ]
  rec show --repo "$TARGET"
  [ "$(jq -r '.status' <<<"$output")" = "undecided" ]
}

# @verifies REQ-1034
@test "REQ-1034: Onboarding again does not change the rung silently - choosing the recorded rung rewrites nothing" {
  mk_target
  choose adopting
  [ "$status" -eq 0 ]
  local before bytes; before="$(snapshot)"
  bytes="$(cat "$(rec_file)")"
  sleep 1
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ]
  grep -q 'already recorded' <<<"$output"
  [ "$(snapshot)" = "$before" ]
  [ "$(cat "$(rec_file)")" = "$bytes" ]
}

# @verifies REQ-1034
@test "REQ-1034: Onboarding again does not change the rung silently - the recorded rung is shown, unchanged by showing" {
  mk_target
  choose governed
  local before; before="$(snapshot)"
  rec show --repo "$TARGET"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.status' <<<"$output")" = "recorded" ]
  [ "$(jq -r '.rung' <<<"$output")" = "governed" ]
  [ "$(jq -r '.chosen_by' <<<"$output")" = "Ola Operator" ]
  [ "$(snapshot)" = "$before" ]
}

# @verifies REQ-1034
@test "REQ-1034: Onboarding again does not change the rung silently - another, higher rung is accepted and the record says so" {
  mk_target
  choose adopting
  [ "$status" -eq 0 ]
  choose regulated
  [ "$status" -eq 0 ]
  grep -q "was 'adopting'" <<<"$output"
  rung_is regulated
}

# @verifies REQ-1034
@test "REQ-1034: A lower rung is not reached through onboarding - the refusal exits 3 and record and declaration are byte for byte unchanged" {
  mk_target
  put_gate '{"governance":"governed","protected":["src/**"]}'
  choose governed
  [ "$status" -eq 0 ]
  local before posture lower; before="$(snapshot)"
  posture="$(bash "$RESOLVER_SH" --repo "$TARGET" | jq -S -c 'del(.gate_file)')"
  [ -n "$posture" ]
  for lower in adopting ungated; do
    rec set-rung --repo "$TARGET" --rung "$lower"
    [ "$status" -eq 3 ]
    grep -q 'Demotion and promotion' <<<"$output"
    [ "$(snapshot)" = "$before" ]
    [ "$(bash "$RESOLVER_SH" --repo "$TARGET" | jq -S -c 'del(.gate_file)')" = "$posture" ]
  done
  rung_is governed
}

# @verifies REQ-1034
@test "REQ-1034: A lower rung is not reached through onboarding - a rung outside the vocabulary is refused and writes nothing" {
  mk_target
  rec set-rung --repo "$TARGET" --rung lax
  [ "$status" -eq 1 ]
  grep -q 'not a rung' <<<"$output"
  [ ! -e "$TARGET/.claude/onboarding.json" ]
  choose adopting
  [ "$status" -eq 0 ]
  local before; before="$(snapshot)"
  rec set-rung --repo "$TARGET" --rung "R3"
  [ "$status" -eq 1 ]
  [ "$(snapshot)" = "$before" ]
}

# ---------------------------------------------------------------------------
# Hardening — supporting tests, prove no scenario.
# ---------------------------------------------------------------------------

@test "hardening (supporting, proves no scenario): a repo with no git user.name is refused and nothing is written" {
  mk_target ""
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -q 'no git user.name' <<<"$output"
  [ ! -e "$TARGET/.claude/onboarding.json" ]
}

@test "hardening (supporting, proves no scenario): chosen_by is the target repo's user.name, not a global one" {
  printf '[user]\n\tname = Wrong Person\n' >"${BATS_TEST_TMPDIR}/global.gitconfig"
  export GIT_CONFIG_GLOBAL="${BATS_TEST_TMPDIR}/global.gitconfig"
  mk_target "Target Person"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ]
  [ "$(jq -r '.governance.chosen_by' "$(rec_file)")" = "Target Person" ]
}

@test "hardening (supporting, proves no scenario): a user.name carrying a control character is recorded without it" {
  mk_target ""
  git -C "$TARGET" config user.name "$(printf 'Ola\rOperator')"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ]
  [ "$(jq -r '.governance.chosen_by' "$(rec_file)")" = "OlaOperator" ]
  rec validate --repo "$TARGET"
  [ "$status" -eq 0 ]
}

@test "hardening (supporting, proves no scenario): a new record carries an empty legacy list, the harness release and only the four known keys" {
  mk_target
  choose adopting
  [ "$(jq -c '.legacy' "$(rec_file)")" = "[]" ]
  [[ "$(jq -r '.harness_release' "$(rec_file)")" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$ ]]
  [ "$(jq -S -c 'keys' "$(rec_file)")" = '["governance","harness_release","legacy","schema"]' ]
}

@test "hardening (supporting, proves no scenario): a changed rung keeps the legacy list it found" {
  mk_target
  mkdir -p "$TARGET/.claude"
  printf '%s' '{"schema":"onboarding/v1","harness_release":"v1","legacy":[{"a":1}]}' >"$(rec_file)"
  choose adopting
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

# bad_record NAME BODY WHY — a malformed record is refused by validate, show and
# set-rung alike, named in the diagnostic, and never overwritten.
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
  rec set-rung --repo "$TARGET" --rung adopting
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
  [ ! -e "$TARGET/.claude/onboarding.json" ]
}

@test "hardening (supporting, proves no scenario): a target that is not a directory is refused" {
  rec show --repo "${BATS_TEST_TMPDIR}/nowhere"
  [ "$status" -eq 1 ]
  rec set-rung --repo "${BATS_TEST_TMPDIR}/nowhere" --rung adopting
  [ "$status" -eq 1 ]
}

@test "hardening (supporting, proves no scenario): an existing gate.json with protected paths sets the floor, ungated is refused" {
  mk_target
  put_gate '{"protected":["src/**"]}'
  local before; before="$(snapshot)"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 3 ]
  [ "$(snapshot)" = "$before" ]
  [ ! -e "$(rec_file)" ]
  choose adopting
  [ "$status" -eq 0 ]
  rung_is adopting
}

@test "hardening (supporting, proves no scenario): an explicit governance profile in gate.json sets the floor, a lower rung is refused" {
  mk_target
  put_gate '{"governance":"governed","protected":["src/**"]}'
  local before; before="$(snapshot)"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  [ "$(snapshot)" = "$before" ]
  [ ! -e "$(rec_file)" ]
  choose governed
  [ "$status" -eq 0 ]
  rung_is governed
  choose regulated
  [ "$status" -eq 0 ]
}

@test "hardening (supporting, proves no scenario): a gate.json that omits governance sets no floor above R1" {
  mk_target
  put_gate '{"protected":["src/**"]}'
  choose adopting
  [ "$status" -eq 0 ]
  rung_is adopting
}

@test "hardening (supporting, proves no scenario): a gate.json the resolver cannot read refuses the choice" {
  mk_target
  mkdir -p "$TARGET/.claude"
  printf '%s' '{not json' >"$TARGET/.claude/gate.json"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  [ ! -e "$(rec_file)" ]
}

@test "hardening (supporting, proves no scenario): the recorded rung is a floor even when gate.json is absent" {
  mk_target
  choose regulated
  [ "$status" -eq 0 ]
  local before; before="$(snapshot)"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 3 ]
  [ "$(snapshot)" = "$before" ]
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
  mkdir -p "$FX/scripts/onboard" "$FX/home/hooks" "$FX/templates" "$FX/.claude"
  cp "$RECORD_SH" "$FX/scripts/onboard/record.sh"
  cp "$RESOLVER_SH" "$FX/scripts/governance-profile.sh"
  cp "${REPO_ROOT}/home/hooks/lib.sh" "$FX/home/hooks/lib.sh"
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
    && grep -q '^FAIL: negative control — record.sh validate misjudged the built-in onboarding-record fixture' <<<"$output" \
    || { echo "$output" >&2; return 1; }
  if grep -q '^ok:   negative control' <<<"$output"; then echo "$output" >&2; return 1; fi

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
    && grep -q "^FAIL: templates/gate.json.example declares no protected pattern covering '.claude/onboarding.json'" <<<"$output" \
    || { echo "$output" >&2; return 1; }
}
