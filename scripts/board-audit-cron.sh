#!/usr/bin/env bash
# board-audit-cron.sh — launchd entrypoint for the daily board-hygiene audit.
#
# Runs the read-only, AAD-only board-audit.sh and tees the grouped report to a
# timestamped log, keeping the last 30 days. Auth is the runner's short-lived
# AAD token (`az`); no secrets/PAT are loaded here (zero-trust — see
# board-audit.sh). Scheduled by ~/Library/LaunchAgents/com.kjelldev.board-audit.plist.
# Read-only: this wrapper never mutates the board.
set -euo pipefail

REPO="/Users/kjelltillstrand/git/dotfiles-claude"

# launchd hands us a minimal PATH that omits Homebrew (az/jq/python3). board-audit.sh
# bootstraps its own PATH too, but set it here so date/find/mkdir below also resolve.
export PATH="/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"

LOG_DIR="${HOME}/Library/Logs/board-audit"
mkdir -p "$LOG_DIR"
LOG_FILE="${LOG_DIR}/audit-$(date +%Y%m%d-%H%M%S).log"

cd "$REPO"

# Run the audit; capture report + any stderr into the log.
rc=0
/opt/homebrew/bin/bash "${REPO}/scripts/board-audit.sh" >"$LOG_FILE" 2>&1 || rc=$?

# Prune logs older than 30 days.
find "$LOG_DIR" -name 'audit-*.log' -type f -mtime +30 -delete 2>/dev/null || true

# Echo the latest report to stdout too (visible in launchd stdout log).
cat "$LOG_FILE"
exit "$rc"
