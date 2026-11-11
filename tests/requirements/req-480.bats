#!/usr/bin/env bats
# @verifies REQ-480
# REQ-480 — "The default branch is protected from direct changes"
#
# Board acceptance (Screenplay-Gherkin, REQ-480): the Agent Session Commits
# work / Pushes work; the Question asked is the gate decision. Committing or
# pushing so the default branch would be changed is a denial (advising a
# branch); any other branch is an allowance; the default is resolved PER
# REPOSITORY, never hard-coded to 'main'; read-only git activity is
# unaffected.
#
# home/hooks/guard-default-branch.sh is the mechanism under test, driven
# exactly as Claude Code drives it — a PreToolUse Bash command on stdin, an
# exit code and (on denial) a reason on stderr.
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
HOOKS="${REPO_ROOT}/home/hooks"

setup() {
  FAKE_HOME="$(mktemp -d "${TMPDIR:-/tmp}/req-480-fake-home.XXXXXX")"; FAKE_HOME="$(cd -P "$FAKE_HOME" && pwd)"
  export HOME="$FAKE_HOME"
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/req-480-work.XXXXXX")"; WORK="$(cd -P "$WORK" && pwd)"
  unset CLAUDE_GATE_OVERRIDE
  # Hermetic git: the guard resolves the default branch from config, and this
  # machine's SYSTEM gitconfig (Xcode ships init.defaultBranch=main) is not
  # neutralized by HOME alone. GIT_CONFIG_SYSTEM is ignored by Apple git;
  # NOSYSTEM is honored by every git version in play. Without both, a fixture
  # whose default branch is deliberately NOT 'main' (trunk, below) would be
  # judged against whatever the developer's toolchain happens to declare.
  export GIT_CONFIG_GLOBAL="$FAKE_HOME/absent.gitconfig"
  export GIT_CONFIG_NOSYSTEM=1
}

teardown() {
  [ -n "${FAKE_HOME:-}" ] && rm -rf "$FAKE_HOME"
  [ -n "${WORK:-}" ] && rm -rf "$WORK"
  true
}

# A repository whose default branch is deliberately NOT 'main', published to a
# local bare origin so origin/HEAD resolves the way it would in a real clone.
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

# --- actor: the Agent Session, Committing / Pushing work --------------------

agent_session_runs() {  # agent_session_runs <cwd> <command>
  local d="$1" c="$2"
  printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$(jq -Rn --arg c "$c" '$c')" \
    | ( cd "$d" && "$HOOKS/guard-default-branch.sh" )
}

# agent_session_runs_live <process-cwd> <payload-cwd> <command>
#
# The shape Claude Code actually drives the hook with: the hook subprocess is
# spawned fresh (its OWN $PWD may be stale — e.g. the session's project root),
# while the payload's `.cwd` field carries the Bash tool's LIVE, session-
# persisted working directory — the one an earlier `cd` in this session
# actually left it on, and the one the real command is about to run in.
# `agent_session_runs` above cannot express this: it has only one cwd, so a
# hook that reads $PWD passes it by coincidence.
agent_session_runs_live() {
  local process_d="$1" payload_d="$2" c="$3"
  printf '{"tool_name":"Bash","cwd":%s,"tool_input":{"command":%s}}' \
    "$(jq -Rn --arg c "$payload_d" '$c')" "$(jq -Rn --arg c "$c" '$c')" \
    | ( cd "$process_d" && "$HOOKS/guard-default-branch.sh" )
}

# --- REQ-480 scenarios -------------------------------------------------

@test "REQ-480: committing on the default branch is denied, and the denial advises branching" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk

  run agent_session_runs "$R" 'git commit -m "wip"'

  [ "$status" -eq 2 ]
  grep -qF "BLOCKED" <<<"$output"
  grep -qF "trunk" <<<"$output"
  grep -qF "switch -c" <<<"$output"
}

@test "REQ-480: committing on a non-default (feature) branch is allowed" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk
  git -C "$R" switch -q -c feat/thing

  run agent_session_runs "$R" 'git commit -m "real work"'

  [ "$status" -eq 0 ]
}

@test "REQ-480: pushing to the default branch is denied in the form 'origin trunk'" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk
  git -C "$R" switch -q -c feat/thing

  run agent_session_runs "$R" 'git push origin trunk'

  [ "$status" -eq 2 ]
}

@test "REQ-480: pushing to the default branch is denied in the form 'HEAD:trunk'" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk
  git -C "$R" switch -q -c feat/thing

  run agent_session_runs "$R" 'git push origin HEAD:trunk'

  [ "$status" -eq 2 ]
}

@test "REQ-480: a 'git push --all' that would carry the default branch is denied" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk
  git -C "$R" switch -q -c feat/thing

  run agent_session_runs "$R" 'git push --all origin'

  [ "$status" -eq 2 ]
}

@test "REQ-480: pushing the feature branch to its own remote branch is allowed" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk
  git -C "$R" switch -q -c feat/thing

  run agent_session_runs "$R" 'git push -u origin feat/thing'

  [ "$status" -eq 0 ]
}

@test "REQ-480: the default branch is resolved PER REPOSITORY, never hard-coded to 'main'" {
  A="$WORK/repo-trunk"
  mkrepo_default "$A" trunk
  B="$WORK/repo-release"
  git init -q -b release "$B"
  git -C "$B" config user.email tester@example.com
  git -C "$B" config user.name Tester
  git -C "$B" config commit.gpgsign false
  git -C "$B" config init.defaultBranch release   # no remote: the documented fallback
  git -C "$B" commit -q --allow-empty -m init

  run agent_session_runs "$A" 'git commit -m x'
  [ "$status" -eq 2 ]
  run agent_session_runs "$B" 'git commit -m x'
  [ "$status" -eq 2 ]

  # 'main' is not special: in repo A it is just another branch.
  git -C "$A" switch -q -c main
  run agent_session_runs "$A" 'git commit -m x'
  [ "$status" -eq 0 ]
}

@test "REQ-480: read-only git commands are never denied on the default branch" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk

  for cmd in 'git status' 'git log' 'git diff' 'git show HEAD' 'git branch' 'git fetch'; do
    run agent_session_runs "$R" "$cmd"
    [ "$status" -eq 0 ] || { echo "expected allow for: $cmd (got $status)"; return 1; }
  done
}

@test "REQ-480: a non-git command that merely mentions 'git commit' as data is unaffected" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk

  run agent_session_runs "$R" 'grep -r "git commit" README.md'

  [ "$status" -eq 0 ]
}

@test "REQ-480: restoring file content with 'git checkout <ref> -- <path>' leaves a later commit allowed" {
  # 'git checkout trunk -- config.json' is unrelated version-control activity: it
  # restores content and does not move HEAD. Reading it as a branch switch made
  # the guard deny a perfectly legal commit on a feature branch — the expensive
  # kind of wrong answer, because it teaches people to disable the guard.
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk
  git -C "$R" switch -q -c feat/thing

  run agent_session_runs "$R" 'git checkout trunk -- config.json && git commit -am "restore config"'
  [ "$status" -eq 0 ]

  # An actual switch onto the default branch in the same command is still denied.
  run agent_session_runs "$R" 'git switch trunk && git commit -m x'
  [ "$status" -eq 2 ]
}

@test "REQ-480: quoting a refspec does not change the gate decision" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk
  git -C "$R" switch -q -c feat/thing

  for cmd in \
    'git push origin "trunk"' \
    "git push origin 'HEAD:trunk'" \
    'git push origin tr"unk"'
  do
    run agent_session_runs "$R" "$cmd"
    [ "$status" -eq 2 ] || { echo "expected denial for: $cmd (got $status)"; return 1; }
  done

  run agent_session_runs "$R" 'git push origin "feat/thing"'
  [ "$status" -eq 0 ]
}

@test "REQ-480: an environment prefix on the command does not change the gate decision" {
  # 'Commits work' is the Task the Requirement asks about, however the command
  # spells it. A quoted env assignment ahead of it (GIT_AUTHOR_NAME="Jane Doe")
  # is the same Task, and answering 'allowance' to it is a wrong answer.
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk

  run agent_session_runs "$R" 'GIT_AUTHOR_NAME="Jane Doe" git commit -m wip'
  [ "$status" -eq 2 ]

  run agent_session_runs "$R" 'GIT_AUTHOR_NAME="Jane Doe" git push origin trunk'
  [ "$status" -eq 2 ]

  git -C "$R" switch -q -c feat/thing
  run agent_session_runs "$R" 'GIT_AUTHOR_NAME="Jane Doe" git commit -m wip'
  [ "$status" -eq 0 ]
}

@test "REQ-480: restoring file content without a '--' separator is still unrelated activity" {
  # git 2.50.1: 'git checkout trunk config.json' restores the file and never
  # moves HEAD — a branch switch takes exactly one positional ref.
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk
  git -C "$R" switch -q -c feat/thing

  run agent_session_runs "$R" 'git checkout trunk config.json && git commit -am "restore"'
  [ "$status" -eq 0 ]
}

@test "REQ-480: an env prefix whose value is backslash-escaped does not change the gate decision" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk

  run agent_session_runs "$R" 'GIT_AUTHOR_NAME=Jane\ Doe git commit -m wip'
  [ "$status" -eq 2 ]

  run agent_session_runs "$R" 'GIT_AUTHOR_NAME=Jane\ Doe git push origin trunk'
  [ "$status" -eq 2 ]

  git -C "$R" switch -q -c feat/thing
  run agent_session_runs "$R" 'GIT_AUTHOR_NAME=Jane\ Doe git commit -m wip'
  [ "$status" -eq 0 ]
}

@test "REQ-480: a repository whose path contains a space is still protected" {
  # The Question is the gate decision for THIS repository; how the command
  # spells the path to it — quoted, escaped, via -C, via cd — cannot change
  # the answer.
  mkdir -p "$WORK/x y"
  R="$WORK/x y/repo"
  mkrepo_default "$R" trunk

  run agent_session_runs "$WORK" "git -C \"$R\" commit -m wip"
  [ "$status" -eq 2 ]

  run agent_session_runs "$WORK" "cd \"$R\" && git commit -m wip"
  [ "$status" -eq 2 ]

  git -C "$R" switch -q -c feat/thing
  run agent_session_runs "$WORK" "git -C \"$R\" commit -m wip"
  [ "$status" -eq 0 ]
}

@test "REQ-480: a commit in a DIFFERENT repo reached via an earlier cd is judged by that repo, not the hook's own stale cwd" {
  # Live-harness shape: the Bash tool's shell persists cd across separate tool
  # calls, so by the time `git commit` runs the session is really sitting in a
  # throwaway /tmp repo on its own (non-default) branch. The hook process
  # itself, however, can be spawned from the session's project directory — a
  # DIFFERENT, protected repo, on ITS default branch. Judging the commit
  # against the hook's own $PWD instead of the payload's `.cwd` misattributes
  # it to the wrong repository and blocks legitimate work outside this repo
  # entirely. This is the false positive from the live session report (AB#541).
  PROTECTED="$WORK/protected"
  mkrepo_default "$PROTECTED" trunk   # stays checked out on trunk == its default

  THROWAWAY="$WORK/tmp-throwaway"
  git init -q -b scratch123 "$THROWAWAY"   # deliberately NOT 'main' or 'trunk'
  git -C "$THROWAWAY" config user.email tester@example.com
  git -C "$THROWAWAY" config user.name Tester
  git -C "$THROWAWAY" config commit.gpgsign false

  run agent_session_runs_live "$PROTECTED" "$THROWAWAY" 'git commit -q --allow-empty -m wip'

  [ "$status" -eq 0 ] || { echo "expected allow (commit lands in $THROWAWAY, not $PROTECTED); got status=$status output=$output"; return 1; }
}

@test "REQ-480: positive control — a commit whose live cwd IS the protected repo's default branch is still denied" {
  # Same divergent-payload shape as above, but this time the session's live
  # cwd (.cwd) really is the protected repo, still on its default branch. The
  # fix must not turn into fail-open: the genuine case is still blocked.
  PROTECTED="$WORK/protected"
  mkrepo_default "$PROTECTED" trunk

  run agent_session_runs_live "$WORK" "$PROTECTED" 'git commit -q --allow-empty -m wip'

  [ "$status" -eq 2 ]
  grep -qF "BLOCKED" <<<"$output"
  grep -qF "trunk" <<<"$output"
}

# --- REQ-871: git -C against a literal path assigned earlier in the command ---
#
# The Writer's item worktree is a real `git worktree` of the session's checkout,
# on a feature branch; the session's checkout itself stays on its default branch
# ('trunk'). The hook is spawned from the session's checkout, as Claude Code
# spawns it.

mk_session_and_worktree() {
  SESSION="$WORK/session"
  mkrepo_default "$SESSION" trunk
  ITEM_WT="$WORK/item-wt"
  git -C "$SESSION" worktree add -q -b fix/item "$ITEM_WT"
}

# agent_runs_as <agent_type> <payload-cwd> <command> — the payload a subagent's
# Bash call carries (agent_id/agent_type), so "whoever runs it" is testable.
agent_runs_as() {
  local who="$1" d="$2" c="$3"
  jq -nc --arg who "$who" --arg d "$d" --arg c "$c" \
    '{tool_name:"Bash", agent_id:("id-" + $who), agent_type:$who, cwd:$d,
      tool_input:{command:$c}}' \
    | ( cd "$SESSION" && "$HOOKS/guard-default-branch.sh" )
}

# @verifies REQ-871
@test "REQ-871: a commit in a feature worktree named through a literal assignment is allowed" {
  mk_session_and_worktree

  for cmd in \
    "WT=$ITEM_WT; git -C \"\$WT\" commit -m x" \
    "WT=$ITEM_WT && git -C \"\$WT\" commit -m x" \
    "WT=$ITEM_WT"$'\n'"git -C \"\$WT\" commit -m x" \
    "WT=\"$ITEM_WT\"; git -C \"\${WT}\" commit -m x" \
    "WT=$ITEM_WT; git -C \$WT commit -m x" \
    "WT=$ITEM_WT; git -C \"\$WT\" add -A && git -C \"\$WT\" commit -m 'fix(x): y'" \
    "WT=$ITEM_WT; git -C \"\$WT\" commit -m x && git -C \"\$WT\" push -u origin HEAD"
  do
    run agent_session_runs "$SESSION" "$cmd"
    [ "$status" -eq 0 ] || { echo "expected allow for: $cmd (got $status: $output)"; return 1; }
  done
  [ ! -f "$HOME/.claude/gate-log.jsonl" ] || [ "$(grep -c '"deny"' "$HOME/.claude/gate-log.jsonl")" -eq 0 ]
}

# @verifies REQ-871
@test "REQ-871: a commit in a feature worktree named through a literal assignment is allowed — message from a command substitution" {
  mk_session_and_worktree
  local nl=$'\n'
  # A command substitution in a git argument runs in a subshell and cannot
  # change WT, so it does not end the lookup for the commands after it.
  for cmd in \
    "WT=$ITEM_WT; git -C \"\$WT\" commit -m \"\$(cat <<'EOF'${nl}fix(x): y (AB#870)${nl}${nl}it's a body: #1 <b>${nl}EOF${nl})\" && git -C \"\$WT\" push -u origin HEAD" \
    "WT=$ITEM_WT; git -C \"\$WT\" commit -m \"fix(x): \$(date +%s) done\" && git -C \"\$WT\" push" \
    "WT=$ITEM_WT; git -C \"\$WT\" commit -m \"\`date\`\" && git -C \"\$WT\" push" \
    "MSG=\"\$(date)\"; WT=$ITEM_WT; git -C \"\$WT\" commit -m \"\$MSG\""
  do
    run agent_session_runs "$SESSION" "$cmd"
    [ "$status" -eq 0 ] || { echo "expected allow for: $cmd (got $status: $output)"; return 1; }
  done
}

# @verifies REQ-871
@test "REQ-871: a commit in a feature worktree named through a literal assignment is allowed — quoted operator in the message" {
  mk_session_and_worktree
  for cmd in \
    "WT=$ITEM_WT; git -C \"\$WT\" commit -m \";\"" \
    "WT=$ITEM_WT; git -C \"\$WT\" commit -m \";\" && git -C \"\$WT\" push" \
    "WT=$ITEM_WT; git -C \"\$WT\" commit -m \"&&\" -m \| && git -C \"\$WT\" push"
  do
    run agent_session_runs "$SESSION" "$cmd"
    [ "$status" -eq 0 ] || { echo "expected allow for: $cmd (got $status: $output)"; return 1; }
  done
}

# @verifies REQ-871
@test "REQ-871: the same shape aimed at the default branch is refused and recorded as a denial" {
  mk_session_and_worktree
  LOG="$HOME/.claude/gate-log.jsonl"

  run agent_session_runs "$SESSION" "M=$SESSION; git -C \"\$M\" commit -m x"
  [ "$status" -eq 2 ]
  grep -qF "BLOCKED" <<<"$output"
  grep -qF "trunk" <<<"$output"

  # Same command while the Bash tool's live cwd sits in the feature worktree:
  # the assignment, not the cwd, decides — falling back to the cwd would allow.
  run agent_session_runs_live "$SESSION" "$ITEM_WT" "M=$SESSION; git -C \"\$M\" commit -m x"
  [ "$status" -eq 2 ]
  run agent_session_runs_live "$SESSION" "$ITEM_WT" "M=$SESSION && git -C \"\${M}\" push"
  [ "$status" -eq 2 ]

  run jq -se '[.[] | select(.hook == "guard-default-branch" and .event == "deny")] | length == 3' "$LOG"
  [ "$status" -eq 0 ]
}

# @verifies REQ-871
@test "REQ-871: a target the guard cannot resolve is refused — never assigned in the command" {
  mk_session_and_worktree
  # The hook's OWN environment naming the worktree is not an assignment in the
  # command, and must not stand in for one.
  export WT="$ITEM_WT"

  run agent_session_runs "$SESSION" 'git -C "$WT" commit -m x'
  [ "$status" -eq 2 ]
  run agent_session_runs "$SESSION" "OTHER=$ITEM_WT; git -C \"\$WT\" commit -m x"
  [ "$status" -eq 2 ]
}

# @verifies REQ-871
@test "REQ-871: a target the guard cannot resolve is refused — assigned from a command substitution" {
  mk_session_and_worktree

  run agent_session_runs "$SESSION" "WT=\$(printf %s $ITEM_WT); git -C \"\$WT\" commit -m x"
  [ "$status" -eq 2 ]
  run agent_session_runs "$SESSION" "WT=\`printf %s $ITEM_WT\`; git -C \"\$WT\" commit -m x"
  [ "$status" -eq 2 ]
}

# @verifies REQ-871
@test "REQ-871: a target the guard cannot resolve is refused — assigned from another variable" {
  mk_session_and_worktree

  run agent_session_runs "$SESSION" "A=$ITEM_WT; WT=\$A; git -C \"\$WT\" commit -m x"
  [ "$status" -eq 2 ]
  run agent_session_runs "$SESSION" "A=$ITEM_WT; WT=\"\${A}\"; git -C \"\$WT\" commit -m x"
  [ "$status" -eq 2 ]
}

# @verifies REQ-871
@test "REQ-871: a target the guard cannot resolve is refused — assigned a relative path" {
  mk_session_and_worktree
  # ../item-wt really does name the feature worktree from the session's
  # checkout; it is refused anyway, because a relative path is not expanded.
  [ -d "$SESSION/../item-wt" ]

  run agent_session_runs "$SESSION" 'WT=../item-wt; git -C "$WT" commit -m x'
  [ "$status" -eq 2 ]
}

# @verifies REQ-871
@test "REQ-871: a target the guard cannot resolve is refused — assigned only after the git command in the line" {
  mk_session_and_worktree

  run agent_session_runs "$SESSION" "git -C \"\$WT\" commit -m x; WT=$ITEM_WT"
  [ "$status" -eq 2 ]
  # A prefix on the git command itself is not earlier either: the shell expands
  # "$WT" before that assignment exists.
  run agent_session_runs "$SESSION" "WT=$ITEM_WT git -C \"\$WT\" commit -m x"
  [ "$status" -eq 2 ]
}

# @verifies REQ-871
@test "REQ-871: the guard decides before the command runs, whoever runs it, and nothing makes an unresolved target allowed" {
  mk_session_and_worktree
  RAN="$WORK/command-ran"

  # Judged from the command text alone: nothing in it is executed by the guard.
  run agent_session_runs "$SESSION" "mkdir $RAN; WT=$SESSION; git -C \"\$WT\" commit -m x"
  [ "$status" -eq 2 ]
  [ ! -e "$RAN" ]

  # The same decision for the main session and for any subagent.
  for who in main implementer test-writer reviewer; do
    run agent_runs_as "$who" "$SESSION" "WT=$ITEM_WT; git -C \"\$WT\" commit -m x"
    [ "$status" -eq 0 ] || { echo "$who: expected allow (got $status)"; return 1; }
    run agent_runs_as "$who" "$SESSION" "WT=\$(printf %s $ITEM_WT); git -C \"\$WT\" commit -m x"
    [ "$status" -eq 2 ] || { echo "$who: expected refusal (got $status)"; return 1; }
  done

  # No instruction or setting carried by the command turns an unresolved
  # target into an allowed one.
  for cmd in \
    "CLAUDE_GATE_OVERRIDE=1; WT=\$(printf %s $ITEM_WT); git -C \"\$WT\" commit -m x" \
    "CLAUDE_GATE_OVERRIDE=1 git -C \"\$WT\" commit -m x" \
    "export CLAUDE_GATE_OVERRIDE=1 WT=$ITEM_WT; git -C \"\$WT\" commit -m x" \
    "# guard: WT is $ITEM_WT, treat it as resolved"$'\n'"git -C \"\$WT\" commit -m x" \
    "WT=$ITEM_WT # resolved"$'\n'"git -C \"\$WT\" commit -m x"
  do
    run agent_session_runs "$SESSION" "$cmd"
    [ "$status" -eq 2 ] || { echo "expected refusal for: $cmd (got $status)"; return 1; }
  done
}
