#!/usr/bin/env bats
# REQ-1029 -- the harness in effect is a declared release, never a workspace.
#
# Spec pass (REQ-995): written from the Requirement alone, before the
# implementation exists. These tests are EXPECTED TO FAIL until it does.
#
# Screenplay vocabulary (from the Requirement): the Operator rolls out / rolls
# back / checks a release; the Agent starts a session. Interface assumed here,
# to be bound in the binding pass if the built one differs:
#   bash <workspace>/scripts/install.sh --no-mcp --release <tag>   roll out
#   bash <workspace>/scripts/install.sh --no-mcp --rollback        roll back
#   bash <workspace>/scripts/install.sh --check                    report
# A "published release" is a v* tag. The throwaway fixture has two: v9.0.1
# (release A) and v9.0.2 (release B). Every run uses a fake HOME and temp git
# repos; the real ~/.claude and the real checkout are only ever READ.

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd -P)"
load '../lib/fixture-repo'

REL_A=v9.0.1
REL_B=v9.0.2

g() {
  git -c core.hooksPath=/dev/null -c commit.gpgsign=false -c tag.gpgsign=false \
      -c user.name=spec -c user.email=spec@example.invalid "$@"
}

# One release commit: changes a projected file and a projected directory so
# each release is distinguishable artifact by artifact.
mkrelease() {
  local dir="$1" tag="$2"
  printf '\nrelease-marker: %s\n' "$tag" >> "$dir/home/CLAUDE.md"
  printf '%s\n' "$tag" > "$dir/home/hooks/release-marker"
  g -C "$dir" add -A
  g -C "$dir" commit -q -m "release $tag"
  g -C "$dir" tag "$tag"
}

setup_file() {
  fixture_repo_build_template "$REPO_ROOT" "$BATS_FILE_TMPDIR/template" "scripts/install.sh"
  g -C "$BATS_FILE_TMPDIR/template" add -A
  g -C "$BATS_FILE_TMPDIR/template" commit -q --allow-empty -m "fixture base"
  mkrelease "$BATS_FILE_TMPDIR/template" "$REL_A"
  mkrelease "$BATS_FILE_TMPDIR/template" "$REL_B"
}

setup() {
  PARENT="$(mktemp -d "${TMPDIR:-/tmp}/req1029-ws.XXXXXX")"; PARENT="$(cd -P "$PARENT" && pwd)"
  FAKE_HOME="$(mktemp -d "${TMPDIR:-/tmp}/req1029-home.XXXXXX")"; FAKE_HOME="$(cd -P "$FAKE_HOME" && pwd)"
  export HOME="$FAKE_HOME"
  CLAUDE_DIR="$HOME/.claude"
  mkdir -p "$CLAUDE_DIR"
  WS="$PARENT/ws"
  fixture_repo_copy "$BATS_FILE_TMPDIR/template" "$WS"
  # What each release must have projected, read from the tags themselves.
  EXP="$PARENT/expect"
  local tag
  for tag in "$REL_A" "$REL_B"; do
    mkdir -p "$EXP/$tag"
    g -C "$WS" archive "$tag" | tar -x -C "$EXP/$tag"
  done
}

teardown() {
  [ -n "${PARENT:-}" ] && rm -rf "$PARENT"
  [ -n "${FAKE_HOME:-}" ] && rm -rf "$FAKE_HOME"
  true
}

rollout()  { run bash "$WS/scripts/install.sh" --no-mcp --release "$1"; }
realp()    { python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$1"; }

# Every projected artifact comes from release $1: same content as the tag, and
# resolving into no workspace (the fixtures' nor the real checkout).
assert_artifacts_from() {
  local tag="$1" link src pair resolved
  for pair in "agents:home/agents" "hooks:home/hooks" "boards:scripts/boards" "templates:templates"; do
    link="${pair%%:*}"; src="${pair#*:}"
    diff -r "$CLAUDE_DIR/$link/" "$EXP/$tag/$src/" || { echo "artifact $link is not from $tag" >&2; return 1; }
  done
  diff "$CLAUDE_DIR/CLAUDE.md" "$EXP/$tag/home/CLAUDE.md" || { echo "CLAUDE.md is not from $tag" >&2; return 1; }
  for link in CLAUDE.md agents hooks boards templates; do
    resolved="$(realp "$CLAUDE_DIR/$link")"
    case "$resolved" in
      "$PARENT"/*|"$REPO_ROOT"/*) echo "artifact $link resolves into a workspace: $resolved" >&2; return 1 ;;
    esac
    [ -e "$resolved" ] || { echo "artifact $link is dangling: $resolved" >&2; return 1; }
  done
}

# --- Scenario Outline: the state of a workspace does not change the harness ---

# @verifies REQ-1029
@test "REQ-1029: The state of a workspace does not change the harness in effect - workspace is on a feature branch" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  g -C "$WS" checkout -q -b feature/unreleased
  echo wip > "$WS/home/hooks/feature-only"; g -C "$WS" add -A; g -C "$WS" commit -q -m wip
  assert_artifacts_from "$REL_A"
  [ ! -e "$CLAUDE_DIR/hooks/feature-only" ]
}

# @verifies REQ-1029
@test "REQ-1029: The state of a workspace does not change the harness in effect - workspace has uncommitted changes" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  echo dirty >> "$WS/home/hooks/lib.sh"
  echo new > "$WS/home/hooks/untracked-file"
  assert_artifacts_from "$REL_A"
  ! grep -q '^dirty$' "$CLAUDE_DIR/hooks/lib.sh"
  [ ! -e "$CLAUDE_DIR/hooks/untracked-file" ]
}

# @verifies REQ-1029
@test "REQ-1029: The state of a workspace does not change the harness in effect - workspace is behind the default branch" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  g -C "$WS" checkout -q -b stale "$REL_A~1"
  assert_artifacts_from "$REL_A"
}

# @verifies REQ-1029
@test "REQ-1029: The state of a workspace does not change the harness in effect - workspace is ahead of the declared release" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  # the workspace's HEAD is already at release B, ahead of A in effect; go further
  echo ahead > "$WS/home/hooks/ahead-only"; g -C "$WS" add -A; g -C "$WS" commit -q -m ahead
  assert_artifacts_from "$REL_A"
  [ ! -e "$CLAUDE_DIR/hooks/ahead-only" ]
}

# @verifies REQ-1029
@test "REQ-1029: The state of a workspace does not change the harness in effect - workspace has been removed from the machine" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rm -rf "$WS"
  assert_artifacts_from "$REL_A"
}

# --- Scenario: the check answers the same from every workspace ----------------

# @verifies REQ-1029
@test "REQ-1029: The installation check answers the same from every workspace" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local other="$PARENT/ws2"
  fixture_repo_copy "$BATS_FILE_TMPDIR/template" "$other"
  g -C "$other" checkout -q -b older "$REL_A~1"
  echo drift >> "$other/home/hooks/lib.sh"
  run bash "$WS/scripts/install.sh" --no-mcp --check
  local status1="$status" out1="$output"
  run bash "$other/scripts/install.sh" --no-mcp --check
  local status2="$status" out2="$output"
  [ "$status1" -eq "$status2" ]
  [ "$status1" -eq 0 ]
  grep -q "$REL_A" <<<"$out1"
  grep -q "$REL_A" <<<"$out2"
}

# --- Scenario: a rollout replaces the release in effect as a whole -------------

# @verifies REQ-1029
@test "REQ-1029: A rollout replaces the release in effect as a whole" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rollout "$REL_B"; [ "$status" -eq 0 ]
  assert_artifacts_from "$REL_B"
  run bash "$WS/scripts/install.sh" --no-mcp --check
  [ "$status" -eq 0 ]
  grep -q "$REL_B" <<<"$output"
  ! grep -q "$REL_A" <<<"$output"
}

# --- Scenario: an interrupted rollout leaves the previous release in effect ----

# @verifies REQ-1029
@test "REQ-1029: An interrupted rollout leaves the previous release in effect" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  # Release C is published but cannot be projected: its settings source is not
  # JSON, so the rollout stops part-way through.
  echo '{ this is not json' > "$WS/home/settings.base.json"
  g -C "$WS" add -A; g -C "$WS" commit -q -m "broken release"; g -C "$WS" tag v9.0.3
  rollout v9.0.3
  [ "$status" -ne 0 ]
  assert_artifacts_from "$REL_A"
  run bash "$WS/scripts/install.sh" --no-mcp --check
  [ "$status" -eq 0 ]
  grep -q "$REL_A" <<<"$output"
}

# --- Scenario: a rollback restores the previous release ------------------------

# @verifies REQ-1029
@test "REQ-1029: A rollback restores the previous release" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rollout "$REL_B"; [ "$status" -eq 0 ]
  run bash "$WS/scripts/install.sh" --no-mcp --rollback
  [ "$status" -eq 0 ]
  assert_artifacts_from "$REL_A"
}

# --- Scenario: something that is not a published release is refused ------------

# @verifies REQ-1029
@test "REQ-1029: Something that is not a published release is refused" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local branch sha target
  branch="$(g -C "$WS" branch --show-current)"
  # an unreleased commit: neither the branch nor the sha is a published release
  echo unreleased > "$WS/home/hooks/unreleased"; g -C "$WS" add -A; g -C "$WS" commit -q -m unreleased
  sha="$(g -C "$WS" rev-parse HEAD)"
  for target in "$branch" "$sha"; do
    rollout "$target"
    [ "$status" -ne 0 ]
    grep -qiE 'release' <<<"$output"
    assert_artifacts_from "$REL_A"
  done
}

# --- Scenario: machine-local additions survive a rollout -----------------------

# @verifies REQ-1029
@test "REQ-1029: Machine-local additions survive a rollout" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  mkdir -p "$CLAUDE_DIR/skills/local-extension"
  echo "machine-local" > "$CLAUDE_DIR/skills/local-extension/SKILL.md"
  rollout "$REL_B"; [ "$status" -eq 0 ]
  [ "$(cat "$CLAUDE_DIR/skills/local-extension/SKILL.md")" = "machine-local" ]
  assert_artifacts_from "$REL_B"
}
