#!/usr/bin/env bats
# @verifies REQ-474
# REQ-474 — "Harness source is projected into the agent runtime environment"
#
# Runs against a throwaway clone of this repo (never the live checkout) so
# fixtures that delete or replace a projection target can't touch anything
# real.
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
load '../lib/fixture-repo'

# AB#540: built once per file (see tests/lib/fixture-repo.bash) instead of
# git-cloning per test; the install.sh overlay still applies, so a
# working-tree fix reads as green and a working-tree regression as red.
setup_file() {
  fixture_repo_build_template "$REPO_ROOT" "${BATS_FILE_TMPDIR}/template" "scripts/install.sh"
}

setup() {
  # Canonicalise (cd -P): mktemp hands back a path under TMPDIR (or /tmp),
  # and on macOS both /var/folders/... and /tmp sit behind a symlink to
  # /private/..., which would otherwise make the foreign-symlink guard's own
  # `cd -P` resolution disagree with install.sh's plain `pwd` REPO_DIR even
  # when the symlink legitimately points at the repo.
  FAKE_HOME="$(mktemp -d "${TMPDIR:-/tmp}/req-474-fake-home.XXXXXX")"; FAKE_HOME="$(cd -P "$FAKE_HOME" && pwd)"
  export HOME="$FAKE_HOME"
  # AB#540/L1: a fresh, never-shared child name under a just-created mktemp
  # dir, not `mktemp -d` followed by `rmdir` — the latter has a TOCTOU window
  # between removing the directory and fixture_repo_copy recreating it where
  # something else could occupy the name first.
  SCRATCH_PARENT="$(mktemp -d "${TMPDIR:-/tmp}/req-474-scratch-parent.XXXXXX")"; SCRATCH_PARENT="$(cd -P "$SCRATCH_PARENT" && pwd)"
  SCRATCH_REPO="$SCRATCH_PARENT/repo"
  fixture_repo_copy "${BATS_FILE_TMPDIR}/template" "$SCRATCH_REPO"
}

teardown() {
  [ -n "${FAKE_HOME:-}" ] && rm -rf "$FAKE_HOME"
  [ -n "${SCRATCH_PARENT:-}" ] && rm -rf "$SCRATCH_PARENT"
  [ -n "${ELSEWHERE:-}" ] && rm -rf "$ELSEWHERE"
  true
}

@test "REQ-474: ~/.claude symlinked to a directory that is not this repo aborts installation and touches nothing" {
  ELSEWHERE="$(mktemp -d "${TMPDIR:-/tmp}/req-474-elsewhere.XXXXXX")"; ELSEWHERE="$(cd -P "$ELSEWHERE" && pwd)"
  printf 'pre-existing\n' >"$ELSEWHERE/marker.txt"
  ln -s "$ELSEWHERE" "$FAKE_HOME/.claude"

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp
  [ "$status" -ne 0 ]
  grep -qF "$ELSEWHERE" <<<"$output"
  grep -qF "$SCRATCH_REPO" <<<"$output"

  # nothing touched: still the same symlink, pointing at the same place, with
  # its contents untouched.
  [ -L "$FAKE_HOME/.claude" ]
  [ "$(readlink "$FAKE_HOME/.claude")" = "$ELSEWHERE" ]
  [ "$(cat "$ELSEWHERE/marker.txt")" = "pre-existing" ]
}

@test "REQ-474: a symlink that does not resolve is refused rather than silently replaced" {
  ln -s "/nonexistent/path/does/not/exist" "$FAKE_HOME/.claude"

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp
  [ "$status" -ne 0 ]
  [ -L "$FAKE_HOME/.claude" ]
}

@test "REQ-474: a machine-local skill directory survives install untouched, and shared skills are linked" {
  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp
  [ "$status" -eq 0 ]

  mkdir -p "$FAKE_HOME/.claude/skills/local-only-skill"
  printf 'machine-local\n' >"$FAKE_HOME/.claude/skills/local-only-skill/SKILL.md"
  # AB#664: at the top rung (this repo's) a skill that is not projected from
  # home/skills must be named in the tracked external-skills allowlist, or
  # install fails on it (tests/requirements/ab-664-external-skills-allowlist.bats).
  printf '{"schema":"skills-allowlist/v1","allow":["local-only-skill"]}\n' \
    >"$SCRATCH_REPO/scripts/skills-allowlist.json"

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp
  [ "$status" -eq 0 ]

  # machine-local skill: untouched, still a real (non-symlinked) directory
  [ -d "$FAKE_HOME/.claude/skills/local-only-skill" ]
  [ ! -L "$FAKE_HOME/.claude/skills/local-only-skill" ]
  [ "$(cat "$FAKE_HOME/.claude/skills/local-only-skill/SKILL.md")" = "machine-local" ]

  # every shared skill under home/skills/* is still linked back to the repo
  for shared in "$SCRATCH_REPO"/home/skills/*/; do
    name="$(basename "$shared")"
    [ -L "$FAKE_HOME/.claude/skills/$name" ]
    [ "$(readlink "$FAKE_HOME/.claude/skills/$name")" = "$SCRATCH_REPO/home/skills/$name" ]
  done
}

@test "REQ-474: --check fails when a projection link is missing" {
  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp
  [ "$status" -eq 0 ]

  rm "$FAKE_HOME/.claude/agents"

  run bash "$SCRATCH_REPO/scripts/install.sh" --check
  [ "$status" -ne 0 ]
  grep -qF "FAIL: $FAKE_HOME/.claude/agents is not a symlink" <<<"$output"
}

@test "REQ-474: --check fails when a projection link is broken (target no longer exists)" {
  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp
  [ "$status" -eq 0 ]

  # The link itself is exactly what install.sh would have written; only the
  # target underneath it has since vanished (e.g. the repo checkout moved a
  # directory out from under an already-projected link).
  rm -rf "$SCRATCH_REPO/templates"

  run bash "$SCRATCH_REPO/scripts/install.sh" --check
  [ "$status" -ne 0 ]
  grep -qF "$FAKE_HOME/.claude/templates" <<<"$output"
  grep -qF "which does not exist" <<<"$output"
}

@test "REQ-474: --check fails when secrets.env is not mode 0600" {
  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp
  [ "$status" -eq 0 ]

  chmod 644 "$FAKE_HOME/.claude/secrets.env"

  run bash "$SCRATCH_REPO/scripts/install.sh" --check
  [ "$status" -ne 0 ]
  grep -qF "FAIL: $FAKE_HOME/.claude/secrets.env is mode 644, expected 600" <<<"$output"
}
