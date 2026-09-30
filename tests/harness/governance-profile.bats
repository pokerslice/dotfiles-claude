#!/usr/bin/env bats
# @verifies REQ-644
#
# AB#646 — scripts/governance-profile.sh, the governance-profile resolver.
#
# THE HOLE THIS CLOSES. Every governance dial used to be decided somewhere
# else: a hard-coded default, a per-drain judgement, or an inference from which
# files a repo happened to have. Inference always resolved DOWN — an undeclared
# dial took whatever the code path defaulted to, which was the least governed
# value, and nothing announced it. So the properties under test here are not
# "the resolver returns some JSON"; they are the three ways a posture can
# silently weaken:
#
#   1. an undeclared dial resolving lower than the profile prescribes,
#   2. a repo that declares nothing at all resolving lower than the strictest
#      rung (and doing so without saying so),
#   3. a typo'd profile/dial/value being ignored rather than refused — which is
#      how a posture stops being enforced while still reading as principled.
#
# The expected values below are written out LONGHAND rather than derived from
# the resolver's own table on purpose: a test that asks the implementation what
# it prescribes and then checks it prescribes that cannot fail. The duplication
# IS the oracle, and an intentional table change is supposed to make this file
# go red so the change is stated twice.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
RESOLVER="${REPO_ROOT}/scripts/governance-profile.sh"
load '../lib/fixture-repo'

# Every path the sandboxed validate-config.sh run below cross-checks must be
# overlaid from the WORKING TREE, not taken from the clone's HEAD: the
# falsification meta-check reads the manifest against the hooks and evidence
# files on disk, the settings mirror against its base, and the new governance
# section against the resolver, the template and the doc. A clone missing any
# of them is internally inconsistent and would go red for reasons no test here
# is about. (Same list req-481.bats keeps, plus this change's four files.)
setup_file() {
  fixture_repo_build_template "$REPO_ROOT" "${BATS_FILE_TMPDIR}/template" \
    "scripts/validate-config.sh" "scripts/governance-profile.sh" \
    "templates/gate.json.example" "docs/governance-profile.md" \
    ".claude/gate.json" \
    "tests/gate-falsification.manifest" "tests/gate-falsification.baseline" \
    "tests/harness/gate-hooks.bats" "tests/harness/gitleaks-precommit.bats" \
    "tests/harness/port-conformance.bats" "tests/requirements/req-481.bats" \
    "tests/harness/governance-profile.bats" \
    "home/settings.base.json" "settings.json" \
    "home/hooks/gate-forge-landing.sh" "tests/harness/gate-forge-landing.bats" \
    "README.md"
  chmod +x "${BATS_FILE_TMPDIR}/template/home/hooks/gate-forge-landing.sh"
}

teardown() {
  [ -n "${SANDBOX_PARENT:-}" ] && rm -rf "$SANDBOX_PARENT"
  true
}

# write_gate <json> — a throwaway repo whose .claude/gate.json is <json>.
# Echoes the repo directory.
write_gate() {
  local dir="$BATS_TEST_TMPDIR/repo$RANDOM"
  mkdir -p "$dir/.claude"
  printf '%s' "$1" >"$dir/.claude/gate.json"
  printf '%s' "$dir"
}

# sandbox — a fresh copy of the template tree, at $SANDBOX.
sandbox() {
  SANDBOX_PARENT="$(mktemp -d)"
  SANDBOX="$SANDBOX_PARENT/repo"
  fixture_repo_copy "${BATS_FILE_TMPDIR}/template" "$SANDBOX"
}

# --- resolution ------------------------------------------------------------

@test "REQ-644: every dial resolves to the value its declared profile prescribes" {
  local profile tracking adoption coverage landing containment batch runtime
  local repo out
  while IFS='|' read -r profile tracking adoption coverage landing containment batch runtime; do
    [ -n "$profile" ] || continue
    repo="$(write_gate "{\"governance\":\"$profile\",\"protected\":[\"src/**\"]}")"
    out="$(bash "$RESOLVER" --repo "$repo")"

    echo "--- $profile: $out"
    [ "$(jq -r '.profile' <<<"$out")" = "$profile" ]
    [ "$(jq -r '.profile_source' <<<"$out")" = "declared" ]
    [ "$(jq -r '.dials.tracking.value' <<<"$out")" = "$tracking" ]
    [ "$(jq -r '.dials.adoption.value' <<<"$out")" = "$adoption" ]
    [ "$(jq -r '.dials.coverage.value' <<<"$out")" = "$coverage" ]
    [ "$(jq -r '.dials.landing.value' <<<"$out")" = "$landing" ]
    [ "$(jq -r '.dials.containment.value' <<<"$out")" = "$containment" ]
    [ "$(jq -r '.dials.batch_approval.value' <<<"$out")" = "$batch" ]
    [ "$(jq -r '.dials.runtime_currency.value' <<<"$out")" = "$runtime" ]
    # Nothing was overridden, so nothing may read as a deviation.
    [ "$(jq -r '.deviations | length' <<<"$out")" -eq 0 ]
    [ "$(jq -r '.warnings | length' <<<"$out")" -eq 0 ]
  done <<'PROFILES'
regulated|board|enforce|gate|queue|sandbox-exec|interactive|gate
governed|board|enforce|gate|queue|throwaway-home|auto-allowed|gate
adopting|file|warn|record|pr-ci|throwaway-home|auto-allowed|advisory
PROFILES
}

@test "REQ-644: an undeclared dial takes its profile's value, attributed to the profile" {
  local repo out
  # 'adopting' declares ONE dial. The other six are undeclared, and the point
  # of the assertion is that they land on adopting's prescribed values rather
  # than on any code default — including `landing`, whose profile value
  # (pr-ci) is NOT the value the override sets.
  repo="$(write_gate '{"governance":"adopting","dials":{"tracking":"board"},"protected":["src/**"]}')"
  out="$(bash "$RESOLVER" --repo "$repo")"
  echo "$out"

  [ "$(jq -r '.dials.tracking.source' <<<"$out")" = "override" ]
  [ "$(jq -r '.dials.landing.value' <<<"$out")" = "pr-ci" ]
  [ "$(jq -r '.dials.landing.source' <<<"$out")" = "profile" ]
  [ "$(jq -r '.dials.adoption.value' <<<"$out")" = "warn" ]
  [ "$(jq -r '.dials.adoption.source' <<<"$out")" = "profile" ]
  [ "$(jq -r '.dials.runtime_currency.value' <<<"$out")" = "advisory" ]
  [ "$(jq -r '.dials.runtime_currency.source' <<<"$out")" = "profile" ]
}

@test "REQ-644: a gated repo that declares no profile resolves as the most-governed one, and the omission is named" {
  local repo out
  repo="$(write_gate '{"protected":["src/**",".claude/gate.json"]}')"
  out="$(bash "$RESOLVER" --repo "$repo")"
  echo "$out"

  [ "$(jq -r '.gated' <<<"$out")" = "true" ]
  [ "$(jq -r '.profile' <<<"$out")" = "regulated" ]
  [ "$(jq -r '.rung' <<<"$out")" = "R3" ]
  [ "$(jq -r '.profile_source' <<<"$out")" = "default-most-governed" ]
  # Every dial must carry the defaulted provenance too — a caller that reads
  # only the dials must still be able to see that nothing here was declared.
  [ "$(jq -r '[.dials[].source] | unique | join(",")' <<<"$out")" = "default-most-governed" ]
  # Named, not merely defaulted: the warning must say which file and that no
  # governance key was found.
  [ "$(jq -r '.warnings | length' <<<"$out")" -eq 1 ]
  jq -r '.warnings[0]' <<<"$out" | grep -qF "no 'governance' profile"
  jq -r '.warnings[0]' <<<"$out" | grep -qF "gate.json"
}

@test "REQ-644: a repo with no gate.json at all resolves most-governed rather than ungoverned" {
  local out
  out="$(bash "$RESOLVER" --repo "$BATS_TEST_TMPDIR/does-not-exist")"
  echo "$out"

  [ "$(jq -r '.gate_file_present' <<<"$out")" = "false" ]
  [ "$(jq -r '.gated' <<<"$out")" = "false" ]
  [ "$(jq -r '.profile' <<<"$out")" = "regulated" ]
  [ "$(jq -r '.warnings | length' <<<"$out")" -eq 1 ]
}

@test "REQ-644: an override BELOW the profile's value is marked a deviation and listed" {
  local repo out
  repo="$(write_gate '{"governance":"governed","dials":{"landing":"none"},"protected":["src/**"]}')"
  out="$(bash "$RESOLVER" --repo "$repo")"
  echo "$out"

  [ "$(jq -r '.dials.landing.value' <<<"$out")" = "none" ]
  [ "$(jq -r '.dials.landing.profile_value' <<<"$out")" = "queue" ]
  [ "$(jq -r '.dials.landing.source' <<<"$out")" = "override" ]
  [ "$(jq -r '.dials.landing.deviation' <<<"$out")" = "true" ]
  [ "$(jq -r '.deviations | join(",")' <<<"$out")" = "landing" ]
}

@test "REQ-644: an override that TIGHTENS a dial is not a deviation" {
  local repo out
  # governed prescribes throwaway-home containment; sandbox-exec is stricter.
  # Reporting that as a deviation would train operators to ignore the field.
  repo="$(write_gate '{"governance":"governed","dials":{"containment":"sandbox-exec"},"protected":["src/**"]}')"
  out="$(bash "$RESOLVER" --repo "$repo")"
  echo "$out"

  [ "$(jq -r '.dials.containment.source' <<<"$out")" = "override" ]
  [ "$(jq -r '.dials.containment.deviation' <<<"$out")" = "false" ]
  [ "$(jq -r '.deviations | length' <<<"$out")" -eq 0 ]
}

# --- hard errors: a typo must never resolve to anything --------------------

@test "REQ-644: an unknown governance profile is a hard error, not a silent default" {
  local repo
  repo="$(write_gate '{"governance":"paranoid","protected":["src/**"]}')"

  run bash "$RESOLVER" --repo "$repo"

  [ "$status" -ne 0 ]
  # It must NOT have quietly produced a posture on the way out.
  [ -z "$(jq -r '.profile? // empty' <<<"$output" 2>/dev/null)" ]
  grep -qF "unknown governance profile 'paranoid'" <<<"$output"
}

@test "REQ-644: an unknown dial VALUE is a hard error" {
  local repo
  repo="$(write_gate '{"governance":"adopting","dials":{"landing":"yolo"},"protected":["src/**"]}')"

  run bash "$RESOLVER" --repo "$repo"

  [ "$status" -ne 0 ]
  grep -qF "dial 'landing' has unknown value 'yolo'" <<<"$output"
}

@test "REQ-644: an unknown dial NAME is a hard error, not an ignored key" {
  local repo
  # The dangerous outcome is not the typo; it is the operator believing a dial
  # was set. An ignored key reads as a declaration that took effect.
  repo="$(write_gate '{"governance":"adopting","dials":{"lending":"none"},"protected":["src/**"]}')"

  run bash "$RESOLVER" --repo "$repo"

  [ "$status" -ne 0 ]
  grep -qF "unknown dial 'lending'" <<<"$output"
}

@test "REQ-644: a non-string governance value and a non-object dials block are hard errors" {
  local repo

  repo="$(write_gate '{"governance":["regulated"],"protected":["src/**"]}')"
  run bash "$RESOLVER" --repo "$repo"
  [ "$status" -ne 0 ]
  grep -qF "'governance' must be a string" <<<"$output"

  repo="$(write_gate '{"governance":"adopting","dials":"landing=none","protected":["src/**"]}')"
  run bash "$RESOLVER" --repo "$repo"
  [ "$status" -ne 0 ]
  grep -qF "'dials' must be an object" <<<"$output"
}

@test "REQ-644: an unparseable gate.json is a hard error, never an assumed posture" {
  local repo
  repo="$(write_gate '{"governance": "regulated", oops')"

  run bash "$RESOLVER" --repo "$repo"

  [ "$status" -ne 0 ]
  grep -qF "is not valid JSON" <<<"$output"
}

@test "REQ-644: --validate accepts a valid declaration and refuses a missing one under --require-governance" {
  local repo
  repo="$(write_gate '{"governance":"adopting","protected":["src/**"]}')"
  run bash "$RESOLVER" --validate --require-governance --repo "$repo"
  [ "$status" -eq 0 ]

  repo="$(write_gate '{"protected":["src/**"]}')"
  run bash "$RESOLVER" --validate --require-governance --repo "$repo"
  [ "$status" -ne 0 ]
  grep -qF "no 'governance' key" <<<"$output"

  # Without --require-governance the same file is merely warned about, because
  # the resolver reports; it does not enforce. Enforcement is AB#647's.
  run bash "$RESOLVER" --validate --repo "$repo"
  [ "$status" -eq 0 ]
}

# --- falsification of the validate-config gate section (REQ-543) -----------

# The anchor for section:Governance profile (gate.json). Three runs, because
# "the linter went red" is only evidence if the red is CAUSED by this gate:
#   (a) an UNMUTATED sandbox is green in this section  — the fixture is sound;
#   (b) the mutated template turns it red with the named message;
#   (c) with the section excised from validate-config.sh, the SAME mutation is
#       no longer reported — so (b) depended on the gate, not on some other
#       check noticing the same file.
#
# @falsifies section:Governance profile (gate.json)
@test "REQ-644: validate-config.sh fails when the shipped gate template declares a profile the resolver does not know" {
  sandbox
  local template="$SANDBOX/templates/gate.json.example"
  local out rc

  rc=0; out="$(bash "$SANDBOX/scripts/validate-config.sh" 2>&1)" || rc=$?
  echo "--- clean: rc=$rc"
  grep -F "== Governance profile (gate.json) ==" <<<"$out"
  [ "$rc" -eq 0 ]
  ! grep -qF "carries an invalid governance declaration" <<<"$out"

  jq '.governance = "paranoid"' "$template" >"$template.tmp" && mv "$template.tmp" "$template"

  rc=0; out="$(bash "$SANDBOX/scripts/validate-config.sh" 2>&1)" || rc=$?
  echo "--- mutated: rc=$rc"
  [ "$rc" -ne 0 ]
  grep -qF "templates/gate.json.example carries an invalid governance declaration" <<<"$out"
  grep -qF "unknown governance profile 'paranoid'" <<<"$out"

  # (c) the differential: excise the section itself and the same mutated file
  # must go unreported. Everything between this gate's header and the next
  # section's header is removed; the run still fails (the falsification
  # meta-check now sees a manifest entry for a gate that is gone), which is
  # precisely why the assertion is about the MESSAGE, not the exit status.
  local vc="$SANDBOX/scripts/validate-config.sh"
  awk '/^echo "== Governance profile \(gate\.json\) =="$/{skip=1}
       /^echo "== Test-name @verifies contract/{skip=0}
       !skip' "$vc" >"$vc.tmp" && mv "$vc.tmp" "$vc"
  ! grep -qF '== Governance profile (gate.json) ==' "$vc"

  rc=0; out="$(bash "$vc" 2>&1)" || rc=$?
  echo "--- section excised: rc=$rc"
  ! grep -qF "carries an invalid governance declaration" <<<"$out"
}

# @falsifies section:Governance profile (gate.json)
@test "REQ-644: validate-config.sh fails when the documented dial table has drifted from the resolver" {
  sandbox
  local doc="$SANDBOX/docs/governance-profile.md"
  local out rc

  # Weaken one documented value. A doc that says a rung allows something it
  # does not is worse than no doc: the next operator believes it.
  sed 's/| `landing` | `queue` > `pr-ci` > `none` |/| `landing` | `none` > `pr-ci` > `queue` |/' \
    "$doc" >"$doc.tmp" && mv "$doc.tmp" "$doc"
  grep -qF '`none` > `pr-ci` > `queue`' "$doc"

  rc=0; out="$(bash "$SANDBOX/scripts/validate-config.sh" 2>&1)" || rc=$?
  echo "--- drifted doc: rc=$rc"
  [ "$rc" -ne 0 ]
  grep -qF "dial table has drifted from the resolver's authoritative table" <<<"$out"
}
