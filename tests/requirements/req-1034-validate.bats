#!/usr/bin/env bats
#
# validate: a malformed record is refused, usage errors exit 2; and the
# validate-config.sh gate section for the record (supporting).
#
# One of the tests/requirements/req-1034-*.bats files (AB#1099 split the one
# req-1034.bats by area so the bar's --jobs pool runs them in parallel). The
# setup, the target-repository helpers and every helper more than one file uses
# are in tests/lib/req-1034.bash.

load '../lib/req-1034'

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
