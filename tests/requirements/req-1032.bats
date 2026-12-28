#!/usr/bin/env bats
# REQ-1032 -- a governed merge is refused while the installed runtime differs
# from its declared release.
#
# Written in the spec pass (REQ-995) from the Requirement alone.
#
# Screenplay vocabulary (from the Requirement): actors are the Operator and the
# Drain; the task is "integrate a change"; the questions are whether the merge
# proceeds and the reason given. Interface, all of it the system as installed:
#   the Operator rolls out   bash <workspace>/scripts/install.sh --no-mcp --release <tag>
#   the Operator publishes   a v* tag in the workspace, pushed to origin
#   the Drain integrates     the merge gate as it is installed, a PreToolUse
#                            payload on stdin, from the session's directory
# "The merge shall proceed" means the gate does not refuse; asking the Operator
# to confirm counts as proceeding.
#
# Every refusal first shows the same command from the same directory proceeding
# against the untouched installation, so the refusal is this judgment's and not
# the command's shape or a fixture's missing file.
#
# Throwaway HOME, store, origin and clones; the real runtime is never touched.

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd -P)"
load '../lib/fixture-repo'

REL_A=v9.0.1
REL_B=v9.0.2
INTEGRATE="bash scripts/forge/queue.sh integrate"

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

# The Operator publishes: the tag and the default branch's new tip reach origin.
publish() {
  local dir="$1" tag="$2"
  g -C "$dir" push -q origin "HEAD:refs/heads/main" "refs/tags/$tag"
}

setup_file() {
  # The files under test come from the working tree, so an uncommitted gate or
  # installer is the one the fixture releases.
  local overlay=(scripts/install.sh home/settings.base.json) f
  for f in "$REPO_ROOT"/home/hooks/*; do overlay+=("home/hooks/${f##*/}"); done
  fixture_repo_build_template "$REPO_ROOT" "$BATS_FILE_TMPDIR/template" "${overlay[@]}"
  g -C "$BATS_FILE_TMPDIR/template" checkout -q -B main
  g -C "$BATS_FILE_TMPDIR/template" add -A
  g -C "$BATS_FILE_TMPDIR/template" commit -q --allow-empty -m "fixture base"
  mkrelease "$BATS_FILE_TMPDIR/template" "$REL_A"
}

setup() {
  PARENT="$BATS_TEST_TMPDIR/p"; mkdir -p "$PARENT"; PARENT="$(cd -P "$PARENT" && pwd)"
  export HOME="$BATS_TEST_TMPDIR/home"; mkdir -p "$HOME"; HOME="$(cd -P "$HOME" && pwd)"
  fixture_installer_env
  unset CLAUDE_GATE_OVERRIDE CLAUDE_CONFIG_DIR CLAUDE_SESSION_ID RUNNER_ID
  export GIT_CONFIG_GLOBAL="$HOME/absent.gitconfig" GIT_CONFIG_NOSYSTEM=1
  # Nothing here may reach a host or start a real tool.
  local stub
  mkdir -p "$PARENT/stubs"
  for stub in claude ssh brew npm npx gh az; do
    printf '#!/bin/sh\nexit 97\n' >"$PARENT/stubs/$stub"
    chmod +x "$PARENT/stubs/$stub"
  done
  export PATH="$PARENT/stubs:$PATH"
  CLAUDE_DIR="$HOME/.claude"
  STORE="$HOME/.claude-harness"
  mkdir -p "$CLAUDE_DIR"
  cd "$PARENT"
  # The primary workspace and its origin; origin's default branch is main.
  WS="$PARENT/ws"
  fixture_repo_copy "$BATS_FILE_TMPDIR/template" "$WS"
  ORIGIN="$PARENT/origin.git"
  git clone -q --bare "$BATS_FILE_TMPDIR/template" "$ORIGIN"
  g -C "$WS" remote set-url origin "$ORIGIN"
  g -C "$WS" fetch -q --prune origin
  g -C "$WS" remote set-head origin main >/dev/null
}

# A rollout seals the release read-only; make it removable again.
teardown() { chmod -R u+w "$BATS_TEST_TMPDIR" 2>/dev/null || true; }

# --- the Operator ------------------------------------------------------------

rollout() {
  fixture_pin_origin "$CLAUDE_HARNESS_STORE" "$ORIGIN"
  bash "$WS/scripts/install.sh" --no-mcp --release "$1" >"$PARENT/rollout.out" 2>&1 \
    || { cat "$PARENT/rollout.out"; return 1; }
  [ "$(readlink "$STORE/current")" = "releases/$1" ]
  REL_DIR="$STORE/releases/$1"
}

# --- the Drain ---------------------------------------------------------------

# Integrate from directory $1 through gate $2 (default: the installed one),
# started as the platform starts it. Sets GATE_STATUS, GATE_OUT, GATE_ERR.
integrate() {
  local cwd="$1" hook="${2:-$HOME/.claude/hooks/gate-runtime-currency.sh}" payload
  payload="$(jq -cn --arg c "$INTEGRATE" --arg d "$cwd" \
    '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c},cwd:$d}')"
  GATE_STATUS=0
  ( cd "$cwd" && printf '%s' "$payload" | env -u CLAUDE_HARNESS_STORE "$hook" ) \
    >"$PARENT/gate.out" 2>"$PARENT/gate.err" || GATE_STATUS=$?
  GATE_OUT="$(cat "$PARENT/gate.out")"
  GATE_ERR="$(cat "$PARENT/gate.err")"
}

decision() { jq -r '.hookSpecificOutput.permissionDecision // empty' <<<"$GATE_OUT" 2>/dev/null; }

show_gate() {  # the verdict and the head of the reason
  printf 'gate exit %s\nstdout: %s\nstderr: %s\n' "$GATE_STATUS" "$GATE_OUT" "$(head -n 3 <<<"$GATE_ERR" | cut -c1-500)"
}

assert_proceeds() {
  if [ "$GATE_STATUS" -ne 0 ] || [ "$(decision)" = deny ]; then
    echo "the merge did not proceed"; show_gate; return 1
  fi
}

assert_refused() {
  if [ "$GATE_STATUS" -ne 2 ] && [ "$(decision)" != deny ]; then
    echo "the merge was not refused"; show_gate; return 1
  fi
}

reason() {
  printf '%s\n' "$GATE_ERR"
  jq -r '.hookSpecificOutput.permissionDecisionReason // empty' <<<"$GATE_OUT" 2>/dev/null || true
}

# The reason's words, without the paths it quotes (a store path spells
# "releases" whatever the reason is).
reason_words() { reason | sed 's#[^[:space:]]*/[^[:space:]]*##g'; }

reason_has() {  # reason_has <grep -E pattern> [words]
  local text
  if [ "${2:-}" = words ]; then text="$(reason_words)"; else text="$(reason)"; fi
  grep -qiE -- "$1" <<<"$text" || { echo "the reason does not match '$1'"; show_gate; return 1; }
}

# --- the default branch and the places a merge is run from --------------------

# Another change lands on the default branch, in content the runtime is made
# from; the repository merged from has fetched it.
move_default_branch_past_release() {  # <repo the merge is run from>
  local pusher="$PARENT/pusher"
  git clone -q "$ORIGIN" "$pusher"
  printf '\nlanded after the release\n' >>"$pusher/home/agents/implementer.md"
  g -C "$pusher" commit -q -am "land after the release"
  g -C "$pusher" push -q origin HEAD:refs/heads/main
  g -C "$1" fetch -q origin
}

default_branch_commit() { g -C "$1" rev-parse refs/remotes/origin/main; }
release_commit() { g -C "$WS" rev-parse "$REL_A^{commit}"; }

second_workspace() {
  git clone -q "$ORIGIN" "$PARENT/second"
  printf '%s' "$PARENT/second"
}

isolated_worktree() {
  g -C "$WS" worktree add -q -b feat/the-change "$PARENT/wt" >/dev/null
  printf '%s' "$PARENT/wt"
}

# --- Scenario Outline: a matching runtime merges, wherever it is run from ----

# @verifies REQ-1032
@test "REQ-1032: A runtime that matches its declared release merges, wherever the merge is run from - is at, the primary workspace" {
  rollout "$REL_A"
  [ "$(default_branch_commit "$WS")" = "$(release_commit)" ]
  integrate "$WS"
  assert_proceeds
}

# @verifies REQ-1032
@test "REQ-1032: A runtime that matches its declared release merges, wherever the merge is run from - has moved past, the primary workspace" {
  rollout "$REL_A"
  move_default_branch_past_release "$WS"
  [ "$(default_branch_commit "$WS")" != "$(release_commit)" ]
  integrate "$WS"
  assert_proceeds
}

# @verifies REQ-1032
@test "REQ-1032: A runtime that matches its declared release merges, wherever the merge is run from - has moved past, a second workspace" {
  rollout "$REL_A"
  local place; place="$(second_workspace)"
  move_default_branch_past_release "$place"
  [ "$(default_branch_commit "$place")" != "$(release_commit)" ]
  integrate "$place"
  assert_proceeds
}

# @verifies REQ-1032
@test "REQ-1032: A runtime that matches its declared release merges, wherever the merge is run from - has moved past, an isolated worktree" {
  rollout "$REL_A"
  local place; place="$(isolated_worktree)"
  move_default_branch_past_release "$place"
  [ "$(default_branch_commit "$place")" != "$(release_commit)" ]
  integrate "$place"
  assert_proceeds
}

# --- Scenario: a runtime that differs from its declared release is refused ----

# The untouched installation merges; what follows is then this judgment's.
rolled_out_and_merging() {
  rollout "$REL_A"
  integrate "$WS"
  assert_proceeds
}

# @verifies REQ-1032
@test "REQ-1032: A runtime that differs from its declared release is refused - an installed file's bytes changed" {
  rolled_out_and_merging
  local f="$REL_DIR/home/hooks/guard-default-branch.sh"
  chmod u+w "$f"; printf '\n# not what was released\n' >>"$f"; chmod u-w "$f"
  integrate "$WS"
  assert_refused
  reason_has 'guard-default-branch\.sh'
}

# @verifies REQ-1032
@test "REQ-1032: A runtime that differs from its declared release is refused - an installed file is missing" {
  rolled_out_and_merging
  chmod u+w "$REL_DIR/home/agents"
  rm -f "$REL_DIR/home/agents/debugger.md"
  chmod u-w "$REL_DIR/home/agents"
  integrate "$WS"
  assert_refused
  reason_has 'debugger\.md'
}

# @verifies REQ-1032
@test "REQ-1032: A runtime that differs from its declared release is refused - a file the release does not hold was added" {
  rolled_out_and_merging
  chmod u+w "$REL_DIR/home/agents"
  printf 'planted\n' >"$REL_DIR/home/agents/planted-agent.md"
  chmod 444 "$REL_DIR/home/agents/planted-agent.md"
  chmod u-w "$REL_DIR/home/agents"
  integrate "$WS"
  assert_refused
  reason_has 'planted-agent\.md'
}

# @verifies REQ-1032
@test "REQ-1032: A runtime that differs from its declared release is refused - an installed hook lost its execute mode" {
  rolled_out_and_merging
  chmod 444 "$REL_DIR/home/hooks/gate-forge-landing.sh"
  integrate "$WS"
  assert_refused
  reason_has 'gate-forge-landing\.sh'
}

# @verifies REQ-1032
@test "REQ-1032: A runtime that differs from its declared release is refused - a link in the runtime leads somewhere else" {
  rolled_out_and_merging
  # the same bytes, but not the release's
  mkdir -p "$PARENT/elsewhere"
  cp -R "$REL_DIR/templates" "$PARENT/elsewhere/copy"
  rm -f "$CLAUDE_DIR/templates"
  ln -s "$PARENT/elsewhere/copy" "$CLAUDE_DIR/templates"
  integrate "$WS"
  assert_refused
  reason_has '(^|[^[:alnum:]_])templates([^[:alnum:]_]|$)'
}

# @verifies REQ-1032
@test "REQ-1032: A runtime that differs from its declared release is refused - a link in the runtime is missing" {
  rolled_out_and_merging
  [ -L "$CLAUDE_DIR/boards" ]
  rm -f "$CLAUDE_DIR/boards"
  integrate "$WS"
  assert_refused
  reason_has '(^|[^[:alnum:]_])boards([^[:alnum:]_]|$)'
}

# --- Scenario: a machine with no declared release is refused ------------------

assert_refused_for_no_declared_release() {
  assert_refused
  reason_has 'release' words
  reason_has '(^|[^[:alpha:]])(no|not|none|missing|without|undeclared)([^[:alpha:]]|$)' words
}

# @verifies REQ-1032
@test "REQ-1032: A machine with no declared release is refused - the runtime is projected from a checkout and nothing was ever rolled out" {
  # The pre-release layout: the runtime's links lead into the workspace, which
  # is clean and at the default branch. install.sh is sourced for its
  # projection step alone; no run of it lays this layout down any more.
  mkdir -p "$PARENT/run-work"
  ( cd / && bash -c 'f="$1" w="$2"; set --; . "$f"; RUN_WORK="$w"; project_tree' _ \
      "$WS/scripts/install.sh" "$PARENT/run-work" ) >"$PARENT/project.out" 2>&1 \
    || { cat "$PARENT/project.out"; return 1; }
  [ "$(readlink "$CLAUDE_DIR/hooks")" = "$WS/home/hooks" ]
  [ ! -e "$STORE/current" ]
  integrate "$WS"
  assert_refused_for_no_declared_release
}

# @verifies REQ-1032
@test "REQ-1032: A machine with no declared release is refused - the store no longer declares one" {
  rolled_out_and_merging
  # The gate stays startable: its link leads straight to the release's copy.
  rm -f "$CLAUDE_DIR/hooks"
  ln -s "$REL_DIR/home/hooks" "$CLAUDE_DIR/hooks"
  rm -f "$STORE/current"
  integrate "$WS"
  assert_refused_for_no_declared_release
}

# --- Scenario: a match that cannot be determined is refused -------------------

assert_refused_as_undeterminable() {
  assert_refused
  reason_has 'release|manifest' words
  reason_has 'could not|cannot|can.t|unable|unreadable|not readable|damaged|invalid|malformed|not valid|no manifest|not a (directory|release)' words
}

# @verifies REQ-1032
@test "REQ-1032: A match that cannot be determined is refused - the record of the release is damaged" {
  rolled_out_and_merging
  chmod u+w "$REL_DIR/.release.json"
  printf '{"schema": "harness-rel' >"$REL_DIR/.release.json"
  chmod 444 "$REL_DIR/.release.json"
  integrate "$WS"
  assert_refused_as_undeterminable
}

# @verifies REQ-1032
@test "REQ-1032: A match that cannot be determined is refused - the record of the release cannot be read" {
  rolled_out_and_merging
  chmod 000 "$REL_DIR/.release.json"
  [ ! -r "$REL_DIR/.release.json" ]
  integrate "$WS"
  assert_refused_as_undeterminable
}

# @verifies REQ-1032
@test "REQ-1032: A match that cannot be determined is refused - the store holds the release without its record" {
  rolled_out_and_merging
  chmod u+w "$REL_DIR"
  rm -f "$REL_DIR/.release.json"
  chmod u-w "$REL_DIR"
  integrate "$WS"
  assert_refused_as_undeterminable
}

# @verifies REQ-1032
@test "REQ-1032: A match that cannot be determined is refused - the store declares a release it does not hold" {
  rolled_out_and_merging
  rm -f "$CLAUDE_DIR/hooks"
  ln -s "$REL_DIR/home/hooks" "$CLAUDE_DIR/hooks"
  rm -f "$STORE/current"
  ln -s releases/v9.9.9 "$STORE/current"
  integrate "$WS"
  assert_refused
  reason_has 'release' words
}

# --- Scenario: a newer published release does not refuse the merge ------------

# @verifies REQ-1032
@test "REQ-1032: A newer published release does not refuse the merge" {
  rollout "$REL_A"
  mkrelease "$WS" "$REL_B"
  publish "$WS" "$REL_B"
  g -C "$WS" fetch -q origin
  [ "$(readlink "$STORE/current")" = "releases/$REL_A" ]
  integrate "$WS"
  assert_proceeds
  # On exit 0 the Operator is shown what is on stdout, not stderr.
  grep -qF "$REL_B" <<<"$GATE_OUT" || { echo "$REL_B is not announced"; show_gate; return 1; }
}
