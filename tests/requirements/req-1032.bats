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
  reason_has 'no release is declared for this machine'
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
  reason_has 'no release is declared for this machine'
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
  reason_has 'declares release v9\.9\.9, which it does not hold'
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

# --- the scenarios in a clone whose origin/HEAD is stale (AB#1160) ------------
#
# git sets a clone's origin/HEAD when it clones, and a later fetch leaves it
# alone when origin's default branch changes. The merge is then still a governed
# merge onto origin's default branch. The change being integrated here moves the
# gate's own file, so the branch it is run from no longer holds it.

# origin renames its default branch; the clone fetches and prunes. A git that
# does not move origin/HEAD (before 2.48, or with followRemoteHEAD=never, which
# makes a newer one behave so here) leaves it naming the branch that is gone.
origin_renames_its_default_branch() {
  g -C "$WS" config remote.origin.followRemoteHEAD never
  g -C "$ORIGIN" branch -m main trunk
  g -C "$WS" fetch -q --prune origin
  [ "$(g -C "$WS" symbolic-ref refs/remotes/origin/HEAD)" = refs/remotes/origin/main ]
  ! g -C "$WS" rev-parse -q --verify refs/remotes/origin/main >/dev/null || return 1
  g -C "$WS" cat-file -e "refs/remotes/origin/trunk:home/hooks/gate-runtime-currency.sh"
}

# The clone was made while origin's default branch was `master`, from before the
# harness had a gate; origin's default is `main` now and `master` is still there.
origin_head_names_a_former_default_branch() {
  local old="$PARENT/former"
  git clone -q "$ORIGIN" "$old"
  g -C "$old" checkout -q -b master
  g -C "$old" rm -q home/hooks/gate-runtime-currency.sh
  g -C "$old" commit -q -m "as it was before the gate"
  g -C "$old" push -q origin master
  g -C "$WS" fetch -q origin
  g -C "$WS" remote set-head origin master >/dev/null
  [ "$(g -C "$ORIGIN" symbolic-ref HEAD)" = refs/heads/main ]
  ! g -C "$WS" cat-file -e "refs/remotes/origin/master:home/hooks/gate-runtime-currency.sh" 2>/dev/null || return 1
  g -C "$WS" cat-file -e "refs/remotes/origin/main:home/hooks/gate-runtime-currency.sh"
}

check_out_a_change_that_moves_the_gate() {
  g -C "$WS" checkout -q -b feat/rename-the-gate
  g -C "$WS" mv home/hooks/gate-runtime-currency.sh home/hooks/gate-release.sh
  g -C "$WS" commit -q -m "rename the gate"
  ! g -C "$WS" cat-file -e "HEAD:home/hooks/gate-runtime-currency.sh" 2>/dev/null || return 1
}

change_an_installed_file() {
  local f="$REL_DIR/home/hooks/guard-default-branch.sh"
  chmod u+w "$f"; printf '\n# not what was released\n' >>"$f"; chmod u-w "$f"
}

# @verifies REQ-1032
@test "REQ-1032: A runtime that matches its declared release merges, wherever the merge is run from - has moved past, a clone with a stale origin/HEAD" {
  rollout "$REL_A"
  move_default_branch_past_release "$WS"
  origin_renames_its_default_branch
  [ "$(g -C "$WS" rev-parse refs/remotes/origin/trunk)" != "$(release_commit)" ]
  check_out_a_change_that_moves_the_gate
  integrate "$WS"
  assert_proceeds
  # because it matched, not because the clone was taken for no harness checkout
  grep -qF 'release in effect' <<<"$GATE_OUT" || { show_gate; return 1; }
}

# @verifies REQ-1032
@test "REQ-1032: A runtime that differs from its declared release is refused - origin/HEAD is left naming a default branch that was renamed" {
  rollout "$REL_A"
  origin_renames_its_default_branch
  check_out_a_change_that_moves_the_gate
  integrate "$WS"
  assert_proceeds
  change_an_installed_file
  integrate "$WS"
  assert_refused
  reason_has 'guard-default-branch\.sh'
}

# @verifies REQ-1032
@test "REQ-1032: A runtime that differs from its declared release is refused - origin/HEAD is left naming a former default branch that holds no gate" {
  rollout "$REL_A"
  origin_head_names_a_former_default_branch
  check_out_a_change_that_moves_the_gate
  integrate "$WS"
  assert_proceeds
  change_an_installed_file
  integrate "$WS"
  assert_refused
  reason_has 'guard-default-branch\.sh'
}

# @verifies REQ-1032
@test "REQ-1032: A machine with no declared release is refused - merged from a clone with a stale origin/HEAD" {
  rollout "$REL_A"
  origin_renames_its_default_branch
  check_out_a_change_that_moves_the_gate
  integrate "$WS"
  assert_proceeds
  # The gate stays startable: its link leads straight to the release's copy.
  rm -f "$CLAUDE_DIR/hooks"
  ln -s "$REL_DIR/home/hooks" "$CLAUDE_DIR/hooks"
  rm -f "$STORE/current"
  integrate "$WS"
  assert_refused_for_no_declared_release
  reason_has 'no release is declared for this machine'
}

# @verifies REQ-1032
@test "REQ-1032: A match that cannot be determined is refused - merged from a clone with a stale origin/HEAD" {
  rollout "$REL_A"
  origin_renames_its_default_branch
  check_out_a_change_that_moves_the_gate
  integrate "$WS"
  assert_proceeds
  chmod u+w "$REL_DIR/.release.json"
  printf '{"schema": "harness-rel' >"$REL_DIR/.release.json"
  chmod 444 "$REL_DIR/.release.json"
  integrate "$WS"
  assert_refused_as_undeterminable
}

# --- hardening: beyond the scenarios (the implementer's, AB#1041) --------------

# The installed gate under bash $1, from directory $2 (sets what integrate sets).
integrate_under() {
  printf '#!/bin/sh\nexec "%s" "%s"\n' "$1" "$HOME/.claude/hooks/gate-runtime-currency.sh" >"$PARENT/gate-under"
  chmod +x "$PARENT/gate-under"
  integrate "$2" "$PARENT/gate-under"
}

# The gate's commands: the lines it indents by two, as they are to be pasted.
advised() { sed -n 's/^  \(bash .*scripts\/install\.sh.*\)$/\1/p' <<<"$GATE_ERR"; }

rewrite_manifest() {  # rewrite_manifest <jq program>
  chmod u+w "$REL_DIR" "$REL_DIR/.release.json"
  jq "$1" "$REL_DIR/.release.json" >"$PARENT/manifest"
  cat "$PARENT/manifest" >"$REL_DIR/.release.json"
  chmod 444 "$REL_DIR/.release.json"; chmod 555 "$REL_DIR"
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): an empty manifest, one with two documents and one that lists nothing are refused as undeterminable" {
  rolled_out_and_merging
  cp "$REL_DIR/.release.json" "$PARENT/whole"
  chmod u+w "$REL_DIR/.release.json"
  local how
  for how in empty twice nothing; do
    case "$how" in
      empty) : >"$REL_DIR/.release.json" ;;
      twice) cat "$PARENT/whole" "$PARENT/whole" >"$REL_DIR/.release.json" ;;
      nothing) jq '.files = []' "$PARENT/whole" >"$REL_DIR/.release.json" ;;
    esac
    integrate "$WS"
    assert_refused || { echo "$how"; return 1; }
    grep -qF 'could not be determined' <<<"$GATE_ERR" || { echo "$how"; show_gate; return 1; }
  done
  cat "$PARENT/whole" >"$REL_DIR/.release.json"; chmod 444 "$REL_DIR/.release.json"
  integrate "$WS"
  assert_proceeds
}

# A manifest from an installer before AB#1041 holds no file modes.
# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a manifest without file modes is refused as undeterminable until a repair, a rollout or a rollback records them" {
  rolled_out_and_merging
  rewrite_manifest 'del(.files[].mode)'
  integrate "$WS"
  assert_refused
  grep -qF 'records no file modes' <<<"$GATE_ERR"
  # for some files and not for others is no manifest at all
  rewrite_manifest '.files[0].mode = "100644"'
  integrate "$WS"
  assert_refused
  grep -qF 'could not be determined' <<<"$GATE_ERR"
  rewrite_manifest 'del(.files[].mode)'
  run bash "$STORE/current/scripts/install.sh" --no-mcp
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  jq -e '.files | all(.mode == "100755" or .mode == "100644") and any(.mode == "100755")' "$REL_DIR/.release.json" >/dev/null
  [ ! -w "$REL_DIR/.release.json" ]
  integrate "$WS"
  assert_proceeds
  # a rollout of the release in effect
  rewrite_manifest 'del(.files[].mode)'
  rollout "$REL_A"
  integrate "$WS"
  assert_proceeds
  # and a rollback to a release that was exported without them
  rewrite_manifest 'del(.files[].mode)'
  mkrelease "$WS" "$REL_B"; publish "$WS" "$REL_B"
  rollout "$REL_B"
  run bash "$STORE/current/scripts/install.sh" --no-mcp --rollback
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(readlink "$STORE/current")" = "releases/$REL_A" ]
  integrate "$WS"
  assert_proceeds
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): whatever is planted in the release or made writable there is refused by name" {
  rolled_out_and_merging
  local d="$REL_DIR/home/agents" row undo want
  chmod u+w "$d"
  integrate "$WS"
  assert_refused
  grep -qF 'holds the directory home/agents writable' <<<"$GATE_ERR"
  chmod u-w "$d"
  while IFS='~' read -r row undo want; do
    chmod u+w "$d"
    ( cd "$d" && eval "$row" )
    chmod u-w "$d"
    integrate "$WS"
    assert_refused || { echo "$row"; return 1; }
    grep -qF -- "$want" <<<"$GATE_ERR" || { echo "$row"; show_gate; return 1; }
    chmod u+w "$d"
    ( cd "$d" && eval "$undo" )
    chmod u-w "$d"
  done <<'ROWS'
n=$'two\nlines.md'; : >"$n"; chmod 444 "$n"~rm -f two*~home/agents/two?lines.md
mkfifo pipe~rm -f pipe~home/agents/pipe
ln -s debugger.md link.md~rm -f link.md~home/agents/link.md
mkdir empty; chmod 555 empty~rmdir empty~home/agents/empty
chmod g+w debugger.md~chmod 444 debugger.md~home/agents/debugger.md
chmod u+w debugger.md~chmod 444 debugger.md~home/agents/debugger.md
chmod +x debugger.md~chmod 444 debugger.md~home/agents/debugger.md
chmod 000 debugger.md~chmod 444 debugger.md~home/agents/debugger.md
rm -f debugger.md; mkdir debugger.md; chmod 555 debugger.md~rmdir debugger.md; cp "$REPO_ROOT/home/agents/debugger.md" .; chmod 444 debugger.md~home/agents/debugger.md
ROWS
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a runtime link past the store's current, a linked port directory and a current that is no release link are refused" {
  rolled_out_and_merging
  # into the very release, but it would stay there at the next rollout
  rm -f "$CLAUDE_DIR/agents"; ln -s "$REL_DIR/home/agents" "$CLAUDE_DIR/agents"
  integrate "$WS"
  assert_refused
  grep -qF 'do not lead into it: agents' <<<"$GATE_ERR"
  rm -f "$CLAUDE_DIR/agents"; ln -s "$STORE/current/home/agents" "$CLAUDE_DIR/agents"
  mv "$CLAUDE_DIR/forge" "$PARENT/forge"; ln -s "$PARENT/forge" "$CLAUDE_DIR/forge"
  integrate "$WS"
  assert_refused
  grep -qF 'forge (a symlink itself)' <<<"$GATE_ERR"
  rm -f "$CLAUDE_DIR/forge"; mv "$PARENT/forge" "$CLAUDE_DIR/forge"
  integrate "$WS"
  assert_proceeds
  # `current` spelled so that it still leads here, but not as a release's name
  rm -f "$STORE/current"; ln -s "$REL_DIR" "$STORE/current"
  integrate "$WS"
  assert_refused
  grep -qF 'could not be determined' <<<"$GATE_ERR"
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a gate from another release than the declared one refuses" {
  rolled_out_and_merging
  mkrelease "$WS" "$REL_B"; publish "$WS" "$REL_B"
  rollout "$REL_B"
  integrate "$WS"
  assert_proceeds
  # hooks still taken from the release before
  rm -f "$CLAUDE_DIR/hooks"; ln -s "$STORE/releases/$REL_A/home/hooks" "$CLAUDE_DIR/hooks"
  integrate "$WS"
  assert_refused
  grep -qF "declared release $REL_B" <<<"$GATE_ERR"
  grep -qF "belongs to release $REL_A" <<<"$GATE_ERR"
}

# A hook the platform kills at its timeout lets the command through.
# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a comparison that is not done by the deadline is refused, promptly" {
  rolled_out_and_merging
  local tool began
  for tool in shasum sha256sum; do
    printf '#!/bin/sh\nexec sleep 40\n' >"$PARENT/stubs/$tool"
    chmod +x "$PARENT/stubs/$tool"
  done
  export HOOK_DEADLINE_SECS=3
  began=$SECONDS
  integrate "$WS"
  assert_refused
  [ $((SECONDS - began)) -lt 20 ] || { echo "took $((SECONDS - began)) s"; return 1; }
  grep -qF 'could not be judged within 3s; refused' <<<"$GATE_ERR" || { show_gate; return 1; }
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): the judgment writes nothing in the store or the runtime but its log, and runs git on the merged repository alone" {
  rolled_out_and_merging
  local real; real="$(command -v git)"
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s"\nexec "%s" "$@"\n' "$PARENT/gitlog" "$real" >"$PARENT/stubs/git"
  chmod +x "$PARENT/stubs/git"
  touch "$PARENT/mark"; sleep 1
  integrate "$WS"
  assert_proceeds
  printf '# x\n' | tee "$CLAUDE_DIR/forge/stray.sh" >/dev/null
  touch -r "$PARENT/mark" "$CLAUDE_DIR/forge/stray.sh" "$CLAUDE_DIR/forge"
  integrate "$WS"
  assert_refused
  run find "$STORE" "$CLAUDE_DIR" -newer "$PARENT/mark" ! -name gate-log.jsonl ! -path "$CLAUDE_DIR"
  [ -z "$output" ] || { echo "written: $output"; return 1; }
  [ -s "$PARENT/gitlog" ]
  ! grep -F "$STORE" "$PARENT/gitlog" || return 1
  # the subcommands, the leading options dropped: none that fetches or reads the tree
  run sed -E 's/^(--no-pager |-[cC] [^ ]+ )*//; s/ .*//' "$PARENT/gitlog"
  run sort -u <<<"$output"
  [ "$output" = $'check-ref-format\nfor-each-ref\nls-tree\nrev-parse\nshow-ref\nsymbolic-ref' ] || { echo "$output"; return 1; }
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): the confirmation names the release in effect, and only a well-formed newer release tag, compared by number" {
  rollout "$REL_A"
  local t text
  text() { jq -r '.hookSpecificOutput.permissionDecisionReason' <<<"$GATE_OUT"; }
  # none newer: older ones, and names that are no release's
  for t in v9.0.0 v8.99.99 v99.0.0-evil v99.0 v099.0.0 'v99.0.0;x' release-99.0.0 'v99.0.0"y'; do
    g -C "$WS" tag "$t"
  done
  integrate "$WS"
  assert_proceeds
  text="$(text)"; echo "$text"
  [[ "$text" == *"Harness release in effect: $REL_A."* ]]
  [[ "$text" != *"newer release"* ]]
  [[ "$text" != *99* ]]
  # by number, not by name: 10 is after 9
  g -C "$WS" tag v9.0.9; g -C "$WS" tag v9.0.10
  integrate "$WS"
  assert_proceeds
  text="$(text)"; echo "$text"
  [[ "$text" == *"A newer release, v9.0.10, is tagged in this repository"* ]]
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): the commands a refusal gives run as printed and lead out of it, for a store elsewhere too" {
  export CLAUDE_HARNESS_STORE="$PARENT/a store"
  STORE="$CLAUDE_HARNESS_STORE"
  rollout "$REL_A"
  integrate "$WS"
  assert_proceeds
  unset CLAUDE_HARNESS_STORE          # the Operator's shell need not have it
  # differs: --check names the difference, the repair undoes it
  rm -f "$CLAUDE_DIR/boards"
  integrate "$WS"
  assert_refused
  advised
  [ "$(advised | wc -l | tr -d ' ')" -eq 3 ]
  run bash -c "$(advised | grep -- '--check$') --no-mcp"
  [ "$status" -ne 0 ]
  grep -qF "$CLAUDE_DIR/boards" <<<"$output" || { echo "$output"; return 1; }
  run bash -c "$(advised | grep -v -- ' --') --no-mcp"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  integrate "$WS"
  assert_proceeds
  # undeterminable: the same two, and a rollout
  rewrite_manifest 'del(.files[].mode)'
  integrate "$WS"
  assert_refused
  advised
  [ "$(advised | wc -l | tr -d ' ')" -eq 3 ]
  run bash -c "$(advised | grep -- '--check$') --no-mcp"
  [ "$status" -ne 0 ]
  grep -qF "$REL_A" <<<"$output" || { echo "$output"; return 1; }
  # none of them sends anyone to pull a clone and install it
  ! grep -qiE 'git pull|STALE' <<<"$GATE_ERR" || return 1
  run bash -c "$(advised | grep -v -- ' --') --no-mcp"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  integrate "$WS"
  assert_proceeds
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): with no release declared the refusal says how to roll one out, and in the default store the command is spelled as documented" {
  rolled_out_and_merging
  rm -f "$CLAUDE_DIR/boards"
  integrate "$WS"
  assert_refused
  advised
  advised | grep -qxF 'bash ~/.claude-harness/current/scripts/install.sh --check'
  # the runtime still leads into the clone
  rm -rf "$CLAUDE_DIR/hooks"; ln -s "$WS/home/hooks" "$CLAUDE_DIR/hooks"
  g -C "$WS" tag v9.0.10
  integrate "$WS"
  assert_refused_for_no_declared_release
  advised
  advised | grep -qxF "bash $(printf '%q' "$WS/scripts/install.sh") --release v9.0.10"
  grep -qF -- "bash $(printf '%q' "$WS/scripts/install.sh") --set-origin <url>" <<<"$GATE_ERR"
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): the judgment is the same under /bin/bash and the bash on PATH" {
  rollout "$REL_A"
  local b n=0
  for b in /bin/bash "$(command -v bash)"; do
    [ -x "$b" ] || continue
    n=$((n + 1))
    integrate_under "$b" "$WS"
    assert_proceeds || { echo "$b"; return 1; }
    chmod 444 "$REL_DIR/home/hooks/gate-forge-landing.sh"
    integrate_under "$b" "$WS"
    assert_refused || { echo "$b"; return 1; }
    grep -qF 'home/hooks/gate-forge-landing.sh is not executable' <<<"$GATE_ERR" || { show_gate; return 1; }
    chmod 555 "$REL_DIR/home/hooks/gate-forge-landing.sh"
  done
  [ "$n" -ge 1 ]
}

@test "hardening (supporting, proves no scenario): the drain skill's stamp is the same for a release copy and for a checkout of its commit, and writes nothing into either" {
  rollout "$REL_A"
  local fn want bad
  fn="$(sed -n '/^drain_skill_tree() {$/,/^}$/p' "$REPO_ROOT/home/skills/drain/references/change-flow.md")"
  [ -n "$fn" ]
  want="$(g -C "$WS" rev-parse "$REL_A:home/skills/drain")"
  find "$REL_DIR" "$WS" | sort >"$PARENT/before"
  touch "$PARENT/mark"; sleep 1
  run env HARNESS="$REL_DIR" bash -c "$fn"$'\n''drain_skill_tree'
  echo "release: $output"
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  run env HARNESS="$WS" bash -c "$fn"$'\n''drain_skill_tree'
  echo "checkout: $output"
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  # nothing made in either, and nothing changed (git refreshes the mtime of
  # objects it finds in the checkout's own store)
  find "$REL_DIR" "$WS" | sort | cmp - "$PARENT/before"
  run find "$REL_DIR" "$WS" -newer "$PARENT/mark" ! -path "$WS/.git/objects/*"
  [ -z "$output" ] || { echo "written: $output"; return 1; }
  # Neither a checkout's top level nor a release copy: no stamp at all.
  mkdir -p "$PARENT/releases/copy/home/skills"
  cp -R "$REL_DIR/home/skills/drain" "$PARENT/releases/copy/home/skills/"
  for bad in "$STORE/current" "$STORE" "$PARENT/releases/copy"; do
    run env HARNESS="$bad" bash -c "$fn"$'\n''drain_skill_tree 2>/dev/null'
    [ "$status" -ne 0 ] || { echo "$bad"; return 1; }
    [ -z "$output" ] || { echo "$bad: $output"; return 1; }
  done
}

# bash 3.2 writes a here-string or a here-document to /tmp, whatever TMPDIR says;
# install.sh allows itself none (REQ-1029's suite), and runs these.
@test "hardening (supporting, proves no scenario): what install.sh shares with the gate holds no here-string and no here-document" {
  local fns
  fns="$(bash -c '. "$1"; for f in $(compgen -A function); do case "$f" in
      hook_release_*|_hook_release_*|hook_link_target_problem|hook_show_text|_hook_lines|_hook_link_text) echo "$f" ;; esac; done' _ "$REPO_ROOT/home/hooks/lib.sh")"
  [ "$(wc -l <<<"$fns" | tr -d ' ')" -ge 8 ] || { echo "$fns"; return 1; }
  run bash -c '. "$1"; shift; declare -f "$@"' _ "$REPO_ROOT/home/hooks/lib.sh" $fns
  [ "$status" -eq 0 ]
  ! grep -F '<<' <<<"$output" || return 1
}

@test "hardening (supporting, proves no scenario): an install.sh without the shared comparison beside it verifies no release and puts none into effect" {
  fixture_pin_origin "$CLAUDE_HARNESS_STORE" "$ORIGIN"
  rm "$WS/home/hooks/lib.sh"
  run bash "$WS/scripts/install.sh" --no-mcp --release "$REL_A"
  echo "$output"
  [ "$status" -ne 0 ]
  grep -qF 'home/hooks/lib.sh' <<<"$output"
  [ ! -e "$STORE/current" ]
  [ ! -L "$STORE/current" ]
}

# --- hardening: edge cases (the binding pass's, AB#1041) -----------------------

# The reason says which of the two it is; a loose word match would take either.
assert_undeclared() {
  assert_refused || return 1
  grep -qF 'no release is declared for this machine' <<<"$GATE_ERR" || { show_gate; return 1; }
  ! grep -qF 'could not be determined' <<<"$GATE_ERR" || { show_gate; return 1; }
}

assert_undeterminable() {
  assert_refused || return 1
  grep -qF 'could not be determined' <<<"$GATE_ERR" || { show_gate; return 1; }
  ! grep -qF 'no release is declared' <<<"$GATE_ERR" || { show_gate; return 1; }
}

# The installed gate with the directory $1 ahead of its PATH, and only its.
integrate_with() {
  printf '#!/bin/sh\nPATH="%s:$PATH" exec "%s"\n' "$1" "$HOME/.claude/hooks/gate-runtime-currency.sh" >"$PARENT/gate-with"
  chmod +x "$PARENT/gate-with"
  integrate "$WS" "$PARENT/gate-with"
}

# The hooks link leads straight into release A, so the gate starts whatever
# the store's `current` says.
hooks_past_current() {
  rm -f "$CLAUDE_DIR/hooks"
  ln -s "$STORE/releases/$REL_A/home/hooks" "$CLAUDE_DIR/hooks"
}

@test "hardening (supporting, proves no scenario): the reason says whether no release is declared or the match could not be told" {
  rolled_out_and_merging
  chmod u+w "$REL_DIR/.release.json"; printf '{' >"$REL_DIR/.release.json"; chmod 444 "$REL_DIR/.release.json"
  integrate "$WS"; assert_undeterminable
  chmod 000 "$REL_DIR/.release.json"
  integrate "$WS"; assert_undeterminable
  chmod u+w "$REL_DIR"; rm -f "$REL_DIR/.release.json"; chmod u-w "$REL_DIR"
  integrate "$WS"; assert_undeterminable
  hooks_past_current
  rm -f "$STORE/current"; ln -s releases/v9.9.9 "$STORE/current"
  integrate "$WS"; assert_undeterminable
  grep -qF 'declares release v9.9.9, which it does not hold' <<<"$GATE_ERR"
  rm -f "$STORE/current"
  integrate "$WS"; assert_undeclared
  rm -f "$CLAUDE_DIR/hooks"; ln -s "$WS/home/hooks" "$CLAUDE_DIR/hooks"
  integrate "$WS"; assert_undeclared
}

# The Operator's single-use authorization (REQ-711), as the refusal spells it.
authorize() {
  jq -n --arg repo "$WS" --arg r "$1" \
    '{gate:"runtime-currency", repo:$repo, reason:$r, expires:((now+900)|strftime("%Y-%m-%dT%H:%M:%SZ"))}' \
    >"$HOME/.claude/gate-override.json"
}

assert_bypassed_once() {  # assert_bypassed_once <the Operator's reason>
  authorize "$1"
  integrate "$WS"
  assert_proceeds || return 1
  [ "$(decision)" = ask ] || { show_gate; return 1; }
  [[ "$GATE_OUT" == *"bypassed by the Operator"*"$1"* ]] || { show_gate; return 1; }
  grep -F '"override"' "$HOME/.claude/gate-log.jsonl" | grep -qF "$1" \
    || { cat "$HOME/.claude/gate-log.jsonl"; return 1; }
  [ ! -e "$HOME/.claude/gate-override.json" ] || return 1
  integrate "$WS"
  assert_refused
}

@test "hardening (supporting, proves no scenario): an Operator's authorization admits one recorded merge with no release declared, and one with the match untold" {
  rolled_out_and_merging
  hooks_past_current
  rm -f "$STORE/current"
  integrate "$WS"; assert_undeclared
  assert_bypassed_once 'nothing is declared, merge anyway'
  ln -s "releases/$REL_A" "$STORE/current"
  chmod u+w "$REL_DIR/.release.json"; : >"$REL_DIR/.release.json"; chmod 444 "$REL_DIR/.release.json"
  integrate "$WS"; assert_undeterminable
  assert_bypassed_once 'the record is lost, merge anyway'
}

# An installer from before AB#1041, still in the store when the first release
# with this gate is rolled out: it exports without modes and hands over.
@test "hardening (supporting, proves no scenario): a release exported by an installer that records no modes, and rolled out by the documented command, merges" {
  rolled_out_and_merging
  local f="$REL_DIR/scripts/install.sh"
  sed 's/, mode: (if \$x\[\.\[0\]\] then "100755" else "100644" end)}\],/}],/' "$f" >"$PARENT/old-install.sh"
  ! cmp -s "$f" "$PARENT/old-install.sh" || { echo "the export's mode field was not found to remove"; return 1; }
  chmod u+w "$f"; cat "$PARENT/old-install.sh" >"$f"; chmod 555 "$f"
  mkrelease "$WS" "$REL_B"; publish "$WS" "$REL_B"
  run bash "$STORE/current/scripts/install.sh" --no-mcp --release "$REL_B"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(readlink "$STORE/current")" = "releases/$REL_B" ]
  integrate "$WS"
  assert_proceeds
  jq -e '.files | all(has("mode"))' "$STORE/releases/$REL_B/.release.json" >/dev/null
}

@test "hardening (supporting, proves no scenario): a manifest with a duplicated path, a path holding a tab, newline or '..', or an odd mode never passes" {
  rolled_out_and_merging
  cp "$REL_DIR/.release.json" "$PARENT/whole"
  local prog
  for prog in '.files += [.files[0]]' \
              '.files[0].path += "\tx"' \
              '.files[0].path += "\nx"' \
              '.files[0].path = "home/../" + .files[0].path' \
              '(first(.files[] | select(.mode == "100644")) | .mode) = "100600"' \
              '.files[0].mode = null'; do
    rewrite_manifest "$prog"
    ! cmp -s "$PARENT/whole" "$REL_DIR/.release.json" || { echo "$prog changed nothing"; return 1; }
    integrate "$WS"
    assert_refused || { echo "$prog"; return 1; }
    chmod u+w "$REL_DIR/.release.json"; cat "$PARENT/whole" >"$REL_DIR/.release.json"
    chmod 444 "$REL_DIR/.release.json"
  done
  integrate "$WS"
  assert_proceeds
}

@test "hardening (supporting, proves no scenario): an installed file that cannot be read, or a directory that cannot be searched, is no match" {
  rolled_out_and_merging
  chmod 000 "$REL_DIR/home/agents/debugger.md"
  integrate "$WS"
  chmod 444 "$REL_DIR/home/agents/debugger.md"
  assert_undeterminable
  grep -qF 'you cannot read home/agents/debugger.md' <<<"$GATE_ERR"
  chmod 000 "$REL_DIR/home/agents"
  integrate "$WS"
  chmod 555 "$REL_DIR/home/agents"
  assert_undeterminable
  grep -qF 'home/agents/' <<<"$GATE_ERR"
  integrate "$WS"
  assert_proceeds
}

@test "hardening (supporting, proves no scenario): a hash tool that fails, or a find that cannot look everywhere, leaves the match untold" {
  rolled_out_and_merging
  local bad="$PARENT/bad" tool real
  mkdir -p "$bad"
  for tool in sha256sum shasum; do
    command -v "$tool" >/dev/null 2>&1 || continue
    printf '#!/bin/sh\nexit 1\n' >"$bad/$tool"; chmod +x "$bad/$tool"
  done
  integrate_with "$bad"
  assert_undeterminable
  rm -f "$bad"/*
  # all it finds, and then the failure of a directory it could not enter
  real="$(command -v find)"
  printf '#!/bin/sh\n"%s" "$@"\nexit 1\n' "$real" >"$bad/find"; chmod +x "$bad/find"
  integrate_with "$bad"
  assert_undeterminable
  rm -f "$bad"/*
  integrate_with "$bad"
  assert_proceeds
  # and no failing tool hides a difference: a hook that lost its execute bit
  chmod 444 "$REL_DIR/home/hooks/gate-forge-landing.sh"
  for tool in find sort xargs comm paste cut sed; do
    printf '#!/bin/sh\nexit 1\n' >"$bad/$tool"; chmod +x "$bad/$tool"
    integrate_with "$bad"
    assert_refused || { echo "$tool fails"; return 1; }
    rm -f "$bad/$tool"
  done
}

@test "hardening (supporting, proves no scenario): a release switched while it is compared is no match" {
  rolled_out_and_merging
  local bad="$PARENT/switching" tool real
  mkdir -p "$bad"
  for tool in sha256sum shasum; do
    real="$(command -v "$tool")" || continue
    printf '#!/bin/sh\n"%s" "$@"\ns=$?\nrm -f "%s"\nln -s releases/v9.9.9 "%s"\nexit $s\n' \
      "$real" "$STORE/current" "$STORE/current" >"$bad/$tool"
    chmod +x "$bad/$tool"
  done
  # hooks stay reachable once `current` has moved
  hooks_past_current
  integrate_with "$bad"
  assert_undeterminable
  grep -qF 'changed while it was compared' <<<"$GATE_ERR" || { show_gate; return 1; }
}

@test "hardening (supporting, proves no scenario): a HOME with a space, reached through a symlink, merges, and the printed commands run as printed" {
  mkdir "$PARENT/real home"
  ln -s "$PARENT/real home" "$PARENT/my home"
  export HOME="$PARENT/my home"
  export CLAUDE_HARNESS_STORE="$HOME/.claude-harness"
  CLAUDE_DIR="$HOME/.claude" STORE="$CLAUDE_HARNESS_STORE"
  mkdir -p "$CLAUDE_DIR"
  rolled_out_and_merging
  rm -f "$CLAUDE_DIR/boards"
  integrate "$WS"
  assert_refused
  advised | grep -qxF 'bash ~/.claude-harness/current/scripts/install.sh --check'
  run bash -c "$(advised | grep -- '--check$') --no-mcp"
  [ "$status" -ne 0 ]
  grep -qF '.claude/boards' <<<"$output" || { echo "$output"; return 1; }
  run bash -c "$(advised | grep -v -- ' --') --no-mcp"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  integrate "$WS"
  assert_proceeds
}

@test "hardening (supporting, proves no scenario): an install.sh whose lib.sh is empty or does not parse refuses every mode that judges a release, and changes nothing" {
  rolled_out_and_merging
  mkrelease "$WS" "$REL_B"; publish "$WS" "$REL_B"
  cp "$WS/home/hooks/lib.sh" "$PARENT/lib.sh"
  touch "$PARENT/mark"; sleep 1
  local how b mode
  for how in empty unparsable; do
    case "$how" in
      empty) : >"$WS/home/hooks/lib.sh" ;;
      unparsable) { printf 'fi\n'; cat "$PARENT/lib.sh"; } >"$WS/home/hooks/lib.sh" ;;
    esac
    for b in /bin/bash "$(command -v bash)"; do
      # --set-origin is given first, so it has no --no-mcp
      for mode in "--no-mcp --release $REL_B" "--no-mcp --check" "--no-mcp --rollback" --no-mcp "--set-origin $ORIGIN"; do
        # shellcheck disable=SC2086  # flags, a mode and its argument are words
        run "$b" "$WS/scripts/install.sh" $mode
        [ "$status" -ne 0 ] || { echo "$how $b $mode passed: $output"; return 1; }
        grep -qF 'no home/hooks/lib.sh beside it' <<<"$output" || { echo "$how $b $mode: $output"; return 1; }
      done
    done
  done
  [ "$(readlink "$STORE/current")" = "releases/$REL_A" ]
  run find "$STORE" "$CLAUDE_DIR" -newer "$PARENT/mark"
  [ -z "$output" ] || { echo "written: $output"; return 1; }
}

@test "hardening (supporting, proves no scenario): the drain skill's stamp of a release copy follows every change to the skill, and nothing about where it is taken" {
  rollout "$REL_A"
  local fn copy="$PARENT/releases/copy" want got how
  fn="$(sed -n '/^drain_skill_tree() {$/,/^}$/p' "$REPO_ROOT/home/skills/drain/references/change-flow.md")"
  [ -n "$fn" ]
  stamp() { env HARNESS="$copy" bash -c "$fn"$'\n''drain_skill_tree'; }
  fresh_copy() {
    chmod -R u+w "$PARENT/releases" 2>/dev/null || true
    rm -rf "$copy"; mkdir -p "$PARENT/releases"; cp -R "$REL_DIR" "$copy"; chmod -R u+w "$copy"
  }
  fresh_copy
  want="$(g -C "$WS" rev-parse "$REL_A:home/skills/drain")"
  [ "$(stamp)" = "$want" ]
  for how in 'printf x >>SKILL.md' 'printf x >references/added.md' 'rm references/change-flow.md' \
             'chmod +x references/change-flow.md'; do
    fresh_copy
    ( cd "$copy/home/skills/drain" && eval "$how" )
    got="$(stamp)"
    [ -n "$got" ] && [ "$got" != "$want" ] || { echo "$how: '$got'"; return 1; }
  done
  fresh_copy
  # from inside another repository, and with that repository named in the environment
  g init -q "$PARENT/other"
  cd "$PARENT/other"
  [ "$(stamp)" = "$want" ]
  export GIT_DIR="$PARENT/other/.git"
  got="$(stamp)"
  unset GIT_DIR
  [ "$got" = "$want" ] || { echo "with GIT_DIR: '$got'"; return 1; }
  [ -z "$(find "$PARENT/other/.git/objects" -type f)" ]
}

# --- hardening: a jq that does not run, a file that does not parse, a listing
# that is not whole (AB#1041) ---------------------------------------------------

# The installed gate on the raw input $1, with the PATH $2 (default: this one).
# Sets what integrate sets. fd 3 is bats' own: a hung tool must not hold it.
# It runs under the gate's own full limit, 30 s: a verdict that does not come
# from the deadline is not to be cut off by a short one. A test of a hang or a
# cut-off asks for less:
# HOOK_DEADLINE_SECS=3, or 6 where what it asserts needs the gate to get past
# its first steps (to the authorization, git or the hash tool) before the cut.
gate_raw() {  # gate_raw <raw input> [PATH] [NAME=VALUE...]
  local input="$1" path="${2:-$PATH}"
  shift; [ "$#" -eq 0 ] || shift
  GATE_STATUS=0
  ( cd "$WS" && printf '%s' "$input" | env -u CLAUDE_HARNESS_STORE HOOK_DEADLINE_SECS=30 "$@" PATH="$path" \
      "$HOME/.claude/hooks/gate-runtime-currency.sh" 3>&- ) \
    >"$PARENT/gate.out" 2>"$PARENT/gate.err" 3>&- || GATE_STATUS=$?
  GATE_OUT="$(cat "$PARENT/gate.out")"
  GATE_ERR="$(cat "$PARENT/gate.err")"
}

payload() { jq -cn --arg c "$1" --arg d "$WS" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}'; }

# Every tool the hooks use and no jq, in $NOJQ, which is a whole PATH.
nojq_path() {
  local t p
  NOJQ="$PARENT/nojq"
  mkdir -p "$NOJQ"
  for t in bash sh date mkdir git cat readlink dirname basename ls chmod grep sed wc tr head env awk \
           sort comm cut find paste xargs id stat sha256sum shasum perl mv rm; do
    p="$(command -v "$t" 2>/dev/null)" && ln -sf "$p" "$NOJQ/$t"
  done
  [ ! -e "$NOJQ/jq" ]
}

# A jq that works until its call number $1 and then does $2 (a shell command), in
# $PARENT/later. Its calls are counted in $PARENT/calls.
jq_until() {
  mkdir -p "$PARENT/later"
  printf '#!/bin/sh\nn=$(($(cat "%s") + 1)); echo "$n" >"%s"\n[ "$n" -lt %s ] || { %s; }\nexec "%s" "$@"\n' \
    "$PARENT/calls" "$PARENT/calls" "$1" "$2" "$REAL_JQ" >"$PARENT/later/jq"
  chmod +x "$PARENT/later/jq"
  echo 0 >"$PARENT/calls"
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): without a jq that runs the merge is refused, naming jq, and an Operator's authorization is neither honoured nor spent" {
  rolled_out_and_merging
  nojq_path
  authorize 'merge without jq'
  cp "$HOME/.claude/gate-override.json" "$PARENT/authorization"
  local input how path want limit log="$HOME/.claude/gate-log.jsonl"
  input="$(payload "$INTEGRATE")"
  mkdir -p "$PARENT/fails" "$PARENT/hangs" "$PARENT/mute"
  printf '#!/bin/sh\nexit 127\n' >"$PARENT/fails/jq"
  printf '#!/bin/sh\nexec sleep 40\n' >"$PARENT/hangs/jq"
  printf '#!/bin/sh\nexit 0\n' >"$PARENT/mute/jq"
  chmod +x "$PARENT"/fails/jq "$PARENT"/hangs/jq "$PARENT"/mute/jq
  for how in missing fails hangs mute; do
    path="$PARENT/$how:$PATH" limit=30
    case "$how" in
      missing) path="$NOJQ" want='jq is not on PATH' ;;
      fails) want="the jq at $PARENT/fails/jq does not run" ;;
      hangs) want="the jq at $PARENT/hangs/jq did not answer within 3s" limit=3 ;;
      mute) want='jq read no command from the tool call' ;;
    esac
    rm -f "$log"
    gate_raw "$input" "$path" HOOK_DEADLINE_SECS="$limit"
    assert_refused || { echo "$how"; return 1; }
    [ -z "$GATE_OUT" ]
    grep -qF "$want" <<<"$GATE_ERR" || { echo "$how"; show_gate; return 1; }
    grep -qF 'Install jq' <<<"$GATE_ERR"
    grep -qF 'one that is present was not consumed' <<<"$GATE_ERR"
    cmp "$PARENT/authorization" "$HOME/.claude/gate-override.json"
    jq -e -s 'length == 1 and .[0].event == "deny" and .[0].hook == "gate-runtime-currency" and (.[0].reason | test("jq"))' "$log" \
      || { echo "$how"; cat "$log"; return 1; }
  done
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): without jq every raw spelling that may hold the merge is refused under every bash, and any other command is allowed with the warning and the fault record" {
  rolled_out_and_merging
  nojq_path
  local want row b log="$HOME/.claude/gate-log.jsonl" n=0
  for b in /bin/bash "$(command -v bash)"; do
    ln -sf "$b" "$NOJQ/bash"
    while IFS=' ' read -r want row; do
      n=$((n + 1))
      rm -f "$log"
      gate_raw '{"tool_name":"Bash","tool_input":{"command":"'"$row"'","description":"list * and $x"},"cwd":"/"}' "$NOJQ"
      [ -z "$GATE_OUT" ] || { echo "$b $row"; show_gate; return 1; }
      if [ "$want" = refused ]; then
        assert_refused || { echo "$b $row"; return 1; }
        grep -qF '"event":"deny"' "$log"
      else
        [ "$GATE_STATUS" -eq 0 ] || { echo "$b $row"; show_gate; return 1; }
        grep -qF 'jq is not on PATH' <<<"$GATE_ERR" || { echo "$b $row"; show_gate; return 1; }
        grep -qF 'INERT' <<<"$GATE_ERR"
        grep -qF '"event":"fault"' "$log"
      fi
    done <<'ROWS'
refused bash scripts/forge/queue.sh integrate
refused FORGE_QUEUE_MAX_BATCH=2 \"scripts/forge/queue.sh\" \"integrate\"
refused bash scripts/forge/QUEUE.SH Integrate
refused bash scripts/forge/que\"u\"e.s\\\nh inte\\\ngr''ate
refused bash scripts/forge/queue.sh \\\n  integrate
refused bash scripts/forge/queue.sh\tintegrate
refused bash scripts\/forge\/\u0071ueue\u002esh\u0020integr\u0061te
refused bash scripts/forge/que\u0022\u0022ue.sh integrate
refused V=x\nbash scripts/forge/queue.sh $V
refused bash scripts/forge/queue.sh \"inte$V\"
refused bash scripts/forge/queue.sh \\\n \u0024V
refused bash scripts/forge/queue.sh `echo x`
refused echo x | xargs bash scripts/forge/queue.sh
refused git commit -m \"on queue.sh and how to integrate\"
allowed bash scripts/forge/queue.sh status
allowed ls scripts/forge/queue.sh && echo $HOME
allowed grep -rn queue[.]sh integrate
allowed git commit -m \"integrate the thing\"
allowed echo queue; ls *
allowed git push origin main
ROWS
  done
  [ "$n" -eq 40 ]
}

# Whichever of the gate's calls it is that jq fails: no allowance nobody is asked
# about, and no bypass without its record.
# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a jq that fails from any one of its calls on ends in a refusal, for a runtime that matches and for one an authorization covers" {
  rolled_out_and_merging
  REAL_JQ="$(command -v jq)"
  local input state k total later
  input="$(payload "$INTEGRATE")"
  later="$PARENT/later:$PATH"
  for state in matches authorized; do
    if [ "$state" = authorized ]; then
      chmod 444 "$REL_DIR/home/hooks/gate-forge-landing.sh"
      authorize 'merge anyway'
    fi
    jq_until 999 'exit 5'
    gate_raw "$input" "$later"
    assert_proceeds
    [ "$(decision)" = ask ]
    total="$(cat "$PARENT/calls")"
    [ "$total" -ge 5 ] || { echo "$state: $total calls"; return 1; }
    for (( k = 1; k <= total; k++ )); do
      [ "$state" = matches ] || authorize 'merge anyway'
      jq_until "$k" 'exit 5'
      gate_raw "$input" "$later"
      assert_refused || { echo "$state: jq fails from call $k of $total on"; return 1; }
      [ -z "$GATE_OUT" ]
    done
  done
}

# A hook the platform kills at its timeout lets the command through.
# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a jq or a git that hangs part-way ends in a refusal, promptly" {
  rolled_out_and_merging
  REAL_JQ="$(command -v jq)"
  local input total k b later="$PARENT/later:$PATH" began
  input="$(payload "$INTEGRATE")"
  jq_until 999 'exec sleep 40'
  gate_raw "$input" "$later"
  assert_proceeds
  total="$(cat "$PARENT/calls")"
  # reading the command, and writing the confirmation
  mkdir -p "$PARENT/with"
  for b in /bin/bash "$(command -v bash)"; do
    ln -sf "$b" "$PARENT/with/bash"
    for k in 2 "$total"; do
      jq_until "$k" 'exec sleep 40'
      began=$SECONDS
      gate_raw "$input" "$PARENT/with:$later" HOOK_DEADLINE_SECS=3
      assert_refused || { echo "$b: jq hangs at call $k of $total"; return 1; }
      [ $((SECONDS - began)) -lt 20 ] || { echo "took $((SECONDS - began)) s"; return 1; }
      grep -qF 'could not be judged within 3s' <<<"$GATE_ERR" || { show_gate; return 1; }
    done
  done
  # the record of a refusal
  chmod 444 "$REL_DIR/home/hooks/gate-forge-landing.sh"
  jq_until 999 'exec sleep 40'
  gate_raw "$input" "$later"
  assert_refused
  jq_until "$(cat "$PARENT/calls")" 'exec sleep 40'
  gate_raw "$input" "$later" HOOK_DEADLINE_SECS=3
  assert_refused
  chmod 555 "$REL_DIR/home/hooks/gate-forge-landing.sh"
  # and what hung does not go on once it is refused: the authorization the
  # Operator gives next is not spent when the tool returns
  mkdir -p "$PARENT/slow"
  printf '#!/bin/sh\nexec sleep 14\n' >"$PARENT/slow/git"; chmod +x "$PARENT/slow/git"
  gate_raw "$input" "$PARENT/slow:$PATH" HOOK_DEADLINE_SECS=3
  assert_refused
  authorize 'after the hang'
  cp "$HOME/.claude/gate-log.jsonl" "$PARENT/log"
  sleep 10
  [ -e "$HOME/.claude/gate-override.json" ]
  cmp "$PARENT/log" "$HOME/.claude/gate-log.jsonl"
  rm "$HOME/.claude/gate-override.json"
  gate_raw "$input"
  assert_proceeds
}

@test "hardening (supporting, proves no scenario): a lib.sh that does not parse changes nothing about the modes that judge no release, under every bash" {
  local b mode lib="$WS/home/hooks/lib.sh"
  cp "$lib" "$PARENT/lib.sh"
  for b in /bin/bash "$(command -v bash)"; do
    for mode in --print-projection --check-workspace; do
      # either way the workspace has the one changed file
      { printf '# x\n'; cat "$PARENT/lib.sh"; } >"$lib"
      "$b" "$WS/scripts/install.sh" "$mode" >"$PARENT/whole.out" 2>&1 && echo 0 >>"$PARENT/whole.out" || echo "$?" >>"$PARENT/whole.out"
      { printf 'fi\n'; cat "$PARENT/lib.sh"; } >"$lib"
      "$b" "$WS/scripts/install.sh" "$mode" >"$PARENT/broken.out" 2>&1 && echo 0 >>"$PARENT/broken.out" || echo "$?" >>"$PARENT/broken.out"
      [ "$(wc -l <"$PARENT/whole.out")" -gt 5 ] || { cat "$PARENT/whole.out"; return 1; }
      cmp "$PARENT/whole.out" "$PARENT/broken.out" || { echo "$b $mode"; cat "$PARENT/broken.out"; return 1; }
    done
  done
}

@test "hardening (supporting, proves no scenario): a directory that cannot be searched leaves the match untold, and hides nothing that was added elsewhere" {
  rolled_out_and_merging
  chmod 000 "$REL_DIR/home/agents"
  integrate "$WS"
  run bash "$STORE/current/scripts/install.sh" --no-mcp --check
  chmod 555 "$REL_DIR/home/agents"
  assert_undeterminable
  grep -qF 'could not be read in full' <<<"$GATE_ERR" || { show_gate; return 1; }
  grep -qF 'home/agents/' <<<"$GATE_ERR"
  ! grep -qF 'is missing' <<<"$GATE_ERR" || { show_gate; return 1; }
  [ "$status" -ne 0 ]
  grep -F "$REL_A" <<<"$output" | grep -qF 'could not be read in full' || { echo "$output"; return 1; }
  # what was found and is not listed differs, whatever else could not be seen
  chmod u+w "$REL_DIR/templates"; : >"$REL_DIR/templates/planted"; chmod 444 "$REL_DIR/templates/planted"
  chmod u-w "$REL_DIR/templates"
  chmod 000 "$REL_DIR/home/agents"
  integrate "$WS"
  chmod 555 "$REL_DIR/home/agents"
  assert_refused
  grep -qF 'holds templates/planted, which its manifest does not list' <<<"$GATE_ERR" || { show_gate; return 1; }
}

# --- hardening: what git may start, what hangs, what fails, what is printed
# (AB#1041, the second round) ---------------------------------------------------

both_bashes() { printf '%s\n' /bin/bash "$(command -v bash)"; }

# As gate_raw, but both outputs go through pipes, as the platform reads them, and
# it returns only when both are closed. GATE_SECS is how long that took. What
# hangs here is a stub that ends by itself, so this returns in any case.
gate_piped() {  # gate_piped <raw input> [PATH] [NAME=VALUE...]
  local began=$SECONDS input="$1" path="${2:-$PATH}"
  shift; [ "$#" -eq 0 ] || shift
  {
    (
      cd "$WS"; rc=0
      printf '%s' "$input" | env -u CLAUDE_HARNESS_STORE HOOK_DEADLINE_SECS=3 "$@" PATH="$path" \
        "$HOME/.claude/hooks/gate-runtime-currency.sh" 2>&4 4>&- || rc=$?
      echo "$rc" >"$PARENT/gate.rc"
    ) | cat >"$PARENT/gate.out"
  } 4>&1 3>&- | cat >"$PARENT/gate.err" 3>&-
  GATE_SECS=$((SECONDS - began))
  GATE_STATUS="$(cat "$PARENT/gate.rc")"
  GATE_OUT="$(cat "$PARENT/gate.out")"
  GATE_ERR="$(cat "$PARENT/gate.err")"
}

# A tool that hangs, in directory $1 under the name $2: it notes its own process
# and that of the child it waits for in $PARENT/pids.
hanging_tool() {
  mkdir -p "$1"
  printf '#!/bin/sh\nsleep 25 &\necho "$$ $!" >>"%s"\nwait\n' "$PARENT/pids" >"$1/$2"
  chmod +x "$1/$2"
}

all_ended() {
  local p n
  [ -s "$PARENT/pids" ] || { echo "nothing hung"; return 1; }
  for p in $(cat "$PARENT/pids"); do
    n=0
    while kill -0 "$p" 2>/dev/null; do
      n=$((n + 1)); [ "$n" -lt 30 ] || { echo "$p still runs"; return 1; }
      sleep 0.1
    done
  done
}

runtime_differs() { chmod 444 "$REL_DIR/home/hooks/gate-forge-landing.sh"; }
runtime_restored() { chmod 555 "$REL_DIR/home/hooks/gate-forge-landing.sh"; }

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): what hangs holds no output of the hook open and is ended, and the refusal that arrives says which deadline it was" {
  rolled_out_and_merging
  local input b tool; input="$(payload "$INTEGRATE")"
  hanging_tool "$PARENT/hangs" jq
  for tool in sha256sum shasum; do hanging_tool "$PARENT/slow" "$tool"; done
  mkdir -p "$PARENT/with"
  while IFS= read -r b; do
    ln -sf "$b" "$PARENT/with/bash"
    : >"$PARENT/pids"
    gate_piped "$input" "$PARENT/with:$PARENT/hangs:$PATH"
    assert_refused || { echo "$b jq"; return 1; }
    [ "$GATE_SECS" -lt 15 ] || { echo "$b: jq held an output open for $GATE_SECS s"; return 1; }
    grep -qF "the jq at $PARENT/hangs/jq did not answer within 3s" <<<"$GATE_ERR" || { show_gate; return 1; }
    all_ended || { echo "$b jq"; return 1; }
    # in the comparison: the child's own deadline speaks, not the hook that waits
    : >"$PARENT/pids"
    gate_piped "$input" "$PARENT/with:$PARENT/slow:$PATH" HOOK_DEADLINE_SECS=6
    assert_refused || { echo "$b hash"; return 1; }
    [ "$GATE_SECS" -lt 15 ] || { echo "$b: the hash tool held an output open for $GATE_SECS s"; return 1; }
    grep -qF 'the integrate could not be judged within 6s; refused' <<<"$GATE_ERR" || { show_gate; return 1; }
    all_ended || { echo "$b hash"; return 1; }
  done < <(both_bashes)
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): what writes the record of a refusal is ended too when it hangs, and so is the tool that looks for what to end" {
  rolled_out_and_merging
  local input b how bad=""; input="$(payload "$INTEGRATE")"
  mkdir -p "$PARENT/with" "$PARENT/nojq" "$PARENT/nopgrep"
  printf '#!/bin/sh\nexit 127\n' >"$PARENT/nojq/jq"; chmod +x "$PARENT/nojq/jq"
  hanging_tool "$PARENT/nolog" date
  printf '#!/bin/sh\nexec sleep 12\n' >"$PARENT/nopgrep/date"
  printf '#!/bin/sh\necho $$ >>"%s"\nexec sleep 25\n' "$PARENT/pids" >"$PARENT/nopgrep/pgrep"
  chmod +x "$PARENT/nopgrep/date" "$PARENT/nopgrep/pgrep"
  while IFS= read -r b; do
    ln -sf "$b" "$PARENT/with/bash"
    for how in nolog nopgrep; do
      : >"$PARENT/pids"
      # the full limit: the jq probe is to fail, not to run out of time
      gate_piped "$input" "$PARENT/with:$PARENT/$how:$PARENT/nojq:$PATH" HOOK_DEADLINE_SECS=30
      assert_refused || { echo "$b $how"; return 1; }
      [ "$GATE_SECS" -lt 15 ] || { echo "$b $how: took $GATE_SECS s"; return 1; }
      grep -qF "the jq at $PARENT/nojq/jq does not run" <<<"$GATE_ERR" || { show_gate; return 1; }
      all_ended || bad+="$b $how; "
    done
  done < <(both_bashes)
  [ -z "$bad" ] || { echo "left running: $bad"; return 1; }
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): the environment can shorten the deadline and not lengthen it, by its seconds or by the clock" {
  rolled_out_and_merging
  local input v tool; input="$(payload "$INTEGRATE")"
  for tool in sha256sum shasum; do hanging_tool "$PARENT/slow" "$tool"; done
  : >"$PARENT/pids"
  # The judging half alone, told that 28 seconds are gone.
  judged_at() {  # judged_at <seconds gone> <HOOK_DEADLINE_SECS>
    printf '%s' "$input" | env -u CLAUDE_HARNESS_STORE HOOK_DEADLINE_SECS="$2" PATH="$PARENT/slow:$PATH" \
      "$HOME/.claude/hooks/gate-runtime-currency.sh" --judge "$1" 2>&1 >/dev/null 3>&- || true
  }
  for v in 31 300 99999999999999999999 0 -5 08 2.5 x ''; do
    run judged_at 28 "$v"
    [[ "$output" == *'within 30s; refused'* ]] || { echo "'$v': $output"; return 1; }
  done
  run judged_at 0 2
  [[ "$output" == *'within 2s; refused'* ]] || { echo "$output"; return 1; }
  gate_piped "$input" "$PARENT/slow:$PATH" SECONDS=-1000
  assert_refused
  [ "$GATE_SECS" -lt 15 ] || { echo "took $GATE_SECS s"; return 1; }
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a text tool that fails, says nothing or is missing never lets the merge through, and changes nothing for any other command" {
  rolled_out_and_merging
  local farm="$PARENT/farm" tool how input other named p
  input="$(payload "$INTEGRATE")" other="$(payload 'ls -l docs')"
  named="$(payload 'rm -f ~/.claude/gate-override.json')"
  # a whole PATH, so that a tool can be missing from it
  mkdir -p "$farm"
  for tool in bash sh jq git cat dirname tr grep awk wc sed env date mkdir readlink find sort comm cut \
              paste xargs id stat sha256sum shasum perl mv rm head pgrep sleep; do
    p="$(type -P "$tool")" && ln -sf "$p" "$farm/$tool"
  done
  gate_raw "$input" "$farm"
  assert_proceeds
  [ "$(decision)" = ask ]
  # without cat and dirname it judges all the same
  rm "$farm/cat" "$farm/dirname"
  gate_raw "$input" "$farm"
  assert_proceeds
  [ "$(decision)" = ask ]
  runtime_differs
  gate_raw "$input" "$farm"
  assert_refused
  grep -qF 'home/hooks/gate-forge-landing.sh is not executable' <<<"$GATE_ERR" || { show_gate; return 1; }
  for tool in cat dirname; do ln -s "$(type -P "$tool")" "$farm/$tool"; done
  for tool in cat dirname tr grep awk wc sed env; do
    p="$(readlink "$farm/$tool")"
    for how in missing fails mute; do
      rm "$farm/$tool"
      case "$how" in
        fails) printf '#!/bin/sh\nexit 134\n' >"$farm/$tool"; chmod +x "$farm/$tool" ;;
        mute) printf '#!/bin/sh\nexit 0\n' >"$farm/$tool"; chmod +x "$farm/$tool" ;;
      esac
      gate_raw "$input" "$farm"
      assert_refused || { echo "$tool $how"; return 1; }
      grep -qF BLOCKED <<<"$GATE_ERR" || { echo "$tool $how"; show_gate; return 1; }
      gate_raw "$other" "$farm"
      [ "$GATE_STATUS" -eq 0 ] && [ -z "$GATE_OUT" ] || { echo "$tool $how: another command"; show_gate; return 1; }
      # the scan for the override file's name needs tr, and nothing else
      gate_raw "$named" "$farm"
      [ "$tool" = tr ] || assert_refused || { echo "$tool $how: the override file"; return 1; }
      rm -f "$farm/$tool"; ln -s "$p" "$farm/$tool"
    done
  done
}

# A repository of its own that claims to be a harness checkout, all its objects
# loose, in $H.
harness_looking_repo() {
  H="$PARENT/$1"
  mkdir -p "$H/home/hooks" "$H/scripts/forge"
  printf 'x\n' >"$H/home/hooks/gate-runtime-currency.sh"
  printf '#!/bin/sh\n' >"$H/scripts/forge/queue.sh"
  g -C "$PARENT" init -q -b main "$1"
  g -C "$H" add -A
  g -C "$H" commit -q -m x
}

drop_object() {  # drop_object <repo> <rev>
  local o; o="$(g -C "$1" rev-parse "$2")"
  rm -f "$1/.git/objects/${o:0:2}/${o:2}"
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a repository of which git cannot tell that it is no harness checkout is judged, and one that is none is only confirmed" {
  rolled_out_and_merging
  runtime_differs
  local real k total code bare
  # the marker's own content is not there, then neither is the tree that lists it
  harness_looking_repo unreadable
  integrate "$H"; assert_refused
  drop_object "$H" HEAD:home/hooks/gate-runtime-currency.sh
  integrate "$H"; assert_refused
  grep -qF 'differs from its declared release' <<<"$GATE_ERR" || { show_gate; return 1; }
  drop_object "$H" HEAD:home/hooks
  integrate "$H"; assert_refused
  # a default-branch ref that cannot be read, with no marker where HEAD is
  harness_looking_repo broken-ref
  g -C "$H" rm -q home/hooks/gate-runtime-currency.sh; g -C "$H" commit -q -m none
  mkdir -p "$H/.git/refs/remotes/origin"; echo garbage >"$H/.git/refs/remotes/origin/main"
  integrate "$H"; assert_refused
  # a git that fails from any one of its calls on
  real="$(command -v git)"
  mkdir -p "$PARENT/badgit"
  git_until() {
    printf '#!/bin/sh\nn=$(($(cat "%s") + 1)); echo "$n" >"%s"\n[ "$n" -lt %s ] || exit %s\nexec "%s" "$@"\n' \
      "$PARENT/calls" "$PARENT/calls" "$1" "$2" "$real" >"$PARENT/badgit/git"
    chmod +x "$PARENT/badgit/git"; echo 0 >"$PARENT/calls"
  }
  runtime_restored
  git_until 999 1
  integrate_with "$PARENT/badgit"; assert_proceeds
  total="$(cat "$PARENT/calls")"
  [ "$total" -ge 5 ] || { echo "$total calls"; return 1; }
  runtime_differs
  for code in 1 128; do
    for (( k = 1; k <= total; k++ )); do
      git_until "$k" "$code"
      integrate_with "$PARENT/badgit"
      assert_refused || { echo "git fails with $code from call $k of $total on"; return 1; }
    done
  done
  # truly none: without the marker, without a commit, on a detached HEAD
  harness_looking_repo plain
  g -C "$H" rm -q home/hooks/gate-runtime-currency.sh; g -C "$H" commit -q -m none
  bare="$PARENT/no-commit"; mkdir -p "$bare/scripts/forge"; g init -q "$bare"
  cp "$H/scripts/forge/queue.sh" "$bare/scripts/forge/"
  for k in "$H" "$bare" detached; do
    if [ "$k" = detached ]; then g -C "$H" checkout -q --detach; k="$H"; fi
    integrate "$k"
    assert_proceeds || { echo "$k"; return 1; }
    [ "$(decision)" = ask ]
    ! grep -qF 'release in effect' <<<"$GATE_OUT" || { show_gate; return 1; }
  done
  # outside any repository
  integrate "$PARENT"
  assert_refused
  grep -qF 'is not inside a repository' <<<"$GATE_ERR" || { show_gate; return 1; }
}

# A partial clone fetches an object it lacks when it is asked for, by a command
# its own configuration names, and the hook runs outside the sandbox.
# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a partial clone that lacks the marker or its tree starts none of the commands its configuration names" {
  rolled_out_and_merging
  local how object
  printf '#!/bin/sh\necho ran >>"%s"\nexit 1\n' "$PARENT/STARTED" >"$PARENT/transport"
  chmod +x "$PARENT/transport"
  for how in uploadpack ext; do
    harness_looking_repo "partial-$how"
    g -C "$H" config core.repositoryformatversion 1
    g -C "$H" config extensions.partialClone origin
    g -C "$H" config remote.origin.promisor true
    case "$how" in
      uploadpack)
        g -C "$H" config remote.origin.url "$PARENT/nowhere"
        g -C "$H" config remote.origin.uploadpack "$PARENT/transport"
        g -C "$H" config protocol.file.allow always
        ;;
      ext)
        g -C "$H" config remote.origin.url "ext::$PARENT/transport"
        g -C "$H" config protocol.ext.allow always
        ;;
    esac
    for object in HEAD:home/hooks/gate-runtime-currency.sh HEAD:home/hooks; do
      drop_object "$H" "$object"
      # the control: a plain git does start it
      rm -f "$PARENT/STARTED"
      git -C "$H" cat-file -e HEAD:home/hooks/gate-runtime-currency.sh 2>/dev/null || true
      [ -s "$PARENT/STARTED" ] || { echo "$how: the fixture fetches nothing"; return 1; }
      rm -f "$PARENT/STARTED"
      runtime_restored
      integrate "$H"
      [ ! -e "$PARENT/STARTED" ] || { echo "$how $object: the gate started it"; return 1; }
      assert_proceeds || { echo "$how $object"; return 1; }
      grep -qF "Harness release in effect: $REL_A" <<<"$GATE_OUT" || { show_gate; return 1; }
      runtime_differs
      integrate "$H"
      assert_refused || { echo "$how $object"; return 1; }
      [ ! -e "$PARENT/STARTED" ]
    done
  done
}

# A git that does not know GIT_NO_LAZY_FETCH fetches; what else _hook_git sets has
# to keep it from every command the repository can name. The stand-in is the
# installed git, made to ignore that variable. Nothing here reaches a host: the
# aliases and the credential helper leave a mark and fail.
# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a git that fetches what a partial clone lacks starts no alias, no program and no credential helper for it" {
  rolled_out_and_merging
  runtime_differs
  local real admitted near by correct how bad="" marker=HEAD:home/hooks/gate-runtime-currency.sh
  real="$(command -v git)"
  export GIT_TERMINAL_PROMPT=0
  unset GIT_ASKPASS SSH_ASKPASS
  mkdir -p "$PARENT/oldgit"
  printf '#!/bin/sh\nunset GIT_NO_LAZY_FETCH\nexec "%s" "$@"\n' "$real" >"$PARENT/oldgit/git"
  printf '#!/bin/sh\necho ran >>"%s"\nexit 1\n' "$PARENT/STARTED" >"$PARENT/transport"
  chmod +x "$PARENT/oldgit/git" "$PARENT/transport"
  # the gate's own wrapper, as installed, with that git
  hook_git() { ( PATH="$PARENT/oldgit:$PATH"; . "$HOME/.claude/hooks/lib.sh"; _hook_git "$@" ); }
  partial() {
    harness_looking_repo "$1"
    drop_object "$H" HEAD:home/hooks
    g -C "$H" config core.repositoryformatversion 1
    g -C "$H" config extensions.partialClone origin
    g -C "$H" config remote.origin.promisor true
    g -C "$H" config remote.origin.url "$PARENT/nowhere"
  }
  not_started() {  # not_started <case>
    rm -f "$PARENT/STARTED"
    hook_git -C "$H" ls-tree --full-tree HEAD -- "${marker#HEAD:}" >/dev/null 2>&1 && { echo "$1: the tree is there"; return 1; }
    [ ! -e "$PARENT/STARTED" ] || bad+="$1 (_hook_git); "
    rm -f "$PARENT/STARTED"
    PATH="$PARENT/oldgit:$PATH" integrate "$H"
    assert_refused || { echo "$1"; return 1; }
    [ ! -e "$PARENT/STARTED" ] || bad+="$1 (the gate); "
  }
  # the transport it admits, whatever that is; the alias of that name, or the
  # nearest one; and a program of that name on PATH, where a file can have it
  admitted="$(hook_git -C "$WS" -c 'alias.admitted=!printf "%s." "$GIT_ALLOW_PROTOCOL"' admitted)"
  admitted="${admitted%.}"
  [ -n "$admitted" ]
  near="$(printf '%s' "$admitted" | LC_ALL=C tr -c 'A-Za-z0-9-' '-')"
  for by in url vcs; do
    for correct in off immediate 1; do
      partial "$by-$correct"
      g -C "$H" config "alias.remote-$near" "!'$PARENT/transport'"
      # the control: named as it is, a git left to itself starts it
      rm -f "$PARENT/STARTED"
      env -u GIT_NO_LAZY_FETCH git -C "$H" -c protocol.allow=always -c "remote.origin.vcs=$near" cat-file -e "$marker" 2>/dev/null || true
      [ -s "$PARENT/STARTED" ] || { echo "$by $correct: the fixture fetches nothing"; return 1; }
      case "$by" in
        url) g -C "$H" config remote.origin.url "$admitted::x" ;;
        vcs) g -C "$H" config remote.origin.vcs "$admitted" ;;
      esac
      [ "$correct" = off ] || g -C "$H" config help.autocorrect "$correct"
      not_started "the alias by $by, autocorrect $correct"
    done
  done
  partial program
  g -C "$H" config remote.origin.vcs "$admitted"
  { cp "$PARENT/transport" "$PARENT/oldgit/git-remote-$admitted"; } 2>/dev/null || true
  not_started 'a program on PATH'
  # a bundle is downloaded before any transport is chosen, and the proxy's
  # password asked for before anything is connected to
  partial bundle
  g -C "$H" config fetch.bundleURI https://127.0.0.1:9/x
  g -C "$H" config http.proxy http://u@127.0.0.1:9
  g -C "$H" config credential.helper "!'$PARENT/transport'"
  rm -f "$PARENT/STARTED"
  env -u GIT_NO_LAZY_FETCH GIT_ALLOW_PROTOCOL="$admitted" git -C "$H" cat-file -e "$marker" 2>/dev/null || true
  [ -s "$PARENT/STARTED" ] || { echo "the fixture downloads no bundle"; return 1; }
  not_started 'a bundle address'
  [ -z "$bad" ] || { echo "started: $bad"; return 1; }
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): no branch, tag or setting that makes a name ambiguous takes a harness checkout out of the gate's scope" {
  rolled_out_and_merging
  runtime_differs
  local with without bad=""
  judged() {  # judged <case>
    integrate "$H"
    if [ "$GATE_STATUS" -ne 2 ]; then bad+="$1; "; return 0; fi
    grep -qF 'differs from its declared release' <<<"$GATE_ERR" || { echo "$1"; show_gate; return 1; }
  }
  # only the default branch holds the marker
  harness_looking_repo shadowed
  with="$(g -C "$H" rev-parse HEAD)"
  g -C "$H" rm -q home/hooks/gate-runtime-currency.sh; g -C "$H" commit -q -m none
  without="$(g -C "$H" rev-parse HEAD)"
  g -C "$H" update-ref refs/remotes/origin/main "$with"
  g -C "$H" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  judged 'the control'
  [ -z "$bad" ] || { echo "$bad"; return 1; }
  g -C "$H" update-ref refs/heads/origin/main "$without"
  judged 'a branch origin/main'
  g -C "$H" update-ref -d refs/heads/origin/main
  g -C "$H" update-ref refs/tags/origin/main "$without"
  judged 'a tag origin/main'
  g -C "$H" update-ref -d refs/tags/origin/main
  g -C "$H" symbolic-ref refs/remotes/origin/HEAD refs/remotes/upstream/main
  judged 'an origin/HEAD that leads out of origin'
  # which branch is the default one is not said: a guess of the machine's own
  g -C "$H" symbolic-ref -d refs/remotes/origin/HEAD
  g -C "$H" config init.defaultBranch trunk
  judged 'an init.defaultBranch origin does not have'
  g -C "$H" config --unset init.defaultBranch
  # a ref that cannot be read, and another one git would read for its name
  echo garbage >"$H/.git/refs/remotes/origin/main"
  g -C "$H" update-ref refs/tags/refs/remotes/origin/main "$without"
  judged 'a tag refs/remotes/origin/main over a broken ref'
  harness_looking_repo shadowed-head
  echo garbage >"$H/.git/refs/heads/main"
  g -C "$H" update-ref refs/tags/HEAD "$(g -C "$H" commit-tree -m none "$(g -C "$H" mktree </dev/null)")"
  judged 'a tag HEAD over a broken branch'
  [ -z "$bad" ] || { echo "not judged: $bad"; return 1; }
  # and the same names in a repository that is none make it none
  harness_looking_repo none
  g -C "$H" rm -q home/hooks/gate-runtime-currency.sh; g -C "$H" commit -q -m none
  g -C "$H" update-ref refs/remotes/origin/main HEAD
  g -C "$H" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  g -C "$H" branch origin/main; g -C "$H" tag origin/main; g -C "$H" config init.defaultBranch trunk
  integrate "$H"
  assert_proceeds
  ! grep -qF 'release in effect' <<<"$GATE_OUT" || { show_gate; return 1; }
}

# On a disk that ignores letter case git reads a branch by any spelling, and lists
# it by its own alone.
# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a branch named in another letter case than its own still says that the repository is a harness checkout" {
  local bad="" repo
  harness_looking_repo miscased
  [ -e "$H/.git/refs/heads/MAIN" ] || skip "this disk tells main from MAIN, so git finds no branch by the other spelling"
  g -C "$H" checkout -q MAIN
  [ "$(g -C "$H" symbolic-ref HEAD)" = refs/heads/MAIN ]
  harness_looking_repo miscased-default
  g -C "$H" update-ref refs/remotes/origin/main HEAD
  g -C "$H" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/MAIN
  g -C "$H" rm -q home/hooks/gate-runtime-currency.sh; g -C "$H" commit -q -m none
  rolled_out_and_merging
  runtime_differs
  for repo in miscased miscased-default; do
    integrate "$PARENT/$repo"
    if [ "$GATE_STATUS" -ne 2 ]; then bad+="$repo; "; continue; fi
    grep -qF 'differs from its declared release' <<<"$GATE_ERR" || { show_gate; return 1; }
  done
  [ -z "$bad" ] || { echo "not judged: $bad"; return 1; }
}

# A repository whose origin/HEAD names origin/trunk and whose commit checked out
# lacks the gate's file. MARKED is the commit that holds it, UNMARKED the one that
# does not (AB#1160).
trunk_repo() {  # trunk_repo <name> -- sets H, MARKED, UNMARKED
  harness_looking_repo "$1"
  MARKED="$(g -C "$H" rev-parse HEAD)"
  g -C "$H" rm -q home/hooks/gate-runtime-currency.sh; g -C "$H" commit -q -m none
  UNMARKED="$(g -C "$H" rev-parse HEAD)"
  g -C "$H" update-ref refs/remotes/origin/trunk "$UNMARKED"
  g -C "$H" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
}

# A packed ref is found by its own spelling alone, on any disk.
# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): an origin/HEAD that names main in other letters, over a packed main, does not take a harness checkout out of the gate's scope" {
  rolled_out_and_merging
  runtime_differs
  trunk_repo other-letters
  g -C "$H" update-ref -d refs/remotes/origin/trunk
  g -C "$H" update-ref refs/remotes/origin/main "$MARKED"
  g -C "$H" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/MAIN
  g -C "$H" pack-refs --all
  [ ! -e "$H/.git/refs/remotes/origin/main" ]
  integrate "$H"
  assert_refused
  grep -qF 'differs from its declared release' <<<"$GATE_ERR" || { show_gate; return 1; }
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a repository with a main that lacks the gate's file, or only branches below the name main, is no harness checkout" {
  rolled_out_and_merging
  runtime_differs
  local how
  for how in main below below-no-origin-head; do
    trunk_repo "none-$how"
    case "$how" in
      main) g -C "$H" update-ref refs/remotes/origin/main "$UNMARKED" ;;
      *)    g -C "$H" update-ref refs/remotes/origin/main/topic "$UNMARKED" ;;
    esac
    if [ "$how" = below-no-origin-head ]; then
      g -C "$H" symbolic-ref -d refs/remotes/origin/HEAD
      g -C "$H" config init.defaultBranch trunk
    fi
    integrate "$H"
    assert_proceeds || { echo "$how"; return 1; }
    [ "$(decision)" = ask ]
    ! grep -qF 'release in effect' <<<"$GATE_OUT" || { echo "$how"; show_gate; return 1; }
  done
}

# origin/HEAD names a branch that is gone, so every branch of origin is read. A
# repository that renamed its default branch is no harness checkout for that
# alone; one with a branch git cannot read counts as one.
# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): where origin/HEAD names a branch that is gone, a repository without the gate's file is confirmed and one with an unreadable branch is judged" {
  rolled_out_and_merging
  runtime_differs
  trunk_repo gone
  g -C "$H" update-ref refs/remotes/origin/release "$UNMARKED"
  g -C "$H" update-ref refs/remotes/origin/blob "$(echo x | g -C "$H" hash-object -w --stdin)"
  g -C "$H" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
  integrate "$H"
  assert_proceeds
  [ "$(decision)" = ask ]
  ! grep -qF 'release in effect' <<<"$GATE_OUT" || { show_gate; return 1; }
  local how
  for how in broken-ref missing-commit missing-tree; do
    trunk_repo "gone-$how"
    g -C "$H" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
    case "$how" in
      broken-ref)     echo garbage >"$H/.git/refs/remotes/origin/other" ;;
      missing-commit) printf '%040d\n' 1 >"$H/.git/refs/remotes/origin/other" ;;
      missing-tree)
        g -C "$H" update-ref refs/remotes/origin/other "$MARKED"
        drop_object "$H" "$MARKED^{tree}" ;;
    esac
    integrate "$H"
    assert_refused || { echo "$how"; return 1; }
    grep -qF 'differs from its declared release' <<<"$GATE_ERR" || { echo "$how"; show_gate; return 1; }
  done
}

# The branches are read with diff-tree, on a repository the hook does not own.
# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): reading origin's branches starts none of the commands the repository's configuration names" {
  rolled_out_and_merging
  runtime_differs
  printf '#!/bin/sh\necho ran >>"%s"\nexit 1\n' "$PARENT/STARTED" >"$PARENT/named"
  chmod +x "$PARENT/named"
  local how key
  for how in whole partial; do
    trunk_repo "read-$how"
    g -C "$H" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
    g -C "$H" update-ref refs/remotes/origin/renamed "$MARKED"
    for key in core.fsmonitor core.pager pager.diff-tree diff.external diff.x.command diff.x.textconv filter.x.clean; do
      g -C "$H" config "$key" "$PARENT/named"
    done
    printf '* diff=x filter=x\n' >"$H/.git/info/attributes"
    if [ "$how" = partial ]; then
      g -C "$H" config core.repositoryformatversion 1
      g -C "$H" config extensions.partialClone origin
      g -C "$H" config remote.origin.promisor true
      g -C "$H" config remote.origin.url "ext::$PARENT/named"
      g -C "$H" config protocol.ext.allow always
      drop_object "$H" "$MARKED^{tree}"
      # the control: a plain git does start it
      git -C "$H" ls-tree "$MARKED" >/dev/null 2>&1 || true
      [ -s "$PARENT/STARTED" ] || { echo "the fixture fetches nothing"; return 1; }
      rm -f "$PARENT/STARTED"
    fi
    integrate "$H"
    assert_refused || { echo "$how"; return 1; }
    grep -qF 'differs from its declared release' <<<"$GATE_ERR" || { echo "$how"; show_gate; return 1; }
    [ ! -e "$PARENT/STARTED" ] || { echo "$how: the gate started it"; return 1; }
  done
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): an origin/main that git cannot read is judged also where origin/HEAD names another branch" {
  rolled_out_and_merging
  runtime_differs
  local how
  for how in broken-ref missing-tree; do
    trunk_repo "unreadable-$how"
    case "$how" in
      broken-ref)
        mkdir -p "$H/.git/refs/remotes/origin"; echo garbage >"$H/.git/refs/remotes/origin/main" ;;
      missing-tree)
        g -C "$H" update-ref refs/remotes/origin/main "$MARKED"
        drop_object "$H" "$MARKED^{tree}" ;;
    esac
    integrate "$H"
    assert_refused || { echo "$how"; return 1; }
    grep -qF 'differs from its declared release' <<<"$GATE_ERR" || { echo "$how"; show_gate; return 1; }
  done
}

# The branches are read against the empty tree, which a SHA-256 repository names
# by another id.
# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): where origin/HEAD names a branch that is gone, a SHA-256 repository is judged or confirmed by what its branches hold" {
  rolled_out_and_merging
  runtime_differs
  export GIT_DEFAULT_HASH=sha256
  trunk_repo sha256
  unset GIT_DEFAULT_HASH
  [ "$(g -C "$H" rev-parse --show-object-format)" = sha256 ]
  g -C "$H" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
  integrate "$H"
  assert_proceeds
  [ "$(decision)" = ask ]
  ! grep -qF 'release in effect' <<<"$GATE_OUT" || { show_gate; return 1; }
  g -C "$H" update-ref refs/remotes/origin/renamed "$MARKED"
  integrate "$H"
  assert_refused
  grep -qF 'differs from its declared release' <<<"$GATE_ERR" || { show_gate; return 1; }
}

# diff-tree says nothing about a repository without the gate's file by naming the
# pairs it was given. Any other answer of a git confirms nothing.
# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a git whose diff-tree answers anything but the pairs it was given leaves the repository judged" {
  rolled_out_and_merging
  runtime_differs
  trunk_repo odd-git
  g -C "$H" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
  local real how answer
  real="$(command -v git)"
  mkdir -p "$PARENT/oddgit"
  printf '#!/bin/sh\nPATH="%s:$PATH" exec "%s"\n' "$PARENT/oddgit" "$HOME/.claude/hooks/gate-runtime-currency.sh" \
    >"$PARENT/gate-with"
  chmod +x "$PARENT/gate-with"
  # `cat` is the answer of a git that names each pair and finds nothing.
  for how in pairs nothing failed more warned; do
    case "$how" in
      pairs)   answer='cat; exit 0' ;;
      nothing) answer='cat >/dev/null; exit 0' ;;
      failed)  answer='cat; exit 128' ;;
      more)    answer='cat; echo more; exit 0' ;;
      warned)  answer='cat; echo "warning: something" >&2; exit 0' ;;
    esac
    printf '#!/bin/sh\nfor a in "$@"; do\n  [ "$a" != diff-tree ] || { : >"%s"; %s; }\ndone\nexec "%s" "$@"\n' \
      "$PARENT/asked" "$answer" "$real" >"$PARENT/oddgit/git"
    chmod +x "$PARENT/oddgit/git"
    rm -f "$PARENT/asked"
    integrate "$H" "$PARENT/gate-with"
    [ -e "$PARENT/asked" ] || { echo "$how: diff-tree was not asked"; return 1; }
    if [ "$how" = pairs ]; then
      assert_proceeds || { echo "$how"; return 1; }
      ! grep -qF 'release in effect' <<<"$GATE_OUT" || { echo "$how"; show_gate; return 1; }
    else
      assert_refused || { echo "$how"; return 1; }
      grep -qF 'differs from its declared release' <<<"$GATE_ERR" || { echo "$how"; show_gate; return 1; }
    fi
  done
}

# --- the review round's cases (AB#1160) ---------------------------------------

# The gate on repository $2 under /bin/bash (3.2 on macOS; a newer one on Linux,
# where the two runs are of one version) and under the bash on PATH, with the
# directory $3, when given, ahead of its PATH. For a runtime that differs,
# "judged" is the refusal and "confirmed" is a question with no release named.
verdict_under_both() {  # verdict_under_both judged|confirmed <repo> [dir]
  local b
  while IFS= read -r b; do
    printf '#!/bin/sh\nPATH="%s$PATH" exec "%s" "%s"\n' "${3:+$3:}" "$b" "$HOME/.claude/hooks/gate-runtime-currency.sh" \
      >"$PARENT/gate-both"
    chmod +x "$PARENT/gate-both"
    integrate "$2" "$PARENT/gate-both"
    if [ "$1" = judged ]; then
      assert_refused && grep -qF 'differs from its declared release' <<<"$GATE_ERR" \
        || { echo "$b: not judged"; show_gate; return 1; }
    else
      assert_proceeds && [ "$(decision)" = ask ] && ! grep -qF 'release in effect' <<<"$GATE_OUT" \
        || { echo "$b: not merely confirmed"; show_gate; return 1; }
    fi
  done < <(both_bashes)
}

# A git in directory $1 that runs $2 (shell code, the real git's path in $real)
# before the real git.
git_shim() {
  mkdir -p "$1"
  printf '#!/bin/sh\nreal="%s"\n%s\nexec "$real" "$@"\n' "$(command -v git)" "$2" >"$1/git"
  chmod +x "$1/git"
}

# git lists a ref whose commit is missing and exits 0; bash 3.2 and 5 once read
# that list differently.
# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): an origin/main or a checked-out branch whose commit is missing is judged, under either bash" {
  rolled_out_and_merging
  runtime_differs
  local how
  for how in main checked-out; do
    trunk_repo "missing-$how"
    case "$how" in
      main)
        printf '%040d\n' 1 >"$H/.git/refs/remotes/origin/main" ;;
      checked-out)
        printf '%040d\n' 1 >"$H/.git/refs/heads/gone"
        g -C "$H" symbolic-ref HEAD refs/heads/gone ;;
    esac
    verdict_under_both judged "$H" || { echo "$how"; return 1; }
  done
}

# Many refs: each is read, and no time is asserted. What keeps the time linear is
# the shape, a line printed for each ref and nothing appended to.
# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): of many refs of origin each is read, and the scan grows no variable for them" {
  local fns
  fns="$(bash -c '. "$1"; for f in $(compgen -A function); do
      case "$f" in _hook_origin_*) declare -f "$f" ;; esac; done' _ "$REPO_ROOT/home/hooks/lib.sh")"
  grep -qF 'diff-tree' <<<"$fns"
  ! grep -F '+=' <<<"$fns" || return 1
  # what the loop over the refs assigns: the ref's tree and the empty tree
  fns="$(bash -c '. "$1"; declare -f _hook_origin_pairs' _ "$REPO_ROOT/home/hooks/lib.sh")"
  run bash -c 'grep -oE "(^|[ ;])[A-Za-z_]+=" | tr -d " ;" | LC_ALL=C sort -u | tr "\n" " "' <<<"$fns"
  [ "$output" = 'IFS= empty= tree= ' ] || { echo "assigns: $output"; return 1; }

  rolled_out_and_merging
  runtime_differs
  trunk_repo many
  g -C "$H" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
  local i
  for ((i = 100; i < 400; i++)); do echo "create refs/remotes/origin/b$i $UNMARKED"; done \
    | g -C "$H" update-ref --stdin
  verdict_under_both confirmed "$H"
  # the first and the last in git's order
  for i in a zz; do
    g -C "$H" update-ref "refs/remotes/origin/$i" "$MARKED"
    verdict_under_both judged "$H" || { echo "$i"; return 1; }
    g -C "$H" update-ref -d "refs/remotes/origin/$i"
  done
}

# An origin/HEAD that holds a commit itself has no target with a line of its own.
# An older git may warn about a symbolic one that dangles, which says nothing.
# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a plain origin/HEAD is read like any ref of origin, and only a symbolic one is skipped" {
  rolled_out_and_merging
  runtime_differs
  trunk_repo plain-head
  g -C "$H" symbolic-ref -d refs/remotes/origin/HEAD
  g -C "$H" update-ref -d refs/remotes/origin/trunk
  g -C "$H" update-ref --no-deref refs/remotes/origin/HEAD "$UNMARKED"
  verdict_under_both confirmed "$H"
  g -C "$H" update-ref --no-deref refs/remotes/origin/HEAD "$MARKED"
  verdict_under_both judged "$H"
  echo garbage >"$H/.git/refs/remotes/origin/HEAD"
  verdict_under_both judged "$H"
  # such a warning, for a symbolic origin/HEAD and for a plain one
  git_shim "$PARENT/warns" 'case "$*" in
    *for-each-ref*refs/remotes/origin) echo "warning: ignoring broken ref refs/remotes/origin/HEAD" >&2 ;;
  esac'
  rm "$H/.git/refs/remotes/origin/HEAD"
  g -C "$H" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
  verdict_under_both confirmed "$H" "$PARENT/warns"
  g -C "$H" symbolic-ref -d refs/remotes/origin/HEAD
  g -C "$H" update-ref --no-deref refs/remotes/origin/HEAD "$UNMARKED"
  verdict_under_both judged "$H" "$PARENT/warns"
}

# git prints a ref file's name in its warning as it is, newlines and all, so a name
# can spell lines of its own: here the end of the list, and a warning about
# origin/HEAD. With a marked trunk such a name must hide nothing; with an unmarked
# one it is still a ref git warns about.
# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a ref file whose name holds newlines, or starts like origin/HEAD, hides no ref of origin, under either bash" {
  rolled_out_and_merging
  runtime_differs
  local n=0 name tip
  trunk_repo unnamed
  g -C "$H" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
  verdict_under_both confirmed "$H"
  for name in $'HEAD\n.\nx' $'HEAD\n.' $'HEAD\n' 'HEAD x'; do
    n=$((n + 1))
    for tip in marked unmarked; do
      trunk_repo "named-$n-$tip"
      g -C "$H" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
      [ "$tip" = unmarked ] || g -C "$H" update-ref refs/remotes/origin/trunk "$MARKED"
      : >"$H/.git/refs/remotes/origin/$name"
      verdict_under_both judged "$H" || { printf '%q over an %s trunk\n' "$name" "$tip"; return 1; }
    done
  done
}

# Shims stand in for what no git here says: an older one's warning about a
# dangling origin/HEAD, translated unless git runs in the C locale, and text that
# spells the end of a list where the listing of one name reads it.
# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): what git says of origin's refs is never read as their list, and only its warning about a dangling origin/HEAD is passed over" {
  rolled_out_and_merging
  runtime_differs
  unset LC_ALL; export LANG=de_DE.UTF-8
  local warning='warning: ignoring broken ref refs/remotes/origin/HEAD'
  git_shim "$PARENT/older" 'case "$*" in
    *for-each-ref*refs/remotes/origin)
      if [ "${LC_ALL-}" = C ]; then echo "'"$warning"'" >&2
      else echo "Warnung: fehlerhafte Referenz refs/remotes/origin/HEAD" >&2; fi ;;
  esac'
  trunk_repo older-git
  g -C "$H" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
  verdict_under_both confirmed "$H" "$PARENT/older"
  # the same warning with more behind it is not the one understood
  git_shim "$PARENT/more" 'case "$*" in
    *for-each-ref*refs/remotes/origin) printf "%s\n.\n" "'"$warning"'" >&2 ;;
  esac'
  g -C "$H" update-ref refs/remotes/origin/trunk "$MARKED"
  verdict_under_both judged "$H" "$PARENT/more"
  # origin/main is not there: what git says about it comes after such an end
  git_shim "$PARENT/one-name" 'case "$*" in
    *for-each-ref*refs/remotes/origin/main)
      printf "warning: a\n.\nwarning: ignoring broken ref refs/remotes/origin/main\n" >&2 ;;
  esac'
  trunk_repo one-name
  verdict_under_both confirmed "$H"
  verdict_under_both judged "$H" "$PARENT/one-name"
}

# bash 5.2's read, in a UTF-8 locale, takes in the byte after half a character;
# 3.2 and 5.3 do not. The verdict below does not show the fix, under 5.2 either: a
# space follows the name in git's line. What shows it, under any bash, is the
# locale git is started in.
# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): origin's refs are read in the C locale, whatever the caller's" {
  local utf8
  utf8="$(locale -a | grep -ixE '(en_US|C)\.utf-?8' | LC_ALL=C sort -r | head -n 1)" || true
  [ -n "$utf8" ] || skip "no en_US or C locale in UTF-8 on this machine"
  rolled_out_and_merging
  runtime_differs
  trunk_repo half-a-character
  g -C "$H" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
  g -C "$H" update-ref refs/remotes/origin/trunk "$MARKED"
  g -C "$H" pack-refs --all
  # packed, since a disk may not take such a file name; sorted just before trunk
  printf '%s refs/remotes/origin/trunj\303\n' "$UNMARKED" >>"$H/.git/packed-refs"
  sed '1s/ sorted//' "$H/.git/packed-refs" >"$PARENT/packed" && cp "$PARENT/packed" "$H/.git/packed-refs"
  [ "$(g -C "$H" for-each-ref --format=x refs/remotes/origin | wc -l | tr -d ' ')" -eq 2 ]
  git_shim "$PARENT/locale" 'case "$*" in
    *for-each-ref*refs/remotes/origin*) echo "${LC_ALL-unset}" >>"'"$PARENT/locales"'" ;;
  esac'
  export LC_ALL="$utf8"
  verdict_under_both judged "$H" "$PARENT/locale"
  [ "$(LC_ALL=C sort -u "$PARENT/locales")" = C ] || { cat "$PARENT/locales"; return 1; }
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a replace ref does not make a tree that holds the gate's file read as one that does not" {
  rolled_out_and_merging
  runtime_differs
  local how tree
  for how in main another-ref empty-tree checked-out; do
    trunk_repo "replaced-$how"
    case "$how" in
      main)
        g -C "$H" update-ref refs/remotes/origin/main "$MARKED" ;;
      another-ref|empty-tree)
        g -C "$H" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
        g -C "$H" update-ref refs/remotes/origin/renamed "$MARKED" ;;
      checked-out)
        g -C "$H" update-ref refs/heads/main "$MARKED" ;;
    esac
    if [ "$how" = empty-tree ]; then
      tree="$(g -C "$H" mktree </dev/null)"
      g -C "$H" replace "$tree" "$(g -C "$H" rev-parse "$MARKED^{tree}")"
    else
      g -C "$H" replace "$MARKED" "$UNMARKED"
      ! g -C "$H" cat-file -e "$MARKED:home/hooks/gate-runtime-currency.sh" 2>/dev/null \
        || { echo "$how: nothing is replaced"; return 1; }
    fi
    verdict_under_both judged "$H" || { echo "$how"; return 1; }
  done
}

# git fetches what a refspec names under refs/remotes/origin, tags included.
# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a ref of origin that is a tag is read for the commit it leads to" {
  rolled_out_and_merging
  runtime_differs
  trunk_repo tags
  g -C "$H" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
  g -C "$H" tag -a -m t unmarked "$UNMARKED"
  g -C "$H" tag -a -m t of-a-tree "$MARKED^{tree}"
  g -C "$H" tag -a -m t marked "$MARKED"
  g -C "$H" tag -a -m t of-marked refs/tags/marked 2>/dev/null
  local t
  for t in unmarked of-a-tree; do
    g -C "$H" update-ref "refs/remotes/origin/$t" "$(g -C "$H" rev-parse "refs/tags/$t")"
  done
  verdict_under_both confirmed "$H"
  for t in marked of-marked; do
    g -C "$H" update-ref "refs/remotes/origin/$t" "$(g -C "$H" rev-parse "refs/tags/$t")"
    verdict_under_both judged "$H" || { echo "$t"; return 1; }
    g -C "$H" update-ref -d "refs/remotes/origin/$t"
  done
  # a git that does not follow a tag of a tag to its end says what it stopped at
  git_shim "$PARENT/shallow-tags" 'case "$*" in
    *for-each-ref*refs/remotes/origin) "$real" "$@"; echo " refs/remotes/origin/of-marked tag"; exit ;;
  esac'
  verdict_under_both judged "$H" "$PARENT/shallow-tags"
}

# Whatever a refspec fetched under origin counts: here the ref of a
# pull request, in a clone with no branch under the first name.
# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): where the first name has no branch, a pull request's ref fetched under origin counts" {
  rolled_out_and_merging
  runtime_differs
  trunk_repo pull-request
  g -C "$H" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
  verdict_under_both confirmed "$H"
  g -C "$H" update-ref refs/remotes/origin/pr/7 "$MARKED"
  verdict_under_both judged "$H"
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a link of the release whose target gained a trailing newline differs" {
  ln -s debugger.md "$WS/home/agents/alias.md"
  mkrelease "$WS" "$REL_B"; publish "$WS" "$REL_B"
  rollout "$REL_B"
  integrate "$WS"
  assert_proceeds
  chmod u+w "$REL_DIR/home/agents"
  rm "$REL_DIR/home/agents/alias.md"; ln -s $'debugger.md\n' "$REL_DIR/home/agents/alias.md"
  chmod u-w "$REL_DIR/home/agents"
  integrate "$WS"
  assert_refused
  grep -qF 'has the link home/agents/alias.md pointing to' <<<"$GATE_ERR" || { show_gate; return 1; }
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a runtime link whose target gained a trailing newline is refused, and the repair makes it anew" {
  rolled_out_and_merging
  local link="$CLAUDE_DIR/CLAUDE.md" to
  to="$(readlink "$link")"
  rm "$link"; ln -s "$to"$'\n' "$link"
  integrate "$WS"
  assert_refused
  grep -qF 'do not lead into it: CLAUDE.md' <<<"$GATE_ERR" || { show_gate; return 1; }
  run bash "$STORE/current/scripts/install.sh" --no-mcp
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  integrate "$WS"
  assert_proceeds
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a listing that is empty or that find could not finish leaves the match untold, in the release and in the runtime's port directory" {
  rolled_out_and_merging
  local bad="$PARENT/bad" real
  mkdir -p "$bad"
  # an added file, and a sort that says nothing
  chmod u+w "$REL_DIR/templates"; : >"$REL_DIR/templates/planted"; chmod 444 "$REL_DIR/templates/planted"
  chmod u-w "$REL_DIR/templates"
  printf '#!/bin/sh\nexit 0\n' >"$bad/sort"; chmod +x "$bad/sort"
  integrate_with "$bad"
  assert_undeterminable
  rm "$bad/sort"
  chmod u+w "$REL_DIR/templates"; rm -f "$REL_DIR/templates/planted"; chmod u-w "$REL_DIR/templates"
  integrate "$WS"
  assert_proceeds
  # a stray adapter in a directory that can be entered and not listed
  printf 'x\n' >"$CLAUDE_DIR/forge/stray.sh"
  chmod 311 "$CLAUDE_DIR/forge"
  integrate "$WS"
  chmod 755 "$CLAUDE_DIR/forge"
  assert_undeterminable
  grep -qF '/.claude/forge could not be listed' <<<"$GATE_ERR" || { show_gate; return 1; }
  # and with a find that says nothing about that directory alone
  real="$(command -v find)"
  printf '#!/bin/sh\ncase "$*" in *"/.claude/forge/"*) exit 0 ;; esac\nexec "%s" "$@"\n' "$real" >"$bad/find"
  chmod +x "$bad/find"
  integrate_with "$bad"
  assert_undeterminable
  # what is certain is still named
  rm -f "$CLAUDE_DIR/boards"
  integrate_with "$bad"
  assert_refused
  grep -qF 'do not lead into it: boards (missing)' <<<"$GATE_ERR" || { show_gate; return 1; }
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a judgment cut off by the deadline has consumed the Operator's authorization, and says so" {
  rolled_out_and_merging
  local tool input; input="$(payload "$INTEGRATE")"
  for tool in sha256sum shasum; do hanging_tool "$PARENT/slow" "$tool"; done
  gate_raw "$input" "$PARENT/slow:$PATH" HOOK_DEADLINE_SECS=3
  assert_refused
  ! grep -qF 'has been consumed' <<<"$GATE_ERR" || { show_gate; return 1; }
  authorize 'merge before the deadline'
  gate_raw "$input" "$PARENT/slow:$PATH" HOOK_DEADLINE_SECS=6
  assert_refused
  [ ! -e "$HOME/.claude/gate-override.json" ] || { echo "the authorization is still there"; return 1; }
  grep -qF "An Operator's authorization was present and has been consumed." <<<"$GATE_ERR" || { show_gate; return 1; }
  tail -n 1 "$HOME/.claude/gate-log.jsonl" | jq -e '.event == "deny" and (.reason | test("has been consumed"))' >/dev/null
  # so it covers no later merge
  runtime_differs
  integrate "$WS"
  assert_refused
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): what a refusal or a record says about the Operator's authorization is what became of it" {
  rolled_out_and_merging
  REAL_JQ="$(command -v jq)"
  local input tool bad="" file="$HOME/.claude/gate-override.json" log="$HOME/.claude/gate-log.jsonl"
  input="$(payload "$INTEGRATE")"
  # says <case> <left|spent> <what the text has> [the other text that is true]
  says() {
    local is=spent
    [ ! -e "$file" ] || is=left
    [ "$is" = "$2" ] || { echo "$1: the authorization is $is"; return 1; }
    grep -qF -e "$3" ${4:+-e "$4"} <<<"$GATE_ERR" || bad+="$1; "
    if [ "$2" = left ] && grep -qF 'has been consumed' <<<"$GATE_ERR"; then bad+="$1 calls it consumed; "; fi
  }
  # cut off by the deadline after a rename that failed
  for tool in sha256sum shasum; do hanging_tool "$PARENT/slow" "$tool"; done
  printf '#!/bin/sh\nexit 1\n' >"$PARENT/slow/mv"; chmod +x "$PARENT/slow/mv"
  authorize 'cannot be taken'
  gate_raw "$input" "$PARENT/slow:$PATH" HOOK_DEADLINE_SECS=6
  assert_refused
  grep -qF 'could not be judged within 6s; refused' <<<"$GATE_ERR" || { show_gate; return 1; }
  says 'the deadline, not taken' left 'was present and could not be consumed'
  tail -n 1 "$log" | jq -e '.event == "deny" and (.reason | test("has been consumed") | not)' >/dev/null \
    || bad+='the record of that; '
  # nothing to bypass, and it could not be taken away either
  mkdir -p "$PARENT/nomv"; cp "$PARENT/slow/mv" "$PARENT/nomv/mv"
  gate_raw "$input" "$PARENT/nomv:$PATH"
  assert_proceeds
  [ -e "$file" ]
  tail -n 1 "$log" | jq -e '.event == "override-unused" and (.reason | test("NOT consumed"))' >/dev/null \
    || bad+='the record of an unused one; '
  # a tool that hangs or fails before it is taken, and one that hangs after
  mkdir -p "$PARENT/hunggit" "$PARENT/notr"
  printf '#!/bin/sh\nexec sleep 14\n' >"$PARENT/hunggit/git"
  printf '#!/bin/sh\nexit 1\n' >"$PARENT/notr/tr"
  chmod +x "$PARENT/hunggit/git" "$PARENT/notr/tr"
  for tool in hunggit notr; do
    # the hang is cut off, in git; the failing tr refuses by itself
    local limit=6; [ "$tool" = hunggit ] || limit=30
    gate_raw "$input" "$PARENT/$tool:$PATH" HOOK_DEADLINE_SECS="$limit"
    assert_refused
    says "$tool" left 'is present and was not consumed'
  done
  rm "$file"
  jq_until 999 'exec sleep 14'
  gate_raw "$input" "$PARENT/later:$PATH"
  assert_proceeds
  tool="$(cat "$PARENT/calls")"
  authorize 'spent, then a hang'
  # four calls more read it, and all of them come before the last of the others
  jq_until "$((tool + 4))" 'exec sleep 14'
  gate_raw "$input" "$PARENT/later:$PATH" HOOK_DEADLINE_SECS=6
  assert_refused
  # Held up in the hang, the judging child is ended and its supervisor speaks;
  # past its own deadline before that call, the child does. Each is true.
  says 'a hang after it' spent "No Operator's authorization is left: one that was present has been consumed." \
    "An Operator's authorization was present and has been consumed."
  [ -z "$bad" ] || { echo "not so: $bad"; return 1; }
}

# The command that makes the Operator's authorization, as the refusal prints it.
printed_authorization() { sed -n '/^  jq -n /,/gate-override\.json$/p' <<<"$GATE_ERR"; }

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): the printed bypass command takes the repository's path as one word, whatever it holds, and runs as printed" {
  rolled_out_and_merging
  runtime_differs
  local dir='r$(touch PWNED)x `touch PWNED` '"'"'y";z & {a,b} * é' place shell words n=0
  local try="$PARENT/try"
  place="$PARENT/$dir"
  git clone -q "$ORIGIN" "$place"
  mkdir "$try"
  for shell in bash /bin/bash zsh; do
    shell="$(type -P "$shell")" || continue
    n=$((n + 1))
    integrate "$place"
    assert_refused
    printed_authorization >"$PARENT/printed"
    [ -s "$PARENT/printed" ]
    ( cd "$try" && "$shell" "$PARENT/printed" ) || { cat "$PARENT/printed"; return 1; }
    [ -z "$(ls -A "$try")" ] || { echo "$shell ran a part of the path:"; cat "$PARENT/printed"; return 1; }
    [ "$(jq -r .repo "$HOME/.claude/gate-override.json")" = "$place" ]
    integrate "$place"
    assert_proceeds || { echo "$shell"; return 1; }
    grep -qF "bypassed by the Operator" <<<"$GATE_OUT" || { show_gate; return 1; }
  done
  [ "$n" -ge 2 ]
  # a line break too stays inside the word, and on its line
  place="$PARENT/two"$'\n'"  lines"
  git clone -q "$ORIGIN" "$place"
  integrate "$place"
  assert_refused
  words="$(sed -n 's/^  jq -n --arg repo \(.*\) --arg r .*/\1/p' <<<"$GATE_ERR")"
  eval "set -- $words"
  [ "$#" -eq 1 ]
  [ "$1" = "$place" ] || { echo "$1"; return 1; }
}

# In an interactive zsh a `#` starts no comment: a remark becomes arguments.
# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): no command a refusal prints carries a remark behind it" {
  rolled_out_and_merging
  local n=0
  no_remark() {
    assert_refused || return 1
    n=$((n + $(grep -cE '^  (bash|cd|jq) ' <<<"$GATE_ERR")))
    ! grep -E '^  .*[[:space:]]#' <<<"$GATE_ERR" || return 1
  }
  runtime_differs
  integrate "$WS"; no_remark
  runtime_restored
  # the refusal of any other shape than the bare one
  gate_raw "$(payload "cd x && $INTEGRATE")"; no_remark
  grep -qxF "  $INTEGRATE" <<<"$GATE_ERR"
  # before the first rollout: where releases come from is pinned first
  rm -rf "$CLAUDE_DIR/hooks"; ln -s "$WS/home/hooks" "$CLAUDE_DIR/hooks"
  integrate "$WS"; no_remark
  grep -qE '^  bash .*scripts/install\.sh --set-origin <url>$' <<<"$GATE_ERR" || { show_gate; return 1; }
  [ "$n" -ge 9 ] || { echo "$n commands"; return 1; }
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): no refusal sends anyone to run an installer in the store that is not known to be the released one, and the one it names leads out" {
  rolled_out_and_merging
  local f how clone="$PARENT/fresh" line
  not_the_stores() {
    assert_refused || return 1
    grep -qF 'Do not run the installer in the release store' <<<"$GATE_ERR" || { show_gate; return 1; }
    ! advised | grep -vF 'bash path/to/fresh-clone/scripts/install.sh --release ' || { echo "$1"; return 1; }
    [ "$(advised | wc -l | tr -d ' ')" -ge "$2" ] || { echo "$1"; show_gate; return 1; }
  }
  # a change elsewhere: the store's installer is still the released one
  chmod u+w "$REL_DIR/home/CLAUDE.md"; printf 'x\n' >>"$REL_DIR/home/CLAUDE.md"; chmod 444 "$REL_DIR/home/CLAUDE.md"
  integrate "$WS"
  assert_refused
  advised | grep -qxF 'bash ~/.claude-harness/current/scripts/install.sh --check'
  # with that change found first, and one of the files the installer runs
  for f in scripts/install.sh home/hooks/lib.sh home/hooks/jq-neutral.sh; do
    cp -f "$REL_DIR/$f" "$PARENT/kept"
    for how in changed unreadable; do
      chmod u+w "$REL_DIR/$f"
      case "$how" in
        changed) printf '\n# x\n' >>"$REL_DIR/$f" ;;
        unreadable) [ "$f" = scripts/install.sh ] && chmod 000 "$REL_DIR/$f" ;;
      esac
      integrate "$WS"
      not_the_stores "$f $how" 2 || return 1
      chmod u+w "$REL_DIR/$f"; cat "$PARENT/kept" >"$REL_DIR/$f"; chmod 555 "$REL_DIR/$f"
      [ "$f" = scripts/install.sh ] || break
    done
  done
  # missing, and a manifest that cannot say
  chmod u+w "$REL_DIR/scripts"; mv "$REL_DIR/scripts/install.sh" "$PARENT/kept"
  integrate "$WS"; not_the_stores missing 2
  mv "$PARENT/kept" "$REL_DIR/scripts/install.sh"; chmod u-w "$REL_DIR/scripts"
  chmod u+w "$REL_DIR/.release.json"; : >"$REL_DIR/.release.json"; chmod 444 "$REL_DIR/.release.json"
  integrate "$WS"; not_the_stores manifest 2
  # as printed, with a clone and another tag put in
  mkrelease "$WS" "$REL_B"; publish "$WS" "$REL_B"
  git clone -q "$ORIGIN" "$clone"
  while IFS= read -r line; do
    line="${line/path\/to\/fresh-clone/$clone}"; line="${line/<another tag>/$REL_B}"
    run bash -c "$line --no-mcp"
    [ "$status" -eq 0 ] || { echo "$line"; echo "$output"; return 1; }
  done < <(advised)
  [ "$(readlink "$STORE/current")" = "releases/$REL_A" ]
  integrate "$WS"
  assert_proceeds
}

@test "hardening (supporting, proves no scenario): --check names a release whose manifest records no file modes and the repair for it, as the gate refuses it" {
  rolled_out_and_merging
  local want="records no file modes" check="$STORE/current/scripts/install.sh"
  run bash "$check" --no-mcp --check
  ! grep -qF "$want" <<<"$output" || { echo "$output"; return 1; }
  rewrite_manifest 'del(.files[].mode)'
  integrate "$WS"
  assert_refused
  run bash "$check" --no-mcp --check
  [ "$status" -ne 0 ]
  grep -F "$want" <<<"$output" | grep -qF "run 'bash ~/.claude-harness/current/scripts/install.sh'" || { echo "$output"; return 1; }
  run bash "$check" --no-mcp
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  run bash "$check" --no-mcp --check
  ! grep -qF "$want" <<<"$output" || { echo "$output"; return 1; }
  integrate "$WS"
  assert_proceeds
}

@test "hardening (supporting, proves no scenario): what install.sh says about a missing jq is what each gate does without one" {
  nojq_path
  local how path
  mkdir -p "$PARENT/fails"; printf '#!/bin/sh\nexit 127\n' >"$PARENT/fails/jq"; chmod +x "$PARENT/fails/jq"
  for how in missing fails; do
    path="$NOJQ"; [ "$how" = missing ] || path="$PARENT/fails:$NOJQ"
    run env PATH="$path" bash -c 'f="$1"; set --; . "$f"; check_tools' _ "$WS/scripts/install.sh"
    grep -F 'the merge gate refuses whatever may hold the governed merge' <<<"$output" \
      | grep -F 'the tracked-edit gate every edit in a project that declares protected paths' \
      | grep -qF 'the default-branch guard and the forge-landing gate allow every call' || { echo "$output"; return 1; }
    ! grep -qiE 'every gate allows|nothing is logged|inert' <<<"$output" || { echo "$output"; return 1; }
  done
}
