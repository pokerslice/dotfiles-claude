#!/usr/bin/env bash
# validate-config.sh — lint the shareable config so a release can't ship broken files.
#   1. every *.json example parses as JSON
#   2. every agent definition has YAML frontmatter with at least name + description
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
  if [ "$ferr" -eq 0 ]; then
    echo "ok:   $f"
  else
    fail=1
  fi
done < <(find agents -name '*.md' -print0)

exit "$fail"
