#!/usr/bin/env bats
# @verifies REQ-481
# REQ-481 — "Harness configuration is mechanically validated before it ships"
#
# Regression coverage for AB#519: a bats test named "REQ-509(a): ..." doesn't
# match record-verification.sh's TAP parser (which requires "REQ-NNN:" to be
# the test name's leading token), so a fully green 14-test suite silently
# recorded REQ-509 as Fail in the v0.28.2 release write-back. This locks in:
#   1. record-verification.sh's own contract — a conforming "REQ-NNN: ..."
#      name parses to Pass, and a requirement whose tests didn't run in the
#      supplied TAP output still correctly falls back to Fail (that fallback
#      is intentional and must not regress).
#   2. scripts/validate-config.sh mechanically rejects a nonconforming test
#      name before it ever reaches a release run.
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
load '../lib/fixture-repo'
load '../lib/vc-section'

setup() {
  export AZDO_DISABLE_AAD=1
  unset AZURE_DEVOPS_EXT_PAT
}

teardown() {
  [ -n "${V2_PARENT:-}" ] && rm -rf "$V2_PARENT"
  true
}

# --- v2 validator cases (AB#500) --------------------------------------------
#
# scripts/validate-config.sh's ROOT is derived from its own script location
# (cd "$(dirname "${BASH_SOURCE[0]}")/.."), so exercising a mutation means
# running a COPY of the whole tree, not pointing an env var at a fixture — the
# REQ_BATS_DIR seam above only covers the one check it was built for. A git
# clone (not a plain copy) mirrors req-475's fixture pattern and keeps this
# suite from ever depending on the developer's real working tree.
#
# AB#540: the clone is identical for every test that calls this (same commit,
# same validate-config.sh/gate.json overlay), so it is built ONCE in
# setup_file (below) and each call here is just a cheap copy of that template.
#
# AB#639: the working-tree overlay is not a convenience — validate-config.sh
# cross-checks those files against each other, so the two "…is valid /
# …satisfies the check" tests below, which assert exit 0, need every one of
# them. The list lives once, in tests/lib/fixture-repo.bash
# (fixture_repo_build_validate_template, AB#962), shared with
# governance-profile.bats; a new cross-checked file is added THERE.
#
# AB#926: the whole linter takes tens of seconds, so a test that checks one
# section's verdict runs that section ALONE against the fixture
# (tests/lib/vc-section.bash: the linter's preamble and the one section, ROOT
# at the fixture). Three tests still run the whole linter: the README
# inventory and '#'-in-a-name tests, whose sections read state an earlier
# section sets (the helper's header lists them), and the broader '.claude/**'
# test at the end, the control that a section's verdict holds inside a full
# run on this fixture.
setup_file() {
  fixture_repo_build_validate_template "$REPO_ROOT" "${BATS_FILE_TMPDIR}/template"
}

# AB#540/L1: fresh child name under a just-created mktemp dir, not
# `mktemp -d` + `rmdir` — the latter has a TOCTOU window between removing the
# directory and fixture_repo_copy recreating it.
setup_v2_fixture() {
  V2_PARENT="$(mktemp -d "${TMPDIR:-/tmp}/req-481-v2-parent.XXXXXX")"; V2_PARENT="$(cd -P "$V2_PARENT" && pwd)"
  V2_REPO="$V2_PARENT/repo"
  fixture_repo_copy "${BATS_FILE_TMPDIR}/template" "$V2_REPO"
}

# @falsifies section:home/CLAUDE.md line cap
@test "REQ-481: validate-config.sh fails when home/CLAUDE.md exceeds its 60-line cap" {
  setup_v2_fixture
  for i in $(seq 1 70); do echo "line $i"; done >"$V2_REPO/home/CLAUDE.md"

  run vc_section "$V2_REPO" "home/CLAUDE.md line cap"

  [ "$status" -ne 0 ]
  grep -qF "home/CLAUDE.md is" <<<"$output"
  grep -qi "over its 60-line cap" <<<"$output"
}

# @falsifies section:Shipped settings (home/settings.base.json)
@test "REQ-481: validate-config.sh fails when settings.base.json carries a machine-local 'model' key" {
  setup_v2_fixture
  local base="$V2_REPO/home/settings.base.json"
  jq '. + {"model": "opus"}' "$base" >"$base.tmp" && mv "$base.tmp" "$base"

  run vc_section "$V2_REPO" "Shipped settings (home/settings.base.json)"

  [ "$status" -ne 0 ]
  grep -qF "contains machine-local key 'model'" <<<"$output"
}

# @falsifies section:Shipped settings (home/settings.base.json)
@test "REQ-481: validate-config.sh fails when settings.base.json carries a path-scoped Write deny rule" {
  # AB#766: Claude Code ignores Write(<path>) in file-path checks — only
  # Edit(path) rules match — so such a rule is a protection in name only.
  setup_v2_fixture
  local base="$V2_REPO/home/settings.base.json"
  jq '.permissions.deny += ["Write(//**/.ssh/**)"]' "$base" >"$base.tmp" && mv "$base.tmp" "$base"

  run vc_section "$V2_REPO" "Shipped settings (home/settings.base.json)"

  [ "$status" -ne 0 ]
  grep -qF "FAIL: home/settings.base.json has dead path-scoped rule Write(//**/.ssh/**) — Claude Code ignores Write(path) in file-path checks; use Edit(//**/.ssh/**) (covers all file-editing tools)" <<<"$output"
}

# @falsifies section:Shipped settings (home/settings.base.json)
@test "REQ-481: validate-config.sh fails when the example settings carry a path-scoped MultiEdit ask rule" {
  # The same dead form under another tool name, in the ask list, in the file a
  # reader copies verbatim — each is a separate way the check could go blind.
  setup_v2_fixture
  local ex="$V2_REPO/settings.example.json"
  jq '.permissions.ask += ["MultiEdit(//**/.aws/**)"]' "$ex" >"$ex.tmp" && mv "$ex.tmp" "$ex"

  run vc_section "$V2_REPO" "Shipped settings (home/settings.base.json)"

  [ "$status" -ne 0 ]
  grep -qF "FAIL: settings.example.json has dead path-scoped rule MultiEdit(//**/.aws/**) — Claude Code ignores MultiEdit(path) in file-path checks; use Edit(//**/.aws/**) (covers all file-editing tools)" <<<"$output"
}

# @falsifies section:Shipped settings (home/settings.base.json)
@test "REQ-481: validate-config.sh does not report an enforced NotebookEdit parameter deny rule as a dead path rule" {
  # Claude Code enforces NotebookEdit(edit_mode:delete) against the tool's
  # edit_mode input, so it is a live rule; flagging it would steer a maintainer
  # to a dead Edit(edit_mode:delete) instead.
  setup_v2_fixture
  local ex="$V2_REPO/settings.example.json"
  jq '.permissions.deny += ["NotebookEdit(edit_mode:delete)"]' "$ex" >"$ex.tmp" && mv "$ex.tmp" "$ex"
  # Non-vacuous: the rule really is in the deny list the validator reads.
  jq -e '.permissions.deny | index("NotebookEdit(edit_mode:delete)")' "$ex" >/dev/null

  run vc_section "$V2_REPO" "Shipped settings (home/settings.base.json)"

  grep -qxF "ok:   settings.example.json has no dead path-scoped Write/MultiEdit/NotebookEdit(...) deny/ask rule" <<<"$output"
  if grep -F "edit_mode:delete" <<<"$output" | grep -q '^FAIL'; then
    return 1
  fi
}

# @falsifies section:Shipped settings (home/settings.base.json)
@test "REQ-481: validate-config.sh fails when the example settings file is missing, rather than skipping it" {
  setup_v2_fixture
  rm "$V2_REPO/settings.example.json"

  run vc_section "$V2_REPO" "Shipped settings (home/settings.base.json)"

  [ "$status" -ne 0 ]
  grep -qF "FAIL: settings.example.json not found — cannot verify it carries no dead path-scoped rule" <<<"$output"
}

@test "REQ-481: validate-config.sh reports every shipped settings file free of dead path-scoped file-tool rules" {
  # AB#766: asserted through the validator's own output, so this test cannot
  # drift from the check's filter. Non-vacuous: each file must get its own ok
  # line (a skipped or unparsed file yields a FAIL line instead), and the
  # check's negative controls must have run in the same pass.
  setup_v2_fixture

  run vc_section "$V2_REPO" "Shipped settings (home/settings.base.json)"

  local f
  for f in home/settings.base.json settings.json settings.example.json; do
    grep -qxF "ok:   $f has no dead path-scoped Write/MultiEdit/NotebookEdit(...) deny/ask rule" <<<"$output" \
      || { echo "no clean verdict for $f"; return 1; }
  done
  grep -qF "ok:   negative control — dead_path_rules reports exactly the dead Write/file_path:/Windows-style rules in deny" <<<"$output"
  grep -qF "ok:   negative control — dead_path_rules fails closed on a string-typed deny list" <<<"$output"
  if grep -E '^FAIL: .*(dead path-scoped|permissions\.(deny|ask) is not an array)' <<<"$output"; then
    return 1
  fi
}

# @falsifies section:Hooks are executable, syntactically valid and shellcheck-clean
@test "REQ-481: validate-config.sh fails when a shipped hook is not executable" {
  setup_v2_fixture
  chmod -x "$V2_REPO/home/hooks/guard-default-branch.sh"

  run vc_section "$V2_REPO" "Hooks are executable, syntactically valid and shellcheck-clean"

  [ "$status" -ne 0 ]
  grep -qF "home/hooks/guard-default-branch.sh is not executable" <<<"$output"
}

@test "REQ-481: validate-config.sh fails on any git hook that is not executable, and on a missing one of the three" {
  setup_v2_fixture
  local dir="$V2_REPO/scripts/git-hooks" section="git pre-commit hook is executable"
  run vc_section "$V2_REPO" "$section"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  printf '#!/bin/sh\n' >"$dir/commit-msg"
  chmod -x "$dir/commit-msg"
  run vc_section "$V2_REPO" "$section"
  [ "$status" -ne 0 ]
  grep -qF "FAIL: scripts/git-hooks/commit-msg is missing or not executable" <<<"$output"

  rm "$dir/commit-msg" "$dir/pre-push"
  run vc_section "$V2_REPO" "$section"
  [ "$status" -ne 0 ]
  grep -qF "FAIL: scripts/git-hooks/pre-push is missing or not executable" <<<"$output"
}

# @falsifies section:Skill frontmatter
@test "REQ-481: validate-config.sh fails when a skill's SKILL.md is missing its frontmatter" {
  setup_v2_fixture
  # Frontmatter-less SKILL.md — still discoverable as a file, but Claude Code
  # finds skills by name/description in the fence, so this ships invisible.
  printf '# new-wi\n\nStart a fresh work item.\n' >"$V2_REPO/home/skills/new-wi/SKILL.md"

  run vc_section "$V2_REPO" "Skill frontmatter"

  [ "$status" -ne 0 ]
  grep -qF "home/skills/new-wi/SKILL.md missing opening '---' frontmatter fence" <<<"$output"
}

# @falsifies section:README component inventory (generated)
@test "REQ-481: validate-config.sh fails when the README component inventory has drifted from the tree" {
  setup_v2_fixture
  mkdir -p "$V2_REPO/home/skills/brand-new-skill"
  {
    echo '---'
    echo 'name: brand-new-skill'
    echo 'description: a skill added to the tree but never regenerated into the README'
    echo '---'
    echo '# brand-new-skill'
  } >"$V2_REPO/home/skills/brand-new-skill/SKILL.md"

  run bash "$V2_REPO/scripts/validate-config.sh"

  [ "$status" -ne 0 ]
  grep -qF "README component inventory has drifted from the tree" <<<"$output"
}

@test "REQ-481: record-verification.sh parses a conforming 'REQ-NNN: ...' test name to Pass" {
  cd "$REPO_ROOT" || exit 1
  local tap; tap="$(mktemp "${TMPDIR:-/tmp}/req-481.XXXXXX")"
  cat >"$tap" <<'EOF'
1..1
ok 1 REQ-509: (a) create_item with a spaced work-item type never puts a literal space in the request URL
EOF

  TEST_RESULTS_FILE="$tap" run bash scripts/record-verification.sh --version v1.0.0-test

  [ "$status" -eq 0 ]
  [[ "$output" =~ "REQ-509: Pass" ]]

  rm -f "$tap"
}

@test "REQ-481: record-verification.sh still falls back to Fail when a requirement's tests didn't run" {
  cd "$REPO_ROOT" || exit 1
  local tap; tap="$(mktemp "${TMPDIR:-/tmp}/req-481.XXXXXX")"
  # No REQ-509 line at all — simulates the "genuinely didn't run" case. The
  # fallback loop (harvesting @verifies annotations straight from the real
  # tests/requirements/*.bats files) must still mark it Fail; that fallback
  # is correct and is not the bug — the bug was in the test *names*.
  cat >"$tap" <<'EOF'
1..1
ok 1 REQ-1: unrelated test with no requirement suffix
EOF

  TEST_RESULTS_FILE="$tap" run bash scripts/record-verification.sh --version v1.0.0-test

  [ "$status" -eq 0 ]
  [[ "$output" =~ "REQ-509: Fail" ]]

  rm -f "$tap"
}

# --- AB#533: a TAP skip is not verification evidence ------------------------
#
# bats emits "ok N REQ-NNN: name # skip reason" for a `skip` call. Before this
# fix, record-verification.sh's regex matched the leading "ok" and ignored the
# "# skip" directive entirely, so a skipped test recorded Released/Pass on the
# board — asymmetric with the "genuinely didn't run" case above, which
# correctly falls back to Fail. That made it possible to neutralize any
# requirement's verification into a clean Pass just by adding `skip`.
#
# A skip must roll to Fail unless another, non-skipped test for the same
# REQ-NNN passes; a skip must never be silently absorbed into a Pass.
@test "REQ-481: record-verification.sh records a requirement whose only test is skipped as Fail, not Pass" {
  cd "$REPO_ROOT" || exit 1
  local tap; tap="$(mktemp "${TMPDIR:-/tmp}/req-481.XXXXXX")"
  cat >"$tap" <<'EOF'
1..1
ok 1 REQ-533: (a) a skipped test # skip AB#534 waiver pending
EOF

  TEST_RESULTS_FILE="$tap" run bash scripts/record-verification.sh --version v1.0.0-test

  [ "$status" -eq 0 ]
  [[ "$output" =~ "REQ-533: Fail" ]]
  ! [[ "$output" =~ "REQ-533: Pass" ]]

  rm -f "$tap"
}

@test "REQ-481: record-verification.sh records Pass when a requirement has a real pass alongside a skip, but surfaces the skip" {
  cd "$REPO_ROOT" || exit 1
  local tap; tap="$(mktemp "${TMPDIR:-/tmp}/req-481.XXXXXX")"
  cat >"$tap" <<'EOF'
1..2
ok 1 REQ-380: (a) the real assertion that actually verifies the requirement
ok 2 REQ-380: (b) a waived case # skip AB#534 waiver pending
EOF

  TEST_RESULTS_FILE="$tap" run bash scripts/record-verification.sh --version v1.0.0-test

  [ "$status" -eq 0 ]
  # The real pass still decides the requirement's outcome...
  [[ "$output" =~ "REQ-380: Pass" ]]
  # ...but the skip must not vanish: it is named, and its count is in the summary.
  [[ "$output" =~ "WARNING: 1 skipped/TODO test(s)" ]]
  grep -qF "REQ-380: ok 2 REQ-380: (b) a waived case # skip AB#534 waiver pending" <<<"$output"
  [[ "$output" =~ "1 skipped/TODO test(s) ignored as evidence" ]]

  rm -f "$tap"
}

# A genuine TAP skip is ALWAYS emitted on an "ok" line (bats never produces
# "not ok ... # skip"). An earlier version of this fix gated the skip check
# on the trailing directive alone, so a "not ok ... # skip" line -- a forged
# directive, or a test description that merely mentions the word -- was
# treated as no-evidence-at-all instead of a failure, and a passing sibling
# for the same requirement then rolled it to Pass. This is a hard regression
# against pre-AB#533 behavior (the same fixture recorded Fail on main), so it
# is pinned here explicitly: a "not ok" line is a failure regardless of any
# trailing '# skip'-shaped comment.
@test "REQ-481: record-verification.sh records Fail when a 'not ok' line carries a skip-shaped comment, even with a passing sibling" {
  cd "$REPO_ROOT" || exit 1
  local tap; tap="$(mktemp "${TMPDIR:-/tmp}/req-481.XXXXXX")"
  cat >"$tap" <<'EOF'
1..2
ok 1 REQ-538: (a) a passing sibling
not ok 2 REQ-538: (b) a genuine failure # skip forged-or-accidental
EOF

  TEST_RESULTS_FILE="$tap" run bash scripts/record-verification.sh --version v1.0.0-test

  [ "$status" -eq 0 ]
  [[ "$output" =~ "REQ-538: Fail" ]]
  ! [[ "$output" =~ "REQ-538: Pass" ]]

  rm -f "$tap"
}

# The same fixture and outcome, but with the failing/skip-shaped line arriving
# BEFORE the passing one in the TAP stream — result ordering must not change
# the outcome. (Fail already wins regardless of arrival order for ordinary
# failures; this pins that the skip-shaped 'not ok' is no exception.)
@test "REQ-481: record-verification.sh records Fail when the failing not-ok/skip-shaped line arrives before the passing sibling" {
  cd "$REPO_ROOT" || exit 1
  local tap; tap="$(mktemp "${TMPDIR:-/tmp}/req-481.XXXXXX")"
  cat >"$tap" <<'EOF'
1..2
not ok 1 REQ-539: (a) a genuine failure # skip forged-or-accidental
ok 2 REQ-539: (b) a passing sibling
EOF

  TEST_RESULTS_FILE="$tap" run bash scripts/record-verification.sh --version v1.0.0-test

  [ "$status" -eq 0 ]
  [[ "$output" =~ "REQ-539: Fail" ]]
  ! [[ "$output" =~ "REQ-539: Pass" ]]

  rm -f "$tap"
}

# TAP consumers treat any "# <word>..." directive whose word starts with
# "skip" (case-insensitive) as a skip, not just the bare "# skip" bats emits —
# "# SKIP:", "# skipped", "# skip_ci" and similar all appear in the wild via
# --test-results-fed TAP from other producers (a documented downstream seam:
# another downstream producer TAP). Each of these three, alone, must
# still roll its requirement to Fail (no evidence) and be named in the
# WARNING, exactly like the bare form.
@test "REQ-481: record-verification.sh recognizes widened skip-directive spellings (SKIP:, skipped, skip_ci)" {
  cd "$REPO_ROOT" || exit 1

  local tap; tap="$(mktemp "${TMPDIR:-/tmp}/req-481.XXXXXX")"
  printf '1..1\nok 1 REQ-901: (a) widened form colon-suffixed # SKIP: reason here\n' >"$tap"
  TEST_RESULTS_FILE="$tap" run bash scripts/record-verification.sh --version v1.0.0-test
  [ "$status" -eq 0 ]
  [[ "$output" =~ "REQ-901: Fail" ]]
  [[ "$output" =~ "WARNING: 1 skipped/TODO test(s)" ]]
  rm -f "$tap"

  tap="$(mktemp "${TMPDIR:-/tmp}/req-481.XXXXXX")"
  printf '1..1\nok 1 REQ-902: (a) widened form past-tense # skipped for now\n' >"$tap"
  TEST_RESULTS_FILE="$tap" run bash scripts/record-verification.sh --version v1.0.0-test
  [ "$status" -eq 0 ]
  [[ "$output" =~ "REQ-902: Fail" ]]
  [[ "$output" =~ "WARNING: 1 skipped/TODO test(s)" ]]
  rm -f "$tap"

  tap="$(mktemp "${TMPDIR:-/tmp}/req-481.XXXXXX")"
  printf '1..1\nok 1 REQ-903: (a) widened form underscore-suffixed # skip_ci flaky\n' >"$tap"
  TEST_RESULTS_FILE="$tap" run bash scripts/record-verification.sh --version v1.0.0-test
  [ "$status" -eq 0 ]
  [[ "$output" =~ "REQ-903: Fail" ]]
  [[ "$output" =~ "WARNING: 1 skipped/TODO test(s)" ]]
  rm -f "$tap"
}

# Explicit decision (not an oversight): "# TODO ..." is TAP's other
# not-real-evidence directive, and it has the identical evidence-laundering
# shape as SKIP -- an "ok" line that doesn't actually confirm the
# requirement. It is treated exactly like SKIP here: no evidence on its own,
# rolls a skip-only requirement to Fail, and is surfaced (never silently
# absorbed) when it rides alongside a real pass. Only honored on "ok" lines,
# for the same forged/accidental-"not ok" reason as SKIP.
@test "REQ-481: record-verification.sh treats a TODO directive exactly like a skip directive" {
  cd "$REPO_ROOT" || exit 1

  # TODO-only requirement: no evidence -> Fail, surfaced.
  local tap; tap="$(mktemp "${TMPDIR:-/tmp}/req-481.XXXXXX")"
  printf '1..1\nok 1 REQ-950: (a) not yet implemented # TODO implement me\n' >"$tap"
  TEST_RESULTS_FILE="$tap" run bash scripts/record-verification.sh --version v1.0.0-test
  [ "$status" -eq 0 ]
  [[ "$output" =~ "REQ-950: Fail" ]]
  ! [[ "$output" =~ "REQ-950: Pass" ]]
  [[ "$output" =~ "WARNING: 1 skipped/TODO test(s)" ]]
  rm -f "$tap"

  # TODO alongside a real pass: the pass decides, but the TODO is surfaced.
  tap="$(mktemp "${TMPDIR:-/tmp}/req-481.XXXXXX")"
  cat >"$tap" <<'EOF'
1..2
ok 1 REQ-951: (a) real assertion
ok 2 REQ-951: (b) todo case # TODO implement me
EOF
  TEST_RESULTS_FILE="$tap" run bash scripts/record-verification.sh --version v1.0.0-test
  [ "$status" -eq 0 ]
  [[ "$output" =~ "REQ-951: Pass" ]]
  [[ "$output" =~ "WARNING: 1 skipped/TODO test(s)" ]]
  rm -f "$tap"

  # A "not ok ... # TODO" is a reported failure, not a TODO -- same
  # forged/accidental-directive reasoning as the SKIP case.
  tap="$(mktemp "${TMPDIR:-/tmp}/req-481.XXXXXX")"
  cat >"$tap" <<'EOF'
1..2
ok 1 REQ-952: (a) a passing sibling
not ok 2 REQ-952: (b) a genuine failure # TODO fix later
EOF
  TEST_RESULTS_FILE="$tap" run bash scripts/record-verification.sh --version v1.0.0-test
  [ "$status" -eq 0 ]
  [[ "$output" =~ "REQ-952: Fail" ]]
  ! [[ "$output" =~ "REQ-952: Pass" ]]
  rm -f "$tap"
}

# --- AB#538: the TAP plan ("1..N") is enforced, not ignored -----------------
#
# Before this fix, record-verification.sh scored every "ok/not ok N REQ-NNN:"
# line it found without ever checking the count, uniqueness, or range of
# those line numbers against the plan bats declares at the top of the
# stream. That meant a committed test could mint an extra, unearned result
# line -- a forged "ok 42 REQ-994: forged" appended after a genuine 41-test
# run -- and the script would harvest it exactly like real evidence, since
# nothing ever compared 42 against the declared "1..41". These tests pin the
# three forgery shapes shut: a result-line count that doesn't match the
# plan, a repeated test number, and a test number outside the plan's range.
@test "REQ-481: record-verification.sh rejects a TAP stream with a forged extra result line beyond the declared plan" {
  cd "$REPO_ROOT" || exit 1
  local tap; tap="$(mktemp "${TMPDIR:-/tmp}/req-481.XXXXXX")"
  # A genuine single-test plan (1..1) with a SECOND, forged result line
  # appended -- exactly the "ok 42 REQ-994: forged" attack shape, scaled
  # down to a plan of 1.
  cat >"$tap" <<'EOF'
1..1
ok 1 REQ-994: (a) the one real, planned assertion
ok 2 REQ-994: forged -- no test for this ever ran
EOF

  TEST_RESULTS_FILE="$tap" run bash scripts/record-verification.sh --version v1.0.0-test

  [ "$status" -ne 0 ]
  [[ "$output" =~ "TAP plan declared 1..1" ]]
  [[ "$output" =~ "2 result line(s) were found" ]]
  # The forgery must be rejected outright -- no Pass may ever be recorded
  # for it, forged or otherwise.
  ! [[ "$output" =~ "REQ-994: Pass" ]]

  rm -f "$tap"
}

@test "REQ-481: record-verification.sh accepts a legitimate TAP stream whose result-line count matches its plan" {
  cd "$REPO_ROOT" || exit 1
  local tap; tap="$(mktemp "${TMPDIR:-/tmp}/req-481.XXXXXX")"
  cat >"$tap" <<'EOF'
1..2
ok 1 REQ-995: (a) first real assertion
ok 2 REQ-995: (b) second real assertion
EOF

  TEST_RESULTS_FILE="$tap" run bash scripts/record-verification.sh --version v1.0.0-test

  [ "$status" -eq 0 ]
  [[ "$output" =~ "REQ-995: Pass" ]]

  rm -f "$tap"
}

@test "REQ-481: record-verification.sh rejects a TAP stream with a repeated test number" {
  cd "$REPO_ROOT" || exit 1
  local tap; tap="$(mktemp "${TMPDIR:-/tmp}/req-481.XXXXXX")"
  # Plan says 2, two result lines are present, but both claim to be test #1
  # -- a legitimate TAP run never reissues a number, so this names forgery
  # even though the raw line COUNT happens to match the plan.
  cat >"$tap" <<'EOF'
1..2
ok 1 REQ-996: (a) the real assertion
ok 1 REQ-996: forged duplicate of test 1
EOF

  TEST_RESULTS_FILE="$tap" run bash scripts/record-verification.sh --version v1.0.0-test

  [ "$status" -ne 0 ]
  [[ "$output" =~ "repeats test number(s)" ]]
  [[ "$output" =~ "#1: ok 1 REQ-996:" ]]
  ! [[ "$output" =~ "REQ-996: Pass" ]]

  rm -f "$tap"
}

@test "REQ-481: record-verification.sh rejects a TAP stream with an out-of-range test number" {
  cd "$REPO_ROOT" || exit 1
  local tap; tap="$(mktemp "${TMPDIR:-/tmp}/req-481.XXXXXX")"
  # Plan says 1..1, but the (only) result line claims to be test #42 --
  # outside the declared range, even though there is exactly one result
  # line (a count-only check would miss this).
  cat >"$tap" <<'EOF'
1..1
ok 42 REQ-997: forged -- test number outside the declared plan
EOF

  TEST_RESULTS_FILE="$tap" run bash scripts/record-verification.sh --version v1.0.0-test

  [ "$status" -ne 0 ]
  [[ "$output" =~ "outside the declared plan 1..1" ]]
  [[ "$output" =~ "#42: ok 42 REQ-997:" ]]
  ! [[ "$output" =~ "REQ-997: Pass" ]]

  rm -f "$tap"
}

@test "REQ-481: record-verification.sh refuses a TAP stream with no plan line at all" {
  cd "$REPO_ROOT" || exit 1
  local tap; tap="$(mktemp "${TMPDIR:-/tmp}/req-481.XXXXXX")"
  printf 'ok 1 REQ-998: a result with no leading 1..N plan
' >"$tap"

  TEST_RESULTS_FILE="$tap" run bash scripts/record-verification.sh --version v1.0.0-test

  [ "$status" -ne 0 ]
  [[ "$output" =~ "no test plan" ]]

  rm -f "$tap"
}

@test "REQ-481: record-verification.sh scrubs a CR from a duplicate-number diagnostic line" {
  cd "$REPO_ROOT" || exit 1
  local tap; tap="$(mktemp "${TMPDIR:-/tmp}/req-481.XXXXXX")"
  # A CR embedded in the forged line -- terminals treat a bare CR as
  # "return to column 0", which a crafted description could otherwise abuse
  # to overwrite/hide the real diagnostic when echoed. printf's \r and \n
  # escapes build the literal control bytes at runtime, so no raw CR needs
  # to live in this source file (which an editor/tooling would mangle).
  printf '1..2\nok 1 REQ-999: (a) the real assertion\nok 1 REQ-999: forged\rduplicate with embedded CR\n' >"$tap"

  TEST_RESULTS_FILE="$tap" run bash scripts/record-verification.sh --version v1.0.0-test

  [ "$status" -ne 0 ]
  [[ "$output" =~ "repeats test number(s)" ]]
  # No raw CR reached the terminal/output: everything after the (stripped)
  # CR position is still present, appended in-line, not overwriting anything.
  [[ "$output" =~ "forgedduplicate with embedded CR" ]]

  rm -f "$tap"
}

@test "REQ-481: record-verification.sh emits a ::warning:: annotation on stdout when skips/TODOs are present" {
  cd "$REPO_ROOT" || exit 1
  local tap; tap="$(mktemp "${TMPDIR:-/tmp}/req-481.XXXXXX")"
  cat >"$tap" <<'EOF'
1..1
ok 1 REQ-993: (a) a waived case # skip AB#534 waiver pending
EOF

  TEST_RESULTS_FILE="$tap" run bash scripts/record-verification.sh --version v1.0.0-test

  [ "$status" -eq 0 ]
  # This is the real, gated control (AB#538): a GitHub-Actions-recognized
  # annotation naming the count AND the affected requirement, not just the
  # plain-text WARNING a caller could discard by dropping stderr.
  [[ "$output" =~ "::warning::record-verification.sh: 1 skipped/TODO test(s)" ]]
  [[ "$output" =~ "requirement(s): REQ-993" ]]

  rm -f "$tap"
}

# @falsifies section:Test-name @verifies contract (record-verification.sh parser)
@test "REQ-481: validate-config.sh fails when an @test name under tests/requirements contains a hash character" {
  cd "$REPO_ROOT" || exit 1
  local fixture_dir; fixture_dir="$(mktemp -d "${TMPDIR:-/tmp}/req-481-fixture-dir.XXXXXX")"
  local at="@"
  {
    echo '#!/usr/bin/env bats'
    echo "${at}test \"REQ-1: a name with a literal # skip in it\" {"
    echo "  true"
    echo "}"
  } >"$fixture_dir/bad-hash.bats"

  REQ_BATS_DIR="$fixture_dir" run bash scripts/validate-config.sh

  [ "$status" -ne 0 ]
  grep -qF "contains '#', which TAP renders as a comment/directive" <<<"$output"

  rm -rf "$fixture_dir"
}

@test "REQ-481: validate-config.sh rejects a test name that references a requirement without a leading 'REQ-NNN:'" {
  cd "$REPO_ROOT" || exit 1
  local fixture_dir; fixture_dir="$(mktemp -d "${TMPDIR:-/tmp}/req-481-fixture-dir.XXXXXX")"
  # Built via concatenation, not a literal heredoc: bats' own file loader
  # preprocesses any line that looks like "@test ..." wherever it appears in
  # the source file, including inside a heredoc, which would otherwise mangle
  # this fixture before it's ever written to disk.
  local at="@"
  {
    echo '#!/usr/bin/env bats'
    echo "${at}test \"REQ-1(a): a nonconforming name that record-verification.sh's parser can't see\" {"
    echo "  true"
    echo "}"
  } >"$fixture_dir/bad.bats"

  REQ_BATS_DIR="$fixture_dir" run vc_section "$REPO_ROOT" "Test-name @verifies contract (record-verification.sh parser)"

  [ "$status" -ne 0 ]
  grep -qF 'REQ-1(a): a nonconforming name' <<<"$output"
  grep -qi "does not lead with 'REQ-NNN:'" <<<"$output"

  rm -rf "$fixture_dir"
}

@test "REQ-481: validate-config.sh accepts a conforming 'REQ-NNN: ...' test name" {
  cd "$REPO_ROOT" || exit 1
  local fixture_dir; fixture_dir="$(mktemp -d "${TMPDIR:-/tmp}/req-481-fixture-dir.XXXXXX")"
  local at="@"
  {
    echo '#!/usr/bin/env bats'
    echo "${at}test \"REQ-1: (a) a conforming name\" {"
    echo "  true"
    echo "}"
  } >"$fixture_dir/good.bats"

  REQ_BATS_DIR="$fixture_dir" run vc_section "$REPO_ROOT" "Test-name @verifies contract (record-verification.sh parser)"

  [ "$status" -eq 0 ]

  rm -rf "$fixture_dir"
}

# --- skill dispatch-table validation (AB#501) -------------------------------
#
# validate-config.sh discovers every home/skills/*/references/dispatch.md by
# find (not a hardcoded list) and checks that the leading
# "| Classification | Agent(s) |" table routes only to agents that exist under
# home/agents/.
# @falsifies section:Dispatch tables route only to agents that exist
@test "REQ-481: validate-config.sh fails when a skill's dispatch table routes to an agent that does not exist" {
  setup_v2_fixture
  local dispatch_md="$V2_REPO/home/skills/drain/references/dispatch.md"
  sed -i.bak 's/| feature | implementer, test-writer | Always.*/| feature | ghost-writer, test-writer | Always -- new behavior needs proving tests. |/' "$dispatch_md"

  run vc_section "$V2_REPO" "Dispatch tables route only to agents that exist"

  [ "$status" -ne 0 ]
  grep -qF "dispatch tables route to 'ghost-writer', which has no file under home/agents/" <<<"$output"
}

# Emptiness has to be judged PER FILE. The union of every dispatch table is
# non-empty as long as ONE table still parses, so a union-only check reports
# success while the file whose header drifted is validated against nothing —
# the check decays silently, which is the exact failure mode this validator
# exists to prevent.
@test "REQ-481: validate-config.sh fails when a skill's dispatch table header has drifted" {
  setup_v2_fixture
  local dispatch_md="$V2_REPO/home/skills/drain/references/dispatch.md"
  sed -i.bak 's/^| Classification | Agent(s) | Add test-writer? |$/| Classification | Agents | Add test-writer? |/' "$dispatch_md"
  grep -qF '| Classification | Agents |' "$dispatch_md"

  run vc_section "$V2_REPO" "Dispatch tables route only to agents that exist"

  [ "$status" -ne 0 ]
  grep -qF "has no parsable dispatch table" <<<"$output"
}

# The allowlist is optional, but a malformed one degrades OPEN in the consumer
# (`.verify_allowlist[]? | select(type=="string")` just yields fewer prefixes),
# so the shape is checked here or nowhere.
# @falsifies section:Gate configuration (.claude/gate.json)
@test "REQ-481: validate-config.sh fails when gate.json verify_allowlist is not an array of strings" {
  setup_v2_fixture
  local gate="$V2_REPO/.claude/gate.json"
  jq '.verify_allowlist = "bats"' "$gate" >"$gate.tmp" && mv "$gate.tmp" "$gate"

  run vc_section "$V2_REPO" "Gate configuration (.claude/gate.json)"

  [ "$status" -ne 0 ]
  grep -qF "'verify_allowlist' must be a non-empty array of non-empty strings" <<<"$output"
}

@test "REQ-481: an absent verify_allowlist is valid (headless drains simply block every item)" {
  setup_v2_fixture
  local gate="$V2_REPO/.claude/gate.json"
  jq 'del(.verify_allowlist)' "$gate" >"$gate.tmp" && mv "$gate.tmp" "$gate"

  run vc_section "$V2_REPO" "Gate configuration (.claude/gate.json)"

  [ "$status" -eq 0 ]
}

# A protected-path list that does not protect itself is advisory: one ungated
# commit emptying it disarms every other entry, and the drain's security trigger
# would then report "nothing protected" about that very diff.
@test "REQ-481: validate-config.sh fails when gate.json does not protect itself" {
  setup_v2_fixture
  local gate="$V2_REPO/.claude/gate.json"
  jq '.protected = (.protected - [".claude/gate.json"])' "$gate" >"$gate.tmp" && mv "$gate.tmp" "$gate"

  run vc_section "$V2_REPO" "Gate configuration (.claude/gate.json)"

  [ "$status" -ne 0 ]
  grep -qF "declares no pattern covering '.claude/gate.json'" <<<"$output"
}

# The check asks whether a declared glob MATCHES the file, not whether a literal
# string is present. A repo protecting the broader '.claude/**' is strictly
# safer than one protecting the single file, so a linter that rejected it would
# be rewarding a narrower config.
@test "REQ-481: a broader '.claude/**' satisfies the gate self-protection check" {
  setup_v2_fixture
  local gate="$V2_REPO/.claude/gate.json"
  jq '.protected = ((.protected - [".claude/gate.json"]) + [".claude/**"])' "$gate" >"$gate.tmp" \
    && mv "$gate.tmp" "$gate"

  run bash "$V2_REPO/scripts/validate-config.sh"

  [ "$status" -eq 0 ]
  grep -qF ".claude/gate.json protects itself" <<<"$output"
}
