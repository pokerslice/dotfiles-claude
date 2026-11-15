#!/usr/bin/env bats
# REQ-1045 -- the harness cannot be installed from a workspace.
#
# Spec pass (REQ-995): written from the Requirement alone, before the
# implementation exists. These tests are EXPECTED TO FAIL until it does.
#
# Interface assumed (bind in the binding pass if the built one differs):
#   bash <workspace>/scripts/install.sh --no-mcp --release <tag>   roll out a v* tag
#   bash <workspace>/scripts/install.sh --no-mcp                   "put this workspace into effect"
#   bash <workspace>/scripts/install.sh --check                    verify + report
# "Setting that names a workspace as the source": the env var HARNESS_SOURCE,
# a machine setting ($HOME/.claude/settings.json) and a project setting
# (<project>/.claude/settings.json), each with a harnessSource key/value.
# Throwaway HOME and temp git repos only; the real runtime is never touched.

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd -P)"
load '../lib/fixture-repo'

REL_A=v9.0.1

g() {
  git -c core.hooksPath=/dev/null -c commit.gpgsign=false -c tag.gpgsign=false \
      -c user.name=spec -c user.email=spec@example.invalid "$@"
}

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
}

setup() {
  PARENT="$(mktemp -d "${TMPDIR:-/tmp}/req1045-ws.XXXXXX")"; PARENT="$(cd -P "$PARENT" && pwd)"
  FAKE_HOME="$(mktemp -d "${TMPDIR:-/tmp}/req1045-home.XXXXXX")"; FAKE_HOME="$(cd -P "$FAKE_HOME" && pwd)"
  export HOME="$FAKE_HOME"
  CLAUDE_DIR="$HOME/.claude"
  mkdir -p "$CLAUDE_DIR"
  WS="$PARENT/ws"
  fixture_repo_copy "$BATS_FILE_TMPDIR/template" "$WS"
}

teardown() {
  [ -n "${PARENT:-}" ] && rm -rf "$PARENT"
  [ -n "${FAKE_HOME:-}" ] && rm -rf "$FAKE_HOME"
  true
}

rollout()  { run bash "$WS/scripts/install.sh" --no-mcp --release "$1"; }
realp()    { python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$1"; }

# Snapshot of what is in effect: resolved target + content of each artifact.
effect_fingerprint() {
  local link
  for link in CLAUDE.md agents hooks boards templates; do
    printf '%s -> %s\n' "$link" "$(realp "$CLAUDE_DIR/$link")"
  done
  ( cd -P "$CLAUDE_DIR/hooks" && find . -type f | LC_ALL=C sort | xargs cksum )
  cksum "$CLAUDE_DIR/CLAUDE.md"
}

# The harness in effect is release $1 and nothing from a workspace is in it.
assert_release_in_effect() {
  local tag="$1" link resolved
  [ "$(cat "$CLAUDE_DIR/hooks/release-marker")" = "$tag" ]
  grep -q "^release-marker: $tag\$" "$CLAUDE_DIR/CLAUDE.md"
  for link in CLAUDE.md agents hooks boards templates; do
    resolved="$(realp "$CLAUDE_DIR/$link")"
    case "$resolved" in
      "$PARENT"/*|"$REPO_ROOT"/*) echo "artifact $link resolves into a workspace: $resolved" >&2; return 1 ;;
    esac
  done
}

# @verifies REQ-1045
@test "REQ-1045: The harness cannot be installed from a workspace" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local before; before="$(effect_fingerprint)"
  echo "unreleased" >> "$WS/home/hooks/lib.sh"
  echo "unreleased" > "$WS/home/hooks/release-marker"
  run bash "$WS/scripts/install.sh" --no-mcp
  [ "$status" -ne 0 ]
  grep -qiE 'release|workspace' <<<"$output"
  [ "$(effect_fingerprint)" = "$before" ]
  assert_release_in_effect "$REL_A"
}

# @verifies REQ-1045
@test "REQ-1045: No setting substitutes a workspace for the release" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local before; before="$(effect_fingerprint)"
  # machine setting
  printf '{"harnessSource": "%s"}\n' "$WS" > "$CLAUDE_DIR/settings.json"
  run bash "$WS/scripts/install.sh" --no-mcp --check
  [ "$status" -ne 0 ]
  grep -qi 'harnessSource' <<<"$output"
  rm -f "$CLAUDE_DIR/settings.json"
  # project setting
  mkdir -p "$PARENT/project/.claude"
  printf '{"harnessSource": "%s"}\n' "$WS" > "$PARENT/project/.claude/settings.json"
  run bash -c "cd '$PARENT/project' && bash '$WS/scripts/install.sh' --no-mcp --check"
  [ "$status" -ne 0 ]
  grep -qi 'harnessSource' <<<"$output"
  rm -rf "$PARENT/project"
  # environment setting
  HARNESS_SOURCE="$WS" run bash "$WS/scripts/install.sh" --no-mcp --check
  [ "$status" -ne 0 ]
  grep -qi 'HARNESS_SOURCE' <<<"$output"
  [ "$(effect_fingerprint)" = "$before" ]
  assert_release_in_effect "$REL_A"
}

# @verifies REQ-1045
@test "REQ-1045: A projection that resolves into a workspace fails the check" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  run bash "$WS/scripts/install.sh" --no-mcp --check
  [ "$status" -eq 0 ]
  rm -rf "$CLAUDE_DIR/hooks"
  ln -s "$WS/home/hooks" "$CLAUDE_DIR/hooks"
  run bash "$WS/scripts/install.sh" --no-mcp --check
  [ "$status" -ne 0 ]
  grep -q 'hooks' <<<"$output"
  grep -qiE 'workspace' <<<"$output"
}

# @verifies REQ-1045
@test "REQ-1045: An unreleased change is exercised by tests without being put into effect" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local before; before="$(effect_fingerprint)"
  printf '\nunreleased_probe() { echo workspace-code; }\n' >> "$WS/home/hooks/lib.sh"
  g -C "$WS" add -A; g -C "$WS" commit -q -m "unreleased change"
  # the change's tests run from the workspace and see the workspace's code ...
  run bash -c "source '$WS/home/hooks/lib.sh' >/dev/null 2>&1; unreleased_probe"
  [ "$status" -eq 0 ]
  [ "$output" = "workspace-code" ]
  # ... without touching what sessions run
  [ "$(effect_fingerprint)" = "$before" ]
  ! grep -q unreleased_probe "$CLAUDE_DIR/hooks/lib.sh"
  assert_release_in_effect "$REL_A"
}

# @verifies REQ-1045
@test "REQ-1045: An unreleased change reaches sessions only by being released" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  printf '\nunreleased_probe() { echo workspace-code; }\n' >> "$WS/home/hooks/lib.sh"
  g -C "$WS" add -A; g -C "$WS" commit -q -m "feat: the change"
  ! grep -q unreleased_probe "$CLAUDE_DIR/hooks/lib.sh"
  # publish it as a release, roll that release out
  mkrelease "$WS" v9.0.2
  rollout v9.0.2
  [ "$status" -eq 0 ]
  grep -q unreleased_probe "$CLAUDE_DIR/hooks/lib.sh"
  assert_release_in_effect v9.0.2
}
