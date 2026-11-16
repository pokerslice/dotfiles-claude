#!/usr/bin/env bats
# REQ-1029 -- the harness in effect is a declared release, never a workspace.
#
# Written in the spec pass (REQ-995) from the Requirement alone; bound to the
# installer as built in the binding pass (AB#1037). The scenarios and their
# assertions are the spec pass's; what the binding pass changed is HOW they
# reach the code: a release is published, so every fixture workspace gets a
# bare ORIGIN and every tag a test publishes is pushed there together with the
# default branch (a rollout verifies a tag against origin).
#
# Screenplay vocabulary (from the Requirement): the Operator rolls out / rolls
# back / checks a release; the Agent starts a session. Interface:
#   bash <workspace>/scripts/install.sh --no-mcp --release <tag>   roll out
#   bash <workspace>/scripts/install.sh --no-mcp --rollback        roll back
#   bash <workspace>/scripts/install.sh --check                    report
# A "published release" is a v* tag on origin's default branch. The throwaway
# fixture has two: v9.0.1 (release A) and v9.0.2 (release B). Every run uses a
# fake HOME, a store inside it, and temp git repos; the real ~/.claude, the real
# ~/.claude-harness and the real checkout are only ever READ.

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

# Publish: the tag and the default branch's new tip reach origin. A tag that is
# not published this way is local-only, and a rollout refuses it.
publish() {
  local dir="$1" tag="$2"
  g -C "$dir" push -q origin "HEAD:refs/heads/main" "refs/tags/$tag"
}

setup_file() {
  fixture_repo_build_template "$REPO_ROOT" "$BATS_FILE_TMPDIR/template" "scripts/install.sh"
  g -C "$BATS_FILE_TMPDIR/template" checkout -q -B main
  # The machine-local skill of "Machine-local additions survive a rollout" must
  # be one the AB#664 allowlist admits (it fails any other at the top rung), so
  # the fixture's allowlist names it.
  printf '{"schema":"skills-allowlist/v1","allow":["local-extension"]}\n' \
    > "$BATS_FILE_TMPDIR/template/scripts/skills-allowlist.json"
  g -C "$BATS_FILE_TMPDIR/template" add -A
  g -C "$BATS_FILE_TMPDIR/template" commit -q --allow-empty -m "fixture base"
  mkrelease "$BATS_FILE_TMPDIR/template" "$REL_A"
  mkrelease "$BATS_FILE_TMPDIR/template" "$REL_B"
}

setup() {
  unset CLAUDE_HARNESS_STORE HARNESS_SOURCE CLAUDE_HARNESS_SOURCE
  PARENT="$BATS_TEST_TMPDIR/p"; mkdir -p "$PARENT"; PARENT="$(cd -P "$PARENT" && pwd)"
  export HOME="$BATS_TEST_TMPDIR/home"; mkdir -p "$HOME"; HOME="$(cd -P "$HOME" && pwd)"
  CLAUDE_DIR="$HOME/.claude"
  STORE="$HOME/.claude-harness"
  mkdir -p "$CLAUDE_DIR"
  cd "$PARENT"
  WS="$PARENT/ws"
  fixture_repo_copy "$BATS_FILE_TMPDIR/template" "$WS"
  # The workspace's origin: a bare repository holding the fixture's branch and
  # both release tags.
  ORIGIN="$PARENT/origin.git"
  git clone -q --bare "$BATS_FILE_TMPDIR/template" "$ORIGIN"
  g -C "$WS" remote set-url origin "$ORIGIN"
  # What each release must have projected, read from the tags themselves.
  EXP="$PARENT/expect"
  local tag
  for tag in "$REL_A" "$REL_B"; do
    mkdir -p "$EXP/$tag"
    g -C "$WS" archive "$tag" | tar -x -C "$EXP/$tag"
  done
}

rollout()  { run bash "$WS/scripts/install.sh" --no-mcp --release "$1"; }
realp()    { python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$1"; }

# Every projected artifact comes from release $1: same content as the tag, linked
# through the store's `current` and resolving into no workspace (the fixtures'
# nor the real checkout).
assert_artifacts_from() {
  local tag="$1" link src pair resolved
  for pair in "agents:home/agents" "hooks:home/hooks" "boards:scripts/boards" "templates:templates"; do
    link="${pair%%:*}"; src="${pair#*:}"
    diff -r "$CLAUDE_DIR/$link/" "$EXP/$tag/$src/" || { echo "artifact $link is not from $tag" >&2; return 1; }
  done
  diff "$CLAUDE_DIR/CLAUDE.md" "$EXP/$tag/home/CLAUDE.md" || { echo "CLAUDE.md is not from $tag" >&2; return 1; }
  for link in CLAUDE.md agents hooks boards templates; do
    [ -L "$CLAUDE_DIR/$link" ] || { echo "artifact $link is not a link" >&2; return 1; }
    case "$(readlink "$CLAUDE_DIR/$link")" in
      "$STORE/current/"*) ;;
      *) echo "artifact $link does not point through the store's current: $(readlink "$CLAUDE_DIR/$link")" >&2; return 1 ;;
    esac
    resolved="$(realp "$CLAUDE_DIR/$link")"
    case "$resolved" in
      "$PARENT"/*|"$REPO_ROOT"/*) echo "artifact $link resolves into a workspace: $resolved" >&2; return 1 ;;
    esac
    [ -e "$resolved" ] || { echo "artifact $link is dangling: $resolved" >&2; return 1; }
  done
  [ "$(basename "$(readlink "$STORE/current")")" = "$tag" ] || { echo "the store's current is not $tag" >&2; return 1; }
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
  publish "$WS" v9.0.3
  rollout v9.0.3
  [ "$status" -ne 0 ]
  # it stopped for its own reason (the settings), not because it was refused as
  # unpublished
  grep -q 'settings.base.json' <<<"$output"
  ! grep -qE 'not a published release|could not ask origin' <<<"$output"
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
    grep -q 'not a published release' <<<"$output"
    assert_artifacts_from "$REL_A"
  done
}

# --- Scenario: machine-local additions survive a rollout -----------------------

# @verifies REQ-1029
@test "REQ-1029: Machine-local additions survive a rollout" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  # beside the projected artifacts: a skill the allowlist names, and a file in
  # a directory the harness does not project
  mkdir -p "$CLAUDE_DIR/skills/local-extension" "$CLAUDE_DIR/commands"
  echo "machine-local" > "$CLAUDE_DIR/skills/local-extension/SKILL.md"
  echo "machine-local" > "$CLAUDE_DIR/commands/local-command.md"
  rollout "$REL_B"; [ "$status" -eq 0 ]
  [ "$(cat "$CLAUDE_DIR/skills/local-extension/SKILL.md")" = "machine-local" ]
  [ "$(cat "$CLAUDE_DIR/commands/local-command.md")" = "machine-local" ]
  assert_artifacts_from "$REL_B"
}

# --- Hardening (supporting, proves no scenario) --------------------------------
# Edge cases of the rollout's verification, store and rollback. Each leaves the
# release in effect unchanged.

# hardening (supporting, proves no scenario): a tag only this clone has is never rolled out
@test "hardening (supporting, proves no scenario): a local-only tag is refused and the release in effect is unchanged" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  g -C "$WS" tag v9.5.0
  rollout v9.5.0
  [ "$status" -ne 0 ]
  grep -q 'origin has no tag v9.5.0' <<<"$output"
  assert_artifacts_from "$REL_A"
}

# hardening (supporting, proves no scenario): a tag that names a commit outside the default branch
@test "hardening (supporting, proves no scenario): a tag that is on origin but off its default branch is refused" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  g -C "$WS" checkout -q -b side
  echo side > "$WS/home/hooks/side-only"; g -C "$WS" add -A; g -C "$WS" commit -q -m side
  g -C "$WS" tag v9.5.1
  # the tag and the side branch are published; the default branch is not moved
  g -C "$WS" push -q origin side "refs/tags/v9.5.1"
  rollout v9.5.1
  [ "$status" -ne 0 ]
  grep -q 'not reachable from origin' <<<"$output"
  assert_artifacts_from "$REL_A"
  [ ! -e "$STORE/releases/v9.5.1" ]
}

# hardening (supporting, proves no scenario): origin's tag moved after the clone saw it
@test "hardening (supporting, proves no scenario): a tag that names another commit on origin is refused" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  echo c > "$WS/home/hooks/c-only"; g -C "$WS" add -A; g -C "$WS" commit -q -m c
  g -C "$WS" tag v9.5.2
  publish "$WS" v9.5.2
  g -C "$ORIGIN" tag -f v9.5.2 "$REL_A" >/dev/null
  rollout v9.5.2
  [ "$status" -ne 0 ]
  grep -q 'not the published release' <<<"$output"
  assert_artifacts_from "$REL_A"
}

# hardening (supporting, proves no scenario): the commit of a published release is not a release name
@test "hardening (supporting, proves no scenario): the raw sha of a published release is refused" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local sha; sha="$(g -C "$WS" rev-parse "$REL_B")"
  rollout "$sha"
  [ "$status" -ne 0 ]
  grep -q 'not a published release' <<<"$output"
  assert_artifacts_from "$REL_A"
}

# hardening (supporting, proves no scenario): the default branch is published too, and is still no release
@test "hardening (supporting, proves no scenario): the name of a published branch is refused" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rollout main
  [ "$status" -ne 0 ]
  grep -q 'not a published release' <<<"$output"
  assert_artifacts_from "$REL_A"
}

# hardening (supporting, proves no scenario): a store in a checkout would make that checkout the source
@test "hardening (supporting, proves no scenario): a store inside a git checkout is refused and nothing is created there" {
  CLAUDE_HARNESS_STORE="$WS/store" run bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
  [ "$status" -ne 0 ]
  grep -q 'inside a git checkout' <<<"$output"
  [ ! -e "$WS/store" ]
  [ ! -e "$CLAUDE_DIR/hooks" ]
}

# hardening (supporting, proves no scenario): the store sits beside the runtime, not in it
@test "hardening (supporting, proves no scenario): a store inside ~/.claude is refused and nothing is created there" {
  CLAUDE_HARNESS_STORE="$CLAUDE_DIR/store" run bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
  [ "$status" -ne 0 ]
  grep -q 'is inside' <<<"$output"
  [ ! -e "$CLAUDE_DIR/store" ]
  [ ! -e "$CLAUDE_DIR/hooks" ]
}

# hardening (supporting, proves no scenario): a relative store is not resolved against whatever directory the run starts in
@test "hardening (supporting, proves no scenario): a relative store path is refused" {
  CLAUDE_HARNESS_STORE="relative/store" run bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
  [ "$status" -ne 0 ]
  grep -q 'not an absolute path' <<<"$output"
  [ ! -e "$PARENT/relative" ]
}

# hardening (supporting, proves no scenario): the store override is honoured outside every checkout
@test "hardening (supporting, proves no scenario): CLAUDE_HARNESS_STORE names the store the release is rolled into" {
  local alt="$BATS_TEST_TMPDIR/alt-store"
  CLAUDE_HARNESS_STORE="$alt" run bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
  [ "$status" -eq 0 ]
  [ -d "$alt/releases/$REL_A" ]
  [ "$(readlink "$alt/current")" = "releases/$REL_A" ]
  [ ! -e "$STORE" ]
  case "$(readlink "$CLAUDE_DIR/hooks")" in "$alt/current/"*) ;; *) false ;; esac
}

# hardening (supporting, proves no scenario): an export that does not equal the tag's tree is never put into effect
@test "hardening (supporting, proves no scenario): an export that does not match the tag's tree is refused" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  # export-ignore makes `git archive` drop a file the tree holds
  echo 'home/hooks/release-marker export-ignore' > "$WS/.gitattributes"
  g -C "$WS" add -A; g -C "$WS" commit -q -m "attributes"; g -C "$WS" tag v9.5.3
  publish "$WS" v9.5.3
  rollout v9.5.3
  [ "$status" -ne 0 ]
  grep -q 'does not match its tree' <<<"$output"
  assert_artifacts_from "$REL_A"
  [ ! -e "$STORE/releases/v9.5.3" ]
}

# hardening (supporting, proves no scenario): a refused rollout leaves the store as it was
@test "hardening (supporting, proves no scenario): a release that cannot be projected leaves no trace in the store" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  echo '{ this is not json' > "$WS/home/settings.base.json"
  g -C "$WS" add -A; g -C "$WS" commit -q -m "broken release"; g -C "$WS" tag v9.5.4
  publish "$WS" v9.5.4
  rollout v9.5.4
  [ "$status" -ne 0 ]
  [ ! -e "$STORE/releases/v9.5.4" ]
  [ ! -e "$STORE/previous" ]
  [ "$(readlink "$STORE/current")" = "releases/$REL_A" ]
  # no staging directory is left behind
  [ -z "$(find "$STORE" -mindepth 1 -maxdepth 1 -name '.staging*' -print)" ]
  run bash "$WS/scripts/install.sh" --no-mcp --check
  [ "$status" -eq 0 ]
  grep -q "$REL_A" <<<"$output"
}

# hardening (supporting, proves no scenario): rollback needs something to go back to
@test "hardening (supporting, proves no scenario): a rollback with no previous release is refused and changes nothing" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  run bash "$WS/scripts/install.sh" --no-mcp --rollback
  [ "$status" -ne 0 ]
  grep -q 'no previous release' <<<"$output"
  assert_artifacts_from "$REL_A"
}

# hardening (supporting, proves no scenario): rollback with nothing in effect at all
@test "hardening (supporting, proves no scenario): a rollback with no release in effect is refused" {
  run bash "$WS/scripts/install.sh" --no-mcp --rollback
  [ "$status" -ne 0 ]
  grep -q 'no release is in effect' <<<"$output"
  [ ! -e "$STORE/current" ]
}

# hardening (supporting, proves no scenario): rolling back twice returns to where it began
@test "hardening (supporting, proves no scenario): two rollbacks in a row swap the releases back" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rollout "$REL_B"; [ "$status" -eq 0 ]
  run bash "$WS/scripts/install.sh" --no-mcp --rollback; [ "$status" -eq 0 ]
  assert_artifacts_from "$REL_A"
  run bash "$WS/scripts/install.sh" --no-mcp --rollback; [ "$status" -eq 0 ]
  assert_artifacts_from "$REL_B"
}
