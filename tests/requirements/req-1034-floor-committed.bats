#!/usr/bin/env bats
#
# The edit gate decides whether the record may be written; the floor
# includes what is committed at HEAD (supporting).
#
# One of the tests/requirements/req-1034-*.bats files (AB#1099 split the one
# req-1034.bats by area so the bar's --jobs pool runs them in parallel). The
# setup, the target-repository helpers and every helper more than one file uses
# are in tests/lib/req-1034.bash.

load '../lib/req-1034'

# ---------------------------------------------------------------------------
# The edit gate decides whether the record may be written; the floor includes
# what is committed at HEAD; the skill's proposal follows the enforced posture.
# ---------------------------------------------------------------------------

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
