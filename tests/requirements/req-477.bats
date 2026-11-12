#!/usr/bin/env bats
# @verifies REQ-477
# REQ-477 — "Installation is idempotent and self-verifying"
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

setup() {
  FAKE_HOME="$(mktemp -d "${TMPDIR:-/tmp}/req-477-fake-home.XXXXXX")"; FAKE_HOME="$(cd -P "$FAKE_HOME" && pwd)"
  export HOME="$FAKE_HOME"
}

teardown() {
  [ -n "${FAKE_HOME:-}" ] && rm -rf "$FAKE_HOME"
  true
}

# A byte-level snapshot of a directory tree: file listing plus a checksum of
# every regular file's contents, so a rename, a permission change, or a
# single flipped byte inside an existing file are all caught — "find | sort"
# alone would miss the latter two.
snapshot() {
  local dir="$1"
  ( cd "$dir" && find . | sort && find . -type f -exec cksum {} \; | sort )
}

@test "REQ-477: a second install run is byte-identical and creates no backup files" {
  bash "${REPO_ROOT}/scripts/install.sh" --no-mcp >/dev/null
  before_tree="$(snapshot "$FAKE_HOME/.claude")"
  before_settings="$(cat "$FAKE_HOME/.claude/settings.json")"

  run bash "${REPO_ROOT}/scripts/install.sh" --no-mcp
  [ "$status" -eq 0 ]

  after_tree="$(snapshot "$FAKE_HOME/.claude")"
  after_settings="$(cat "$FAKE_HOME/.claude/settings.json")"

  [ "$before_tree" = "$after_tree" ]
  [ "$before_settings" = "$after_settings" ]

  run bash -c 'compgen -G "'"$FAKE_HOME"'/.claude/*.pre-install.*"'
  [ "$status" -ne 0 ]

  run bash "${REPO_ROOT}/scripts/install.sh" --check
  [ "$status" -eq 0 ]
}

@test "REQ-477: --dry-run against a never-installed HOME changes nothing (repo and fake HOME both untouched)" {
  before_repo="$(cd "$REPO_ROOT" && git status --porcelain=v1 --ignored=matching --untracked-files=normal | sort)"
  before_home="$(snapshot "$FAKE_HOME")"

  run bash "${REPO_ROOT}/scripts/install.sh" --dry-run --no-mcp
  [ "$status" -eq 0 ]
  grep -qF "dry run — nothing was changed." <<<"$output"
  [ ! -e "$FAKE_HOME/.claude" ]

  after_repo="$(cd "$REPO_ROOT" && git status --porcelain=v1 --ignored=matching --untracked-files=normal | sort)"
  after_home="$(snapshot "$FAKE_HOME")"

  [ "$before_repo" = "$after_repo" ]
  [ "$before_home" = "$after_home" ]
}

@test "REQ-477: --dry-run against an already-installed HOME changes nothing" {
  bash "${REPO_ROOT}/scripts/install.sh" --no-mcp >/dev/null

  before_repo="$(cd "$REPO_ROOT" && git status --porcelain=v1 --ignored=matching --untracked-files=normal | sort)"
  before_home="$(snapshot "$FAKE_HOME")"

  run bash "${REPO_ROOT}/scripts/install.sh" --dry-run --no-mcp
  [ "$status" -eq 0 ]
  grep -qF "dry run — nothing was changed." <<<"$output"

  after_repo="$(cd "$REPO_ROOT" && git status --porcelain=v1 --ignored=matching --untracked-files=normal | sort)"
  after_home="$(snapshot "$FAKE_HOME")"

  [ "$before_repo" = "$after_repo" ]
  [ "$before_home" = "$after_home" ]
}
