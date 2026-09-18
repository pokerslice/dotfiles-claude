#!/bin/bash
# setup.sh — wire dotfiles-claude to ~/.claude
# Run once on a new machine: bash setup.sh

set -e

# DEPRECATED — superseded by scripts/install.sh. This script makes ~/.claude a
# symlink to the repo, which is precisely the source/runtime coupling the new
# install removes. Kept only until every machine has migrated; deleted next phase.
echo "⚠ setup.sh is DEPRECATED — run 'bash scripts/install.sh' instead." >&2
echo "  install.sh projects home/ into a real ~/.claude and keeps runtime state out of git." >&2
echo "" >&2

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLAUDE_DIR="$HOME/.claude"

echo "dotfiles-claude setup"
echo "Repo: $REPO_DIR"
echo ""

# ── Backup existing ~/.claude if it's not already a symlink ──────────────────
if [ -d "$CLAUDE_DIR" ] && [ ! -L "$CLAUDE_DIR" ]; then
  BACKUP="$HOME/.claude.backup.$(date +%Y%m%d%H%M%S)"
  echo "Backing up existing ~/.claude to $BACKUP"
  mv "$CLAUDE_DIR" "$BACKUP"
fi

# ── Create symlink ────────────────────────────────────────────────────────────
if [ ! -L "$CLAUDE_DIR" ]; then
  ln -s "$REPO_DIR" "$CLAUDE_DIR"
  echo "✓ Linked $CLAUDE_DIR → $REPO_DIR"
else
  echo "✓ Symlink already exists: $CLAUDE_DIR"
fi

# ── Set up settings.json from example if not present ─────────────────────────
if [ ! -f "$REPO_DIR/settings.json" ]; then
  cp "$REPO_DIR/settings.example.json" "$REPO_DIR/settings.json"
  echo "✓ Created settings.json from example"
else
  echo "✓ settings.json already exists (not overwritten)"
fi

# ── Set up secrets.env from example if not present ───────────────────────────
SECRETS="$REPO_DIR/secrets.env"
if [ ! -f "$SECRETS" ]; then
  cp "$REPO_DIR/secrets.env.example" "$SECRETS"
  chmod 600 "$SECRETS"
  echo "✓ Created secrets.env from example (chmod 600)"
  echo ""
  echo "  Next: edit ~/.claude/secrets.env and fill in real values,"
  echo "  then re-run this script to register MCP servers."
  exit 0
else
  echo "✓ secrets.env already exists (not overwritten)"
fi

# ── Register MCP servers at user scope ───────────────────────────────────────
# User scope writes to ~/.claude.json (outside this repo) so it applies in
# every project on this machine, not just dotfiles-claude.
if ! command -v claude >/dev/null 2>&1; then
  echo "⚠ claude CLI not on PATH — skipping MCP registration."
  echo "  Install Claude Code, then re-run this script."
  exit 0
fi

set -a
# shellcheck disable=SC1090
. "$SECRETS"
set +a

register_azure_devops() {
  case "$AZURE_DEVOPS_PAT" in
    ""|YOUR-PAT-TOKEN-HERE)
      echo "⚠ AZURE_DEVOPS_PAT not set in secrets.env — skipping azure-devops MCP."
      return
      ;;
  esac
  # Idempotent: remove any existing user-scope registration, then add.
  claude mcp remove azure-devops --scope user >/dev/null 2>&1 || true
  claude mcp add azure-devops --scope user \
    -e "AZURE_DEVOPS_ORG_URL=$AZURE_DEVOPS_ORG_URL" \
    -e "AZURE_DEVOPS_PAT=$AZURE_DEVOPS_PAT" \
    -e "AZURE_DEVOPS_DEFAULT_PROJECT=$AZURE_DEVOPS_DEFAULT_PROJECT" \
    -- npx -y @tiberriver256/mcp-server-azure-devops >/dev/null
  echo "✓ Registered azure-devops MCP (user scope)"
}

register_figma() {
  # Uses Framelink's figma-developer-mcp (stdio, PAT-based) rather than the
  # official remote MCP at mcp.figma.com — the remote endpoint requires OAuth
  # and can't be bootstrapped non-interactively from this script.
  case "${FIGMA_PAT:-}" in
    ""|YOUR-FIGMA-PAT-HERE)
      return
      ;;
  esac
  claude mcp remove figma --scope user >/dev/null 2>&1 || true
  claude mcp add figma --scope user \
    -- npx -y figma-developer-mcp --figma-api-key="$FIGMA_PAT" --stdio >/dev/null
  echo "✓ Registered figma MCP (user scope, Framelink stdio)"
}

register_azure_devops
register_figma

# ── Set up projects index if not present ─────────────────────────────────────
INDEX="$HOME/projects/index.md"
if [ ! -f "$INDEX" ]; then
  mkdir -p "$HOME/projects"
  cp "$REPO_DIR/templates/projects-index.md" "$INDEX"
  echo "✓ Created ~/projects/index.md — edit this to register your repos"
fi

echo ""
echo "Setup complete. Start Claude Code in any project and the global"
echo "agents and CLAUDE.md will be available automatically."
echo ""
echo "To add a new project:"
echo "  cp ~/.claude/templates/project-claude.md <your-repo>/.claude/CLAUDE.md"
