#!/usr/bin/env bash
# next-version.sh — compute the next SemVer tag from conventional commits.
#
# Looks at commits since the latest vX.Y.Z tag (or all history if none) and prints
# the next version to stdout:
#   - a breaking change ("type!:" subject or "BREAKING CHANGE" in body) -> major
#   - feat:                                                             -> minor
#   - fix: / perf:                                                      -> patch
#   - nothing releasable                                                -> "none"
# The first ever release is pinned to v0.1.0 (stay in 0.x until a human tags v1).
#
# Used by .github/workflows/release.yml. Pure git + bash, no external deps.
set -euo pipefail

latest="$(git tag -l 'v*' --sort=-v:refname | head -n1)"

if [ -z "$latest" ]; then
  range=""            # no tags yet: consider all history
else
  range="${latest}..HEAD"
fi

# shellcheck disable=SC2086  # $range is intentionally word-split (empty = all history)
commits="$(git log --format='%s%n%b' $range)"

bump="none"
if grep -qE '^[a-zA-Z]+(\([^)]+\))?!:' <<<"$commits" || grep -q 'BREAKING CHANGE' <<<"$commits"; then
  bump="major"
elif grep -qE '^feat(\([^)]+\))?:' <<<"$commits"; then
  bump="minor"
elif grep -qE '^(fix|perf)(\([^)]+\))?:' <<<"$commits"; then
  bump="patch"
fi

if [ "$bump" = "none" ]; then
  echo "none"
  exit 0
fi

# First release: pin to 0.1.0 regardless of bump level.
if [ -z "$latest" ]; then
  echo "v0.1.0"
  exit 0
fi

IFS='.' read -r major minor patch <<<"${latest#v}"
case "$bump" in
  major) major=$((major + 1)); minor=0; patch=0 ;;
  minor) minor=$((minor + 1)); patch=0 ;;
  patch) patch=$((patch + 1)) ;;
esac

echo "v${major}.${minor}.${patch}"
