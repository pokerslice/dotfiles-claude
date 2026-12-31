#!/usr/bin/env bats
# @verifies REQ-477
# REQ-477 — "Installation is idempotent and self-verifying"
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
load '../lib/fixture-repo'

# AB#1037: the harness in effect is a published RELEASE (REQ-1029), so
# installing means `install.sh --release $REL`, run from a throwaway clone
# (never the live checkout) whose bare origin carries the tag. The clone has
# the working tree's install.sh laid over it, so a fix in progress reads as
# green and a regression as red, as it did when this ran the live checkout.
REL=v9.9.9
fx_git() {
  git -c core.hooksPath=/dev/null -c commit.gpgsign=false -c tag.gpgsign=false \
      -c user.name=fixture -c user.email=fixture@example.invalid "$@"
}
setup_file() {
  fixture_repo_build_template "$REPO_ROOT" "${BATS_FILE_TMPDIR}/template" \
    "scripts/install.sh" "home/hooks/lib.sh"
  fx_git -C "${BATS_FILE_TMPDIR}/template" checkout -q -B main
  fx_git -C "${BATS_FILE_TMPDIR}/template" add -A
  fx_git -C "${BATS_FILE_TMPDIR}/template" commit -q --allow-empty -m "fixture release"
  fx_git -C "${BATS_FILE_TMPDIR}/template" tag "$REL"
}

setup() {
  FAKE_HOME="$(mktemp -d "${TMPDIR:-/tmp}/req-477-fake-home.XXXXXX")"; FAKE_HOME="$(cd -P "$FAKE_HOME" && pwd)"
  export HOME="$FAKE_HOME"
  fixture_installer_env
  SCRATCH_PARENT="$(mktemp -d "${TMPDIR:-/tmp}/req-477-scratch-parent.XXXXXX")"; SCRATCH_PARENT="$(cd -P "$SCRATCH_PARENT" && pwd)"
  SCRATCH_REPO="$SCRATCH_PARENT/repo"
  fixture_repo_copy "${BATS_FILE_TMPDIR}/template" "$SCRATCH_REPO"
  fixture_bare_clone "${BATS_FILE_TMPDIR}/template" "$SCRATCH_PARENT/origin.git" fx_git
  fx_git -C "$SCRATCH_REPO" remote set-url origin "$SCRATCH_PARENT/origin.git"
  fixture_pin_origin "$CLAUDE_HARNESS_STORE" "$SCRATCH_PARENT/origin.git"
}

teardown() {
  [ -n "${FAKE_HOME:-}" ] && fixture_rm_rf "$FAKE_HOME"
  [ -n "${SCRATCH_PARENT:-}" ] && rm -rf "$SCRATCH_PARENT"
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
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  before_tree="$(snapshot "$FAKE_HOME/.claude")"
  before_settings="$(cat "$FAKE_HOME/.claude/settings.json")"

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]

  after_tree="$(snapshot "$FAKE_HOME/.claude")"
  after_settings="$(cat "$FAKE_HOME/.claude/settings.json")"

  [ "$before_tree" = "$after_tree" ]
  [ "$before_settings" = "$after_settings" ]

  run bash -c 'compgen -G "'"$FAKE_HOME"'/.claude/*.pre-install.*"'
  [ "$status" -ne 0 ]

  run bash "$SCRATCH_REPO/scripts/install.sh" --check
  [ "$status" -eq 0 ]
}

@test "REQ-477: --dry-run against a never-installed HOME changes nothing (repo and fake HOME both untouched)" {
  # never installed: no store, and so no pinned origin either (AB#1072)
  rm -rf "$CLAUDE_HARNESS_STORE"
  before_repo="$(cd "$SCRATCH_REPO" && git status --porcelain=v1 --ignored=matching --untracked-files=normal | sort)"
  before_home="$(snapshot "$FAKE_HOME")"

  run bash "$SCRATCH_REPO/scripts/install.sh" --dry-run --no-mcp --release "$REL"
  [ "$status" -eq 0 ]
  grep -qF "dry run — nothing was changed." <<<"$output"
  # the report describes the changes an install would make
  local change
  for change in "create the release store $CLAUDE_HARNESS_STORE" \
                "into $CLAUDE_HARNESS_STORE/releases/$REL" \
                "point $CLAUDE_HARNESS_STORE/current at releases/$REL" \
                "write $FAKE_HOME/.claude/settings.json" \
                "link $FAKE_HOME/.claude/hooks → $CLAUDE_HARNESS_STORE/current/home/hooks" \
                "link $FAKE_HOME/.claude/CLAUDE.md → $CLAUDE_HARNESS_STORE/current/home/CLAUDE.md"; do
    grep -F "  →   " <<<"$output" | grep -qF "$change" || { echo "not reported: $change: $output" >&2; return 1; }
  done
  [ ! -e "$CLAUDE_HARNESS_STORE" ]
  [ ! -e "$FAKE_HOME/.claude" ]

  after_repo="$(cd "$SCRATCH_REPO" && git status --porcelain=v1 --ignored=matching --untracked-files=normal | sort)"
  after_home="$(snapshot "$FAKE_HOME")"

  [ "$before_repo" = "$after_repo" ]
  [ "$before_home" = "$after_home" ]
}

@test "REQ-477: --dry-run against an already-installed HOME changes nothing" {
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null

  before_repo="$(cd "$SCRATCH_REPO" && git status --porcelain=v1 --ignored=matching --untracked-files=normal | sort)"
  before_home="$(snapshot "$FAKE_HOME")"

  run bash "$SCRATCH_REPO/scripts/install.sh" --dry-run --no-mcp --release "$REL"
  [ "$status" -eq 0 ]
  grep -qF "dry run — nothing was changed." <<<"$output"

  after_repo="$(cd "$SCRATCH_REPO" && git status --porcelain=v1 --ignored=matching --untracked-files=normal | sort)"
  after_home="$(snapshot "$FAKE_HOME")"

  [ "$before_repo" = "$after_repo" ]
  [ "$before_home" = "$after_home" ]
}
