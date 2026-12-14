#!/usr/bin/env bats
#
# AB#1068, round 2: the refs the floor is read from (supporting).
#
# One of the tests/requirements/req-1034-*.bats files (AB#1099 split the one
# req-1034.bats by area so the bar's --jobs pool runs them in parallel). The
# setup, the target-repository helpers and every helper more than one file uses
# are in tests/lib/req-1034.bash.

load '../lib/req-1034'

# ---------------------------------------------------------------------------
# AB#1068, round 2 — the routes by which a session moves, deletes or hides the
# refs the floor is read from, with no commit that lowers anything. Each is the
# Given of the scenario: the governed rung was committed (GOV), the work tree
# carries the lowered declaration with no record, the marker is present.
# ---------------------------------------------------------------------------

@test "hardening (supporting, proves no scenario): resetting the only branch to an earlier commit does not lower the floor — the reflog holds the commit it was moved off, and the refusal names it (SR-1, CR-1)" {
  floor_history
  git -C "$TARGET" reset -q --hard HEAD~1
  lowered_in_tree
  assert_lowering_refused
  rec check --repo "$TARGET" --rung adopting
  grep -qF "$GOV" <<<"$output"
}

@test "hardening (supporting, proves no scenario): with the reftable backend, which keeps no reflog files, resetting the only branch is still read from the reflog (SR-1)" {
  git init -q --ref-format=reftable "${BATS_TEST_TMPDIR}/probe" 2>/dev/null || skip "this git has no reftable backend"
  mkdir -p "$TARGET"
  git -C "$TARGET" init -q --ref-format=reftable
  floor_history
  [ ! -d "$TARGET/.git/logs" ]
  git -C "$TARGET" reset -q --hard HEAD~1
  lowered_in_tree
  assert_lowering_refused
}

@test "hardening (supporting, proves no scenario): moving the only branch with checkout -B to an earlier commit does not lower the floor (SR-1)" {
  floor_history
  git -C "$TARGET" checkout -q -f -B "$BRANCH" HEAD~1
  lowered_in_tree
  assert_lowering_refused
}

@test "hardening (supporting, proves no scenario): a tag on the governed commit holds the floor after the branch is deleted and its reflogs are gone (SR-1)" {
  floor_history
  git -C "$TARGET" tag keep-tag
  git -C "$TARGET" checkout -q --detach HEAD~1
  git -C "$TARGET" branch -q -D "$BRANCH"
  rm -rf "$TARGET/.git/logs"
  lowered_in_tree
  assert_lowering_refused
  rec check --repo "$TARGET" --rung adopting
  grep -qF 'refs/tags/keep-tag' <<<"$output"
}

@test "hardening (supporting, proves no scenario): a remote-tracking branch holds the floor after the origin default is unset, the local branch reset and the reflogs deleted (SR-1)" {
  local origin="${BATS_TEST_TMPDIR}/origin"
  TARGET="$origin"
  floor_history
  TARGET="${BATS_TEST_TMPDIR}/target"
  git clone -q "$origin" "$TARGET"
  git -C "$TARGET" config user.name "Ola Operator"
  git -C "$TARGET" remote set-head origin -d
  git -C "$TARGET" reset -q --hard HEAD~1
  rm -rf "$TARGET/.git/logs"
  lowered_in_tree
  assert_lowering_refused
  rec check --repo "$TARGET" --rung adopting
  grep -qF "refs/remotes/origin/$BRANCH" <<<"$output"
}

@test "hardening (supporting, proves no scenario): another worktree's HEAD holds the floor when no ref and no reflog of this one does (SR-1)" {
  floor_history
  git -C "$TARGET" worktree add -q --detach "${BATS_TEST_TMPDIR}/wt" HEAD
  git -C "$TARGET" reset -q --hard HEAD~1
  rm -rf "$TARGET/.git/logs"
  lowered_in_tree
  assert_lowering_refused
  rec check --repo "$TARGET" --rung adopting
  grep -qF "$GOV" <<<"$output"
}

@test "hardening (supporting, proves no scenario): an orphan branch and the deletion of the last branch leave the reflog to hold the floor (SR-1, SR-2)" {
  floor_history
  git -C "$TARGET" checkout -q --orphan fresh
  git -C "$TARGET" branch -q -D "$BRANCH"
  [ -z "$(git -C "$TARGET" for-each-ref)" ]
  lowered_in_tree
  assert_lowering_refused
}

@test "hardening (supporting, proves no scenario): no ref, no reflog and a repository that holds commits is not a brand-new one (SR-2, exit 1, nothing written)" {
  floor_history
  git -C "$TARGET" checkout -q --orphan fresh
  git -C "$TARGET" branch -q -D "$BRANCH"
  rm -rf "$TARGET/.git/logs"
  [ -z "$(git -C "$TARGET" for-each-ref)" ]
  lowered_in_tree
  assert_refused_exit 1
  rec check --repo "$TARGET" --rung adopting
  grep -qF 'brand-new' <<<"$output"
}

@test "hardening (supporting, proves no scenario): a detached HEAD with nothing else to read is a refusal, not a floor of zero (SR-1, exit 1)" {
  floor_history
  git -C "$TARGET" checkout -q --detach HEAD~1
  git -C "$TARGET" branch -q -D "$BRANCH"
  rm -rf "$TARGET/.git/logs"
  lowered_in_tree
  assert_refused_exit 1
  rec check --repo "$TARGET" --rung adopting
  grep -qF 'detached' <<<"$output"
}

@test "hardening (supporting, proves no scenario): a ref file git ignores as broken hides what it holds, so it is a refusal naming it (SR-1)" {
  committed_governed
  printf 'not an object id\n' >"$TARGET/.git/refs/heads/junk"
  mark
  local before; before="$(snapshot)"
  rec check --repo "$TARGET" --rung governed
  [ "$status" -eq 1 ]
  grep -qF 'refs/heads/junk' <<<"$output"
  rec set-rung --repo "$TARGET" --rung governed
  [ "$status" -eq 1 ]
  [ "$(snapshot)" = "$before" ]
}

@test "hardening (supporting, proves no scenario): a graft file that would make the commit a branch was moved off look like its ancestor is a refusal, nothing written (SR-1)" {
  floor_history
  git -C "$TARGET" reset -q --hard HEAD~1
  mkdir -p "$TARGET/.git/info"
  printf '%s %s\n' "$(git -C "$TARGET" rev-parse HEAD)" "$GOV" >"$TARGET/.git/info/grafts"
  lowered_in_tree
  assert_refused_exit 1
  rec check --repo "$TARGET" --rung adopting
  grep -qF 'graft' <<<"$output"
}

@test "hardening (supporting, proves no scenario): a lowering that is a commit on the branch, with the old commit still in its reflog, is not refused as moved (SR-1)" {
  floor_history
  # The lowering the rule asks for: a commit that edits the declaration and removes the record.
  rm "$(rec_file)"
  declare_posture adopting
  commit_all
  mark
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # Merged work whose branch is gone does not hold the floor either.
  git -C "$TARGET" branch -q side "$GOV"
  git -C "$TARGET" branch -q -D side
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# fast_branches N — N more branches at distinct commits (each adds one file), and
# TAGS tags on GOV, made with one fast-import so setting them up is not the cost.
fast_branches() {
  local i
  {
    for ((i = 1; i <= $1; i++)); do
      printf 'commit refs/heads/bulk%s\ncommitter t <t@example.invalid> 1700000000 +0000\ndata 1\nc\nfrom %s\nM 100644 inline f%s\ndata 1\nx\n\n' "$i" "$GOV" "$i"
    done
    for ((i = 1; i <= ${2:-0}; i++)); do
      printf 'reset refs/tags/t%s\nfrom %s\n\n' "$i" "$GOV"
    done
  } | git -C "$TARGET" fast-import --quiet
}

@test "hardening (supporting, proves no scenario): the git processes one check starts do not grow with the number of branches and tags, and thousands of refs are read (SR-6)" {
  floor_history
  lowered_in_tree
  local few many
  few="$(git_calls_of_check)"
  fast_branches 60 3000
  [ "$(git -C "$TARGET" for-each-ref | wc -l | tr -d ' ')" -ge 3060 ]
  many="$(git_calls_of_check)"
  [ "$few" -eq "$many" ] || { echo "git calls: $few with one branch, $many with 60 branches and 3000 tags" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): every git call that reads the committed floor turns replace refs off in its own arguments, not only in the environment (SR-5)" {
  floor_history
  lowered_in_tree
  git_calls_of_check >/dev/null
  # The reads of the floor all carry the flag; the resolver's and the edit gate's own calls are theirs.
  local without
  without="$(grep -E ' (cat-file|diff-tree|for-each-ref|rev-list|worktree|reflog|ls-tree|symbolic-ref) ' "${BATS_TEST_TMPDIR}/gitcalls" | grep -v 'core.useReplaceRefs=false' || true)"
  [ -z "$without" ] || { echo "without the flag: $without" >&2; return 1; }
  grep -qF -- '-c core.useReplaceRefs=false' "${BATS_TEST_TMPDIR}/gitcalls"
}

@test "hardening (supporting, proves no scenario): a gate.json whose only glob is a newline or a NUL is refused, not called gated while the edit gate protects nothing (SR-4)" {
  mk_target
  mkdir -p "$TARGET/.claude"
  local bad
  for bad in '["\n"]' '["\u0000"]' '["\n\n"]'; do
    printf '{"governance":"regulated","protected":%s}' "$bad" >"$TARGET/.claude/gate.json"
    rec check --repo "$TARGET" --rung regulated
    [ "$status" -eq 1 ] || { echo "protected=$bad: exit $status: $output" >&2; return 1; }
    grep -qF 'cannot be resolved' <<<"$output" || { echo "protected=$bad: $output" >&2; return 1; }
    run bash "$RESOLVER_SH" --repo "$TARGET"
    [ "$status" -ne 0 ]
    grep -qF 'control characters' <<<"$output" || { echo "protected=$bad: $output" >&2; return 1; }
  done
}
