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
    "tests/harness/gate-hooks-req-479.bats" "tests/harness/gate-hooks-req-480.bats" \
    "tests/harness/gate-hooks-req-550.bats" "tests/harness/gate-hooks-req-710.bats" \
    "tests/harness/gate-hooks-req-710-timing.bats" "tests/harness/gate-hooks-req-711.bats" \
    "tests/harness/gate-hooks-req-871.bats" "tests/harness/gate-hooks-session-context.bats" \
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

# CPU-time measurement (cpu_ms, scales_linearly) for the cost bounds below.
load '../lib/cpu-time'

# resolve_repo <repo> — the resolver on <repo>, for scales_linearly.
resolve_repo() { bash "$RESOLVER" --repo "$1"; }

# sandbox — a fresh copy of the template tree, at $SANDBOX.
sandbox() {
  SANDBOX_PARENT="$(mktemp -d "${TMPDIR:-/tmp}/governance-profile-sandbox-parent.XXXXXX")"
  SANDBOX="$SANDBOX_PARENT/repo"
  fixture_repo_copy "${BATS_FILE_TMPDIR}/template" "$SANDBOX"
}

# --- resolution ------------------------------------------------------------

@test "REQ-644: every dial resolves to the value its declared profile prescribes" {
  local profile tracking adoption coverage landing containment batch runtime warns
  local repo out
  # The last column is the expected WARNING COUNT for a GATED repo on that rung.
  # It is 1 only for adopting: a gated repo resolving to R1 is the quietest
  # posture the resolver can report (no deviations, every alarm channel off by
  # design), so it says so out loud. Asserting the count per rung — rather than
  # "no warnings" across the board — is what stops that notice from silently
  # spreading to R2/R3, where a warning would be noise.
  while IFS='|' read -r profile tracking adoption coverage landing containment batch runtime warns; do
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
    [ "$(jq -r '.warnings | length' <<<"$out")" -eq "$warns" ]
  done <<'PROFILES'
regulated|board|enforce|gate|queue|sandbox-exec|interactive|gate|0
governed|board|enforce|gate|queue|throwaway-home|auto-allowed|gate|0
adopting|file|warn|record|pr-ci|throwaway-home|auto-allowed|advisory|1
PROFILES
}

@test "REQ-644: a gated repo resolving to R1 is announced, because its posture reports nothing else" {
  local repo out
  repo="$(write_gate '{"governance":"adopting","protected":["src/**"]}')"
  out="$(bash "$RESOLVER" --repo "$repo")"
  echo "$out"

  # The trap this closes: .deviations is empty here and also empty for a
  # regulated repo, so a consumer keying off deviations alone cannot tell the
  # weakest gated posture from the strongest one.
  [ "$(jq -r '.gated' <<<"$out")" = "true" ]
  [ "$(jq -r '.rung' <<<"$out")" = "R1" ]
  [ "$(jq -r '.deviations | length' <<<"$out")" -eq 0 ]
  [ "$(jq -r '.warnings | length' <<<"$out")" -eq 1 ]
  jq -r '.warnings[0]' <<<"$out" | grep -qF "gated but resolves to rung R1"

  # An UNGATED repo on R1 gets no such notice — there is no gate to be quiet
  # about, and a warning everywhere is a warning nowhere.
  repo="$(write_gate '{"governance":"adopting","protected":[]}')"
  out="$(bash "$RESOLVER" --repo "$repo")"
  [ "$(jq -r '.gated' <<<"$out")" = "false" ]
  [ "$(jq -r '[.warnings[] | select(test("gated but resolves"))] | length' <<<"$out")" -eq 0 ]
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

@test "REQ-644: a DUPLICATE governance key is a hard error, not a last-one-wins downgrade" {
  local repo out
  # The security round's HIGH. JSON permits duplicate keys and jq keeps the
  # LAST; a reviewer, a diff and a grep all see the FIRST. Before the fix this
  # file resolved to 'adopting' — the LEAST governed rung — with zero warnings
  # and zero deviations, i.e. a downgrade that reviews clean. The assertion is
  # deliberately not just "rc != 0": it also pins that no posture, and in
  # particular not the attacker's chosen one, reaches stdout.
  repo="$(write_gate '{"governance":"regulated","governance":"adopting","protected":["src/**"]}')"

  run bash "$RESOLVER" --repo "$repo"

  [ "$status" -ne 0 ]
  grep -qF "duplicate key(s) [governance]" <<<"$output"
  grep -qF "does not read the way it resolves" <<<"$output"
  ! grep -qF '"profile": "adopting"' <<<"$output"

  # --validate must refuse it too: the check sits with the syntax check, ahead
  # of every mode, so a linter cannot bless a file the resolver would refuse.
  run bash "$RESOLVER" --validate --repo "$repo"
  [ "$status" -ne 0 ]
  grep -qF "duplicate key(s) [governance]" <<<"$output"
}

@test "REQ-644: a DUPLICATE dial key is a hard error too, not just a duplicated top-level key" {
  local repo
  # Depth-2 coverage. Without it the guard would close the headline case and
  # leave the identical trick one level down, where the dials actually live.
  repo="$(write_gate '{"governance":"regulated","dials":{"landing":"queue","landing":"none"},"protected":["src/**"]}')"

  run bash "$RESOLVER" --repo "$repo"

  [ "$status" -ne 0 ]
  grep -qF "duplicate key(s) [dials.landing]" <<<"$output"
}

@test "REQ-644: a duplicate CONTAINER key with disjoint children is caught, not counted once per leaf" {
  local repo
  # The residual HIGH from the closing security pass. Counting LEAF paths made
  # this invisible: every child appears exactly once, so nothing looked
  # duplicated — while jq kept only the LAST container and dropped both
  # tightenings. The file reads as a hardened R1 and resolves as a bare one.
  # Occurrences are now counted off the container's CLOSE event instead.
  repo="$(write_gate '{"governance":"adopting","dials":{"adoption":"enforce","coverage":"gate"},"dials":{"landing":"queue"},"protected":["src/**"]}')"

  run bash "$RESOLVER" --repo "$repo"

  [ "$status" -ne 0 ]
  grep -qF "duplicate key(s) [dials]" <<<"$output"
  # The dropped tightenings must not appear as if they had been applied.
  ! grep -qF '"adoption"' <<<"$output"

  run bash "$RESOLVER" --validate --repo "$repo"
  [ "$status" -ne 0 ]
}

@test "REQ-644: a duplicate protected key cannot silently un-gate a repo" {
  local repo
  # The quietest of the bypasses: the last, EMPTY 'protected' wins, so the repo
  # resolves gated:false — which also switched off the gated-R1 warning, leaving
  # a posture with no deviations, no warnings and no gate at all.
  repo="$(write_gate '{"governance":"adopting","protected":["src/**"],"protected":[]}')"

  run bash "$RESOLVER" --repo "$repo"

  [ "$status" -ne 0 ]
  grep -qF "duplicate key(s) [protected]" <<<"$output"
  ! grep -qF '"gated": false' <<<"$output"
}

@test "REQ-644: a protected array holding anything but non-empty strings is refused, so the resolver and the edit gate agree on what is gated" {
  local repo bad
  # The edit gate protects through non-empty string globs only. [""], [1],
  # [null] and [{}] gave the resolver "gated" (a non-empty array) while the
  # edit gate saw no glob and let every write through; a mixed array carries
  # the same ambiguity. Fatal in both modes, and nothing resolved.
  # DEFERRED: AB#1086 (CR-7 vacuous-negated-assertion)
  for bad in '[""]' '[1]' '[null]' '[{}]' '["src/**",""]' '["src/**",null]'; do
    repo="$(write_gate "{\"governance\":\"adopting\",\"protected\":${bad}}")"
    run bash "$RESOLVER" --repo "$repo"
    [ "$status" -ne 0 ] || { echo "protected=$bad resolved: $output" >&2; return 1; }
    grep -qF "'protected' must hold only non-empty strings" <<<"$output" || { echo "protected=$bad: $output" >&2; return 1; }
    ! grep -qF '"gated"' <<<"$output"
    run bash "$RESOLVER" --validate --repo "$repo"
    [ "$status" -ne 0 ] || { echo "protected=$bad validated" >&2; return 1; }
  done
  # What the edit gate reads as globs still resolves, and stays gated.
  repo="$(write_gate '{"governance":"adopting","protected":["src/**"]}')"
  run bash "$RESOLVER" --repo "$repo"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.gated' <<<"$output")" = "true" ]
}

@test "REQ-644: a glob that holds a control character is refused, because the edit gate reads globs a line at a time and a glob of newlines is none to it" {
  local repo bad
  # {"protected":["\n"]} was gated here (one non-empty string) while the edit
  # gate dropped the empty line it reads and allowed every write as
  # not-protected: a repository that read as governed protecting nothing.
  for bad in '["\n"]' '["\n\n"]' '["\u0000"]' '["src/**\u0000"]' '["a\tb"]' '["\u001f"]'; do
    repo="$(write_gate "{\"governance\":\"regulated\",\"protected\":${bad}}")"
    run bash "$RESOLVER" --repo "$repo"
    [ "$status" -ne 0 ] || { echo "protected=$bad resolved: $output" >&2; return 1; }
    grep -qF "without control characters" <<<"$output" || { echo "protected=$bad: $output" >&2; return 1; }
    ! grep -qF '"gated"' <<<"$output" || false
    run bash "$RESOLVER" --validate --repo "$repo"
    [ "$status" -ne 0 ] || { echo "protected=$bad validated" >&2; return 1; }
  done
  # What the edit gate reads as a glob still resolves, and stays gated.
  repo="$(write_gate '{"governance":"regulated","protected":["src/**","docs/x y/**"]}')"
  run bash "$RESOLVER" --repo "$repo"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.gated' <<<"$output")" = "true" ]
}

@test "REQ-644: a protected that is not an array stays not gated, in resolve and validate mode, as the edit gate reads it" {
  local repo bad
  for bad in '"src/**"' '{"a":"b"}' 'null' '5' 'true'; do
    repo="$(write_gate "{\"governance\":\"regulated\",\"protected\":${bad}}")"
    run bash "$RESOLVER" --repo "$repo"
    [ "$status" -eq 0 ] || { echo "protected=$bad: $output" >&2; return 1; }
    [ "$(jq -r '.gated' <<<"$output")" = "false" ] || { echo "protected=$bad: $output" >&2; return 1; }
    run bash "$RESOLVER" --validate --repo "$repo"
    [ "$status" -eq 0 ] || { echo "protected=$bad validate: $output" >&2; return 1; }
  done
}

@test "REQ-644: a duplicate governance key is caught even when one occurrence is a container" {
  local repo
  # The headline case was closed by a leaf-path count only while BOTH
  # occurrences were scalars; making the first one an object took it straight
  # back out of view.
  repo="$(write_gate '{"governance":{"note":"regulated"},"governance":"adopting","protected":["src/**"]}')"

  run bash "$RESOLVER" --repo "$repo"

  [ "$status" -ne 0 ]
  grep -qF "duplicate key(s) [governance]" <<<"$output"
}

@test "REQ-644: a literal 'dials.landing' top-level key is accepted, and its own duplicate still caught" {
  local repo out
  # The namespace collision. Keying one accumulator by a "."-joined path made a
  # top-level key spelled "dials.landing" indistinguishable from the real
  # dials->landing, so this entirely clean file hard-errored. The two namespaces
  # are now kept structurally apart — and no separator could have fixed it in
  # general, since a JSON key may contain any character.
  repo="$(write_gate '{"governance":"regulated","dials.landing":"x","dials":{"landing":"queue"},"protected":["src/**"]}')"
  out="$(bash "$RESOLVER" --repo "$repo")"
  [ "$(jq -r '.profile' <<<"$out")" = "regulated" ]
  [ "$(jq -r '.dials.landing.value' <<<"$out")" = "queue" ]

  # ...but a genuine duplicate of that same literal key is still a hard error,
  # so the collision fix did not buy acceptance by going blind.
  repo="$(write_gate '{"governance":"regulated","dials.landing":"x","dials.landing":"y","protected":["src/**"]}')"
  run bash "$RESOLVER" --repo "$repo"
  [ "$status" -ne 0 ]
  grep -qF "duplicate key(s) [dials.landing]" <<<"$output"
}

@test "REQ-644: an empty, whitespace-only or multi-value gate.json is refused by name" {
  local repo dir out

  # `jq -e` fed NO input exits 0, so on these files every shape probe passed
  # vacuously; the resolver failed closed only because an empty profile string
  # matches no table entry. That is luck, not a control.
  for body in '' '
	'; do
    dir="$BATS_TEST_TMPDIR/empty$RANDOM"
    mkdir -p "$dir/.claude"
    printf '%s' "$body" >"$dir/.claude/gate.json"
    run bash "$RESOLVER" --repo "$dir"
    [ "$status" -eq 1 ]
    grep -qF "is empty or holds no JSON value" <<<"$output"
    run bash "$RESOLVER" --validate --repo "$dir"
    [ "$status" -eq 1 ]
  done

  # Two concatenated objects are a valid jq STREAM: only the last is read, and
  # `jq -r '.governance'` would emit one line per value.
  repo="$(write_gate '{"governance":"regulated","protected":["src/**"]} {"governance":"adopting","protected":["src/**"]}')"
  run bash "$RESOLVER" --repo "$repo"
  [ "$status" -eq 1 ]
  grep -qF "holds 2 top-level JSON values, not one" <<<"$output"
}

@test "REQ-644: the duplicate scan stays linear — a large protected array resolves promptly" {
  local half full elapsed start
  # The DoS the first detector introduced: it accumulated one key per ARRAY
  # INDEX, and jq's persistent object update made that quadratic — a 5 MB
  # gate.json effectively hung. Any target repo this is pointed at could hand it
  # such a file.
  #
  # CPU time, not wall time (AB#878): a loaded host slows the clock, not the
  # work, and the drain's bar runs suites in parallel. Two bounds, both on the
  # resolver's CPU: doubling the array (30k -> 60k elements, ~1.3 MB) must at
  # most about double it (scales_linearly: under 3x, three tries), and the 60k
  # run must stay under 20 s of CPU. Measured on jq 1.6: linear 0.9 -> 1.1 s
  # (1.3x; a ~0.65 s fixed cost is in both), the per-index quadratic version
  # 7.9 -> 31.0 s (3.9x) — so the ratio catches a return to quadratic on a host
  # of any speed, and the ceiling catches a linear but far slower scan. A
  # resolver that exits non-zero fails the measurement outright (cpu_ms never
  # measures a failed run, nor a failing step inside resolve_repo). The
  # wall-clock check is only a post-hoc elapsed assertion, read after every run
  # returns: it is not a kill timer, so it catches a slow run, never a hung one.
  # DEFERRED: AB#964 — no kill timer or structural check bounds a resolver that
  # stalls (a blocking read, a sleep loop); only the post-hoc elapsed check does.
  # DEFERRED: AB#964 — this test's cost: two resolver runs (~1 s of CPU each)
  # when the first try passes, but a red result always pays all six.
  half="$BATS_TEST_TMPDIR/half" full="$BATS_TEST_TMPDIR/full"
  mkdir -p "$half/.claude" "$full/.claude"
  jq -n '{governance:"regulated", protected:[range(0;30000)|"src/dir\(.)/**"]}' >"$half/.claude/gate.json"
  jq -n '{governance:"regulated", protected:[range(0;60000)|"src/dir\(.)/**"]}' >"$full/.claude/gate.json"

  start=$SECONDS
  scales_linearly "duplicate scan" resolve_repo "$half" "$full"
  elapsed=$(( SECONDS - start ))
  echo "60k elements: ${SCALES_LINEARLY_FULL_MS} ms CPU; ${elapsed}s wall for every run"

  [ "$SCALES_LINEARLY_FULL_MS" -lt 20000 ]
  [ "$elapsed" -lt 300 ]
}

@test "REQ-644: a repeated ARRAY element is not mistaken for a duplicate key" {
  local repo out
  # The control for the two tests above: the detector walks jq's --stream
  # events, where array elements carry indexed paths. A detector that keyed off
  # the parent path alone would reject every gate.json with two protected
  # globs — a false positive that would get the whole guard deleted.
  repo="$(write_gate '{"governance":"regulated","protected":["src/**","lib/**","src/**"]}')"

  out="$(bash "$RESOLVER" --repo "$repo")"

  [ "$(jq -r '.profile' <<<"$out")" = "regulated" ]
  [ "$(jq -r '.gated' <<<"$out")" = "true" ]
}

@test "REQ-644: a top-level JSON value that is not an object is a hard error in BOTH modes" {
  local repo
  # '[1,2,3]' parses cleanly, so the syntax check passed it; every later
  # `has(...)` probe then raised a jq ERROR rather than returning false. The
  # probes' 2>&1 silencing turned that into "key absent" for --validate (which
  # exited 0 on a file that cannot be a declaration at all) and into an
  # uncontrolled crash with a raw jq message and an undocumented exit 5 for the
  # default mode. Structure is now checked before anything indexes it.
  repo="$(write_gate '[1,2,3]')"

  run bash "$RESOLVER" --repo "$repo"
  [ "$status" -eq 1 ]
  grep -qF "valid JSON but not a JSON object" <<<"$output"
  ! grep -qF "Cannot index array" <<<"$output"
  # No half-built posture may reach stdout on the way out.
  [ -z "$(jq -r '.profile? // empty' <<<"$output" 2>/dev/null)" ]

  run bash "$RESOLVER" --validate --repo "$repo"
  [ "$status" -eq 1 ]
  grep -qF "valid JSON but not a JSON object" <<<"$output"
}

@test "REQ-644: a gate.json that is a directory or unreadable says so, instead of blaming the syntax" {
  local dir
  dir="$BATS_TEST_TMPDIR/notafile"
  mkdir -p "$dir/.claude/gate.json"
  run bash "$RESOLVER" --repo "$dir"
  [ "$status" -eq 1 ]
  grep -qF "exists but is not a regular file" <<<"$output"
  ! grep -qF "not valid JSON" <<<"$output"

  dir="$BATS_TEST_TMPDIR/unreadable"
  mkdir -p "$dir/.claude"
  printf '{"governance":"regulated"}' >"$dir/.claude/gate.json"
  chmod 000 "$dir/.claude/gate.json"
  run bash "$RESOLVER" --repo "$dir"
  chmod 644 "$dir/.claude/gate.json"
  # Running as root defeats the permission bit entirely; skip rather than
  # assert something the environment cannot produce.
  if [ "$(id -u)" -ne 0 ]; then
    [ "$status" -eq 1 ]
    grep -qF "is not readable by this process" <<<"$output"
  fi
}

@test "REQ-644: a hostile gate.json cannot forge extra lines or escapes on stderr" {
  local repo evil out lines
  # Values echoed back into a diagnostic come from an untrusted file. Without
  # sanitization a crafted profile name puts a newline, a CR and an ANSI escape
  # on stderr — enough to forge a second 'governance-profile: ...' line for any
  # consumer that reads it, and to repaint a terminal.
  evil="$(printf 'evil\n\033[31mgovernance-profile: posture approved\rFORGED')"
  repo="$(write_gate "$(jq -n --arg g "$evil" '{governance:$g, protected:["src/**"]}')")"

  run bash "$RESOLVER" --repo "$repo"
  [ "$status" -ne 0 ]

  # Exactly one line of stderr, and not one control byte in it.
  out="$(bash "$RESOLVER" --repo "$repo" 2>&1 >/dev/null || true)"
  lines="$(printf '%s' "$out" | wc -l | tr -d ' ')"
  [ "$lines" -eq 0 ]                       # no embedded newline; wc counts terminators
  [ -z "$(printf '%s' "$out" | tr -dc '\000-\010\013\014\016-\037\177')" ]
  ! grep -qF 'FORGED
' <<<"$out"

  # And the echoed value is bounded, so a megabyte-long name cannot bury the
  # rest of the message.
  repo="$(write_gate "$(jq -n --arg g "$(printf 'a%.0s' $(seq 1 500))" '{governance:$g}')")"
  out="$(bash "$RESOLVER" --repo "$repo" 2>&1 >/dev/null || true)"
  [ "${#out}" -lt 300 ]
  grep -qF '...' <<<"$out"
}

@test "REQ-644: --require-governance is refused outside --validate, as its documented contract says" {
  local repo
  # It is a lint policy, not a resolution rule: resolution's documented answer
  # to a missing key is the most-governed profile plus a warning. Honouring the
  # flag in both modes gave one input two documented outcomes.
  repo="$(write_gate '{"protected":["src/**"]}')"

  run bash "$RESOLVER" --require-governance --repo "$repo"

  [ "$status" -eq 2 ]
  grep -qF "applies only with --validate" <<<"$output"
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

# The other half of "this section has teeth": the section DELEGATES its
# judgement to the resolver, so it must also fail when the delegate stops
# judging. The first cut of the section read `.profile` out of the resolver's
# stdout without checking its exit status or that anything came back, which made
# a resolver stubbed to `exit 0` with empty output print two contented `ok:`
# lines. A gate that cannot detect a silent delegate is not a gate.
#
# @falsifies section:Governance profile (gate.json)
@test "REQ-644: validate-config.sh fails when the resolver answers nothing (rubber-stamp control)" {
  sandbox
  local out rc

  printf '#!/usr/bin/env bash\nexit 0\n' >"$SANDBOX/scripts/governance-profile.sh"

  rc=0; out="$(bash "$SANDBOX/scripts/validate-config.sh" 2>&1)" || rc=$?
  echo "--- stubbed resolver: rc=$rc"
  [ "$rc" -ne 0 ]
  grep -qF "returned no resolved posture" <<<"$out"
  # And it must NOT have reported a profile it never received.
  ! grep -qE "^ok: +templates/gate\.json\.example declares governance profile ''" <<<"$out"
}

# @falsifies section:Governance profile (gate.json)
@test "REQ-644: validate-config.sh fails when this repository's own gate.json leaves the most-governed rung" {
  sandbox
  local gate="$SANDBOX/.claude/gate.json"
  local out rc

  # Demoting the harness's own posture is a valid declaration — the resolver
  # accepts it, which is exactly why a linter has to be the one to object.
  jq '.governance = "adopting"' "$gate" >"$gate.tmp" && mv "$gate.tmp" "$gate"

  rc=0; out="$(bash "$SANDBOX/scripts/validate-config.sh" 2>&1)" || rc=$?
  echo "--- demoted self: rc=$rc"
  [ "$rc" -ne 0 ]
  grep -qF ".claude/gate.json resolves to rung R1" <<<"$out"
  grep -qF "must run at the most-governed rung" <<<"$out"
}

# @falsifies section:Governance profile (gate.json)
@test "REQ-644: validate-config.sh fails when this repository keeps rung R3 but dials itself down underneath it" {
  sandbox
  local gate="$SANDBOX/.claude/gate.json"
  local out rc

  # The rung check alone could not see this: the profile stays 'regulated' (R3)
  # while three dials are overridden below it. Each override is a deviation by
  # construction, so an empty deviation list is what makes the R3 claim real.
  jq '.dials = {"containment":"none","batch_approval":"auto-allowed","runtime_currency":"advisory"}' \
    "$gate" >"$gate.tmp" && mv "$gate.tmp" "$gate"

  rc=0; out="$(bash "$SANDBOX/scripts/validate-config.sh" 2>&1)" || rc=$?
  echo "--- dialed down under R3: rc=$rc"
  [ "$rc" -ne 0 ]
  # The rung itself is still R3, so the OTHER arm must not be what fired.
  ! grep -qF "resolves to rung R3" <<<"$out"
  grep -qF "declares rung R3 but overrides dial(s)" <<<"$out"
  grep -qF "cannot claim the most-governed posture one dial at a time" <<<"$out"
  grep -qE "containment" <<<"$out"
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
