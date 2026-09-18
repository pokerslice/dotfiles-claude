# shellcheck shell=bash
# Claude Code dotfiles auto-sync
#
# DEPRECATED — do NOT source this. Auto-committing the whole ~/.claude tree is how
# runtime state (sessions, telemetry, caches) leaked toward the shared repo. Sync is
# now plain 'git pull' plus 'bash scripts/install.sh' when the projection map changes.
# Remove the 'source .../shell-sync.sh' line from your shell rc. Deleted next phase.
echo "⚠ shell-sync.sh is DEPRECATED — remove it from your shell rc; use 'git pull' + 'bash scripts/install.sh'." >&2

# Wraps the `claude` command to auto-pull on start and auto-push on exit
claude() {
  local CLAUDE_DIR="$HOME/.claude"

  # Pull latest config before starting
  if [ -d "$CLAUDE_DIR/.git" ] || [ -L "$CLAUDE_DIR" ]; then
    local REAL_DIR
    REAL_DIR="$(realpath "$CLAUDE_DIR" 2>/dev/null || readlink -f "$CLAUDE_DIR")"
    if [ -d "$REAL_DIR/.git" ]; then
      echo "[dotfiles-claude] Pulling latest config..."
      git -C "$REAL_DIR" pull --quiet --rebase 2>/dev/null || true
    fi
  fi

  # Run claude with all original arguments
  command claude "$@"

  # Push any config changes made during the session
  local REAL_DIR
  REAL_DIR="$(realpath "$CLAUDE_DIR" 2>/dev/null || readlink -f "$CLAUDE_DIR")"
  if [ -d "$REAL_DIR/.git" ]; then
    if ! git -C "$REAL_DIR" diff --quiet || ! git -C "$REAL_DIR" diff --staged --quiet; then
      echo "[dotfiles-claude] Saving config changes..."
      git -C "$REAL_DIR" add -A
      git -C "$REAL_DIR" commit -m "chore: auto-sync $(date '+%Y-%m-%d %H:%M')" --quiet
      git -C "$REAL_DIR" push --quiet 2>/dev/null || echo "[dotfiles-claude] Push failed (offline?), changes committed locally"
    fi
  fi
}
