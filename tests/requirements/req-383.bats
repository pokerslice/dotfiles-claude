#!/usr/bin/env bats
#
# @verifies REQ-383
# REQ-383 — "Zero Trust R7 — supply-chain integrity (Story 417, Epic 376)"
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: .github/workflows/*.yml (pinned deps), docs/usage/supply-chain.md, scorecard workflow

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
WORKFLOWS="${REPO_ROOT}/.github/workflows"

@test "REQ-383: no workflow clones bats-core unpinned (all must have --branch or tag)" {
  # Find all bats-core clone commands and verify they are pinned
  unpinned=$(grep -rh 'git clone.*bats-core\.git' "$WORKFLOWS" | grep -v -- '--branch' || true)
  [ -z "$unpinned" ]
}

@test "REQ-383: ci.yml clones bats-core with pinned tag" {
  grep -qE 'git clone --depth 1 --branch v[0-9]+\.[0-9]+\.[0-9]+ https://github.com/bats-core/bats-core\.git' \
    "$WORKFLOWS/ci.yml"
}

@test "REQ-383: release.yml clones bats-core with pinned tag" {
  grep -qE 'git clone --depth 1 --branch v[0-9]+\.[0-9]+\.[0-9]+ https://github.com/bats-core/bats-core\.git' \
    "$WORKFLOWS/release.yml"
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

@test "REQ-383: docs/usage/supply-chain.md exists" {
  [ -f "$REPO_ROOT/docs/usage/supply-chain.md" ]
}

@test "REQ-383: supply-chain.md documents dependency pinning policy" {
  grep -qE '(pin|pinning|pinned).*(tag|SHA|version)' "$REPO_ROOT/docs/usage/supply-chain.md"
}

@test "REQ-383: supply-chain.md documents OpenSSF Scorecard" {
  grep -qE 'Scorecard' "$REPO_ROOT/docs/usage/supply-chain.md"
}

@test "REQ-383: supply-chain.md documents AI-BOM concept" {
  grep -qE 'AI-BOM' "$REPO_ROOT/docs/usage/supply-chain.md"
}

@test "REQ-383: supply-chain.md documents MCP verification" {
  grep -qE 'MCP.*(verif|provenance|self-host)' "$REPO_ROOT/docs/usage/supply-chain.md"
}
