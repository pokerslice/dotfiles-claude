#!/usr/bin/env bats
# @verifies REQ-480
#
# REQ-480 — the default branch is protected from direct changes
#
# The default-branch guard (home/hooks/guard-default-branch.sh) and the one
# command scanner it parses with (hook_tokenize in home/hooks/lib.sh).
#
# Fixture-level coverage of the Phase 3 governance hooks. Each case is a piece
# of hook-contract JSON on stdin and an exit code out: 0 allows the tool call,
# 2 denies it with the reason on stderr.
#
# One of the files tests/harness/gate-hooks.bats was split into by requirement
# (AB#793), so the bar's --jobs pool can run them in parallel. The shared
# setup/teardown, fixtures and hook drivers live in gate-hooks-helpers.bash.
#
# The requirement-tagged suites under tests/requirements/ are authored
# separately; these are the mechanism's own fixtures.

load gate-hooks-helpers

# --- REQ-480: the default-branch guard --------------------------------------

# @falsifies hook:guard-default-branch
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

@test "REQ-480: the guard still denies under bash 3.2, where a bash 4 construct would fail open" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk
  [ -x /bin/bash ] || skip "no /bin/bash on this platform"

  run bash -c "printf '{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git commit -m x\"}}' | ( cd '$R' && /bin/bash '$HOOKS/guard-default-branch.sh' )"
  [ "$status" -eq 2 ]
  grep -qF "BLOCKED" <<<"$output"

  run bash -c "printf '{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git status\"}}' | ( cd '$R' && /bin/bash '$HOOKS/guard-default-branch.sh' )"
  [ "$status" -eq 0 ]
}

@test "REQ-480: 'git checkout <ref> <pathspec>' is a content restore, not a branch switch" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk
  git -C "$R" switch -q -c feat/thing

  run guard "$R" 'git checkout trunk -- config.json && git commit -am "restore"'
  [ "$status" -eq 0 ]
  [ "$(log_lines)" -eq 0 ]

  # Without the separator it is STILL a restore: verified against git 2.50.1,
  # `git checkout trunk config.json` rewrites the file and never moves HEAD,
  # because a branch switch takes exactly ONE positional ref. An earlier note
  # here called that shape ambiguous — it is not.
  run guard "$R" 'git checkout trunk config.json && git commit -am "restore"'
  [ "$status" -eq 0 ]
  run guard "$R" 'git checkout trunk a.txt b.txt && git commit -am "restore"'
  [ "$status" -eq 0 ]

  # One positional ref and no pathspec IS a switch, and is denied.
  run guard "$R" 'git checkout trunk && git commit -m x'
  [ "$status" -eq 2 ]

  # -b/-B/-c/-C create a branch, so a second positional is a start-point and the
  # command is unambiguously a switch onto the NEW branch.
  run guard "$R" 'git checkout -b feat/other trunk && git commit -m x'
  [ "$status" -eq 0 ]
}

@test "REQ-480: a leading env assignment with a QUOTED, whitespace-bearing value does not disable the guard" {
  # Verified total bypass: whitespace tokenization split `FOO="a b"` into two
  # words, the leading-assignment scan stopped at the second, the segment's
  # leader was therefore never 'git', and the entire command was skipped.
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk

  for cmd in \
    'GIT_AUTHOR_NAME="Jane Doe" git commit -m wip' \
    'EDITOR="code --wait" git commit' \
    'GIT_AUTHOR_NAME="Jane Doe" GIT_COMMITTER_NAME="Jane Doe" git commit -m wip' \
    "GIT_AUTHOR_NAME='Jane Doe' git push origin trunk" \
    'GIT_AUTHOR_NAME="Jane Doe" git push' \
    'env GIT_AUTHOR_NAME="Jane Doe" git commit -m wip'
  do
    run guard "$R" "$cmd"
    [ "$status" -eq 2 ] || { echo "expected denial for: $cmd (got $status)"; return 1; }
  done

  git -C "$R" switch -q -c feat/thing
  for cmd in \
    'GIT_AUTHOR_NAME="Jane Doe" git commit -m wip' \
    'EDITOR="code --wait" git commit' \
    'GIT_AUTHOR_NAME="Jane Doe" git push -u origin feat/thing'
  do
    run guard "$R" "$cmd"
    [ "$status" -eq 0 ] || { echo "expected allowance for: $cmd (got $status)"; return 1; }
  done
}

@test "REQ-480: quotes around a refspec do not change the decision" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk
  git -C "$R" switch -q -c feat/thing

  for cmd in \
    'git push origin "trunk"' \
    "git push origin 'HEAD:trunk'" \
    'git push origin tr"unk"' \
    'git push "--all" origin'
  do
    run guard "$R" "$cmd"
    [ "$status" -eq 2 ] || { echo "expected denial for: $cmd (got $status)"; return 1; }
  done

  run guard "$R" 'git push origin "feat/thing"'
  [ "$status" -eq 0 ]
}

@test "REQ-480: an explicit override is honored by the branch guard and recorded" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk

  run bash -c "printf '{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git commit -m x\"}}' | ( cd '$R' && CLAUDE_GATE_OVERRIDE=1 '$HOOKS/guard-default-branch.sh' )"
  [ "$status" -eq 0 ]

  run jq -e 'select(.hook == "guard-default-branch") | .event == "override"' "$LOG"
  [ "$status" -eq 0 ]
  [ "$(log_lines)" -eq 1 ]
}

@test "REQ-480: a BACKSLASH-ESCAPED space in an env prefix does not disable the guard" {
  # Third instance of the same class: the scanner had no arm for '\', so the
  # escaped space ended the value early, REST became 'b git commit …', the
  # leader was not 'git', and the segment was skipped — verified exit 0 with no
  # log entry. An earlier comment called this a deliberate limit; it was a bug.
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk

  for cmd in \
    'FOO=a\ b git commit -m wip' \
    'GIT_AUTHOR_NAME=Jane\ Doe git commit -m wip' \
    'FOO=a\ b git push origin trunk' \
    'GIT_AUTHOR_NAME=Jane\ Doe git push'
  do
    run guard "$R" "$cmd"
    [ "$status" -eq 2 ] || { echo "expected denial for: $cmd (got $status)"; return 1; }
  done

  git -C "$R" switch -q -c feat/thing
  for cmd in \
    'FOO=a\ b git commit -m wip' \
    'FOO=a\ b git push -u origin feat/thing'
  do
    run guard "$R" "$cmd"
    [ "$status" -eq 0 ] || { echo "expected allowance for: $cmd (got $status)"; return 1; }
  done
}

@test "REQ-480: an ESCAPED BACKSLASH ends the value, so the command that follows is not git" {
  # 'FOO=a\\ b git commit' assigns 'a\' and then runs `b` with 'git commit' as
  # ITS arguments — no commit happens, so an allowance is the correct decision,
  # not a bypass. Asserting the decision, not the scanner's internals.
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk

  run guard "$R" 'FOO=a\\ b git commit -m wip'
  [ "$status" -eq 0 ]
  [ "$(log_lines)" -eq 0 ]

  # …and a single-quoted value ending in a literal backslash still hands the
  # command over intact, so it is judged.
  run guard "$R" "FOO='a\\' git commit -m wip"
  [ "$status" -eq 2 ]
}

# ---------------------------------------------------------------------------
# Review round 5 — the fourth instance of the token-boundary class, at path
# arguments, and the generalization that retires the class: one quote- and
# backslash-aware scanner (hook_tokenize) feeds every parsing site.
# ---------------------------------------------------------------------------

@test "REQ-480: a repository path containing a space is judged, however the command names it" {
  # Verified bypasses: `git -C "/tmp/x y/repo" commit` and
  # `cd "/tmp/x y" && git commit` both exited 0 with no log entry, because
  # whitespace tokenization turned the quoted path into fragments, the leader
  # was never 'git', and the whole command was skipped.
  mkdir -p "$WORK/x y"
  R="$WORK/x y/repo"
  mkrepo_default "$R" trunk
  OUTSIDE="$WORK"          # judge from a cwd that is NOT the repo

  for cmd in \
    "git -C \"$R\" commit -m wip" \
    "cd \"$R\" && git commit -m wip" \
    "cd \"$WORK/x y\" && cd repo && git commit -m wip" \
    "cd $WORK/x\\ y/repo && git commit -m wip" \
    "git --git-dir=\"$R/.git\" commit -m wip" \
    "git --work-tree=\"$R\" --git-dir=\"$R/.git\" commit -m wip" \
    "git -C \"$R\" push origin trunk" \
    "git -C '$R' push"
  do
    run guard "$OUTSIDE" "$cmd"
    [ "$status" -eq 2 ] || { echo "expected denial for: $cmd (got $status)"; return 1; }
  done

  git -C "$R" switch -q -c feat/thing
  for cmd in \
    "git -C \"$R\" commit -m wip" \
    "cd \"$R\" && git commit -m wip" \
    "cd $WORK/x\\ y/repo && git commit -m wip" \
    "git --git-dir=\"$R/.git\" commit -m wip" \
    "git -C \"$R\" push -u origin feat/thing"
  do
    run guard "$OUTSIDE" "$cmd"
    [ "$status" -eq 0 ] || { echo "expected allowance for: $cmd (got $status)"; return 1; }
  done
}

@test "REQ-480: a shell operator inside a quoted value does not split the command" {
  # `FOO="a; b" git commit` used to be cut at the quoted ';', leaving a second
  # fragment whose leader was not git — the same skip, one layer up from the
  # token scanner.
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk

  run guard "$R" 'FOO="a; b" git commit -m x'
  [ "$status" -eq 2 ]
  run guard "$R" 'git commit -m "message with && and ; in it"'
  [ "$status" -eq 2 ]

  # …and the converse: a quoted operator inside a NON-git command must not
  # manufacture a git command out of the tail. This was a live false positive.
  run guard "$R" 'echo "x && git commit"'
  [ "$status" -eq 0 ]
  run guard "$R" 'echo "deploy; git push origin trunk"'
  [ "$status" -eq 0 ]
}

@test "REQ-480: a redirection before the command, or between git and its subcommand, is seen through" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk

  run guard "$R" "> $WORK/out git commit -m x"
  [ "$status" -eq 2 ]
  run guard "$R" "git 2>&1 commit -m x"
  [ "$status" -eq 2 ]
  run guard "$R" "git commit -m x > $WORK/out 2>&1"
  [ "$status" -eq 2 ]
  run guard "$R" "git status > $WORK/out 2>&1"
  [ "$status" -eq 0 ]
}

@test "the command scanner tokenizes like a shell, and is the only one" {
  # Guards the generalization itself: one scanner, and no caller re-parsing.
  run grep -c "read -r -a words" "${REPO_ROOT}/home/hooks/guard-default-branch.sh"
  [ "$status" -ne 0 ]
  run grep -rc "hook_unquote" "${REPO_ROOT}/home/hooks"
  [ "$status" -ne 0 ]

  run bash -c ". '${REPO_ROOT}/home/hooks/lib.sh'
    hook_tokenize 'git -C \"/tmp/x y/repo\" commit -m \"a && b\"'
    printf '%s|' \"\${HOOK_TOKENS[@]}\""
  [ "$status" -eq 0 ]
  [ "$output" = "git|-C|/tmp/x y/repo|commit|-m|a && b|" ]
}

@test "REQ-480: a large DENSE command is judged promptly, and still judged correctly" {
  # Past the hook timeout a killed hook is a SILENT fail-open on exactly the
  # largest commands, so these bounds are a correctness property, not a
  # benchmark. The fixture is deliberately DENSE — ~2300 short lines rather than
  # one long token — because that is the shape that hurt: cost scaled with the
  # NUMBER of tokens, not their length (60 KB took ~32s, then ~15s, before the
  # window fixed the per-read walk). Bounds are generous; they assert "not
  # quadratic", nothing finer. They bound the guard's CPU time, not the wall
  # clock (AB#881): a loaded host slows the clock, not the work. Each input is
  # encoded before the measurement, so jq's share is not counted. A guard that
  # WAITS is caught only by the hang guard, which kills it at
  # GATE_HOOKS_HANG_S (gate-hooks-helpers.bash): $killed is asserted 0.
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk

  dense=""
  for i in $(seq 1 2300); do dense="$dense- item line number $i"$'\n'; done
  [ "${#dense}" -gt 45000 ]   # ~2300 boundaries, ~50 KB — the shape that hurt

  # (a) no git, no quote, no backslash: never scanned at all
  guard_input "$(printf 'cat > %s/notes.md <<EOF\n%sEOF\n' "$WORK" "$dense")" >"$WORK/in.json"
  _cpu_run "$WORK/in.json" guard_hook "$R"
  echo "(a) status=$status cpu=${cpu}ms wall=${wall}s killed=$killed"
  [ "$killed" -eq 0 ]
  [ "$cpu" -lt 5000 ]
  [ "$status" -eq 0 ]

  # (b) the same size, but quote-bearing (an apostrophe in prose is ordinary),
  #     so it takes the full scan
  guard_input "$(printf 'cat > %s/notes.md <<EOF\n%sEOF\n' "$WORK" "${dense//item/it\'s}")" >"$WORK/in.json"
  _cpu_run "$WORK/in.json" guard_hook "$R"
  echo "(b) status=$status cpu=${cpu}ms wall=${wall}s killed=$killed"
  [ "$killed" -eq 0 ]
  [ "$cpu" -lt 10000 ]
  [ "$status" -eq 0 ]

  # (c) a large GIT command on the default branch is still denied, not lost
  big="$(head -c 60000 /dev/zero | tr '\0' 'y')"
  guard_input "git commit -m \"$big\"" >"$WORK/in.json"
  _cpu_run "$WORK/in.json" guard_hook "$R"
  echo "(c) status=$status cpu=${cpu}ms wall=${wall}s killed=$killed"
  [ "$killed" -eq 0 ]
  [ "$cpu" -lt 10000 ]
  [ "$status" -eq 2 ]
}

@test "REQ-480: the prefilter never skips a command that could assemble 'git'" {
  # A command whose bytes cannot spell the token `git` is decided without
  # parsing. That is only sound because assembling `git` from other bytes
  # requires a quote or a backslash — every such form still reaches the scanner,
  # and still denies. These four are the adversarial cases the shortcut is
  # judged against.
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk

  for cmd in \
    'gi\t commit -m x' \
    'gi""t commit -m x' \
    "gi''t commit -m x" \
    'g"i"t commit -m x' \
    'gi\t push origin trunk' \
    '/usr/bin/git commit -m x'
  do
    run guard "$R" "$cmd"
    [ "$status" -eq 2 ] || { echo "prefilter skipped a real git command: $cmd (got $status)"; return 1; }
  done

  # …and the shapes it legitimately shortcuts are still allowed.
  for cmd in \
    'cat > /tmp/notes.md <<EOF' \
    'make build && ./run.sh' \
    'echo hello world'
  do
    run guard "$R" "$cmd"
    [ "$status" -eq 0 ] || { echo "expected allowance for: $cmd (got $status)"; return 1; }
  done
}

@test "the scanner consumes runs, and consuming them changes no token" {
  # Differential guard: the run-based scan must agree with a per-character
  # reference on every quoting shape, in all three states, including tokens
  # longer than one scan window.
  ref="$WORK/ref.sh"
  sed 's/^HOOK_SCAN_CHUNK=.*/HOOK_SCAN_CHUNK=1/' "${REPO_ROOT}/home/hooks/lib.sh" >"$ref"

  pad="$(head -c 2000 /dev/zero | tr '\0' 'y')"
  while IFS= read -r probe; do
    [ -n "$probe" ] || continue
    a="$(bash -c ". '$ref'; hook_tokenize \"\$1\"; printf '%s|' \${HOOK_TOKENS[@]+\"\${HOOK_TOKENS[@]}\"}" _ "$probe")"
    b="$(bash -c ". '${REPO_ROOT}/home/hooks/lib.sh'; hook_tokenize \"\$1\"; printf '%s|' \${HOOK_TOKENS[@]+\"\${HOOK_TOKENS[@]}\"}" _ "$probe")"
    [ "$a" = "$b" ] || { echo "window-size changed tokenization of: $probe"; echo "  chunk=1: $a"; echo "  default: $b"; return 1; }
  done <<EOF
git -C "/tmp/x y/repo" commit -m wip
FOO="a; b" git commit -m x
FOO=a\\ b git commit
git commit -m 'single quoted; value'
git commit -m "escaped \\" quote" && git push
git commit -m $pad end
git commit -m "$pad" end
git commit -m '$pad' end
EOF
}
