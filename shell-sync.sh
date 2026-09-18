# shellcheck shell=bash
# Claude Code dotfiles auto-sync — DEPRECATED, now a no-op.
#
# This used to define a claude() wrapper that pulled on start and, on exit,
# `git add -A && git commit && git push` of the whole ~/.claude tree. That is
# retired: it pushed straight to the default branch, bypassing the PR review
# this repo's governance requires, and it is how runtime state (sessions,
# telemetry, caches) came close to being published to the shared repo.
#
# Sourcing this file now does NOTHING — deliberately. A stale
# 'source .../shell-sync.sh' line left in a shell rc must degrade to a no-op
# rather than silently keeping the auto-push behaviour alive. The wrapper body
# is deleted rather than guarded so it cannot be resurrected by accident; git
# history has it if anyone needs to look.
#
# Sync is now: git pull, plus 'bash scripts/install.sh' when the projection map
# changed. Remove the source line from your shell rc. This file is deleted in
# the next phase.

echo "⚠ shell-sync.sh is DEPRECATED and now does nothing — remove it from your shell rc; use 'git pull' + 'bash scripts/install.sh'." >&2
