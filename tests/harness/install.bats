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

  # machine-local key comes from the overlay…
  run jq -e '.model' "$settings"
  [ "$status" -eq 0 ]

  # …and the shared guardrails come from the base. `.permissions` alone was a
  # vacuous assertion: an empty deny/ask would satisfy it. Check the actual
  # content the base ships, so gutted permissions fail here.
  run jq -e --slurpfile b "${REPO_ROOT}/home/settings.base.json" \
    '((($b[0].permissions.ask  // []) - (.permissions.ask  // [])) | length == 0)
     and ((($b[0].permissions.deny // []) - (.permissions.deny // [])) | length == 0)
     and (.hooks.PreToolUse == $b[0].hooks.PreToolUse)' "$settings"
  [ "$status" -eq 0 ]

  # and the base genuinely asserts something, so the above cannot pass trivially
  run jq -e '(.permissions.ask | length) > 0 and (.permissions.deny | length) > 0
             and (.hooks.PreToolUse | length) > 0' "${REPO_ROOT}/home/settings.base.json"
  [ "$status" -eq 0 ]

  # the overlay-only keys must not exist in the tracked base
  run jq -e 'has("model") or has("effortLevel") or has("tui")' "${REPO_ROOT}/home/settings.base.json"
  [ "$status" -ne 0 ]
}

@test "the transitional root settings.json is a real file identical to home/settings.base.json" {
  # NOT a symlink: until install.sh has run, ~/.claude is still the whole-repo
  # symlink, so Claude Code writing settings.json would follow the link and
  # rewrite the TRACKED base — which the next `git add -A` would commit.
  [ ! -L "${REPO_ROOT}/settings.json" ]
  [ -f "${REPO_ROOT}/settings.json" ]
  cmp "${REPO_ROOT}/settings.json" "${REPO_ROOT}/home/settings.base.json"
}

@test "install.sh --dry-run is pure even without --no-mcp" {
  # Dry-run must not read secrets or touch the MCP registry. Previously it
  # sourced secrets.env before checking the mode, so a config file became an
  # execution sink on a supposedly read-only run.
  run bash "${REPO_ROOT}/scripts/install.sh" --dry-run
  [ "$status" -eq 0 ]
  [ ! -e "$FAKE_HOME/.claude" ]
}

@test "install.sh never executes the contents of secrets.env" {
  # `. secrets.env` runs the file. Parse it instead: a command substitution in
  # a value must be inert text, never executed.
  bash "${REPO_ROOT}/scripts/install.sh" --no-mcp >/dev/null
  canary="$FAKE_HOME/pwned"
  cat >"$FAKE_HOME/.claude/secrets.env" <<EOF
# a comment
AZURE_DEVOPS_ORG_URL=https://dev.azure.com/example
AZURE_DEVOPS_PAT=\$(touch "$canary")
EOF
  chmod 600 "$FAKE_HOME/.claude/secrets.env"

  run bash "${REPO_ROOT}/scripts/install.sh"
  [ "$status" -eq 0 ]
  [ ! -e "$canary" ]
}

@test "install.sh reads secrets.env values without expansion or quote artifacts" {
  # Exercise the parser directly: quoting, comments, blank lines, 'export',
  # and last-assignment-wins must all behave, with no shell expansion.
  bash "${REPO_ROOT}/scripts/install.sh" --no-mcp >/dev/null
  cat >"$FAKE_HOME/.claude/secrets.env" <<'EOF'

# leading comment
export AZURE_DEVOPS_ORG_URL="https://dev.azure.com/quoted"
AZURE_DEVOPS_DEFAULT_PROJECT='SingleQuoted'
AZURE_DEVOPS_PAT=first
AZURE_DEVOPS_PAT=$HOME-not-expanded
EOF
  chmod 600 "$FAKE_HOME/.claude/secrets.env"

  # install.sh only runs its main block when executed, so it can be sourced here
  # to exercise the parser directly.
  run bash -c "source '${REPO_ROOT}/scripts/install.sh'
               read_env_value '$FAKE_HOME/.claude/secrets.env' AZURE_DEVOPS_ORG_URL
               echo
               read_env_value '$FAKE_HOME/.claude/secrets.env' AZURE_DEVOPS_DEFAULT_PROJECT
               echo
               read_env_value '$FAKE_HOME/.claude/secrets.env' AZURE_DEVOPS_PAT"
  [ "${lines[0]}" = "https://dev.azure.com/quoted" ]
  [ "${lines[1]}" = "SingleQuoted" ]
  [ "${lines[2]}" = '$HOME-not-expanded' ]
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

@test "install.sh registers the MCP server without writing the PAT into the config" {
  command -v claude >/dev/null 2>&1 || skip "claude CLI not on PATH"
  bash "${REPO_ROOT}/scripts/install.sh" --no-mcp >/dev/null

  secret='SUPERSECRET-PAT-VALUE-do-not-store'
  cat >"$FAKE_HOME/.claude/secrets.env" <<EOF2
AZURE_DEVOPS_ORG_URL=https://dev.azure.com/example
AZURE_DEVOPS_DEFAULT_PROJECT=Example
AZURE_DEVOPS_PAT=$secret
EOF2
  chmod 600 "$FAKE_HOME/.claude/secrets.env"

  run bash "${REPO_ROOT}/scripts/install.sh"
  [ "$status" -eq 0 ]

  # registered at all…
  run jq -e '.mcpServers."azure-devops"' "$FAKE_HOME/.claude.json"
  [ "$status" -eq 0 ]
  # …by reference, never by value
  run jq -r '.mcpServers."azure-devops".env.AZURE_DEVOPS_PAT' "$FAKE_HOME/.claude.json"
  [ "$output" = '${AZURE_DEVOPS_PAT}' ]
  # the secret appears nowhere in the written config
  ! grep -qF "$secret" "$FAKE_HOME/.claude.json"
  # and the package is version-pinned rather than floating on latest
  run jq -r '.mcpServers."azure-devops".args | join(" ")' "$FAKE_HOME/.claude.json"
  grep -qE '@[0-9]+\.[0-9]+\.[0-9]+' <<<"$output"
}
