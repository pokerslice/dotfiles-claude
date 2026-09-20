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

setup() {
  export AZDO_DISABLE_AAD=1
  unset AZURE_DEVOPS_EXT_PAT
}

teardown() {
  [ -n "${V2_REPO:-}" ] && rm -rf "$V2_REPO"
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
setup_v2_fixture() {
  V2_REPO="$(mktemp -d)"; V2_REPO="$(cd -P "$V2_REPO" && pwd)"
  git clone -q --no-hardlinks "$REPO_ROOT" "$V2_REPO"
  # git clone copies COMMITTED state; overlay the working tree's own scripts so
  # a fix-in-progress in validate-config.sh itself is what actually runs here.
  cp "$REPO_ROOT/scripts/validate-config.sh" "$V2_REPO/scripts/validate-config.sh"
  # .claude/gate.json is an INPUT to that script (protected-path and allowlist
  # checks), so it needs the same treatment: without it, a gate.json fix that is
  # staged-but-uncommitted makes these cases assert against the OLD declaration,
  # and the suite's result depends on commit ordering rather than on the code.
  mkdir -p "$V2_REPO/.claude"
  cp "$REPO_ROOT/.claude/gate.json" "$V2_REPO/.claude/gate.json"
}

@test "REQ-481: validate-config.sh fails when home/CLAUDE.md exceeds its 60-line cap" {
  setup_v2_fixture
  for i in $(seq 1 70); do echo "line $i"; done >"$V2_REPO/home/CLAUDE.md"

  run bash "$V2_REPO/scripts/validate-config.sh"

  [ "$status" -ne 0 ]
  grep -qF "home/CLAUDE.md is" <<<"$output"
  grep -qi "over its 60-line cap" <<<"$output"
}

@test "REQ-481: validate-config.sh fails when settings.base.json carries a machine-local 'model' key" {
  setup_v2_fixture
  local base="$V2_REPO/home/settings.base.json"
  jq '. + {"model": "opus"}' "$base" >"$base.tmp" && mv "$base.tmp" "$base"

  run bash "$V2_REPO/scripts/validate-config.sh"

  [ "$status" -ne 0 ]
  grep -qF "contains machine-local key 'model'" <<<"$output"
}

@test "REQ-481: validate-config.sh fails when a shipped hook is not executable" {
  setup_v2_fixture
  chmod -x "$V2_REPO/home/hooks/guard-default-branch.sh"

  run bash "$V2_REPO/scripts/validate-config.sh"

  [ "$status" -ne 0 ]
  grep -qF "home/hooks/guard-default-branch.sh is not executable" <<<"$output"
}

@test "REQ-481: validate-config.sh fails when a skill's SKILL.md is missing its frontmatter" {
  setup_v2_fixture
  # Frontmatter-less SKILL.md — still discoverable as a file, but Claude Code
  # finds skills by name/description in the fence, so this ships invisible.
  printf '# new-wi\n\nStart a fresh work item.\n' >"$V2_REPO/home/skills/new-wi/SKILL.md"

  run bash "$V2_REPO/scripts/validate-config.sh"

  [ "$status" -ne 0 ]
  grep -qF "home/skills/new-wi/SKILL.md missing opening '---' frontmatter fence" <<<"$output"
}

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
  local tap; tap="$(mktemp)"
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
  local tap; tap="$(mktemp)"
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
  local tap; tap="$(mktemp)"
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
  local tap; tap="$(mktemp)"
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
  [[ "$output" =~ "WARNING: 1 skipped test(s)" ]]
  grep -qF "REQ-380: ok 2 REQ-380: (b) a waived case # skip AB#534 waiver pending" <<<"$output"
  [[ "$output" =~ "1 skipped test(s) ignored as evidence" ]]

  rm -f "$tap"
}

@test "REQ-481: validate-config.sh rejects a test name that references a requirement without a leading 'REQ-NNN:'" {
  cd "$REPO_ROOT" || exit 1
  local fixture_dir; fixture_dir="$(mktemp -d)"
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

  REQ_BATS_DIR="$fixture_dir" run bash scripts/validate-config.sh

  [ "$status" -ne 0 ]
  grep -qF 'REQ-1(a): a nonconforming name' <<<"$output"
  grep -qi "does not lead with 'REQ-NNN:'" <<<"$output"

  rm -rf "$fixture_dir"
}

@test "REQ-481: validate-config.sh accepts a conforming 'REQ-NNN: ...' test name" {
  cd "$REPO_ROOT" || exit 1
  local fixture_dir; fixture_dir="$(mktemp -d)"
  local at="@"
  {
    echo '#!/usr/bin/env bats'
    echo "${at}test \"REQ-1: (a) a conforming name\" {"
    echo "  true"
    echo "}"
  } >"$fixture_dir/good.bats"

  REQ_BATS_DIR="$fixture_dir" run bash scripts/validate-config.sh

  [ "$status" -eq 0 ]

  rm -rf "$fixture_dir"
}

# --- skill dispatch-table validation (AB#501) -------------------------------
#
# validate-config.sh discovers every home/skills/*/references/dispatch.md by
# find (not a hardcoded list) and checks that the leading
# "| Classification | Agent(s) |" table routes only to agents that exist under
# home/agents/. A second table with a different header — the drain skill's own
# TODO-Phase-5 roster-merge mapping, which by definition names future agents
# not yet on disk — sits below the first and must NOT be resolved.
@test "REQ-481: validate-config.sh fails when a skill's dispatch table routes to an agent that does not exist" {
  setup_v2_fixture
  local dispatch_md="$V2_REPO/home/skills/drain/references/dispatch.md"
  sed -i.bak 's/| feature | feature-builder, test-writer | Always.*/| feature | ghost-writer, test-writer | Always -- new behavior needs proving tests. |/' "$dispatch_md"

  run bash "$V2_REPO/scripts/validate-config.sh"

  [ "$status" -ne 0 ]
  grep -qF "dispatch tables route to 'ghost-writer', which has no file under home/agents/" <<<"$output"
}

@test "REQ-481: validate-config.sh does not resolve the drain skill's TODO-Phase-5 table naming future agents" {
  cd "$REPO_ROOT" || exit 1
  run bash scripts/validate-config.sh

  [ "$status" -eq 0 ]
  ! grep -qF "dispatch tables route to 'implementer'" <<<"$output"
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

  run bash "$V2_REPO/scripts/validate-config.sh"

  [ "$status" -ne 0 ]
  grep -qF "has no parsable dispatch table" <<<"$output"
}

# The allowlist is optional, but a malformed one degrades OPEN in the consumer
# (`.verify_allowlist[]? | select(type=="string")` just yields fewer prefixes),
# so the shape is checked here or nowhere.
@test "REQ-481: validate-config.sh fails when gate.json verify_allowlist is not an array of strings" {
  setup_v2_fixture
  local gate="$V2_REPO/.claude/gate.json"
  jq '.verify_allowlist = "bats"' "$gate" >"$gate.tmp" && mv "$gate.tmp" "$gate"

  run bash "$V2_REPO/scripts/validate-config.sh"

  [ "$status" -ne 0 ]
  grep -qF "'verify_allowlist' must be a non-empty array of non-empty strings" <<<"$output"
}

@test "REQ-481: an absent verify_allowlist is valid (headless drains simply block every item)" {
  setup_v2_fixture
  local gate="$V2_REPO/.claude/gate.json"
  jq 'del(.verify_allowlist)' "$gate" >"$gate.tmp" && mv "$gate.tmp" "$gate"

  run bash "$V2_REPO/scripts/validate-config.sh"

  [ "$status" -eq 0 ]
}

# A protected-path list that does not protect itself is advisory: one ungated
# commit emptying it disarms every other entry, and the drain's security trigger
# would then report "nothing protected" about that very diff.
@test "REQ-481: validate-config.sh fails when gate.json does not protect itself" {
  setup_v2_fixture
  local gate="$V2_REPO/.claude/gate.json"
  jq '.protected = (.protected - [".claude/gate.json"])' "$gate" >"$gate.tmp" && mv "$gate.tmp" "$gate"

  run bash "$V2_REPO/scripts/validate-config.sh"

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
