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
  # An inherited GIT_DIR (git sets it for hooks and `rebase -x`) would point
  # every command below at the operator's own repository.
  local v
  for v in $(git rev-parse --local-env-vars); do unset "$v"; done
  TMP="$(mktemp -d "${TMPDIR:-/tmp}/req-480-git-hooks.XXXXXX")"
  export HOME="$TMP/home" GIT_CONFIG_NOSYSTEM=1 GIT_EDITOR=true
  # Named, not unset: with XDG_CONFIG_HOME set, `git config --global` would write
  # to the operator's own config.
  export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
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
  git commit -q -m "a feature"
  git push -q origin feature
  FEATURE="$(git rev-parse HEAD)"
  export FEATURE
  git switch -q main
  SEED="$(git rev-parse main)"
  ZERO=0000000000000000000000000000000000000000
  git config core.hooksPath scripts/git-hooks
}

teardown() {
  cd /
  [ -n "${TMP:-}" ] && rm -rf "$TMP"
}

local_main() { git -C "$R" rev-parse refs/heads/main; }
server_main() { git --git-dir="$SERVER" rev-parse refs/heads/main; }
# server_set BRANCH COMMIT. Packed before and after, so that the server holds main
# and Main side by side on a case-insensitive filesystem too.
server_set() {
  git --git-dir="$SERVER" pack-refs --all
  git --git-dir="$SERVER" update-ref "refs/heads/$1" "$2"
  git --git-dir="$SERVER" pack-refs --all
}
# What the hook is told, by hand, and a value put in origin/main behind its back:
# together what a fetch of Main does where the two are one file.
told() { printf "$ZERO %s\n" "$@" | scripts/git-hooks/reference-transaction prepared; }
unseen() { git -c core.hooksPath=/dev/null update-ref refs/remotes/origin/main "$1"; }
# The command a refusal prints for an origin/main in doubt, read from its output.
way_out() { sed -n 's/^ *\(git .* refs\/remotes\/origin\/main.*\)/\1/p' <<<"$1"; }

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
@test "REQ-480: main does not move to work the server does not have, for each tested command" {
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
@test "REQ-480: a push to main is refused in each tested spelling, and main on the server stays put" {
  local cmd
  for cmd in \
    'git push -q origin feature:main' \
    'git push -q --force origin feature:main' \
    'B=main; git push -q origin feature:$B' \
    'sh -c "git push -q origin feature:refs/heads/main"' \
    'git push -q "$(git remote get-url origin)" feature:main' \
    'git push -q origin feature:Main' \
    'git push -q origin feature:refs/Heads/MAIN' \
    'git push -q origin "$FEATURE^{/a feature}:main"' \
    'git push -q origin "$FEATURE~1:refs/heads/aaa"; git push -q origin feature:aaa feature:main' \
    'git push -q --delete origin main'; do
    run bash -c "$cmd"
    [ "$status" -ne 0 ] || { echo "allowed: $cmd"; false; }
    [[ "$output" == *"BLOCKED: main takes changes through a pull request"* ]] || { echo "$cmd: $output"; false; }
    [ "$(server_main)" = "$SEED" ]
  done
  # A source with a space, and a push of several refs, still work elsewhere.
  git push -q origin "$FEATURE^{/a feature}:refs/heads/elsewhere" feature:other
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
  git log --oneline -3 >/dev/null
  git status --short >/dev/null
  git branch -q -D main
  git branch -q main origin/main
  [ "$(local_main)" = "$FEATURE" ]
  [ ! -e .git/not-origin-main ] # only a server with a branch like Main gets the note
}

@test "REQ-480: a blocked fetch into main says what to do, and doing it works" {
  git --git-dir="$SERVER" update-ref refs/heads/main "$FEATURE"
  git switch -q -c work
  # --refmap= keeps origin/main where it is, which a plain `git fetch origin
  # main:main` does on older git only (newer git moves both in one transaction).
  run git fetch --refmap= -q origin main:main
  [ "$status" -ne 0 ]
  # From another branch, run exactly what is printed for it.
  local step
  step="$(sed -n 's/^ *on another branch:  *//p' <<<"$output")"
  [ "$step" = 'git fetch . origin/main:main' ]
  git fetch -q origin
  bash -c "$step"
  [ "$(local_main)" = "$FEATURE" ]
  # And on main.
  step="$(sed -n 's/^ *on main:  *//p' <<<"$output")"
  [ "$step" = 'git merge --ff-only origin/main' ]
  git switch -q main
  git reset -q --hard "$SEED"
  bash -c "$step"
  [ "$(local_main)" = "$FEATURE" ]
  # And with main checked out in another worktree, where git refuses the fetch.
  [[ "$output" == *"main checked out in another worktree: run that merge there"* ]] || return 1
  git reset -q --hard "$SEED"
  git worktree add -q "$TMP/wt" work
  run git -C "$TMP/wt" fetch . origin/main:main
  [ "$status" -ne 0 ]
  bash -c "$step"
  [ "$(local_main)" = "$FEATURE" ]
}

@test "REQ-480: a main that was ahead already can be packed, reset in place and wound back, not extended" {
  git -c core.hooksPath=/dev/null merge -q --ff-only feature
  [ "$(local_main)" = "$FEATURE" ]
  git gc -q
  git pack-refs --all
  echo x >x
  git add x
  git reset -q
  git reset -q --hard
  [ "$(local_main)" = "$FEATURE" ]
  echo x >x
  git add x
  run git commit -q -m x
  [ "$status" -ne 0 ]
  [ "$(local_main)" = "$FEATURE" ]
  git reset -q --hard origin/main
  [ "$(local_main)" = "$SEED" ]
}

@test "REQ-480: with main ahead already, a stopped rebase can be left again" {
  # The server and local main change the same file, main from before the hooks.
  git switch -q -c theirs
  echo theirs >s.txt
  git commit -q -a -m theirs
  git -c core.hooksPath=/dev/null push -q origin theirs:main
  git switch -q main
  echo ours >s.txt
  git -c core.hooksPath=/dev/null commit -q -a -m ours
  local ours
  ours="$(local_main)"
  run git pull -q --rebase origin main
  [ "$status" -ne 0 ]
  # Resolved, it would still put new work on main: refused, and says how to leave.
  echo both >s.txt
  git add s.txt
  run git rebase --continue
  [ "$status" -ne 0 ]
  [[ "$output" == *"A rebase, am, cherry-pick or revert that is still running: run it again with --abort."* ]] || return 1
  [[ "$output" == *"This drops conflicts you resolved; to keep them, git checkout -b and git commit first."* ]] || return 1
  git checkout -q -b fix/keep-resolved
  run git commit -m kept # the rebase has committed it already
  [[ "$output" == *"nothing to commit"* ]] || return 1
  git rebase --abort
  [ "$(git show fix/keep-resolved:s.txt)" = both ]
  [ "$(git symbolic-ref HEAD)" = refs/heads/main ]
  [ "$(local_main)" = "$ours" ]
  [ -z "$(git status --porcelain)" ]
}

@test "REQ-480: a resolved am or cherry-pick is kept by the printed way out" {
  # main and other change s.txt; main's change is on the server already.
  git switch -q -c other
  echo other >s.txt
  git commit -q -a -m other
  echo second >second.txt
  git add second.txt
  git commit -q -m second
  git switch -q main
  git switch -q -c theirs
  echo theirs >s.txt
  git commit -q -a -m theirs
  git update-ref refs/remotes/origin/main theirs
  git switch -q main
  git merge -q --ff-only theirs
  git format-patch -q -1 --stdout other~1 >"$TMP/one"
  git format-patch -q -2 --stdout other >"$TMP/two"
  local c n=0
  for c in "am -3 $TMP/one" "am -3 $TMP/two" 'cherry-pick other~2..other' 'cherry-pick other~1'; do
    n=$((n + 1))
    run git $c
    [ "$status" -ne 0 ]
    echo resolved >s.txt
    git add s.txt
    run git ${c%% *} --continue
    [ "$status" -ne 0 ]
    [[ "$output" == *"This drops conflicts you resolved; to keep them, git checkout -b and git commit first."* ]] || return 1
    # Only staged so far: --abort without the commit would drop it.
    git checkout -q -b "fix/keep-$n"
    git commit -q -m kept
    run git ${c%% *} --abort # of a single pick nothing is left to abort
    [ "$(git show "fix/keep-$n:s.txt")" = resolved ] || { echo "lost: $c"; false; }
    [ -z "$(git status --porcelain)" ]
    [ ! -e .git/rebase-apply ]
    [ ! -e .git/sequencer ]
    git switch -q main
    [ "$(local_main)" = "$(git rev-parse theirs)" ]
  done
}

@test "REQ-480: after a blocked merge the printed ways out work" {
  echo mine >>s.txt
  echo "only copy" >new.txt
  git add new.txt
  echo more >>new.txt
  run git merge -q --ff-only feature
  [ "$status" -ne 0 ]
  [[ "$output" == *"from a refused merge, pull, cherry-pick, revert, reset,
                  switch -C or checkout -B: git stash"* ]] || return 1
  git stash -q
  [ -z "$(git status --porcelain)" ]
  # Nothing is lost: the staged file, the edit on top of it and the unstaged edit.
  git checkout -q stash@{0} -- .
  [ "$(cat new.txt)" = "$(printf 'only copy\nmore')" ]
  [ "$(cat s.txt)" = "$(printf 's\nmine')" ]
  git reset -q --hard
  # The same way out of the others it names; none is left running.
  local c
  for c in 'merge -q --no-ff feature' 'cherry-pick feature' 'revert --no-edit HEAD' \
    'reset -q --hard feature' 'switch -q -C main feature' 'checkout -q -B main feature'; do
    run git $c
    [ "$status" -ne 0 ]
    [ -n "$(git status --porcelain)" ] || { echo "leaves nothing: $c"; false; }
    git stash -q
    [ -z "$(git status --porcelain)" ]
    [ ! -e .git/MERGE_HEAD ]
    [ ! -e .git/CHERRY_PICK_HEAD ]
    [ ! -e .git/REVERT_HEAD ]
  done
  # A revert of several commits is left running.
  run git revert --no-edit HEAD~1..HEAD HEAD~1
  [ "$status" -ne 0 ]
  [ -e .git/sequencer ]
  git revert --abort
  [ ! -e .git/sequencer ]
  [ -z "$(git status --porcelain)" ]
  # A merge with a conflict resolved by hand: its files go to a branch.
  git switch -q -c other
  echo other >s.txt
  git commit -q -a -m other
  git switch -q main
  # main and other both change s.txt; main's change is on the server already.
  git switch -q -c theirs
  echo theirs >s.txt
  git commit -q -a -m theirs
  git update-ref refs/remotes/origin/main theirs
  git switch -q main
  git merge -q --ff-only theirs
  run git merge -q other
  [ "$status" -ne 0 ]
  echo resolved >s.txt
  git add s.txt
  run git commit -q -m merged
  [ "$status" -ne 0 ]
  [[ "$output" == *"git checkout -b type/short-description"* ]] || return 1
  git checkout -q -b fix/keep-merge
  git commit -q -m merged
  [ "$(git show HEAD:s.txt)" = resolved ]
  [ "$(local_main)" = "$(git rev-parse theirs)" ]
}

@test "REQ-480: one fetch that moves origin/main and main together is not refused" {
  git -c core.hooksPath=/dev/null push -q origin feature:main
  git update-ref refs/remotes/origin/main "$SEED"
  git switch -q feature
  git fetch -q --atomic origin '+refs/heads/*:refs/remotes/origin/*' refs/heads/main:refs/heads/main
  [ "$(local_main)" = "$FEATURE" ]
}

@test "REQ-480: only origin/main counts as the server's main, and only main as local main" {
  run git update-ref --stdin <<<"update refs/remotes/origin/other $FEATURE
update refs/heads/main $FEATURE"
  [ "$status" -ne 0 ]
  [ "$(local_main)" = "$SEED" ]
  # Names that git falls back to when main itself is gone.
  git switch -q feature
  git branch -q -D main
  git branch -q refs/heads/main feature
  git tag refs/heads/main feature
  run git branch main feature
  [ "$status" -ne 0 ]
  [[ "$output" == *"BLOCKED: local 'main'"* ]]
}

# Newer git reports `git symbolic-ref refs/heads/main X` as the value "ref:X",
# which git would read as path X in a branch named "ref". Fed to the hook by
# hand, so the test binds on older git too, which does not report it.
@test "REQ-480: making main a symbolic ref is not taken for a commit on the server" {
  git switch -q -c ref
  git update-index --add --cacheinfo "160000,$SEED,refs/heads/feature"
  git commit -q -m gitlink
  [ "$(git rev-parse ref:refs/heads/feature)" = "$SEED" ]
  run scripts/git-hooks/reference-transaction prepared <<<"$SEED ref:refs/heads/feature refs/heads/main"
  [ "$status" -eq 1 ]
  [[ "$output" == *"BLOCKED: local 'main'"* ]]
}

@test "REQ-480: a replace ref or a graft does not make new work look like the server's" {
  git replace --graft origin/main "$FEATURE"
  run git update-ref refs/heads/main "$FEATURE"
  [ "$status" -ne 0 ]
  git replace -d "$(git --no-replace-objects rev-parse origin/main)" >/dev/null
  echo "$(git rev-parse origin/main) $FEATURE" >"$TMP/graft"
  run env GIT_GRAFT_FILE="$TMP/graft" git update-ref refs/heads/main "$FEATURE"
  [ "$status" -ne 0 ]
  mkdir -p .git/info
  cp "$TMP/graft" .git/info/grafts
  run git update-ref refs/heads/main "$FEATURE"
  [ "$status" -ne 0 ]
  rm .git/info/grafts
  [ "$(local_main)" = "$SEED" ]
}

@test "REQ-480: a forged commit-graph does not make new work look like the server's" {
  # Two root commits, as the forger needs; the graph says work is server's parent.
  # The server's main is one further: git reads the tip itself from its object.
  local work server
  work="$(git commit-tree -m work "HEAD^{tree}")"
  server="$(git commit-tree -m server "HEAD^{tree}")"
  git update-ref refs/remotes/origin/main "$(git commit-tree -p "$server" -m tip "HEAD^{tree}")"
  # forge_commit_graph CHILD PARENT, in $TARGET
  eval "$(sed -n '/^forge_commit_graph() {/,/^}/p' "$REPO_ROOT/tests/requirements/req-1034-floor-reflog.bats")"
  declare -F forge_commit_graph
  TARGET="$R" forge_commit_graph "$server" "$work" || skip "could not forge a commit-graph with this git"
  git merge-base --is-ancestor "$work" origin/main || skip "this git does not trust the forged commit-graph"
  run git update-ref refs/heads/main "$work"
  [ "$status" -ne 0 ]
  [ "$(local_main)" = "$SEED" ]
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
  for ref in refs/heads/Main refs/heads/MAIN refs/Heads/main REFS/heads/main; do
    run git update-ref "$ref" "$FEATURE"
    [ "$status" -ne 0 ] || { echo "allowed: $ref"; false; }
    [[ "$output" == *"BLOCKED: local 'main'"* ]] || { echo "$ref: $output"; false; }
    [ "$(local_main)" = "$SEED" ]
  done
  # Every one in a transaction is judged, not only the first. By hand: where the
  # two are one file, git's own lock refuses the pair before it asks the hook.
  run scripts/git-hooks/reference-transaction prepared <<<"$ZERO $SEED refs/heads/Main
$ZERO $FEATURE refs/heads/main"
  [ "$status" -eq 1 ]
  # a name that only contains it is another branch
  git update-ref refs/heads/main2 "$FEATURE"
  git update-ref refs/heads/domain "$FEATURE"
}

# A server can have a branch Main beside main. On a case-insensitive filesystem
# the clone keeps both in the file of origin/main, and the last one written wins.
@test "REQ-480: a branch Main on the server does not stand in for the server's main" {
  local i
  git --git-dir="$SERVER" pack-refs --all # as server_set does
  git push -q --no-verify origin feature:Main # its tracking update writes origin/Main
  run git update-ref refs/heads/main "$FEATURE"
  [ "$status" -ne 0 ]
  server_set main "$SEED"
  for i in 1 2; do
    git fetch -q origin # and it does not fail
    run git update-ref refs/heads/main "$FEATURE"
    [ "$status" -ne 0 ]
    [ "$(local_main)" = "$SEED" ]
  done
  # main can still follow the server, with the steps the message prints.
  [[ "$output" == *"git fetch origin main, then"* ]] || return 1
  git switch -q -c theirs
  git commit -q --allow-empty -m theirs
  git push -q origin theirs
  server_set main "$(git rev-parse theirs)"
  git switch -q main
  git fetch -q origin
  git fetch -q origin main
  git merge -q --ff-only origin/main
  [ "$(local_main)" = "$(git rev-parse theirs)" ]
}

# The same with the shared file written by hand, so that it binds on a
# case-sensitive filesystem too.
@test "REQ-480: origin/main is not believed while it holds what was written to origin/Main" {
  local ref
  told "$FEATURE refs/remotes/origin/Main"
  unseen "$FEATURE"
  run git update-ref refs/heads/main "$FEATURE"
  [ "$status" -ne 0 ]
  git pack-refs --all # packing it is not writing it
  run git update-ref refs/heads/main "$FEATURE"
  [ "$status" -ne 0 ]
  [ "$(local_main)" = "$SEED" ]
  # Changed under its own name it counts again.
  git update-ref refs/remotes/origin/main "$SEED"
  git update-ref refs/remotes/origin/main "$FEATURE"
  [ ! -e .git/not-origin-main ]
  git update-ref refs/heads/main "$FEATURE"
  # A Main that is level with origin/main casts no doubt on it.
  git update-ref refs/heads/main "$SEED"
  told "$FEATURE refs/remotes/origin/Main"
  git update-ref refs/heads/main "$FEATURE"
  [ "$(local_main)" = "$FEATURE" ]
  git update-ref refs/heads/main "$SEED"
  # Every part of the name counts in any letter case: a remote named Origin.
  for ref in refs/remotes/Origin/main refs/Remotes/origin/main REFS/remotes/origin/main; do
    unseen "$SEED"
    told "$FEATURE $ref"
    unseen "$FEATURE"
    run git update-ref refs/heads/main "$FEATURE"
    [ "$status" -ne 0 ] || { echo "believed: $ref"; false; }
    unseen "$SEED"
    git update-ref refs/remotes/origin/main "$FEATURE"
    [ ! -e .git/not-origin-main ]
  done
}

@test "REQ-480: a branch Main on the server that moves does not come back through git gc" {
  local newer
  newer="$(git commit-tree -p "$FEATURE" -m newer "$FEATURE^{tree}")"
  git push -q origin "$newer:refs/heads/newer"
  # Not from main: its upstream is fetched first, and the shared file is then
  # called main. Called Main, git gc packs it as origin/Main, and origin/main
  # reads as it was packed before: FEATURE.
  git switch -q feature
  server_set Main "$FEATURE"
  git fetch -q origin
  git gc -q
  server_set Main "$newer"
  git fetch -q origin || true # there, git reports the write of main as failed
  git gc -q
  run git update-ref refs/heads/main "$FEATURE"
  [ "$status" -ne 0 ]
  [ "$(local_main)" = "$SEED" ]
}

@test "REQ-480: every value written to origin/Main stays in doubt, also after an aborted transaction" {
  local newer third value
  newer="$(git commit-tree -p "$FEATURE" -m newer "$FEATURE^{tree}")"
  third="$(git commit-tree -p "$newer" -m third "$FEATURE^{tree}")"
  told "$FEATURE refs/remotes/origin/Main"
  unseen "$FEATURE"
  # Aborted: origin/main keeps the first value.
  printf 'start\nupdate refs/remotes/origin/Main %s\nprepare\nabort\n' "$newer" | git update-ref --stdin
  run git update-ref refs/heads/main "$FEATURE"
  [ "$status" -ne 0 ]
  # Two spellings in one transaction, the last one noted before.
  told "$third refs/remotes/origin/MAIN" "$newer refs/remotes/origin/Main"
  for value in "$FEATURE" "$newer" "$third"; do
    unseen "$value"
    run git update-ref refs/heads/main "$value"
    [ "$status" -ne 0 ] || { echo "believed: $value"; false; }
  done
  [ "$(local_main)" = "$SEED" ]
  # Once each.
  [ "$(sort .git/not-origin-main)" = "$(printf '%s\n' "$FEATURE" "$newer" "$third" | sort)" ]
  # Written under its own name, one value counts again and the others do not.
  unseen "$SEED"
  git update-ref refs/remotes/origin/main "$newer"
  git update-ref refs/heads/main "$newer"
  git update-ref refs/heads/main "$SEED"
  for value in "$FEATURE" "$third"; do
    unseen "$value"
    run git update-ref refs/heads/main "$value"
    [ "$status" -ne 0 ] || { echo "believed: $value"; false; }
  done
  [ "$(ls -d .git/not-origin-main*)" = .git/not-origin-main ]
}

@test "REQ-480: only the server's main itself ends the doubt, and a Main equal to it raises none" {
  local newer
  newer="$(git commit-tree -p "$FEATURE" -m newer "$FEATURE^{tree}")"
  # origin/main moves to another commit; the doubted one comes back later.
  told "$FEATURE refs/remotes/origin/Main"
  git update-ref refs/remotes/origin/main "$newer"
  unseen "$FEATURE"
  run git update-ref refs/heads/main "$FEATURE"
  [ "$status" -ne 0 ]
  [ "$(local_main)" = "$SEED" ]
  # main and Main move to one commit together, in either order.
  unseen "$SEED"
  told "$newer refs/remotes/origin/Main" "$newer refs/remotes/origin/main"
  told "$newer refs/remotes/origin/main" "$newer refs/remotes/origin/Main"
  unseen "$newer"
  git update-ref refs/heads/main "$newer"
  [ "$(local_main)" = "$newer" ]
}

@test "REQ-480: a server's main that is in doubt is believed again by the printed way out" {
  local plain way other
  run told "$FEATURE refs/heads/main"
  [ "$status" -eq 1 ]
  plain="${output#*BLOCKED:}" # what stands before it is not ours
  [[ "$plain" != *"such as Main"* ]] || return 1
  # main and Main on the server are one commit, new to this clone.
  server_set main "$FEATURE"
  server_set Main "$FEATURE"
  told "$FEATURE refs/remotes/origin/Main"
  unseen "$FEATURE"
  git fetch -q origin main # git has nothing to write, so the doubt stays
  run git merge -q --ff-only origin/main
  [ "$status" -ne 0 ]
  way="$(way_out "$output")"
  # Fetch first: the next two tests hold what a failed fetch must leave.
  [ "$way" = 'git fetch origin refs/heads/main && git update-ref -d refs/remotes/origin/main && git update-ref refs/remotes/origin/main FETCH_HEAD' ]
  # The rest of the message is unchanged, and other work gets only that.
  run told "$FEATURE refs/heads/main"
  [[ "${output#*BLOCKED:}" == "$plain"$'\n'*"such as Main"* ]] || return 1
  run told "$(git commit-tree -p "$FEATURE" -m work "$FEATURE^{tree}") refs/heads/main"
  [ "$status" -eq 1 ]
  [ "${output#*BLOCKED:}" = "$plain" ]
  bash -c "$way"
  git stash -q # what the refused merge left
  git merge -q --ff-only origin/main
  [ "$(local_main)" = "$FEATURE" ]
  # The same from an ordinary fetch, which needs the way out only where the two
  # are one file; there git also reports the second write as failed.
  git reset -q --hard "$SEED"
  unseen "$SEED"
  git switch -q feature
  git fetch -q origin || true
  git switch -q main
  git merge -q --ff-only origin/main || { git stash -q && bash -c "$way" && git merge -q --ff-only origin/main; }
  [ "$(local_main)" = "$FEATURE" ]
  # Where the server's main is another commit, main can move to that one only.
  git reset -q --hard "$SEED"
  other="$(git commit-tree -p "$SEED" -m other "$SEED^{tree}")"
  git push -q origin "$other:refs/heads/other"
  server_set main "$other"
  unseen "$SEED"
  told "$FEATURE refs/remotes/origin/Main"
  unseen "$FEATURE"
  bash -c "$way"
  [ "$(git rev-parse refs/remotes/origin/main)" = "$other" ]
  run git update-ref refs/heads/main "$FEATURE"
  [ "$status" -ne 0 ]
  [ "$(local_main)" = "$SEED" ]
  git merge -q --ff-only origin/main
  [ "$(local_main)" = "$other" ]
}

@test "REQ-480: the printed way out opens nothing when the server cannot be reached" {
  local way work
  told "$FEATURE refs/remotes/origin/Main"
  unseen "$FEATURE"
  run told "$FEATURE refs/heads/main"
  way="$(way_out "$output")"
  [ -n "$way" ]
  mv "$SERVER" "$SERVER.away"
  run bash -c "$way"
  [ "$status" -ne 0 ]
  work="$(git commit-tree -p "$SEED" -m work "$FEATURE^{tree}")"
  run git update-ref refs/heads/main "$work"
  [ "$status" -ne 0 ]
  [ "$(local_main)" = "$SEED" ]
}

@test "REQ-480: a main at the value in doubt cannot return to it after an unreachable server and a wind-back" {
  local way
  told "$FEATURE refs/remotes/origin/Main"
  unseen "$FEATURE"
  run told "$FEATURE refs/heads/main"
  way="$(way_out "$output")"
  [ -n "$way" ]
  git -c core.hooksPath=/dev/null update-ref refs/heads/main "$FEATURE"
  mv "$SERVER" "$SERVER.away"
  run bash -c "$way"
  [ "$status" -ne 0 ]
  git update-ref refs/heads/main "$SEED"
  run git update-ref refs/heads/main "$FEATURE"
  [ "$status" -ne 0 ]
  [ "$(local_main)" = "$SEED" ]
}

@test "REQ-480: the printed way out takes the server's branch main, not its tag main" {
  local way tagged
  tagged="$(git commit-tree -p "$SEED" -m tagged "$SEED^{tree}")"
  git push -q origin "$tagged:refs/tags/main"
  server_set main "$FEATURE"
  told "$FEATURE refs/remotes/origin/Main"
  unseen "$FEATURE"
  run told "$FEATURE refs/heads/main"
  way="$(way_out "$output")"
  [ -n "$way" ]
  bash -c "$way"
  [ "$(git rev-parse refs/remotes/origin/main)" = "$(server_main)" ]
  run git update-ref refs/heads/main "$tagged"
  [ "$status" -ne 0 ]
  [ "$(local_main)" = "$SEED" ]
  git merge -q --ff-only origin/main
  [ "$(local_main)" = "$FEATURE" ]
}

@test "REQ-480: the printed way out works in a clone with no local main" {
  local way
  git switch -q feature
  git branch -q -D main
  server_set main "$FEATURE"
  told "$FEATURE refs/remotes/origin/Main"
  unseen "$FEATURE"
  run git fetch . origin/main:main
  [ "$status" -ne 0 ]
  way="$(way_out "$output")"
  [ -n "$way" ]
  run git show-ref --verify refs/heads/main
  [ "$status" -ne 0 ]
  bash -c "$way"
  git fetch -q . origin/main:main
  [ "$(local_main)" = "$FEATURE" ]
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
