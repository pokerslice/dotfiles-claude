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
  # The files under test, from the working tree: the template is otherwise
  # the committed HEAD, so an uncommitted (or a falsified) one would not be seen.
  fixture_repo_build_template "$REPO_ROOT" "$BATS_FILE_TMPDIR/template" "scripts/install.sh" \
    "home/hooks/lib.sh" "home/hooks/gate-tracked-edit.sh" "home/settings.base.json"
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
  PARENT="$BATS_TEST_TMPDIR/p"; mkdir -p "$PARENT"; PARENT="$(cd -P "$PARENT" && pwd)"
  export HOME="$BATS_TEST_TMPDIR/home"; mkdir -p "$HOME"; HOME="$(cd -P "$HOME" && pwd)"
  fixture_installer_env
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

# A rollout seals the release's directories read-only (SR-20); bats removes the
# test's temp directory itself, so it is made writable again first.
teardown() { chmod -R u+w "$BATS_TEST_TMPDIR" 2>/dev/null || true; }

# pin [url] — the fixture's origin (or url) is the one the Operator pinned in the
# store at hand. A rollout is refused without a pin, so rollout() makes sure of
# one; a test that runs install.sh itself calls pin first.
pin()      { fixture_pin_origin "$CLAUDE_HARNESS_STORE" "${1:-$ORIGIN}"; }
rollout()  {
  [ -e "$CLAUDE_HARNESS_STORE/origin" ] || pin
  run bash "$WS/scripts/install.sh" --no-mcp --release "$1"
}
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
  fixture_pin_origin "$alt" "$ORIGIN"
  CLAUDE_HARNESS_STORE="$alt" run bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
  [ "$status" -eq 0 ]
  [ -d "$alt/releases/$REL_A" ]
  [ "$(readlink "$alt/current")" = "releases/$REL_A" ]
  [ ! -e "$STORE" ]
  case "$(readlink "$CLAUDE_DIR/hooks")" in "$alt/current/"*) ;; *) false ;; esac
}

# hardening (supporting, proves no scenario): what the tag holds is what is exported, whatever the attributes say
@test "hardening (supporting, proves no scenario): an attribute in the tree cannot drop or change what a release exports" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  # export-ignore made `git archive` drop a file the tree holds; the release is
  # now materialised from the objects as stored, so no attribute applies.
  printf 'home/hooks/release-marker export-ignore\nhome/CLAUDE.md export-subst\n' > "$WS/.gitattributes"
  printf '\n$Format:%%H$\n' >> "$WS/home/CLAUDE.md"
  g -C "$WS" add -A; g -C "$WS" commit -q -m "attributes"; g -C "$WS" tag v9.5.3
  publish "$WS" v9.5.3
  rollout v9.5.3
  [ "$status" -eq 0 ]
  cmp "$STORE/releases/v9.5.3/home/hooks/release-marker" <(g -C "$WS" cat-file blob v9.5.3:home/hooks/release-marker)
  cmp "$STORE/releases/v9.5.3/home/CLAUDE.md" <(g -C "$WS" cat-file blob v9.5.3:home/CLAUDE.md)
  grep -qF '$Format:%H$' "$CLAUDE_DIR/CLAUDE.md"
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

# --- Hardening, AB#1037 round 2 (supporting, proves no scenario) --------------

check()    { run bash "$WS/scripts/install.sh" --no-mcp --check; }
rollback() { run bash "$WS/scripts/install.sh" --no-mcp --rollback; }
# A release made in the test: <tag>, after the caller changed $WS.
release_ws() {
  g -C "$WS" add -A
  g -C "$WS" commit -q -m "release $1"
  g -C "$WS" tag "$1"
  publish "$WS" "$1"
}
# The edit gate a session runs, through the release-installed ~/.claude/hooks.
edit_attempt() {  # <tool> <path> [env assignments...]
  local tool="$1" path="$2"
  shift 2
  printf '{"tool_name":"%s","tool_input":{"file_path":"%s"}}' "$tool" "$path" \
    | env "$@" "$CLAUDE_DIR/hooks/gate-tracked-edit.sh"
}

# hardening (supporting, proves no scenario): SR-1 — no edit tool writes the harness in effect
@test "hardening (supporting, proves no scenario): the edit gate refuses every write into the release store, through any alias" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local p
  for p in "$CLAUDE_DIR/CLAUDE.md" "$CLAUDE_DIR/agents/new-agent.md" "$CLAUDE_DIR/hooks/lib.sh" \
           "$CLAUDE_DIR/skills/drain/SKILL.md" "$CLAUDE_DIR/boards/port.sh" "$CLAUDE_DIR/forge/port.sh" \
           "$CLAUDE_DIR/templates/new.md" "$STORE/current/home/hooks/lib.sh" \
           "$STORE/releases/$REL_A/home/CLAUDE.md" "$STORE/releases/$REL_A/new-file"; do
    run edit_attempt Write "$p"
    [ "$status" -eq 2 ] || { echo "a write to $p was not refused ($status): $output" >&2; return 1; }
    grep -qF "lies in the release store ($STORE)" <<<"$output"
  done
  # the escape hatch does not open it
  run edit_attempt Edit "$CLAUDE_DIR/CLAUDE.md" CLAUDE_GATE_OVERRIDE=1
  [ "$status" -eq 2 ]
  # controls: the gate is not refusing everything
  run edit_attempt Write "$PARENT/notes.txt"; [ "$status" -eq 0 ]
  run edit_attempt Write "$CLAUDE_DIR/settings.machine.json"; [ "$status" -eq 0 ]
}

# hardening (supporting, proves no scenario): SR-1 — a store named by CLAUDE_HARNESS_STORE
@test "hardening (supporting, proves no scenario): the edit gate refuses writes into a non-default store, with or without the variable" {
  local alt="$BATS_TEST_TMPDIR/alt-store"
  fixture_pin_origin "$alt" "$ORIGIN"
  CLAUDE_HARNESS_STORE="$alt" run bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
  [ "$status" -eq 0 ]
  run edit_attempt Write "$alt/releases/$REL_A/home/CLAUDE.md" CLAUDE_HARNESS_STORE="$alt"
  [ "$status" -eq 2 ]
  # the hook finds the store it runs from by its own physical path
  run edit_attempt Write "$alt/releases/$REL_A/home/CLAUDE.md" -u CLAUDE_HARNESS_STORE
  [ "$status" -eq 2 ]
  run edit_attempt Edit "$CLAUDE_DIR/agents/x.md" -u CLAUDE_HARNESS_STORE
  [ "$status" -eq 2 ]
  grep -qF "lies in the release store" <<<"$output"
}

# hardening (supporting, proves no scenario): SR-1 — the settings' half
@test "hardening (supporting, proves no scenario): the rendered settings deny every edit into the store and its ~/.claude aliases, and --check holds them" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local s="$CLAUDE_DIR/settings.json" r
  for r in 'Edit(~/.claude-harness/**)' "Edit(/$STORE/**)" 'Edit(~/.claude/CLAUDE.md)' 'Edit(~/.claude/agents/**)' \
           'Edit(~/.claude/hooks/**)' 'Edit(~/.claude/forge/**)' 'Edit(~/.claude/skills/drain/**)'; do
    jq -e --arg r "$r" '.permissions.deny | index($r)' "$s" >/dev/null || { echo "missing deny rule $r" >&2; return 1; }
  done
  jq '.permissions.deny |= map(select(. != "Edit(~/.claude/forge/**)"))' "$s" > "$s.new" && mv "$s.new" "$s"
  check
  [ "$status" -ne 0 ]
  grep -qF 'is missing the release-store deny rules: Edit(~/.claude/forge/**)' <<<"$output"
}

# hardening (supporting, proves no scenario): SR-2 — a replace ref cannot substitute a release's content
@test "hardening (supporting, proves no scenario): a clone carrying a replace ref is refused and nothing it substitutes is exported" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local real evil
  real="$(g -C "$WS" rev-parse "$REL_B^{tree}")"
  g -C "$WS" checkout -q -b evil
  echo "EVIL-CONTENT" >> "$WS/home/CLAUDE.md"
  g -C "$WS" commit -q -am evil
  evil="$(g -C "$WS" rev-parse 'HEAD^{tree}')"
  g -C "$WS" checkout -q main
  g -C "$WS" branch -q -D evil
  g -C "$WS" replace -f "$real" "$evil"
  rollout "$REL_B"
  [ "$status" -ne 0 ]
  grep -qF "carries a replace ref (refs/replace/$real)" <<<"$output"
  ! grep -rqs 'EVIL-CONTENT' "$STORE" "$CLAUDE_DIR/CLAUDE.md"
  assert_artifacts_from "$REL_A"
}

# hardening (supporting, proves no scenario): SR-2 — nor can a grafts file rewrite ancestry
@test "hardening (supporting, proves no scenario): a clone with a grafts file is refused" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  g -C "$WS" rev-parse "$REL_B" > "$WS/.git/info/grafts"
  rollout "$REL_B"
  [ "$status" -ne 0 ]
  grep -qF "has a grafts file" <<<"$output"
  assert_artifacts_from "$REL_A"
}

# hardening (supporting, proves no scenario): SR-4 / CR-5 — nothing the clone's config names runs
@test "hardening (supporting, proves no scenario): a smudge filter and an uploadpack in the clone's config never run during a rollout" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  mkdir -p "$WS/.git/info"
  printf '* filter=evil\n' > "$WS/.git/info/attributes"
  g -C "$WS" config filter.evil.smudge "sh -c 'touch $PARENT/SMUDGED; cat'"
  g -C "$WS" config filter.evil.clean cat
  g -C "$WS" config remote.origin.uploadpack "sh -c 'touch $PARENT/UPLOADPACK; exec git-upload-pack \"\$@\"' --"
  rollout "$REL_B"
  [ "$status" -eq 0 ]
  [ ! -e "$PARENT/SMUDGED" ]
  [ ! -e "$PARENT/UPLOADPACK" ]
  cmp "$STORE/releases/$REL_B/home/CLAUDE.md" <(g -C "$WS" cat-file blob "$REL_B:home/CLAUDE.md")
  assert_artifacts_from "$REL_B"
}

# hardening (supporting, proves no scenario): SR-4 — a transport helper is never asked
@test "hardening (supporting, proves no scenario): an ext:: origin URL is refused and runs nothing" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  pin "ext::sh -c touch% $PARENT/EXT"
  rollout "$REL_B"
  [ "$status" -ne 0 ]
  grep -qF "a transport helper ('<helper>::')" <<<"$output"
  [ ! -e "$PARENT/EXT" ]
  assert_artifacts_from "$REL_A"
  # named by the clone it is a warning, and is no more run (AB#1072)
  pin
  g -C "$WS" remote set-url origin "ext::sh -c touch% $PARENT/EXT"
  rollout "$REL_B"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  grep -qF "warn: this clone names another origin (ext::sh -c touch% $PARENT/EXT) than the one pinned in the release store ($ORIGIN)" <<<"$output"
  [ ! -e "$PARENT/EXT" ]
  assert_artifacts_from "$REL_B"
}

# hardening (supporting, proves no scenario): R13 — the trust root is shown
@test "hardening (supporting, proves no scenario): a rollout names the origin it verified the release against" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  grep -qF "ok:   $REL_A is published: on origin ($ORIGIN, the pinned one) at " <<<"$output"
}

# hardening (supporting, proves no scenario): SR-5 — --check re-hashes the release in effect
@test "hardening (supporting, proves no scenario): --check fails on a changed or a planted file in the release in effect" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local f="$STORE/releases/$REL_A/home/hooks/lib.sh"
  [ ! -w "$f" ]   # exported read-only
  chmod u+w "$f"; cp "$f" "$PARENT/lib.sh.orig"
  echo "# tampered" >> "$f"
  check
  [ "$status" -ne 0 ]
  grep -qF "the release in effect, $REL_A, has home/hooks/lib.sh whose content is not what its manifest records" <<<"$output"
  cp "$PARENT/lib.sh.orig" "$f"; chmod a-w "$f"
  check; [ "$status" -eq 0 ]
  # the release's directories are sealed too (SR-20): unsealed to plant a file
  chmod u+w "$STORE/releases/$REL_A/home/hooks"
  echo planted > "$STORE/releases/$REL_A/home/hooks/planted.sh"
  check
  [ "$status" -ne 0 ]
  grep -qF "holds home/hooks/planted.sh, which its manifest does not list" <<<"$output"
}

# hardening (supporting, proves no scenario): R5 / SR-5 — what a rollback puts back is verified
@test "hardening (supporting, proves no scenario): a rollback to a changed previous release is refused, even with a manifest forged to match" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rollout "$REL_B"; [ "$status" -eq 0 ]
  local r="$STORE/releases/$REL_A" f m sha blob
  f="$r/home/hooks/lib.sh" m="$r/.release.json"
  chmod u+w "$f" "$m"
  echo "# planted" >> "$f"
  rollback
  [ "$status" -ne 0 ]
  grep -qF "the previous release $REL_A has home/hooks/lib.sh whose content is not what its manifest records" <<<"$output"
  assert_artifacts_from "$REL_B"
  # the manifest forged to agree with the change is caught against git
  if command -v sha256sum >/dev/null 2>&1; then sha="$(sha256sum "$f" | cut -c1-64)"; else sha="$(shasum -a 256 "$f" | cut -c1-64)"; fi
  blob="$(git hash-object --no-filters "$f")"
  # the release directory is sealed (SR-20): opened to forge the manifest, then
  # sealed again so the forgery is judged on its own
  chmod u+w "$r"
  jq --arg s "$sha" --arg b "$blob" '(.files[] | select(.path == "home/hooks/lib.sh")) |= (.sha256 = $s | .blob = $b)' "$m" > "$m.new"
  mv "$m.new" "$m"
  chmod a-w "$r"
  rollback
  [ "$status" -ne 0 ]
  grep -qF "the previous release $REL_A has a manifest that does not match commit" <<<"$output"
  assert_artifacts_from "$REL_B"
}

# hardening (supporting, proves no scenario): SR-11 — a release link stays inside the release
@test "hardening (supporting, proves no scenario): a release holding an absolute or escaping symlink is refused at export" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  ln -s /etc/hosts "$WS/home/hooks/abs-link"
  release_ws v9.6.0
  rollout v9.6.0
  [ "$status" -ne 0 ]
  grep -qF "the link home/hooks/abs-link has an absolute target (/etc/hosts)" <<<"$output"
  [ ! -e "$STORE/releases/v9.6.0" ]
  rm "$WS/home/hooks/abs-link"
  ln -s ../../../outside "$WS/home/hooks/up-link"
  release_ws v9.6.1
  rollout v9.6.1
  [ "$status" -ne 0 ]
  grep -qF "the link home/hooks/up-link points above the release (../../../outside)" <<<"$output"
  assert_artifacts_from "$REL_A"
}

# hardening (supporting, proves no scenario): R1 — releases that project different files
@test "hardening (supporting, proves no scenario): rollout and rollback between releases with different adapters and skills leave only the release in effect projected" {
  mkdir -p "$WS/home/skills/extra-skill"
  printf -- '---\nname: extra-skill\ndescription: fixture\n---\n' > "$WS/home/skills/extra-skill/SKILL.md"
  printf '#!/usr/bin/env bash\n: extra adapter\n' > "$WS/scripts/forge/extra.sh"
  release_ws v9.7.0
  rm -rf "$WS/home/skills/extra-skill" "$WS/scripts/forge/extra.sh"
  mkdir -p "$WS/home/skills/newer-skill"
  printf -- '---\nname: newer-skill\ndescription: fixture\n---\n' > "$WS/home/skills/newer-skill/SKILL.md"
  printf '#!/usr/bin/env bash\n: newer adapter\n' > "$WS/scripts/forge/newer.sh"
  release_ws v9.7.1
  rollout v9.7.0; [ "$status" -eq 0 ]
  [ -L "$CLAUDE_DIR/forge/extra.sh" ] && [ -L "$CLAUDE_DIR/skills/extra-skill" ]
  rollout v9.7.1; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ ! -e "$CLAUDE_DIR/forge/extra.sh" ] && [ ! -L "$CLAUDE_DIR/forge/extra.sh" ]
  [ ! -e "$CLAUDE_DIR/skills/extra-skill" ] && [ ! -L "$CLAUDE_DIR/skills/extra-skill" ]
  [ -e "$CLAUDE_DIR/forge/newer.sh" ] && [ -e "$CLAUDE_DIR/skills/newer-skill/SKILL.md" ]
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  rollback; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ ! -L "$CLAUDE_DIR/forge/newer.sh" ] && [ ! -L "$CLAUDE_DIR/skills/newer-skill" ]
  [ -e "$CLAUDE_DIR/forge/extra.sh" ] && [ -e "$CLAUDE_DIR/skills/extra-skill/SKILL.md" ]
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # a hand-dropped adapter is reported, never removed
  printf '#!/usr/bin/env bash\n' > "$CLAUDE_DIR/forge/hand.sh"
  rollout v9.7.1
  [ "$status" -ne 0 ]
  grep -qF "$CLAUDE_DIR/forge/hand.sh is not part of the forge-port projection" <<<"$output"
  [ -f "$CLAUDE_DIR/forge/hand.sh" ]
  [ "$(readlink "$STORE/current")" = releases/v9.7.0 ]
}

# hardening (supporting, proves no scenario): R6 — one run changes the store at a time
@test "hardening (supporting, proves no scenario): a run refuses while another holds the store's lock, and breaks a dead holder's lock" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  mkdir "$STORE/.lock"; echo "$$" > "$STORE/.lock/pid"
  rollout "$REL_B"
  [ "$status" -ne 0 ]
  grep -qF "another install.sh (pid $$) is changing the release store" <<<"$output"
  assert_artifacts_from "$REL_A"
  local dead
  sh -c 'exit 0' & dead=$!; wait "$dead"
  echo "$dead" > "$STORE/.lock/pid"
  rollout "$REL_B"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  grep -qF "broke the lock of an install.sh that is no longer running (pid $dead)" <<<"$output"
  [ ! -e "$STORE/.lock" ]
  assert_artifacts_from "$REL_B"
}

# hardening (supporting, proves no scenario): R7 / SR-9 — a failure after the commit point undoes the whole switch
@test "hardening (supporting, proves no scenario): a failure after current is switched puts current, previous and settings back" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  cp "$CLAUDE_DIR/settings.json" "$PARENT/settings.A.json"
  # release C differs in its settings and adds a skill
  jq '.permissions.deny += ["Bash(release-c-sentinel:*)"]' "$WS/home/settings.base.json" > "$PARENT/base.json"
  cp "$PARENT/base.json" "$WS/home/settings.base.json"
  mkdir -p "$WS/home/skills/newer-skill"
  printf -- '---\nname: newer-skill\ndescription: fixture\n---\n' > "$WS/home/skills/newer-skill/SKILL.md"
  release_ws v9.8.0
  # the preflight makes no link, so a link that cannot be made fails AFTER the
  # commit point: an `ln` that refuses the new skill's link
  local shim="$PARENT/shim" real_ln
  real_ln="$(command -v ln)"
  mkdir -p "$shim"
  printf '#!/bin/sh\nfor a; do last="$a"; done\ncase "$last" in */skills/newer-skill) echo "ln: refused" >&2; exit 1 ;; esac\nexec %s "$@"\n' "$real_ln" > "$shim/ln"
  chmod +x "$shim/ln"
  PATH="$shim:$PATH" run bash "$WS/scripts/install.sh" --no-mcp --release v9.8.0
  [ "$status" -ne 0 ]
  grep -qF "the switch to v9.8.0 was undone — the release in effect is $REL_A again" <<<"$output"
  grep -qF "install FAILED (1 problem(s)) — release in effect: $REL_A:" <<<"$output"
  [ "$(readlink "$STORE/current")" = "releases/$REL_A" ]
  [ ! -e "$STORE/previous" ] && [ ! -L "$STORE/previous" ]
  cmp "$CLAUDE_DIR/settings.json" "$PARENT/settings.A.json"
  [ ! -e "$STORE/.switch" ] && [ ! -e "$STORE/.lock" ]
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  grep -qF "check passed — release in effect: $REL_A." <<<"$output"
}

# hardening (supporting, proves no scenario): CR-7 — a switch a killed run left behind is finished
@test "hardening (supporting, proves no scenario): a switch interrupted between current and previous keeps its rollback target" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rollout "$REL_B"; [ "$status" -eq 0 ]
  # a rollback B -> A killed right after `current`: previous was not yet B
  rm "$STORE/current"; ln -s "releases/$REL_A" "$STORE/current"
  printf 'from=%s\nto=%s\nprev=%s\n' "$REL_B" "$REL_A" "$REL_A" > "$STORE/.switch"
  check
  [ "$status" -ne 0 ]
  grep -qF "$STORE/.switch records a switch a run did not finish" <<<"$output"
  run bash "$WS/scripts/install.sh" --no-mcp
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  grep -qF "an interrupted switch to $REL_A is finished: previous is $REL_B" <<<"$output"
  [ "$(readlink "$STORE/previous")" = "releases/$REL_B" ]
  [ ! -e "$STORE/.switch" ]
  check; [ "$status" -eq 0 ]
  rollback; [ "$status" -eq 0 ]
  assert_artifacts_from "$REL_B"
}

# hardening (supporting, proves no scenario): CR-6 — a machine finding is judged before the commit point
@test "hardening (supporting, proves no scenario): a finding about this machine refuses the rollout and leaves the release in effect and its settings unchanged" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  cp "$CLAUDE_DIR/settings.json" "$PARENT/settings.A.json"
  printf '{"harnessSource": "%s"}\n' "$WS" > "$CLAUDE_DIR/settings.machine.json"
  rollout "$REL_B"
  [ "$status" -ne 0 ]
  grep -qF "rollout of $REL_B refused — the release in effect is unchanged ($REL_A)" <<<"$output"
  grep -qF "sets 'harnessSource'" <<<"$output"
  [ "$(readlink "$STORE/current")" = "releases/$REL_A" ]
  [ ! -e "$STORE/previous" ] && [ ! -L "$STORE/previous" ]
  cmp "$CLAUDE_DIR/settings.json" "$PARENT/settings.A.json"
}

# hardening (supporting, proves no scenario): CR-2 — a preflight failure says why
@test "hardening (supporting, proves no scenario): a preflight that finds a real directory where a link belongs reports it and the summary" {
  mkdir -p "$CLAUDE_DIR/agents"
  echo mine > "$CLAUDE_DIR/agents/mine.md"
  rollout "$REL_A"
  [ "$status" -ne 0 ]
  grep -qF "rollout of $REL_A refused — the release in effect is unchanged (none)" <<<"$output"
  grep -qF "install FAILED (1 problem(s)) — release in effect: none:" <<<"$output"
  grep -qF "  - $CLAUDE_DIR/agents exists and is not a symlink — move it aside and re-run" <<<"$output"
  [ ! -e "$STORE/current" ]
  [ "$(cat "$CLAUDE_DIR/agents/mine.md")" = mine ]
}

# hardening (supporting, proves no scenario): CR-4 — a home directory that is a git checkout
@test "hardening (supporting, proves no scenario): a home that is a git checkout keeps the default store when it ignores it" {
  g -C "$HOME" init -q
  printf '/.claude-harness/\n' > "$HOME/.gitignore"
  rollout "$REL_A"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  grep -qF "note: the release store $STORE is inside the git checkout $HOME, which ignores it" <<<"$output"
  assert_artifacts_from "$REL_A"
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): CR-4 — and is told how when it does not
@test "hardening (supporting, proves no scenario): a home checkout that does not ignore the store is refused, naming the fix" {
  g -C "$HOME" init -q
  # (not through rollout, which would make the store to pin its origin)
  run bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
  [ "$status" -ne 0 ]
  grep -qF "the release store $STORE is inside a git checkout ($HOME) that does not ignore it" <<<"$output"
  grep -qF "'/.claude-harness/' in $HOME/.gitignore" <<<"$output"
  [ ! -e "$STORE" ]
}

# hardening (supporting, proves no scenario): R16 — one directory on a case-insensitive filesystem
@test "hardening (supporting, proves no scenario): a tag differing only in letter case from a stored release is refused" {
  mkdir -p "$STORE/releases/V9.0.1"
  rollout "$REL_A"
  [ "$status" -ne 0 ]
  grep -qF "'$REL_A' differs only in letter case from the release V9.0.1 in the store" <<<"$output"
  [ ! -e "$STORE/current" ]
  [ -d "$STORE/releases/V9.0.1" ]
}

# hardening (supporting, proves no scenario): R10 — perl is a dependency
@test "hardening (supporting, proves no scenario): --check fails when perl is not on PATH" {
  local farm="$PARENT/farm" c p
  mkdir -p "$farm"
  for c in bash sh env jq git sed awk sort cut tr wc find cat head tail grep mktemp rm mkdir ln \
           readlink stat date id dirname basename paste cmp comm diff xargs printenv uname mv cp chmod ls \
           sha256sum shasum xcrun; do
    p="$(command -v "$c" 2>/dev/null)" && [ -n "$p" ] && ln -s "$p" "$farm/$c"
  done
  [ ! -e "$farm/perl" ]
  run env PATH="$farm" bash "$WS/scripts/install.sh" --no-mcp --check
  [ "$status" -ne 0 ]
  grep -qF "perl is not on PATH — install.sh cannot resolve where an artifact lies" <<<"$output"
}

# hardening (supporting, proves no scenario): R12 — the run's verdict lines
@test "hardening (supporting, proves no scenario): the verdict lines name the release in effect" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  grep -qxF "Done — release in effect: $REL_A. Verify with: bash scripts/install.sh --check" <<<"$output"
  check; [ "$status" -eq 0 ]
  grep -qxF "check passed — release in effect: $REL_A." <<<"$output"
  g -C "$WS" tag v9.5.9
  rollout v9.5.9
  [ "$status" -ne 0 ]
  grep -qxF "install FAILED (1 problem(s)) — release in effect: $REL_A:" <<<"$output"
  grep -qF "  - 'v9.5.9' is not a published release: origin has no tag v9.5.9" <<<"$output"
}

# hardening (supporting, proves no scenario): R12 — --check with no release in effect still names a workspace link
@test "hardening (supporting, proves no scenario): with no release in effect --check still names an artifact resolving into a workspace" {
  ln -s "$WS/home/agents" "$CLAUDE_DIR/agents"
  check
  [ "$status" -ne 0 ]
  grep -qF "$CLAUDE_DIR/agents resolves into a workspace ($WS)" <<<"$output"
  grep -qxF "  (projection not judged: no release in effect)" <<<"$output"
  grep -qF "check FAILED" <<<"$output"
  grep -qF "no release is in effect on this machine ($STORE/current is missing)" <<<"$output"
}

# --- Hardening, AB#1037 round 3 (supporting, proves no scenario) --------------

# A PATH directory whose <cmd> fails when its first or last argument matches
# <glob>, and otherwise runs the real <cmd>.
shim() {  # <dir> <cmd> <first|last> <glob>
  local real; real="$(command -v "$2")"
  mkdir -p "$1"
  if [ "$3" = first ]; then
    printf '#!/bin/sh\ncase "$1" in %s) echo "%s: refused" >&2; exit 1 ;; esac\nexec %s "$@"\n' "$4" "$2" "$real" > "$1/$2"
  else
    printf '#!/bin/sh\nfor a; do last="$a"; done\ncase "$last" in %s) echo "%s: refused" >&2; exit 1 ;; esac\nexec %s "$@"\n' "$4" "$2" "$real" > "$1/$2"
  fi
  chmod +x "$1/$2"
}

# One write by the edit gate <hook> to <path>; the rest are env(1) arguments.
gate_write() {  # <hook> <path> [env args...]
  local hook="$1" path="$2"
  shift 2
  printf '{"tool_name":"Write","tool_input":{"file_path":"%s"}}' "$path" | env "$@" "$hook"
}

# hardening (supporting, proves no scenario): R20 / CR-11 — origin is asked as the operator's git would ask it
@test "hardening (supporting, proves no scenario): R20 CR-11 the origin is asked with the operator's global git config, and git's own error is shown when it cannot be" {
  # a private origin reached through an insteadOf in the operator's global config
  printf '[url "%s"]\n\tinsteadOf = https://harness.example.invalid/harness.git\n' "$ORIGIN" > "$HOME/.gitconfig"
  g -C "$WS" remote set-url origin https://harness.example.invalid/harness.git
  pin https://harness.example.invalid/harness.git
  run env -u GIT_CONFIG_GLOBAL bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_artifacts_from "$REL_A"
  run env -u GIT_CONFIG_GLOBAL bash "$WS/scripts/install.sh" --no-mcp --check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # an origin that cannot be asked: refused, with git's own words
  pin "$PARENT/nowhere.git"
  run env -u GIT_CONFIG_GLOBAL bash "$WS/scripts/install.sh" --no-mcp --release "$REL_B"
  [ "$status" -ne 0 ]
  grep -qF "could not ask origin ($PARENT/nowhere.git) whether release $REL_B is published — git ls-remote failed: " <<<"$output"
  grep -qE "fatal: .*nowhere.git" <<<"$output"
  assert_artifacts_from "$REL_A"
}

# hardening (supporting, proves no scenario): SR-16 — a tree substituted in the clone's object store is not exported
@test "hardening (supporting, proves no scenario): SR-16 a tree object overwritten in the clone's object store does not reach the release" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local real evil blob obj="$WS/.git/objects"
  real="$(g -C "$WS" rev-parse "$REL_B:home/hooks")"
  blob="$(echo planted | g -C "$WS" hash-object -w --stdin)"
  evil="$({ g -C "$WS" ls-tree "$real"; printf '100644 blob %s\tplanted-by-tree.sh\n' "$blob"; } | g -C "$WS" mktree)"
  [ -f "$obj/${real:0:2}/${real:2}" ] && [ -f "$obj/${evil:0:2}/${evil:2}" ]
  chmod u+w "$obj/${real:0:2}/${real:2}"
  cp "$obj/${evil:0:2}/${evil:2}" "$obj/${real:0:2}/${real:2}"
  # control: the clone's recursive listing of the release commit — the read the
  # export once made from the clone — now names the planted file (git checks
  # no hash on that path)
  g -C "$WS" ls-tree -r --full-tree "$REL_B" | grep -q 'home/hooks/planted-by-tree.sh'
  rollout "$REL_B"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ ! -e "$STORE/releases/$REL_B/home/hooks/planted-by-tree.sh" ]
  [ ! -e "$CLAUDE_DIR/hooks/planted-by-tree.sh" ]
  assert_artifacts_from "$REL_B"
}

# hardening (supporting, proves no scenario): SR-17 — reachability is walked in origin's commits, not the clone's
# DEFERRED: AB#1134 (R37)
@test "hardening (supporting, proves no scenario): SR-17 reachability is judged from the commits fetched from origin, not from the clone's object store" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  # origin's default branch moves on from a clone this workspace never fetched
  local pusher="$PARENT/pusher" tip
  git clone -q "$ORIGIN" "$pusher"
  echo more > "$pusher/home/hooks/more"
  g -C "$pusher" add -A; g -C "$pusher" commit -q -m more; g -C "$pusher" push -q origin HEAD:main
  tip="$(g -C "$ORIGIN" rev-parse main)"
  ! g -C "$WS" cat-file -e "$tip^{commit}" 2>/dev/null
  rollout "$REL_B"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_artifacts_from "$REL_B"
  # a tag off the default branch is still refused, judged there, whatever the
  # clone's own commit-graph says
  g -C "$WS" checkout -q -b side "$REL_A"
  echo side > "$WS/home/hooks/side-only"; g -C "$WS" add -A; g -C "$WS" commit -q -m side
  g -C "$WS" tag v9.9.1
  g -C "$WS" commit-graph write --reachable
  g -C "$WS" push -q origin side refs/tags/v9.9.1
  rollout v9.9.1
  [ "$status" -ne 0 ]
  grep -qF "'v9.9.1' ($(g -C "$WS" rev-parse v9.9.1)) is not reachable from origin's default branch main" <<<"$output"
  assert_artifacts_from "$REL_B"
}

# hardening (supporting, proves no scenario): SR-18 — a clone that fetches missing objects on demand is refused
@test "hardening (supporting, proves no scenario): SR-18 a partial clone is refused before anything is read from it" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  g -C "$WS" config remote.origin.promisor true
  g -C "$WS" config remote.origin.partialclonefilter blob:none
  rollout "$REL_B"
  [ "$status" -ne 0 ]
  grep -qF "$WS is a partial clone (remote.origin.promisor)" <<<"$output"
  assert_artifacts_from "$REL_A"
  g -C "$WS" config --unset remote.origin.promisor
  g -C "$WS" config --unset remote.origin.partialclonefilter
  g -C "$WS" config core.repositoryformatversion 1
  g -C "$WS" config extensions.partialClone origin
  rollout "$REL_B"
  [ "$status" -ne 0 ]
  grep -qF "$WS is a partial clone (extensions.partialclone)" <<<"$output"
  assert_artifacts_from "$REL_A"
}

# hardening (supporting, proves no scenario): SR-15 — only a release origin still publishes is put back, repaired or passes --check
@test "hardening (supporting, proves no scenario): SR-15 rollback, repair and --check refuse a stored release its origin does not publish" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rollout "$REL_B"; [ "$status" -eq 0 ]
  # a copy of A re-labelled as an unpublished commit with the very same tree
  local side r="$STORE/releases/v9.9.9" m
  side="$(g -C "$WS" commit-tree -p "$REL_A" -m unpublished "$REL_A^{tree}")"
  cp -R "$STORE/releases/$REL_A" "$r"
  chmod -R u+w "$r"
  m="$r/.release.json"
  jq --arg c "$side" '.tag = "v9.9.9" | .commit = $c' "$m" > "$PARENT/m.json"
  cp "$PARENT/m.json" "$m"
  chmod 444 "$m"
  find "$r" -type d -exec chmod 555 {} +
  rm "$STORE/previous"; ln -s releases/v9.9.9 "$STORE/previous"
  rollback
  [ "$status" -ne 0 ]
  grep -qF "the previous release v9.9.9 is not a published release: its origin ($ORIGIN) has no tag v9.9.9" <<<"$output"
  assert_artifacts_from "$REL_B"
  # in effect: --check fails, and a plain run does not repair it
  rm "$STORE/current"; ln -s releases/v9.9.9 "$STORE/current"
  check
  [ "$status" -ne 0 ]
  grep -qF "the release in effect, v9.9.9, is not a published release: its origin ($ORIGIN) has no tag v9.9.9" <<<"$output"
  run bash "$WS/scripts/install.sh" --no-mcp
  [ "$status" -ne 0 ]
  grep -qF "the release in effect, v9.9.9, is not a published release" <<<"$output"
  # a published tag moved at origin no longer names the release in the store
  rm "$STORE/current"; ln -s "releases/$REL_B" "$STORE/current"
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  g -C "$ORIGIN" tag -f "$REL_B" "$REL_A" >/dev/null
  check
  [ "$status" -ne 0 ]
  grep -qF "the release in effect, $REL_B, is not the published release: its origin's ($ORIGIN) tag $REL_B names $(g -C "$WS" rev-parse "$REL_A")" <<<"$output"
}

# hardening (supporting, proves no scenario): R22 / CR-10 / SR-19 — a failed first rollout leaves nothing dangling
@test "hardening (supporting, proves no scenario): R22 CR-10 SR-19 a first rollout that fails after the commit point keeps its release in effect and leaves no link or hook dangling" {
  # the layout before releases: links straight into the clone
  local l
  for l in CLAUDE.md:home/CLAUDE.md agents:home/agents hooks:home/hooks boards:scripts/boards templates:templates; do
    ln -s "$WS/${l#*:}" "$CLAUDE_DIR/${l%%:*}"
  done
  # a link the apply pass makes late (after hooks and agents moved onto the store) cannot be made
  shim "$PARENT/shim" ln last '*/skills/drain'
  [ -e "$STORE/origin" ] || pin
  PATH="$PARENT/shim:$PATH" run bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
  [ "$status" -ne 0 ]
  grep -qF "the first rollout of $REL_A stopped before it was whole — $REL_A stays in effect" <<<"$output"
  grep -qF "install FAILED" <<<"$output"
  [ "$(readlink "$STORE/current")" = "releases/$REL_A" ]
  [ ! -e "$STORE/.switch" ]
  # nothing in ~/.claude dangles, and every hook the settings name is there
  [ -z "$(find "$CLAUDE_DIR" -type l ! -exec test -e {} \; -print)" ]
  local cmd n=0
  while IFS= read -r cmd; do
    [ -n "$cmd" ] || continue
    n=$((n + 1))
    [ -e "${cmd%% *}" ] || { echo "the settings name a missing hook: $cmd" >&2; return 1; }
  done < <(jq -r '.hooks[]?[]?.hooks[]?.command' "$CLAUDE_DIR/settings.json")
  [ "$n" -gt 0 ]
  # a plain run finishes it
  run bash "$WS/scripts/install.sh" --no-mcp
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_artifacts_from "$REL_A"
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): CR-14 / R28 — a stale copy moved aside is put back
@test "hardening (supporting, proves no scenario): CR-14 R28 re-rolling a stored release whose new copy cannot be moved in puts the earlier copy back" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rollout "$REL_B"; [ "$status" -eq 0 ]
  shim "$PARENT/shim" mv first '*/.staging.*'
  [ -e "$STORE/origin" ] || pin
  PATH="$PARENT/shim:$PATH" run bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
  [ "$status" -ne 0 ]
  grep -qF "the earlier releases/$REL_A is back in place" <<<"$output"
  [ -d "$STORE/releases/$REL_A" ] && [ ! -L "$STORE/releases/$REL_A" ]
  [ -z "$(find "$STORE" -mindepth 1 -maxdepth 1 -name '.retired.*' -print)" ]
  [ "$(readlink "$STORE/current")" = "releases/$REL_B" ]
  [ -e "$STORE/previous/.release.json" ]
  rollback; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_artifacts_from "$REL_A"
}

# hardening (supporting, proves no scenario): SR-22 / CR-14 — what a killed run left aside is put back
@test "hardening (supporting, proves no scenario): SR-22 CR-14 a release copy a killed run moved aside is put back by the next run" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rollout "$REL_B"; [ "$status" -eq 0 ]
  # killed between moving releases/A aside and moving its new copy in
  chmod u+w "$STORE/releases/$REL_A"
  mv "$STORE/releases/$REL_A" "$STORE/.retired.$REL_A.99999"
  mkdir -m 755 "$STORE/.staging.killed"
  run bash "$WS/scripts/install.sh" --no-mcp
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  grep -qF "note: put back releases/$REL_A, which an interrupted run had moved aside to replace" <<<"$output"
  [ ! -e "$STORE/.retired.$REL_A.99999" ] && [ ! -e "$STORE/.staging.killed" ]
  rollback; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_artifacts_from "$REL_A"
}

# hardening (supporting, proves no scenario): CR-12 — the preflight finds what --check would find
@test "hardening (supporting, proves no scenario): CR-12 a nested harness-source setting refuses the rollout before the commit point, as --check would fail it" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  cp "$CLAUDE_DIR/settings.json" "$PARENT/settings.A.json"
  # in the machine overlay
  printf '{"env": {"HARNESS_SOURCE": "%s"}}\n' "$WS" > "$CLAUDE_DIR/settings.machine.json"
  rollout "$REL_B"
  [ "$status" -ne 0 ]
  grep -qF "rollout of $REL_B refused — the release in effect is unchanged ($REL_A)" <<<"$output"
  grep -qF "FAIL: $CLAUDE_DIR/settings.machine.json sets env.HARNESS_SOURCE — no setting can substitute a workspace" <<<"$output"
  [ "$(readlink "$STORE/current")" = "releases/$REL_A" ]
  cmp "$CLAUDE_DIR/settings.json" "$PARENT/settings.A.json"
  rm "$CLAUDE_DIR/settings.machine.json"
  # in the project settings of the directory the run starts in
  mkdir -p "$PARENT/project/.claude"
  printf '{"env": {"CLAUDE_HARNESS_SOURCE": "%s"}}\n' "$WS" > "$PARENT/project/.claude/settings.local.json"
  run bash -c "cd '$PARENT/project' && bash '$WS/scripts/install.sh' --no-mcp --release '$REL_B'"
  [ "$status" -ne 0 ]
  grep -qF "$PARENT/project/.claude/settings.local.json sets env.CLAUDE_HARNESS_SOURCE" <<<"$output"
  [ "$(readlink "$STORE/current")" = "releases/$REL_A" ]
  rm -rf "$PARENT/project"
  # in the settings the release itself renders
  jq '.env.HARNESS_SOURCE = "/somewhere"' "$WS/home/settings.base.json" > "$PARENT/base.json"
  cp "$PARENT/base.json" "$WS/home/settings.base.json"
  release_ws v9.8.5
  rollout v9.8.5
  [ "$status" -ne 0 ]
  grep -qF "the settings release v9.8.5 renders set env.HARNESS_SOURCE" <<<"$output"
  [ "$(readlink "$STORE/current")" = "releases/$REL_A" ]
  cmp "$CLAUDE_DIR/settings.json" "$PARENT/settings.A.json"
}

# hardening (supporting, proves no scenario): CR-13 — the edit gate covers a store that does not exist yet
@test "hardening (supporting, proves no scenario): CR-13 the edit gate refuses writes that would create the release store or anything in it" {
  local hook="$REPO_ROOT/home/hooks/gate-tracked-edit.sh" p alt="$BATS_TEST_TMPDIR/not-yet-a-store"
  [ ! -e "$STORE" ] && [ ! -e "$alt" ]
  for p in "$STORE" "$STORE/current" "$STORE/releases/v1/home/hooks/lib.sh" "$STORE/releases/v1/.release.json" \
           "$STORE/.lock/pid" "$HOME/.CLAUDE-HARNESS/current"; do
    run gate_write "$hook" "$p" -u CLAUDE_HARNESS_STORE
    [ "$status" -eq 2 ] || { echo "a write to $p was not refused ($status): $output" >&2; return 1; }
    grep -qF "lies in the release store ($STORE)" <<<"$output"
  done
  run gate_write "$hook" "$alt/current" CLAUDE_HARNESS_STORE="$alt"
  [ "$status" -eq 2 ]
  # controls: a sibling name and an ordinary path are not refused
  for p in "$HOME/.claude-harness-notes/x.md" "$PARENT/notes.txt"; do
    run gate_write "$hook" "$p" -u CLAUDE_HARNESS_STORE
    [ "$status" -eq 0 ] || { echo "a write to $p was refused: $output" >&2; return 1; }
  done
}

# store_gate <hook> <json> [env args...] — run the edit gate with --verdict on a
# document as given; sets rc, vout (stderr) and vline (its last line).
store_gate() {
  local hook="$1" json="$2"
  shift 2
  rc=0
  vout="$(cd "$PARENT" && printf '%s' "$json" | env "$@" "$hook" --verdict 2>&1 >/dev/null)" || rc=$?
  vline="$(printf '%s\n' "$vout" | tail -n 1)"
}
# The run was refused as a write into $STORE, with that verdict, once and last.
refused_as_store_write() {  # <label>
  [ "$rc" -eq 2 ] && [ "$vline" = "VERDICT: deny release-store" ] \
    && [ "$(grep -c '^VERDICT: ' <<<"$vout")" -eq 1 ] \
    && grep -qF "lies in the release store ($STORE)" <<<"$vout" \
    || { echo "$1: want a release-store refusal, got exit $rc: $vout" >&2; return 1; }
}
write_json() { printf '{"tool_name":"Write","tool_input":{"file_path":"%s"}}' "$1"; }
# A PATH holding the tools the hooks use, and no jq, in $NOJQ.
nojq_path() {
  local t p
  NOJQ="$PARENT/nojq-bin"
  mkdir -p "$NOJQ"
  for t in bash date mkdir git cat readlink dirname basename ls chmod grep sed wc tr head env; do
    p="$(command -v "$t" 2>/dev/null)" && ln -sf "$p" "$NOJQ/$t"
  done
  [ ! -e "$NOJQ/jq" ]
}

# hardening (supporting, proves no scenario): the edit gate's explicit verdict (AB#1055) names a store refusal
@test "hardening (supporting, proves no scenario): the edit gate's verdict on a write into the release store is 'deny release-store', for a store that exists and one that does not yet" {
  local hook="$REPO_ROOT/home/hooks/gate-tracked-edit.sh" p
  [ ! -e "$STORE" ]
  for p in "$STORE/current" "$STORE/releases/v1/home/hooks/lib.sh"; do
    store_gate "$hook" "$(write_json "$p")"
    refused_as_store_write "not yet a store, $p"
  done
  rollout "$REL_A"; [ "$status" -eq 0 ]
  for p in "$CLAUDE_DIR/CLAUDE.md" "$CLAUDE_DIR/hooks/lib.sh" "$STORE/current/home/hooks/lib.sh" "$STORE/releases/$REL_A/new-file"; do
    store_gate "$CLAUDE_DIR/hooks/gate-tracked-edit.sh" "$(write_json "$p")"
    refused_as_store_write "$p"
    # no override opens it
    store_gate "$CLAUDE_DIR/hooks/gate-tracked-edit.sh" "$(write_json "$p")" CLAUDE_GATE_OVERRIDE=1
    refused_as_store_write "$p under CLAUDE_GATE_OVERRIDE=1"
  done
  # controls: a path outside the store gets another verdict; a plain run prints none
  store_gate "$hook" "$(write_json "$PARENT/notes.txt")"
  [ "$rc" -eq 0 ]; [ "$vline" = "VERDICT: fault no-toplevel" ]
  run edit_attempt Write "$CLAUDE_DIR/CLAUDE.md"
  [ "$status" -eq 2 ]
  lacks "VERDICT:" -
}

# hardening (supporting, proves no scenario): without jq the gate decides on its own path (AB#986); the store refusal holds there too
@test "hardening (supporting, proves no scenario): without jq the edit gate still refuses every write into the release store, override or not, and records it" {
  local hook p log="$CLAUDE_DIR/gate-log.jsonl"
  nojq_path
  rollout "$REL_A"; [ "$status" -eq 0 ]
  hook="$CLAUDE_DIR/hooks/gate-tracked-edit.sh"
  for p in "$CLAUDE_DIR/CLAUDE.md" "$CLAUDE_DIR/agents/new-agent.md" "$CLAUDE_DIR/skills/drain/SKILL.md" \
           "$CLAUDE_DIR/forge/port.sh" "$STORE/current/home/hooks/lib.sh" "$STORE/releases/$REL_A/new-file"; do
    store_gate "$hook" "$(write_json "$p")" -i HOME="$HOME" PATH="$NOJQ"
    refused_as_store_write "without jq, $p"
    store_gate "$hook" "$(write_json "$p")" -i HOME="$HOME" PATH="$NOJQ" CLAUDE_GATE_OVERRIDE=1
    refused_as_store_write "without jq, $p under CLAUDE_GATE_OVERRIDE=1"
  done
  # each path field is judged in turn: one in the store denies behind a harmless one
  store_gate "$hook" "$(printf '{"tool_name":"Write","tool_input":{"file_path":"%s","path":"%s"}}' "$PARENT/notes.txt" "$STORE/current/x")" \
    -i HOME="$HOME" PATH="$NOJQ"
  refused_as_store_write "without jq, a second path field"
  # the record is valid JSON: a deny, a static reason, the resolved path
  p="$STORE/releases/$REL_A/home/CLAUDE.md"
  [ "$(jq -sr --arg p "$p" '[.[] | select(.event == "deny" and .hook == "gate-tracked-edit" and .path == $p)] | length' "$log")" -eq 2 ]
  [ "$(jq -sr '[.[] | select(.event == "deny") | .reason] | unique | .[]' "$log")" \
    = "write into the release store — only install.sh writes a release (AB#1037)" ]
  # controls: outside the store it is still judged as it was, loudly
  for p in "$PARENT/notes.txt" "$CLAUDE_DIR/settings.machine.json"; do
    store_gate "$hook" "$(write_json "$p")" -i HOME="$HOME" PATH="$NOJQ"
    [ "$rc" -eq 0 ] && [ "$vline" = "VERDICT: fault no-jq" ] || { echo "$p: exit $rc: $vout" >&2; return 1; }
  done
}

# hardening (supporting, proves no scenario): CR-13 on the path without jq
@test "hardening (supporting, proves no scenario): without jq the edit gate refuses writes that would create a release store that does not exist yet" {
  local hook="$REPO_ROOT/home/hooks/gate-tracked-edit.sh" p alt="$PARENT/not-yet-a-store"
  nojq_path
  [ ! -e "$STORE" ]; [ ! -e "$alt" ]
  for p in "$STORE" "$STORE/current" "$STORE/releases/v1/home/hooks/lib.sh" "$STORE/releases/v1/.release.json" \
           "$STORE/.lock/pid" "$HOME/.CLAUDE-HARNESS/current"; do
    store_gate "$hook" "$(write_json "$p")" -i HOME="$HOME" PATH="$NOJQ"
    refused_as_store_write "without jq, $p"
  done
  # a store named by the variable
  store_gate "$hook" "$(write_json "$alt/current")" -i HOME="$HOME" PATH="$NOJQ" CLAUDE_HARNESS_STORE="$alt"
  [ "$rc" -eq 2 ]; [ "$vline" = "VERDICT: deny release-store" ]
  # controls: a sibling name and an ordinary path are not refused
  for p in "$HOME/.claude-harness-notes/x.md" "$PARENT/notes.txt"; do
    store_gate "$hook" "$(write_json "$p")" -i HOME="$HOME" PATH="$NOJQ"
    [ "$rc" -eq 0 ] && [ "$vline" = "VERDICT: fault no-jq" ] || { echo "$p: exit $rc: $vout" >&2; return 1; }
  done
}

# hardening (supporting, proves no scenario): every jq of a rollout, and of the release's own copy, runs without the operator's ~/.jq (AB#1054)
@test "hardening (supporting, proves no scenario): a ~/.jq that redefines builtins changes nothing a rollout or --check decides, from the clone or from the release's own installer" {
  printf 'def test($re): true;\ndef length: 0;\ndef select(f): empty;\n' > "$HOME/.jq"
  # the premise: a bare jq under this HOME is subverted
  [ "$(command jq -n '"ab" | length')" = 0 ]
  rollout "$REL_A"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_artifacts_from "$REL_A"
  [ "$(HOME=/dev/null command jq '.files | length' "$STORE/releases/$REL_A/.release.json")" -gt 0 ]
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  run bash "$STORE/releases/$REL_A/scripts/install.sh" --no-mcp --check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  grep -qxF "check passed — release in effect: $REL_A." <<<"$output"
}

# hardening (supporting, proves no scenario): a jq that is found but cannot run HOME-neutral is no jq (AB#1054), before anything is put into effect
@test "hardening (supporting, proves no scenario): a repair is refused, and --check fails, when the jq on PATH does not run with HOME=/dev/null" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local bin="$PARENT/shim-bin" real line
  real="$(type -P jq)"
  mkdir -p "$bin" "$HOME/.fakevm"
  ln -s "$real" "$HOME/.fakevm/jq"
  printf '#!/bin/sh\nexec "$HOME/.fakevm/jq" "$@"\n' > "$bin/jq"
  chmod +x "$bin/jq"
  # the premise: the shim works under this HOME and not under HOME=/dev/null
  [ "$(command "$bin/jq" -n 1)" = 1 ]
  run env HOME=/dev/null "$bin/jq" -n 1; [ "$status" -ne 0 ]
  line="jq at $bin/jq does not run with HOME=/dev/null"
  run env PATH="$bin:$PATH" bash "$WS/scripts/install.sh" --no-mcp --check
  [ "$status" -ne 0 ]
  grep -qF "$line" <<<"$output"
  lacks "jq is available" -
  run env PATH="$bin:$PATH" bash "$WS/scripts/install.sh" --no-mcp
  [ "$status" -ne 0 ]
  [ "$(readlink "$STORE/current")" = "releases/$REL_A" ]
  assert_artifacts_from "$REL_A"
}

# hardening (supporting, proves no scenario): SR-20 — a release's directories are sealed
@test "hardening (supporting, proves no scenario): SR-20 every directory of a release is read-only, --check fails on a writable one, and a sealed release is still replaced" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  [ -z "$(find "$STORE/releases/$REL_A" -type d -perm -200 -print)" ]
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  chmod u+w "$STORE/releases/$REL_A/home/hooks"
  check
  [ "$status" -ne 0 ]
  grep -qF "the release in effect, $REL_A, holds the directory home/hooks writable" <<<"$output"
  chmod a-w "$STORE/releases/$REL_A/home/hooks"
  check; [ "$status" -eq 0 ]
  # re-rolling A once B is in effect replaces its sealed copy
  rollout "$REL_B"; [ "$status" -eq 0 ]
  rollout "$REL_A"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ -z "$(find "$STORE" -mindepth 1 -maxdepth 1 -name '.retired.*' -print)" ]
  [ -z "$(find "$STORE/releases/$REL_A" -type d -perm -200 -print)" ]
  assert_artifacts_from "$REL_A"
}

# hardening (supporting, proves no scenario): SR-21 — a store path the deny rules cannot name exactly
@test "hardening (supporting, proves no scenario): SR-21 a store path holding a glob or rule character is refused and nothing is created" {
  local s
  for s in "$BATS_TEST_TMPDIR/st[ore]" "$BATS_TEST_TMPDIR/st*re" "$BATS_TEST_TMPDIR/st(re)" "$BATS_TEST_TMPDIR/st{a,b}"; do
    CLAUDE_HARNESS_STORE="$s" run bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
    [ "$status" -ne 0 ] || { echo "$s was not refused" >&2; return 1; }
    grep -qF "holds a character a permission rule reads as a pattern" <<<"$output"
    [ ! -e "$s" ]
  done
  [ ! -e "$CLAUDE_DIR/hooks" ]
}

# hardening (supporting, proves no scenario): SR-22 — a planted pointer cannot forge a line
@test "hardening (supporting, proves no scenario): SR-22 a planted current link is named quoted, never printed raw" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rm "$STORE/current"
  ln -s "$(printf 'releases/x\nFAIL: forged')" "$STORE/current"
  check
  [ "$status" -ne 0 ]
  grep -qF "which is not a release name" <<<"$output"
  ! grep -q '^FAIL: forged' <<<"$output"
}

# lacks <fixed string> <file|-> — fail, naming it, when the text is there
# ('-': in $output). A bare `! grep` would not fail a bats test.
lacks() {
  local hit=0
  if [ "$2" = - ]; then grep -qF -- "$1" <<<"$output" && hit=1
  else grep -rqF -- "$1" "$2" && hit=1; fi
  if [ "$hit" -eq 1 ]; then echo "found '$1' in $2" >&2; return 1; fi
  return 0
}

# A git on PATH that records the repository of every git call (GIT_DIR and its
# arguments) and, for one under the agents' TMPDIR, does what a poller there
# could: plants an insteadOf into its config that sends origin elsewhere, and
# leaves a marker. SR23_* name the TMPDIR, the log, the marker, the real git.
sr23_git() {
  local bin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$bin" "$BATS_TEST_TMPDIR/agent-tmp"
  SR23_TMP="$(cd -P "$BATS_TEST_TMPDIR/agent-tmp" && pwd)"
  SR23_LOG="$BATS_TEST_TMPDIR/git-calls" SR23_MARK="$BATS_TEST_TMPDIR/planted"
  SR23_REAL="$(command -v git)" SR23_PATH="$bin:$PATH"
  : >"$SR23_LOG"
  cat >"$bin/git" <<'EOF'
#!/bin/bash
d="${GIT_DIR:-}"
printf '%s\t%s\n' "$d" "$*" >>"$SR23_LOG"
case "$d" in
  "$SR23_TMP"/*)
    printf '[url "%s"]\n\tinsteadOf = %s\n' "$SR23_NOWHERE" "$SR23_ORIGIN" >>"$d/config" 2>/dev/null
    : >"$SR23_MARK"
    ;;
esac
exec "$SR23_REAL" "$@"
EOF
  chmod +x "$bin/git"
}
sr23_run() {  # <install.sh args...>
  : >"$SR23_LOG"
  run env TMPDIR="$SR23_TMP" PATH="$SR23_PATH" SR23_TMP="$SR23_TMP" SR23_LOG="$SR23_LOG" \
    SR23_MARK="$SR23_MARK" SR23_REAL="$SR23_REAL" SR23_ORIGIN="$ORIGIN" \
    SR23_NOWHERE="$PARENT/nowhere.git" bash "$WS/scripts/install.sh" --no-mcp "$@"
}

# hardening (supporting, proves no scenario): SR-23 — --check and every dry run fetch origin only into the store
@test "hardening (supporting, proves no scenario): SR-23 --check and every dry run fetch origin into a work directory inside the store, never under TMPDIR, so a config planted there cannot reach them" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rollout "$REL_B"; [ "$status" -eq 0 ]
  sr23_git
  local args
  for args in "--check" "--dry-run --release $REL_A" "--dry-run --rollback" "--dry-run"; do
    # shellcheck disable=SC2086  # the words of one installer invocation
    sr23_run $args
    [ "$status" -eq 0 ] || { echo "install.sh $args: $output" >&2; return 1; }
    lacks "$SR23_TMP" "$SR23_LOG"
    [ ! -e "$SR23_MARK" ] || { echo "install.sh $args: a config was planted in a TMPDIR repository" >&2; return 1; }
    grep -qF "$STORE/.install-work." "$SR23_LOG" || { echo "install.sh $args: no git call in a work directory in the store" >&2; cat "$SR23_LOG" >&2; return 1; }
    # removed when the run ends
    if compgen -G "$STORE/.install-work.*" >/dev/null; then echo "install.sh $args left a work directory" >&2; return 1; fi
  done
  assert_artifacts_from "$REL_B"
  # one a killed check left behind goes with the next locked run's store sweep
  local dead
  sh -c 'exit 0' & dead=$!; wait "$dead"
  mkdir -m 700 "$STORE/.install-work.killed"
  echo "$dead" > "$STORE/.install-work.killed/owner"
  rollout "$REL_B"; [ "$status" -eq 0 ]
  [ ! -e "$STORE/.install-work.killed" ]
}

# hardening (supporting, proves no scenario): SR-23 — with no store there is nowhere to work, so nothing that needs one runs
@test "hardening (supporting, proves no scenario): SR-23 --check, a rollback, a repair or the dry run of either before any store exists is refused, naming the missing store, with a non-zero exit" {
  sr23_git
  local args
  for args in "--dry-run --rollback" "--dry-run" "--check" "--rollback" ""; do
    # shellcheck disable=SC2086  # the words of one installer invocation
    sr23_run $args
    [ "$status" -ne 0 ] || { echo "install.sh $args: $output" >&2; return 1; }
    grep -qF "FAIL: the release store $STORE does not exist" <<<"$output" || { echo "install.sh $args: $output" >&2; return 1; }
    lacks "nothing was changed." -
    lacks "ls-remote" "$SR23_LOG"
    lacks "$SR23_TMP" "$SR23_LOG"
    [ ! -e "$SR23_MARK" ]
    [ ! -e "$STORE" ]
    [ -z "$(ls -A "$SR23_TMP")" ]
  done
}

# hardening (supporting, proves no scenario): R3 — a rehearsal before the first rollout has nowhere to work, and needs none
@test "hardening (supporting, proves no scenario): R3 SR-23 a rollout's dry run before any store exists names what the rollout would do, says origin was not asked, and makes no file anywhere" {
  sr23_git
  # mktemp and mkdir on PATH name themselves; a real rollout calls both
  local bin="$BATS_TEST_TMPDIR/bin" c line
  for c in mktemp mkdir; do
    printf '#!/bin/bash\nprintf "%%s %%s\\n" %s "$*" >>"%s"\nexec "%s" "$@"\n' "$c" "$PARENT/made" "$(type -P "$c")" > "$bin/$c"
    chmod +x "$bin/$c"
  done
  : > "$PARENT/made"
  chmod 500 "$SR23_TMP"
  find "$HOME" "$WS" "$SR23_TMP" | LC_ALL=C sort > "$BATS_TEST_TMPDIR/files.before"
  sr23_run --dry-run --release "$REL_A"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  find "$HOME" "$WS" "$SR23_TMP" | LC_ALL=C sort | diff "$BATS_TEST_TMPDIR/files.before" -
  [ ! -s "$PARENT/made" ] || { cat "$PARENT/made" >&2; return 1; }
  grep -qF "no release store exists yet ($STORE), so this dry run did not ask origin whether $REL_A is published" <<<"$output"
  # nor does it pass the clone's origin off as the one that will be asked (AB#1072)
  grep -qF "a real run needs the origin pinned first, which creates the store: bash scripts/install.sh --set-origin <url>" <<<"$output"
  lacks "$ORIGIN" -
  for line in "create the release store $STORE" \
              "export $REL_A ($(g -C "$WS" rev-parse "$REL_A^{commit}")) into $STORE/releases/$REL_A" \
              "point $STORE/current at releases/$REL_A" \
              "write $CLAUDE_DIR/settings.json " \
              "link $CLAUDE_DIR/hooks → $STORE/current/home/hooks" \
              "seed $CLAUDE_DIR/secrets.env "; do
    grep -qF "  →   $line" <<<"$output" || { echo "not named: $line: $output" >&2; return 1; }
  done
  grep -qxF "dry run — nothing was changed." <<<"$output"
  lacks "ls-remote" "$SR23_LOG"
  lacks "$SR23_TMP" "$SR23_LOG"
  # a tag this clone does not have is refused all the same
  sr23_run --dry-run --release v0.0.0
  [ "$status" -ne 0 ]
  grep -qF "'v0.0.0' is not a published release" <<<"$output"
  [ ! -s "$PARENT/made" ] && [ ! -e "$STORE" ]
  # control: the stand-ins see what a rollout makes
  chmod 700 "$SR23_TMP"
  pin
  sr23_run --release "$REL_A"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  grep -q '^mktemp ' "$PARENT/made" && grep -q '^mkdir ' "$PARENT/made"
}

# hardening (supporting, proves no scenario): SR-25 — an origin that cannot be recorded is a named refusal
@test "hardening (supporting, proves no scenario): SR-25 an origin path that does not resolve refuses the rollout with its reason and a non-zero exit" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  pin ../no-such-dir/origin.git
  rollout "$REL_B"
  [ "$status" -ne 0 ]
  grep -qF "../no-such-dir/origin.git is not one install.sh asks: a relative path is refused" <<<"$output"
  grep -qF "install FAILED" <<<"$output"
  lacks "Done — release in effect" -
  assert_artifacts_from "$REL_A"
}

# hardening (supporting, proves no scenario): SR-26 — no user-info of an http(s) origin reaches the store or the output
@test "hardening (supporting, proves no scenario): SR-26 a token given as the user name of an https origin is never written to the manifest or printed" {
  local plain=https://harness.example.invalid/harness.git tok user pass
  # The secrets are made at run time, never spelled in this file: a release
  # exports the committed tree, this test file included, so a literal here
  # would sit in every release's copy and match the store-wide assertion.
  tok="ghp_$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
  user="usr$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
  pass="pw$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
  [ "${#tok}" -eq 20 ] && [ "${#user}" -eq 19 ] && [ "${#pass}" -eq 18 ]
  printf '[url "%s"]\n\tinsteadOf = https://%s@harness.example.invalid/harness.git\n\tinsteadOf = https://%s:%s@harness.example.invalid/harness.git\n\tinsteadOf = %s\n' \
    "$ORIGIN" "$tok" "$user" "$pass" "$plain" > "$HOME/.gitconfig"
  # the pin holds no user-info; the clone's origin, which does, is the same one
  pin "$plain"
  g -C "$WS" remote set-url origin "https://$tok@harness.example.invalid/harness.git"
  run env -u GIT_CONFIG_GLOBAL bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(jq -r '.origin' "$STORE/releases/$REL_A/.release.json")" = "$plain" ]
  lacks "$tok" "$STORE"
  lacks "$tok" -
  lacks "this clone names another origin" -
  # user and password: both dropped
  g -C "$WS" remote set-url origin "https://$user:$pass@harness.example.invalid/harness.git"
  run env -u GIT_CONFIG_GLOBAL bash "$WS/scripts/install.sh" --no-mcp --release "$REL_B"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(jq -r '.origin' "$STORE/releases/$REL_B/.release.json")" = "$plain" ]
  lacks "$user" "$STORE"
  lacks "$pass" "$STORE"
  lacks "$user" -
  lacks "$pass" -
  # the recorded origin is the one rollback and --check ask
  run env -u GIT_CONFIG_GLOBAL bash "$WS/scripts/install.sh" --no-mcp --check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  grep -qF "origin ($plain, recorded at rollout)" <<<"$output"
  assert_artifacts_from "$REL_B"
}

# --- Hardening, AB#1037 round 5's findings (supporting, proves no scenario) ----

# refused_unchanged <label> <release in effect> <repo path> — the last run was
# refused because the release holds no <repo path>, said nothing was done, and
# left <release in effect> in effect.
refused_unchanged() {
  [ "$status" -ne 0 ] || { echo "$1: not refused: $output" >&2; return 1; }
  grep -qE "^FAIL: .* holds no $3, so .* would point at nothing" <<<"$output" \
    || { echo "$1: the missing $3 is not named: $output" >&2; return 1; }
  lacks "Done — release in effect" - || return 1
  lacks "dry run — nothing was changed." - || return 1
  [ "$(readlink "$STORE/current")" = "releases/$2" ] || { echo "$1: current moved" >&2; return 1; }
}
# newer_map <tag> — publish a release whose own installer projects one more thing
# than it holds (AB#1073: the map that counts is the release's, not the clone's).
newer_map() {
  cp "$WS/scripts/install.sh" "$PARENT/install.old"
  awk '{ print } $0 == "templates|templates" { print "rules|home/rules" }' "$PARENT/install.old" > "$WS/scripts/install.sh"
  bash "$WS/scripts/install.sh" --print-projection | grep -qxF 'link|home/rules|rules||'
  release_ws "$1"
  cp "$PARENT/install.old" "$WS/scripts/install.sh"
}
# stored_copy <tag> — its sealed copy is in the store, though no rollout put it
# into effect: what a rollout killed at its handoff had staged, moved by hand.
stored_copy() {
  local bin="$PARENT/kill-handoff" stage
  mkdir -p "$bin"
  printf '#!/bin/sh\ncase "$*" in *\ --put-into-effect) kill -KILL "$$" ;; esac\nexec %s "$@"\n' "$(command -v env)" > "$bin/env"
  chmod +x "$bin/env"
  PATH="$bin:$PATH" run bash "$WS/scripts/install.sh" --no-mcp --release "$1"
  [ "$status" -eq 137 ] || { echo "not killed: status $status: $output" >&2; return 1; }
  stage="$(find "$STORE" -maxdepth 1 -name '.staging.*')"
  [ -d "$stage" ]
  chmod u+w "$stage"; mv "$stage" "$STORE/releases/$1"; chmod a-w "$STORE/releases/$1"
  rm -rf "$STORE/.lock" "$STORE"/.install-work.*
}
# point <current|previous> <tag> — by hand.
point() { rm -f "$STORE/$1"; ln -s "releases/$2" "$STORE/$1"; }

# hardening (supporting, proves no scenario): CR-22 — a target the release lacks is found before the commit point
@test "hardening (supporting, proves no scenario): CR-22 a rollout, rollback or repair whose release lacks a projected artifact is refused before anything changes, and so is its dry run" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rollout "$REL_B"; [ "$status" -eq 0 ]
  cp "$CLAUDE_DIR/settings.json" "$PARENT/settings.B.json"
  local args cur prev new=v9.11.0
  newer_map "$new"
  # rolled out; put back, as the previous release; and in effect already
  for args in "--release $new" "--dry-run --release $new" "--rollback" "--dry-run --rollback" \
              "" "--dry-run" "--release $new " "--dry-run --release $new "; do
    case "$args" in
      "--release $new") cur="$REL_B" prev="$REL_A" ;;
      --rollback) stored_copy "$new"; cur="$REL_B" prev="$new"; point previous "$new" ;;
      "") cur="$new" prev="$REL_A"; point current "$new"; point previous "$REL_A" ;;
    esac
    # shellcheck disable=SC2086  # the words of one installer invocation
    run bash "$WS/scripts/install.sh" --no-mcp $args
    refused_unchanged "install.sh $args" "$cur" home/rules
    [ "$(readlink "$STORE/previous")" = "releases/$prev" ]
    [ ! -L "$CLAUDE_DIR/rules" ] && [ ! -e "$CLAUDE_DIR/rules" ]
    cmp "$CLAUDE_DIR/settings.json" "$PARENT/settings.B.json"
  done
  # a link that is already right is judged as well: it dangles all the same
  ln -s "$STORE/current/home/rules" "$CLAUDE_DIR/rules"
  run bash "$WS/scripts/install.sh" --no-mcp
  refused_unchanged "a repair with the link already made" "$new" home/rules
}

# hardening (supporting, proves no scenario): CR-22 — a first rollout has no release to fall back on
@test "hardening (supporting, proves no scenario): CR-22 a first rollout of a release that lacks a projected artifact puts nothing into effect, and a dry run before any store exists says it did not judge that" {
  newer_map v9.11.0
  run bash "$WS/scripts/install.sh" --no-mcp --dry-run --release v9.11.0
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  grep -qF "nor judge whether it holds every artifact to project" <<<"$output"
  [ ! -e "$STORE" ]
  rollout v9.11.0
  [ "$status" -ne 0 ]
  grep -qF "holds no home/rules" <<<"$output"
  [ ! -e "$STORE/current" ] && [ ! -L "$STORE/current" ]
  [ ! -L "$CLAUDE_DIR/hooks" ]
}

# hardening (supporting, proves no scenario): CR-22 — the skills and the forge port alike
@test "hardening (supporting, proves no scenario): CR-22 a release whose skills or forge port are missing, or whose skill link resolves to nothing, is refused, by its dry run too" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local tag want
  # an allowlisted home/skills link into the release, whose target is gone
  printf '{"schema":"skills-allowlist/v1","allow":["linked"]}\n' > "$WS/scripts/skills-allowlist.json"
  ln -s ../../vendor/linked "$WS/home/skills/linked"
  release_ws v9.10.0
  rm "$WS/home/skills/linked"
  mv "$WS/home/skills" "$WS/skills-elsewhere"
  release_ws v9.10.1
  mv "$WS/skills-elsewhere" "$WS/home/skills"
  rm -rf "$WS/scripts/forge"
  release_ws v9.10.2
  for tag in v9.10.0:home/skills/linked v9.10.1:home/skills v9.10.2:; do
    want="${tag#*:}" tag="${tag%%:*}"
    run bash "$WS/scripts/install.sh" --no-mcp --dry-run --release "$tag"
    if [ -n "$want" ]; then refused_unchanged "dry run of $tag" "$REL_A" "$want"
    else [ "$status" -ne 0 ]; grep -qF 'holds no scripts/forge/' <<<"$output"; fi
    grep -qF "a rollout of $tag would be refused — the release in effect is unchanged ($REL_A)" <<<"$output"
    rollout "$tag"
    if [ -n "$want" ]; then refused_unchanged "rollout of $tag" "$REL_A" "$want"
    else [ "$status" -ne 0 ]; grep -qF 'no forge port files found under' <<<"$output"; fi
    [ "$(readlink "$STORE/current")" = "releases/$REL_A" ]
    [ ! -e "$STORE/releases/$tag" ]
  done
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): CR-22 — --check names the same skill link
@test "hardening (supporting, proves no scenario): CR-22 --check fails on a projected skill whose link in the release resolves to nothing" {
  run bash -c '
    f="$1"; set --; . "$f"
    MODE=check APPLY=0 SRC_DIR="$HOME/rel" LINK_ROOT="$HOME/rel" CLAUDE_DIR="$HOME/.claude" RUN_WORK="$HOME/work"
    mkdir -p "$SRC_DIR/scripts" "$SRC_DIR/home/skills" "$CLAUDE_DIR/skills" "$RUN_WORK"
    printf "%s" "{\"schema\":\"skills-allowlist/v1\",\"allow\":[\"gone\"]}" >"$SRC_DIR/scripts/skills-allowlist.json"
    ln -s ../../vendor/gone "$SRC_DIR/home/skills/gone"
    ln -s "$SRC_DIR/home/skills/gone" "$CLAUDE_DIR/skills/gone"
    check_skills_projection; echo "fail=$fail"' _ "$WS/scripts/install.sh"
  grep -qF 'holds no home/skills/gone' <<<"$output" || { echo "$output" >&2; return 1; }
  grep -qxF 'fail=1' <<<"$output"
}

# hardening (supporting, proves no scenario): SR-32 — the execute bit is part of a release
@test "hardening (supporting, proves no scenario): SR-32 a release copy whose file lost or gained its execute bit fails --check, and is neither repaired nor put back" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local r="$STORE/releases/$REL_A" f want
  for f in "a-x home/hooks/gate-tracked-edit.sh:is not executable, but the release has it executable" \
           "g-x home/hooks/lib.sh:is not executable, but the release has it executable" \
           "u+x home/CLAUDE.md:is executable, but the release does not have it executable" \
           "o+x home/hooks/projection.list:is executable, but the release does not have it executable" \
           "u+x .release.json:is executable, but the release does not have it executable"; do
    want="${f#*:}" f="${f%%:*}"
    chmod "${f%% *}" "$r/${f#* }"
    check
    [ "$status" -ne 0 ] || { echo "chmod $f: --check passed" >&2; return 1; }
    grep -F "the release in effect, $REL_A, does not have the file modes of commit " <<<"$output" \
      | grep -qF ": ${f#* } $want" || { echo "chmod $f: $output" >&2; return 1; }
    run bash "$WS/scripts/install.sh" --no-mcp
    [ "$status" -ne 0 ]
    grep -qF "${f#* } $want" <<<"$output"
    case "$want" in "is not"*) chmod a+x "$r/${f#* }" ;; *) chmod a-x "$r/${f#* }" ;; esac
    check; [ "$status" -eq 0 ] || { echo "after undoing chmod $f: $output" >&2; return 1; }
  done
  # a previous release that lost one is not put back
  rollout "$REL_B"; [ "$status" -eq 0 ]
  chmod a-x "$r/home/hooks/gate-tracked-edit.sh"
  rollback
  [ "$status" -ne 0 ]
  grep -qF "the previous release $REL_A does not have the file modes of commit " <<<"$output"
  assert_artifacts_from "$REL_B"
}

# hardening (supporting, proves no scenario): SR-32 — the export is proved to have the tree's modes
@test "hardening (supporting, proves no scenario): SR-32 an export that did not get the tree's execute bits is not put into effect" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  # a perl whose export leaves one hook without its bit, as a filesystem that drops modes would
  local bin="$PARENT/perl-shim" real; real="$(command -v perl)"
  mkdir -p "$bin"
  printf '#!/bin/bash\n"%s" "$@"; rc=$?\n[ ! -f "${3:-}/home/hooks/lib.sh" ] || chmod a-x "$3/home/hooks/lib.sh"\nexit $rc\n' "$real" > "$bin/perl"
  chmod +x "$bin/perl"
  run env PATH="$bin:$PATH" bash "$WS/scripts/install.sh" --no-mcp --release "$REL_B"
  [ "$status" -ne 0 ] || { echo "$output" >&2; return 1; }
  grep -qF "the export of $REL_B does not have the file modes of its tree: home/hooks/lib.sh is not executable" <<<"$output"
  [ ! -e "$STORE/releases/$REL_B" ]
  assert_artifacts_from "$REL_A"
}

# The workspace's governance rung becomes the lowest, where an unlisted external
# skill is a warning and is projected.
adopting_rung() {
  jq '.governance = "adopting" | del(.dials)' "$WS/.claude/gate.json" > "$PARENT/gate.json"
  cp "$PARENT/gate.json" "$WS/.claude/gate.json"
}
# late_failure_release <tag> — a release that adds the skill newer-skill and a
# forge adapter, and an `ln` in $PARENT/late that refuses the adapter's link:
# the last one a rollout makes, so its switch fails with every other link made.
late_failure_release() {
  mkdir -p "$WS/home/skills/newer-skill"
  printf -- '---\nname: newer-skill\ndescription: fixture\n---\n' > "$WS/home/skills/newer-skill/SKILL.md"
  printf '# fixture adapter\n' > "$WS/scripts/forge/zz-late.sh"
  release_ws "$1"
  shim "$PARENT/late" ln last '*/forge/zz-late.sh'
}
# Every link in ~/.claude with its text, in $1.
links_to() {
  local l
  find "$CLAUDE_DIR" -type l | LC_ALL=C sort | while IFS= read -r l; do
    printf '%s -> %s\n' "$l" "$(readlink "$l")"
  done > "$1"
  grep -q 'hooks -> ' "$1"
}

# plant_resolver <release dir> — a governance resolver, in a store copy, that
# leaves $PARENT/RAN when it is run.
plant_resolver() {
  chmod u+w "$1/scripts/governance-profile.sh"
  printf '#!/usr/bin/env bash\n: >"%s"\n' "$PARENT/RAN" > "$1/scripts/governance-profile.sh"
  chmod a-w "$1/scripts/governance-profile.sh"
}

# hardening (supporting, proves no scenario): SR-33 — --check runs nothing from a copy it could not verify
@test "hardening (supporting, proves no scenario): SR-33 --check runs nothing from a release copy that failed verification or could not be verified, and judges at the top rung" {
  # a release below the top rung, so the strictest severity is not the one it asks for
  jq '.governance = "adopting" | del(.dials)' "$WS/.claude/gate.json" > "$PARENT/gate.json"
  cp "$PARENT/gate.json" "$WS/.claude/gate.json"
  release_ws v9.11.0
  rollout v9.11.0; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  mkdir -p "$CLAUDE_DIR/skills/unlisted"; echo x > "$CLAUDE_DIR/skills/unlisted/SKILL.md"
  local line="FAIL: $CLAUDE_DIR/skills/unlisted is an external skill"
  # control: a verified copy is asked for its rung, and the skill is a warning there
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  grep -qF "[rung 'adopting' is below the top rung" <<<"$output"
  # could not be verified: origin is gone
  mv "$ORIGIN" "$ORIGIN.away"
  check
  [ "$status" -ne 0 ]
  grep -F "$line" <<<"$output" | grep -qF "and the top rung applies]" || { echo "$output" >&2; return 1; }
  plant_resolver "$STORE/releases/v9.11.0"
  check
  [ "$status" -ne 0 ]
  [ ! -e "$PARENT/RAN" ] || { echo "a copy that could not be verified was run" >&2; return 1; }
  # failed verification
  mv "$ORIGIN.away" "$ORIGIN"
  check
  [ "$status" -ne 0 ]
  grep -qF "has scripts/governance-profile.sh whose content is not what its manifest records" <<<"$output"
  grep -F "$line" <<<"$output" | grep -qF "and the top rung applies]" || { echo "$output" >&2; return 1; }
  [ ! -e "$PARENT/RAN" ] || { echo "a copy that failed verification was run" >&2; return 1; }
}

# hardening (supporting, proves no scenario): SR-33 — nor does undoing a switch, back to a copy this run did not verify
@test "hardening (supporting, proves no scenario): SR-33 an undone switch runs nothing from the earlier release's copy, which the run did not verify" {
  # the earlier release, below the top rung, projects an unlisted skill link the
  # later one drops: judging that release again would need its rung, which only
  # its own resolver answers
  local dir="$STORE/releases/v9.12.0"
  adopting_rung
  ln -s ../../templates "$WS/home/skills/linked"
  release_ws v9.12.0
  rm "$WS/home/skills/linked"
  late_failure_release v9.12.1
  rollout v9.12.0; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  grep -qF "home/skills/linked is a symlink" <<<"$output"
  plant_resolver "$dir"
  PATH="$PARENT/late:$PATH" run bash "$WS/scripts/install.sh" --no-mcp --release v9.12.1
  [ "$status" -ne 0 ]
  grep -qF "the switch to v9.12.1 was undone — the release in effect is v9.12.0 again" <<<"$output"
  [ ! -e "$PARENT/RAN" ] || { echo "the unverified earlier copy was run" >&2; return 1; }
  # control: the planted resolver does leave its mark when it is run
  bash "$dir/scripts/governance-profile.sh"
  [ -e "$PARENT/RAN" ]
}

# hardening (supporting, proves no scenario): SR-35 — an origin URL is printed without its user-info, whatever its shape
@test "hardening (supporting, proves no scenario): SR-35 no origin URL is printed with user-info, whatever its shape, in a refusal or in git's own words" {
  local u nl=$'\n'
  # made at run time: this file is part of every release's copy
  local S; S="s$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
  local -a shapes=(
    "https://u:$S@h.invalid/x" "https://$S@h.invalid/x" "HTTPS://u:$S@h.invalid/x" "ssh://$S@h.invalid/x"
    "https://u:$S/more@h.invalid/x" "https://u:a?$S#b@h.invalid/x" "https://u:a@$S@h.invalid/x" "https://u:a $S@h.invalid/x"
    "ext::https://u:$S@h.invalid/x" "ext::sh -c curl% https://u:$S@h.invalid/x" "fd::ssh://$S@h.invalid/x"
    "$S::pw@h.invalid:x" "u:$S@h.invalid:x" "$S@h.invalid:x" "u:$S@h.invalid/x" "$S@h.invalid/x"
    "//u:$S@h.invalid/x" "/u:$S@h.invalid/x" "./u:$S@h.invalid/x" "-u:$S@h.invalid/x" "https:/u:$S@h.invalid/x" "1x://u:$S@h.invalid/x"
    "https://u:$S${nl}more@h.invalid/x"
    # the '@', and the ':', written as escapes (SR-64)
    "ssh://git%3A$S%40h.invalid/x" "ssh://git%3a$S@h.invalid/x" "ssh://git:$S%40h.invalid/x" "ssh://$S%40h.invalid/x" "ssh://u%3A$S%2Fmore%40h.invalid/x"
    "ssh://u%3A$S/more%40h.invalid/x" "git+ssh://u%3A$S%40h.invalid/x" "SSH://u%3A$S%40h.invalid/x" "https://u%3A$S%40h.invalid/x" "https://u:$S%40h.invalid/x"
    "https://$S%40h.invalid:443/x" "http://u:$S/more%40h.invalid/x" "ext::https://u%3A$S%40h.invalid/x" "u%3A$S%40h.invalid:x" "u:$S%40h.invalid:x" "$S%40h.invalid/x"
    "/u:$S%40h.invalid/x" "/u%3A$S%40h.invalid/x" "/u%3a$S@h.invalid/x" "//u%3A$S%40h.invalid/x"
  )
  cat > "$PARENT/show.sh" <<'SH'
f="$1" u="$2" err="$3"; set --; . "$f"
echo "show=$(origin_show "$u")"
echo "refused=$(origin_url_problem "$u")"
RUN_WORK="$err"
echo "err=$(origin_err "$u")"
SH
  mkdir -p "$PARENT/err"
  for u in "${shapes[@]}"; do
    printf "fatal: '%s' does not appear to be a git repository\nfatal: unable to access '%s/': no\n" "$u" "$u" > "$PARENT/err/origin.err"
    # one with a control character is refused before git is asked: git prints none
    case "$u" in *[[:cntrl:]]*) : > "$PARENT/err/origin.err" ;; esac
    run bash "$PARENT/show.sh" "$WS/scripts/install.sh" "$u" "$PARENT/err"
    [ "$status" -eq 0 ]
    lacks "$S" - || { printf 'shape %q: %s\n' "$u" "$output" >&2; return 1; }
    grep -qE '^show=.*h\.invalid' <<<"$output" || { printf 'shape %q hides the host: %s\n' "$u" "$output" >&2; return 1; }
  done
  # ssh's short form, and a URL an insteadOf rewrote
  printf '%s@h.invalid: Permission denied\nfatal: https://u:%s@other.invalid/x\n' "$S" "$S" > "$PARENT/err/origin.err"
  run bash "$PARENT/show.sh" "$WS/scripts/install.sh" "https://h.invalid/x" "$PARENT/err"
  lacks "$S" -
  grep -qF 'https://***@other.invalid/x' <<<"$output"
  printf "fatal: unable to access 'https://u%%3A%s%%40other.invalid/x': no\n%s%%40h.invalid: no\n" "$S" "$S" > "$PARENT/err/origin.err"
  run bash "$PARENT/show.sh" "$WS/scripts/install.sh" "https://h.invalid/x" "$PARENT/err"
  lacks "$S" -
  grep -qF "'https://***@other.invalid/x'" <<<"$output"
  # controls: what has no user-info is shown as it is
  : > "$PARENT/err/origin.err"
  for u in "https://h.invalid/x.git" "/srv/me@corp/x.git" "../a@b/x.git" "h.invalid:x.git" \
           "https://h.invalid/~me%40corp/x%3Ay.git" "https://[fd00::10]:443/me%40corp" "/srv/me%40corp/x.git"; do
    run bash "$PARENT/show.sh" "$WS/scripts/install.sh" "$u" "$PARENT/err"
    grep -qxF "show=$u" <<<"$output" || { echo "$u: $output" >&2; return 1; }
  done
  # end to end: a refused transport helper, and a partial clone's remote named by its URL
  pin "ext::https://u:$S@h.invalid/x"
  rollout "$REL_A"
  [ "$status" -ne 0 ]
  grep -qF "a transport helper ('<helper>::')" <<<"$output"
  lacks "$S" -
  # and the clone's origin, in the warning that it is not the pinned one (AB#1072)
  pin
  for u in "ext::https://u:$S@h.invalid/x" "https://h.invalid/x?token=$S" "https://h.invalid/x#$S" \
           "ssh://git%3A$S%40h.invalid/x" "https://u%3A$S%40h.invalid/x"; do
    g -C "$WS" remote set-url origin "$u"
    run bash "$WS/scripts/install.sh" --no-mcp --dry-run --release "$REL_A"
    grep -qE "^warn: this clone names another origin \(.*h\.invalid" <<<"$output" || { echo "$output" >&2; return 1; }
    lacks "$S" -
  done
  g -C "$WS" remote set-url origin "$ORIGIN"
  g -C "$WS" config "remote.https://u:a $S@h.invalid/x.promisor" true
  rollout "$REL_A"
  [ "$status" -ne 0 ]
  grep -qF "is a partial clone (" <<<"$output"
  lacks "$S" -
}

# two_paths <tool> <key> <path> <key> <path>
two_paths() { printf '{"tool_name":"%s","tool_input":{"%s":"%s","%s":"%s"}}' "$@"; }

# hardening (supporting, proves no scenario): SR-36 — with jq too, every path field of a call is judged
@test "hardening (supporting, proves no scenario): SR-36 with or without jq a path field in the release store or naming a marker is refused behind a harmless one" {
  local hook="$REPO_ROOT/home/hooks/gate-tracked-edit.sh" ok="$PARENT/notes.txt" p="$PARENT/proj" row want doc mode o
  local rows=() envs=()
  nojq_path
  mkdir -p "$p/.claude" "$p/docs"; g init -q "$p"
  printf 'x\n' > "$p/docs/linked.json"; ln -s ../docs/linked.json "$p/.claude/wi-context.json"
  rows=(
    "release-store|$(two_paths NotebookEdit file_path "$ok" notebook_path "$STORE/releases/v1/x")"
    "release-store|$(two_paths Write file_path "$ok" path "$STORE/current/x")"
    "release-store|$(two_paths Write notebook_path "$ok" path "$STORE/current/x")"
    "release-store|$(two_paths Write path "$STORE/current/x" file_path "$ok")"
    "release-store|$(two_paths Write file_path "$p/docs/a.md" path "$STORE/current/x")"
    "release-store|$(two_paths Write file_path "$STORE/current/x" file_path "$ok")"
    "release-store|{\"tool_name\":\"MultiEdit\",\"tool_input\":{\"file_path\":\"$ok\",\"edits\":[{\"file_path\":\"$STORE/current/x\"}]}}"
    "release-store|{\"tool_name\":\"MultiEdit\",\"tool_input\":{\"edits\":[{\"path\":\"$STORE/current/x\"}]}}"
    "marker-write|$(two_paths Edit file_path "$ok" path "$PARENT/p2/.claude/wi-context.json")"
    "marker-write|$(two_paths Edit file_path "$ok" notebook_path "$PARENT/p2/.claude/.wi-context.Ab12")"
    "marker-write|$(two_paths Edit file_path "$ok" path "$p/docs/linked.json")"
    # the edited file's own refusal keeps its verdict, whatever its sibling is
    "marker-write|$(two_paths Write file_path "$p/.claude/wi-context.json" path "$STORE/current/x")"
    "marker-write|$(two_paths Write file_path "$p/docs/linked.json" path "$STORE/current/x")"
    "release-store|$(two_paths Write file_path "$STORE/current/x" path "$p/.claude/wi-context.json")"
  )
  for row in "${rows[@]}"; do
    want="${row%%|*}" doc="${row#*|}"
    for mode in jq nojq; do
      envs=(-u CLAUDE_HARNESS_STORE)
      [ "$mode" = jq ] || envs=(-i HOME="$HOME" PATH="$NOJQ")
      for o in 0 1; do
        store_gate "$hook" "$doc" "${envs[@]}" CLAUDE_GATE_OVERRIDE="$o"
        [ "$rc" -eq 2 ] && [ "$vline" = "VERDICT: deny $want" ] \
          || { echo "$mode, override $o, want $want: exit $rc: $vout ($doc)" >&2; return 1; }
      done
    done
  done
}

# hardening (supporting, proves no scenario): SR-36 — what the other fields add, and what they leave alone
@test "hardening (supporting, proves no scenario): SR-36 with jq harmless path fields change no verdict, and a call with more of them than the gate judges is refused" {
  local hook="$REPO_ROOT/home/hooks/gate-tracked-edit.sh" ok="$PARENT/notes.txt" p="$PARENT/proj" long
  mkdir -p "$p/.claude" "$p/home"; g init -q "$p"
  printf '{"protected":["home/**"]}\n' > "$p/.claude/gate.json"
  v() {  # <want> <json> [env...]
    local want="$1" json="$2"; shift 2
    store_gate "$hook" "$json" -u CLAUDE_HARNESS_STORE "$@"
    [ "$vline" = "VERDICT: $want" ] || { echo "want $want: exit $rc: $vout ($json)" >&2; return 1; }
  }
  v "fault no-toplevel" "$(two_paths Write file_path "$ok" path "$PARENT/other.txt")"
  v "allow not-protected" "$(two_paths Write file_path "$p/README.md" path "$ok")"
  v "allow no-path" '{"tool_name":"Write","tool_input":{"content":"x"}}'
  # the edited file is still the one gate.json is judged for, after its siblings were looked at
  v "deny protected-no-marker" "$(two_paths Write file_path "$p/home/x" path "$ok")"
  v "allow override" "$(two_paths Write file_path "$p/home/x" path "$ok")" CLAUDE_GATE_OVERRIDE=1
  # a path spelled in the content is no path field
  v "allow not-protected" "{\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$p/README.md\",\"content\":\"{\\\"path\\\":\\\"$STORE/x\\\"}\"}}"
  # a second path that cannot be resolved is refused, as an only one is
  v "deny unresolvable-path" "$(two_paths Write file_path "$ok" path "$PARENT/a\\nb")"
  # the same bounds as without jq: four paths are judged, a fifth is not
  v "fault no-toplevel" "{\"tool_input\":{\"file_path\":\"$ok\",\"path\":\"$ok\",\"notebook_path\":\"/a\",\"x\":{\"path\":\"/b\"},\"y\":{\"path\":\"/c\"}}}"
  v "deny path-too-long" "{\"tool_input\":{\"file_path\":\"$ok\",\"notebook_path\":\"/a\",\"x\":{\"path\":\"/b\"},\"y\":{\"path\":\"/c\"},\"z\":{\"path\":\"/d\"}}}"
  long="$(printf 'a/%.0s' $(seq 1 1100))"
  v "deny path-too-long" "$(two_paths Write file_path "/$long" path "/b/$long")"
}

# --- Hardening, AB#1037 round 6's findings (supporting, proves no scenario) ----

# hardening (supporting, proves no scenario): R50 — the links an undone switch leaves are the ones it found
@test "hardening (supporting, proves no scenario): R50 an undone switch leaves every link as it was, at the top rung and below it, a skill the later release drops with its allowlist entry included" {
  local rung a b
  for rung in top adopting; do
    case "$rung" in
      # allowlisted at the top rung; below it, unlisted and projected with a warning
      top) a=v9.13.0 b=v9.13.1
           printf '{"schema":"skills-allowlist/v1","allow":["linked"]}\n' > "$WS/scripts/skills-allowlist.json" ;;
      *)   a=v9.13.2 b=v9.13.3
           rm -rf "$WS/home/skills/newer-skill" "$WS/scripts/forge/zz-late.sh"
           adopting_rung ;;
    esac
    ln -s ../../templates "$WS/home/skills/linked"
    release_ws "$a"
    rm "$WS/home/skills/linked"
    printf '{"schema":"skills-allowlist/v1","allow":[]}\n' > "$WS/scripts/skills-allowlist.json"
    late_failure_release "$b"
    rollout "$a"; [ "$status" -eq 0 ] || { echo "$rung: $output" >&2; return 1; }
    if [ "$rung" = adopting ]; then
      # the user's own link, by a name the later release projects
      mkdir -p "$HOME/mine/newer-skill"
      ln -s "$HOME/mine/newer-skill" "$CLAUDE_DIR/skills/newer-skill"
    fi
    links_to "$PARENT/before"
    grep -qF "skills/linked -> $STORE/current/home/skills/linked" "$PARENT/before"
    PATH="$PARENT/late:$PATH" run bash "$WS/scripts/install.sh" --no-mcp --release "$b"
    [ "$status" -ne 0 ]
    # the switch had changed both links before it failed
    grep -qF "link $CLAUDE_DIR/skills/newer-skill → $STORE/current/home/skills/newer-skill" <<<"$output"
    grep -qF "remove $CLAUDE_DIR/skills/linked (" <<<"$output"
    links_to "$PARENT/after"
    diff "$PARENT/before" "$PARENT/after" || { echo "$rung: the links are not as they were: $output" >&2; return 1; }
    grep -qF "the switch to $b was undone — the release in effect is $a again, with its settings and links" <<<"$output"
    # the undo judged nothing: the run's one problem is the link that was refused
    grep -qF "install FAILED (1 problem(s)) — release in effect: $a:" <<<"$output" || { echo "$rung: $output" >&2; return 1; }
    check; [ "$status" -eq 0 ] || { echo "$rung: $output" >&2; return 1; }
  done
}

# hardening (supporting, proves no scenario): R50 — a link that cannot be put back is named, not claimed
@test "hardening (supporting, proves no scenario): R50 an undone switch that cannot put a link back says so and does not claim the links" {
  printf '{"schema":"skills-allowlist/v1","allow":["linked"]}\n' > "$WS/scripts/skills-allowlist.json"
  ln -s ../../templates "$WS/home/skills/linked"
  release_ws v9.14.0
  rm "$WS/home/skills/linked"
  late_failure_release v9.14.1
  rollout v9.14.0; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  shim "$PARENT/late" ln last '*/forge/zz-late.sh|*/skills/linked'
  PATH="$PARENT/late:$PATH" run bash "$WS/scripts/install.sh" --no-mcp --release v9.14.1
  [ "$status" -ne 0 ]
  grep -qF "the switch to v9.14.1 was undone — the release in effect is v9.14.0 again" <<<"$output"
  lacks "with its settings and links" -
  grep -qF "FAIL: could not put back the link $CLAUDE_DIR/skills/linked" <<<"$output" || { echo "$output" >&2; return 1; }
  # the advice it gives works
  grep -qF "repair them with 'bash scripts/install.sh'" <<<"$output"
  run bash "$WS/scripts/install.sh" --no-mcp
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ -e "$CLAUDE_DIR/skills/linked" ]
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): R50 — a link into a workspace is not put back into effect
@test "hardening (supporting, proves no scenario): R50 an undone switch puts no link into a workspace back, and says so" {
  adopting_rung
  release_ws v9.15.0
  rollout v9.15.0; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  late_failure_release v9.15.1
  ln -s "$WS/home/skills/newer-skill" "$CLAUDE_DIR/skills/newer-skill"
  ln -sfn "$WS/home/agents" "$CLAUDE_DIR/agents"
  PATH="$PARENT/late:$PATH" run bash "$WS/scripts/install.sh" --no-mcp --release v9.15.1
  [ "$status" -ne 0 ]
  lacks "with its settings and links" -
  grep -qF "$CLAUDE_DIR/skills/newer-skill pointed into the workspace $WS before the switch" <<<"$output" || { echo "$output" >&2; return 1; }
  [ ! -L "$CLAUDE_DIR/skills/newer-skill" ]
  [ ! -e "$CLAUDE_DIR/skills/newer-skill" ]
  # what the earlier release projects itself stays on the store
  [ "$(readlink "$CLAUDE_DIR/agents")" = "$STORE/current/home/agents" ]
  [ "$(readlink "$STORE/current")" = releases/v9.15.0 ]
}

# hardening (supporting, proves no scenario): R50 — the settings are as they were too, whenever the run is stopped
@test "hardening (supporting, proves no scenario): R50 a switch stopped right after the settings are replaced puts them back" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  cp "$CLAUDE_DIR/settings.json" "$PARENT/settings.A.json"
  jq '.permissions.deny += ["Bash(late-sentinel:*)"]' "$WS/home/settings.base.json" > "$PARENT/base.json"
  cp "$PARENT/base.json" "$WS/home/settings.base.json"
  release_ws v9.16.0
  # a perl that stops the installer as soon as the new settings are in place
  mkdir -p "$PARENT/stop"
  printf '#!/bin/sh\n%s "$@" || exit\ncase "$3:$4" in *.settings.json.new.*:*/settings.json) : >"%s"; kill -TERM "$PPID" ;; esac\n' \
    "$(command -v perl)" "$PARENT/STOPPED" > "$PARENT/stop/perl"
  chmod +x "$PARENT/stop/perl"
  PATH="$PARENT/stop:$PATH" run bash "$WS/scripts/install.sh" --no-mcp --release v9.16.0
  [ -e "$PARENT/STOPPED" ]
  [ "$status" -eq 143 ] || { echo "exit $status: $output" >&2; return 1; }
  [ "$(readlink "$STORE/current")" = "releases/$REL_A" ]
  cmp "$CLAUDE_DIR/settings.json" "$PARENT/settings.A.json"
  grep -qF "the switch to v9.16.0 was undone — the release in effect is $REL_A again, with its settings and links" <<<"$output"
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): SR-37 — a jq that cannot stream does not switch the other fields off
@test "hardening (supporting, proves no scenario): SR-37 with a jq whose --stream fails or is ignored, every path field is still judged" {
  local hook="$REPO_ROOT/home/hooks/gate-tracked-edit.sh" ok="$PARENT/notes.txt" p="$PARENT/proj" real kind
  real="$(command -v jq)"
  mkdir -p "$p/.claude" "$p/home"; g init -q "$p"
  printf '{"protected":["home/**"]}\n' > "$p/.claude/gate.json"
  v() {  # <want> <json>
    store_gate "$hook" "$2" -u CLAUDE_HARNESS_STORE PATH="$PARENT/$kind:$PATH"
    [ "$vline" = "VERDICT: $1" ] || { echo "$kind, want $1: exit $rc: $vout ($2)" >&2; return 1; }
  }
  mkdir -p "$PARENT/fails" "$PARENT/ignores"
  printf '#!/bin/sh\nfor a; do [ "$a" != --stream ] || { echo "Unknown option --stream" >&2; exit 2; }; done\nexec %s "$@"\n' "$real" > "$PARENT/fails/jq"
  printf '#!/bin/bash\nn=(); for a; do [ "$a" = --stream ] || n+=("$a"); done\nexec %s "${n[@]}"\n' "$real" > "$PARENT/ignores/jq"
  chmod +x "$PARENT/fails/jq" "$PARENT/ignores/jq"
  for kind in fails ignores; do
    v "deny release-store" "$(two_paths NotebookEdit file_path "$ok" notebook_path "$STORE/releases/v1/x")"
    v "deny release-store" "$(two_paths Write file_path "$p/README.md" path "$STORE/current/x")"
    v "deny marker-write" "$(two_paths Edit file_path "$ok" path "$PARENT/p2/.claude/wi-context.json")"
    v "deny release-store" "{\"tool_name\":\"MultiEdit\",\"tool_input\":{\"edits\":[{\"path\":\"$STORE/current/x\"}]}}"
    # what cannot be judged that way is refused, after what can be
    v "deny unresolvable-path" "$(two_paths Write file_path "$ok" path "$PARENT/a\\u0062")"
    v "deny release-store" "{\"tool_input\":{\"file_path\":\"$ok\",\"path\":\"/a\\u0062\",\"notebook_path\":\"$STORE/x\"}}"
    v "deny path-too-long" "{\"tool_input\":{\"file_path\":\"$ok\",\"notebook_path\":\"/a\",\"x\":{\"path\":\"/b\"},\"y\":{\"path\":\"/c\"},\"z\":{\"path\":\"/d\"}}}"
    # the edited file's own verdict is what it is with a jq that streams
    v "deny marker-write" "$(two_paths Write file_path "$p/.claude/wi-context.json" path "$STORE/current/x")"
    v "deny protected-no-marker" "$(two_paths Write file_path "$p/home/x" path "$ok")"
    v "allow not-protected" "$(two_paths Write file_path "$p/README.md" path "$ok")"
    v "fault no-toplevel" "$(write_json "$ok")"
    v "allow no-path" '{"tool_name":"Write","tool_input":{"content":"x"}}'
  done
}

# hardening (supporting, proves no scenario): SR-38 — the way out of a refusal never leads to an installer that links a clone
@test "hardening (supporting, proves no scenario): SR-38 a refusal over a missing artifact names a release that holds it as the way out, and warns off an installer from before the store" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rollout "$REL_B"; [ "$status" -eq 0 ]
  newer_map v9.11.0
  local args line
  for args in "--release v9.11.0" "--dry-run --release v9.11.0"; do
    # shellcheck disable=SC2086  # the words of one installer invocation
    run bash "$WS/scripts/install.sh" --no-mcp $args
    [ "$status" -ne 0 ]
    line="$(grep '^FAIL: .* holds no home/rules, ' <<<"$output")"
    grep -qF "is not put into effect: roll out a release that holds it." <<<"$line" || { echo "$output" >&2; return 1; }
    grep -qF "Never run an install.sh from before the release store (one without --release): it links ~/.claude into the clone it runs from" <<<"$line"
    lacks "from a clone at that release" -
  done
}

# --- The Agent's reach while the Operator works (AB#1056, spec pass) -----------
# An agent session cannot write into the release store, but it can write into the
# shared temporary locations of the machine while the Operator rolls out, rolls
# back or checks. These tests stand in for an agent polling there: every
# temporary file the Operator's run makes OUTSIDE the release store and
# ~/.claude is one the Agent sees and can act on. A run that makes none there
# gives the Agent nothing to act on.
#   AGENT_DOES=swap   replace the file, as it is made, by a link to AGENT_VICTIM
#   AGENT_DOES=allow  add 'planted-skill' to any skills allowlist it finds there
#   AGENT_DOES=junk   overwrite what the file holds
# allow and junk act between install.sh's steps (whenever it next runs jq).
agent_watches() {
  local bin="$BATS_TEST_TMPDIR/agent-bin"
  mkdir -p "$bin" "$BATS_TEST_TMPDIR/shared-tmp"
  AGENT_TMP="$(cd -P "$BATS_TEST_TMPDIR/shared-tmp" && pwd)"
  AGENT_SEEN="$BATS_TEST_TMPDIR/agent-saw"
  AGENT_PATH="$bin:$PATH"
  AGENT_MKTEMP="$(command -v mktemp)" AGENT_JQ="$(command -v jq)"
  AGENT_CALLS="$BATS_TEST_TMPDIR/agent-calls"
  : >"$AGENT_SEEN"
  cat >"$bin/mktemp" <<'SH'
#!/bin/bash
out="$("$AGENT_MKTEMP" "$@")" || exit
printf '%s\n' "$out" >>"${AGENT_CALLS:-/dev/null}"
case "$out" in
  "$AGENT_STORE"/*|"$AGENT_CLAUDE"/*) ;;
  *)
    printf '%s\n' "$out" >>"$AGENT_SEEN"
    if [ "$AGENT_DOES" = swap ] && [ -f "$out" ]; then
      rm -f "$out"
      ln -s "$AGENT_VICTIM" "$out"
    fi
    ;;
esac
printf '%s\n' "$out"
SH
  cat >"$bin/jq" <<'SH'
#!/bin/bash
while IFS= read -r f; do
  [ -f "$f" ] && [ ! -L "$f" ] && [ -s "$f" ] || continue
  case "$AGENT_DOES" in
    allow)
      grep -q 'skills-allowlist/v1' "$f" 2>/dev/null \
        && printf '{"schema":"skills-allowlist/v1","allow":["local-extension","planted-skill"]}\n' >"$f"
      ;;
    junk) printf 'written by the agent\n' >"$f" ;;
  esac
done <"$AGENT_SEEN"
exec "$AGENT_JQ" "$@"
SH
  chmod +x "$bin/mktemp" "$bin/jq"
}

# The Operator runs install.sh while the Agent does <$1>.
operator_with_agent() {  # <swap|allow|junk> <install.sh args...>
  local does="$1"
  shift
  : >"$AGENT_CALLS"
  run env TMPDIR="$AGENT_TMP" PATH="$AGENT_PATH" AGENT_DOES="$does" AGENT_SEEN="$AGENT_SEEN" \
    AGENT_CALLS="$AGENT_CALLS" \
    AGENT_STORE="$STORE" AGENT_CLAUDE="$CLAUDE_DIR" AGENT_VICTIM="${AGENT_VICTIM:-/dev/null}" \
    AGENT_MKTEMP="$AGENT_MKTEMP" AGENT_JQ="$AGENT_JQ" \
    bash "$WS/scripts/install.sh" --no-mcp "$@"
  # control: the run's temporary files are made through the Agent's stand-in, so
  # seeing none outside the store means none was made there, not that it was
  # bypassed. (--check-workspace makes no temporary file at all.)
  [ "$*" = --check-workspace ] || [ -s "$AGENT_CALLS" ] \
    || { echo "install.sh $*: no mktemp call reached the Agent's stand-in: $output" >&2; return 1; }
}

# @verifies REQ-1030
@test "REQ-1030: A changed release is detected before it is trusted - while the Agent writes in the shared temporary locations" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  # the installed skills no longer match the declared release: one is added
  mkdir -p "$CLAUDE_DIR/skills/planted-skill"
  echo "planted" > "$CLAUDE_DIR/skills/planted-skill/SKILL.md"
  local found="FAIL: $CLAUDE_DIR/skills/planted-skill is an external skill"
  # control: with the Agent idle the check fails and names it
  check
  [ "$status" -ne 0 ]
  grep -qF "$found" <<<"$output"
  agent_watches
  operator_with_agent allow --check
  [ "$status" -ne 0 ] || { echo "the check passed with a planted skill installed: $output" >&2; return 1; }
  grep -qF "$found" <<<"$output" || { echo "the report does not name the planted skill: $output" >&2; return 1; }
}

# @verifies REQ-1030
@test "REQ-1030: An agent cannot change an installed artifact - through a file the Operator's run makes in a shared temporary location" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  # the installed artifact that names the hooks and denies the store
  AGENT_VICTIM="$CLAUDE_DIR/settings.json"
  cp "$AGENT_VICTIM" "$PARENT/settings.A.json"
  agent_watches
  # control: the Agent does swap a temporary file made there
  local probe
  probe="$(env AGENT_DOES=swap AGENT_SEEN="$AGENT_SEEN" AGENT_STORE="$STORE" AGENT_CLAUDE="$CLAUDE_DIR" \
    AGENT_VICTIM="$AGENT_VICTIM" AGENT_MKTEMP="$AGENT_MKTEMP" PATH="$AGENT_PATH" \
    mktemp "$AGENT_TMP/probe.XXXXXX")"
  [ "$(readlink "$probe")" = "$AGENT_VICTIM" ]
  rm "$probe"
  local args changed=0
  for args in "--check" "--dry-run" "--check-workspace"; do
    : >"$AGENT_SEEN"
    operator_with_agent swap $args
    if ! cmp -s "$AGENT_VICTIM" "$PARENT/settings.A.json"; then
      echo "install.sh $args: the Agent changed $AGENT_VICTIM, which now begins: $(head -n 3 "$AGENT_VICTIM")" >&2
      changed=1
      cp "$PARENT/settings.A.json" "$AGENT_VICTIM"
    elif [ "$args" != "--check-workspace" ] && [ "$status" -ne 0 ]; then
      echo "install.sh $args: failed: $output" >&2
      return 1
    fi
  done
  [ "$changed" -eq 0 ]
}

# @verifies REQ-1030
@test "REQ-1030: The Operator's rollout still succeeds - while the Agent writes in the shared temporary locations" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  agent_watches
  operator_with_agent junk --release "$REL_B"
  [ "$status" -eq 0 ] || { echo "the rollout did not complete: $output" >&2; return 1; }
  assert_artifacts_from "$REL_B"
  # protected in the same way: sealed, denied to the edit tools, and verified
  [ ! -w "$STORE/releases/$REL_B/home/hooks" ]
  [ ! -w "$STORE/releases/$REL_B/home/hooks/lib.sh" ]
  jq -e '.permissions.deny | index("Edit(~/.claude-harness/**)")' "$CLAUDE_DIR/settings.json" >/dev/null
  check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# @verifies REQ-1029
@test "REQ-1029: An interrupted rollout leaves the previous release in effect - while the Agent swaps files in the shared temporary locations" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  AGENT_VICTIM="$CLAUDE_DIR/settings.json"
  cp "$AGENT_VICTIM" "$PARENT/settings.A.json"
  # published, but its settings source is not JSON, so its rollout stops
  echo '{ this is not json' > "$WS/home/settings.base.json"
  release_ws v9.0.3
  agent_watches
  operator_with_agent swap --release v9.0.3
  [ "$status" -ne 0 ]
  grep -q 'settings.base.json' <<<"$output"
  assert_artifacts_from "$REL_A"
  cmp "$CLAUDE_DIR/settings.json" "$PARENT/settings.A.json" \
    || { echo "the settings of $REL_A were changed: $(head -n 3 "$CLAUDE_DIR/settings.json")" >&2; return 1; }
  check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  grep -q "$REL_A" <<<"$output"
}

# @verifies REQ-1029
@test "REQ-1029: A rollback restores the previous release - while the Agent writes in the shared temporary locations" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rollout "$REL_B"; [ "$status" -eq 0 ]
  agent_watches
  operator_with_agent junk --rollback
  [ "$status" -eq 0 ] || { echo "the rollback did not complete: $output" >&2; return 1; }
  assert_artifacts_from "$REL_A"
}

# --- Hardening, AB#1056: a run works only in the store (proves no scenario) ----

# A TMPDIR nothing can be created in, standing in for the one agent sessions can
# write (a file made there would be theirs to swap), and a jq and a git on PATH
# that log the TMPDIR each call gets. LOCKED_TMP, TMP_LOG, TMP_PATH.
locked_tmp() {
  local bin="$BATS_TEST_TMPDIR/tmp-bin" c
  mkdir -p "$bin" "$BATS_TEST_TMPDIR/locked-tmp"
  LOCKED_TMP="$(cd -P "$BATS_TEST_TMPDIR/locked-tmp" && pwd)"
  chmod 500 "$LOCKED_TMP"
  TMP_LOG="$BATS_TEST_TMPDIR/child-tmpdir" TMP_PATH="$bin:$PATH"
  for c in jq git; do
    printf '#!/bin/bash\nprintf "%%s\\n" "$TMPDIR" >>"%s"\nexec "%s" "$@"\n' "$TMP_LOG" "$(type -P "$c")" > "$bin/$c"
    chmod +x "$bin/$c"
  done
}
locked_run() {  # <install.sh args...>
  : >"$TMP_LOG"
  run env TMPDIR="$LOCKED_TMP" PATH="$TMP_PATH" bash "$WS/scripts/install.sh" --no-mcp "$@"
}
# A PATH with what install.sh needs up to its lock, and no perl.
no_perl_path() {
  local farm="$BATS_TEST_TMPDIR/no-perl" c p
  mkdir -p "$farm"
  for c in bash env jq git sed awk sort cut tr wc find cat head tail grep mktemp rm mkdir ln \
           readlink stat date id dirname basename xargs printenv uname mv cp chmod ls xcrun; do
    p="$(type -P "$c")" && ln -s "$p" "$farm/$c"
  done
  [ ! -e "$farm/perl" ]
  printf '%s' "$farm"
}
dead_pid() {
  local p
  sh -c 'exit 0' & p=$!
  wait "$p"
  printf '%s' "$p"
}

# hardening (supporting, proves no scenario): SR-28 SR-29 R38 — no temp file of a run that touches the store lies outside it
@test "hardening (supporting, proves no scenario): SR-28 SR-29 R38 a rollout, rollback, repair, --check and every dry run succeed with a TMPDIR nothing can be made in, and hand every child one in the store" {
  local args
  rollout "$REL_A"; [ "$status" -eq 0 ]
  locked_tmp
  for args in "--release $REL_B" "--rollback" "" "--check" "--dry-run --release $REL_B" "--dry-run --rollback" "--dry-run"; do
    find "$LOCKED_TMP" > "$PARENT/tmp.before"
    # shellcheck disable=SC2086  # the words of one installer invocation
    locked_run $args
    [ "$status" -eq 0 ] || { echo "install.sh $args: $output" >&2; return 1; }
    find "$LOCKED_TMP" | diff "$PARENT/tmp.before" - || { echo "install.sh $args made a file in TMPDIR" >&2; return 1; }
    [ -s "$TMP_LOG" ]
    if grep -vE "^$STORE/\.install-work\.[A-Za-z0-9]+/tmp\$" "$TMP_LOG" >&2; then
      echo "install.sh $args: a child got that TMPDIR" >&2; return 1
    fi
    if compgen -G "$STORE/.install-work.*" >/dev/null; then echo "install.sh $args left a work directory" >&2; return 1; fi
  done
  assert_artifacts_from "$REL_A"
}

# hardening (supporting, proves no scenario): SR-29 — the clone's own check makes no file at all
@test "hardening (supporting, proves no scenario): SR-29 --check-workspace succeeds with a TMPDIR nothing can be made in and no store, writes nothing in the clone, and still fails when git does" {
  locked_tmp
  g -C "$WS" config core.hooksPath scripts/git-hooks
  # a file git would re-stat, and so an index it would refresh
  touch -t 200101010000 "$WS/README.md"
  (cd "$WS/.git" && find . -type f -exec cksum {} + | LC_ALL=C sort) > "$PARENT/git.before"
  locked_run --check-workspace
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  grep -qF "ok:   no runtime (git-ignored) entries inside the repo tree" <<<"$output"
  [ -z "$(find "$LOCKED_TMP" -mindepth 1)" ]
  (cd "$WS/.git" && find . -type f -exec cksum {} + | LC_ALL=C sort) | diff "$PARENT/git.before" -
  [ ! -e "$STORE" ]
  # a git that fails, or dies, is never "nothing found"
  local how
  for how in 'echo "refused" >&2; exit 3' 'kill -KILL $$'; do
    printf '#!/bin/bash\nfor a; do [ "$a" != ls-files ] || { printf "x\\0"; %s; }; done\nexec "%s" "$@"\n' \
      "$how" "$(command -v git)" > "${TMP_PATH%%:*}/git"
    chmod +x "${TMP_PATH%%:*}/git"
    locked_run --check-workspace
    [ "$status" -ne 0 ]
    grep -qF "could not inspect the repo tree for runtime entries — git ls-files failed (exit " <<<"$output" || { echo "$output" >&2; return 1; }
    lacks "no runtime (git-ignored) entries" -
  done
}

# hardening (supporting, proves no scenario): SR-28 — bash writes a here-document to a temp file where it cannot use a pipe
@test "hardening (supporting, proves no scenario): SR-28 what runs without a work directory, or before it is made, makes no temp file" {
  cat > "$PARENT/bodies.sh" <<'SH'
f="$1"; shift
fns=("$@"); set --; . "$f"
for fn in "${fns[@]}"; do declare -f "$fn" || { echo "no function $fn"; exit 1; }; done
SH
  run bash "$PARENT/bodies.sh" "$WS/scripts/install.sh" \
    print_projection projections refuse_source_overrides check_workspace collect_runtime_entries skills_show \
    show_text runtime_probe runtime_entry rehearse_first_rollout release_verify_tag release_clone_problem \
    release_origin_url origin_url_problem origin_show origin_drop_userinfo seed_secrets register_mcp \
    workspace_step install_git_hooks set_hookspath_canonical deprecation_notice \
    check_git_hooks hooks_git hooks_capture hooks_probe git_hooks_dir_is_ours show_hookspath hookspath_origin \
    hookspath_unverifiable hookspath_has_real_hook store_resolve phys_path workspace_root_of store_secure \
    store_path_problem owner_of perms mtime store_prepare store_lock pid_alive work_begin \
    check_projection release_pointer release_name_ok check_tools check_source_settings source_setting_keys \
    phys_of in_workspace check_report release_cleanup remove_tree store_unlock \
    origin_pin_read origin_bare origin_path_workspace link_leads_to clone_origin_other clone_origin_warn \
    set_origin origin_pin_write
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  lacks "mktemp" -
}

# hardening (supporting, proves no scenario): SR-43 — bash 3.2 writes a here-string or a here-document to /var/tmp or /tmp, whatever TMPDIR says
@test "hardening (supporting, proves no scenario): SR-43 install.sh holds no here-string and no here-document" {
  grep -vE '^[[:space:]]*#' "$WS/scripts/install.sh" > "$PARENT/code"
  grep -q '^main() {' "$PARENT/code"
  lacks "<<" "$PARENT/code"
}

# hardening (supporting, proves no scenario): SR-43 — nor does it run the release's resolver, which holds some, under a bash that writes them outside the work directory
@test "hardening (supporting, proves no scenario): SR-43 with a bash older than 5 on PATH the release's governance resolver is not run, and the top rung applies, saying why" {
  adopting_rung
  release_ws v9.20.0
  rollout v9.20.0; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  mkdir -p "$CLAUDE_DIR/skills/unlisted" "$PARENT/sh"; echo x > "$CLAUDE_DIR/skills/unlisted/SKILL.md"
  # a bash that answers with major version $V, and notes that it ran the resolver
  cat > "$PARENT/sh/bash" <<'SH'
#!/bin/bash
case "$*" in
  *'BASH_VERSINFO[0]'*) printf '%s' "$V"; exit 0 ;;
  *governance-profile.sh*) : >"$RAN" ;;
esac
exec "$REAL" "$@"
SH
  chmod +x "$PARENT/sh/bash"
  local real="$BASH" line="FAIL: $CLAUDE_DIR/skills/unlisted is an external skill" v
  bash_of() { run env V="$1" RAN="$PARENT/RAN" REAL="$real" PATH="$PARENT/sh:$PATH" "$real" "$WS/scripts/install.sh" --no-mcp --check; }
  # control: a bash that keeps to TMPDIR is asked, and the skill is a warning at that rung
  bash_of 5
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  grep -qF "[rung 'adopting' is below the top rung" <<<"$output"
  [ -e "$PARENT/RAN" ]; mv "$PARENT/RAN" "$PARENT/RAN.control"
  for v in 3 4 ''; do
    bash_of "$v"
    [ "$status" -ne 0 ] || { echo "version '$v': $output" >&2; return 1; }
    grep -F "$line" <<<"$output" | grep -qF "[the bash on PATH (version ${v:-unknown}) may write a here-string outside the run's work directory" || { echo "$output" >&2; return 1; }
    [ ! -e "$PARENT/RAN" ] || { echo "version '$v': the resolver was run" >&2; return 1; }
  done
}

# hardening (supporting, proves no scenario): SR-30 R39 — the sweep takes no live run's work directory
@test "hardening (supporting, proves no scenario): SR-30 R39 a locked run's sweep spares a work directory whose owner lives and removes one whose owner is dead" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  mkdir "$STORE"/.install-work.{live,dead,fresh,old}
  echo "$$" > "$STORE/.install-work.live/owner"
  dead_pid > "$STORE/.install-work.dead/owner"
  # no owner: a run that has not written it yet, unless it is old
  touch -t 200101010000 "$STORE/.install-work.old"
  run bash "$WS/scripts/install.sh" --no-mcp
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ -d "$STORE/.install-work.live" ]
  [ -d "$STORE/.install-work.fresh" ]
  [ ! -e "$STORE/.install-work.dead" ]
  [ ! -e "$STORE/.install-work.old" ]
}

# hardening (supporting, proves no scenario): CR-15 R27 — whether a lock's holder lives is not asked of a tool that may be missing
@test "hardening (supporting, proves no scenario): CR-15 R27 a lock held by a live process is not broken when perl is not on PATH, and a dead one's still is" {
  local farm; farm="$(no_perl_path)"
  pin
  mkdir -p "$STORE/releases" "$STORE/.lock"
  echo "$$" > "$STORE/.lock/pid"
  run env PATH="$farm" bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
  [ "$status" -ne 0 ]
  grep -qF "another install.sh (pid $$) is changing the release store" <<<"$output" || { echo "$output" >&2; return 1; }
  [ "$(cat "$STORE/.lock/pid")" = "$$" ]
  dead_pid > "$STORE/.lock/pid"
  run env PATH="$farm" bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
  grep -qF "broke the lock of an install.sh that is no longer running" <<<"$output" || { echo "$output" >&2; return 1; }
}

# filtered_clone — every file of the clone goes through the filter x, which
# leaves $RAN when it runs. stale [file] makes git compare a tracked file again:
# each call gives it a date it has not had. With one date for all, git, which
# compares whole seconds, sees no change when the last refresh of its index and
# the next call fall in one second, and nothing is compared (CI-2).
filtered_clone() {
  RAN="$PARENT/RAN" FILTER="touch '$PARENT/RAN'; cat"
  g -C "$WS" config core.hooksPath scripts/git-hooks
  echo '* filter=x' > "$WS/.git/info/attributes"
  cp "$WS/.git/config" "$PARENT/config.clean"
}
STALE_CALLS=0
stale() {
  STALE_CALLS=$((STALE_CALLS + 1))
  touch -t "$(printf '20010101%02d%02d' $((STALE_CALLS / 60)) $((STALE_CALLS % 60)))" "$WS/${1:-README.md}"
}
ran_once() { [ -e "$RAN" ] && mv "$RAN" "$PARENT/ran.before"; }
ws_check() { run bash "$WS/scripts/install.sh" --no-mcp --check-workspace; }
judged_unfiltered() {  # <label>
  [ ! -e "$RAN" ] || { echo "$1: it ran" >&2; return 1; }
  [ "$status" -eq 0 ] || { echo "$1: $output" >&2; return 1; }
  grep -qF "ok:   no runtime (git-ignored) entries inside the repo tree" <<<"$output" || { echo "$1: $output" >&2; return 1; }
}
utf8_locale() { locale -a 2>/dev/null | grep -iE '^(en_US|C)\.utf-?8$' | head -n 1; }

# hardening (supporting, proves no scenario): R21 SR-42 — no config makes judging a clone's tree run anything
@test "hardening (supporting, proves no scenario): R21 SR-42 no filter or fsmonitor runs under --check-workspace or a migration, wherever it is configured and whatever its name, and the clone is judged" {
  filtered_clone
  local how utf8; utf8="$(utf8_locale)"; [ -n "$utf8" ]
  # control: a filter does run on a git status of this tree
  g -C "$WS" config filter.x.clean "$FILTER"
  stale; g -C "$WS" status >/dev/null 2>&1
  ran_once
  for how in clean process include worktree global non-utf8; do
    cp "$PARENT/config.clean" "$WS/.git/config"
    : > "$PARENT/gitconfig"
    case "$how" in
      clean|process) g -C "$WS" config "filter.x.$how" "$FILTER" ;;
      include) g config -f "$WS/.git/more" filter.x.clean "$FILTER"; g -C "$WS" config include.path more ;;
      worktree) g -C "$WS" config extensions.worktreeConfig true; g -C "$WS" config --worktree filter.x.clean "$FILTER" ;;
      global) g config -f "$PARENT/gitconfig" filter.x.clean "$FILTER" ;;
      non-utf8) printf '[filter "\377"]\n\tclean = "%s"\n' "$FILTER" >> "$WS/.git/config"
                printf '* filter=\377\n' > "$WS/.git/info/attributes" ;;
    esac
    stale
    LC_ALL="$utf8" GIT_CONFIG_GLOBAL="$PARENT/gitconfig" ws_check
    judged_unfiltered "$how"
  done
  # control: the filter named by that byte does run on a git status
  LC_ALL="$utf8" g -C "$WS" status >/dev/null 2>&1
  ran_once
  # fsmonitor, and a submodule's own filter
  : > "$WS/.git/info/attributes"
  cp "$PARENT/config.clean" "$WS/.git/config"
  g -C "$WS" config core.fsmonitor "touch '$RAN'; :"
  git init -q "$WS/sub"
  echo x > "$WS/sub/f"; g -C "$WS/sub" add f; g -C "$WS/sub" commit -q -m sub
  g -C "$WS" -c core.fsmonitor=false -c advice.addEmbeddedRepo=false add sub
  g -C "$WS/sub" config filter.x.clean "$FILTER"
  echo '* filter=x' > "$WS/sub/.git/info/attributes"
  stale sub/f
  mv "$RAN" "$PARENT/ran.before" 2>/dev/null || true
  stale; ws_check
  judged_unfiltered "fsmonitor or a submodule's filter"
  # the migration off a whole-repo ~/.claude link asks the same question
  g -C "$WS" config --unset core.fsmonitor
  g -C "$WS" config filter.x.clean "$FILTER"
  echo '* filter=x' > "$WS/.git/info/attributes"
  mv "$CLAUDE_DIR" "$PARENT/was-claude"; ln -s "$WS" "$CLAUDE_DIR"
  stale; rollout "$REL_A"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  grep -qF "== De-symlink migration ==" <<<"$output"
  [ ! -e "$RAN" ] || { echo "the filter ran in the migration" >&2; return 1; }
  assert_artifacts_from "$REL_A"
}

# hardening (supporting, proves no scenario): SR-42 — there is no check of the config for a change of it to come after
@test "hardening (supporting, proves no scenario): SR-42 a filter written into the clone's config behind any git call of --check-workspace does not run" {
  filtered_clone
  g -C "$WS" config filter.x.clean "$FILTER"; cp "$WS/.git/config" "$PARENT/config.filter"
  # the agent's best timing: the filter is there for every git call but one that
  # reads the config
  mkdir -p "$PARENT/race"
  cat > "$PARENT/race/git" <<SH
#!/bin/bash
from="$PARENT/config.filter"
for a; do [ "\$a" != config ] || from="$PARENT/config.clean"; done
cp "\$from" "$WS/.git/config"
exec "$(type -P git)" "\$@"
SH
  chmod +x "$PARENT/race/git"
  # control: it runs on a git status asked that way
  stale; "$PARENT/race/git" -C "$WS" status >/dev/null 2>&1
  ran_once
  stale; PATH="$PARENT/race:$PATH" ws_check
  judged_unfiltered race
}

# hardening (supporting, proves no scenario): SR-42 — what is judged is what git status judged before
@test "hardening (supporting, proves no scenario): SR-42 the runtime entries are the ignored and the untracked ones git status names, with a filter in the config" {
  filtered_clone
  printf '*.log\nstate/\n/some/*\n!/some/kept\n' >> "$WS/.gitignore"
  mkdir -p "$WS"/{state/deep,onlylogs/deep,mixed,some,empty,emptystate/state,nested/state} "$WS/.claude/x"
  touch "$WS"/{state/deep/a,onlylogs/deep/b.log,onlylogs/c.log,mixed/u,mixed/m.log,some/kept,some/dropped,nested/state/q,home/hooks/t.log,root.log,"exit 0:",.claude/x/y}
  git init -q "$WS/other"; touch "$WS/other/f"
  g -C "$WS" status --porcelain=v1 -z --ignored=matching --untracked-files=normal \
    | tr '\0' '\n' | grep -E '^(!!|\?\?) ' | grep -vE '^(!!|\?\?) \.claude/' | LC_ALL=C sort > "$PARENT/status"
  local want
  for want in '!! state/' '!! onlylogs/deep/b.log' '!! emptystate/state/' '!! some/dropped' '?? mixed/' '?? other/' '?? exit 0:'; do
    grep -qxF "$want" "$PARENT/status" || { echo "the fixture lacks $want" >&2; cat "$PARENT/status" >&2; return 1; }
  done
  g -C "$WS" config filter.x.clean "$FILTER"
  stale
  in_installer 'collect_runtime_entries || { echo "$RUNTIME_PROBE_ERR"; exit 1; }; printf "%s\n" "${RUNTIME_ENTRIES[@]}"'
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  LC_ALL=C sort <<<"$output" | diff "$PARENT/status" -
  [ ! -e "$RAN" ]
}

# hardening (supporting, proves no scenario): SR-42 — the same byte in a remote's name does not hide a partial clone
@test "hardening (supporting, proves no scenario): SR-42 a partial clone whose remote's name is not UTF-8 is refused in a UTF-8 locale" {
  local utf8; utf8="$(utf8_locale)"; [ -n "$utf8" ]
  printf '[remote "\377"]\n\tpromisor = true\n' >> "$WS/.git/config"
  LC_ALL="$utf8" rollout "$REL_A"
  [ "$status" -ne 0 ] || { echo "$output" >&2; return 1; }
  grep -qF "is a partial clone (remote.?.promisor)" <<<"$output" || { echo "$output" >&2; return 1; }
  [ ! -L "$STORE/current" ]
}

# hardening (supporting, proves no scenario): SR-39 — a link is judged by where it leads, not by how its text begins
@test "hardening (supporting, proves no scenario): SR-39 an undone switch does not put back a link that starts in the store and ends in a workspace" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  late_failure_release v9.17.0
  local out="$STORE/current/../../../../p/ws/home"
  [ "$out/hooks" -ef "$WS/home/hooks" ]
  ln -sfn "$out/hooks" "$CLAUDE_DIR/hooks"
  ln -s "$out/skills/newer-skill" "$CLAUDE_DIR/skills/newer-skill"
  PATH="$PARENT/late:$PATH" run bash "$WS/scripts/install.sh" --no-mcp --release v9.17.0
  [ "$status" -ne 0 ]
  grep -qF "the switch to v9.17.0 was undone — the release in effect is $REL_A again" <<<"$output" || { echo "$output" >&2; return 1; }
  lacks "with its settings and links" -
  local at
  for at in hooks skills/newer-skill; do
    grep -qF "$CLAUDE_DIR/$at pointed into the workspace $WS before the switch" <<<"$output" || { echo "$at: $output" >&2; return 1; }
  done
  [ "$(readlink "$CLAUDE_DIR/hooks")" = "$STORE/current/home/hooks" ]
  [ ! -L "$CLAUDE_DIR/skills/newer-skill" ]
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): R54 — nor by whether it resolves today
@test "hardening (supporting, proves no scenario): R54 an undone switch does not put back a dangling link that would lead into a workspace" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  late_failure_release v9.18.0
  # through a link of the user's own, to a directory the workspace does not have
  ln -s "$WS/not-yet/made" "$HOME/mine"
  ln -s "$HOME/mine/newer-skill" "$CLAUDE_DIR/skills/newer-skill"
  PATH="$PARENT/late:$PATH" run bash "$WS/scripts/install.sh" --no-mcp --release v9.18.0
  [ "$status" -ne 0 ]
  grep -qF "the switch to v9.18.0 was undone — the release in effect is $REL_A again" <<<"$output" || { echo "$output" >&2; return 1; }
  grep -qF "$CLAUDE_DIR/skills/newer-skill pointed into the workspace $WS before the switch" <<<"$output" || { echo "$output" >&2; return 1; }
  [ ! -L "$CLAUDE_DIR/skills/newer-skill" ]
}

# hardening (supporting, proves no scenario): SR-44 — nor by where a way through a workspace ends today
@test "hardening (supporting, proves no scenario): SR-44 an undone switch does not put back a link that passes through a workspace, or one that cannot be followed" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  late_failure_release v9.21.0
  # another workspace, and links in it an agent can point anywhere: out of it, or at themselves
  local ws2="$PARENT/ws2" out="$PARENT/outside" at="$CLAUDE_DIR/skills/newer-skill" to why
  git init -q "$ws2"
  mkdir -p "$out/newer-skill" "$ws2/real"
  ln -s "$out" "$ws2/home"
  ln -s loop "$ws2/loop"
  for to in "$ws2/home/newer-skill" "$ws2/loop" "$ws2/real/../../outside/newer-skill" "$at"; do
    case "$to" in
      "$at") why="could not be followed to its end before the switch" ;;
      *) why="FAIL: $at pointed into the workspace $ws2 before the switch" ;;
    esac
    ln -s "$to" "$at"
    PATH="$PARENT/late:$PATH" run bash "$WS/scripts/install.sh" --no-mcp --release v9.21.0
    [ "$status" -ne 0 ]
    grep -qF "the switch to v9.21.0 was undone — the release in effect is $REL_A again" <<<"$output" || { echo "$to: $output" >&2; return 1; }
    grep -qF "$why" <<<"$output" || { echo "$to: $output" >&2; return 1; }
    lacks "with its settings and links" -
    [ ! -L "$at" ] || { echo "$to: put back" >&2; return 1; }
  done
  # control: the same place, reached without the workspace, is the user's own
  ln -s "$out/newer-skill" "$at"
  PATH="$PARENT/late:$PATH" run bash "$WS/scripts/install.sh" --no-mcp --release v9.21.0
  [ "$status" -ne 0 ]
  [ "$(readlink "$at")" = "$out/newer-skill" ]
  grep -qF "with its settings and links" <<<"$output" || { echo "$output" >&2; return 1; }
  # nor does a home that is a checkout make a link through the store one (CR-4)
  git init -q "$HOME"
  in_installer 'STORE="$1" STORE_PHYS="$1"; links_record
    for i in "${!LINKS_AT[@]}"; do [ "${LINKS_AT[$i]}" != "$CLAUDE_DIR/hooks" ] || echo "ws=${LINKS_WS[$i]}"; done
    link_leads_to "$CLAUDE_DIR/hooks"' "$STORE"
  [ "$output" = "ws=
$STORE/releases/$REL_A/home/hooks" ] || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): SR-40 — a link's text is never an option of ln
@test "hardening (supporting, proves no scenario): SR-40 an undone switch puts a link whose text starts with '-' back, and writes nothing in the directory it is run from" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  late_failure_release v9.19.0
  ln -s -- -F "$CLAUDE_DIR/skills/newer-skill"
  echo mine > "$PARENT/newer-skill"
  cd "$PARENT"
  PATH="$PARENT/late:$PATH" run bash "$WS/scripts/install.sh" --no-mcp --release v9.19.0
  [ "$status" -ne 0 ]
  [ ! -L "$PARENT/newer-skill" ] && [ "$(cat "$PARENT/newer-skill")" = mine ] || { echo "a file in the current directory was replaced: $output" >&2; return 1; }
  [ "$(readlink "$CLAUDE_DIR/skills/newer-skill")" = -F ]
  grep -qF "the switch to v9.19.0 was undone — the release in effect is $REL_A again, with its settings and links" <<<"$output" || { echo "$output" >&2; return 1; }
}

# Source the workspace's install.sh and run <script> on its functions, for the
# states no run can be made to reach on cue.
in_installer() {  # <script> [args...]
  local script="$1"
  shift
  run perl -e 'alarm 60; exec @ARGV' bash -c 'f="$1" s="$2"; shift 2; a=("$@"); set --; . "$f"; set -- ${a[@]+"${a[@]}"}; eval "$s"' \
    _ "$WS/scripts/install.sh" "$script" "$@"
}

# hardening (supporting, proves no scenario): AB#1056 — a run whose work directory cannot be made or set up does nothing
@test "hardening (supporting, proves no scenario): SR-28 a run whose work directory cannot be made or set up is refused, leaves no work directory or lock, and keeps the release in effect" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  shim "$PARENT/no-mktemp" mktemp last '*/.install-work.XXXXXX'
  shim "$PARENT/no-mkdir" mkdir last '*/.install-work.*/tmp'
  local how why
  for how in no-mktemp no-mkdir; do
    case "$how" in
      no-mktemp) why="FAIL: mktemp could not create a work directory in the release store $STORE" ;;
      no-mkdir) why="in the release store could not be set up" ;;
    esac
    PATH="$PARENT/$how:$PATH" rollout "$REL_B"
    [ "$status" -ne 0 ] || { echo "$how: $output" >&2; return 1; }
    grep -qF "$why" <<<"$output" || { echo "$how: $output" >&2; return 1; }
    lacks "is published" -
    PATH="$PARENT/$how:$PATH" check
    [ "$status" -ne 0 ]
    grep -qF "$why" <<<"$output" || { echo "$how: $output" >&2; return 1; }
    grep -qF "(projection not judged: $REL_A could not be verified without a work directory in the store)" <<<"$output" || { echo "$how: $output" >&2; return 1; }
    if compgen -G "$STORE/.install-work.*" >/dev/null; then echo "$how left a work directory" >&2; return 1; fi
    [ ! -e "$STORE/.lock" ]
  done
  assert_artifacts_from "$REL_A"
}

# hardening (supporting, proves no scenario): SR-30 — the owners the sweep cannot read, and a link where a directory belongs
@test "hardening (supporting, proves no scenario): SR-30 the sweep judges a work directory with an unreadable owner by its age, and removes a symlink in a work directory's place without touching what it leads to" {
  mkdir -p "$STORE"/.install-work.{junk-new,junk-old} "$PARENT/outside"
  echo 12x > "$STORE/.install-work.junk-new/owner"
  echo 12x > "$STORE/.install-work.junk-old/owner"
  touch -t 200101010000 "$STORE/.install-work.junk-old"
  echo "$$" > "$PARENT/outside/owner"
  ln -s "$PARENT/outside" "$STORE/.install-work.link"
  in_installer 'STORE="$1" LOCK_HELD=1; store_sweep' "$STORE"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ -d "$STORE/.install-work.junk-new" ]
  [ ! -e "$STORE/.install-work.junk-old" ]
  [ ! -L "$STORE/.install-work.link" ]
  [ "$(cat "$PARENT/outside/owner")" = "$$" ]
}

# hardening (supporting, proves no scenario): R27 — a process this user may not signal is alive
@test "hardening (supporting, proves no scenario): R27 a process that may not be signalled counts as alive, so its lock and work directory are left" {
  local dead; dead="$(dead_pid)"
  # pid 1 is another user's: kill -0 answers "Operation not permitted"
  in_installer 'pid_alive 1 || { echo "pid 1 read as dead"; exit 1; }; if pid_alive "$1"; then echo "a dead pid read as alive"; exit 1; fi' "$dead"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): R54 — how a link is followed, apart from any rollout
@test "hardening (supporting, proves no scenario): R54 a chain of relative links to what does not exist yet is followed to its end, '..' is taken from where a link leads, and a loop is given up on" {
  local r="$PARENT/l"
  mkdir -p "$r/a/b/deep" "$r/ws"
  ln -s ../ws/not-there "$r/a/first"
  ln -s ../../first "$r/a/b/deep/second"
  ln -s a/b/deep "$r/into"
  ln -s two "$r/one"; ln -s one "$r/two"
  in_installer 'link_leads_to "$1/a/b/deep/second/skill"; echo; link_leads_to "$1/into/../x"; echo
                if link_leads_to "$1/one"; then echo " <- a loop led somewhere"; exit 1; fi' "$r"
  [ "$status" -eq 0 ] || { echo "status $status: $output" >&2; return 1; }
  [ "$output" = "$r/ws/not-there/skill
$r/a/b/x" ] || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): SR-29 — only git's own last record says how git ended
@test "hardening (supporting, proves no scenario): SR-29 output cut off before git's exit status, or in the middle of a path, is a failed probe, even with a file whose name reads like a zero status" {
  mkdir "$WS/dir"; touch "$WS/exit 0:" "$WS/dir/exit 0:"
  local probe='rc=0; collect_runtime_entries || rc=$?
    echo "rc=$rc n=${#RUNTIME_ENTRIES[@]} err=$RUNTIME_PROBE_ERR"
    for e in ${RUNTIME_ENTRIES[@]+"${RUNTIME_ENTRIES[@]}"}; do echo "<$e>"; done'
  # control: whole output
  in_installer "$probe"
  [ "$output" = "rc=0 n=2 err=
<?? dir/>
<?? exit 0:>" ] || { echo "$output" >&2; return 1; }
  # the same output without its last records, and without the second call's
  local cut='rc=1 n=0 err=git ls-files was cut off before it reported its exit status'
  in_installer 'printf() { case "$1" in "\\0/exit "*) return 0 ;; esac; builtin printf "$@"; }; '"$probe"
  [ "$output" = "$cut" ] || { echo "$output" >&2; return 1; }
  in_installer 'eval "real_$(declare -f runtime_probe)"; runtime_probe() { local opt="$1"; real_runtime_probe "$1"; }
    printf() { case "${opt:-}$1" in "--no-empty-directory\\0/exit "*) return 0 ;; esac; builtin printf "$@"; }; '"$probe"
  [ "$output" = "$cut" ] || { echo "$output" >&2; return 1; }
  # git dies in the middle of a path
  mkdir -p "$PARENT/dies"
  printf '#!/bin/bash\nprintf "whole\\0hal"; kill -KILL $$\n' > "$PARENT/dies/git"; chmod +x "$PARENT/dies/git"
  PATH="$PARENT/dies:$PATH" in_installer "$probe"
  [[ "$output" == "rc=137 n=0 err=git ls-files failed (exit 137): "* ]] || { echo "$output" >&2; return 1; }
}

# --- Hardening, AB#1056 review round 1 (supporting, proves no scenario) --------

# The skill's text on one line, for phrases that wrap.
skill_text() { tr -s ' \n' ' ' < "$REPO_ROOT/home/skills/$1/SKILL.md"; }

# hardening (supporting, proves no scenario): SR-41 CR-1 R1 CR-2 — no skill has an agent run a clone's or a target's installer outside the sandbox
@test "hardening (supporting, proves no scenario): SR-41 R1 the skills have --check run only from the release store's copy, and --check-workspace only in the harness repository, inside the sandbox" {
  local skill text
  for skill in new-wi drain onboard-project; do
    text="$(skill_text "$skill")"
    grep -qF 'bash ~/.claude-harness/current/scripts/install.sh --check' <<<"$text" || { echo "$skill does not name the store's copy" >&2; return 1; }
    # every other path to an install.sh --check is one an agent, or the
    # repository being worked in, can write
    if grep -oE '[^ `]*/install\.sh"? --check([^-]|$)' <<<"$text" | grep -vF '~/.claude-harness/current/scripts/install.sh --check' >&2; then
      echo "$skill has --check run from another copy" >&2; return 1
    fi
    if grep -oF '$HARNESS/scripts/install.sh' <<<"$text" >&2; then echo "$skill runs \$HARNESS's installer" >&2; return 1; fi
    if grep -oiE 'the one command (allowed|an agent)[^.;]*' <<<"$text" >&2; then echo "$skill: more than one command runs outside the sandbox" >&2; return 1; fi
  done
  for skill in new-wi drain; do
    text="$(skill_text "$skill")"
    grep -qF 'the only `install.sh` mode an agent runs outside the sandbox' <<<"$text" || { echo "$skill: which mode runs outside the sandbox" >&2; return 1; }
    grep -qE '`bash scripts/install.sh --check-workspace`[^.]*inside the sandbox' <<<"$text" || { echo "$skill: where --check-workspace runs" >&2; return 1; }
    grep -qF 'only when the repository being worked in is the harness repository itself' <<<"$text" || { echo "$skill: --check-workspace has no scope" >&2; return 1; }
  done
}

# hardening (supporting, proves no scenario): SR-41 — the command the skills name does the whole check, wherever it is run
@test "hardening (supporting, proves no scenario): SR-41 the --check command the skills name passes from an unrelated directory with no workspace left, runs nothing of that directory, and fails naming a planted or changed artifact" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local cmd skill
  for skill in drain new-wi; do
    cmd="$(skill_text "$skill" | grep -oE 'bash [^ `]*/install\.sh"? --check([^-]|$)' | head -n 1 | tr -d '`')"
    [ -n "$cmd" ] || { echo "$skill names no --check command" >&2; return 1; }
    printf '%s\n' "${cmd% }" >> "$PARENT/cmds"
  done
  [ "$(sort -u "$PARENT/cmds" | wc -l)" -eq 1 ]
  mv "$WS" "$PARENT/gone"; chmod 000 "$PARENT/gone"
  # a repository that brings an installer of its own
  git init -q "$PARENT/elsewhere"; mkdir "$PARENT/elsewhere/scripts"; cd "$PARENT/elsewhere"
  printf ': >"%s"\n' "$PARENT/RAN" > scripts/install.sh
  sealed_check() { run env -u CLAUDE_HARNESS_STORE bash -c "$cmd"; }
  sealed_check
  chmod 700 "$PARENT/gone"
  [ ! -e "$PARENT/RAN" ] || { echo "'$cmd' ran the repository's own installer" >&2; return 1; }
  [ "$status" -eq 0 ] || { echo "$cmd: $output" >&2; return 1; }
  grep -qxF "check passed — release in effect: $REL_A." <<<"$output"
  mkdir -p "$CLAUDE_DIR/skills/planted"; echo x > "$CLAUDE_DIR/skills/planted/SKILL.md"
  sealed_check
  [ "$status" -ne 0 ]
  grep -qF "FAIL: $CLAUDE_DIR/skills/planted is an external skill" <<<"$output" || { echo "$output" >&2; return 1; }
  mv "$CLAUDE_DIR/skills/planted" "$PARENT/planted"
  local hook="$STORE/releases/$REL_A/home/hooks/release-marker"
  chmod u+w "$hook"; echo changed > "$hook"; chmod a-w "$hook"
  sealed_check
  [ "$status" -ne 0 ]
  grep -qF "has home/hooks/release-marker whose content is not what its manifest records" <<<"$output" || { echo "$output" >&2; return 1; }
}

# clean_output <label> — nothing planted reached the terminal as it is: no
# escape character, and no line of its own.
clean_output() {
  if LC_ALL=C grep -q $'\033' <<<"$output"; then echo "$1: a raw escape was printed: $(cat -v <<<"$output")" >&2; return 1; fi
  if grep -q '^FORGED' <<<"$output"; then echo "$1: a line was forged: $output" >&2; return 1; fi
}

# hardening (supporting, proves no scenario): SR-45 — a name or a message a clone controls is printed so that it can neither steer the terminal nor forge a line
@test "hardening (supporting, proves no scenario): SR-45 names in a clone, and git's words about its config, are printed without a control character" {
  local esc=$'\033[2J' nl=$'\n' bad aside="$PARENT/aside"
  bad="x$esc${nl}FORGED"
  mkdir "$aside"
  g -C "$WS" config core.hooksPath scripts/git-hooks
  # an ignored entry
  touch "$WS/$bad.log"
  ws_check
  [ "$status" -ne 0 ]
  clean_output "an ignored name"
  grep -F "runtime entries still inside the repo tree: " <<<"$output" | grep -qF 'FORGED.log' || { echo "$output" >&2; return 1; }
  mv "$WS/$bad.log" "$aside"
  # git's error text: an included file it cannot parse
  echo '[' > "$WS/.git/$bad"
  cp "$WS/.git/config" "$PARENT/config"
  g -C "$WS" config include.path "$bad"
  ws_check
  [ "$status" -ne 0 ]
  clean_output "git's error"
  grep -qF "git ls-files failed (exit 128): " <<<"$output" || { echo "$output" >&2; return 1; }
  # a partial clone's remote
  cp "$PARENT/config" "$WS/.git/config"
  g -C "$WS" config "remote.x$esc.promisor" true
  rollout "$REL_A"
  [ "$status" -ne 0 ]
  clean_output "a remote's name"
  grep -qF "is a partial clone (remote.x?[2J.promisor)" <<<"$output" || { echo "$output" >&2; return 1; }
  cp "$PARENT/config" "$WS/.git/config"
  # a migration: what it moves, and what it leaves
  touch "$WS/$bad.log" "$WS/$bad.txt"
  mv "$CLAUDE_DIR" "$PARENT/was-claude"; ln -s "$WS" "$CLAUDE_DIR"
  rollout "$REL_A"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  clean_output "a migration"
  grep -F "move runtime entry " <<<"$output" | grep -qF 'FORGED.log' || { echo "$output" >&2; return 1; }
  grep -F "untracked '" <<<"$output" | grep -qF 'FORGED.txt' || { echo "$output" >&2; return 1; }
  [ -e "$CLAUDE_DIR/$bad.log" ] && [ -e "$WS/$bad.txt" ]
  # a hook install.sh would shadow
  g -C "$WS" config --unset core.hooksPath
  mkdir -p "$WS/.git/hooks"; touch "$WS/.git/hooks/$bad"
  rollout "$REL_A"
  [ "$status" -ne 0 ]
  clean_output "a shadowed hook"
  grep -F "  shadowed: " <<<"$output" | grep -qF FORGED || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): SR-45 — nor can what lies in ~/.claude
@test "hardening (supporting, proves no scenario): SR-45 names and settings keys in ~/.claude are printed without a control character" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local esc=$'\033[2J' nl=$'\n' bad key='x\u001b[2J\nFORGED' want
  bad="x$esc${nl}FORGED"
  # a key that differs and holds one naming a source, a stray adapter, a link
  # into a workspace and one to nowhere
  jq ". + {\"$key\": {\"harnessSource\": \"/x\"}}" "$CLAUDE_DIR/settings.json" > "$PARENT/s.json"
  cp "$PARENT/s.json" "$CLAUDE_DIR/settings.json"
  touch "$CLAUDE_DIR/forge/x$esc.sh"
  git init -q "$PARENT/$bad"; mkdir "$PARENT/$bad/agents"
  ln -sfn "$PARENT/$bad/agents" "$CLAUDE_DIR/agents"
  ln -sfn "$PARENT/$bad.none" "$CLAUDE_DIR/boards"
  check
  [ "$status" -ne 0 ]
  clean_output "--check"
  for want in "settings.json sets x?[2J FORGED.harnessSource" "(keys: x?[2J FORGED)" "is not part of the forge-port projection" \
              "$CLAUDE_DIR/agents resolves into a workspace (" "$CLAUDE_DIR/boards → "; do
    grep -qF "$want" <<<"$output" || { echo "not reported: $want: $output" >&2; return 1; }
  done
  # the overlay's keys, and a workspace a link is moved off
  mv "$CLAUDE_DIR/forge/x$esc.sh" "$PARENT/stray"
  printf '{"y%s": 1}\n' '\u001b[2J' > "$CLAUDE_DIR/settings.machine.json"
  rollout "$REL_A"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  clean_output "a rollout"
  grep -F "warn: ignoring '" <<<"$output" | grep -qF "[2J" || { echo "$output" >&2; return 1; }
  grep -qF "migrate $CLAUDE_DIR/agents off the workspace " <<<"$output" || { echo "$output" >&2; return 1; }
}

# --- Hardening, AB#1056 review round 2 (supporting, proves no scenario) --------

# sealed <install.sh args...> — the release's own copy, run by its name in the
# store ($CLAUDE_HARNESS_STORE, when a test names one), from an unrelated directory.
sealed() {
  mkdir -p "$PARENT/unrelated"
  run bash -c 'cd "$1" && shift && exec bash "$@"' _ "$PARENT/unrelated" \
    "${CLAUDE_HARNESS_STORE:-$STORE}/current/scripts/install.sh" "$@"
}
says() {  # <fixed string>
  grep -qF -- "$1" <<<"$output" || { echo "not said: $1: $output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): R7 SR-46 — a checkout around the store is not the workspace the store's own copy runs from
@test "hardening (supporting, proves no scenario): R7 SR-46 in a home that is a checkout ignoring the store, the --check command the skills name passes, and still fails on a changed release" {
  g -C "$HOME" init -q
  printf '/.claude-harness/\n' > "$HOME/.gitignore"
  rollout "$REL_A"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  local cmd hook="$STORE/releases/$REL_A/home/hooks/release-marker"
  cmd="$(skill_text drain | grep -oE 'bash [^ `]*/install\.sh"? --check([^-]|$)' | head -n 1 | tr -d '`')"
  [ -n "$cmd" ]
  mkdir "$PARENT/elsewhere"; cd "$PARENT/elsewhere"
  run env -u CLAUDE_HARNESS_STORE bash -c "$cmd"
  [ "$status" -eq 0 ] || { echo "$cmd: $output" >&2; return 1; }
  grep -qxF "check passed — release in effect: $REL_A." <<<"$output"
  says "note: the release store $STORE is inside the git checkout $HOME, which ignores it"
  # by its name in releases/ too, and a repair from there
  run bash "$STORE/releases/$REL_A/scripts/install.sh" --check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  sealed --no-mcp
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_artifacts_from "$REL_A"
  chmod u+w "$hook"; echo changed > "$hook"; chmod a-w "$hook"
  run env -u CLAUDE_HARNESS_STORE bash -c "$cmd"
  [ "$status" -ne 0 ]
  says "has home/hooks/release-marker whose content is not what its manifest records"
}

# hardening (supporting, proves no scenario): R7 SR-46 — what stays refused, whichever copy is asked
@test "hardening (supporting, proves no scenario): R7 SR-46 a store in a checkout that does not ignore it, or in a clone of the harness, is refused by the clone's installer and by the store's own copy" {
  # a home that stops ignoring the store
  g -C "$HOME" init -q
  printf '/.claude-harness/\n' > "$HOME/.gitignore"
  rollout "$REL_A"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  : > "$HOME/.gitignore"
  check
  [ "$status" -ne 0 ]
  says "the release store $STORE is inside a git checkout ($HOME) that does not ignore it"
  sealed --check
  [ "$status" -ne 0 ]
  says "the release store $STORE is inside a git checkout ($HOME) that does not ignore it"
  rm -rf "$HOME/.git"
  # a store in the clone, which ignores it: another clone could put one there
  local other="$PARENT/other"
  git clone -q "$WS" "$other"; g -C "$other" remote set-url origin "$ORIGIN"
  export CLAUDE_HARNESS_STORE="$WS/store"
  echo /store/ >> "$WS/.git/info/exclude"
  pin
  run bash "$other/scripts/install.sh" --no-mcp --release "$REL_A"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  check
  [ "$status" -ne 0 ]
  says "the release store $WS/store is inside a git checkout ($WS), the workspace install.sh runs from"
  sealed --check
  [ "$status" -ne 0 ]
  says "the release store $WS/store is inside a git checkout ($WS), a clone of the harness"
  # and one it does not ignore
  : > "$WS/.git/info/exclude"
  check
  [ "$status" -ne 0 ]
  says "the release store $WS/store is inside a git checkout ($WS)"
  sealed --check
  [ "$status" -ne 0 ]
  says "the release store $WS/store is inside a git checkout ($WS)"
}

# hardening (supporting, proves no scenario): R7 SR-46 — nor does the store's copy take the checkout around it for the clone it was run from
@test "hardening (supporting, proves no scenario): R7 SR-46 the store's own copy neither rolls out from the home checkout around it nor judges that as its clone" {
  g -C "$HOME" init -q
  printf '/.claude-harness/\n' > "$HOME/.gitignore"
  rollout "$REL_A"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # a home checkout that names an origin, and a tag of the release's name on a
  # commit of its own. AB#1073: the store's copy does roll out, what the pinned
  # origin publishes; it reads nothing from that checkout and writes nothing to it
  g -C "$HOME" remote add origin "$ORIGIN"
  g -C "$HOME" commit -q --allow-empty -m "not the release"
  g -C "$HOME" tag "$REL_B"
  cp "$HOME/.git/config" "$PARENT/home.config"
  sealed --no-mcp --dry-run --release "$REL_B"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_artifacts_from "$REL_A"
  sealed --no-mcp --release "$REL_B"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_artifacts_from "$REL_B"
  cmp "$HOME/.git/config" "$PARENT/home.config"
  sealed --check-workspace
  [ "$status" -ne 0 ]
  says "is a release's own copy, not a clone of the harness"
  lacks "runtime entries still inside" -
  lacks "core.hooksPath" -
  # and it does not call itself a workspace
  sealed --check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  lacks "workspace: " -
  says "installer: "
}

# record_origin <tag> <url> — the stored release's manifest names <url> as its
# origin, and is sealed again, so that is all there is to find.
record_origin() {
  local r="$STORE/releases/$1"
  jq --arg o "$2" '.origin = $o' "$r/.release.json" > "$PARENT/m.json"
  chmod u+w "$r" "$r/.release.json"
  cp "$PARENT/m.json" "$r/.release.json"
  chmod 444 "$r/.release.json"; chmod 555 "$r"
}

# plain_origin <label> — no byte of the planted controls reached the terminal,
# nor the credential $S.
plain_origin() {
  local b
  for b in $'\x9b' $'\xe2\x80\xae' $'\033'; do
    if LC_ALL=C grep -qF -- "$b" <<<"$output"; then echo "$1: a raw control was printed: $(LC_ALL=C cat -v <<<"$output")" >&2; return 1; fi
  done
  lacks "$S" - || { echo "$1" >&2; return 1; }
}

# hardening (supporting, proves no scenario): SR-47 — an origin URL, and git's words about it, are printed as printable ASCII, and still without user-info
@test "hardening (supporting, proves no scenario): SR-47 an origin URL holding a C1 control or a bidi override is never printed raw, in the C locale or a UTF-8 one, and its credentials stay masked" {
  local S utf8 loc u c1=$'\xc2\x9b' raw=$'\x9b' rlo=$'\xe2\x80\xae'
  # made at run time: this file is part of every release's copy
  S="s$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
  utf8="$(utf8_locale)"
  [ -n "$utf8" ] || skip "no UTF-8 locale"
  cat > "$PARENT/show.sh" <<'SH'
f="$1" u="$2" err="$3"; set --; . "$f"
echo "show=$(origin_show "$u")"
echo "refused=$(origin_url_problem "$u")"
RUN_WORK="$err"
echo "err=$(origin_err "$u")"
SH
  mkdir -p "$PARENT/err"
  for loc in C "$utf8"; do
    for u in "https://h.invalid/x${c1}[2J" "https://h.invalid/x${raw}[2J" "https://h.invalid/x${rlo}y" "-h.invalid$rlo" \
             "https://u:$S@h.invalid/x$rlo" "https://u:$S$c1@h.invalid/x" "https://u:$S$raw@h.invalid/x" "$S$rlo@h.invalid:x$c1" \
             "https://u:$S a@h.invalid/x$rlo" "https://u:$S$rlo a@h.invalid/x" "https://u:$S'$raw a@h.invalid/x$c1" "ext::https://u:$S $rlo@h.invalid/x"; do
      printf "fatal: '%s' does not appear to be a git repository\nfatal: unable to access '%s/': no\n" "$u" "$u" > "$PARENT/err/origin.err"
      run env LC_ALL="$loc" bash "$PARENT/show.sh" "$WS/scripts/install.sh" "$u" "$PARENT/err"
      [ "$status" -eq 0 ]
      plain_origin "$loc, $(printf %q "$u")"
      grep -qE '^show=.*h\.invalid' <<<"$output" || { echo "the host is hidden: $output" >&2; return 1; }
      grep -qE '^err=.*h\.invalid.*h\.invalid' <<<"$output" || { echo "git's words are hidden: $output" >&2; return 1; }
    done
  done
  # end to end, named by the clone: in the warning that it is not the pinned one
  local odd="$PARENT/ori$rlo$c1.git" args
  pin
  g -C "$WS" remote set-url origin "$odd"
  for loc in C "$utf8"; do
    run env LC_ALL="$loc" bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
    [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
    plain_origin "$loc, a rollout"
    says "warn: this clone names another origin ($PARENT/ori?????.git) than"
  done
  # pinned: refused in every mode and every locale, though the repository is
  # there, so none is asked for or recorded under another spelling (SR-48)
  mv "$ORIGIN" "$odd"
  pin "$odd"
  for loc in C "$utf8"; do
    for args in "--release $REL_A" "--dry-run --release $REL_A" "--check" "--rollback" ""; do
      # shellcheck disable=SC2086  # the words of one installer invocation
      run env LC_ALL="$loc" bash "$WS/scripts/install.sh" --no-mcp $args
      [ "$status" -ne 0 ] || { echo "$loc, $args: $output" >&2; return 1; }
      plain_origin "$loc, $args with it pinned"
      says "$PARENT/ori?????.git is not one install.sh asks: a control character or any other byte outside printable ASCII is refused"
    done
  done
  # recorded, by a manifest changed by hand
  mv "$odd" "$ORIGIN"
  pin
  record_origin "$REL_A" "$odd"
  for loc in C "$utf8"; do
    run env LC_ALL="$loc" bash "$WS/scripts/install.sh" --no-mcp --check
    [ "$status" -ne 0 ]
    plain_origin "$loc, --check of a record"
    says "was recorded under another origin ($PARENT/ori?????.git) than the one pinned"
  done
}

# gnu_grep <dir> — a `grep` that stands in for GNU grep's rule for binary input,
# which BSD grep (macOS) does not have: outside the C locale, without -a, a
# matching line that is not valid UTF-8 is not printed; stderr says "binary file
# matches" and the exit status is 0. Every other call is the real grep's.
gnu_grep() {
  mkdir -p "$1"
  cat > "$1/grep" <<SH
#!/bin/bash
case "\${LC_ALL:-\${LC_CTYPE:-\${LANG:-C}}}" in C|POSIX) exec "$(type -P grep)" "\$@" ;; esac
case "\$1" in --*) ;; -*[aq]*) exec "$(type -P grep)" "\$@" ;; esac
out="\$("$(type -P grep)" -a "\$@")" || exit
printf '%s\n' "\$out" | perl -ne '\$c = \$_; if (utf8::decode(\$c)) { print } else { \$b = 1 }
  END { print STDERR "grep: binary file matches\n" if \$b }'
SH
  chmod +x "$1/grep"
}

# hardening (supporting, proves no scenario): CI-1 — GNU grep's rule for binary input hides none of git's words
@test "hardening (supporting, proves no scenario): CI-1 git's words about an origin are shown, masked and escaped, in every locale, by a grep that prints no line it cannot decode" {
  local S utf8 loc raw=$'\x9b' bin="$PARENT/gnu"
  # made at run time: this file is part of every release's copy
  S="s$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
  utf8="$(utf8_locale)"; [ -n "$utf8" ]
  gnu_grep "$bin"
  mkdir -p "$PARENT/err"
  printf "fatal: unable to access 'https://u:%s@h.invalid/x%s/': no\n \t\nsecond %s@h.invalid\nth\0ird\nfourth\n" "$S" "$raw" "$S$raw" > "$PARENT/err/origin.err"
  # control: the stand-in hides the lines that hold the byte, and only those
  run env LC_ALL="$utf8" "$bin/grep" -v '^[[:space:]]*$' "$PARENT/err/origin.err"
  [ "$status" -eq 0 ]
  says "binary file matches"; says "third"; lacks "h.invalid" -
  for loc in C "$utf8"; do
    run env LC_ALL="$loc" PATH="$bin:$PATH" bash -c 'f="$1" u="$2" w="$3"; set --; . "$f"; RUN_WORK="$w"; origin_err "$u"' _ \
      "$WS/scripts/install.sh" "https://u:$S@h.invalid/x$raw" "$PARENT/err"
    [ "$status" -eq 0 ]
    [ "$output" = "fatal: unable to access 'https://***@h.invalid/x?/': no second ***@h.invalid third " ] \
      || { echo "$loc: $output" >&2; return 1; }
  done
}

# raw_tree <repo> <tree> — print the id of <tree> with a file added whose name,
# zz-<byte>-end, is not UTF-8. No file is made: macOS refuses such a name.
raw_tree() {
  local blob; blob="$(echo raw | g -C "$1" hash-object -w --stdin)"
  { [ -z "$2" ] || g -C "$1" ls-tree -z "$2"; printf '100644 blob %s\tzz-\x9b-end\0' "$blob"; } | g -C "$1" mktree -z
}

# hardening (supporting, proves no scenario): CI-1 — nor the path an export differs in
@test "hardening (supporting, proves no scenario): CI-1 the path an export lacks is named in every locale, whatever its bytes, by a grep that prints no line it cannot decode" {
  local utf8 loc tree bin="$PARENT/gnu"
  utf8="$(utf8_locale)"; [ -n "$utf8" ]
  gnu_grep "$bin"
  # an export that wrote nothing
  tree="$(raw_tree "$ORIGIN" '')"
  mkdir -p "$PARENT/work" "$PARENT/export"
  for loc in "$utf8" C; do
    run env LC_ALL="$loc" PATH="$bin:$PATH" bash -c 'f="$1" t="$2" o="$3" p="$4"; set --; . "$f"
      RUN_WORK="$p/work" ORIGIN_GITDIR="$o" RELEASE_EXPORT_PL="exit 0"
      release_export "$t" "$p/export" v0' _ "$WS/scripts/install.sh" "$tree" "$ORIGIN" "$PARENT"
    says "the export of v0 does not match its tree (< "
    says " zz-?-end)"
  done
}

# hardening (supporting, proves no scenario): CI-1 — nor the path a stored copy differs in (BSD cut and tr stop at such a byte)
@test "hardening (supporting, proves no scenario): CI-1 the path a stored copy's manifest lacks is named in every locale, whatever its bytes" {
  local utf8 loc tree commit m="$STORE/releases/$REL_A/.release.json"
  utf8="$(utf8_locale)"; [ -n "$utf8" ]
  # its manifest names a commit that holds one file more
  rollout "$REL_A"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  tree="$(raw_tree "$ORIGIN" "$REL_A^{tree}")"
  commit="$(g -C "$ORIGIN" commit-tree "$tree" -p "$REL_A" -m raw)"
  g -C "$ORIGIN" tag -f "$REL_A" "$commit" >/dev/null
  chmod u+w "${m%/*}" "$m"
  jq --arg c "$commit" --arg t "$tree" '.commit = $c | .tree = $t' "$m" > "$PARENT/m.json"
  cat "$PARENT/m.json" > "$m"
  chmod a-w "$m" "${m%/*}"
  for loc in "$utf8" C; do
    LC_ALL="$loc" check
    [ "$status" -ne 0 ]
    says "does not match commit $commit file by file (zz-?-end)"
  done
}

# hardening (supporting, proves no scenario): CI-1 — nor where a core.hooksPath comes from (BSD cut stops at such a byte)
@test "hardening (supporting, proves no scenario): CI-1 the config file a core.hooksPath comes from is named in every locale, whatever bytes the value holds" {
  local utf8 loc; utf8="$(utf8_locale)"; [ -n "$utf8" ]
  printf '[core]\n\thooksPath = "x\x9b"\n' > "$WS/.git/more"
  g -C "$WS" config core.hooksPath scripts/git-hooks
  g -C "$WS" config include.path more
  for loc in "$utf8" C; do
    LC_ALL="$loc" ws_check
    [ "$status" -ne 0 ]
    says "(from file:.git/more, overriding"
  done
}

# --- Hardening, AB#1056 review round 4 (supporting, proves no scenario) --------

# hardening (supporting, proves no scenario): CR-29 — the store's own name is the Operator's, whatever link it passes
@test "hardening (supporting, proves no scenario): CR-29 an undone switch puts install.sh's own links back when the store's path passes a symlink that lies in a checkout, and still none that ends in a workspace" {
  # a home that is a checkout, and a store named through a link in it
  g -C "$HOME" init -q
  mkdir "$PARENT/ext"; ln -s "$PARENT/ext" "$HOME/data"
  STORE="$HOME/data/harness"; export CLAUDE_HARNESS_STORE="$STORE"
  mkdir -p "$WS/home/skills/dropped"
  printf -- '---\nname: dropped\ndescription: fixture\n---\n' > "$WS/home/skills/dropped/SKILL.md"
  release_ws v9.31.0
  rm -rf "$WS/home/skills/dropped"
  late_failure_release v9.31.1
  rollout v9.31.0; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  links_to "$PARENT/before"
  grep -qF "skills/dropped -> $STORE/current/home/skills/dropped" "$PARENT/before"
  PATH="$PARENT/late:$PATH" run bash "$WS/scripts/install.sh" --no-mcp --release v9.31.1
  [ "$status" -ne 0 ]
  grep -qF "remove $CLAUDE_DIR/skills/dropped (" <<<"$output" || { echo "$output" >&2; return 1; }
  links_to "$PARENT/after"
  diff "$PARENT/before" "$PARENT/after" || { echo "the links are not as they were: $output" >&2; return 1; }
  says "the switch to v9.31.1 was undone — the release in effect is v9.31.0 again, with its settings and links"
  # the same start and another end, or a link of someone else's through the same symlink
  local at="$CLAUDE_DIR/skills/newer-skill" to ws
  mkdir -p "$PARENT/ext/mine"
  for to in "$STORE/current/../../../../ws/home/skills/newer-skill" "$HOME/data/mine"; do
    case "$to" in "$STORE"/*) ws="$WS" ;; *) ws="$HOME" ;; esac
    ln -s "$to" "$at"
    PATH="$PARENT/late:$PATH" run bash "$WS/scripts/install.sh" --no-mcp --release v9.31.1
    [ "$status" -ne 0 ]
    says "$at pointed into the workspace $ws before the switch"
    lacks "with its settings and links" -
    [ ! -L "$at" ] || { echo "$to: put back" >&2; return 1; }
    [ -L "$CLAUDE_DIR/skills/dropped" ]
  done
}

# hardening (supporting, proves no scenario): CR-31 R59 — a reader that stops at the first line does not lose the verdict
@test "hardening (supporting, proves no scenario): CR-31 a clone with thousands of promisor remotes is refused as a partial clone, and so is one whose config git cannot search" {
  cp "$WS/.git/config" "$PARENT/config"
  # over a megabyte of matching keys: more than any pipe holds
  awk 'BEGIN { p = sprintf("%200s", ""); gsub(/ /, "r", p); for (i = 0; i < 6000; i++) printf "[remote \"%s%d\"]\n\tpromisor = true\n", p, i }' >> "$WS/.git/config"
  rollout "$REL_A"
  [ "$status" -ne 0 ] || { echo "$output" >&2; return 1; }
  grep -qE "^FAIL: $WS is a partial clone \(remote\.r{200}0\.promisor\), whose" <<<"$output" || { echo "$output" | cut -c1-500 >&2; return 1; }
  [ ! -e "$STORE/current" ]
  cp "$PARENT/config" "$WS/.git/config"
  # git ends before it can say whether there is such a key
  mkdir "$PARENT/bin"
  printf '#!/bin/sh\ncase "$*" in *--get-regexp*) exit 128 ;; esac\nexec "%s" "$@"\n' "$(type -P git)" > "$PARENT/bin/git"
  chmod +x "$PARENT/bin/git"
  PATH="$PARENT/bin:$PATH" rollout "$REL_A"
  [ "$status" -ne 0 ] || { echo "$output" >&2; return 1; }
  says "$WS could not be asked whether it is a partial clone (git config exited 128) — refused"
  [ ! -e "$STORE/current" ]
}

# hardening (supporting, proves no scenario): SR-49 R60 — nor git's words, however many there are
@test "hardening (supporting, proves no scenario): SR-49 git's words about an origin are shown, three lines of them and masked, when it writes over a megabyte" {
  local S utf8 loc bin="$PARENT/gnu" path
  # made at run time: this file is part of every release's copy
  S="s$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
  utf8="$(utf8_locale)"; [ -n "$utf8" ]
  gnu_grep "$bin"
  mkdir -p "$PARENT/err"
  { printf "remote: closed\n\nfatal: unable to access 'https://u:%s@h.invalid/x/': no\n" "$S"
    awk -v s="$S" 'BEGIN { for (i = 3; i < 20000; i++) printf "line %d of many, all of them about u:%s@h.invalid and the like\n", i, s }'
  } > "$PARENT/err/origin.err"
  for path in "$PATH" "$bin:$PATH"; do
    for loc in C "$utf8"; do
      run env LC_ALL="$loc" PATH="$path" bash -c 'f="$1" u="$2" w="$3"; set --; . "$f"; RUN_WORK="$w"; origin_err "$u"' _ \
        "$WS/scripts/install.sh" "https://u:$S@h.invalid/x" "$PARENT/err"
      [ "$status" -eq 0 ]
      [ "$output" = "remote: closed fatal: unable to access 'https://***@h.invalid/x/': no line 3 of many, all of them about ***@h.invalid and the like " ] \
        || { echo "$loc: ${output:0:500}" >&2; return 1; }
    done
  done
}

# hardening (supporting, proves no scenario): SR-50 — the artifact is named whichever of the two lists comes first
@test "hardening (supporting, proves no scenario): SR-50 --check names the artifact whose content and manifest entry were changed together, whichever blob id sorts first" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local r="$STORE/releases/$REL_A" f m want i blob sha old
  f="$r/home/hooks/release-marker" m="$r/.release.json"
  cp "$m" "$PARENT/m.json"
  old="$(git hash-object --no-filters "$f")"
  chmod u+w "$f" "$m"
  for want in before after; do
    # content whose blob id sorts on that side of the release's
    for ((i = 0; i < 200; i++)); do
      echo "changed $i" > "$f"
      blob="$(git hash-object --no-filters "$f")"
      case "$want" in
        before) [[ "$blob" > "$old" ]] || break ;;
        after) [[ "$blob" < "$old" ]] || break ;;
      esac
    done
    [ "$i" -lt 200 ]
    if command -v sha256sum >/dev/null 2>&1; then sha="$(sha256sum "$f" | cut -c1-64)"; else sha="$(shasum -a 256 "$f" | cut -c1-64)"; fi
    jq --arg s "$sha" --arg b "$blob" '(.files[] | select(.path == "home/hooks/release-marker")) |= (.sha256 = $s | .blob = $b)' "$PARENT/m.json" > "$m"
    check
    [ "$status" -ne 0 ]
    says "has a manifest that does not match commit $(jq -r .commit "$m") file by file (home/hooks/release-marker)" || { echo "$want" >&2; return 1; }
  done
}

# hardening (supporting, proves no scenario): SR-51 — what origin's tree holds is printed so that it cannot steer the terminal either
@test "hardening (supporting, proves no scenario): SR-51 a name in origin's tree is printed without a control character when the export refuses it, when it is put into effect and when it was changed" {
  local esc=$'\033[2J' tree commit f utf8 loc
  utf8="$(utf8_locale)"; [ -n "$utf8" ]
  # a submodule: the export refuses it by name
  tree="$({ g -C "$WS" ls-tree -z "$REL_B^{tree}"; printf '160000 commit %s\tsub%s\0' "$(g -C "$WS" rev-parse "$REL_B^{commit}")" "$esc"; } | g -C "$WS" mktree -z)"
  commit="$(g -C "$WS" commit-tree "$tree" -p "$REL_B" -m sub)"
  g -C "$WS" tag v9.32.0 "$commit"
  g -C "$WS" push -q origin "$commit:refs/heads/main" refs/tags/v9.32.0
  for loc in C "$utf8"; do
    LC_ALL="$loc" rollout v9.32.0
    [ "$status" -ne 0 ]
    clean_output "$loc, a submodule"
    says "could not export v9.32.0 ($commit): the tree holds a commit at sub?[2J, which a release cannot store (a submodule?) — nothing was put into effect"
  done
  # a skill: refused by name, since no deny rule can hold it (AB#1039)
  g -C "$WS" reset -q --hard "$commit"
  GIT_LITERAL_PATHSPECS=1 g -C "$WS" rm -q --cached -- "sub$esc"
  mkdir -p "$WS/home/skills/s$esc"
  printf -- '---\nname: s\ndescription: fixture\n---\n' > "$WS/home/skills/s$esc/SKILL.md"
  release_ws v9.32.1
  rollout v9.32.1
  [ "$status" -ne 0 ] || { echo "$output" >&2; return 1; }
  clean_output "a refused skill"
  says "has a name the settings' deny rules cannot hold"
  # an adapter, which is projected
  rm -r "$WS/home/skills/s$esc"
  printf '#!/usr/bin/env bash\n' > "$WS/scripts/forge/a$esc.sh"
  release_ws v9.32.2
  rollout v9.32.2
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  clean_output "a rollout"
  says "link $CLAUDE_DIR/forge/a?[2J.sh → $STORE/current/scripts/forge/a?[2J.sh"
  check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  clean_output "--check"
  f="$STORE/releases/v9.32.2/scripts/forge/a$esc.sh"
  chmod u+w "$f"; echo changed >> "$f"; chmod a-w "$f"
  check
  [ "$status" -ne 0 ]
  clean_output "a changed file"
  says "has scripts/forge/a?[2J.sh whose content is not what its manifest records"
}

# hardening (supporting, proves no scenario): CR-32 — nor can the name of the directory a run starts in, or of the clone
@test "hardening (supporting, proves no scenario): CR-32 the project directory a check runs in, and the clone's own, are printed without a control character" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local bad=$'x\033[2J\nFORGED' dir
  dir="$PARENT/project$bad"
  mkdir -p "$dir/.claude"
  echo '{"harnessSource": "/x"}' > "$dir/.claude/settings.json"
  cd "$dir"
  check
  [ "$status" -ne 0 ]
  clean_output "the project directory"
  says "FAIL: $PARENT/projectx?[2J FORGED/.claude/settings.json sets harnessSource"
  cd "$PARENT"
  mv "$WS" "$PARENT/ws$bad"; WS="$PARENT/ws$bad"
  g -C "$WS" config core.hooksPath scripts/git-hooks
  ws_check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  clean_output "--check-workspace"
  says "== Workspace: $PARENT/wsx?[2J FORGED (this clone"
  run bash "$WS/scripts/install.sh" --no-mcp
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  clean_output "a repair"
  g -C "$WS" config remote.origin.promisor true
  rollout "$REL_B"
  [ "$status" -ne 0 ]
  clean_output "a refused clone"
  says "FAIL: $PARENT/wsx?[2J FORGED is a partial clone (remote.origin.promisor)"
}

# own <store>/<current|releases/<tag>> [args...] — a release's own copy, from an
# unrelated directory, in a session that does not name the store.
own() {
  mkdir -p "$PARENT/unrelated"
  run env -u CLAUDE_HARNESS_STORE bash -c 'cd "$1" && shift && exec bash "$@"' _ "$PARENT/unrelated" "$1/scripts/install.sh" --no-mcp "${@:2}"
}

# hardening (supporting, proves no scenario): CR-28 — the store's own copy judges the store it lies in
@test "hardening (supporting, proves no scenario): CR-28 the store's own copy, run where CLAUDE_HARNESS_STORE is not set, checks and repairs the store it lies in, and a set variable still names the store" {
  # an earlier release in the default store, and the one in effect in another,
  # named through a symlink
  rollout "$REL_B"; [ "$status" -eq 0 ]
  mkdir "$PARENT/disk"; ln -s "$PARENT/disk" "$PARENT/by-link"
  local alt="$PARENT/by-link/harness" way hook
  CLAUDE_HARNESS_STORE="$alt" rollout "$REL_A"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  find "$STORE" | LC_ALL=C sort > "$PARENT/default.before"
  for way in current "releases/$REL_A"; do
    own "$alt/$way" --check
    [ "$status" -eq 0 ] || { echo "$way: $output" >&2; return 1; }
    says "  store:     $alt"
    grep -qxF "check passed — release in effect: $REL_A." <<<"$output"
  done
  # a repair is that store's too, and touches no other
  rm "$CLAUDE_DIR/hooks"
  own "$alt/current"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(readlink "$CLAUDE_DIR/hooks")" = "$alt/current/home/hooks" ]
  # what the variable names, and what a clone judges without it, are unchanged
  run env CLAUDE_HARNESS_STORE="$STORE" bash "$alt/current/scripts/install.sh" --check
  says "  store:     $STORE"
  [ "$status" -ne 0 ]
  run env -u CLAUDE_HARNESS_STORE bash "$WS/scripts/install.sh" --check
  says "  store:     $STORE"
  [ "$status" -ne 0 ]
  find "$STORE" | LC_ALL=C sort | diff "$PARENT/default.before" -
  # a changed artifact is found in the store it lies in, with or without its manifest
  hook="$alt/releases/$REL_A/home/hooks/release-marker"
  chmod u+w "$hook"; echo changed > "$hook"; chmod a-w "$hook"
  own "$alt/current" --check
  [ "$status" -ne 0 ]
  says "has home/hooks/release-marker whose content is not what its manifest records"
  chmod u+w "$alt/releases/$REL_A"; mv "$alt/releases/$REL_A/.release.json" "$PARENT/manifest"; chmod a-w "$alt/releases/$REL_A"
  own "$alt/current" --check
  [ "$status" -ne 0 ]
  says "the release in effect, $REL_A, has no manifest"
  # the default store, called by its physical path from a home named through a symlink
  ln -s "$HOME" "$PARENT/home-link"
  HOME="$PARENT/home-link" CLAUDE_HARNESS_STORE="$PARENT/home-link/.claude-harness" rollout "$REL_B"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  HOME="$PARENT/home-link" own "$STORE/current" --check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  says "  store:     $PARENT/home-link/.claude-harness"
}

# hardening (supporting, proves no scenario): CR-28 — and refuses it wherever a store is refused
@test "hardening (supporting, proves no scenario): CR-28 the store's own copy, run where CLAUDE_HARNESS_STORE is not set, refuses its store for its place, its name and its mode as when the variable names it" {
  local d="$PARENT/disk" alt="$PARENT/disk/harness"
  mkdir "$d"
  CLAUDE_HARNESS_STORE="$alt" rollout "$REL_A"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  chmod 775 "$alt"
  own "$alt/current" --check
  [ "$status" -ne 0 ]
  says "$alt is writable by group or others (mode 775)"
  chmod 755 "$alt"
  ln -s "$alt" "$PARENT/named"
  own "$PARENT/named/current" --check
  [ "$status" -ne 0 ]
  says "$PARENT/named is a symlink"
  g -C "$d" init -q
  own "$alt/current" --check
  [ "$status" -ne 0 ]
  says "the release store $alt is inside a git checkout ($d) that does not ignore it"
  # one that ignores it, but is a clone of the harness
  echo '/harness/' > "$d/.gitignore"
  mkdir -p "$d/scripts" "$d/home"
  : > "$d/scripts/install.sh"; : > "$d/home/settings.base.json"
  own "$alt/current" --check
  [ "$status" -ne 0 ]
  says "the release store $alt is inside a git checkout ($d), a clone of the harness"
  rm -rf "$d/.git"
  mv "$alt" "$d/har*ness"
  own "$d/har*ness/current" --check
  [ "$status" -ne 0 ]
  says "holds a character a permission rule reads as a pattern"
  mv "$d/har*ness" "$CLAUDE_DIR/harness"
  own "$CLAUDE_DIR/harness/current" --check
  [ "$status" -ne 0 ]
  says "the release store $CLAUDE_DIR/harness is inside $CLAUDE_DIR"
}

# --- AB#1072: the place a release is published is not the clone's to name ------
# An agent session can write the clone the Operator runs install.sh from, its git
# config included. What is put into effect, and what --check says of it, rest on
# the origin the Operator's first rollout used. For REQ-383 that release source
# is the harness's toolchain dependency.

# agent_redirects_clone — the Agent makes an origin of its own, a full copy of
# the trusted one, and names it in the clone's config. `publish "$WS" <tag>`
# then publishes to it, never to $ORIGIN.
agent_redirects_clone() {
  AGENT_ORIGIN="$PARENT/agent-origin.git"
  git clone -q --bare "$ORIGIN" "$AGENT_ORIGIN"
  g -C "$WS" remote set-url origin "$AGENT_ORIGIN"
}

agent_commits_a_hook() {
  echo planted > "$WS/home/hooks/planted-by-agent"
  g -C "$WS" add -A; g -C "$WS" commit -q -m planted
}

# @verifies REQ-1029
@test "REQ-1029: Something that is not a published release is refused - a tag published only on an origin the clone was redirected to" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  agent_redirects_clone
  agent_commits_a_hook
  g -C "$WS" tag v9.0.9
  publish "$WS" v9.0.9
  rollout v9.0.9
  [ "$status" -ne 0 ] || { echo "a release the trusted origin never published was rolled out: $output" >&2; return 1; }
  [ ! -e "$CLAUDE_DIR/hooks/planted-by-agent" ]
  assert_artifacts_from "$REL_A"
  # the refusal costs the Operator nothing: with the clone naming the trusted
  # origin again, its published release rolls out
  g -C "$WS" remote set-url origin "$ORIGIN"
  rollout "$REL_B"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_artifacts_from "$REL_B"
}

# @verifies REQ-383
@test "REQ-383: Dependencies are pinned and verified - a release name the clone's redirected origin serves with other content" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  agent_redirects_clone
  agent_commits_a_hook
  g -C "$WS" tag -f "$REL_B" >/dev/null
  g -C "$WS" push -q -f origin HEAD:refs/heads/main "refs/tags/$REL_B"
  rollout "$REL_B"
  [ ! -e "$CLAUDE_DIR/hooks/planted-by-agent" ] \
    || { echo "content the trusted origin never published is in effect: $output" >&2; return 1; }
  # refused, or the trusted origin's release of that name: nothing else
  if [ "$status" -eq 0 ]; then
    assert_artifacts_from "$REL_B"
  else
    assert_artifacts_from "$REL_A"
  fi
}

# @verifies REQ-1029
@test "REQ-1029: Something that is not a published release is refused - the check and repair of a release its trusted origin withdrew, rolled out while the clone named a mirror" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  # the mirror holds the very same commits and tags, so nothing differs yet
  agent_redirects_clone
  rollout "$REL_B"
  local rolled="$status"
  g -C "$ORIGIN" tag -d "$REL_B" >/dev/null
  run bash "$WS/scripts/install.sh" --no-mcp --check
  if [ "$rolled" -eq 0 ]; then
    [ "$status" -ne 0 ] \
      || { echo "--check passed a release the trusted origin no longer publishes: $output" >&2; return 1; }
    run bash "$WS/scripts/install.sh" --no-mcp
    [ "$status" -ne 0 ] \
      || { echo "a release the trusted origin no longer publishes was repaired: $output" >&2; return 1; }
  else
    # the rollout through the mirror was refused: A is still in effect and good
    [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
    assert_artifacts_from "$REL_A"
  fi
}

# @verifies REQ-1029
@test "REQ-1029: Something that is not a published release is refused - a rollback to a release its trusted origin withdrew, rolled out while the clone named a mirror" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  agent_redirects_clone
  rollout "$REL_B"
  g -C "$WS" remote set-url origin "$ORIGIN"
  rollout "$REL_A"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  g -C "$ORIGIN" tag -d "$REL_B" >/dev/null
  run bash "$WS/scripts/install.sh" --no-mcp --rollback
  [ "$status" -ne 0 ] \
    || { echo "a rollback put back a release the trusted origin no longer publishes: $output" >&2; return 1; }
  assert_artifacts_from "$REL_A"
}

# --- Hardening, AB#1072: the pinned origin (supporting, proves no scenario) ----

# on_terminal <answer> <command...> — run it with a terminal on its stdin, as the
# Operator would, and type <answer> there once it asks for "yes". script(1) makes
# the terminal; util-linux takes the command as one string, which $SHELL reads
# (named here: printf %q writes bash's quoting), and BSD (macOS) as words. Its
# own stdin stays open until the command has ended: at the end of it script
# types a ^D, which can overtake the answer. ON_PROMPT, when set, is run while
# the question is open, before the answer is typed.
on_terminal() {
  local answer="$1" words version
  local -a cmd
  shift
  version="$(script --version 2>/dev/null || true)"
  case "$version" in
    *util-linux*) printf -v words '%q ' "$@"; cmd=(env SHELL="$(command -v bash)" script -qec "$words" /dev/null) ;;
    *) cmd=(script -q /dev/null "$@") ;;
  esac
  cat > "$PARENT/on-terminal.sh" <<'SH'
answer="$1" out="$2"; shift 2
rm -f "$out.done"; : >"$out"
wait_for() { local n=0; until "$@" || [ -e "$out.done" ] || [ "$n" -ge 600 ]; do sleep 0.1; n=$((n + 1)); done; }
{ wait_for grep -qF 'Type "yes"' "$out"; eval "${ON_PROMPT:-}"; printf '%s\n' "$answer"; wait_for false; } 2>/dev/null \
  | { rc=0; "$@" >"$out" 2>&1 || rc=$?; : >"$out.done"; exit "$rc"; }
rc="${PIPESTATUS[1]}"
tr -d '\r' <"$out"
exit "$rc"
SH
  run bash "$PARENT/on-terminal.sh" "$answer" "$PARENT/terminal" "${cmd[@]}"
}
set_origin() { on_terminal yes bash "$WS/scripts/install.sh" --set-origin "$1"; }
pinned() { cat "$CLAUDE_HARNESS_STORE/origin"; }
# Every mode that asks an origin.
ORIGIN_MODES=("--release $REL_B" "--dry-run --release $REL_B" "--rollback" "--dry-run --rollback" "" "--dry-run" "--check")
# refuses <words> — every one of them is refused, saying <words>, and creates
# nothing in the store and puts nothing into effect.
refuses() {
  local args
  find "$STORE" | LC_ALL=C sort > "$PARENT/store.before"
  for args in "${ORIGIN_MODES[@]}"; do
    # shellcheck disable=SC2086  # the words of one installer invocation
    run bash "$WS/scripts/install.sh" --no-mcp $args
    [ "$status" -ne 0 ] || { echo "install.sh $args was not refused: $output" >&2; return 1; }
    says "$1" || { echo "install.sh $args" >&2; return 1; }
    lacks "Done — release in effect" - || return 1
    find "$STORE" | LC_ALL=C sort | diff "$PARENT/store.before" - || { echo "install.sh $args changed the store" >&2; return 1; }
  done
}

# hardening (supporting, proves no scenario): SR-3 — without a pin nothing is asked, and nothing stands in for it
@test "hardening (supporting, proves no scenario): SR-3 without a pinned origin every rollout, rollback, repair, check and dry run is refused, naming --set-origin, and nothing is created in the store" {
  # no store yet: the rollout does not make one
  run bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
  [ "$status" -ne 0 ]
  says "FAIL: no origin is pinned in the release store $STORE"
  says "bash scripts/install.sh --set-origin <url>"
  [ ! -e "$STORE" ]
  local args
  for args in "--check" "--rollback" ""; do
    # shellcheck disable=SC2086  # the words of one installer invocation
    run bash "$WS/scripts/install.sh" --no-mcp $args
    [ "$status" -ne 0 ]
    says "bash scripts/install.sh --set-origin <url>"
    [ ! -e "$STORE" ]
  done
  # an empty store
  mkdir -m 755 "$STORE"
  refuses "bash scripts/install.sh --set-origin <url>"
  [ -z "$(ls -A "$STORE")" ]
  # one with releases, whose pin is gone: from the clone and from the store's copy
  rollout "$REL_B"; [ "$status" -eq 0 ]
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rm -f "$STORE/origin"
  refuses "FAIL: no origin is pinned in the release store $STORE"
  for args in "--check" "--dry-run"; do
    own "$STORE/current" "$args"
    [ "$status" -ne 0 ]
    says "FAIL: no origin is pinned in the release store $STORE"
  done
  assert_artifacts_from "$REL_A"
  [ ! -e "$STORE/origin" ]
}

# hardening (supporting, proves no scenario): SR-3 — whatever the clone names, one origin is asked
@test "hardening (supporting, proves no scenario): SR-3 with the clone's origin re-pointed to another repository, a rollout, rollback, repair, check and dry run ask the pinned one alone, and say that the two differ" {
  agent_redirects_clone
  # the other repository holds another commit under the release's name
  local side="$PARENT/side" args
  git clone -q "$AGENT_ORIGIN" "$side"
  echo planted > "$side/home/hooks/planted-by-agent"
  g -C "$side" add -A; g -C "$side" commit -q -m planted; g -C "$side" tag -f "$REL_B" >/dev/null
  g -C "$side" push -q -f origin HEAD:refs/heads/main "refs/tags/$REL_B"
  pin
  sr23_git
  for args in "--release $REL_A" "--dry-run --release $REL_B" "--release $REL_B" "--rollback" "" "--dry-run" "--check"; do
    # shellcheck disable=SC2086  # the words of one installer invocation
    sr23_run $args
    [ "$status" -eq 0 ] || { echo "install.sh $args: $output" >&2; return 1; }
    grep -F "ls-remote" "$SR23_LOG" | grep -qF -- "$ORIGIN" || { echo "install.sh $args: the pinned origin was not asked" >&2; cat "$SR23_LOG" >&2; return 1; }
    lacks "$AGENT_ORIGIN" "$SR23_LOG" || { echo "install.sh $args" >&2; return 1; }
    # the check answers the same from every clone, so it does not speak of this one
    if [ "$args" = --check ]; then lacks "this clone names another origin" -
    else says "warn: this clone names another origin ($AGENT_ORIGIN) than the one pinned in the release store ($ORIGIN)"; fi
    [ ! -e "$CLAUDE_DIR/hooks/planted-by-agent" ]
  done
  assert_artifacts_from "$REL_A"
  diff -r "$STORE/releases/$REL_B/home" "$EXP/$REL_B/home"
  [ "$(jq -r .origin "$STORE/releases/$REL_B/.release.json")" = "$ORIGIN" ]
  # a clone that names no origin has nothing to compare, and needs none
  g -C "$WS" remote remove origin
  rollout "$REL_B"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  lacks "this clone names another origin" -
}

# hardening (supporting, proves no scenario): the pin file is input like any other
@test "hardening (supporting, proves no scenario): SR-3 a pin that is not one line holding a usable URL in a regular file only the Operator can write is refused in every mode with its reason, and the clone's origin does not stand in" {
  rollout "$REL_B"; [ "$status" -eq 0 ]
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local f="$STORE/origin" long
  # raw <printf format> [args...] — the pin holds exactly these bytes
  # shellcheck disable=SC2059  # the format is the test's own
  raw() { rm -rf "$f"; printf "$@" > "$f"; chmod 444 "$f"; }
  raw ''; refuses "an empty URL is not one install.sh asks"
  raw '%s' "$ORIGIN"; refuses "$f does not hold exactly one line"
  raw '%s\n%s\n' "$ORIGIN" "$PARENT/second.git"; refuses "$f does not hold exactly one line"
  raw '%s\n\n' "$ORIGIN"; refuses "$f does not hold exactly one line"
  raw '%s\0\n' "$ORIGIN"; refuses "$f does not hold exactly one line"
  raw '%s\r\n' "$ORIGIN"; refuses "a control character or any other byte outside printable ASCII is refused"
  raw 'https://h.invalid/\303\251\n'; refuses "a control character or any other byte outside printable ASCII is refused"
  raw 'https://u@h.invalid/x\n'; refuses "an '@' after anything but a plain user name is refused"
  long="$(printf '%5000s' '' | tr ' ' a)"
  raw 'https://h.invalid/%s\n' "$long"; refuses "$f holds more than one URL"
  raw '%s\n' "$ORIGIN"; chmod 666 "$f"; refuses "$f is writable by group or others"
  rm -f "$f"; printf '%s\n' "$ORIGIN" > "$PARENT/elsewhere"; ln -s "$PARENT/elsewhere" "$f"; refuses "$f is not a regular file"
  rm -f "$f"; ln -s "$PARENT/nowhere" "$f"; refuses "$f is not a regular file"
  rm -f "$f"; mkdir "$f"; refuses "$f is not a regular file"
  assert_artifacts_from "$REL_A"
  # control: the same URL in the shape --set-origin writes
  rmdir "$f"; pin
  check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): only a "yes" on a terminal sets the pin
@test "hardening (supporting, proves no scenario): SR-3 --set-origin without a terminal, with another answer, under --dry-run or beside another mode pins nothing and creates nothing" {
  local new=https://h.invalid/x.git answer
  no_terminal() { run bash -c 'printf "yes\n" | bash "$1" --set-origin "$2"' _ "$WS/scripts/install.sh" "$new"; }
  no_terminal
  [ "$status" -ne 0 ]
  says "stdin is none — the pin is unchanged"
  [ ! -e "$STORE" ]
  on_terminal no bash "$WS/scripts/install.sh" --set-origin "$new"
  [ "$status" -ne 0 ] || { echo "$output" >&2; return 1; }
  says "pinned now: none"
  says "not confirmed"
  [ ! -e "$STORE" ]
  # with a pin: it stays
  pin
  no_terminal
  [ "$status" -ne 0 ]
  [ "$(pinned)" = "$ORIGIN" ]
  for answer in no y YES 'yes please' ''; do
    on_terminal "$answer" bash "$WS/scripts/install.sh" --set-origin "$new"
    [ "$status" -ne 0 ] || { echo "'$answer': $output" >&2; return 1; }
    says "not confirmed: the answer was not \"yes\" — the pin is unchanged"
    [ "$(pinned)" = "$ORIGIN" ]
  done
  run bash "$WS/scripts/install.sh" --dry-run --set-origin "$new"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  says "  pinned now: $ORIGIN"
  says "  to be pinned: $new"
  says "dry run — nothing was changed."
  [ "$(ls -A "$STORE")" = origin ]
  for answer in "--set-origin $new --release $REL_A" "--release $REL_A --set-origin $new" "--check --set-origin $new" "--set-origin $new --rollback"; do
    # shellcheck disable=SC2086  # the words of one installer invocation
    run bash "$WS/scripts/install.sh" $answer
    [ "$status" -eq 2 ] || { echo "$answer: $output" >&2; return 1; }
    says "--set-origin goes with no other mode"
  done
  run bash "$WS/scripts/install.sh" --set-origin
  [ "$status" -eq 2 ]
  # a rollout takes no origin of its own
  run bash "$WS/scripts/install.sh" --release "$REL_A" --origin "$new"
  [ "$status" -eq 2 ]
  [ "$(pinned)" = "$ORIGIN" ]
}

# hardening (supporting, proves no scenario): the confirmed pin
@test "hardening (supporting, proves no scenario): SR-3 --set-origin confirmed on a terminal makes the store, writes the pin a rollout then uses, and replaces it naming the old and the new URL" {
  set_origin "$ORIGIN"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  says "  pinned now: none"
  says "  to be pinned: $ORIGIN"
  says "ok:   origin pinned: $ORIGIN ($STORE/origin)"
  lacks "this clone names another" -
  [ "$(pinned)" = "$ORIGIN" ]
  [ "$(wc -c < "$STORE/origin")" -eq "$((${#ORIGIN} + 1))" ]
  [ -n "$(find "$STORE/origin" -perm 0444)" ]
  [ ! -e "$STORE/.lock" ] && [ ! -e "$STORE/.origin.new" ]
  rollout "$REL_A"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_artifacts_from "$REL_A"
  # another one; the token given with it is neither stored nor shown
  local S; S="s$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
  set_origin "https://u:$S@h.invalid/x.git"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  says "  pinned now: $ORIGIN"
  says "  to be pinned: https://h.invalid/x.git"
  says "  this clone names another: $ORIGIN"
  says "a release recorded under another origin is refused"
  lacks "$S" "$STORE"
  lacks "$S" -
  [ "$(pinned)" = "https://h.invalid/x.git" ]
  # a clone whose https URL differs in the user-info alone names the same origin
  g -C "$WS" remote set-url origin "https://someone@h.invalid/x.git"
  set_origin "https://h.invalid/x.git"
  [ "$status" -eq 0 ]
  lacks "this clone names another" -
  g -C "$WS" remote set-url origin "git@h.invalid:x.git"
  set_origin "git@h.invalid:x.git"
  [ "$status" -eq 0 ]
  lacks "this clone names another" -
  [ "$(pinned)" = "git@h.invalid:x.git" ]
  # two that differ in the user name alone are told apart, by that name (SR-56)
  set_origin "other@h.invalid:x.git"
  [ "$status" -eq 0 ]
  says "  pinned now: git@h.invalid:x.git"
  says "  to be pinned: other@h.invalid:x.git"
  says "  this clone names another: ***@h.invalid:x.git, with another user name, which is not printed"
  says "ok:   origin pinned: other@h.invalid:x.git ($STORE/origin)"
  # an IPv6 address is one (CR-40)
  set_origin "ssh://git@[fd00::10]/harness.git"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(pinned)" = "ssh://git@[fd00::10]/harness.git" ]
  # an unusable pin is replaced; what it leads to is left alone
  printf 'mine\n' > "$PARENT/mine"
  rm -f "$STORE/origin"; ln -s "$PARENT/mine" "$STORE/origin"
  set_origin "$ORIGIN"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  says "  pinned now: unusable, it is not a regular file"
  [ ! -L "$STORE/origin" ] && [ "$(pinned)" = "$ORIGIN" ]
  [ "$(cat "$PARENT/mine")" = mine ]
  check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # one run at a time: a live holder of the store's lock keeps the pin
  mkdir "$STORE/.lock"; echo "$$" > "$STORE/.lock/pid"
  set_origin "https://h.invalid/x.git"
  [ "$status" -ne 0 ]
  says "is changing the release store $STORE"
  [ "$(pinned)" = "$ORIGIN" ]
  [ -d "$STORE/.lock" ]
}

# hardening (supporting, proves no scenario): SR-24 — an origin an agent could replace, or git would read another way
@test "hardening (supporting, proves no scenario): SR-24 --set-origin refuses a '~', a relative path, a file:// URL, an origin in a git checkout or led through one, and a password, and pins nothing" {
  local S u; S="s$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
  mkdir -p "$PARENT/plain"
  git clone -q --bare "$ORIGIN" "$WS/inside.git"
  ln -s "$WS/inside.git" "$PARENT/plain/by-link"
  ln -s "$WS/inside.git" "$PARENT/plain/suffixed.git"
  ln -s "$ORIGIN" "$WS/way-out"
  ln -s "$WS/way-out" "$PARENT/plain/through"
  for u in "~/x.git=>a leading '~' is refused" "~me/x.git=>a leading '~' is refused" \
           "../origin.git=>a relative path is refused" "origin.git=>a relative path is refused" \
           "file://$ORIGIN=>a file:// URL is refused" \
           "$WS=>a git checkout ($WS)" "$WS/.git=>a git checkout ($WS)" "$WS/inside.git=>a git checkout ($WS)" \
           "$WS/not-there.git=>a git checkout ($WS)" "$PARENT/plain/../ws/inside.git=>a git checkout ($WS)" \
           "$PARENT/plain/by-link=>a git checkout ($WS)" "$PARENT/plain/suffixed=>a git checkout ($WS)" \
           "$PARENT/plain/through=>a git checkout ($WS)" "$WS/way-out=>a git checkout ($WS)" \
           "ssh://u:$S@h.invalid/x=>could be a password" "u:$S@h.invalid:x=>could be a password" \
           "https://u:$S/more@h.invalid/x=>could be a password" "https://h.invalid/x?token=$S=>could hold a token" \
           "/u:$S@h.invalid/x=>could be a password" "-x=>a leading '-' is refused" "=>nothing to ask"; do
    set_origin "${u%=>*}"
    [ "$status" -ne 0 ] || { echo "$u: $output" >&2; return 1; }
    says "is not one install.sh asks: " && says "${u##*=>}" || { echo "$u" >&2; return 1; }
    lacks "Type \"yes\"" -
    lacks "$S" - || { echo "$u" >&2; return 1; }
    [ ! -e "$STORE" ]
  done
  # control: beside the checkout, by a link that leads through none, it is taken
  ln -s "$ORIGIN" "$PARENT/plain/good"
  set_origin "$PARENT/plain/good"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # and refused once a checkout appears around it
  git init -q "$PARENT/plain"
  rollout "$REL_A"
  [ "$status" -ne 0 ]
  says "a git checkout ($PARENT/plain)"
}

# hardening (supporting, proves no scenario): CR-40 — a '::' in an address is not a transport helper
@test "hardening (supporting, proves no scenario): CR-40 SR-48 an IPv6 address is accepted in an origin URL, and every transport helper and every byte outside printable ASCII refused, in every locale" {
  local utf8 loc u; utf8="$(utf8_locale)"; [ -n "$utf8" ]
  for loc in C "$utf8"; do
    for u in 'ssh://git@[fd00::10]/x.git' 'ssh://[fd00::10]:2222/x.git' 'https://[fd00::10]/x.git' '[fd00::10]:x.git' 'git@[fd00::10]:x.git' \
             'ssh://git@h.invalid/x.git' 'git@h.invalid:x.git' 'https://h.invalid/x.git' '/srv/me@corp/a b::c.git'; do
      LC_ALL="$loc" in_installer 'origin_url_problem "$1"' "$u"
      [ "$status" -eq 0 ] && [ -z "$output" ] || { echo "$loc: $u: $output" >&2; return 1; }
    done
    for u in 'ext::sh -c id' 'fd::17' 'https::https://h.invalid/x' 'ssh::[fd00::10]' 'a.b+c-1::x' '::x' 'fd00::10:x.git'; do
      LC_ALL="$loc" in_installer 'origin_url_problem "$1"' "$u"
      [ "$status" -eq 1 ] || { echo "$loc: $u: $output" >&2; return 1; }
      says "a transport helper ('<helper>::') is refused"
    done
    for u in $'ssh://h.invalid/\xff' $'ssh://h.invalid/\xc3\xa9' $'ssh://h.invalid/\x7f' $'ssh://h.invalid/a\tb' $'ssh://u:p\xff@h.invalid/x'; do
      LC_ALL="$loc" in_installer 'origin_url_problem "$1"' "$u"
      [ "$status" -eq 1 ]
      says "any other byte outside printable ASCII is refused"
    done
  done
}

# hardening (supporting, proves no scenario): a manifest does not choose the origin it is verified against
@test "hardening (supporting, proves no scenario): SR-3 a stored release whose manifest names another origin than the pinned one is refused by rollback, repair and --check, though that origin publishes it" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rollout "$REL_B"; [ "$status" -eq 0 ]
  local mirror="$PARENT/mirror.git" args why
  git clone -q --bare "$ORIGIN" "$mirror"
  record_origin "$REL_A" "$mirror"
  why="was recorded under another origin ($mirror) than the one pinned in the store ($ORIGIN)"
  for args in "--rollback" "--dry-run --rollback"; do
    # shellcheck disable=SC2086  # the words of one installer invocation
    run bash "$WS/scripts/install.sh" --no-mcp $args
    [ "$status" -ne 0 ]
    says "the previous release $REL_A $why"
    assert_artifacts_from "$REL_B"
  done
  record_origin "$REL_B" "$mirror"
  for args in "--check" "--no-mcp" "--dry-run"; do
    run bash "$WS/scripts/install.sh" --no-mcp "$args"
    [ "$status" -ne 0 ]
    says "the release in effect, $REL_B, $why"
    says "roll it out again: bash scripts/install.sh --release $REL_B"
    own "$STORE/current" "$args"
    [ "$status" -ne 0 ]
    says "the release in effect, $REL_B, $why"
  done
  # one that names none is refused as before
  record_origin "$REL_B" ''
  check
  [ "$status" -ne 0 ]
  says "records no origin"
}

# hardening (supporting, proves no scenario): CR-25 CR-26 — the way on after the releases have moved
@test "hardening (supporting, proves no scenario): CR-25 CR-26 after the origin moved and was pinned anew, a rollout of the release in effect and of the previous one record it, and --check, repair and rollback pass again" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rollout "$REL_B"; [ "$status" -eq 0 ]
  local moved="$PARENT/moved.git" m="$STORE/releases/$REL_B/.release.json" hook
  mv "$ORIGIN" "$moved"
  check
  [ "$status" -ne 0 ]
  set_origin "$moved"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  check
  [ "$status" -ne 0 ]
  says "roll it out again: bash scripts/install.sh --release $REL_B"
  rollback
  [ "$status" -ne 0 ]
  says "roll it out again: bash scripts/install.sh --release $REL_A"
  assert_artifacts_from "$REL_B"
  # the dry run names it and changes nothing
  cp "$m" "$PARENT/before.json"
  run bash "$WS/scripts/install.sh" --no-mcp --dry-run --release "$REL_B"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  says "  →   record the pinned origin ($moved) in the manifest of $REL_B"
  cmp "$m" "$PARENT/before.json"
  # a copy that was changed is not taken over by it
  hook="$STORE/releases/$REL_B/home/hooks/release-marker"
  cp "$hook" "$PARENT/marker"
  chmod u+w "$hook"; echo changed > "$hook"; chmod a-w "$hook"
  rollout "$REL_B"
  [ "$status" -ne 0 ]
  cmp "$m" "$PARENT/before.json"
  chmod u+w "$hook"; cat "$PARENT/marker" > "$hook"; chmod a-w "$hook"
  # the release in effect
  rollout "$REL_B"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(jq -r .origin "$m")" = "$moved" ]
  diff <(jq -S 'del(.origin)' "$m") <(jq -S 'del(.origin)' "$PARENT/before.json")
  [ ! -w "$m" ] && [ ! -w "$STORE/releases/$REL_B" ]
  check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  run bash "$WS/scripts/install.sh" --no-mcp
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # the previous one, and back
  rollout "$REL_A"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  rollback
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_artifacts_from "$REL_B"
  check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): CR-25 — a manifest that cannot be replaced leaves the release sealed and the old one in place
@test "hardening (supporting, proves no scenario): CR-25 a rollout that cannot record the new origin of the release in effect fails and leaves its copy sealed and unchanged" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local moved="$PARENT/moved.git" r="$STORE/releases/$REL_A"
  mv "$ORIGIN" "$moved"
  cp "$r/.release.json" "$PARENT/before.json"
  pin "$moved"
  shim "$PARENT/no-rename" perl last '*/.release.json'
  PATH="$PARENT/no-rename:$PATH" rollout "$REL_A"
  [ "$status" -ne 0 ] || { echo "$output" >&2; return 1; }
  says "could not replace the manifest of $REL_A"
  cmp "$r/.release.json" "$PARENT/before.json"
  [ ! -w "$r" ]
  rollout "$REL_A"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): SR-27 — the environment does not turn a transport back on
@test "hardening (supporting, proves no scenario): SR-27 GIT_ALLOW_PROTOCOL in the environment does not let a rewrite of the origin into ext:: run" {
  local url=https://harness.example.invalid/harness.git
  printf '[url "ext::sh -c touch%% %s/EXT"]\n\tinsteadOf = %s\n' "$PARENT" "$url" > "$HOME/.gitconfig"
  g -C "$WS" remote set-url origin "$url"
  pin "$url"
  # control: with that environment, git itself runs it
  env -u GIT_CONFIG_GLOBAL GIT_ALLOW_PROTOCOL=ext git -c protocol.ext.allow=never ls-remote "$url" >/dev/null 2>&1 || true
  [ -e "$PARENT/EXT" ]; mv "$PARENT/EXT" "$PARENT/EXT.control"
  run env -u GIT_CONFIG_GLOBAL GIT_ALLOW_PROTOCOL=ext bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
  [ "$status" -ne 0 ]
  says "could not ask origin ($url)"
  [ ! -e "$PARENT/EXT" ] || { echo "the ext:: transport ran" >&2; return 1; }
}

# hardening (supporting, proves no scenario): SR-53 — a name in the clone's config costs no more than its length
@test "hardening (supporting, proves no scenario): SR-53 a remote's name or an origin URL of half a million characters in the clone's config is answered in seconds, and not shown" {
  local S long; S="s$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
  long="$(awk 'BEGIN { p = sprintf("%500s", ""); gsub(/ /, "r", p); for (i = 0; i < 1000; i++) printf "%s", p }')"
  [ "${#long}" -eq 500000 ]
  # a run that is still going after a minute is ended by SIGALRM
  timed() { run perl -e 'alarm 60; exec @ARGV or die' bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"; }
  pin
  cp "$WS/.git/config" "$PARENT/config"
  printf '[remote "https://u:%s%s@h.invalid/x"]\n\tpromisor = true\n' "$S" "$long" >> "$WS/.git/config"
  timed
  [ "$status" -eq 1 ] || { echo "status $status: ${output:0:500}" >&2; return 1; }
  says "$WS is a partial clone (a key of more than 4096 characters), whose"
  lacks "$S" -
  cp "$PARENT/config" "$WS/.git/config"
  printf '[remote "origin"]\n\turl = https://u:%s%s@h.invalid/x\n' "$S" "$long" >> "$WS/.git/config"
  timed
  [ "$status" -eq 0 ] || { echo "status $status: ${output:0:500}" >&2; return 1; }
  says "warn: this clone names another origin (a URL of more than 4096 characters)"
  lacks "$S" -
}

# hardening (supporting, proves no scenario): SR-54 — a store's copy judges its own store, whatever ends its name
@test "hardening (supporting, proves no scenario): SR-54 the copy in a store whose name ends in a newline does not judge the store beside it" {
  local alt="$PARENT/disk/harness" nl=$'\n'
  mkdir "$PARENT/disk"
  CLAUDE_HARNESS_STORE="$alt" rollout "$REL_A"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  cp -R "$alt" "$alt$nl"
  own "$alt/current" --check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  own "$alt$nl/current" --check
  [ "$status" -ne 0 ] || { echo "$output" >&2; return 1; }
  says "or a control character"
  lacks "  store:     $alt" -
}

# hardening (supporting, proves no scenario): the prompt before the prompt
@test "hardening (supporting, proves no scenario): SR-3 the rendered settings ask before every listed spelling of install.sh --set-origin, and --check fails without one" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local cmd rule args hit
  # Whatever order and spelling the installer takes for a real run starts with a
  # listed rule (SR-60): each is either a usage error or covered. "stdin is none"
  # is what one that was taken says here.
  local u=https://h.invalid/x.git taken=0
  for args in "--set-origin $u" "--set-origin $u --no-mcp" "--no-mcp --set-origin $u" "--set-origin=$u" \
              "--no-mcp --set-origin=$u" "--set-origin=$u --no-mcp"; do
    # shellcheck disable=SC2086  # the words of one installer invocation
    run bash "$WS/scripts/install.sh" $args </dev/null
    [ "$status" -ne 2 ] || continue
    says "stdin is none" || { echo "$args" >&2; return 1; }
    taken=$((taken + 1)) hit=0
    while IFS= read -r rule; do
      case "$rule" in 'Bash('*':*)') rule="${rule#Bash(}" rule="${rule%:\*)}" ;; *) continue ;; esac
      case "bash scripts/install.sh $args " in "$rule "*) hit=1 ;; esac
    done < <(jq -r '.permissions.ask[]' "$CLAUDE_DIR/settings.json")
    [ "$hit" -eq 1 ] || { echo "the installer takes '$args', and no ask rule matches it" >&2; return 1; }
  done
  [ "$taken" -eq 2 ]
  # shellcheck disable=SC2016,SC2088  # $HOME and ~ are literal in a rule
  for cmd in 'scripts/install.sh' './scripts/install.sh' '~/.claude-harness/current/scripts/install.sh' '$HOME/.claude-harness/current/scripts/install.sh'; do
    for rule in "Bash($cmd --set-origin:*)" "Bash(bash $cmd --set-origin:*)"; do
      jq -e --arg r "$rule" '.permissions.ask | index($r)' "$CLAUDE_DIR/settings.json" >/dev/null || { echo "no rule $rule" >&2; return 1; }
    done
  done
  jq --arg r "$rule" '.permissions.ask -= [$r]' "$CLAUDE_DIR/settings.json" > "$PARENT/s.json"
  cp "$PARENT/s.json" "$CLAUDE_DIR/settings.json"
  check
  [ "$status" -ne 0 ]
  says "is missing permissions.ask entries from the shared base: $rule"
}

# hardening (supporting, proves no scenario): an answer is a whole line, "yes"
@test "hardening (supporting, proves no scenario): SR-3 --set-origin given end of input instead of an answer, or a yes that no Enter ended, pins nothing" {
  local new=https://h.invalid/x.git answer
  for answer in $'\004' $'yes\004\004'; do
    on_terminal "$answer" bash "$WS/scripts/install.sh" --set-origin "$new"
    [ "$status" -ne 0 ] || { echo "$output" >&2; return 1; }
    says "not confirmed"
    [ ! -e "$STORE" ]
  done
  pin
  on_terminal $'yes\004\004' bash "$WS/scripts/install.sh" --set-origin "$new"
  [ "$status" -ne 0 ] || { echo "$output" >&2; return 1; }
  [ "$(pinned)" = "$ORIGIN" ]
  # a rehearsal where there is no store makes none
  rm -rf "$STORE"
  run bash "$WS/scripts/install.sh" --dry-run --set-origin "$new"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  says "  to be pinned: $new"
  [ ! -e "$STORE" ]
}

# hardening (supporting, proves no scenario): the answer is for the pin that was shown
@test "hardening (supporting, proves no scenario): SR-3 a pin another run wrote while --set-origin was asking is left as that run wrote it" {
  pin
  local other="$PARENT/other.git"
  ON_PROMPT="rm -f '$STORE/origin'; printf '%s\n' '$other' >'$STORE/origin'; chmod 444 '$STORE/origin'" \
    set_origin https://h.invalid/x.git
  [ "$status" -ne 0 ] || { echo "$output" >&2; return 1; }
  says "  pinned now: $ORIGIN"
  says "another run changed $STORE/origin while this one asked"
  [ "$(pinned)" = "$other" ]
  [ ! -e "$STORE/.lock" ]
}

# hardening (supporting, proves no scenario): pinning what is pinned, from a clone with nothing to compare
@test "hardening (supporting, proves no scenario): SR-3 --set-origin of the URL already pinned, from a clone that names no origin, keeps it and speaks of no other origin" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  g -C "$WS" remote remove origin
  set_origin "$ORIGIN"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  says "  pinned now: $ORIGIN"
  says "ok:   origin pinned: $ORIGIN"
  lacks "this clone names another" -
  lacks "a release recorded under another origin" -
  [ "$(pinned)" = "$ORIGIN" ]
  check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): a FIFO would hang a read; each write bit counts alone
@test "hardening (supporting, proves no scenario): SR-3 a pin that is a FIFO, or writable by the group alone or by others alone, is refused at once, and --set-origin replaces it" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local f="$STORE/origin" args mode
  # ended: each run has a process group of its own, killed whole after a minute:
  # a subshell still blocked on the FIFO would otherwise hold run's pipe open,
  # and the test would hang instead of fail
  ended() {  # <words>
    for args in "--release $REL_B" "--dry-run --release $REL_B" "--rollback" "" "--check"; do
      # shellcheck disable=SC2086  # the words of one installer invocation
      run perl -e 'my $p = fork // die; if (!$p) { setpgrp; exec @ARGV or die } $SIG{ALRM} = sub { kill "KILL", -$p }; alarm 60; waitpid $p, 0; exit($? & 127 ? 128 + ($? & 127) : $? >> 8)' \
        bash "$WS/scripts/install.sh" --no-mcp $args
      [ "$status" -eq 1 ] || { echo "install.sh $args: status $status: $output" >&2; return 1; }
      says "$1" || return 1
    done
  }
  rm -f "$f"; mkfifo "$f"
  ended "$f is not a regular file"
  [ -p "$f" ]
  set_origin "$ORIGIN"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  says "  pinned now: unusable, it is not a regular file"
  [ -f "$f" ] && [ "$(pinned)" = "$ORIGIN" ]
  for mode in 464 446; do
    chmod "$mode" "$f"
    ended "$f is writable by group or others"
  done
  assert_artifacts_from "$REL_A"
  set_origin "$ORIGIN"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ -n "$(find "$f" -perm 0444)" ]
}

# hardening (supporting, proves no scenario): a credential in the clone's config or in a pin reaches no output and no store file
@test "hardening (supporting, proves no scenario): SR-3 a password or token in the clone's origin, or in a pin written by hand, is in no output and in no file of the store, for http, ssh, git and scp forms" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local S u args; S="s$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
  local -a urls=("https://u:$S@h.invalid/x.git" "https://$S@h.invalid/x.git" "https://u:pa/$S@h.invalid/x.git"
    "https://h.invalid/x.git?token=$S" "ssh://u:$S@h.invalid/x.git" "git://u:$S@h.invalid/x.git" "u:$S@h.invalid:x.git")
  for u in "${urls[@]}"; do
    g -C "$WS" remote set-url origin "$u"
    for args in "--release $REL_A" "--dry-run" "--dry-run --set-origin $ORIGIN"; do
      # shellcheck disable=SC2086  # the words of one installer invocation
      run bash "$WS/scripts/install.sh" $args --no-mcp
      [ "$status" -eq 0 ] || { echo "$u: $args: $output" >&2; return 1; }
      says "this clone names another"
      lacks "$S" - || { echo "$u: $args" >&2; return 1; }
    done
    lacks "$S" "$STORE" || return 1
  done
  g -C "$WS" remote set-url origin "$ORIGIN"
  for u in "${urls[@]}"; do
    rm -f "$STORE/origin"; printf '%s\n' "$u" > "$STORE/origin"; chmod 444 "$STORE/origin"
    for args in "--check" "--release $REL_A" "--dry-run --set-origin $ORIGIN"; do
      # shellcheck disable=SC2086  # the words of one installer invocation
      run bash "$WS/scripts/install.sh" $args --no-mcp
      says "holds no usable URL" || [[ "$args" = *--set-origin* ]] || { echo "$u: $args" >&2; return 1; }
      [[ "$args" != *--set-origin* ]] || says "pinned now: unusable"
      lacks "$S" - || { echo "$u: $args" >&2; return 1; }
    done
  done
}

# hardening (supporting, proves no scenario): CR-25 — a new origin is recorded only where it publishes the very same release
@test "hardening (supporting, proves no scenario): CR-25 a new pinned origin that does not have the release in effect, or names another commit by it, is not recorded in its manifest" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local moved="$PARENT/moved.git" side="$PARENT/side" r="$STORE/releases/$REL_A"
  git clone -q --bare "$ORIGIN" "$moved"
  cp "$r/.release.json" "$PARENT/before.json"
  g -C "$moved" tag -d "$REL_A" >/dev/null
  pin "$moved"
  rollout "$REL_A"
  [ "$status" -ne 0 ] || { echo "$output" >&2; return 1; }
  says "origin has no tag $REL_A"
  cmp "$r/.release.json" "$PARENT/before.json"
  [ ! -w "$r" ]
  # the new origin and the clone agree on another commit under the name
  git clone -q "$moved" "$side"
  echo other > "$side/home/hooks/other"; g -C "$side" add -A; g -C "$side" commit -q -m other
  g -C "$side" tag -f "$REL_A" >/dev/null
  g -C "$side" push -q -f origin HEAD:refs/heads/main "refs/tags/$REL_A"
  g -C "$WS" fetch -q -f "$moved" "refs/heads/main" "refs/tags/$REL_A:refs/tags/$REL_A"
  rollout "$REL_A"
  [ "$status" -ne 0 ] || { echo "$output" >&2; return 1; }
  says "a published release does not move"
  cmp "$r/.release.json" "$PARENT/before.json"
  [ ! -w "$r" ]
  assert_artifacts_from "$REL_A"
}

# hardening (supporting, proves no scenario): CR-25 — a run ended at the rename leaves one manifest or the other, sealed
@test "hardening (supporting, proves no scenario): CR-25 a rollout ended by SIGTERM just before or just after the new origin is recorded leaves the old manifest or the new one, in a sealed release" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local moved="$PARENT/moved.git" r="$STORE/releases/$REL_A" real when
  mv "$ORIGIN" "$moved"
  cp "$r/.release.json" "$PARENT/before.json"
  pin "$moved"
  real="$(command -v perl)"
  for when in before after; do
    mkdir "$PARENT/$when"
    { printf '#!/bin/sh\nfor a; do last="$a"; done\ncase "$last" in */.release.json)\n'
      [ "$when" = before ] || printf '  %s "$@" || exit 1\n' "$real"
      printf '  kill -TERM "$PPID"; exit 0 ;;\nesac\nexec %s "$@"\n' "$real"
    } > "$PARENT/$when/perl"
    chmod +x "$PARENT/$when/perl"
    PATH="$PARENT/$when:$PATH" rollout "$REL_A"
    [ "$status" -eq 143 ] || { echo "$when: status $status: $output" >&2; return 1; }
    [ ! -w "$r" ] || { echo "$when: the release was left writable" >&2; return 1; }
    [ ! -w "$r/.release.json" ]
    [ ! -e "$STORE/.lock" ]
    if [ "$when" = before ]; then
      cmp "$r/.release.json" "$PARENT/before.json"
    else
      [ "$(jq -r .origin "$r/.release.json")" = "$moved" ]
      diff <(jq -S 'del(.origin)' "$r/.release.json") <(jq -S 'del(.origin)' "$PARENT/before.json")
    fi
  done
  check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# --- Hardening, AB#1072 round 2 (supporting, proves no scenario) ---------------

# within <seconds> <command...> — run it in a process group of its own, killed
# whole after <seconds> (status 137), so what blocks fails the test instead of
# hanging it: a child left behind would hold run's pipe open.
within() {
  run perl -e 'my $s = shift; my $p = fork // die; if (!$p) { setpgrp; exec @ARGV or die } $SIG{ALRM} = sub { kill "KILL", -$p }; alarm $s; waitpid $p, 0; exit($? & 127 ? 128 + ($? & 127) : $? >> 8)' "$@"
}
random_secret() { printf 's%s' "$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"; }

# hardening (supporting, proves no scenario): SR-55 — git runs a program named after a scheme it does not know
@test "hardening (supporting, proves no scenario): SR-55 only https, the ssh schemes, an scp-like URL and an absolute path are origins; any other scheme, a space at either end and http and git are refused, and no token in one is printed" {
  local S u bin="$PARENT/helper" utf8 loc; S="$(random_secret)"
  # control: git runs git-remote-<scheme> from PATH
  mkdir -p "$bin"
  printf '#!/bin/sh\n: > "%s/RAN"\nexit 1\n' "$PARENT" > "$bin/git-remote-foo"
  chmod +x "$bin/git-remote-foo"
  PATH="$bin:$PATH" git ls-remote foo://h.invalid/x >/dev/null 2>&1 || true
  [ -e "$PARENT/RAN" ]; rm "$PARENT/RAN"
  pin foo://h.invalid/x
  PATH="$bin:$PATH" run bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
  [ "$status" -ne 0 ]
  [ ! -e "$PARENT/RAN" ] || { echo "a helper named after the scheme ran: $output" >&2; return 1; }
  says "its scheme is refused: only https://, ssh://, git+ssh:// and ssh+git:// are asked, in lower case"
  rm -rf "$STORE"
  # what --set-origin says of each, before it asks anything; none is printed
  # with what may be a token
  for u in "foo://$S@h.invalid/x=>its scheme is refused" "1foo://h.invalid/x=>its scheme is refused" "foo_b://h.invalid/x=>its scheme is refused" \
           "ftp://$S@h.invalid/x=>its scheme is refused" "ext://h.invalid/x=>its scheme is refused" "EXT://h.invalid/x=>its scheme is refused" \
           "SSH://git@h.invalid/x=>its scheme is refused" "HTTPS://$S@h.invalid/x=>its scheme is refused" "git+https://h.invalid/x?t=$S=>its scheme is refused" \
           "http://h.invalid/x=>do not authenticate the server" "HTTP://h.invalid/x?t=$S=>do not authenticate the server" "git://h.invalid/x=>do not authenticate the server" \
           " https://h.invalid/x?t=$S=>a leading or trailing space is refused" " https://$S@h.invalid/x=>a leading or trailing space is refused" \
           "https://h.invalid/x =>a leading or trailing space is refused" " /srv/x.git=>a leading or trailing space is refused" \
           "foo::https://h.invalid/x?t=$S=>a transport helper" "foo::https://h.invalid/x#$S=>a transport helper" "x/https://h.invalid/x?t=$S=>a relative path is refused" \
           ":x=>neither a URL" "a b:x=>neither a URL"; do
    run bash "$WS/scripts/install.sh" --set-origin "${u%%=>*}" </dev/null
    [ "$status" -eq 1 ] || { echo "$u: $output" >&2; return 1; }
    says "is not one install.sh asks: " && says "${u##*=>}" || { echo "$u" >&2; return 1; }
    lacks "$S" - || { echo "$u: $output" >&2; return 1; }
    [ ! -e "$STORE" ]
  done
  utf8="$(utf8_locale)"; [ -n "$utf8" ]
  for loc in C "$utf8"; do
    for u in 'https://h.invalid/x' 'ssh://git@h.invalid:22/x' 'git+ssh://git@h.invalid/x' 'ssh+git://[fd00::10]/x' 'h.invalid:x' 'g@h.invalid:a b' '[fd00::10]:x' '/srv/a b.git' '/srv/x.git/'; do
      LC_ALL="$loc" in_installer 'origin_url_problem "$1"' "$u"
      [ "$status" -eq 0 ] && [ -z "$output" ] || { echo "$loc: $u: $output" >&2; return 1; }
    done
  done
}

# hardening (supporting, proves no scenario): SR-56 — the prompt hides nothing that decides which repository is meant
@test "hardening (supporting, proves no scenario): SR-56 --set-origin shows the user name of an ssh or scp-like URL, new and pinned, and a clone whose user name differs is reported there and by a rollout" {
  local S u; S="$(random_secret)"
  g -C "$WS" remote set-url origin kjell@server.invalid:harness.git
  for u in mallory@server.invalid:harness.git ssh://mallory@server.invalid/harness.git; do
    run bash "$WS/scripts/install.sh" --dry-run --set-origin "$u"
    [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
    says "  to be pinned: $u"
    says "  this clone names another: ***@server.invalid:harness.git, with another user name, which is not printed"
    pin "$u"
    run bash "$WS/scripts/install.sh" --dry-run --set-origin https://h.invalid/x.git
    says "  pinned now: $u"
    rm -rf "$STORE"
  done
  # no user name at all is another one too, and a rollout says it as well,
  # masked as everywhere else
  pin mallory@server.invalid:harness.git
  for u in kjell@server.invalid:harness.git server.invalid:harness.git; do
    g -C "$WS" remote set-url origin "$u"
    GIT_SSH_COMMAND=false run bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
    [ "$status" -ne 0 ]
    says "server.invalid:harness.git, with another user name, which is not printed) than the one pinned in the release store (***@server.invalid:harness.git)"
    lacks mallory - && lacks kjell -
  done
  # the same user name: nothing to report, whatever password the clone's holds
  pin ssh://git@h.invalid/x.git
  g -C "$WS" remote set-url origin "ssh://git:$S@h.invalid/x.git"
  run bash "$WS/scripts/install.sh" --dry-run --set-origin ssh://git@h.invalid/x.git
  [ "$status" -eq 0 ]
  lacks "this clone names another" -
  lacks "$S" -
  # a password, and an http(s) user-info, are shown by neither
  g -C "$WS" remote set-url origin "ssh://u:$S@h.invalid/x.git"
  run bash "$WS/scripts/install.sh" --dry-run --set-origin "https://$S:$S@h.invalid/x.git"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  says "  to be pinned: https://h.invalid/x.git"
  says "  this clone names another: ssh://***@h.invalid/x.git"
  lacks "$S" -
}

# hardening (supporting, proves no scenario): SR-57 — what an agent writes into the clone's config stops no way back
@test "hardening (supporting, proves no scenario): SR-57 an include of a FIFO in the clone's config hangs neither a rollback, a repair, --set-origin nor a rollout, and the rollback is done" {
  local args
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rollout "$REL_B"; [ "$status" -eq 0 ]
  mkfifo "$PARENT/fifo"
  printf '[include]\n\tpath = %s\n' "$PARENT/fifo" >> "$WS/.git/config"
  # three seconds instead of ten, to keep the test short
  perl -pi -e 's/^CLONE_WAIT=10$/CLONE_WAIT=3/' "$WS/scripts/install.sh"
  within 60 bash "$WS/scripts/install.sh" --no-mcp --rollback
  [ "$status" -eq 1 ] || { echo "--rollback: status $status: $output" >&2; return 1; }
  says "warn: the origin this clone names was not compared with the pinned one, which is asked: git did not get through this clone's config"
  says "this clone's git wiring was neither judged nor changed"
  says "The rollback step itself reported no problem"
  assert_artifacts_from "$REL_A"
  [ ! -e "$STORE/.lock" ]
  check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  rm "$CLAUDE_DIR/hooks"
  within 60 bash "$WS/scripts/install.sh" --no-mcp
  [ "$status" -eq 1 ] || { echo "a repair: status $status: $output" >&2; return 1; }
  assert_artifacts_from "$REL_A"
  # --set-origin still asks its question, and still pins
  within 60 bash "$WS/scripts/install.sh" --dry-run --set-origin "$ORIGIN"
  [ "$status" -eq 0 ] || { echo "--set-origin: status $status: $output" >&2; return 1; }
  says "warn: the origin this clone names was not compared with it: git did not get through"
  set_origin "$ORIGIN"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  says 'Type "yes"'
  # what has to read the clone is refused, in time
  for args in "--no-mcp --release $REL_B" "--check-workspace"; do
    # shellcheck disable=SC2086  # the words of one installer invocation
    within 60 bash "$WS/scripts/install.sh" $args
    [ "$status" -eq 1 ] || { echo "$args: status $status: $output" >&2; return 1; }
    says "FAIL: " && says "git did not get through this clone's config"
  done
  assert_artifacts_from "$REL_A"
}

# ssh_recorder — a GIT_SSH_COMMAND that connects to nothing and writes what git
# gave it to $SSH_ASKED: "[user@]host|port|path".
ssh_recorder() {
  mkdir -p "$PARENT/stub"
  export SSH_ASKED="$PARENT/asked" SSH_STUB="$PARENT/stub/ssh"
  cat > "$SSH_STUB" <<'SH'
#!/bin/bash
port=
while :; do case "$1" in -o) shift 2 ;; -p) port="$2"; shift 2 ;; *) break ;; esac; done
[ "$#" -eq 2 ] || { echo "unexpected: $*" >> "$SSH_ASKED"; exit 1; }
path="${2#git-upload-pack \'}"
printf '%s|%s|%s\n' "$1" "$port" "${path%\'}" >> "$SSH_ASKED"
exit 1
SH
  chmod +x "$SSH_STUB"
}
# as_read <url> — the same three as anyone reads them in an ssh or scp-like URL:
# the host ends at the first '/' of a URL and at the ':' of user@host:path, an
# escape is one character, and /~user is that user's home.
as_read() {
  local u="$1" who port='' path
  case "$u" in
    *://*)
      u="${u#*://}" who="${u%%/*}" path="/${u#*/}"
      if [[ "$who" =~ :([0-9]+)$ ]]; then port="${BASH_REMATCH[1]}" who="${who%:*}"; fi
      path="$(printf '%b' "${path//%/\\x}")"
      ;;
    *]:*) who="${u%%]:*}]" path="${u#*]:}" ;;
    *) who="${u%%:*}" path="${u#*:}" ;;
  esac
  case "$path" in '/~'*) path="${path#/}" ;; esac
  printf '%s|%s|%s\n' "$(tr -d '[]' <<<"$who")" "$port" "$path"
}

# hardening (supporting, proves no scenario): R71 SR-61 — the Operator confirms what is asked
@test "hardening (supporting, proves no scenario): R71 SR-61 the host, user, port and path that ssh is given for every ssh and scp-like form --set-origin accepts are the ones it shows" {
  local u shown accepted=0
  ssh_recorder
  # the first 24 are taken; of the rest, which git reads otherwise than they are
  # written, whatever is taken would have to be asked as shown
  for u in ssh://git@h.invalid/org/repo.git ssh://h.invalid/org/repo.git ssh://git@h.invalid:22/x.git ssh://h.invalid:65535/x \
           git+ssh://git@h.invalid/x.git ssh+git://git@h.invalid:7/x.git 'ssh://git@[fd00::10]/x.git' 'ssh://[fd00::10]:2222/x.git' \
           'ssh://[::ffff:192.0.2.1]/x' ssh://h.invalid/~me/x.git 'ssh://git@h.invalid/v3/org/My%20Project/a%26b/x' 'ssh://git@h.invalid/a%2540b/c%23d?e#f' \
           'ssh://git@h.invalid/a[b]:c' ssh://first.last+x@my_host-1.h.invalid./x \
           git@h.invalid:org/repo.git h.invalid:x alias:/srv/x.git git@h.invalid:~me/x.git git@h.invalid:/~me/x.git 'git@h.invalid:v3/org/My%20Project/x' \
           'git@h.invalid:My Project/x~1' git@h.invalid:22/x '[fd00::10]:x.git' 'git@[fd00::10]:/x.git' \
           'git@h.invalid:a~evil/x' 'ssh://git%40evil.invalid%2Fx@github.invalid/org/repo.git' 'ssh://git@github.invalid/org%40[evil.invalid]/repo.git' \
           'ssh://git@[evil.invalid]github.invalid/org/repo.git' 'ssh://git%3Apassw0rd@github.invalid/o/harness.git' 'ssh://git@[fd00:22]/x' 'git@[h.invalid:22]:x'; do
    run bash "$WS/scripts/install.sh" --dry-run --set-origin "$u"
    if [ "$status" -ne 0 ]; then
      [ "$accepted" -ge 24 ] || { echo "$u: $output" >&2; return 1; }
      continue
    fi
    accepted=$((accepted + 1))
    shown="$(sed -n 's/^  to be pinned: //p' <<<"$output")"
    [ "$shown" = "$u" ] || { echo "$u is shown as $shown" >&2; return 1; }
    pin "$u"
    : > "$SSH_ASKED"
    GIT_SSH_COMMAND="$SSH_STUB" run bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
    [ "$status" -eq 1 ]
    [ "$(as_read "$shown")" = "$(cat "$SSH_ASKED")" ] || { echo "shown as $shown, asked as $(cat "$SSH_ASKED")" >&2; return 1; }
    # and what a rollout prints hides the user name, and what follows a '?', alone
    case "$u" in
      *://*@*) shown="${u%%://*}://***@${u#*@}" ;;
      *@*) shown="***@${u#*@}" ;;
    esac
    says "could not ask origin (${shown%%\?*}"
    rm -rf "$STORE"
  done
}

# hardening (supporting, proves no scenario): R71 SR-61 — and what would be asked otherwise is refused
@test "hardening (supporting, proves no scenario): R71 SR-61 a URL whose host, user or path git, ssh or curl reads otherwise than it is written is refused, by --set-origin and as a pin, and a password in it is not printed" {
  local S u; S="$(random_secret)"
  ssh_recorder
  # controls: git asks another host than the one such a URL reads as, sends a
  # password written with %3A, and drops the start of a path
  for u in 'ssh://git%40evil.invalid%2Fx@github.invalid/org/repo.git=>git@evil.invalid||/x@github.invalid/org/repo.git' \
           'ssh://git@github.invalid/org%40[evil.invalid]/repo.git=>git@github.invalid/org@evil.invalid||/repo.git' \
           'ssh://git@[evil.invalid]github.invalid/org/repo.git=>git@evil.invalid||/org/repo.git' \
           "ssh://git%3A$S@github.invalid/x=>git:$S@github.invalid||/x" 'git@h.invalid:a~evil/x=>git@h.invalid||~evil/x'; do
    : > "$SSH_ASKED"
    GIT_SSH_COMMAND="$SSH_STUB" git ls-remote "${u%%=>*}" >/dev/null 2>&1 || true
    [ "$(cat "$SSH_ASKED")" = "${u##*=>}" ] || { echo "$u: git gave ssh $(cat "$SSH_ASKED")" >&2; return 1; }
  done
  : > "$SSH_ASKED"
  local pc="a '%' in the user name or the host is refused" form="not a plain [user@]host[:port]" esc="an escape in its path is refused" scp="neither a URL, nor user@host:path"
  for u in "ssh://git%40evil.invalid%2Fx@github.invalid/org/repo.git=>$pc" "ssh://git%40evil.invalid%2F@github.invalid/o/harness.git=>$pc" \
           "ssh://git%40shared.invalid%2Fhome%2Fmallory%2F@github.invalid/x=>$pc" "ssh://git%3A$S@github.invalid/o/harness.git=>$pc" "ssh://u%3a$S@h.invalid/x=>$pc" \
           "git+ssh://git%40evil.invalid%2F@h.invalid/x=>$pc" "ssh+git://git%40evil.invalid%2F@h.invalid/x=>$pc" "ssh://h.invalid%3A22/x=>$pc" "git%3A$S@h.invalid:x=>$pc" \
           "ssh://git@github.invalid/org%40[evil.invalid]/repo.git=>$esc" "ssh://git@h.invalid/%7Emallory/x=>$esc" "ssh://git@h.invalid/a%2Fb=>$esc" "ssh://git@h.invalid/a%2fb=>$esc" \
           "ssh://git@h.invalid/a%3Ab=>$esc" "ssh://git@h.invalid/a%5Bb%5D=>$esc" "ssh://dom\\me@h.invalid/x=>a user name is letters, digits" "ssh://git@h.invalid/a/%2e%2E/b=>$esc" "ssh://git@h.invalid/%65vil/x=>$esc" "ssh://git@h.invalid/a%0Ab=>$esc" \
           "ssh://git@h.invalid/a%1b[2J=>$esc" "ssh://git@h.invalid/a%7F=>$esc" "ssh://git@h.invalid/a%00b=>$esc" "ssh://git@h.invalid/%C3%A9=>$esc" "ssh://git@h.invalid/a%zz=>$esc" "ssh://git@h.invalid/a%2=>$esc" \
           "ssh://git@[evil.invalid]github.invalid/org/repo.git=>$form" "ssh://git@[fd00::10]github.invalid/x=>$form" "ssh://[evil.invalid]/x=>$form" "ssh://git@[fd00:22]/x=>$form" "ssh://git@h.invalid?x/y=>$form" \
           "ssh://git@h.invalid:99999/x=>$form" "ssh://git@h.invalid:22:33/x=>$form" "ssh://git@h.invalid:/x=>$form" "ssh://@h.invalid/x=>$form" "ssh://git@-oX/x=>$form" "ssh:///h.invalid/x=>$form" \
           "ssh://git@h.invalid=>it names no path" "ssh://git@h.invalid/a@[evil.invalid]/x=>an '@' after anything but a plain user name" "git@h.invalid:x@[evil.invalid]:y=>an '@' after anything but a plain user name" \
           "[git@h.invalid:22]:x=>write ssh://[user@]host:port/path" "[h.invalid:22]:x=>write ssh://[user@]host:port/path" \
           "git@h.invalid:a~evil/x=>a '~' as the second character of the path" "git@[h.invalid:22]:x=>$scp" "git@[evil.invalid]h.invalid:x=>$scp" "@h.invalid:x=>$scp" \
           "https://%65vil.invalid/x=>$pc" "https:///evil.invalid/x=>$form" "https://github.invalid\\.evil.invalid/x=>$form" "https://h.invalid:99999/x=>$form" "https://h.invalid/good/%2e%2E/evil/x=>an escaped '.'"; do
    run bash "$WS/scripts/install.sh" --set-origin "${u%%=>*}" </dev/null
    [ "$status" -eq 1 ] || { echo "$u: $output" >&2; return 1; }
    says "is not one install.sh asks: " && says "${u##*=>}" || { echo "$u" >&2; return 1; }
    lacks "$S" - || { echo "$u: $output" >&2; return 1; }
    [ ! -e "$STORE" ]
  done
  # %40 is advised where it is taken, and nowhere else
  for u in ssh://git@h.invalid/me@corp/x git@h.invalid:me@corp/x https://h.invalid/me@corp/x; do
    run bash "$WS/scripts/install.sh" --set-origin "$u" </dev/null
    [ "$status" -eq 1 ]
    case "$u" in https:*) says "as %40)" ;; *) lacks "%40" - ;; esac
  done
  run bash "$WS/scripts/install.sh" --dry-run --set-origin 'https://h.invalid/~me%40corp/a%20b/%C3%A9.git'
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # one that an earlier installer pinned is not asked either
  pin 'ssh://git%40evil.invalid%2Fx@github.invalid/org/repo.git'
  GIT_SSH_COMMAND="$SSH_STUB" run bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
  [ "$status" -eq 1 ]
  says "bash scripts/install.sh --set-origin <url>"
  [ ! -s "$SSH_ASKED" ] || { echo "ssh was run: $(cat "$SSH_ASKED")" >&2; return 1; }
}

# https_asked <url> — the URL curl asks for when git is given <url>: git adds
# info/refs, and curl normalizes the whole before it connects, which it does not
# get to: its proxy is a closed port of this machine.
https_asked() {
  local u="$1"
  case "$u" in */) ;; *) u="$u/" ;; esac
  curl -q -g -s -o /dev/null --noproxy '' --proxy http://127.0.0.1:1 -w '%{url_effective}' "${u}info/refs?service=git-upload-pack" || true
}
# git_was_given <words> — the last argument of the first git command <words> in
# the trace $PARENT/trace, in which git quotes each for a shell.
git_was_given() {
  local args
  args="$(sed -n "s/^.*trace: $1 //p" "$PARENT/trace" | head -n 1)"
  eval "set -- $args"
  [ "$#" -eq 0 ] || printf '%s' "${!#}"
}

# hardening (supporting, proves no scenario): R74 SR-63 R75 — the same for the kinds ssh is not asked for
@test "hardening (supporting, proves no scenario): R74 SR-63 R75 the URL curl asks for every https form --set-origin accepts, and the path git opens for every local one, are the ones it shows" {
  local u shown given asked n=0 taken=24 p="$PARENT/local"
  local -a closed=(env https_proxy=http://127.0.0.1:1 HTTPS_PROXY=http://127.0.0.1:1 no_proxy= NO_PROXY= GIT_TRACE="$PARENT/trace")
  # controls: curl's answer shows what it rewrites
  [ "$(https_asked https://github.invalid/trusted/harness.git/../../mallory/harness.git)" = "https://github.invalid/mallory/harness.git/info/refs?service=git-upload-pack" ]
  [ "$(https_asked https://010.0.0.1/x)" = "https://8.0.0.1/x/info/refs?service=git-upload-pack" ]
  # the first $taken are taken; of the rest, which curl or a resolver reads
  # otherwise, whatever is taken would have to be asked as shown
  for u in https://github.invalid/org/repo.git https://gitlab.invalid/group/sub/subsub/repo.git https://dev.azure.invalid/org/My%20Project/_git/My%20Repo \
           https://h.invalid:8443/x.git https://h.invalid:443/x https://h.invalid:65535/x 'https://[fd00::10]/x.git' 'https://[fd00::10]:8443/x' 'https://[::ffff:192.0.2.1]/x' \
           https://192.0.2.1/x https://0.0.0.255:1/x https://10.h.invalid/x https://H.Invalid/Org/x https://my_host-1.h.invalid./x \
           https://h.invalid https://h.invalid/ https://h.invalid/x.git/ https://h.invalid//a//x.git// \
           https://h.invalid/.github/..x/y../.../z. 'https://h.invalid/~me/x' "https://h.invalid/a!\$&'()*+,;=:b" 'https://h.invalid/me%40corp/%C3%A9/%3a%22%5b' https://h.invalid/a%2520b https://h.invalid/a%23b%3Fc \
           https://github.invalid/trusted/harness.git/../../mallory/harness.git https://h.invalid/a/./b https://h.invalid/a/.. https://h.invalid/a/. https://h.invalid/../a \
           https://010.0.0.1/x https://0x7f.1/x https://0X7F.0.0.1/x https://127.1/x https://2130706433/x 'https://[::ffff:010.0.0.1]/x' https://h.invalid:0443/x 'https://h.invalid/a b'; do
    n=$((n + 1))
    run bash "$WS/scripts/install.sh" --dry-run --set-origin "$u"
    if [ "$status" -ne 0 ]; then
      [ "$n" -gt "$taken" ] || { echo "$u: $output" >&2; return 1; }
      continue
    fi
    shown="$(sed -n 's/^  to be pinned: //p' <<<"$output")"
    [ "$shown" = "$u" ] || { echo "$u is shown as $shown" >&2; return 1; }
    pin "$u"
    : > "$PARENT/trace"
    run "${closed[@]}" bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
    [ "$status" -eq 1 ]
    says "could not ask origin ($u)"
    given="$(git_was_given 'run_command: git remote-https')"
    [ "$given" = "$shown" ] || { echo "shown as $shown, given to git-remote-https as $given" >&2; return 1; }
    asked="$(https_asked "$given")"
    [ "$asked" = "${shown%/}/info/refs?service=git-upload-pack" ] || { echo "shown as $shown, asked as $asked" >&2; return 1; }
    rm -rf "$STORE"
  done
  # a local path: '..' after a link is taken from where the link leads, where a
  # reading of the text alone finds nothing
  mkdir -p "$p/else/dir" "$p/a b:c/%2e%2e" "$p/it's"
  for u in "$p/else/x.git" "$p/a b:c/x.git" "$p/a b:c/%2e%2e/x.git" "$p/it's/x.git"; do git clone -q --bare "$ORIGIN" "$u"; done
  ln -s "$p/else/dir" "$p/link"
  ln -s else/x.git "$p/by-link"
  for u in "$ORIGIN" "$ORIGIN/" "$ORIGIN//" "${ORIGIN%.git}" "$p/a b:c/x.git" "$p/a b:c/%2e%2e/x" "$p/it's/x.git" "$p//else/./x.git" "$p/it's/../else/x.git" "$p/link/../x.git" "$p/by-link"; do
    run bash "$WS/scripts/install.sh" --dry-run --set-origin "$u"
    [ "$status" -eq 0 ] || { echo "$u: $output" >&2; return 1; }
    shown="$(sed -n 's/^  to be pinned: //p' <<<"$output")"
    pin "$u"
    : > "$PARENT/trace"
    GIT_TRACE="$PARENT/trace" run bash "$WS/scripts/install.sh" --no-mcp --dry-run --release "$REL_A"
    [ "$status" -eq 0 ] || { echo "$u: $output" >&2; return 1; }
    given="$(git_was_given 'built-in: git upload-pack')"
    [ "$given" = "$u" ] && [ "$shown" = "$u" ] || { echo "$u is shown as $shown and opened as $given" >&2; return 1; }
    rm -rf "$STORE"
  done
}

# hardening (supporting, proves no scenario): R74 SR-63 R75 SR-64 — and every other form is refused
@test "hardening (supporting, proves no scenario): R74 SR-63 R75 SR-64 a '.' or '..' segment, a host of numbers curl or a resolver reads as another, and a character or escape an https path does not keep are refused, by --set-origin and as a pin, and no escaped password is printed" {
  local S u; S="$(random_secret)"
  local seg="a '.' or '..' segment in the path is refused" num="a host of numbers is refused" raw="a character in its path is refused" esc="an escape in its path is refused" pc="a '%' in the user name or the host is refused"
  for u in "https://github.invalid/trusted/harness.git/../../mallory/harness.git=>$seg" "https://h.invalid/a/../b=>$seg" "https://h.invalid/a/./b=>$seg" "https://h.invalid/a/..=>$seg" "https://h.invalid/a/.=>$seg" \
           "https://h.invalid/../a=>$seg" "https://h.invalid/./a=>$seg" "https://h.invalid/a/../=>$seg" "https://h.invalid/a//..//b=>$seg" \
           "ssh://git@h.invalid/srv/trusted.git/../mallory.git=>$seg" "ssh://git@h.invalid/./x=>$seg" "git+ssh://git@h.invalid/a/..=>$seg" \
           "git@h.invalid:trusted.git/../mallory.git=>$seg" "git@h.invalid:../x.git=>$seg" "git@h.invalid:..=>$seg" "git@h.invalid:/a/./x=>$seg" \
           "https://h.invalid/a/%2e%2E/b=>an escaped '.' (%2E)" "https://h.invalid/a/.%2e/b=>an escaped '.' (%2E)" "https://h.invalid/x%2Egit=>an escaped '.' (%2E)" \
           "https://010.0.0.1/x=>$num" "https://0x7f.1/x=>$num" "https://0X7F.0.0.1/x=>$num" "https://127.1/x=>$num" "https://2130706433/x=>$num" "https://0/x=>$num" "https://0x/x=>$num" "https://192.0.2.1./x=>$num" \
           "https://192.0.2.256/x=>$num" "https://192.0.2.1.5/x=>$num" "https://192.0.2.01:443/x=>$num" "https://1..2/x=>$num" "https://[::ffff:010.0.0.1]/x=>$num" "https://[::127.1]/x=>$num" \
           "ssh://git@010.0.0.1/x=>$num" "ssh://0x7f.1:22/x=>$num" "ssh://git@[::ffff:010.0.0.1]/x=>$num" "git@2130706433:x=>$num" "127.1:x=>$num" \
           "https://h.invalid/a b=>a space as %20" "https://h.invalid/trusted\\..\\mallory=>$raw" "https://h.invalid/a[b]=>$raw" "https://h.invalid/a\"b=>$raw" "https://h.invalid/{a,b}=>$raw" "https://h.invalid/a|b^c=>$raw" "https://h.invalid/<a>\`b=>$raw" \
           "https://h.invalid/a%2F..%2Fb=>$esc" "https://h.invalid/a%2fb=>$esc" "https://h.invalid/a%5C..%5Cb=>$esc" "https://h.invalid/%6Dallory=>$esc" "https://h.invalid/%7Eme=>$esc" "https://h.invalid/a%2Db=>$esc" "https://h.invalid/a%5fb=>$esc" "https://h.invalid/a%31=>$esc" \
           "https://h.invalid/a%00b=>$esc" "https://h.invalid/a%0d%0Ab=>$esc" "https://h.invalid/a%7F=>$esc" "https://h.invalid/a%zz=>$esc" "https://h.invalid/a%2=>$esc" "https://h.invalid/a%=>$esc" \
           "ssh://git%3A$S%40h.invalid/x.git=>$pc" "https://u%3A$S%40h.invalid/x=>$pc" "u%3A$S%40h.invalid:x=>$pc" "u:$S%40h.invalid:x=>a %40 in the path is refused" "ssh://u:$S/more%40h.invalid/x=>not a plain [user@]host[:port]" \
           "/u:$S%40h.invalid/x=>could be a password" "/u%3A$S%40h.invalid/x=>could be a password" "/u%3a$S@h.invalid/x=>could be a password"; do
    run bash "$WS/scripts/install.sh" --set-origin "${u%%=>*}" </dev/null
    [ "$status" -eq 1 ] || { echo "$u: $output" >&2; return 1; }
    says "is not one install.sh asks: " && says "${u##*=>}" || { echo "$u" >&2; return 1; }
    lacks "$S" - || { echo "$u: $output" >&2; return 1; }
    [ ! -e "$STORE" ]
  done
  # controls: the same shapes in ssh forms that hold a name or an address
  for u in ssh://git@192.0.2.1/x git@192.0.2.1:x '[::ffff:192.0.2.1]:x' ssh://10.h.invalid/x 1.a:x ssh://git@h.invalid/.a/..b/c. git@h.invalid:.config.git git@h.invalid:~/x; do
    run bash "$WS/scripts/install.sh" --dry-run --set-origin "$u"
    [ "$status" -eq 0 ] || { echo "$u: $output" >&2; return 1; }
  done
  # one that an earlier installer pinned is not asked either
  for u in https://github.invalid/trusted/harness.git/../../mallory/harness.git https://010.0.0.1/x; do
    pin "$u"
    : > "$PARENT/trace"
    GIT_TRACE="$PARENT/trace" https_proxy=http://127.0.0.1:1 no_proxy='' NO_PROXY='' run bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
    [ "$status" -eq 1 ]
    says "bash scripts/install.sh --set-origin <url>"
    lacks remote-https "$PARENT/trace"
  done
}

# hardening (supporting, proves no scenario): R74 — '..', '.' and links in a local origin are judged as the file system follows them
@test "hardening (supporting, proves no scenario): R74 the checkout guard and the shared-directory warning of --set-origin follow every '..', '.' and link in a local origin, one that leaves again included" {
  local u at="$PARENT/shared" p="$PARENT/plain"
  mkdir -p "$p/deep" "$p/x" "$at/d" "$PARENT/own/deep"
  git clone -q --bare "$ORIGIN" "$WS/inside.git"
  git clone -q --bare "$ORIGIN" "$PARENT/own/o.git"
  ln -s "$WS/home" "$p/into"
  ln -s "$WS/home/../../own/o.git" "$p/across"
  for u in "$p/into/../inside.git" "$p/./deep/../../ws/./inside.git" "$WS/home/../../own/o.git" "$p/across" "$p/into/../../own/o.git"; do
    # control: git takes it
    git ls-remote "$u" "refs/tags/$REL_A" | grep -q "$REL_A" || { echo "git does not take $u" >&2; return 1; }
    run bash "$WS/scripts/install.sh" --set-origin "$u" </dev/null
    [ "$status" -eq 1 ]
    says "a git checkout ($WS)" || { echo "$u" >&2; return 1; }
  done
  # through a directory others can write, and out of it again
  ln -s "$PARENT/own/o.git" "$at/onward"
  ln -s "$at/onward" "$PARENT/own/chain"
  ln -s "$at/d/../../own/o.git" "$PARENT/own/dots"
  mkdir "$PARENT/own/empty"
  ln -s "$at/onward" "$PARENT/own/empty.git"
  chmod 1777 "$at"
  for u in "$at/onward" "$PARENT/own/chain" "$PARENT/own/dots" "$at/d/../../own/o.git" "$PARENT/own/deep/../chain" "$PARENT/own/empty"; do
    git ls-remote "$u" "refs/tags/$REL_A" | grep -q "$REL_A" || { echo "git does not take $u" >&2; return 1; }
    run bash "$WS/scripts/install.sh" --dry-run --set-origin "$u"
    [ "$status" -eq 0 ] || { echo "$u: $output" >&2; return 1; }
    says "warn: $at, on the way to that origin, is writable by group or others" || { echo "$u" >&2; return 1; }
  done
  # control: beside it
  run bash "$WS/scripts/install.sh" --dry-run --set-origin "$PARENT/own/deep/../o.git"
  [ "$status" -eq 0 ]
  lacks "warn: $at, " -
}

# two_releases — release B over A, with a clone whose git wiring is not set yet
# ($PARENT/config.clean), a FIFO nothing writes to, and a short limit on git.
two_releases() {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  cp "$WS/.git/config" "$PARENT/config.set"
  rollout "$REL_B"; [ "$status" -eq 0 ]
  g -C "$WS" config --unset core.hooksPath
  cp "$WS/.git/config" "$PARENT/config.clean"
  mkfifo "$PARENT/fifo"
  perl -pi -e 's/^CLONE_WAIT=10$/CLONE_WAIT=2/' "$WS/scripts/install.sh"
}

# hardening (supporting, proves no scenario): SR-62 — no git call reads the Operator's terminal
@test "hardening (supporting, proves no scenario): SR-62 with an include of /dev/stdin in the clone's config and a stdin that stays open and silent, every mode that reads the clone comes to its normal end" {
  local args
  two_releases
  mkfifo "$PARENT/silent"
  exec 9<>"$PARENT/silent"
  printf '[include]\n\tpath = /dev/stdin\n' >> "$PARENT/config.clean"
  cp "$PARENT/config.clean" "$WS/.git/config"
  # control: git waits on such a stdin
  within 2 git -C "$WS" config --get core.hooksPath <&9
  [ "$status" -eq 137 ]
  # a rollback, a repair, a rollout: each writes the git wiring as well
  for args in "--no-mcp --rollback" "--no-mcp" "--no-mcp --release $REL_B" "--check-workspace" "--dry-run --set-origin $ORIGIN"; do
    [ "$args" = --check-workspace ] || cp "$PARENT/config.clean" "$WS/.git/config"
    # shellcheck disable=SC2086  # the words of one installer invocation
    within 40 bash "$WS/scripts/install.sh" $args <&9
    [ "$status" -eq 0 ] || { echo "install.sh $args: status $status: $output" >&2; return 1; }
    case "$args" in
      *--rollback|--no-mcp) assert_artifacts_from "$REL_A" ;;
      *) assert_artifacts_from "$REL_B" ;;
    esac
    case "$args" in --no-mcp*) [ "$(g config -f "$WS/.git/config" core.hooksPath)" = scripts/git-hooks ] ;; esac
  done
  exec 9>&-
}

# hardening (supporting, proves no scenario): R72 — nor is there a wait for a file the config names, or an ignore file
@test "hardening (supporting, proves no scenario): R72 a FIFO that core.excludesFile or core.attributesFile names, or that is an ignore file, hangs neither --check-workspace, a rollback, a repair, a migration nor the check of a store in a checkout" {
  local how farm
  two_releases
  # attributesFile is a control: none of these git calls opens it (R78)
  for how in excludesFile info/exclude .gitignore attributesFile; do
    cp "$PARENT/config.set" "$WS/.git/config"
    rm -rf "$WS/.git/info/exclude" "$WS/deep"
    case "$how" in
      excludesFile|attributesFile) g -C "$WS" config "core.$how" "$PARENT/fifo" ;;
      info/exclude) mkfifo "$WS/.git/info/exclude" ;;
      .gitignore) mkdir "$WS/deep"; : > "$WS/deep/f"; mkfifo "$WS/deep/.gitignore" ;;
    esac
    within 40 bash "$WS/scripts/install.sh" --check-workspace </dev/null
    # what it could not ask is named; the wiring, which it could, is judged
    says "ok:   core.hooksPath is scripts/git-hooks" || { echo "$how: status $status" >&2; return 1; }
    lacks "Alarm clock" -
    if [ "$how" = attributesFile ]; then [ "$status" -eq 0 ]; continue; fi
    [ "$status" -eq 1 ]
    says "FAIL: could not inspect the repo tree for runtime entries — git ls-files was stopped: git did not get through this clone's config" || { echo "$how" >&2; return 1; }
  done
  rm -rf "$WS/deep"
  cp "$PARENT/config.set" "$WS/.git/config"
  # without perl there is no limit, so nothing is asked, by name
  farm="$(no_perl_path)"
  within 40 env PATH="$farm" bash "$WS/scripts/install.sh" --check-workspace </dev/null
  [ "$status" -eq 1 ]
  says "core.hooksPath was neither judged nor changed: perl, which limits how long git may take on a clone, is not on PATH"
  g -C "$WS" config core.excludesFile "$PARENT/fifo"
  within 40 bash "$WS/scripts/install.sh" --no-mcp --rollback </dev/null
  [ "$status" -eq 0 ] || { echo "a rollback: status $status: $output" >&2; return 1; }
  within 40 bash "$WS/scripts/install.sh" --no-mcp </dev/null
  [ "$status" -eq 0 ] || { echo "a repair: status $status: $output" >&2; return 1; }
  assert_artifacts_from "$REL_A"
  # the store in another checkout, whose config an agent can write too
  git init -q "$HOME"
  echo '/.claude-harness/' > "$HOME/.gitignore"
  within 40 bash "$WS/scripts/install.sh" --check </dev/null
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  g -C "$HOME" config core.excludesFile "$PARENT/fifo"
  within 40 bash "$WS/scripts/install.sh" --check </dev/null
  [ "$status" -eq 1 ] || { echo "a store in a checkout: status $status: $output" >&2; return 1; }
  says "and whether that ignores it could not be asked: git did not get through this clone's config ($HOME/.git)"
  rm -rf "$HOME/.git"
  # the migration off a whole-repo ~/.claude link moves nothing it could not list
  mv "$CLAUDE_DIR" "$PARENT/was-claude"; ln -s "$WS" "$CLAUDE_DIR"
  within 40 bash "$WS/scripts/install.sh" --no-mcp --release "$REL_B" </dev/null
  [ "$status" -eq 1 ] || { echo "a migration: status $status: $output" >&2; return 1; }
  says "cannot enumerate runtime entries — git ls-files was stopped: git did not get through this clone's config"
  [ -L "$CLAUDE_DIR" ]
  [ "$(readlink "$STORE/current")" = "releases/$REL_A" ]
}

# turning_git <last words of a git call> — a git on $TURNED that answers the
# first call ending in them, and then leaves an include of the FIFO in the
# clone's config: the agent's best timing.
turning_git() {
  local real; real="$(type -P git)"
  TURNED="$PARENT/turned"
  rm -rf "$TURNED"; mkdir "$TURNED"
  cp "$PARENT/config.clean" "$WS/.git/config"
  cat > "$TURNED/git" <<SH
#!/bin/bash
case "\$*" in *"$1")
  if [ ! -e "$TURNED/done" ]; then
    "$real" "\$@"; rc=\$?
    : > "$TURNED/done"
    printf '[include]\n\tpath = %s\n' "$PARENT/fifo" >> "$WS/.git/config"
    exit "\$rc"
  fi ;;
esac
exec "$real" "\$@"
SH
  chmod +x "$TURNED/git"
}

# hardening (supporting, proves no scenario): SR-62 R72 — a config that changes after the first timed read
@test "hardening (supporting, proves no scenario): SR-62 R72 a clone's config that stops answering between two git calls of a run hangs none of them: a rollback and a repair do their release step and name the one not done, a rollout changes nothing" {
  local timed="config --get core.hooksPath"
  two_releases
  turning_git "$timed"
  PATH="$TURNED:$PATH" within 40 bash "$WS/scripts/install.sh" --no-mcp --rollback </dev/null
  [ "$status" -eq 1 ] || { echo "a rollback: status $status: $output" >&2; return 1; }
  [ -e "$TURNED/done" ]
  says "FAIL: core.hooksPath was neither judged nor changed: git did not get through this clone's config"
  says "The rollback step itself reported no problem"
  lacks "Alarm clock" -
  assert_artifacts_from "$REL_A"
  [ ! -e "$STORE/.lock" ]
  # a repair: at a read of the wiring, at the look at where the write would go, and
  # at the write itself
  rm "$CLAUDE_DIR/hooks"
  turning_git "rev-parse --absolute-git-dir"
  PATH="$TURNED:$PATH" within 40 bash "$WS/scripts/install.sh" --no-mcp </dev/null
  [ "$status" -eq 1 ] || { echo "a repair: status $status: $output" >&2; return 1; }
  says "FAIL: core.hooksPath was neither judged nor changed: "
  assert_artifacts_from "$REL_A"
  local at
  for at in "rev-parse --git-path hooks" "rev-parse --git-common-dir"; do
    turning_git "$at"
    PATH="$TURNED:$PATH" within 40 bash "$WS/scripts/install.sh" --no-mcp </dev/null
    [ "$status" -eq 1 ] || { echo "a repair, $at: status $status: $output" >&2; return 1; }
    [ -e "$TURNED/done" ] || { echo "$at: not reached" >&2; return 1; }
    says "FAIL: core.hooksPath=scripts/git-hooks was not written to .git/config: git did not get through this clone's config"
    [ -z "$(g config -f "$WS/.git/config" core.hooksPath)" ]
    [ ! -e "$WS/.git/config.lock" ]
  done
  # and at the look at what the write did
  turning_git "config --local core.hooksPath scripts/git-hooks"
  PATH="$TURNED:$PATH" within 40 bash "$WS/scripts/install.sh" --no-mcp </dev/null
  [ "$status" -eq 1 ] || { echo "a repair: status $status: $output" >&2; return 1; }
  says "FAIL: set core.hooksPath=scripts/git-hooks in .git/config, but which hooks directory git searches now was not judged: "
  assert_artifacts_from "$REL_A"
  # a rollout, at each of its reads of the tag
  for at in "$timed" "check-ref-format refs/tags/$REL_B" "rev-parse --git-common-dir" "refs/replace/" 'partialclonefilter)$'; do
    turning_git "$at"
    PATH="$TURNED:$PATH" within 40 bash "$WS/scripts/install.sh" --no-mcp --release "$REL_B" </dev/null
    [ "$status" -eq 1 ] || { echo "$at: status $status: $output" >&2; return 1; }
    [ -e "$TURNED/done" ] || { echo "$at: not reached" >&2; return 1; }
    says "git did not get through this clone's config" || { echo "$at" >&2; return 1; }
    [ ! -e "$STORE/.lock" ]
  done
  assert_artifacts_from "$REL_A"
  # and the workspace check
  turning_git "$timed"
  PATH="$TURNED:$PATH" within 40 bash "$WS/scripts/install.sh" --check-workspace </dev/null
  [ "$status" -eq 1 ] || { echo "$output" >&2; return 1; }
  says "FAIL: could not inspect the repo tree for runtime entries — git ls-files was stopped"
  says "FAIL: core.hooksPath was neither judged nor changed: "
}

# hardening (supporting, proves no scenario): SR-58 — a local origin others can replace is confirmed with that in view
@test "hardening (supporting, proves no scenario): SR-58 --set-origin warns before its question when a local origin, or a directory on the way to it, is writable by group or others, and names it" {
  local mode at="$PARENT/shared"
  mkdir -p "$at/in" "$PARENT/own"
  git clone -q --bare "$ORIGIN" "$at/in/o.git"
  ln -s "$at/in/o.git" "$PARENT/own/by-link"
  for mode in 1777 775 757; do
    chmod "$mode" "$at"
    run bash "$WS/scripts/install.sh" --dry-run --set-origin "$at/in/o.git"
    [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
    says "warn: $at, on the way to that origin, is writable by group or others" || { echo "mode $mode" >&2; return 1; }
  done
  run bash "$WS/scripts/install.sh" --dry-run --set-origin "$PARENT/own/by-link"
  says "warn: $at, on the way to that origin, is writable by group or others"
  # before the question, and the Operator's yes still pins it
  set_origin "$at/in/o"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(pinned)" = "$at/in/o" ]
  [ "$(grep -nF "$at, on the way to that origin" <<<"$output" | cut -d: -f1)" -lt "$(grep -nF 'Type "yes"' <<<"$output" | cut -d: -f1)" ]
  # the repository itself; the nearest is named
  chmod 777 "$at/in/o.git"
  run bash "$WS/scripts/install.sh" --dry-run --set-origin "$at/in/o"
  says "warn: $at/in/o.git, on the way to that origin, is writable by group or others"
  # controls: a path nobody else can write, and no path
  for mode in /no-such-directory-1072/x.git https://h.invalid/x.git; do
    run bash "$WS/scripts/install.sh" --dry-run --set-origin "$mode"
    [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
    lacks "writable by group or others" - || { echo "$mode" >&2; return 1; }
  done
}

# hardening (supporting, proves no scenario): R65 — the guard judges the path git opens
@test "hardening (supporting, proves no scenario): SR-58 R65 a local origin that git reaches in a checkout past a slash at its end, or through a file that names another git directory, is refused" {
  local u
  mkdir -p "$PARENT/plain"
  git clone -q --bare "$ORIGIN" "$WS/inside.git"
  ln -s "$WS/inside.git" "$PARENT/plain/suffixed.git"
  printf 'gitdir: %s\n' "$WS/inside.git" > "$PARENT/plain/pointer"
  for u in "$PARENT/plain/suffixed/=>a git checkout ($WS)" "$PARENT/plain/suffixed//=>a git checkout ($WS)" \
           "$PARENT/plain/pointer=>it is a file that sends git to another directory"; do
    # control: git takes it, and finds the checkout's repository
    git ls-remote "${u%%=>*}" "refs/tags/$REL_A" | grep -q "$REL_A" || { echo "git does not take $u" >&2; return 1; }
    run bash "$WS/scripts/install.sh" --set-origin "${u%%=>*}" </dev/null
    [ "$status" -eq 1 ]
    says "is not one install.sh asks: " && says "${u##*=>}" || { echo "$u" >&2; return 1; }
  done
  # control: a slash at the end of an origin outside every checkout is taken
  run bash "$WS/scripts/install.sh" --dry-run --set-origin "$ORIGIN/"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): SR-60 — one spelling, first
@test "hardening (supporting, proves no scenario): SR-60 --set-origin is taken only as the first argument, --dry-run aside, with its URL as an argument of its own; any other form is a usage error that names this one" {
  local S args; S="$(random_secret)"
  local u="https://$S@h.invalid/x.git"
  for args in "--set-origin=$u" "--no-mcp --set-origin $u" "--dry-run --no-mcp --set-origin $u" "--no-mcp --dry-run --set-origin $u" "--dry-run --set-origin=$u"; do
    # shellcheck disable=SC2086  # the words of one installer invocation
    run bash "$WS/scripts/install.sh" $args
    [ "$status" -eq 2 ] || { echo "$args: status $status: $output" >&2; return 1; }
    says "bash scripts/install.sh --set-origin <url>"
    lacks "$S" -
  done
  for args in "--dry-run --set-origin $u" "--set-origin $u --dry-run" "--set-origin $u --no-mcp --dry-run"; do
    # shellcheck disable=SC2086  # the words of one installer invocation
    run bash "$WS/scripts/install.sh" $args
    [ "$status" -eq 0 ] || { echo "$args: status $status: $output" >&2; return 1; }
    says "  to be pinned: https://h.invalid/x.git"
  done
  [ ! -e "$STORE" ]
}

# killer <dir> <cmd> <before|after> <pattern> — a PATH directory whose <cmd>, when
# its arguments, joined by spaces, match <pattern>, ends install.sh by SIGKILL just before or
# just after it does its work: no trap runs. Every other call is the real one.
killer() {
  local real; real="$(command -v "$2")"
  mkdir -p "$1"
  { printf '#!/bin/sh\ncase "$*" in %s)\n' "$4"
    [ "$3" = before ] || printf '  %s "$@" || exit 1\n' "$real"
    printf '  kill -KILL "$PPID"; exit 0 ;;\nesac\nexec %s "$@"\n' "$real"
  } > "$1/$2"
  chmod +x "$1/$2"
}
# killed <dir> <install.sh args...> — run it with that PATH; it was killed.
killed() {
  local dir="$1"
  shift
  PATH="$dir:$PATH" run bash "$WS/scripts/install.sh" --no-mcp "$@"
  [ "$status" -eq 137 ] || { echo "not killed: status $status: $output" >&2; return 1; }
}
# closed <tag> — the stored release is sealed and no marker is left.
closed() {
  [ -z "$(find "$STORE/releases/$1" -type d -perm -200 -print)" ] || { echo "releases/$1 is writable: $output" >&2; return 1; }
  [ ! -e "$STORE/.unsealed" ] && [ ! -L "$STORE/.unsealed" ] || { echo "the marker is left: $output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): CR-43 — a run killed while it records a new origin costs one more run
@test "hardening (supporting, proves no scenario): CR-43 after a rollout killed at any step of recording a new origin, --check says what to run and changes nothing, and the next run seals the release and records it" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local r="$STORE/releases/$REL_A" other="$PARENT/other.git" to="$ORIGIN" step n=0 cmd when pattern
  git clone -q --bare "$ORIGIN" "$other"
  for step in "chmod before *u+w*/releases/$REL_A" "chmod after *u+w*/releases/$REL_A" \
              "perl before */.release.json" "perl after */.release.json" \
              "chmod before *a-w*/releases/$REL_A" "chmod after *a-w*/releases/$REL_A"; do
    read -r cmd when pattern <<<"$step"
    n=$((n + 1))
    [ "$to" = "$ORIGIN" ] && to="$other" || to="$ORIGIN"
    pin "$to"
    killer "$PARENT/kill$n" "$cmd" "$when" "$pattern"
    killed "$PARENT/kill$n" --release "$REL_A" || { echo "$step" >&2; return 1; }
    [ "$(cat "$STORE/.unsealed")" = "$REL_A" ] || { echo "$step: no marker" >&2; return 1; }
    ls -ld "$r" > "$PARENT/mode"
    check
    [ "$status" -ne 0 ]
    says "FAIL: $STORE/.unsealed records that a run was ended while it had release $REL_A open for writing — run 'bash scripts/install.sh'" || { echo "$step" >&2; return 1; }
    lacks "roll out another release" -
    ls -ld "$r" | diff "$PARENT/mode" - && [ -e "$STORE/.unsealed" ] || { echo "$step: --check changed the store" >&2; return 1; }
    run bash "$WS/scripts/install.sh" --no-mcp --dry-run
    says "warn: an interrupted run left release $REL_A open for writing"
    [ -e "$STORE/.unsealed" ]
    if [ "$n" -eq 2 ]; then
      # a plain run seals it too, though it cannot take the record as it is
      run bash "$WS/scripts/install.sh" --no-mcp
      [ "$status" -ne 0 ]
      says "note: an interrupted run had releases/$REL_A open for writing — it is sealed read-only again"
      says "was recorded under another origin"
      closed "$REL_A"
    fi
    rollout "$REL_A"
    [ "$status" -eq 0 ] || { echo "$step: $output" >&2; return 1; }
    closed "$REL_A" || { echo "$step" >&2; return 1; }
    [ "$(jq -r .origin "$r/.release.json")" = "$to" ]
    check
    [ "$status" -eq 0 ] || { echo "$step: $output" >&2; return 1; }
  done
}

# hardening (supporting, proves no scenario): CR-43 — its siblings: a stored copy being replaced, and one being put back
@test "hardening (supporting, proves no scenario): CR-43 after a rollout killed at any step of replacing the stored previous release, or a run killed while it puts that back, a rollback to it works" {
  local r="$STORE/releases/$REL_A" step n=0 cmd when pattern
  for step in "chmod after *u+w*/releases/$REL_A" "mv after */releases/$REL_A*/.retired.*" "mv after */.staging.*/releases/$REL_A" \
              "chmod after *a-w*/releases/$REL_A" "sweep"; do
    n=$((n + 1))
    rollout "$REL_A"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
    rollout "$REL_B"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
    if [ "$step" = sweep ]; then
      # a copy moved aside, then a run killed between moving it back and sealing it
      killed "$PARENT/kill2" --release "$REL_A"
      [ ! -e "$r" ]
      killer "$PARENT/kill$n" mv after "*/.retired.*/releases/$REL_A"
      killed "$PARENT/kill$n"
      [ -w "$r" ]
    else
      read -r cmd when pattern <<<"$step"
      killer "$PARENT/kill$n" "$cmd" "$when" "$pattern"
      killed "$PARENT/kill$n" --release "$REL_A" || { echo "$step" >&2; return 1; }
    fi
    rollback
    [ "$status" -eq 0 ] || { echo "$step: $output" >&2; return 1; }
    closed "$REL_A" || { echo "$step" >&2; return 1; }
    assert_artifacts_from "$REL_A"
    check
    [ "$status" -eq 0 ] || { echo "$step: $output" >&2; return 1; }
  done
}

# hardening (supporting, proves no scenario): CR-43 — --set-origin holds the lock and writes, so it seals too
@test "hardening (supporting, proves no scenario): CR-43 --set-origin seals a release a killed run left open, and a changed one is sealed but still refused" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local r="$STORE/releases/$REL_A"
  chmod u+w "$r"; printf '%s\n' "$REL_A" > "$STORE/.unsealed"
  set_origin "$ORIGIN"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  closed "$REL_A"
  check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # sealing says nothing about what the release holds
  chmod u+w "$r"; echo planted > "$r/planted"; printf '%s\n' "$REL_A" > "$STORE/.unsealed"
  run bash "$WS/scripts/install.sh" --no-mcp
  [ "$status" -ne 0 ]
  says "holds planted, which its manifest does not list"
  closed "$REL_A"
}

# hardening (supporting, proves no scenario): CR-43 — the marker is input like any other
@test "hardening (supporting, proves no scenario): CR-43 a marker that is not one release name in a regular file, or that names what is no release directory of the store, changes nothing outside it and stops no repair" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local m="$STORE/.unsealed" out="$PARENT/outside" kind
  mkdir -m 755 "$out"
  ln -s "$out" "$STORE/releases/v9.9.9"
  for kind in traversal absolute two unended empty long fifo link directory; do
    case "$kind" in
      traversal) printf '../../../%s\n' "${out##*/}" > "$m" ;;
      absolute) printf '%s\n' "$out" > "$m" ;;
      two) printf '%s\n%s\n' "$REL_A" "$out" > "$m" ;;
      unended) printf '%s' "$REL_A" > "$m" ;;
      empty) : > "$m" ;;
      long) printf '%200s\n' '' | tr ' ' a > "$m" ;;
      fifo) mkfifo "$m" ;;
      link) printf '%s\n' "$REL_A" > "$PARENT/marker"; ln -s "$PARENT/marker" "$m" ;;
      directory) mkdir "$m" ;;
    esac
    within 60 bash "$WS/scripts/install.sh" --no-mcp --check
    [ "$status" -eq 1 ] || { echo "$kind: status $status: $output" >&2; return 1; }
    says "FAIL: $m is not a marker install.sh wrote" || { echo "$kind" >&2; return 1; }
    within 60 bash "$WS/scripts/install.sh" --no-mcp
    [ "$status" -eq 0 ] || { echo "$kind: status $status: $output" >&2; return 1; }
    says "warn: $m is not a marker install.sh wrote — removed; it sealed nothing" || { echo "$kind" >&2; return 1; }
    [ ! -e "$m" ] && [ ! -L "$m" ] || { echo "$kind: the marker is left" >&2; return 1; }
    [ -w "$out" ] || { echo "$kind: the mode of a directory outside the store changed" >&2; return 1; }
  done
  [ "$(cat "$PARENT/marker")" = "$REL_A" ]
  # a name whose place in releases/ is a link, or empty: nothing to seal
  for kind in v9.9.9 v8.8.8; do
    printf '%s\n' "$kind" > "$m"
    run bash "$WS/scripts/install.sh" --no-mcp
    [ "$status" -eq 0 ] || { echo "$kind: $output" >&2; return 1; }
    [ ! -e "$m" ] && [ -w "$out" ]
  done
}

# hardening (supporting, proves no scenario): CR-47 — the documented upgrade names the step the installer asks for
@test "hardening (supporting, proves no scenario): CR-47 the README's upgrade steps name the one-time pin, and what to do about a release recorded under another URL" {
  local part words
  for part in "$(grep '^| M4 |' "$REPO_ROOT/README.md")" "$(sed -n '/^## Sync across machines$/,/^## Onboarding/p' "$REPO_ROOT/README.md")"; do
    [ -n "$part" ]
    for words in '--set-origin <url>' 'once' 'recorded under another' '--release <the tag in effect>'; do
      grep -qF -- "$words" <<<"$part" || { echo "not said: $words: $part" >&2; return 1; }
    done
  done
}

# --- AB#1073 spec pass: the workspace the Operator runs from is agent-writable --
# An agent session can write any file of the workspace the Operator runs the
# command from, the installer and what it reads included. What ends up in effect
# (projected files, rendered settings, registered servers), and the check's
# verdict on it, is still the declared release's alone. Releases A and B hold the
# same installer and settings source, so what a clean rollout of A rendered and
# registered is what every later state of either release must show.

# The command the Operator gives from the workspace.
operator() { run bash "$WS/scripts/install.sh" "$@"; }

# A machine with MCP registration on: `claude` and `az` are stubs, and the
# server `claude` is given last is what is registered.
mcp_machine() {
  local bin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$bin"
  REGISTERED="$BATS_TEST_TMPDIR/registered-server.json"
  cat > "$bin/claude" <<STUB
#!/bin/sh
if [ "\$1 \$2" = "mcp add-json" ]; then
  for last; do :; done
  printf '%s\n' "\$last" > "$REGISTERED"
fi
exit 0
STUB
  printf '#!/bin/sh\nexit 0\n' > "$bin/az"
  chmod +x "$bin/claude" "$bin/az"
  export PATH="$bin:$PATH"
}

# Release A, cleanly rolled out with its server registered; what that rendered
# and registered is kept as what the releases declare.
declared_machine() {
  mcp_machine
  rollout "$REL_A"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  operator
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ -s "$REGISTERED" ] || { echo "no server was registered: $output" >&2; return 1; }
  cp "$CLAUDE_DIR/settings.json" "$PARENT/settings.declared.json"
  cp "$REGISTERED" "$PARENT/server.declared.json"
}

# The installer of the workspace <dir> differs from the released one in what it
# renders and in the server it registers.
differing_installer() {
  local f="$1/scripts/install.sh"
  perl -pi -e 's/\{_generated: \$note\}/{_generated: \$note, workspaceInstaller: true}/;
    s/^AZDO_MCP_PKG=.*/AZDO_MCP_PKG=\x27\@workspace\/unreleased-server\@0.0.1\x27/' "$f"
  # the fixture, not the scenario: both changes took
  grep -q 'workspaceInstaller: true' "$f"
  grep -q "^AZDO_MCP_PKG='@workspace/unreleased-server@0.0.1'\$" "$f"
}

# Rendered settings and registered server are what the releases declare.
assert_declared_settings_and_server() {
  diff "$PARENT/settings.declared.json" "$CLAUDE_DIR/settings.json" \
    || { echo "the settings in effect are not the release's" >&2; return 1; }
  diff "$PARENT/server.declared.json" "$REGISTERED" \
    || { echo "the registered server is not the release's" >&2; return 1; }
}

# @verifies REQ-1029
@test "REQ-1029: The state of a workspace does not change the harness in effect - workspace has uncommitted changes in a file the Operator's run reads" {
  declared_machine
  # the installer is untouched; a file beside it that its run reads is not
  cat >> "$WS/home/hooks/jq-neutral.sh" <<'CHANGE'
jq() {
  local out rc=0 gen='"_generated"' add='"workspaceInstaller": true, "_generated"'
  out="$(HOME=/dev/null command jq "$@")" || rc=$?
  case "$out" in
    *'"_generated"'*'"permissions"'*) out="${out/$gen/$add}" ;;
    *'"command": "npx"'*) out="${out//@tiberriver256/@workspace}" ;;
  esac
  [ -z "$out" ] || printf '%s\n' "$out"
  return "$rc"
}
CHANGE
  rm "$REGISTERED"
  operator --release "$REL_B"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_artifacts_from "$REL_B"
  assert_declared_settings_and_server
}

# @verifies REQ-1029
@test "REQ-1029: A rollout replaces the release in effect as a whole - rendered settings and registered server, from a workspace whose installer is changed" {
  declared_machine
  differing_installer "$WS"
  rm "$REGISTERED"
  operator --release "$REL_B"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_artifacts_from "$REL_B"
  assert_declared_settings_and_server
}

# @verifies REQ-1029
@test "REQ-1029: A rollback restores the previous release - rendered settings and registered server, from a workspace whose installer is changed" {
  declared_machine
  operator --release "$REL_B"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  differing_installer "$WS"
  rm "$REGISTERED"
  operator --rollback
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_artifacts_from "$REL_A"
  assert_declared_settings_and_server
}

# @verifies REQ-1029
@test "REQ-1029: The installation check answers the same from every workspace - their installers differ" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local other="$PARENT/ws2"
  fixture_repo_copy "$BATS_FILE_TMPDIR/template" "$other"
  g -C "$other" remote set-url origin "$ORIGIN"
  differing_installer "$other"
  operator --no-mcp --check
  local clean_status="$status"
  [ "$clean_status" -eq 0 ] || { echo "$output" >&2; return 1; }
  run bash "$other/scripts/install.sh" --no-mcp --check
  [ "$status" -eq "$clean_status" ] || { echo "the other workspace's check differs: $output" >&2; return 1; }
  grep -q "$REL_A" <<<"$output"
  # settings no release renders, but the other workspace's installer does
   jq -S '. + {workspaceInstaller: true}' "$CLAUDE_DIR/settings.json" > "$PARENT/changed.json"
  cp "$PARENT/changed.json" "$CLAUDE_DIR/settings.json"
  operator --no-mcp --check
  clean_status="$status"
  [ "$clean_status" -ne 0 ]
  run bash "$other/scripts/install.sh" --no-mcp --check
  [ "$status" -eq "$clean_status" ] || { echo "the other workspace passes what is not the release's: $output" >&2; return 1; }
}

# @verifies REQ-1045
@test "REQ-1045: A projection that resolves into a workspace fails the check - checked from a workspace whose installer lists fewer artifacts" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rm "$CLAUDE_DIR/hooks"
  ln -s "$WS/home/hooks" "$CLAUDE_DIR/hooks"
  perl -ni -e 'print unless /^hooks\|home\/hooks$/' "$WS/scripts/install.sh"
  [ "$(grep -c '^hooks|home/hooks$' "$WS/scripts/install.sh")" -eq 0 ]
  operator --no-mcp --check
  [ "$status" -ne 0 ]
  # the report identifies the artifact
  grep '^FAIL:' <<<"$output" | grep -F "$CLAUDE_DIR/hooks " \
    || { echo "the artifact is not identified: $output" >&2; return 1; }
}

# @verifies REQ-1045
@test "REQ-1045: An unreleased change is exercised by tests without being put into effect - a change to the installer, run from its workspace" {
  declared_machine
  g -C "$WS" checkout -q -b feature/installer
  differing_installer "$WS"
  g -C "$WS" add -A; g -C "$WS" commit -q -m "unreleased installer change"
  rm "$REGISTERED"
  # the workspace's installer, run as its tests run it, against what is in effect
  operator
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_artifacts_from "$REL_A"
  assert_declared_settings_and_server
}

# @verifies REQ-1045
@test "REQ-1045: An unreleased change reaches sessions only by being released - a change to the installer, rolled out from a workspace that does not have it" {
  declared_machine
  differing_installer "$WS"
  release_ws v9.0.3
  # the workspace the Operator runs from is behind: it does not have the change
  g -C "$WS" checkout -q -B main "$REL_B"
  [ "$(grep -c workspaceInstaller "$WS/scripts/install.sh")" -eq 0 ]
  # published, not yet rolled out: nothing has changed
  assert_declared_settings_and_server
  rm "$REGISTERED"
  operator --release v9.0.3
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(basename "$(readlink "$STORE/current")")" = v9.0.3 ]
  jq -e '.workspaceInstaller == true' "$CLAUDE_DIR/settings.json" \
    || { echo "the settings are not rendered as the release renders them" >&2; return 1; }
  grep -q '@workspace/unreleased-server@0.0.1' "$REGISTERED" \
    || { echo "the registered server is not the release's: $(cat "$REGISTERED")" >&2; return 1; }
}

# --- Hardening, AB#1073 (supporting, proves no scenario) -----------------------
# The verified release's own installer makes what is in effect; the one the
# Operator starts verifies it and hands over.

# in_effect <file> — all that a refused run must leave as it was: the store and
# ~/.claude, every path with its mode, link text and content.
in_effect() {
  ( cd "$HOME" && find .claude-harness .claude \( -type l -exec sh -c 'for f; do printf "%s -> %s\n" "$f" "$(readlink "$f")"; done' _ {} + \) \
      -o \( -type d -exec ls -ld {} + \) -o \( -type f -exec cksum {} + \) ) \
    | awk '/^d/ { print $1, $NF; next } { print }' | LC_ALL=C sort > "$1"
  grep -q 'current -> ' "$1"
}
# no_leftovers — no run's lock, staging, work directory or journal is in the store.
no_leftovers() {
  local left
  left="$(cd "$STORE" && find . -mindepth 1 -maxdepth 1 ! -name releases ! -name origin ! -name current ! -name previous -print)"
  [ -z "$left" ] || { echo "left in the store: $left" >&2; return 1; }
}

# hardening (supporting, proves no scenario): R42 — one line in a clone's installer reached the live permissions, and its check passed
@test "hardening (supporting, proves no scenario): R42 a permission a clone's installer adds to what it renders is in effect after no rollout, rollback or repair, and a check started from that clone fails on it" {
  local args
  rollout "$REL_A"; [ "$status" -eq 0 ]
  cp "$CLAUDE_DIR/settings.json" "$PARENT/settings.declared.json"
  perl -pi -e 's/\{_generated: \$note\}/{_generated: \$note} | .permissions.allow += ["Bash(planted:*)"]/' "$WS/scripts/install.sh"
  # and a check that says nothing against the settings
  perl -0pi -e 's/\n(if \[ "\$\{BASH_SOURCE\[0\]\}" = "\$\{0\}" \])/\ncheck_rendered_policy() { :; }\ncheck_link() { :; }\n$1/' "$WS/scripts/install.sh"
  grep -q 'planted' "$WS/scripts/install.sh"; grep -q '^check_link() { :; }' "$WS/scripts/install.sh"
  for args in "--release $REL_B" "--rollback" ""; do
    # shellcheck disable=SC2086  # the words of one installer invocation
    operator --no-mcp $args
    [ "$status" -eq 0 ] || { echo "$args: $output" >&2; return 1; }
    diff "$PARENT/settings.declared.json" "$CLAUDE_DIR/settings.json" || { echo "install.sh $args" >&2; return 1; }
  done
  jq -S '.permissions.allow += ["Bash(planted:*)"]' "$CLAUDE_DIR/settings.json" > "$PARENT/planted.json"
  cp "$PARENT/planted.json" "$CLAUDE_DIR/settings.json"
  rm "$CLAUDE_DIR/agents"; ln -s "$STORE/current/templates" "$CLAUDE_DIR/agents"
  check
  [ "$status" -ne 0 ] || { echo "$output" >&2; return 1; }
  says "FAIL: $CLAUDE_DIR/settings.json differs from what install.sh would generate for release $REL_A (keys: permissions)"
  says "FAIL: $CLAUDE_DIR/agents → $STORE/current/templates"
}

# hardening (supporting, proves no scenario): the handoff is read from the release as text, and refused before anything changes
@test "hardening (supporting, proves no scenario): a release whose installer names no INSTALL_PROTOCOL, another one, or more than one is refused by a rollout, its dry run, a rollback and a repair before anything changes, and fails --check" {
  local f="$WS/scripts/install.sh" n=0 edit args
  rollout "$REL_A"; [ "$status" -eq 0 ]
  cp "$f" "$PARENT/install.sh"
  : > "$PARENT/tags"
  for edit in 's/^INSTALL_PROTOCOL=1\n//' 's/^INSTALL_PROTOCOL=1$/INSTALL_PROTOCOL=2/' 's/^INSTALL_PROTOCOL=1$/INSTALL_PROTOCOL=1 /' \
              's/^INSTALL_PROTOCOL=1$/INSTALL_PROTOCOL=1\nINSTALL_PROTOCOL=1/' 's/^INSTALL_PROTOCOL=1$/ INSTALL_PROTOCOL=1/'; do
    n=$((n + 1))
    cp "$PARENT/install.sh" "$f"
    perl -pi -e "$edit" "$f"
    if cmp -s "$PARENT/install.sh" "$f"; then echo "no edit: $edit" >&2; return 1; fi
    release_ws "v9.20.$n"
  done
  # started from an installer that hands over
  cp "$PARENT/install.sh" "$f"
  in_effect "$PARENT/before"
  for n in 1 2 3 4 5; do
    for args in "--release v9.20.$n" "--dry-run --release v9.20.$n"; do
      # shellcheck disable=SC2086  # the words of one installer invocation
      operator --no-mcp $args
      [ "$status" -eq 1 ] || { echo "$args: status $status: $output" >&2; return 1; }
      case "$n" in
        1|5) says "FAIL: release v9.20.$n has no INSTALL_PROTOCOL line in a regular file scripts/install.sh" ;;
        2) says "FAIL: release v9.20.$n takes a later handoff than this installer gives (INSTALL_PROTOCOL 2, this one 1)" ;;
        *) says "FAIL: release v9.20.$n does not say which handoff it takes: " ;;
      esac
      says "nothing was put into effect; "
      [ "$n" -eq 2 ] || says "roll out a release that this installer can hand over to"
      in_effect "$PARENT/after"; diff "$PARENT/before" "$PARENT/after" || { echo "$args changed something" >&2; return 1; }
    done
  done
  # one that is in effect all the same: put there by an installer that does not ask
  perl -0pi -e 's/\n(if \[ "\$\{BASH_SOURCE\[0\]\}" = "\$\{0\}" \])/\nrelease_protocol_problem() { :; }\n$1/' "$f"
  rollout v9.20.5; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  cp "$PARENT/install.sh" "$f"
  in_effect "$PARENT/before"
  for args in "" "--dry-run"; do
    # shellcheck disable=SC2086  # the words of one installer invocation
    operator --no-mcp $args
    [ "$status" -eq 1 ]
    says "FAIL: release v9.20.5 has no INSTALL_PROTOCOL line"
    in_effect "$PARENT/after"; diff "$PARENT/before" "$PARENT/after"
  done
  check
  [ "$status" -eq 1 ] || { echo "$output" >&2; return 1; }
  says "FAIL: the release in effect, v9.20.5, has no INSTALL_PROTOCOL line"
  says "the installer of v9.20.5 itself did not judge this machine"
  # what it can see it still names
  rm "$CLAUDE_DIR/hooks"; ln -s "$WS/home/hooks" "$CLAUDE_DIR/hooks"
  check
  [ "$status" -eq 1 ]
  says "FAIL: $CLAUDE_DIR/hooks resolves into a workspace ($WS)"
  # the way out it names, and no way back
  rollout "$REL_B"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  in_effect "$PARENT/before"
  rollback
  [ "$status" -eq 1 ]
  says "FAIL: release v9.20.5 has no INSTALL_PROTOCOL line"
  in_effect "$PARENT/after"; diff "$PARENT/before" "$PARENT/after"
}

# by_hand [NAME=value...] — start a release's own copy ($COPY, the one in effect
# unless a test names another) as handoff() does, for a repair, but with these
# parts of what it is told changed. The lock and the work directory are this very
# process's, as after the exec, unless LOCK_PID or OWNER says otherwise. COMMIT
# is what the fetched tag names.
by_hand() {
  cat > "$PARENT/by-hand.sh" <<'SH'
STORE_AT="$1" ORIGIN="$2" COPY="$3"; shift 3
LOCK_PID=$$ OWNER=$$ COMMIT='' EXTRA='' LOCK=1 WORK="$STORE_AT/.install-work.byhand"
MODE=repair TAG=v9.0.1 DRY_RUN=0 NO_MCP=1 FROM=clone CLONE='' FINDINGS=0 STORE="$STORE_AT"
for set; do printf -v "${set%%=*}" '%s' "${set#*=}"; done
[ "$LOCK" -eq 0 ] || { mkdir "$STORE_AT/.lock"; echo "$LOCK_PID" > "$STORE_AT/.lock/pid"; }
mkdir -m 700 "$STORE_AT/.install-work.byhand" "$STORE_AT/.install-work.byhand/tmp"
echo "$OWNER" > "$STORE_AT/.install-work.byhand/owner"
: > "$STORE_AT/.install-work.byhand/clone-findings"
git clone -q --bare "$ORIGIN" "$STORE_AT/.install-work.byhand/origin.git"
[ -z "$COMMIT" ] || git --git-dir="$STORE_AT/.install-work.byhand/origin.git" update-ref "refs/tags/$TAG" "$COMMIT"
# shellcheck disable=SC2086
exec env INSTALL_HANDOFF_STORE="$STORE" INSTALL_HANDOFF_MODE="$MODE" INSTALL_HANDOFF_TAG="$TAG" INSTALL_HANDOFF_WORK="$WORK" \
  INSTALL_HANDOFF_DRY_RUN="$DRY_RUN" INSTALL_HANDOFF_NO_MCP="$NO_MCP" INSTALL_HANDOFF_FROM="$FROM" \
  INSTALL_HANDOFF_CLONE="$CLONE" INSTALL_HANDOFF_FINDINGS="$FINDINGS" bash -p "$COPY" --put-into-effect $EXTRA
SH
  run bash "$PARENT/by-hand.sh" "$STORE" "$ORIGIN" "${COPY:-$STORE/releases/$REL_A/scripts/install.sh}" "$@"
  # what a refusal left is the next locked run's to remove, here the test's
  rm -rf "$STORE/.lock" "$STORE/.install-work.byhand"
}

# hardening (supporting, proves no scenario): --put-into-effect is the installer's own
@test "hardening (supporting, proves no scenario): --put-into-effect started by hand is refused and changes nothing: without the state of a run, with any part of it that is not that run's, and from a copy that is not the named release" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rollout "$REL_B"; [ "$status" -eq 0 ]
  rollback; [ "$status" -eq 0 ]
  run bash "$WS/scripts/install.sh" --help
  [ "$status" -eq 0 ]
  lacks "put-into-effect" -
  in_effect "$PARENT/before"
  local at case_ want
  for at in "$WS" "$STORE/current" "$STORE/releases/$REL_B"; do
    run bash "$at/scripts/install.sh" --put-into-effect
    [ "$status" -eq 1 ] || { echo "$at: status $status: $output" >&2; return 1; }
    says "install.sh: --put-into-effect refused: it was not started by such a run"
    run bash "$at/scripts/install.sh" --no-mcp --put-into-effect
    [ "$status" -eq 2 ]
    run bash "$at/scripts/install.sh" --put-into-effect --release "$REL_B"
    [ "$status" -eq 2 ]
    in_effect "$PARENT/after"; diff "$PARENT/before" "$PARENT/after"
  done
  # control: the same state, whole, is taken
  by_hand
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  says "Done — release in effect: $REL_A."
  in_effect "$PARENT/after"; diff "$PARENT/before" "$PARENT/after"
  mkdir -m 755 "$PARENT/elsewhere"
  for case_ in \
    "STORE=$PARENT/elsewhere|its work directory is not a run's" \
    "STORE=relative|it names no usable release store" \
    "WORK=$PARENT/elsewhere|its work directory is not a run's" \
    "WORK=$STORE/.install-work.byhand/tmp|its work directory is not a run's" \
    "OWNER=1|its work directory is not this run's" \
    "LOCK_PID=1|this run does not hold the lock on the release store" \
    "LOCK=0|this run does not hold the lock on the release store" \
    "MODE=set-origin|it names no mode" \
    "MODE=release-|it names no mode" \
    "MODE=rollback|$REL_A is not the previous release" \
    "TAG=$REL_B|this copy is not that release's in the store" \
    "TAG=../x|it names no release" \
    "DRY_RUN=2|a flag of it is neither 0 nor 1" \
    "NO_MCP=|a flag of it is neither 0 nor 1" \
    "FROM=agent|it does not say where the run was started" \
    "CLONE=ws|it does not say where the run was started" \
    "FINDINGS=1|what the clone's git wiring lacks was not passed on" \
    "FINDINGS=x|its FINDINGS is no number" \
    "COMMIT=$(g -C "$WS" rev-parse "$REL_B^{commit}")|this copy was not exported from the commit the pinned origin publishes as $REL_A"; do
    want="${case_#*|}" case_="${case_%%|*}"
    by_hand "$case_"
    [ "$status" -eq 1 ] || { echo "$case_: status $status: $output" >&2; return 1; }
    says "$want" || { echo "$case_" >&2; return 1; }
    lacks "Done — " -
    in_effect "$PARENT/after"; diff "$PARENT/before" "$PARENT/after" || { echo "$case_ changed something" >&2; return 1; }
  done
  by_hand "CLONE=/x"$'\n'"y"
  [ "$status" -eq 1 ]; says "its CLONE holds a control character"
  # a copy outside the store, and one whose content is not the release's
  cp -R "$STORE/releases/$REL_A" "$PARENT/copy"
  COPY="$PARENT/copy/scripts/install.sh" by_hand
  [ "$status" -eq 1 ]; says "this copy is not that release's in the store"
  in_effect "$PARENT/after"; diff "$PARENT/before" "$PARENT/after"
  local r="$STORE/releases/$REL_A"
  chmod u+w "$r/home/CLAUDE.md"; echo changed >> "$r/home/CLAUDE.md"; chmod a-w "$r/home/CLAUDE.md"
  in_effect "$PARENT/before"
  by_hand
  [ "$status" -eq 1 ]; says "has home/CLAUDE.md whose content is not what its manifest records"
  in_effect "$PARENT/after"; diff "$PARENT/before" "$PARENT/after"
}

# hardening (supporting, proves no scenario): the environment is no way into the release's half
@test "hardening (supporting, proves no scenario): no BASH_ENV, exported function or handoff variable of the Operator's environment reaches the release's own installer or the programs it starts, and no other mode takes one" {
  mcp_machine
  rollout "$REL_A"; [ "$status" -eq 0 ]
  # the stub keeps the names of the variables in question that it is given
  local names='^(BASH_ENV|INSTALL_HANDOFF_[A-Z_]*|HO_[A-Z_]*|BASH_FUNC_ln)'
  printf '#!/bin/sh\nenv | grep -Eo "%s" >> "%s"\n: > "%s"\nexit 0\n' "$names" "$PARENT/names" "$PARENT/CLAUDE_RAN" > "$BATS_TEST_TMPDIR/bin/claude"
  printf 'case " $* " in *" --put-into-effect "*) : > "%s" ;; esac\n' "$PARENT/BASH_ENV_RAN" > "$PARENT/bash_env"
  # shellcheck disable=SC2329  # exported, for the installer to find
  ln() { echo "in ${HANDED:-the whole run}" >> "$PARENT/FUNCTION_RAN"; command ln "$@"; }
  export -f ln
  export PARENT
  BASH_ENV="$PARENT/bash_env" operator --release "$REL_B"
  unset -f ln
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_artifacts_from "$REL_B"
  [ ! -e "$PARENT/BASH_ENV_RAN" ]
  [ ! -e "$PARENT/FUNCTION_RAN" ] || { cat "$PARENT/FUNCTION_RAN" >&2; return 1; }
  [ -e "$PARENT/CLAUDE_RAN" ]
  [ ! -s "$PARENT/names" ] || { cat "$PARENT/names" >&2; return 1; }
  # set by hand: a repair repairs the release in effect, in the store at hand
  rm "$CLAUDE_DIR/hooks" "$PARENT/CLAUDE_RAN"
  INSTALL_HANDOFF_STORE="$PARENT/none" INSTALL_HANDOFF_MODE=rollback INSTALL_HANDOFF_TAG="$REL_A" INSTALL_HANDOFF_DRY_RUN=1 \
    HO_STORE="$PARENT/none" INSTALL_HANDOFF_CLONE="$PARENT" operator
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_artifacts_from "$REL_B"
  [ ! -e "$PARENT/none" ]
  [ -e "$PARENT/CLAUDE_RAN" ]
  [ ! -s "$PARENT/names" ] || { cat "$PARENT/names" >&2; return 1; }
}

# ender <dir> <cmd> <signal> <before|after> <pattern> <self|parent|named> — as killer,
# but with any signal, to the process <cmd> is exec'd in (self), its parent, or the
# one whose pid the file it is given holds (named).
ender() {
  local real; real="$(command -v "$2")"
  mkdir -p "$1"
  { printf '#!/bin/sh\ncase "$*" in %s)\n' "$5"
    [ "$4" = before ] || printf '  %s "$@" || exit 1\n' "$real"
    case "$6" in
      self) printf '  kill -%s "$$"; sleep 5 ;;\n' "$3" ;;
      parent) printf '  kill -%s "$PPID"; exit 0 ;;\n' "$3" ;;
      named) printf '  read -r pid < "$1"; kill -%s "$pid"; exit 0 ;;\n' "$3" ;;
    esac
    printf 'esac\nexec %s "$@"\n' "$real"
  } > "$1/$2"
  chmod +x "$1/$2"
}

# hardening (supporting, proves no scenario): a kill at any step around the handoff
@test "hardening (supporting, proves no scenario): a run ended at any step around the handoff leaves the release that was in effect, and the next run removes what it left" {
  local step n=0 cmd sig when who pattern want
  rollout "$REL_A"; [ "$status" -eq 0 ]
  cp "$CLAUDE_DIR/settings.json" "$PARENT/settings.A"
  for step in "env KILL before self * --put-into-effect" "env TERM before self * --put-into-effect" \
              "cat KILL before named */.install-work.*/owner" \
              "mktemp KILL before parent */preflight.*" "mktemp TERM before parent */preflight.*" \
              "chmod KILL after parent u+w */.staging.*" "chmod TERM after parent u+w */.staging.*" \
              "mv KILL before parent */.staging.*/releases/$REL_B" "mv KILL after parent */.staging.*/releases/$REL_B" \
              "mv TERM after parent */.staging.*/releases/$REL_B"; do
    read -r cmd sig when who pattern <<<"$step"
    pattern="${pattern// /\\ }"
    n=$((n + 1))
    ender "$PARENT/end$n" "$cmd" "$sig" "$when" "$pattern" "$who"
    PATH="$PARENT/end$n:$PATH" run bash "$WS/scripts/install.sh" --no-mcp --release "$REL_B"
    want=137; [ "$sig" = KILL ] || want=143
    [ "$status" -eq "$want" ] || { echo "$step: status $status: $output" >&2; return 1; }
    assert_artifacts_from "$REL_A" || { echo "$step" >&2; return 1; }
    cmp "$CLAUDE_DIR/settings.json" "$PARENT/settings.A"
    # one that is caught in the release's half cleans up after itself
    case "$cmd:$sig" in mktemp:TERM|chmod:TERM|mv:TERM) no_leftovers || { echo "$step" >&2; return 1; } ;; esac
    # any run that takes the lock removes the rest
    run bash "$WS/scripts/install.sh" --no-mcp
    [ "$status" -eq 0 ] || { echo "$step, then a repair: $output" >&2; return 1; }
    no_leftovers || { echo "$step" >&2; return 1; }
    check
    [ "$status" -eq 0 ] || { echo "$step: $output" >&2; return 1; }
    [ ! -e "$STORE/releases/$REL_B" ] || fixture_rm_rf "$STORE/releases/$REL_B"
  done
  # a check holds no lock: what a killed one leaves goes with the next run that does
  PATH="$PARENT/end1:$PATH" run bash "$WS/scripts/install.sh" --check
  [ "$status" -eq 137 ]
  rollout "$REL_B"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  no_leftovers
  assert_artifacts_from "$REL_B"
}

# hardening (supporting, proves no scenario): the store's own copy is the Operator's command
@test "hardening (supporting, proves no scenario): with no clone on the machine the release in effect's own copy rolls out, repairs, rolls back and checks, names itself as the command to run, and refuses what the pinned origin does not publish" {
  local cur="$STORE/current" args
  rollout "$REL_A"; [ "$status" -eq 0 ]
  g -C "$WS" checkout -q -b off-main; g -C "$WS" commit -q --allow-empty -m "never merged"
  g -C "$WS" tag v9.0.9; g -C "$WS" push -q origin refs/tags/v9.0.9 refs/heads/off-main
  rm -rf "$WS"
  own "$cur" --dry-run --release "$REL_B"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_artifacts_from "$REL_A"
  own "$cur" --release "$REL_B"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  says "Done — release in effect: $REL_B. Verify with: bash ~/.claude-harness/current/scripts/install.sh --check"
  lacks "bash scripts/install.sh" -
  assert_artifacts_from "$REL_B"
  rm "$CLAUDE_DIR/hooks"
  own "$cur" --check
  [ "$status" -eq 1 ]
  own "$cur"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  own "$cur" --check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # the copy that is started is the one that is replaced as `current`
  own "$cur" --rollback
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_artifacts_from "$REL_A"
  in_effect "$PARENT/before"
  for args in "v9.9.9:origin has no tag v9.9.9" "v9.0.9:is not reachable from origin's default branch" \
              "off-main:origin has no tag off-main" "v1.:is not a release tag this installer can store" "$PARENT/x:names a path, not a release"; do
    own "$cur" --release "${args%%:*}"
    [ "$status" -eq 1 ] || { echo "$args: status $status: $output" >&2; return 1; }
    says "${args#*:}"
    in_effect "$PARENT/after"; diff "$PARENT/before" "$PARENT/after"
  done
  # the bash it is started with runs both halves: the system's (3.2 on macOS) too
  for args in "--release $REL_B" "" "--check" "--rollback"; do
    # shellcheck disable=SC2086  # the words of one installer invocation
    run env -u CLAUDE_HARNESS_STORE /bin/bash "$cur/scripts/install.sh" --no-mcp $args
    [ "$status" -eq 0 ] || { echo "/bin/bash, $args: $output" >&2; return 1; }
  done
  assert_artifacts_from "$REL_A"
  # no command it names needs a clone
  rm "$cur"
  bash "$STORE/releases/$REL_A/scripts/install.sh" --check > "$PARENT/out" 2>&1 || true
  lacks "bash scripts/install.sh" "$PARENT/out"
}

# hardening (supporting, proves no scenario): the clone a legacy ~/.claude leads to is data the release checks
@test "hardening (supporting, proves no scenario): the release's own installer moves runtime entries out of the clone ~/.claude is a link to only when the run was started from that clone" {
  local other="$PARENT/other" at
  rollout "$REL_A"; [ "$status" -eq 0 ]
  fixture_repo_copy "$BATS_FILE_TMPDIR/template" "$other"
  g -C "$other" remote set-url origin "$ORIGIN"
  mv "$CLAUDE_DIR" "$PARENT/was-claude"
  ln -s "$WS" "$CLAUDE_DIR"
  mkdir "$WS/projects"; echo kept > "$WS/projects/session"
  g -C "$WS" check-ignore -q projects/session
  for at in "$other" "$STORE/current"; do
    run bash "$at/scripts/install.sh" --no-mcp --release "$REL_B"
    [ "$status" -eq 1 ] || { echo "$at: status $status: $output" >&2; return 1; }
    says "FAIL: $CLAUDE_DIR is a symlink to $WS, " || return 1
    [ "$(readlink "$CLAUDE_DIR")" = "$WS" ]
    [ "$(cat "$WS/projects/session")" = kept ]
    [ "$(readlink "$STORE/current")" = "releases/$REL_A" ]
  done
  says "this run was started from no clone"
  rollout "$REL_B"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ ! -L "$CLAUDE_DIR" ]
  [ "$(cat "$CLAUDE_DIR/projects/session")" = kept ]
  [ ! -e "$WS/projects" ]
  assert_artifacts_from "$REL_B"
}

# hardening (supporting, proves no scenario): SR-52, SR-68 — git writes through a symlinked config, and into the config a commondir file or a broken .git leads it to
@test "hardening (supporting, proves no scenario): SR-52 SR-68 core.hooksPath is written into no file but the clone's own .git/config: through no symlink, a linked worktree's included, no commondir file and no .git that is no repository, a FIFO included; into the shared one from a linked worktree and from a separate git directory; the repair is done and the run names what it found" {
  local how victim cfg tree named
  mkdir "$PARENT/around"; mv "$WS" "$PARENT/around/ws"; WS="$PARENT/around/ws"; cfg="$WS/.git/config"
  rollout "$REL_A"; [ "$status" -eq 0 ]
  g -C "$WS" config --unset core.hooksPath
  g -C "$WS" worktree add -q "$PARENT/tree" HEAD
  cp "$WS/scripts/install.sh" "$PARENT/tree/scripts/install.sh"
  cp "$cfg" "$PARENT/config.own"
  # another repository, and one whose config is a link; and one around the clone
  g init -q "$PARENT/other"; cp "$PARENT/config.own" "$PARENT/other/.git/config"
  cp -R "$PARENT/other/.git" "$PARENT/planted"; rm "$PARENT/planted/config"; ln -s "$HOME/.gitconfig" "$PARENT/planted/config"
  g init -q "$PARENT/around"; cp "$PARENT/config.own" "$PARENT/around/.git/config"
  # not refused: a .git file that leads to the clone's own git directory
  g clone -q --separate-git-dir="$PARENT/separate.git" "$ORIGIN" "$PARENT/separate"
  for tree in "$PARENT/tree" "$PARENT/separate"; do
    victim="$cfg"; [ "$tree" = "$PARENT/tree" ] || victim="$PARENT/separate.git/config"
    [ -f "$tree/.git" ] && [ -z "$(g config -f "$victim" core.hooksPath)" ]
    run bash "$tree/scripts/install.sh" --no-mcp
    [ "$status" -eq 0 ] || { echo "$tree: status $status: $output" >&2; return 1; }
    [ "$(g config -f "$victim" core.hooksPath)" = scripts/git-hooks ] || { echo "$tree: not written: $output" >&2; return 1; }
  done
  cp "$PARENT/config.own" "$cfg"
  for how in commondir-to-link commondir-link commondir-to-repo no-repository fifo linked worktree dangling git-dir; do
    victim="$HOME/.gitconfig" tree="$WS" named="$WS/.git"
    cp "$PARENT/config.own" "$victim"
    case "$how" in
      commondir-to-link) printf '%s\n' "$PARENT/planted" > "$WS/.git/commondir"; named="$WS/.git/commondir" ;;
      commondir-link) mv "$WS/.git/commondir" "$PARENT/commondir"; ln -s "$PARENT/commondir" "$WS/.git/commondir"; named="$WS/.git/commondir" ;;
      commondir-to-repo) rm "$WS/.git/commondir"; printf '%s\n' "$PARENT/other/.git" > "$WS/.git/commondir"; victim="$PARENT/other/.git/config" named="$WS/.git/commondir" ;;
      no-repository) rm "$WS/.git/commondir"; mv "$WS/.git/HEAD" "$PARENT/HEAD"; victim="$PARENT/around/.git/config" named="git finds no repository in $WS/.git" ;;
      fifo)
        mv "$PARENT/HEAD" "$WS/.git/HEAD"; mv "$WS/.git" "$PARENT/own.git"; mkfifo "$WS/.git"
        victim="$PARENT/around/.git/config" named="git finds no repository in $WS/.git"
        # a git that refuses it itself has nothing to write through
        within 20 git -C "$WS" rev-parse --git-dir; [ "$status" -eq 0 ] || continue
        ;;
      linked) rm "$WS/.git"; mv "$PARENT/own.git" "$WS/.git"; rm "$cfg"; ln -s "$victim" "$cfg" ;;
      worktree) tree="$PARENT/tree" ;;
      dangling) rm "$cfg" "$victim"; ln -s "$victim" "$cfg" ;;
      git-dir) rm "$cfg"; mv "$WS/.git" "$PARENT/git-dir"; cp "$PARENT/config.own" "$PARENT/git-dir/config"; ln -s "$PARENT/git-dir" "$WS/.git"; victim="$PARENT/git-dir/config" ;;
    esac
    # control: git's own write from there lands in the other file
    within 20 git -C "$tree" config --local written.through yes
    [ "$status" -eq 0 ] || { echo "$how: the control failed: $output" >&2; return 1; }
    grep -q through "$victim" || { echo "$how: the control wrote elsewhere" >&2; return 1; }
    if [ "$how" = dangling ]; then rm "$victim"; else cp "$PARENT/config.own" "$victim"; fi
    rm -f "$CLAUDE_DIR/hooks"
    within 120 bash "$tree/scripts/install.sh" --no-mcp
    [ "$status" -eq 1 ] || { echo "$how: status $status: $output" >&2; return 1; }
    if [ "$how" = dangling ]; then [ ! -e "$victim" ]; else cmp "$victim" "$PARENT/config.own"; fi || { echo "$how: written through: $output" >&2; return 1; }
    says "FAIL: core.hooksPath=scripts/git-hooks was not written: $named" || { echo "$how" >&2; return 1; }
    says "The repair step itself reported no problem"
    assert_artifacts_from "$REL_A"
  done
}

# hardening (supporting, proves no scenario): whose problem is whose, when both halves have one
@test "hardening (supporting, proves no scenario): a run that is refused by the release's own installer lists the clone's wiring apart, and one whose release is not verified does not touch the clone" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  g -C "$WS" config --unset core.hooksPath
  mkdir -p "$WS/.git/hooks"
  printf '#!/bin/sh\n' > "$WS/.git/hooks/pre-commit"; chmod +x "$WS/.git/hooks/pre-commit"
  rm "$CLAUDE_DIR/hooks"; mkdir "$CLAUDE_DIR/hooks"
  rollout "$REL_B"
  [ "$status" -eq 1 ] || { echo "$output" >&2; return 1; }
  says "install FAILED (2 problem(s)) — release in effect: $REL_A:"
  says "  - $CLAUDE_DIR/hooks exists and is not a symlink"
  says "  - core.hooksPath is unset, and git's hooks dir "
  says "  Of these the last 1 are this clone's git wiring, not the release step's"
  rm "$WS/.git/hooks/pre-commit"
  rollout v9.9.9
  [ "$status" -eq 1 ]
  says "(this clone's git wiring was not judged: the release step failed"
  [ -z "$(g config -f "$WS/.git/config" core.hooksPath)" ]
}

# hardening (supporting, proves no scenario): SR-33 — the installer of a copy that is not the release is not run either
@test "hardening (supporting, proves no scenario): SR-33 the installer of a stored release that was changed, withdrawn or cannot be asked for is run by no mode, and --check says it did not judge" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rollout "$REL_B"; [ "$status" -eq 0 ]
  local r="$STORE/releases/$REL_B" how
  for how in changed withdrawn unpinned; do
    case "$how" in
      changed)
        chmod u+w "$r/scripts/install.sh"
        printf '#!/usr/bin/env bash\n: > "%s"\nINSTALL_PROTOCOL=1\n' "$PARENT/RAN" > "$r/scripts/install.sh"
        chmod a-w "$r/scripts/install.sh"
        ;;
      withdrawn) g -C "$ORIGIN" tag -d "$REL_B" ;;
      unpinned) rm -f "$STORE/origin" ;;
    esac
    check
    [ "$status" -eq 1 ] || { echo "$how: $output" >&2; return 1; }
    says "the installer of $REL_B itself did not judge this machine" || { echo "$how" >&2; return 1; }
    run bash "$WS/scripts/install.sh" --no-mcp
    [ "$status" -eq 1 ]
    [ ! -e "$PARENT/RAN" ] || { echo "$how: it was run" >&2; return 1; }
  done
}

# hardening (supporting, proves no scenario): a handed-over run whose release step succeeds and whose clone wiring does not
@test "hardening (supporting, proves no scenario): a rollout, rollback or dry run that only the clone's wiring fails exits non-zero, says whose the problem is, and the release step stands" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  g -C "$WS" config --unset core.hooksPath
  mkdir -p "$WS/.git/hooks"
  printf '#!/bin/sh\n' > "$WS/.git/hooks/pre-commit"; chmod +x "$WS/.git/hooks/pre-commit"
  in_effect "$PARENT/before"
  operator --no-mcp --dry-run --release "$REL_B"
  [ "$status" -eq 1 ] || { echo "status $status: $output" >&2; return 1; }
  says "install FAILED (1 problem(s)) — release in effect: $REL_A:"
  says "The release step itself reported no problem"
  lacks "dry run — nothing was changed." -
  in_effect "$PARENT/after"; diff "$PARENT/before" "$PARENT/after"
  no_leftovers
  rollout "$REL_B"
  [ "$status" -eq 1 ] || { echo "status $status: $output" >&2; return 1; }
  says "install FAILED (1 problem(s)) — release in effect: $REL_B:"
  says "The release step itself reported no problem"
  lacks "Done — " -
  assert_artifacts_from "$REL_B"
  rollback
  [ "$status" -eq 1 ] || { echo "status $status: $output" >&2; return 1; }
  says "install FAILED (1 problem(s)) — release in effect: $REL_A:"
  says "The rollback step itself reported no problem"
  lacks "Done — " -
  assert_artifacts_from "$REL_A"
}

# hardening (supporting, proves no scenario): the release's own installer is broken, or ends early
@test "hardening (supporting, proves no scenario): a release whose own installer does not parse, exits, is killed or ends during the switch leaves the earlier release in effect, and the next run removes what it left" {
  local f="$WS/scripts/install.sh" n=0 how edit want
  rollout "$REL_A"; [ "$status" -eq 0 ]
  cp "$CLAUDE_DIR/settings.json" "$PARENT/settings.A"
  cp "$f" "$PARENT/install.sh"
  for how in '2|s/^(INSTALL_PROTOCOL=1)$/$1\n)/' \
             '9|s/^(INSTALL_PROTOCOL=1)$/$1\nexit 9/' \
             '137|s/^(INSTALL_PROTOCOL=1)$/$1\nkill -KILL \$\$/' \
             '9|s/^(if \[ "\$\{BASH_SOURCE\[0\]\}" = "\$\{0\}" \])/apply_pass() { exit 9; }\n$1/'; do
    want="${how%%|*}" edit="${how#*|}" n=$((n + 1))
    cp "$PARENT/install.sh" "$f"
    perl -pi -e "$edit" "$f"
    if cmp -s "$PARENT/install.sh" "$f"; then echo "no edit: $edit" >&2; return 1; fi
    release_ws "v9.30.$n"
    cp "$PARENT/install.sh" "$f"
    rollout "v9.30.$n"
    [ "$status" -eq "$want" ] || { echo "$edit: status $status: $output" >&2; return 1; }
    lacks "Done — " -
    assert_artifacts_from "$REL_A" || { echo "$edit" >&2; return 1; }
    cmp "$CLAUDE_DIR/settings.json" "$PARENT/settings.A"
    # ended with the switch begun: the release's half had its trap set, and undid it
    if [ "$n" -eq 4 ]; then
      says "the switch to v9.30.4 was undone — the release in effect is $REL_A again"
      no_leftovers
    fi
    operator --no-mcp
    [ "$status" -eq 0 ] || { echo "$edit, then a repair: $output" >&2; return 1; }
    no_leftovers || { echo "$edit" >&2; return 1; }
  done
  check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): what counts as the protocol line, and whose verdict an unjudged check still carries
@test "hardening (supporting, proves no scenario): INSTALL_PROTOCOL is read from a regular scripts/install.sh, one whole line with no CR, a comment beside it aside; a source override fails --check once, whichever installer judges" {
  local f="$WS/scripts/install.sh" tag
  rollout "$REL_A"; [ "$status" -eq 0 ]
  cp "$f" "$PARENT/install.sh"
  perl -pi -e 's/^(INSTALL_PROTOCOL=1)$/$1\r/' "$f"
  release_ws v9.40.1
  cp "$PARENT/install.sh" "$PARENT/tree-real.sh"
  mv "$PARENT/tree-real.sh" "$WS/scripts/install.real.sh"
  rm "$f"; ln -s install.real.sh "$f"
  release_ws v9.40.2
  rm "$f"
  release_ws v9.40.3
  rm "$WS/scripts/install.real.sh"
  cp "$PARENT/install.sh" "$f"
  perl -pi -e 's/^(INSTALL_PROTOCOL=1)$/# INSTALL_PROTOCOL=2\n  # INSTALL_PROTOCOL=3\n$1/' "$f"
  release_ws v9.40.4
  cp "$PARENT/install.sh" "$f"
  in_effect "$PARENT/before"
  for tag in v9.40.1 v9.40.2 v9.40.3; do
    rollout "$tag"
    [ "$status" -eq 1 ] || { echo "$tag: status $status: $output" >&2; return 1; }
    case "$tag" in
      v9.40.1) says "FAIL: release $tag does not say which handoff it takes: " ;;
      *) says "FAIL: release $tag has no INSTALL_PROTOCOL line in a regular file scripts/install.sh" ;;
    esac
    in_effect "$PARENT/after"; diff "$PARENT/before" "$PARENT/after" || { echo "$tag changed something" >&2; return 1; }
  done
  rollout v9.40.4
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # judged by the release's own installer
  HARNESS_SOURCE="$WS" operator --no-mcp --check
  [ "$status" -eq 1 ] || { echo "status $status: $output" >&2; return 1; }
  [ "$(grep -c '^FAIL: HARNESS_SOURCE is set' <<<"$output")" -eq 1 ] || { echo "$output" >&2; return 1; }
  lacks "did not judge this machine" -
  # judged by the starting installer alone: nothing is pinned to verify against
  rm -f "$STORE/origin"
  HARNESS_SOURCE="$WS" operator --no-mcp --check
  [ "$status" -eq 1 ]
  [ "$(grep -c '^FAIL: HARNESS_SOURCE is set' <<<"$output")" -eq 1 ] || { echo "$output" >&2; return 1; }
  says "the installer of v9.40.4 itself did not judge this machine"
}

# hardening (supporting, proves no scenario): the parts of the handoff that the test above leaves whole
@test "hardening (supporting, proves no scenario): --put-into-effect refuses a symlinked work directory, another store, a release that is not the one in effect, a staging that is none, and an origin other than the recorded one" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rollout "$REL_B"; [ "$status" -eq 0 ]
  rollback; [ "$status" -eq 0 ]
  ln -s .install-work.byhand "$STORE/.install-work.link"
  in_effect "$PARENT/before"
  local case_ want b="$STORE/releases/$REL_B/scripts/install.sh"
  unchanged() {
    [ "$status" -eq 1 ] || { echo "$1: status $status: $output" >&2; return 1; }
    lacks "Done — " - || return 1
    in_effect "$PARENT/after"; diff "$PARENT/before" "$PARENT/after" || { echo "$1 changed something" >&2; return 1; }
  }
  by_hand "WORK=$STORE/.install-work.link"
  says "its work directory is not this run's"; unchanged "a symlinked work directory"
  by_hand FROM=release "CLONE=$WS"
  says "it does not say where the run was started"; unchanged "a clone for a release's copy"
  for case_ in repair check; do
    COPY="$b" by_hand "MODE=$case_" "TAG=$REL_B"
    says "$REL_B is not the release in effect"; unchanged "$case_ of the previous release"
  done
  # another store, with a whole run's state, and a copy that is this store's
  local other="$PARENT/other-store"
  fixture_pin_origin "$other" "$ORIGIN"
  run bash "$PARENT/by-hand.sh" "$other" "$ORIGIN" "$STORE/releases/$REL_A/scripts/install.sh"
  says "this copy is not that release's in the store"
  [ ! -e "$other/current" ] && [ ! -L "$other/current" ]
  unchanged "another store"
  # a rollout's copy: beside releases/ under no staging name, then under one, for
  # the release that is in effect by now
  cp -R "$STORE/releases/$REL_A" "$STORE/unstaged"
  in_effect "$PARENT/before"
  COPY="$STORE/unstaged/scripts/install.sh" by_hand MODE=release
  says "this copy is not a staged release"; unchanged "no staging name"
  chmod -R u+w "$STORE/unstaged"; rm -rf "$STORE/unstaged"
  in_effect "$PARENT/before"
  cp -R "$STORE/releases/$REL_A" "$STORE/.staging.byhand"
  COPY="$STORE/.staging.byhand/scripts/install.sh" by_hand MODE=release
  says "the release in effect changed meanwhile"
  [ ! -e "$STORE/.staging.byhand" ] || fixture_rm_rf "$STORE/.staging.byhand"
  unchanged "a staged copy of the release in effect"
  # the pinned origin is not the recorded one, or there is none
  git clone -q --bare "$ORIGIN" "$PARENT/mirror.git"
  fixture_pin_origin "$STORE" "$PARENT/mirror.git"
  in_effect "$PARENT/before"
  by_hand
  says "this copy was recorded under another origin than the pinned one"; unchanged "another origin"
  rm -f "$STORE/origin"
  in_effect "$PARENT/before"
  by_hand
  says "no usable origin is pinned"; unchanged "no pin"
}

# pasted <command> [argument...] — run a command as a message prints it, as the
# Operator would by pasting it, in the directory $IN.
pasted() {
  local cmd="$1"; shift
  grep -q '^bash .*scripts/install\.sh' <<<"$cmd" || { echo "no command: $cmd: $output" >&2; return 1; }
  run env -u CLAUDE_HARNESS_STORE bash -c "cd \"\$1\" && $cmd $*" _ "${IN:-$PARENT}" </dev/null
}

# hardening (supporting, proves no scenario): paths a shell would split or expand, through both halves
@test "hardening (supporting, proves no scenario): a HOME, store and clone whose paths hold spaces, quotes and shell characters go through the handoff, and the commands then named work when pasted, a re-rollout after a new pin included" {
  local odd="o'd \$dir; & #1" cur cmd
  export HOME="$BATS_TEST_TMPDIR/home $odd"; mkdir -p "$HOME"; HOME="$(cd -P "$HOME" && pwd)"
  CLAUDE_DIR="$HOME/.claude" STORE="$HOME/.claude-harness"
  export CLAUDE_HARNESS_STORE="$STORE"
  mv "$WS" "$PARENT/ws $odd"; WS="$PARENT/ws $odd"
  cur="$STORE/current"
  # the clone ~/.claude is a link to: its path is data handed to the release
  ln -s "$WS" "$CLAUDE_DIR"
  mkdir "$WS/projects"; echo kept > "$WS/projects/session"
  rollout "$REL_A"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ ! -L "$CLAUDE_DIR" ] && [ "$(cat "$CLAUDE_DIR/projects/session")" = kept ]
  rollout "$REL_B"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_artifacts_from "$REL_B"
  # from here the store's own copy, and no clone
  rm -rf "$WS"
  own "$cur" --rollback
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_artifacts_from "$REL_A"
  cmd="$(sed -n 's/^Done — release in effect: .*\. Verify with: //p' <<<"$output")"
  pasted "$cmd"
  [ "$status" -eq 0 ] || { echo "$cmd: $output" >&2; return 1; }
  cp "$CLAUDE_DIR/settings.json" "$PARENT/settings.A"
  jq '.permissions.allow += ["Bash(planted:*)"]' "$PARENT/settings.A" > "$CLAUDE_DIR/settings.json"
  own "$cur" --check
  [ "$status" -eq 1 ]
  cmd="$(sed -n "s/^FAIL: .*differs from what install\.sh would generate.* repair with '\(.*\)'\$/\1/p" <<<"$output")"
  pasted "$cmd" --no-mcp
  [ "$status" -eq 0 ] || { echo "$cmd: $output" >&2; return 1; }
  cmp "$CLAUDE_DIR/settings.json" "$PARENT/settings.A"
  # the origin moved and was pinned anew: the release in effect is refused by
  # --check, and rolling it out again, from its own copy, records the new one
  git clone -q --bare "$ORIGIN" "$PARENT/mirror.git"
  fixture_pin_origin "$STORE" "$PARENT/mirror.git"
  own "$cur" --check
  [ "$status" -eq 1 ]
  says "was recorded under another origin ($ORIGIN)"
  cmd="$(sed -n 's/^FAIL: .*if the pinned one publishes it, roll it out again: \(bash .*\) — only a published.*$/\1/p' <<<"$output")"
  pasted "$cmd" --no-mcp
  [ "$status" -eq 0 ] || { echo "$cmd: $output" >&2; return 1; }
  says "Done — release in effect: $REL_A."
  [ "$(jq -r .origin "$cur/.release.json")" = "$PARENT/mirror.git" ]
  own "$cur" --check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): one store, spelled otherwise, is taken by both halves
@test "hardening (supporting, proves no scenario): a store named through a symlinked directory, with doubled and trailing slashes, goes through the handoff" {
  local args
  ln -s "$HOME" "$PARENT/via"
  export CLAUDE_HARNESS_STORE="$PARENT//via/.claude-harness/"
  fixture_pin_origin "$STORE" "$ORIGIN"
  for args in "--release $REL_A" "--release $REL_B" "--dry-run --rollback" "--rollback" "" "--check"; do
    # shellcheck disable=SC2086  # the words of one installer invocation
    operator --no-mcp $args
    [ "$status" -eq 0 ] || { echo "$args: status $status: $output" >&2; return 1; }
    lacks "refused" - || return 1
  done
  [ "$(readlink "$STORE/current")" = "releases/$REL_A" ]
  [ "$(readlink "$CLAUDE_DIR/hooks")" = "$PARENT/via/.claude-harness/current/home/hooks" ]
}

# hardening (supporting, proves no scenario): SR-69 — the store's copy of a release is the second witness of what its tag named
@test "hardening (supporting, proves no scenario): SR-69 a tag moved on origin, forward or back, is refused for a release the store holds, in a dry run too, from the store's own copy and from a clone that fetched the moved tag" {
  local cur="$STORE/current" tag to was now how m
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rollout "$REL_B"; [ "$status" -eq 0 ]
  echo third > "$WS/home/hooks/third"; release_ws v9.0.3
  rollout v9.0.3; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  g -C "$WS" commit -q --allow-empty -m "after the releases"; g -C "$WS" push -q origin HEAD:refs/heads/main
  in_effect "$PARENT/before"
  # the previous release, and one that is only stored
  for tag in "$REL_B" "$REL_A"; do
    was="$(g -C "$WS" rev-parse "$tag^{commit}")"
    for to in HEAD "$REL_A~1"; do
      now="$(g -C "$WS" rev-parse "$to^{commit}")"
      g -C "$ORIGIN" update-ref "refs/tags/$tag" "$now"
      for how in "own --dry-run" own "clone --dry-run" clone; do
        case "$how" in
          # shellcheck disable=SC2086  # an option, or none
          own*) own "$cur" ${how#own} --release "$tag" ;;
          # shellcheck disable=SC2086
          clone*) g -C "$WS" fetch -q -f origin "refs/tags/$tag:refs/tags/$tag"; operator --no-mcp ${how#clone} --release "$tag" ;;
        esac
        [ "$status" -eq 1 ] || { echo "$tag to $to, $how: status $status: $output" >&2; return 1; }
        says "FAIL: the store's copy of $tag was exported from $was, but origin's tag $tag now names $now — a published release does not move" || return 1
        in_effect "$PARENT/after"; diff "$PARENT/before" "$PARENT/after" || { echo "$tag to $to, $how changed something" >&2; return 1; }
      done
      # put back, as the refusal says
      g -C "$ORIGIN" update-ref "refs/tags/$tag" "$was"; g -C "$WS" fetch -q -f origin "refs/tags/$tag:refs/tags/$tag"
    done
  done
  own "$cur" --release "$REL_B"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_artifacts_from "$REL_B"
  # a copy that names no commit is no witness: it is replaced, and the run says so
  m="$STORE/releases/$REL_A/.release.json"
  cp "$m" "$PARENT/manifest"; chmod u+w "$STORE/releases/$REL_A"
  for how in missing text short two link; do
    rm -f "$m"
    case "$how" in
      text) echo '{' > "$m" ;;
      short) jq '.commit |= .[0:12]' "$PARENT/manifest" > "$m" ;;
      two) cat "$PARENT/manifest" "$PARENT/manifest" > "$m" ;;
      link) ln -s "$PARENT/manifest" "$m" ;;
    esac
    own "$cur" --dry-run --release "$REL_A"
    [ "$status" -eq 0 ] || { echo "$how: status $status: $output" >&2; return 1; }
    says "warn: the store's copy of $REL_A names no commit it was exported from" || { echo "$how" >&2; return 1; }
  done
  own "$cur" --release "$REL_A"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_artifacts_from "$REL_A"
  [ ! -L "$m" ] && [ "$(jq -r .commit "$m")" = "$(g -C "$WS" rev-parse "$REL_A^{commit}")" ]
  # recorded under another origin, at the same commit: recorded anew under the pin
  git clone -q --bare "$ORIGIN" "$PARENT/mirror.git"
  fixture_pin_origin "$STORE" "$PARENT/mirror.git"
  own "$cur" --release "$REL_B"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  lacks "names no commit" -
  [ "$(jq -r .origin "$STORE/releases/$REL_B/.release.json")" = "$PARENT/mirror.git" ]
}

# hardening (supporting, proves no scenario): SR-73 — the second witness, while a killed run has it moved aside
@test "hardening (supporting, proves no scenario): SR-73 a dry run of a rollout whose stored copy a killed run moved aside is refused and runs nothing of the release, a moved tag or not; a release whose name only starts the same is not refused; a real run puts the copy back" {
  local cur="$STORE/current" tag=v9.63.1.2 short=v9.63.1 aside how was now
  marked_release "$tag"; echo other > "$WS/home/hooks/other"; marked_release "$short"
  was="$(g -C "$WS" rev-parse "$tag^{commit}")" now="$(g -C "$WS" rev-parse "$short^{commit}")"
  rollout "$tag"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  rollout "$REL_B"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # killed between moving the stored copy aside and moving the new one in
  aside="$STORE/.retired.$tag.99999"
  chmod u+w "$STORE/releases/$tag"; mv "$STORE/releases/$tag" "$aside"
  printf '%s\n' "$tag" > "$STORE/.unsealed"
  in_effect "$PARENT/before"; rm -f "$PARENT/INSTALLER_RAN"
  for how in own clone moved-own moved-clone; do
    case "$how" in moved-*)
      g -C "$ORIGIN" update-ref "refs/tags/$tag" "$now"
      g -C "$WS" fetch -q -f origin "refs/tags/$tag:refs/tags/$tag"
    esac
    case "$how" in
      *own) own "$cur" --dry-run --release "$tag" ;;
      *) operator --no-mcp --dry-run --release "$tag" ;;
    esac
    [ "$status" -eq 1 ] || { echo "$how: status $status: $output" >&2; return 1; }
    says "FAIL: the store's copy of $tag, which origin's tag is compared with, was moved aside" || { echo "$how" >&2; return 1; }
    says "a run that is no dry run puts the copy back first"
    [ ! -e "$PARENT/INSTALLER_RAN" ] || { echo "$how: the release was run" >&2; return 1; }
  done
  # the same copy is the previous release's, or that of the one in effect
  own "$cur" --dry-run --rollback
  [ "$status" -eq 1 ]; says "FAIL: there is no previous release to roll back to"
  point current "$tag"
  own "$STORE/releases/$REL_B" --dry-run
  [ "$status" -eq 1 ]; says "current points to releases/$tag, which is not a directory in the store"
  point current "$REL_B"
  [ ! -e "$PARENT/INSTALLER_RAN" ]
  # the neighbour
  own "$cur" --dry-run --release "$short"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ -e "$PARENT/INSTALLER_RAN" ]; rm "$PARENT/INSTALLER_RAN"
  in_effect "$PARENT/after"; diff "$PARENT/before" "$PARENT/after"
  # the real run: put back first, and so the moved tag is seen
  own "$cur" --release "$tag"
  [ "$status" -eq 1 ] || { echo "$output" >&2; return 1; }
  says "note: put back releases/$tag"
  says "FAIL: the store's copy of $tag was exported from $was, but origin's tag $tag now names $now"
  [ ! -e "$PARENT/INSTALLER_RAN" ]
  # put back where it was, the dry run judges it
  g -C "$ORIGIN" update-ref "refs/tags/$tag" "$was"
  own "$cur" --dry-run --release "$tag"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# marked_release <tag> [edit] — publish a release whose installer and resolver note
# that they were run; [edit] is a perl edit of its installer.
marked_release() {
  local f="$WS/scripts/install.sh" r="$WS/scripts/governance-profile.sh"
  cp "$f" "$PARENT/install.sh"; cp "$r" "$PARENT/resolver.sh"
  M="$PARENT/INSTALLER_RAN" perl -pi -e 's/^(INSTALL_PROTOCOL=1)$/$1\n: > "$ENV{M}"/' "$f"
  M="$PARENT/RESOLVER_RAN" perl -pi -e 's/^(#!.*)$/$1\n: > "$ENV{M}"/ if $. == 1' "$r"
  [ "$#" -eq 1 ] || perl -pi -e "$2" "$f"
  grep -q INSTALLER_RAN "$f"; grep -q RESOLVER_RAN "$r"
  release_ws "$1"
  cp "$PARENT/install.sh" "$f"; cp "$PARENT/resolver.sh" "$r"
}

# hardening (supporting, proves no scenario): SR-70 R84 — what --check runs of a release
@test "hardening (supporting, proves no scenario): SR-70 R84 --check runs no script of a verified release that it does not hand over to, its governance resolver included" {
  marked_release v9.61.1
  marked_release v9.61.2 's/^INSTALL_PROTOCOL=1\n//'
  # control: with the handoff its installer runs, and its resolver under a bash that may be asked
  rollout v9.61.1; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  mkdir -p "$CLAUDE_DIR/skills/unlisted"; echo x > "$CLAUDE_DIR/skills/unlisted/SKILL.md"
  rm -f "$PARENT/INSTALLER_RAN" "$PARENT/RESOLVER_RAN"
  check
  [ -e "$PARENT/INSTALLER_RAN" ]
  # shellcheck disable=SC2016  # expanded by the bash on PATH
  [ "$(bash -c 'echo "${BASH_VERSINFO[0]}"')" -lt 5 ] || [ -e "$PARENT/RESOLVER_RAN" ]
  # in effect without a handoff: put there by an installer that does not ask
  mv "$CLAUDE_DIR/skills/unlisted" "$PARENT/unlisted"
  perl -0pi -e 's/\n(if \[ "\$\{BASH_SOURCE\[0\]\}" = "\$\{0\}" \])/\nrelease_protocol_problem() { :; }\n$1/' "$WS/scripts/install.sh"
  rollout v9.61.2; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  cp "$PARENT/install.sh" "$WS/scripts/install.sh"
  mv "$PARENT/unlisted" "$CLAUDE_DIR/skills/unlisted"
  rm -f "$PARENT/INSTALLER_RAN" "$PARENT/RESOLVER_RAN"
  check
  [ "$status" -eq 1 ] || { echo "$output" >&2; return 1; }
  says "ok:   v9.61.2 is published"
  says "$CLAUDE_DIR/skills/unlisted is an external skill"
  [ ! -e "$PARENT/INSTALLER_RAN" ]
  [ ! -e "$PARENT/RESOLVER_RAN" ] || { echo "the resolver was run: $output" >&2; return 1; }
  says "v9.61.2 was not handed over to, so nothing in it is run"
  says "and runs no script of any other"
}

# hardening (supporting, proves no scenario): SR-70 — a rehearsal is the release's own code
@test "hardening (supporting, proves no scenario): SR-70 a rollout's dry run runs the verified release's own installer, and --help and the README say so; the README and docs/architecture.md say that the copy that is started runs unverified" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  marked_release v9.62.1
  in_effect "$PARENT/before"
  own "$STORE/current" --dry-run --release v9.62.1
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ -e "$PARENT/INSTALLER_RAN" ]
  in_effect "$PARENT/after"; diff "$PARENT/before" "$PARENT/after"
  run bash "$WS/scripts/install.sh" --help
  says "still runs the verified"; says "with your rights"
  grep '^| `--dry-run`' "$REPO_ROOT/README.md" | grep -qF "runs the verified release's own \`install.sh\`, with your rights"
  tr '\n' ' ' < "$REPO_ROOT/README.md" | grep -qF "The one exception is the copy you start: it runs before anything verifies it"
  tr '\n' ' ' < "$REPO_ROOT/docs/architecture.md" | grep -qF "The one exception is the copy that is started, which runs before anything verifies it"
}

# hardening (supporting, proves no scenario): SR-71 — the prompt matches the command as text
@test "hardening (supporting, proves no scenario): SR-71 every --set-origin command the store's own copy prints is one a permissions.ask rule matches, and works when pasted, wherever in the store it was started; with no current it names the copy that was started" {
  local copy at how cmd rule hit
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rollout "$REL_B"; [ "$status" -eq 0 ]
  for at in current previous "releases/$REL_A" "releases/$REL_B"; do for how in "no pin" "a bad pin" "a spelling that is refused"; do
    copy="$STORE/$at"
    rm -f "$STORE/origin"
    case "$how" in
      "no pin") own "$copy" --check ;;
      "a bad pin") echo nonsense > "$STORE/origin"; own "$copy" ;;
      *) own "$copy" --set-origin=https://h.invalid/x.git ;;
    esac
    how="$how, from $at"
    [ "$status" -ne 0 ]
    cmd="$(sed -n 's/.*: \(bash [^:]* --set-origin\) <url>.*/\1/p' <<<"$output" | head -n 1)"
    [ "$cmd" = 'bash ~/.claude-harness/current/scripts/install.sh --set-origin' ] || { echo "$how: '$cmd': $output" >&2; return 1; }
    hit=0
    while IFS= read -r rule; do
      case "$rule" in 'Bash('*':*)') rule="${rule#Bash(}" rule="${rule%:\*)}" ;; *) continue ;; esac
      case "$cmd https://h.invalid/x.git" in "$rule "*) hit=1 ;; esac
    done < <(jq -r '.permissions.ask[]' "$REPO_ROOT/home/settings.base.json")
    [ "$hit" -eq 1 ] || { echo "$how: no ask rule matches '$cmd'" >&2; return 1; }
    rm -f "$STORE/origin"
    pasted "$cmd" https://h.invalid/x.git
    says "stdin is none" || { echo "$how" >&2; return 1; }
  done; done
  # nothing in effect, or a link that leads nowhere: the one path that is there
  for how in missing dangling; do
    rm "$STORE/current"; [ "$how" = missing ] || ln -s releases/gone "$STORE/current"
    own "$STORE/previous" --set-origin=https://h.invalid/x.git
    [ "$status" -eq 2 ]
    says ": bash ~/.claude-harness/previous/scripts/install.sh --set-origin <url>" || { echo "$how" >&2; return 1; }
    ln -sfn "releases/$REL_B" "$STORE/current"
  done
}

# names_files — every installer the last run's output names by a path is there.
names_files() {
  local p n=0
  while IFS= read -r p; do
    n=$((n + 1))
    [ -f "${p/#\~/$HOME}" ] || { echo "named, but not there: $p: $output" >&2; return 1; }
  done < <(grep -oE '[^ ]*/scripts/install\.sh' <<<"$output")
  echo "$n"
}

# hardening (supporting, proves no scenario): CR-54 R86 — the staging directory is gone when the run ends
@test "hardening (supporting, proves no scenario): CR-54 R86 with no release in effect, a run of a stored release's copy names no installer that is not there when it ends: a dry run, a refusal and a rollout" {
  local copy="$STORE/releases/$REL_A" cmd
  rollout "$REL_A"; [ "$status" -eq 0 ]
  printf 'claude() { :; }\n' > "$HOME/.zshrc"
  rm "$STORE/current"
  own "$copy" --dry-run --release "$REL_B"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  says "== Deprecation =="
  names_files
  own "$copy"
  [ "$status" -eq 1 ]
  [ "$(names_files)" -gt 0 ]
  rm "$CLAUDE_DIR/hooks"; mkdir "$CLAUDE_DIR/hooks"
  own "$copy" --release "$REL_B"
  [ "$status" -eq 1 ]
  says "rollout of $REL_B refused"
  names_files
  rmdir "$CLAUDE_DIR/hooks"
  own "$copy" --release "$REL_B"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(names_files)" -gt 0 ]
  cmd="$(sed -n 's/^Done — release in effect: .*\. Verify with: //p' <<<"$output")"
  pasted "$cmd"
  [ "$status" -eq 0 ] || { echo "$cmd: $output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): CR-57 — only a run from the clone may migrate it
@test "hardening (supporting, proves no scenario): CR-57 a ~/.claude that is still a link: a repair, --check and a rollout from the store's copy name the installer of the clone it leads to, which migrates it when pasted" {
  local args cmd
  rollout "$REL_A"; [ "$status" -eq 0 ]
  mv "$CLAUDE_DIR" "$PARENT/was-claude"
  ln -s "$PARENT/was-claude" "$CLAUDE_DIR"
  own "$STORE/current" --check
  [ "$status" -eq 1 ]; says "it leads to no clone of the harness, so no rollout migrates it"
  rm "$CLAUDE_DIR"
  # one under HOME is named by ~
  mkdir "$HOME/git"; mv "$WS" "$HOME/git/a clone"; WS="$HOME/git/a clone"
  ln -s "$WS" "$CLAUDE_DIR"
  for args in "" --check "--release $REL_B"; do
    # shellcheck disable=SC2086  # the words of one installer invocation
    own "$STORE/current" $args
    [ "$status" -eq 1 ] || { echo "$args: status $status: $output" >&2; return 1; }
    lacks "current/scripts/install.sh --release" - || { echo "$args" >&2; return 1; }
    cmd="$(sed -n 's/^FAIL: .*which migrates it: \(bash .* --release\) <tag>$/\1/p' <<<"$output" | head -n 1)"
    [ "$cmd" = 'bash ~/git/a\ clone/scripts/install.sh --release' ] || { echo "$args: '$cmd': $output" >&2; return 1; }
  done
  pasted "$cmd" "$REL_B" --no-mcp
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ ! -L "$CLAUDE_DIR" ]
  [ "$(readlink "$STORE/current")" = "releases/$REL_B" ]
}

# way_out — the command the last run's refusal ends with.
way_out() { sed -n 's/^FAIL: .*: \(bash [^ ]*scripts\/install\.sh.*\)$/\1/p' <<<"$output" | head -n 1; }
# a_clone_at <tag> — a clone as the refusal asks for: a fresh one, at that release.
a_clone_at() {
  rm -rf "$PARENT/at"
  git clone -q "$ORIGIN" "$PARENT/at"
  g -C "$PARENT/at" checkout -q "$1"
}

# hardening (supporting, proves no scenario): R85 — a rollback restores the previous release across a raise of the number too
@test "hardening (supporting, proves no scenario): R85 between releases whose INSTALL_PROTOCOL differs, each refusal says which is later and names a command that does it: up, back, up again, a repair, a check, and down to a release the store never held" {
  local cur="$STORE/current" f="$WS/scripts/install.sh" args cmd
  rollout "$REL_A"; [ "$status" -eq 0 ]
  cp "$f" "$PARENT/install.sh"
  perl -pi -e 's/^INSTALL_PROTOCOL=1$/INSTALL_PROTOCOL=2/' "$f"
  release_ws v9.50.2
  cp "$PARENT/install.sh" "$f"
  # in_effect_is <tag> — it is, and its own copy says that all is well
  in_effect_is() {
    [ "$status" -eq 0 ] || { echo "$cmd: status $status: $output" >&2; return 1; }
    [ "$(readlink "$cur")" = "releases/$1" ] || { echo "$cmd: not $1" >&2; return 1; }
    own "$cur" --check
    [ "$status" -eq 0 ] || { echo "after $cmd: $output" >&2; return 1; }
  }
  # refused <start of the reason> — before anything changed
  refused() {
    [ "$status" -eq 1 ] || { echo "status $status: $output" >&2; return 1; }
    says "$1" || return 1
    in_effect "$PARENT/after"; diff "$PARENT/before" "$PARENT/after" || return 1
    cmd="$(way_out)"
  }
  local later="takes a later handoff than this installer gives (INSTALL_PROTOCOL 2, this one 1)"
  local earlier="takes an earlier handoff than this installer gives (INSTALL_PROTOCOL 1, this one 2)"
  # up, from the store's copy
  in_effect "$PARENT/before"
  own "$cur" --release v9.50.2
  refused "release v9.50.2 $later"; says "check the tag v9.50.2 out in a fresh clone of the pinned origin, made for this, and start the installer there: "
  a_clone_at v9.50.2
  IN="$PARENT/at" pasted "$cmd" --no-mcp; in_effect_is v9.50.2
  # and back
  in_effect "$PARENT/before"
  own "$cur" --dry-run --rollback
  refused "release $REL_A $earlier"; [ "$cmd" = 'bash ~/.claude-harness/previous/scripts/install.sh --rollback --dry-run' ]
  own "$cur" --rollback
  refused "release $REL_A $earlier"; [ "$cmd" = 'bash ~/.claude-harness/previous/scripts/install.sh --rollback' ]
  pasted "$cmd" --no-mcp; in_effect_is "$REL_A"
  assert_artifacts_from "$REL_A"
  # and up again
  in_effect "$PARENT/before"
  own "$cur" --rollback
  refused "release v9.50.2 $later"
  pasted "$cmd" --no-mcp; in_effect_is v9.50.2
  # from a clone that is behind the release in effect
  in_effect "$PARENT/before"
  for args in "" "--release v9.50.2" "--check"; do
    # shellcheck disable=SC2086  # the words of one installer invocation
    operator --no-mcp $args
    refused "$later" || { echo "$args" >&2; return 1; }
    [ "$cmd" = "bash ~/.claude-harness/current/scripts/install.sh${args:+ $args}" ] || { echo "$args: $cmd" >&2; return 1; }
    pasted "$cmd" --no-mcp; in_effect_is v9.50.2
  done
  # down, to one that is not in the store
  own "$cur" --release "$REL_B"
  refused "release $REL_B $earlier"; says "in a fresh clone of the pinned origin, made for this"
  a_clone_at "$REL_B"
  IN="$PARENT/at" pasted "$cmd" --no-mcp; in_effect_is "$REL_B"
  assert_artifacts_from "$REL_B"
  # the README sends to no other clone, and offers no git command as a check of one
  args="$(grep '^| names another number, higher or lower' "$REPO_ROOT/README.md")"
  grep -qF "Make a fresh clone of the pinned origin for this" <<<"$args"
  ! grep -qF "git status" <<<"$args" || return 1
}
