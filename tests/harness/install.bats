#!/usr/bin/env bats
# Smoke coverage for scripts/install.sh — the minimum that must hold for the
# source/runtime split to be usable. Full coverage (de-symlink migration
# fixtures, --check failure modes, settings backup) is authored separately.
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

setup() {
  FAKE_HOME="$(mktemp -d)"
  export HOME="$FAKE_HOME"
}

teardown() {
  [ -n "${FAKE_HOME:-}" ] && rm -rf "$FAKE_HOME"
}

@test "install.sh --dry-run changes nothing" {
  run bash "${REPO_ROOT}/scripts/install.sh" --dry-run --no-mcp
  [ "$status" -eq 0 ]
  [ ! -e "$FAKE_HOME/.claude" ]
}

@test "install.sh projects home/ into a real ~/.claude directory" {
  run bash "${REPO_ROOT}/scripts/install.sh" --no-mcp
  [ "$status" -eq 0 ]
  [ -d "$FAKE_HOME/.claude" ]
  [ ! -L "$FAKE_HOME/.claude" ]
  [ -L "$FAKE_HOME/.claude/agents" ]
  [ -L "$FAKE_HOME/.claude/CLAUDE.md" ]
  [ -L "$FAKE_HOME/.claude/boards" ]
  [ -f "$FAKE_HOME/.claude/agents/orchestration/orchestrator.md" ]
}

@test "install.sh generates settings.json from base plus machine overlay" {
  run bash "${REPO_ROOT}/scripts/install.sh" --no-mcp
  [ "$status" -eq 0 ]
  settings="$FAKE_HOME/.claude/settings.json"
  [ -f "$settings" ]
  [ ! -L "$settings" ]
  run jq -e '.["_generated"]' "$settings"
  [ "$status" -eq 0 ]
  # machine-local key comes from the overlay, shared key from the base
  run jq -e '.model and .permissions' "$settings"
  [ "$status" -eq 0 ]
  # the overlay-only keys must not exist in the tracked base
  run jq -e 'has("model") or has("effortLevel") or has("tui")' "${REPO_ROOT}/home/settings.base.json"
  [ "$status" -ne 0 ]
}

@test "install.sh is idempotent and --check passes afterwards" {
  bash "${REPO_ROOT}/scripts/install.sh" --no-mcp >/dev/null
  before="$(cd "$FAKE_HOME/.claude" && find . | sort && cat settings.json)"
  run bash "${REPO_ROOT}/scripts/install.sh" --no-mcp
  [ "$status" -eq 0 ]
  after="$(cd "$FAKE_HOME/.claude" && find . | sort && cat settings.json)"
  [ "$before" = "$after" ]

  run bash "${REPO_ROOT}/scripts/install.sh" --check
  [ "$status" -eq 0 ]
}

@test "install.sh --check fails on an uninstalled HOME" {
  run bash "${REPO_ROOT}/scripts/install.sh" --check
  [ "$status" -ne 0 ]
}
