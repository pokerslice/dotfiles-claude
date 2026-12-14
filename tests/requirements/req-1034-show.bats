#!/usr/bin/env bats
#
# AB#1071: show's dials and posture, validate --repo's wording, and the
# claims the skill and the docs make about them.
#
# One of the tests/requirements/req-1034-*.bats files (AB#1099 split the one
# req-1034.bats by area so the bar's --jobs pool runs them in parallel). The
# setup, the target-repository helpers and every helper more than one file uses
# are in tests/lib/req-1034.bash.

load '../lib/req-1034'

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
