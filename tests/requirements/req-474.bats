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
#
# AB#1037: the harness in effect is a published RELEASE (REQ-1029), so every
# install here is `install.sh --release $REL` from the throwaway clone, whose
# bare origin carries the tag (cut in the template, before any test mutates a
# scratch copy). A change to what is projected is a NEW release (cut_release).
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

# cut_release <tag> <path...> -- commit the given scratch-repo paths as a new
# release and publish it (the tag and the default branch's tip) to the origin.
cut_release() {
  local tag="$1"; shift
  fx_git -C "$SCRATCH_REPO" add -- "$@"
  fx_git -C "$SCRATCH_REPO" commit -q -m "release $tag"
  fx_git -C "$SCRATCH_REPO" tag "$tag"
  fx_git -C "$SCRATCH_REPO" push -q origin HEAD:refs/heads/main "refs/tags/$tag"
}

setup() {
  # Canonicalise (cd -P): mktemp hands back a path under TMPDIR (or /tmp),
  # and on macOS both /var/folders/... and /tmp sit behind a symlink to
  # /private/..., which would otherwise make the foreign-symlink guard's own
  # `cd -P` resolution disagree with install.sh's plain `pwd` REPO_DIR even
  # when the symlink legitimately points at the repo.
  FAKE_HOME="$(mktemp -d "${TMPDIR:-/tmp}/req-474-fake-home.XXXXXX")"; FAKE_HOME="$(cd -P "$FAKE_HOME" && pwd)"
  export HOME="$FAKE_HOME"
  fixture_installer_env
  # AB#540/L1: a fresh, never-shared child name under a just-created mktemp
  # dir, not `mktemp -d` followed by `rmdir` — the latter has a TOCTOU window
  # between removing the directory and fixture_repo_copy recreating it where
  # something else could occupy the name first.
  SCRATCH_PARENT="$(mktemp -d "${TMPDIR:-/tmp}/req-474-scratch-parent.XXXXXX")"; SCRATCH_PARENT="$(cd -P "$SCRATCH_PARENT" && pwd)"
  SCRATCH_REPO="$SCRATCH_PARENT/repo"
  fixture_repo_copy "${BATS_FILE_TMPDIR}/template" "$SCRATCH_REPO"
  fixture_bare_clone "${BATS_FILE_TMPDIR}/template" "$SCRATCH_PARENT/origin.git" fx_git
  fx_git -C "$SCRATCH_REPO" remote set-url origin "$SCRATCH_PARENT/origin.git"
  fixture_pin_origin "$CLAUDE_HARNESS_STORE" "$SCRATCH_PARENT/origin.git"
  STORE="$FAKE_HOME/.claude-harness"
}

teardown() {
  [ -n "${FAKE_HOME:-}" ] && fixture_rm_rf "$FAKE_HOME"
  [ -n "${SCRATCH_PARENT:-}" ] && rm -rf "$SCRATCH_PARENT"
  [ -n "${ELSEWHERE:-}" ] && rm -rf "$ELSEWHERE"
  true
}

@test "REQ-474: ~/.claude symlinked to a directory that is not this repo aborts installation and touches nothing" {
  ELSEWHERE="$(mktemp -d "${TMPDIR:-/tmp}/req-474-elsewhere.XXXXXX")"; ELSEWHERE="$(cd -P "$ELSEWHERE" && pwd)"
  printf 'pre-existing\n' >"$ELSEWHERE/marker.txt"
  ln -s "$ELSEWHERE" "$FAKE_HOME/.claude"

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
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

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -ne 0 ]
  [ -L "$FAKE_HOME/.claude" ]
}

@test "REQ-474: a machine-local skill directory survives install untouched, and shared skills are linked" {
  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]

  mkdir -p "$FAKE_HOME/.claude/skills/local-only-skill"
  printf 'machine-local\n' >"$FAKE_HOME/.claude/skills/local-only-skill/SKILL.md"
  # AB#664: at the top rung (this repo's) a skill that is not projected from
  # home/skills must be named in the tracked external-skills allowlist, or
  # install fails on it (tests/requirements/ab-664-external-skills-allowlist.bats).
  # AB#1037: the allowlist is read from the release in effect, so naming the
  # skill is a new release, rolled out over the first.
  printf '{"schema":"skills-allowlist/v1","allow":["local-only-skill"]}\n' \
    >"$SCRATCH_REPO/scripts/skills-allowlist.json"
  cut_release v9.9.10 scripts/skills-allowlist.json

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release v9.9.10
  [ "$status" -eq 0 ]

  # machine-local skill: untouched, still a real (non-symlinked) directory
  [ -d "$FAKE_HOME/.claude/skills/local-only-skill" ]
  [ ! -L "$FAKE_HOME/.claude/skills/local-only-skill" ]
  [ "$(cat "$FAKE_HOME/.claude/skills/local-only-skill/SKILL.md")" = "machine-local" ]

  # every shared skill under home/skills/* is still linked, through the release
  # store's `current` (AB#1037: never back into the repo)
  for shared in "$SCRATCH_REPO"/home/skills/*/; do
    name="$(basename "$shared")"
    [ -L "$FAKE_HOME/.claude/skills/$name" ]
    [ "$(readlink "$FAKE_HOME/.claude/skills/$name")" = "$STORE/current/home/skills/$name" ]
  done
}

@test "REQ-474: --check fails when a projection link is missing" {
  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]

  rm "$FAKE_HOME/.claude/agents"

  run bash "$SCRATCH_REPO/scripts/install.sh" --check
  [ "$status" -ne 0 ]
  grep -qF "FAIL: $FAKE_HOME/.claude/agents is not a symlink" <<<"$output"
}

@test "REQ-474: --check fails when a projection link is broken (target no longer exists)" {
  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]

  # The link itself is exactly what install.sh would have written; only the
  # target underneath it has since vanished (AB#1037: from the release in
  # effect in the store; removing it from the clone changes nothing). The
  # release is sealed read-only (SR-20), so it is unsealed to be damaged.
  chmod u+w "$STORE/current/"
  fixture_rm_rf "$STORE/current/templates"

  run bash "$SCRATCH_REPO/scripts/install.sh" --check
  [ "$status" -ne 0 ]
  grep -qF "$FAKE_HOME/.claude/templates" <<<"$output"
  grep -qF "which does not exist" <<<"$output"
}

@test "REQ-474: --check fails when secrets.env is not mode 0600" {
  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]

  chmod 644 "$FAKE_HOME/.claude/secrets.env"

  run bash "$SCRATCH_REPO/scripts/install.sh" --check
  [ "$status" -ne 0 ]
  grep -qF "FAIL: $FAKE_HOME/.claude/secrets.env is mode 644, expected 600" <<<"$output"
}
