#!/opt/homebrew/bin/bash
# Weekly maintenance: delete local branches whose upstream is gone (i.e. the
# remote branch was deleted — with delete_branch_on_merge=true, that means the
# PR was merged). Keeps the local branch list down to main + active work.
# Recovery: deleted branches remain in reflog for ~90 days; nothing pushed is lost.
# Scheduled via ~/Library/LaunchAgents/com.kjelldev.branch-prune.plist
set -euo pipefail
export PATH="/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin"

REPO="/Users/kjelltillstrand/IdeaProjects/turrar"
cd "$REPO" || { echo "repo not found: $REPO"; exit 1; }

echo "==== $(date '+%Y-%m-%d %H:%M:%S') branch prune in $REPO ===="
git fetch --prune --quiet

CUR="$(git rev-parse --abbrev-ref HEAD)"
deleted=0
# for-each-ref avoids the '*' current-branch marker that `git branch -vv` prints.
while read -r br; do
  [ -z "$br" ] && continue
  [ "$br" = "main" ] && continue      # never touch main
  [ "$br" = "$CUR" ] && continue      # never touch the checked-out branch
  if git branch -D "$br" >/dev/null 2>&1; then
    echo "  deleted $br"
    deleted=$((deleted + 1))
  fi
done < <(git for-each-ref --format='%(refname:short) %(upstream:track)' refs/heads | awk '$2=="[gone]"{print $1}')

echo "  deleted $deleted orphan branch(es); $(git branch | wc -l | tr -d ' ') local branch(es) remain"
