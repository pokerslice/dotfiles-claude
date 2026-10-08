#!/usr/bin/env bats
#
# @verifies REQ-383
# REQ-383 — "Zero Trust R7 — supply-chain integrity (Story 417, Epic 376)"
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: .github/workflows/*.yml (pinned deps), docs/security.md, scorecard workflow

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
WORKFLOWS="${REPO_ROOT}/.github/workflows"

@test "REQ-383: no workflow clones bats-core unpinned (all must have --branch or tag)" {
  # Find all bats-core clone commands and verify they are pinned
  unpinned=$(grep -rh 'git clone.*bats-core\.git' "$WORKFLOWS" | grep -v -- '--branch' || true)
  [ -z "$unpinned" ]
  # AB#661: EVERY bats-core source reference (repo URL or .git clone source) in
  # any workflow is the single-source pinned clone (tag derived from
  # lint-shell.sh, cloned into $dest) — the count of such lines equals the count
  # of that exact line…
  local refs pinned
  refs=$(grep -rhE --include='*.yml' --include='*.yaml' 'github\.com/bats-core|bats-core\.git' "$WORKFLOWS" | wc -l | tr -d ' ')
  pinned=$(grep -rhF --include='*.yml' --include='*.yaml' \
    'git clone --depth 1 --branch "v${batsv}" https://github.com/bats-core/bats-core.git "$dest"' "$WORKFLOWS" | wc -l | tr -d ' ')
  [ "$refs" -gt 0 ]
  [ "$refs" -eq "$pinned" ]
  # …and no other bats install source exists (package manager or action).
  # DEFERRED: AB#732 — regex misses 'bats-core' package names and matches 'pipefail'.
  [ -z "$(grep -rhiE --include='*.yml' --include='*.yaml' \
    '(apt(-get)?|brew|npm|npx|pip|yarn|gem)[^#]*[^a-z-]bats([^a-z-]|$)|uses:[^#]*bats' "$WORKFLOWS" || true)" ]
}

# AB#661: the bats pin moved to ONE source, scripts/lint-shell.sh, which both
# workflows read back -- so the pinned tag is no longer a literal in the YAML.
# The two tests below still prove "clones bats-core with a pinned tag", now in
# that single-source form: (a) the pin is a literal vX.Y.Z-shaped version plus a
# full commit SHA in lint-shell.sh, (b) the workflow derives the tag from it and
# clones exactly `--branch "v${batsv}"`, (c) the workflow verifies the cloned
# commit against the pinned SHA.
LINT_SHELL="${REPO_ROOT}/scripts/lint-shell.sh"

_assert_single_source_bats_pin() {
  local wf="$1"
  # (a) the single source declares a literal version and a 40-hex commit SHA
  grep -qE '^BATS_PINNED="[0-9]+\.[0-9]+\.[0-9]+"$' "$LINT_SHELL"
  grep -qE '^BATS_PINNED_SHA="[0-9a-f]{40}"$' "$LINT_SHELL"
  # (b) the workflow reads the version from it and clones the derived tag
  grep -qF "batsv=\"\$(sed -n 's/^BATS_PINNED=\"\\(.*\\)\"/\\1/p' scripts/lint-shell.sh)\"" "$wf"
  grep -qE 'git clone --depth 1 --branch "v\$\{batsv\}" https://github.com/bats-core/bats-core\.git' "$wf"
  # (c) the workflow reads the SHA from it and refuses a clone whose HEAD differs
  grep -qF "batssha=\"\$(sed -n 's/^BATS_PINNED_SHA=\"\\(.*\\)\"/\\1/p' scripts/lint-shell.sh)\"" "$wf"
  grep -qF 'got="$(git -C "$dest" rev-parse HEAD)"' "$wf"
  grep -qF 'if [ "$got" != "$batssha" ]; then' "$wf"
}

@test "REQ-383: ci.yml clones bats-core with pinned tag" {
  _assert_single_source_bats_pin "$WORKFLOWS/ci.yml"
}

@test "REQ-383: release.yml clones bats-core with pinned tag" {
  _assert_single_source_bats_pin "$WORKFLOWS/release.yml"
}

@test "REQ-383: scorecard.yml exists" {
  [ -f "$WORKFLOWS/scorecard.yml" ]
}

@test "REQ-383: scorecard.yml is valid YAML" {
  ruby -ryaml -e "YAML.load_file('$WORKFLOWS/scorecard.yml')"
}

@test "REQ-383: scorecard.yml is scheduled (has cron trigger)" {
  grep -qE '^\s+- cron:' "$WORKFLOWS/scorecard.yml"
}

@test "REQ-383: scorecard.yml uses ossf/scorecard-action" {
  grep -qE 'uses: ossf/scorecard-action@v' "$WORKFLOWS/scorecard.yml"
}

@test "REQ-383: docs/security.md exists" {
  [ -f "$REPO_ROOT/docs/security.md" ]
}

@test "REQ-383: security.md documents dependency pinning policy" {
  grep -qE '(pin|pinning|pinned).*(tag|SHA|version)' "$REPO_ROOT/docs/security.md"
}

@test "REQ-383: security.md documents OpenSSF Scorecard" {
  grep -qE 'Scorecard' "$REPO_ROOT/docs/security.md"
}

@test "REQ-383: security.md documents AI-BOM concept" {
  grep -qE 'AI-BOM' "$REPO_ROOT/docs/security.md"
}

@test "REQ-383: security.md documents MCP verification" {
  grep -qE 'MCP.*(verif|provenance|self-host)' "$REPO_ROOT/docs/security.md"
}
