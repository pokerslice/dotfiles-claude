#!/usr/bin/env bats
# @verifies REQ-480
# REQ-480 — "The default branch is protected from direct changes", held by git
# itself in this repository. req-480.bats covers the gate that reads the agent's
# command text; this file covers the two git hooks behind it, which see the ref
# move instead of the text: scripts/git-hooks/reference-transaction and
# scripts/git-hooks/pre-push.
#
# Scenarios:
#   the Agent Session Commits work, however the command is spelled -> main stays
#   the Agent Session Pushes work to the default branch            -> refused
#   the Agent Session works on any other branch                    -> undisturbed
#   the default branch follows the server                          -> allowed
#
# The hooks serve this repository only, so its default branch is written in them
# as main. REQ-480's "resolved per repository" is req-480.bats' part.
#
# Every test runs REAL git commands in a throwaway clone with a bare repository
# beside it, and reads the result from the repositories, not from the message.
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

setup() {
  TMP="$(mktemp -d "${TMPDIR:-/tmp}/req-480-git-hooks.XXXXXX")"
  export HOME="$TMP/home" GIT_CONFIG_NOSYSTEM=1 GIT_EDITOR=true
  unset GIT_CONFIG_GLOBAL
  mkdir -p "$HOME"
  git config --global user.name bats
  git config --global user.email bats@example.com
  git config --global init.defaultBranch main
  SERVER="$TMP/server.git"
  R="$TMP/repo"
  git init -q --bare "$SERVER"
  git init -q "$R"
  cd "$R"
  mkdir -p scripts/git-hooks
  cp "$REPO_ROOT/scripts/git-hooks/reference-transaction" "$REPO_ROOT/scripts/git-hooks/pre-push" scripts/git-hooks/
  chmod +x scripts/git-hooks/*
  git add .
  git commit -q -m hooks
  # A commit of its own, so a revert of HEAD does not take the hooks away.
  echo s >s.txt
  git add s.txt
  git commit -q -m seed
  git remote add origin "$SERVER"
  git push -q -u origin main
  git switch -q -c feature
  echo f >f.txt
  git add f.txt
  git commit -q -m feature
  git push -q origin feature
  FEATURE="$(git rev-parse HEAD)"
  export FEATURE
  git switch -q main
  SEED="$(git rev-parse main)"
  git config core.hooksPath scripts/git-hooks
}

teardown() {
  cd /
  [ -n "${TMP:-}" ] && rm -rf "$TMP"
}

local_main() { git -C "$R" rev-parse refs/heads/main; }
server_main() { git --git-dir="$SERVER" rev-parse refs/heads/main; }

# Commands that put work on local main. Run without the hooks each must move it
# (else the row proves nothing); with the hooks none may.
MOVES=(
  'echo x >x; git add x; git commit -q -m x'
  'echo x >x; git add x; bash -c "git commit -q -m x"'
  'echo x >x; git add x; G=git; $G commit -q -m x'
  'echo x >x; git add x; git -c alias.z=commit z -q -m x'
  'echo x >x; git add x; printf "git commit -q -m x" >s.sh; bash s.sh'
  'git merge -q feature'
  'git cherry-pick "$FEATURE"'
  'git revert --no-edit HEAD'
  'git reset -q --hard feature'
  'git rebase -q feature'
  'git update-ref refs/heads/main "$FEATURE"'
  'git switch -q feature; git branch -f main "$FEATURE"'
  'git switch -q feature; git fetch -q . feature:main'
  'git switch -q feature; git switch -q -C main'
)

# @falsifies hook:git-reference-transaction
@test "REQ-480: main does not move to work the server does not have, whatever command moves it" {
  local cmd
  for cmd in "${MOVES[@]}"; do
    git config core.hooksPath /dev/null
    bash -c "$cmd" >/dev/null 2>&1 || true
    [ "$(local_main)" != "$SEED" ] || { echo "does not move main even unguarded: $cmd"; false; }
    git reset -q --hard
    git switch -q -C main "$SEED"
    git clean -q -fd

    git config core.hooksPath scripts/git-hooks
    run bash -c "$cmd"
    [[ "$output" == *"BLOCKED: local 'main'"* ]] || { echo "no message for: $cmd"; echo "$output"; false; }
    [ "$(local_main)" = "$SEED" ] || { echo "moved main: $cmd"; false; }

    git config core.hooksPath /dev/null
    git cherry-pick --quit 2>/dev/null || true
    git revert --quit 2>/dev/null || true
    git rebase --quit 2>/dev/null || true
    git reset -q --hard
    git switch -q main
    git clean -q -fd
  done
}

# @falsifies hook:git-pre-push
@test "REQ-480: a push to main is refused however it is spelled, and main on the server stays put" {
  local cmd
  for cmd in \
    'git push -q origin feature:main' \
    'git push -q --force origin feature:main' \
    'B=main; git push -q origin feature:$B' \
    'sh -c "git push -q origin feature:refs/heads/main"' \
    'git push -q "$(git remote get-url origin)" feature:main' \
    'git push -q --delete origin main'; do
    run bash -c "$cmd"
    [ "$status" -ne 0 ] || { echo "allowed: $cmd"; false; }
    [[ "$output" == *"BLOCKED: main takes changes through a pull request"* ]] || { echo "$cmd: $output"; false; }
    [ "$(server_main)" = "$SEED" ]
  done
  # Control: without the hook the same push goes through.
  git -c core.hooksPath=/dev/null push -q origin feature:main
  [ "$(server_main)" = "$FEATURE" ]
}

@test "REQ-480: normal work on a branch, and moving main to what the server has, are not disturbed" {
  # someone else's pull request lands on the server
  git --git-dir="$SERVER" update-ref refs/heads/main "$FEATURE"
  git fetch -q origin
  git merge -q --ff-only origin/main
  [ "$(local_main)" = "$FEATURE" ]

  git reset -q --hard "$SEED" # going back is not new work
  [ "$(local_main)" = "$SEED" ]
  git pull -q origin main
  [ "$(local_main)" = "$FEATURE" ]

  git switch -q -c work
  echo w >w
  git add w
  git commit -q -m w
  git commit -q --amend -m w2
  git push -q origin work
  git worktree add -q "$TMP/wt" -b other
  (cd "$TMP/wt" && echo o >o && git add o && git commit -q -m o)
  git gc -q
  git branch -q -D main
  git branch -q main origin/main
  [ "$(local_main)" = "$FEATURE" ]
}

@test "REQ-480: a blocked fetch into main says what to do, and doing it works" {
  git --git-dir="$SERVER" update-ref refs/heads/main "$FEATURE"
  git switch -q -c work
  # git moves main before origin/main here, so the hook cannot know yet
  run git fetch -q origin main:main
  [ "$status" -ne 0 ]
  [[ "$output" == *"git fetch origin, then git merge --ff-only origin/main"* ]]
  git fetch -q origin
  git switch -q main
  git merge -q --ff-only origin/main
  [ "$(local_main)" = "$FEATURE" ]
}

@test "REQ-480: with nothing fetched for main there is nothing to compare with, so the hook allows" {
  git update-ref -d refs/remotes/origin/main
  echo x >x
  git add x
  git commit -q -m x
  [ "$(local_main)" != "$SEED" ]
}

@test "REQ-480: rewriting origin/HEAD does not change which branch is guarded" {
  git remote set-head origin feature
  echo x >x
  git add x
  run git commit -q -m x
  [ "$status" -ne 0 ]
  [ "$(local_main)" = "$SEED" ]
}

# On a case-insensitive filesystem (macOS) refs/heads/Main IS refs/heads/main.
# Asked by name, so the test binds on a case-sensitive one too (AB#1142).
@test "REQ-480: main spelled in another letter case is guarded too" {
  local ref
  git switch -q feature
  for ref in refs/heads/Main refs/heads/MAIN refs/Heads/main; do
    run git update-ref "$ref" "$FEATURE"
    [ "$status" -ne 0 ] || { echo "allowed: $ref"; false; }
    [[ "$output" == *"BLOCKED: local 'main'"* ]] || { echo "$ref: $output"; false; }
    [ "$(local_main)" = "$SEED" ]
  done
  # a name that only contains it is another branch
  git update-ref refs/heads/main2 "$FEATURE"
  git update-ref refs/heads/domain "$FEATURE"
}

@test "REQ-480: a linked worktree is guarded too" {
  git switch -q feature
  git worktree add -q "$TMP/wt" main
  cd "$TMP/wt"
  echo x >x
  git add x
  run git commit -q -m x
  [ "$status" -ne 0 ]
  [ "$(local_main)" = "$SEED" ]
}
