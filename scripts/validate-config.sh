#!/usr/bin/env bash
# validate-config.sh — lint the shareable config so a release can't ship broken files.
#   1. every *.json example parses as JSON
#   2. every agent definition has YAML frontmatter with at least name + description
#   3. any model:/effort: value an agent declares is one the loader accepts
#   4. the README agent tree lists exactly the agents that exist on disk
# Exits non-zero (and lists each problem) if anything fails. Used by CI.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1
fail=0

echo "== JSON =="
for f in ./*.example.json; do
  if jq empty "$f" >/dev/null 2>&1; then
    echo "ok:   $f"
  else
    echo "FAIL: $f is not valid JSON"
    fail=1
  fi
done

echo "== Process profiles =="
# Validate default profile
f="scripts/boards/default-process.json"
if [ -f "$f" ]; then
  if jq empty "$f" >/dev/null 2>&1; then
    # Check required keys
    missing_keys=()
    for key in workItemTypes fields states readyTag; do
      if ! jq -e ".$key" "$f" >/dev/null 2>&1; then
        missing_keys+=("$key")
      fi
    done
    if [ ${#missing_keys[@]} -eq 0 ]; then
      echo "ok:   $f"
    else
      echo "FAIL: $f missing keys: ${missing_keys[*]}"
      fail=1
    fi
  else
    echo "FAIL: $f is not valid JSON"
    fail=1
  fi
else
  echo "FAIL: $f not found"
  fail=1
fi

# Validate repo-specific profile if present
if [ -f "board-process.json" ]; then
  f="board-process.json"
  if jq empty "$f" >/dev/null 2>&1; then
    # Check required keys
    missing_keys=()
    for key in workItemTypes fields states readyTag; do
      if ! jq -e ".$key" "$f" >/dev/null 2>&1; then
        missing_keys+=("$key")
      fi
    done
    if [ ${#missing_keys[@]} -eq 0 ]; then
      echo "ok:   $f"
    else
      echo "FAIL: $f missing keys: ${missing_keys[*]}"
      fail=1
    fi
  else
    echo "FAIL: $f is not valid JSON"
    fail=1
  fi
fi

echo "== Agent frontmatter =="
while IFS= read -r -d '' f; do
  ferr=0
  if [ "$(head -n1 "$f")" != "---" ]; then
    echo "FAIL: $f missing opening '---' frontmatter fence"
    ferr=1
  fi
  # frontmatter = lines between the first '---' and the next '---'
  fm="$(awk 'NR==1 && $0=="---"{infm=1; next} infm && /^---[[:space:]]*$/{exit} infm{print}' "$f")"
  for key in name description; do
    if ! grep -qE "^${key}:" <<<"$fm"; then
      echo "FAIL: $f frontmatter missing '${key}:'"
      ferr=1
    fi
  done
  # An invalid model:/effort: only WARNS in the loader and is then silently
  # dropped (the agent falls back to inherit), so a typo degrades review depth
  # with no visible error. Fail loudly here instead.
  model="$(grep -E '^model:' <<<"$fm" | head -n1 | cut -d: -f2- | tr -d ' ')"
  if [ -n "$model" ] && ! grep -qxE 'opus|sonnet|haiku|fable|inherit|claude-[a-z0-9-]+' <<<"$model"; then
    echo "FAIL: $f has unrecognised model '$model' (use an alias: opus|sonnet|haiku|fable, 'inherit', or a full claude-* id)"
    ferr=1
  fi
  effort="$(grep -E '^effort:' <<<"$fm" | head -n1 | cut -d: -f2- | tr -d ' ')"
  if [ -n "$effort" ] && ! grep -qxE 'low|medium|high|xhigh|max|[0-9]+' <<<"$effort"; then
    echo "FAIL: $f has invalid effort '$effort' (valid: low|medium|high|xhigh|max or an integer)"
    ferr=1
  fi
  if [ "$ferr" -eq 0 ]; then
    echo "ok:   $f"
  else
    fail=1
  fi
done < <(find agents -name '*.md' -print0)

# These agents are installed into EVERY project, so a bare "#1282" in an agent
# file is not merely unhelpful elsewhere — it silently resolves to a DIFFERENT
# issue in whatever repo the agent is running in. Portable instructions must not
# carry issue numbers from one project. Keep the lesson, drop the number (or
# fully qualify it as owner/repo#N); the project-specific incident log belongs in
# that project's own .claude/CLAUDE.md. Fenced code blocks are exempt so worked
# examples can still show "#123 Fix login timeout".
echo "== Portable agents: no project-specific issue refs =="
refs=0
while IFS= read -r -d '' f; do
  hits="$(awk 'BEGIN{fence=0} /^[[:space:]]*```/{fence=!fence; next} !fence && /(^|[^A-Za-z0-9_\/])#[0-9]{2,}/{print NR": "$0}' "$f")"
  if [ -n "$hits" ]; then
    while IFS= read -r h; do
      echo "FAIL: $f:$h"
    done <<<"$hits"
    refs=1
  fi
done < <(find agents templates -name '*.md' -print0)
if [ "$refs" -eq 0 ]; then
  echo "ok:   no bare issue refs in agents/ or templates/"
else
  echo "      ^ portable agent files must not cite another project's issue numbers."
  fail=1
fi

# The README agent tree drifts out of sync every time an agent is added — it has
# been hand-reconciled twice already. Make the drift a CI failure so the
# reconciliation stops depending on someone noticing.
echo "== README agent tree =="
readme_agents="$(sed -n '/^├── agents\//,/^└── templates/p' README.md \
  | grep -oE '[a-z-]+\.md' | sort -u)"
disk_agents="$(find agents -name '*.md' -exec basename {} \; | sort -u)"
if [ "$readme_agents" = "$disk_agents" ]; then
  echo "ok:   README lists all $(wc -l <<<"$disk_agents" | tr -d ' ') agents"
else
  while IFS= read -r a; do
    [ -n "$a" ] && echo "FAIL: agents/**/$a exists on disk but is missing from the README tree"
  done < <(comm -23 <(echo "$disk_agents") <(echo "$readme_agents"))
  while IFS= read -r a; do
    [ -n "$a" ] && echo "FAIL: README tree lists $a, which does not exist on disk"
  done < <(comm -13 <(echo "$disk_agents") <(echo "$readme_agents"))
  fail=1
fi

exit "$fail"
