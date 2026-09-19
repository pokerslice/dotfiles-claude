#!/usr/bin/env bats
# @verifies REQ-478
# @verifies REQ-479
# @verifies REQ-480
#
# Fixture-level coverage of the Phase 3 governance hooks. Each case is a piece
# of hook-contract JSON on stdin and an exit code out: 0 allows the tool call,
# 2 denies it with the reason on stderr.
#
# REQ-478 — edits to protected paths require an active work-item context
# REQ-479 — every gate decision that blocks or bypasses work leaves evidence
# REQ-480 — the default branch is protected from direct changes
#
# The requirement-tagged suites under tests/requirements/ are authored
# separately; these are the mechanism's own fixtures.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
HOOKS="${REPO_ROOT}/home/hooks"

setup() {
  FAKE_HOME="$(mktemp -d)"; FAKE_HOME="$(cd -P "$FAKE_HOME" && pwd)"
  export HOME="$FAKE_HOME"
  WORK="$(mktemp -d)"; WORK="$(cd -P "$WORK" && pwd)"
  # The override is an environment knob; a leaked one would silently turn every
  # denial assertion into a vacuous pass.
  unset CLAUDE_GATE_OVERRIDE
  # Hermetic git: the guard resolves the default branch from config, and this
  # machine's SYSTEM gitconfig (Xcode ships one setting init.defaultBranch=main)
  # is not neutralized by HOME alone. Without this the fixtures assert against
  # whatever the developer's toolchain happens to declare.
  # (GIT_CONFIG_SYSTEM is not enough — Apple git ignores it; NOSYSTEM is honored
  # by every git version in play.)
  export GIT_CONFIG_GLOBAL="$FAKE_HOME/absent.gitconfig"
  export GIT_CONFIG_NOSYSTEM=1
  LOG="$FAKE_HOME/.claude/gate-log.jsonl"
}

teardown() {
  [ -n "${FAKE_HOME:-}" ] && rm -rf "$FAKE_HOME"
  [ -n "${WORK:-}" ] && rm -rf "$WORK"
  true
}

# --- fixtures ---------------------------------------------------------------

# A git project that declares protected paths, with one tracked commit so
# worktrees can be added from it.
mkproject() {
  local r="$1"
  mkdir -p "$r/.claude" "$r/home/hooks" "$r/scripts" "$r/docs"
  git init -q "$r"
  git -C "$r" config user.email tester@example.com
  git -C "$r" config user.name Tester
  git -C "$r" config commit.gpgsign false
  printf '{"protected":["home/**","scripts/**",".github/**"]}\n' >"$r/.claude/gate.json"
  printf 'x\n' >"$r/docs/readme.md"
  git -C "$r" add -f .claude/gate.json docs/readme.md
  git -C "$r" commit -q -m "fixture"
}

mkmarker() {
  printf '{"id":"AB#500","branch":"%s"}\n' "${2:-feat/x}" >"$1/.claude/wi-context.json"
}

# A repository whose default branch is deliberately NOT 'main', published to a
# local bare origin so origin/HEAD resolves the same way it does in a real clone.
mkrepo_default() {
  local r="$1" name="$2"
  git init -q --bare -b "$name" "$r.origin.git"
  git init -q -b "$name" "$r"
  git -C "$r" config user.email tester@example.com
  git -C "$r" config user.name Tester
  git -C "$r" config commit.gpgsign false
  git -C "$r" commit -q --allow-empty -m init
  git -C "$r" remote add origin "$r.origin.git"
  git -C "$r" push -q origin "$name"
  git -C "$r" remote set-head origin -a >/dev/null
}

# --- hook drivers -----------------------------------------------------------

gate() {  # gate <tool> <file-path>
  printf '{"tool_name":"%s","tool_input":{"file_path":"%s"}}' "$1" "$2" \
    | "$HOOKS/gate-tracked-edit.sh"
}

guard() {  # guard <cwd> <command>
  local d="$1" c="$2"
  printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$(jq -Rn --arg c "$c" '$c')" \
    | ( cd "$d" && "$HOOKS/guard-default-branch.sh" )
}

session() {  # session <cwd>
  printf '{"cwd":"%s","source":"startup"}' "$1" | "$HOOKS/session-context.sh"
}

log_lines() {
  [ -f "$LOG" ] || { echo 0; return; }
  wc -l <"$LOG" | tr -d ' '
}

# --- REQ-478: the protected-path gate ---------------------------------------

@test "REQ-478: a project that declares no protected paths is not gated" {
  R="$WORK/plain"
  mkproject "$R"
  rm "$R/.claude/gate.json"

  run gate Edit "$R/home/hooks/anything.sh"
  [ "$status" -eq 0 ]
  [ "$(log_lines)" -eq 0 ]
}

@test "REQ-478: a protected edit without work-item context is denied and says how to get one" {
  R="$WORK/gated"
  mkproject "$R"

  run gate Edit "$R/home/hooks/x.sh"
  [ "$status" -eq 2 ]
  grep -qF "BLOCKED" <<<"$output"
  grep -qF ".claude/wi-context.json" <<<"$output"
  grep -qF "CLAUDE_GATE_OVERRIDE=1" <<<"$output"
}

@test "REQ-478: a protected edit with an active work-item context is allowed" {
  R="$WORK/gated"
  mkproject "$R"
  mkmarker "$R"

  run gate Edit "$R/home/hooks/x.sh"
  [ "$status" -eq 0 ]

  run gate Write "$R/scripts/new-thing.sh"
  [ "$status" -eq 0 ]

  run gate MultiEdit "$R/.github/workflows/ci.yml"
  [ "$status" -eq 0 ]
}

@test "REQ-478: a marker without a work-item id does not authorize the edit" {
  R="$WORK/gated"
  mkproject "$R"
  printf '{"note":"I am working on something"}\n' >"$R/.claude/wi-context.json"

  run gate Edit "$R/home/hooks/x.sh"
  [ "$status" -eq 2 ]
}

@test "REQ-478: paths outside the protected set are never gated" {
  R="$WORK/gated"
  mkproject "$R"

  run gate Edit "$R/docs/readme.md"
  [ "$status" -eq 0 ]
  run gate Write "$R/README.md"
  [ "$status" -eq 0 ]
  [ "$(log_lines)" -eq 0 ]
}

@test "REQ-478: '**' protects nested paths but a single '*' does not cross a directory boundary" {
  R="$WORK/globs"
  mkproject "$R"
  printf '{"protected":["scripts/*.sh"]}\n' >"$R/.claude/gate.json"

  run gate Edit "$R/scripts/top.sh"
  [ "$status" -eq 2 ]

  mkdir -p "$R/scripts/boards"
  run gate Edit "$R/scripts/boards/nested.sh"
  [ "$status" -eq 0 ]
}

@test "REQ-478: an inherited worktree without its own marker is a fresh checkpoint, not an inherited permission" {
  R="$WORK/main-tree"
  mkproject "$R"
  mkmarker "$R"               # the ORIGINAL session's context, in the main tree

  WT="$WORK/inherited"
  git -C "$R" worktree add -q -b feat/inherited "$WT"
  [ -f "$WT/.claude/gate.json" ]       # gate.json is tracked, so it travels
  [ ! -f "$WT/.claude/wi-context.json" ]  # the marker does not

  run gate Edit "$WT/home/hooks/x.sh"
  [ "$status" -eq 2 ]
  grep -qF "BLOCKED" <<<"$output"
}

@test "REQ-478: a work-item context in one project does not authorize an edit in another" {
  A="$WORK/project-a"
  B="$WORK/project-b"
  mkproject "$A"
  mkproject "$B"
  mkmarker "$A"

  run gate Edit "$A/home/hooks/x.sh"
  [ "$status" -eq 0 ]

  run gate Edit "$B/home/hooks/x.sh"
  [ "$status" -eq 2 ]
}

@test "REQ-478: the gate fails OPEN on a gate.json it cannot parse, and records the fault" {
  R="$WORK/broken"
  mkproject "$R"
  printf '{"protected": [ , ]\n' >"$R/.claude/gate.json"

  run gate Edit "$R/home/hooks/x.sh"
  [ "$status" -eq 0 ]

  run jq -e 'select(.event == "fault") | .reason' "$LOG"
  [ "$status" -eq 0 ]
}

@test "REQ-478: a gate.json without a 'protected' array fails open and records the fault" {
  R="$WORK/shapeless"
  mkproject "$R"
  printf '{"paths":["home/**"]}\n' >"$R/.claude/gate.json"

  run gate Edit "$R/home/hooks/x.sh"
  [ "$status" -eq 0 ]
  run grep -c '"event":"fault"' "$LOG"
  [ "$status" -eq 0 ]
}

@test "REQ-478: an explicit override allows the edit" {
  R="$WORK/gated"
  mkproject "$R"

  run env CLAUDE_GATE_OVERRIDE=1 bash -c \
    "printf '{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$R/home/hooks/x.sh\"}}' | '$HOOKS/gate-tracked-edit.sh'"
  [ "$status" -eq 0 ]
}

@test "REQ-478: the marker file itself is never gated, so a fully protected project can still acquire context" {
  R="$WORK/allprotected"
  mkproject "$R"
  printf '{"protected":["**"]}\n' >"$R/.claude/gate.json"

  run gate Write "$R/.claude/wi-context.json"
  [ "$status" -eq 0 ]

  run gate Write "$R/docs/readme.md"
  [ "$status" -eq 2 ]
}

# --- REQ-479: the gate evidence log -----------------------------------------

@test "REQ-479: denials, overrides and faults are recorded; routine allowances are not" {
  R="$WORK/gated"
  mkproject "$R"

  gate Edit "$R/docs/readme.md" || true          # allowance: unprotected path
  [ "$(log_lines)" -eq 0 ]

  mkmarker "$R"
  gate Edit "$R/home/hooks/x.sh" || true         # allowance: context present
  [ "$(log_lines)" -eq 0 ]

  rm "$R/.claude/wi-context.json"
  gate Edit "$R/home/hooks/x.sh" || true         # denial
  CLAUDE_GATE_OVERRIDE=1 gate Edit "$R/home/hooks/x.sh" || true  # override
  printf 'not json\n' >"$R/.claude/gate.json"
  gate Edit "$R/home/hooks/x.sh" || true         # fault

  [ "$(log_lines)" -eq 3 ]
  run grep -c '"event":"deny"' "$LOG";     [ "$output" = "1" ]
  run grep -c '"event":"override"' "$LOG"; [ "$output" = "1" ]
  run grep -c '"event":"fault"' "$LOG";    [ "$output" = "1" ]
}

@test "REQ-479: every entry is one parseable JSON object naming when, which project, which path and why" {
  R="$WORK/gated"
  mkproject "$R"
  gate Edit "$R/home/hooks/x.sh" || true

  run jq -e --arg p "$R" '
    (.ts | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"))
    and (.project == $p)
    and (.path == "home/hooks/x.sh")
    and (.reason | length > 0)
    and (.event == "deny")' "$LOG"
  [ "$status" -eq 0 ]

  # one object per line, so the log is append-only and streamable
  [ "$(wc -l <"$LOG" | tr -d ' ')" -eq 1 ]
}

@test "REQ-479: entries survive the session that produced them and keep their order" {
  R="$WORK/gated"
  mkproject "$R"

  gate Edit "$R/home/hooks/first.sh" || true
  gate Edit "$R/scripts/second.sh" || true
  gate Edit "$R/home/hooks/third.sh" || true

  run jq -rs '[.[].path] | join(",")' "$LOG"
  [ "$output" = "home/hooks/first.sh,scripts/second.sh,home/hooks/third.sh" ]
}

@test "REQ-479: a gate-log that cannot be written never changes the decision" {
  R="$WORK/gated"
  mkproject "$R"
  # An unwritable log, in the most total way available: the path is a directory,
  # so no append can ever succeed regardless of the user's privileges.
  mkdir -p "$LOG"

  run gate Edit "$R/home/hooks/x.sh"
  [ "$status" -eq 2 ]

  run gate Edit "$R/docs/readme.md"
  [ "$status" -eq 0 ]

  run env CLAUDE_GATE_OVERRIDE=1 bash -c \
    "printf '{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$R/home/hooks/x.sh\"}}' | '$HOOKS/gate-tracked-edit.sh'"
  [ "$status" -eq 0 ]
}

@test "REQ-479: branch-guard denials are recorded in the same evidence log" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk

  run guard "$R" 'git commit -m "wip"'
  [ "$status" -eq 2 ]

  run jq -e 'select(.hook == "guard-default-branch") | (.event == "deny") and (.detail | length > 0)' "$LOG"
  [ "$status" -eq 0 ]
}

# --- REQ-480: the default-branch guard --------------------------------------

@test "REQ-480: committing on the default branch is refused, and the denial advises branching" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk

  run guard "$R" 'git commit -m "wip"'
  [ "$status" -eq 2 ]
  grep -qF "BLOCKED" <<<"$output"
  grep -qF "trunk" <<<"$output"
  grep -qF "switch -c" <<<"$output"
}

@test "REQ-480: the default branch is resolved per repository, never hard-coded" {
  # Two repos, two different default branch names, neither of them 'main'.
  A="$WORK/repo-trunk"
  mkrepo_default "$A" trunk
  B="$WORK/repo-release"
  git init -q -b release "$B"
  git -C "$B" config user.email tester@example.com
  git -C "$B" config user.name Tester
  git -C "$B" config commit.gpgsign false
  git -C "$B" config init.defaultBranch release   # no remote: the documented fallback
  git -C "$B" commit -q --allow-empty -m init

  run guard "$A" 'git commit -m x'
  [ "$status" -eq 2 ]
  run guard "$B" 'git commit -m x'
  [ "$status" -eq 2 ]

  # …and 'main' is not special: in repo A it is just another branch.
  git -C "$A" switch -q -c main
  run guard "$A" 'git commit -m x'
  [ "$status" -eq 0 ]
}

@test "REQ-480: committing on a non-default branch is allowed" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk
  git -C "$R" switch -q -c feat/thing

  run guard "$R" 'git commit -m "real work"'
  [ "$status" -eq 0 ]
  run guard "$R" 'git commit --amend --no-edit'
  [ "$status" -eq 0 ]
  [ "$(log_lines)" -eq 0 ]
}

@test "REQ-480: a push that would land on the default branch is refused in every spelling" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk
  git -C "$R" switch -q -c feat/thing

  for cmd in \
    'git push origin trunk' \
    'git push origin HEAD:trunk' \
    'git push --force origin feat/thing:trunk' \
    'git push origin +trunk' \
    'git push origin :trunk' \
    'git push origin refs/heads/trunk' \
    'git push --all origin' \
    'git push --mirror origin'
  do
    run guard "$R" "$cmd"
    [ "$status" -eq 2 ] || { echo "expected denial for: $cmd (got $status)"; return 1; }
  done
}

@test "REQ-480: a bare 'git push' is refused on the default branch and allowed on a feature branch" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk

  run guard "$R" 'git push'
  [ "$status" -eq 2 ]

  git -C "$R" switch -q -c feat/thing
  run guard "$R" 'git push'
  [ "$status" -eq 0 ]
  run guard "$R" 'git push -u origin feat/thing'
  [ "$status" -eq 0 ]
  run guard "$R" 'git push origin HEAD'
  [ "$status" -eq 0 ]
  run guard "$R" 'git push origin v1.2.3'
  [ "$status" -eq 0 ]
}

@test "REQ-480: read-only git is never denied, even on the default branch" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk

  for cmd in \
    'git status' \
    'git log --oneline -20' \
    'git diff HEAD~1' \
    'git show HEAD' \
    'git branch -a' \
    'git fetch origin' \
    'git rev-parse --abbrev-ref HEAD' \
    'git add -A' \
    'git stash list'
  do
    run guard "$R" "$cmd"
    [ "$status" -eq 0 ] || { echo "expected allowance for: $cmd (got $status)"; return 1; }
  done
  [ "$(log_lines)" -eq 0 ]
}

@test "REQ-480: a non-git command that merely mentions committing is not denied" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk

  run guard "$R" 'echo "git commit -m nope"'
  [ "$status" -eq 0 ]
  run guard "$R" 'grep -rn "git push origin trunk" docs/'
  [ "$status" -eq 0 ]
  [ "$(log_lines)" -eq 0 ]
}

@test "REQ-480: a switch onto the default branch earlier in the same command is accounted for" {
  # The hook runs BEFORE the command, so judging 'git switch trunk && git commit'
  # by the branch currently checked out would wave it straight through.
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk
  git -C "$R" switch -q -c feat/thing

  run guard "$R" 'git switch trunk && git commit -m x'
  [ "$status" -eq 2 ]

  run guard "$R" 'git switch -c feat/other && git commit -m x'
  [ "$status" -eq 0 ]
}

@test "REQ-480: a commit in another repository reached by cd is judged against THAT repository" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk
  OTHER="$WORK/elsewhere"
  mkrepo_default "$OTHER" develop
  git -C "$OTHER" switch -q -c feat/safe

  run guard "$OTHER" "cd $R && git commit -m x"
  [ "$status" -eq 2 ]
  run guard "$R" "cd $OTHER && git commit -m x"
  [ "$status" -eq 0 ]
}

@test "REQ-480: a repository whose default branch cannot be determined is not guessed at" {
  R="$WORK/nodefault"
  git init -q -b odd "$R"
  git -C "$R" config user.email tester@example.com
  git -C "$R" config user.name Tester
  git -C "$R" config commit.gpgsign false
  git -C "$R" config --unset init.defaultBranch 2>/dev/null || true
  # No origin and no repo-local init.defaultBranch: guessing here would deny
  # legitimate work in every local-only repo.
  if [ -z "$(git -C "$R" config --get init.defaultBranch)" ]; then
    run guard "$R" 'git commit -m x'
    [ "$status" -eq 0 ]
  else
    skip "ambient init.defaultBranch is set in this environment"
  fi
}

# --- SessionStart advisories ------------------------------------------------

@test "session-context exits 0 and stays silent outside a git repository" {
  run session "$WORK"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "session-context nudges about the default branch and a dirty tree, and changes nothing" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk
  printf 'scratch\n' >"$R/untracked.txt"

  before_head="$(git -C "$R" rev-parse HEAD)"
  before_status="$(git -C "$R" status --porcelain)"

  run session "$R"
  [ "$status" -eq 0 ]
  grep -qF "default branch" <<<"$output"
  grep -qF "dirty" <<<"$output"

  [ "$(git -C "$R" rev-parse HEAD)" = "$before_head" ]
  [ "$(git -C "$R" status --porcelain)" = "$before_status" ]
}

@test "session-context nudges when a gated project has no work-item marker, and when the marker is stale" {
  R="$WORK/gated"
  mkproject "$R"
  git -C "$R" switch -q -c feat/current

  run session "$R"
  [ "$status" -eq 0 ]
  grep -qF "wi-context.json" <<<"$output"

  mkmarker "$R" feat/somewhere-else
  run session "$R"
  [ "$status" -eq 0 ]
  grep -qF "stale marker" <<<"$output"

  mkmarker "$R" feat/current
  run session "$R"
  [ "$status" -eq 0 ]
  grep -qF "work-item context: AB#500" <<<"$output"
}

@test "session-context reports being behind the upstream it already knows about, without fetching" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk
  git -C "$R" branch --set-upstream-to=origin/trunk trunk >/dev/null 2>&1

  # advance origin from a second clone, then fetch ONCE here, in the fixture
  C="$WORK/second"
  git clone -q "$R.origin.git" "$C"
  git -C "$C" config user.email tester@example.com
  git -C "$C" config user.name Tester
  git -C "$C" config commit.gpgsign false
  git -C "$C" commit -q --allow-empty -m "later work"
  git -C "$C" push -q origin trunk
  git -C "$R" fetch -q origin

  run session "$R"
  [ "$status" -eq 0 ]
  grep -qF "behind" <<<"$output"

  # and the hook itself must not have moved the checkout forward
  [ "$(git -C "$R" rev-list --count 'HEAD..origin/trunk')" -eq 1 ]
}

@test "session-context survives malformed stdin and a marker that is not JSON" {
  R="$WORK/gated"
  mkproject "$R"
  printf 'definitely not json\n' >"$R/.claude/wi-context.json"

  run bash -c "printf 'not json at all' | (cd '$R' && '$HOOKS/session-context.sh')"
  [ "$status" -eq 0 ]
  grep -qF "wi-context.json" <<<"$output"
}
