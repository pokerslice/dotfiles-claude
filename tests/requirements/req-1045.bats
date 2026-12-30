#!/usr/bin/env bats
# REQ-1045 -- the harness cannot be installed from a workspace.
#
# Written in the spec pass (REQ-995) from the Requirement alone; bound to the
# installer as built in the binding pass (AB#1037). The scenarios' assertions
# are the spec pass's; the binding pass changed how they reach the code: every
# fixture workspace has a bare ORIGIN holding the release tags (a rollout is
# verified against origin), and "the Operator asks for the workspace itself to
# be put into effect" is bound to the explicit asks the installer refuses
# (a workspace flag, a path as the release), because a plain run is by design a
# repair of the release in effect (exit 0), which that scenario also pins:
# it never installs the workspace it runs from.
#
# Interface:
#   bash <workspace>/scripts/install.sh --no-mcp --release <tag>   roll out a v* tag
#   bash <workspace>/scripts/install.sh --no-mcp                   repair the release in effect
#   bash <workspace>/scripts/install.sh --check                    verify + report
# "Setting that names a workspace as the source": the env var HARNESS_SOURCE,
# a machine setting ($HOME/.claude/settings.json) and a project setting
# (<project>/.claude/settings.json), each with a harnessSource key/value.
# Throwaway HOME, store and temp git repos only; the real runtime is never touched.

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

# Publish: the tag and the default branch's new tip reach origin.
publish() {
  local dir="$1" tag="$2"
  g -C "$dir" push -q origin "HEAD:refs/heads/main" "refs/tags/$tag"
}

setup_file() {
  fixture_repo_build_template "$REPO_ROOT" "$BATS_FILE_TMPDIR/template" "scripts/install.sh" "home/hooks/lib.sh"
  g -C "$BATS_FILE_TMPDIR/template" checkout -q -B main
  g -C "$BATS_FILE_TMPDIR/template" add -A
  g -C "$BATS_FILE_TMPDIR/template" commit -q --allow-empty -m "fixture base"
  mkrelease "$BATS_FILE_TMPDIR/template" "$REL_A"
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
  ORIGIN="$PARENT/origin.git"
  git clone -q --bare "$BATS_FILE_TMPDIR/template" "$ORIGIN"
  g -C "$WS" remote set-url origin "$ORIGIN"
}

# A rollout seals the release's directories read-only (SR-20); bats removes the
# test's temp directory itself, so it is made writable again first.
teardown() { chmod -R u+w "$BATS_TEST_TMPDIR" 2>/dev/null || true; }

# The first rollout into a store has its origin pinned, as --set-origin would.
rollout()  {
  [ -e "$CLAUDE_HARNESS_STORE/origin" ] || fixture_pin_origin "$CLAUDE_HARNESS_STORE" "$ORIGIN"
  run bash "$WS/scripts/install.sh" --no-mcp --release "$1"
}
realp()    { python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$1"; }

# Snapshot of what is in effect: resolved target + content of each artifact.
effect_fingerprint() {
  local link
  for link in CLAUDE.md agents hooks boards templates; do
    printf '%s -> %s\n' "$link" "$(realp "$CLAUDE_DIR/$link")"
  done
  ( cd -P "$CLAUDE_DIR/hooks" && find . -type f | LC_ALL=C sort | xargs cksum )
  cksum "$CLAUDE_DIR/CLAUDE.md"
  readlink "$STORE/current"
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
  local before ask; before="$(effect_fingerprint)"
  echo "unreleased" >> "$WS/home/hooks/lib.sh"
  echo "unreleased" > "$WS/home/hooks/release-marker"
  # Every explicit ask for the workspace itself is refused, naming the reason,
  # and changes nothing: a workspace flag, and a path given as the release.
  local want
  for ask in "--workspace" "--from-workspace" "--source $WS" "--dev" "--release $WS" "--release $WS/home"; do
    # shellcheck disable=SC2086  # the words of $ask are the arguments
    run bash "$WS/scripts/install.sh" --no-mcp $ask
    [ "$status" -ne 0 ] || { echo "'$ask' was not refused" >&2; return 1; }
    grep -qiE 'workspace' <<<"$output" || { echo "'$ask' was refused without naming the reason: $output" >&2; return 1; }
    # the refusal sentence itself, not the header's "workspace:" line (R3)
    case "$ask" in
      --release*) want="'${ask#--release }' names a path, not a release — a workspace is never put into effect" ;;
      *) want="install.sh: '${ask%% *}' asks for a workspace to be put into effect — refused." ;;
    esac
    grep -qF "$want" <<<"$output" || { echo "'$ask' was refused without its reason ($want): $output" >&2; return 1; }
    [ "$(effect_fingerprint)" = "$before" ] || { echo "'$ask' changed what is in effect" >&2; return 1; }
  done
  assert_release_in_effect "$REL_A"
  # A plain run is a repair of the release in effect: it succeeds, installs
  # nothing from the workspace it runs from, and says so (R8: the operator's
  # reading, 2026-11-19 — README § the modes table).
  run bash "$WS/scripts/install.sh" --no-mcp
  [ "$status" -eq 0 ]
  grep -qiE 'workspace' <<<"$output"
  grep -qxF "== Repair: release in effect $REL_A (the workspace $WS is not installed) ==" <<<"$output"
  grep -qxF "Done — release in effect: $REL_A. Verify with: bash scripts/install.sh --check" <<<"$output"
  [ "$(effect_fingerprint)" = "$before" ]
  ! grep -q '^unreleased$' "$CLAUDE_DIR/hooks/lib.sh"
  assert_release_in_effect "$REL_A"
}

# @verifies REQ-1045
@test "REQ-1045: No setting substitutes a workspace for the release" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local before; before="$(effect_fingerprint)"
  cp "$CLAUDE_DIR/settings.json" "$PARENT/settings.rolled-out.json"
  run bash "$WS/scripts/install.sh" --no-mcp --check
  [ "$status" -eq 0 ]
  # machine setting
  printf '{"harnessSource": "%s"}\n' "$WS" > "$CLAUDE_DIR/settings.json"
  run bash "$WS/scripts/install.sh" --no-mcp --check
  [ "$status" -ne 0 ]
  grep -qi 'harnessSource' <<<"$output"
  # restore the rolled-out settings, so the next part fails for its own setting
  cp "$PARENT/settings.rolled-out.json" "$CLAUDE_DIR/settings.json"
  run bash "$WS/scripts/install.sh" --no-mcp --check
  [ "$status" -eq 0 ]
  # project setting
  mkdir -p "$PARENT/project/.claude"
  printf '{"harnessSource": "%s"}\n' "$WS" > "$PARENT/project/.claude/settings.json"
  run bash -c "cd '$PARENT/project' && bash '$WS/scripts/install.sh' --no-mcp --check"
  [ "$status" -ne 0 ]
  grep -qi 'harnessSource' <<<"$output"
  grep -q "$PARENT/project/.claude/settings.json" <<<"$output"
  rm -rf "$PARENT/project"
  run bash "$WS/scripts/install.sh" --no-mcp --check
  [ "$status" -eq 0 ]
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
  # the finding itself, not the header's "workspace:" line (R4)
  grep -qF "$CLAUDE_DIR/hooks resolves into a workspace ($WS) — the harness in effect must come from the release store" <<<"$output"
}

# @verifies REQ-1045
@test "REQ-1045: An unreleased change is exercised by tests without being put into effect" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local before; before="$(effect_fingerprint)"
  printf '\nunreleased_probe() { echo workspace-code; }\n' >> "$WS/home/hooks/lib.sh"
  g -C "$WS" add -A; g -C "$WS" commit -q -m "unreleased change"
  # DEFERRED: AB#1134 (R31)
  # the change's tests run from the workspace and see the workspace's code ...
  run bash -c "source '$WS/home/hooks/lib.sh' >/dev/null 2>&1; unreleased_probe"
  [ "$status" -eq 0 ]
  [ "$output" = "workspace-code" ]
  # ... and so does the workspace's own installer, run as its tests run it, ...
  run bash "$WS/scripts/install.sh" --no-mcp
  [ "$status" -eq 0 ]
  run bash "$WS/scripts/install.sh" --no-mcp --check
  [ "$status" -eq 0 ]
  grep -q "$REL_A" <<<"$output"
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
  publish "$WS" v9.0.2
  rollout v9.0.2
  [ "$status" -eq 0 ]
  grep -q unreleased_probe "$CLAUDE_DIR/hooks/lib.sh"
  assert_release_in_effect v9.0.2
}

# --- Hardening (supporting, proves no scenario) --------------------------------

# hardening (supporting, proves no scenario): the second variable that could name a source
@test "hardening (supporting, proves no scenario): CLAUDE_HARNESS_SOURCE is refused like HARNESS_SOURCE" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local before; before="$(effect_fingerprint)"
  CLAUDE_HARNESS_SOURCE="$WS" run bash "$WS/scripts/install.sh" --no-mcp --check
  [ "$status" -ne 0 ]
  grep -q 'CLAUDE_HARNESS_SOURCE' <<<"$output"
  CLAUDE_HARNESS_SOURCE="$WS" run bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
  [ "$status" -ne 0 ]
  [ "$(effect_fingerprint)" = "$before" ]
}

# hardening (supporting, proves no scenario): a setting in the machine overlay is judged like one in the rendered settings
@test "hardening (supporting, proves no scenario): a harnessSource key in settings.machine.json is rejected" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  printf '{"harnessSource": "%s"}\n' "$WS" > "$CLAUDE_DIR/settings.machine.json"
  run bash "$WS/scripts/install.sh" --no-mcp --check
  [ "$status" -ne 0 ]
  grep -q 'harnessSource' <<<"$output"
  assert_release_in_effect "$REL_A"
}

# hardening (supporting, proves no scenario): a mixed-case spelling is the same key
@test "hardening (supporting, proves no scenario): the setting is rejected under any case and spelling" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local key
  for key in HARNESS_SOURCE harness_source HarnessSource; do
    printf '{"%s": "%s"}\n' "$key" "$WS" > "$CLAUDE_DIR/settings.machine.json"
    run bash "$WS/scripts/install.sh" --no-mcp --check
    [ "$status" -ne 0 ] || { echo "$key was not rejected" >&2; return 1; }
    grep -q "$key" <<<"$output"
  done
}

# hardening (supporting, proves no scenario): a link into a workspace is found wherever it sits in the projection
@test "hardening (supporting, proves no scenario): any projected artifact resolving into a git checkout fails the check, naming it" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rm -f "$CLAUDE_DIR/CLAUDE.md"
  ln -s "$WS/home/CLAUDE.md" "$CLAUDE_DIR/CLAUDE.md"
  run bash "$WS/scripts/install.sh" --no-mcp --check
  [ "$status" -ne 0 ]
  grep -q 'CLAUDE.md' <<<"$output"
  grep -qi 'workspace' <<<"$output"
  grep -qF "$CLAUDE_DIR/CLAUDE.md resolves into a workspace ($WS)" <<<"$output"
}

# hardening (supporting, proves no scenario): R4 — judged by where it resolves, not by its link text
@test "hardening (supporting, proves no scenario): a projected link with the expected text that resolves into a checkout fails the check" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local r="$STORE/releases/$REL_A"
  # the release is sealed read-only (SR-20): unsealed to be tampered with
  chmod u+w "$r/home"
  fixture_rm_rf "$r/home/hooks"
  ln -s "$WS/home/hooks" "$r/home/hooks"
  # ~/.claude/hooks still reads exactly as install.sh wrote it ...
  [ "$(readlink "$CLAUDE_DIR/hooks")" = "$STORE/current/home/hooks" ]
  run bash "$WS/scripts/install.sh" --no-mcp --check
  [ "$status" -ne 0 ]
  # ... and is still judged by where it resolves
  grep -qF "$CLAUDE_DIR/hooks resolves into a workspace ($WS) — the harness in effect must come from the release store" <<<"$output"
}

# hardening (supporting, proves no scenario): R14 — a source setting nested in the settings
@test "hardening (supporting, proves no scenario): a harness-source variable nested under env in a setting fails the check" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  printf '{"env": {"HARNESS_SOURCE": "%s"}}\n' "$WS" > "$CLAUDE_DIR/settings.machine.json"
  run bash "$WS/scripts/install.sh" --no-mcp --check
  [ "$status" -ne 0 ]
  grep -qF "$CLAUDE_DIR/settings.machine.json sets env.HARNESS_SOURCE — no setting can substitute a workspace" <<<"$output"
  rm "$CLAUDE_DIR/settings.machine.json"
  mkdir -p "$PARENT/project/.claude"
  printf '{"env": {"CLAUDE_HARNESS_SOURCE": "%s"}}\n' "$WS" > "$PARENT/project/.claude/settings.json"
  run bash -c "cd '$PARENT/project' && bash '$WS/scripts/install.sh' --no-mcp --check"
  [ "$status" -ne 0 ]
  grep -qF "$PARENT/project/.claude/settings.json sets env.CLAUDE_HARNESS_SOURCE" <<<"$output"
}

# hardening (supporting, proves no scenario): a rollout migrates a link that points into a clone
@test "hardening (supporting, proves no scenario): a rollout moves a link that points into a workspace onto the store" {
  mkdir -p "$CLAUDE_DIR"
  ln -s "$WS/home/hooks" "$CLAUDE_DIR/hooks"
  rollout "$REL_A"; [ "$status" -eq 0 ]
  assert_release_in_effect "$REL_A"
  run bash "$WS/scripts/install.sh" --no-mcp --check
  [ "$status" -eq 0 ]
}

# hardening (supporting, proves no scenario): a plain run needs a release to repair
@test "hardening (supporting, proves no scenario): a plain run with no release in effect installs nothing and says why" {
  run bash "$WS/scripts/install.sh" --no-mcp
  [ "$status" -ne 0 ]
  grep -q 'no release is in effect' <<<"$output"
  [ ! -e "$CLAUDE_DIR/hooks" ]
  [ ! -e "$STORE/current" ]
}
