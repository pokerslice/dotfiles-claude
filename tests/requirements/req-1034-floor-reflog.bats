#!/usr/bin/env bats
#
# AB#1068, round 3: every reflog and HEAD git keeps (supporting).
#
# One of the tests/requirements/req-1034-*.bats files (AB#1099 split the one
# req-1034.bats by area so the bar's --jobs pool runs them in parallel). The
# setup, the target-repository helpers and every helper more than one file uses
# are in tests/lib/req-1034.bash.

load '../lib/req-1034'

# ---------------------------------------------------------------------------
# AB#1068, round 3 — every reflog and HEAD git keeps is read whichever worktree
# --repo names, a reflog that cannot be read is a refusal, and a commit a ref was
# moved off is read against that ref's own value. Same Given as round 2
# (req-1034-floor-refs.bats): the governed rung was committed (GOV), the work
# tree carries the lowered declaration with no record, the marker is present.
# ---------------------------------------------------------------------------

# main_loses_gov — the main worktree's HEAD is moved off GOV and no branch holds
# it: GOV is left in the main worktree's HEAD reflog alone. `other` keeps one
# ref at the commit before it, so that a detached HEAD with nothing else is not
# what refuses.
main_loses_gov() {
  git -C "$TARGET" branch -q other HEAD~1
  git -C "$TARGET" checkout -q --detach
  git -C "$TARGET" branch -q -D "$BRANCH"
  git -C "$TARGET" checkout -q --detach HEAD~1
  [ -z "$(git -C "$TARGET" for-each-ref --format='%(objectname)' | grep -F "$GOV" || true)" ]
}

@test "hardening (supporting, proves no scenario): from a linked worktree, the main worktree's HEAD reflog holds the floor when no ref and no other reflog does (R8, SR-7)" {
  floor_history
  git -C "$TARGET" worktree add -q --detach "${BATS_TEST_TMPDIR}/wt" HEAD~1
  main_loses_gov
  rm -rf "$TARGET/.git/logs/refs"
  local main="$TARGET"
  TARGET="${BATS_TEST_TMPDIR}/wt"
  lowered_in_tree
  assert_lowering_refused
  rec check --repo "$TARGET" --rung adopting
  grep -qF "$GOV" <<<"$output"
  # the same answer from the main worktree
  TARGET="$main"
  lowered_in_tree
  assert_lowering_refused
}

@test "hardening (supporting, proves no scenario): with the reftable backend, the main worktree's HEAD reflog holds the floor from a linked worktree and when the main HEAD is unborn (R8, SR-7)" {
  git init -q --ref-format=reftable "${BATS_TEST_TMPDIR}/probe" 2>/dev/null || skip "this git has no reftable backend"
  mkdir -p "$TARGET"
  git -C "$TARGET" init -q --ref-format=reftable
  floor_history
  git -C "$TARGET" worktree add -q --detach "${BATS_TEST_TMPDIR}/wt" HEAD~1
  main_loses_gov
  local main="$TARGET"
  TARGET="${BATS_TEST_TMPDIR}/wt"
  lowered_in_tree
  assert_lowering_refused
  # an unborn main HEAD: its reflog is not shown by `git reflog show`
  TARGET="$main"
  git -C "$TARGET" checkout -q --orphan fresh
  lowered_in_tree
  assert_lowering_refused
}

# reftable_target — $TARGET is a reftable repository, or the test is skipped.
reftable_target() {
  git init -q --ref-format=reftable "${BATS_TEST_TMPDIR}/probe" 2>/dev/null || skip "this git has no reftable backend"
  mkdir -p "$TARGET"
  git -C "$TARGET" init -q --ref-format=reftable
}

@test "hardening (supporting, proves no scenario): a brand-new reftable repository, which has no reflog at all, is not refused for having none (R12, SR-17)" {
  reftable_target
  mk_target
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 0 ] || { echo "check exited $status: $output" >&2; return 1; }
  onboard adopting
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  rung_is adopting
}

@test "hardening (supporting, proves no scenario): a reftable repository that keeps no reflog (core.logAllRefUpdates=false, or migrated with --no-reflog) is judged as the files backend judges it: at its floor, unchanged (R12, SR-17)" {
  local files="${BATS_TEST_TMPDIR}/files" fout
  # the files backend, no reflog kept: the answer to match
  TARGET="$files"
  mk_target
  git -C "$TARGET" config core.logAllRefUpdates false
  floor_history
  [ ! -e "$TARGET/.git/logs" ]
  rec check --repo "$TARGET" --rung governed
  [ "$status" -eq 0 ] || { echo "files: check exited $status: $output" >&2; return 1; }
  fout="$output"
  # the reftable backend, no reflog kept
  TARGET="${BATS_TEST_TMPDIR}/target"
  reftable_target
  mk_target
  git -C "$TARGET" config core.logAllRefUpdates false
  floor_history
  [ -z "$(git -C "$TARGET" reflog show --all)" ]
  rec check --repo "$TARGET" --rung governed
  [ "$status" -eq 0 ] || { echo "reftable: check exited $status: $output" >&2; return 1; }
  grep -qF 'unchanged' <<<"$output"
  [ "$(printf '%s' "$output" | sed -e "s|$TARGET|T|g" -e 's/at [0-9TZ:-]*)/at X)/')" = "$(printf '%s' "$fout" | sed -e "s|$files|T|g" -e 's/at [0-9TZ:-]*)/at X)/')" ] \
    || { echo "files: $fout / reftable: $output" >&2; return 1; }
  # and the floor still holds there, from the committed history alone
  lowered_in_tree
  assert_lowering_refused
}

@test "hardening (supporting, proves no scenario): a reftable repository migrated with --no-reflog is judged as one that keeps none (R12, SR-17)" {
  floor_history
  git -C "$TARGET" refs migrate --ref-format=reftable --no-reflog 2>/dev/null || skip "this git cannot migrate with --no-reflog"
  [ "$(git -C "$TARGET" rev-parse --show-ref-format)" = reftable ]
  [ -z "$(git -C "$TARGET" reflog show --all)" ]
  rec check --repo "$TARGET" --rung governed
  [ "$status" -eq 0 ] || { echo "check exited $status: $output" >&2; return 1; }
  lowered_in_tree
  assert_lowering_refused
}

@test "hardening (supporting, proves no scenario): on reftable only 'nothing to walk' is no reflog — any other failure of the reflog walk is still a refusal (SR-8, R12, exit 1)" {
  reftable_target
  mk_target
  git -C "$TARGET" config core.logAllRefUpdates false
  floor_history
  lowered_in_tree
  local bin="${BATS_TEST_TMPDIR}/walkbin" real before body
  real="$(command -v git)"
  mkdir -p "$bin"
  before="$(snapshot)"
  # a walk that fails the way git fails; one that exits 129 without git's usage (a signal)
  for body in 'echo "fatal: injected failure" >&2; exit 128' 'exit 129' 'echo "usage: not the one" >&2; exit 129'; do
    printf '#!/bin/sh\nfor a in "$@"; do if [ "$a" = --reflog ]; then %s; fi; done\nexec "%s" "$@"\n' "$body" "$real" >"$bin/git"
    chmod +x "$bin/git"
    PATH="$bin:$PATH" run bash "$RECORD_SH" check --repo "$TARGET" --rung adopting
    [ "$status" -eq 1 ] || { echo "check exited $status ($body): $output" >&2; return 1; }
    PATH="$bin:$PATH" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
    [ "$status" -eq 1 ] || { echo "set-rung exited $status ($body): $output" >&2; return 1; }
    [ "$(snapshot)" = "$before" ]
    [ ! -e "$(rec_file)" ]
  done
}

@test "hardening (supporting, proves no scenario): a worktree's own HEAD reflog holds the floor when --repo is another linked worktree (SR-7)" {
  floor_history
  git -C "$TARGET" worktree add -q --detach "${BATS_TEST_TMPDIR}/wt-a" HEAD
  git -C "$TARGET" worktree add -q --detach "${BATS_TEST_TMPDIR}/wt-b" HEAD~1
  git -C "${BATS_TEST_TMPDIR}/wt-a" reset -q --hard HEAD~1
  git -C "$TARGET" checkout -q --detach HEAD~1
  git -C "$TARGET" branch -q other HEAD
  git -C "$TARGET" branch -q -D "$BRANCH"
  rm -rf "$TARGET/.git/logs/HEAD" "$TARGET/.git/logs/refs"
  TARGET="${BATS_TEST_TMPDIR}/wt-b"
  lowered_in_tree
  assert_lowering_refused
}

# unreadable — run the check from a state where GOV is in the reflogs alone, with
# one reflog path made unreadable by chmod; restore it before asserting.
unreadable_setup() {
  floor_history
  git -C "$TARGET" reset -q --hard HEAD~1
  lowered_in_tree
  [ "$(id -u)" -ne 0 ] || skip "root reads what chmod 000 hides"
}

@test "hardening (supporting, proves no scenario): a reflog directory git cannot list is a refusal, never a floor of zero (SR-8, exit 1, nothing written)" {
  unreadable_setup
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  chmod 000 "$TARGET/.git/logs"
  rec check --repo "$TARGET" --rung adopting
  local s1="$status" o1="$output"
  rec set-rung --repo "$TARGET" --rung adopting
  local s2="$status"
  chmod 755 "$TARGET/.git/logs"
  [ "$s1" -eq 1 ] || { echo "check exited $s1: $o1" >&2; return 1; }
  [ "$s2" -eq 1 ]
  grep -qi 'reflog' <<<"$o1"
  [ ! -e "$(rec_file)" ]
}

@test "hardening (supporting, proves no scenario): a reflog file git cannot read is a refusal, not an empty reflog (SR-8, exit 1)" {
  unreadable_setup
  chmod 000 "$TARGET/.git/logs/HEAD" "$TARGET/.git/logs/refs/heads/$BRANCH"
  rec check --repo "$TARGET" --rung adopting
  local s1="$status" o1="$output"
  chmod 644 "$TARGET/.git/logs/HEAD" "$TARGET/.git/logs/refs/heads/$BRANCH"
  [ "$s1" -eq 1 ] || { echo "check exited $s1: $o1" >&2; return 1; }
  grep -qi 'reflog' <<<"$o1"
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
}

@test "hardening (supporting, proves no scenario): a reflog that names a commit the repository does not hold is a refusal, not a commit left out (SR-8, exit 1)" {
  floor_history
  git -C "$TARGET" reset -q --hard HEAD~1
  lowered_in_tree
  local obj="$TARGET/.git/objects/${GOV:0:2}/${GOV:2}"
  [ -f "$obj" ]
  mv "$obj" "${BATS_TEST_TMPDIR}/gov.obj"
  assert_refused_exit 1
  rec check --repo "$TARGET" --rung adopting
  grep -qF "${GOV:0:12}" <<<"$output"
  mv "${BATS_TEST_TMPDIR}/gov.obj" "$obj"
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
}

@test "hardening (supporting, proves no scenario): a reflog line git does not write is a refusal, not a line skipped (SR-8, exit 1)" {
  floor_history
  git -C "$TARGET" reset -q --hard HEAD~1
  lowered_in_tree
  printf 'this is not a reflog line\n' >>"$TARGET/.git/logs/HEAD"
  assert_refused_exit 1
}

# failing_git SUBCOMMAND — a git first on PATH that fails (status 128) when the
# arguments hold SUBCOMMAND as a word, and is git otherwise.
failing_git() {
  local real bin="${BATS_TEST_TMPDIR}/failbin"
  real="$(command -v git)"
  mkdir -p "$bin"
  cat >"$bin/git" <<EOF
#!/bin/sh
for a in "\$@"; do
  if [ "\$a" = "$1" ]; then echo "fatal: injected failure of $1" >&2; exit 128; fi
done
exec "$real" "\$@"
EOF
  chmod +x "$bin/git"
  printf '%s' "$bin"
}

@test "hardening (supporting, proves no scenario): a git that cannot list the objects does not make a repository that holds commits a brand-new one (SR-8, exit 1)" {
  floor_history
  git -C "$TARGET" checkout -q --orphan fresh
  git -C "$TARGET" branch -q -D "$BRANCH"
  rm -rf "$TARGET/.git/logs"
  lowered_in_tree
  local bin before; bin="$(failing_git --batch-all-objects)"
  before="$(snapshot)"
  PATH="$bin:$PATH" run bash "$RECORD_SH" check --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ] || { echo "check exited $status: $output" >&2; return 1; }
  PATH="$bin:$PATH" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  [ "$(snapshot)" = "$before" ]
  [ ! -e "$(rec_file)" ]
}

@test "hardening (supporting, proves no scenario): a ref storage format this script cannot read the reflogs of is a refusal, not 'no reflog files' (SR-8, exit 1)" {
  floor_history
  git -C "$TARGET" reset -q --hard HEAD~1
  lowered_in_tree
  local bin="${BATS_TEST_TMPDIR}/fmtbin" real before
  real="$(command -v git)"
  mkdir -p "$bin"
  printf '#!/bin/sh\nfor a in "$@"; do if [ "$a" = --show-ref-format ]; then echo someday; exit 0; fi; done\nexec "%s" "$@"\n' "$real" >"$bin/git"
  chmod +x "$bin/git"
  before="$(snapshot)"
  PATH="$bin:$PATH" run bash "$RECORD_SH" check --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ] || { echo "check exited $status: $output" >&2; return 1; }
  grep -qF 'someday' <<<"$output"
  PATH="$bin:$PATH" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  [ "$(snapshot)" = "$before" ]
}

@test "hardening (supporting, proves no scenario): a stash and a detached HEAD on it do not clear a commit a branch was reset off — the branch's own reflog holds it (SR-9, exit 3)" {
  floor_history
  declare_posture adopting
  rm "$(rec_file)"
  git -C "$TARGET" -c user.email=o@example.invalid -c user.name=o stash push -q
  git -C "$TARGET" reset -q --hard HEAD~1
  git -C "$TARGET" checkout -q --detach 'stash@{0}'
  mark
  assert_lowering_refused
  rec check --repo "$TARGET" --rung adopting
  grep -qF "$GOV" <<<"$output"
}

@test "hardening (supporting, proves no scenario): a lowering committed on another branch does not clear a commit this branch was reset off (SR-9, exit 3)" {
  floor_history
  git -C "$TARGET" checkout -q -b side
  rm "$(rec_file)"
  declare_posture adopting
  commit_all
  git -C "$TARGET" checkout -q "$BRANCH"
  git -C "$TARGET" reset -q --hard HEAD~1
  mark
  assert_lowering_refused
  # the lowering lands on the branch that held the rung: now the floor falls
  git -C "$TARGET" merge -q --ff-only side
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# forge_commit_graph CHILD PARENT — write a commit-graph of the two commits and
# patch CHILD's first parent to PARENT (a link the objects do not hold).
forge_commit_graph() {
  local graph="$TARGET/.git/objects/info/commit-graph" i n off cdat="" ids idx_c idx_p
  git -C "$TARGET" commit-graph write --stdin-commits <<<"$1
$2" 2>/dev/null
  [ -f "$graph" ] || return 1
  n="$(od -An -tu1 -j6 -N1 "$graph" | tr -d ' ')"
  for ((i = 0; i < n; i++)); do
    if [ "$(od -An -c -j$((8 + i * 12)) -N4 "$graph" | tr -d ' ')" = CDAT ]; then
      off="$(od -An -tx1 -j$((8 + i * 12 + 4)) -N8 "$graph" | tr -d ' \n')"
      cdat=$((16#$off))
    fi
  done
  [ -n "$cdat" ] || return 1
  ids="$(printf '%s\n%s\n' "$1" "$2" | LC_ALL=C sort)"
  idx_c="$(grep -n "^$1\$" <<<"$ids" | cut -d: -f1)"; idx_c=$((idx_c - 1))
  idx_p="$(grep -n "^$2\$" <<<"$ids" | cut -d: -f1)"; idx_p=$((idx_p - 1))
  chmod u+w "$graph"   # git writes it read-only
  printf "$(printf '\\%03o\\%03o\\%03o\\%03o' 0 0 0 "$idx_p")" \
    | dd of="$graph" bs=1 seek=$((cdat + idx_c * 36 + 20)) conv=notrunc 2>/dev/null
}

@test "hardening (supporting, proves no scenario): a commit-graph that links a commit to the one a branch was reset off does not hide it — the cache is not read (SR-10, exit 3)" {
  floor_history
  local a; a="$(git -C "$TARGET" rev-parse HEAD~1)"
  git -C "$TARGET" reset -q --hard HEAD~1
  forge_commit_graph "$a" "$GOV" || skip "could not forge a commit-graph with this git"
  # the forgery works on what git trusts: a walk from the old root now reaches GOV
  [ "$(git -C "$TARGET" rev-list "$a" | grep -c .)" -eq 2 ] || skip "this git does not trust the forged commit-graph"
  lowered_in_tree
  assert_lowering_refused
}

@test "hardening (supporting, proves no scenario): a GIT_REF_PARANOIA the caller exports does not make git forgive a ref it cannot read (SR-11, exit 1)" {
  committed_governed
  printf 'not an object id\n' >"$TARGET/.git/refs/heads/junk"
  mark
  local before; before="$(snapshot)"
  GIT_REF_PARANOIA=0 run bash "$RECORD_SH" check --repo "$TARGET" --rung governed
  [ "$status" -eq 1 ] || { echo "check exited $status: $output" >&2; return 1; }
  grep -qF 'refs/heads/junk' <<<"$output"
  GIT_REF_PARANOIA=0 run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung governed
  [ "$status" -eq 1 ]
  [ "$(snapshot)" = "$before" ]
}

@test "hardening (supporting, proves no scenario): git's own trace variables the caller exports do not turn into a refused ref (SR-11)" {
  floor_history
  lowered_in_tree
  GIT_TRACE=1 GIT_TRACE_SETUP=1 GIT_TRACE_PERFORMANCE=1 run bash "$RECORD_SH" check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ] || { echo "check exited $status: $output" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): every git call that reads the floor turns the derived caches off in its own arguments, above the environment's configuration (SR-10)" {
  floor_history
  lowered_in_tree
  git_calls_of_check >/dev/null
  local without
  without="$(grep -E ' (cat-file|diff-tree|for-each-ref|rev-list|worktree|reflog|ls-tree|symbolic-ref) ' "${BATS_TEST_TMPDIR}/gitcalls" \
    | grep -v 'core.commitGraph=false' || true)"
  [ -z "$without" ] || { echo "without the flag: $without" >&2; return 1; }
  grep -qF -- '-c core.multiPackIndex=false' "${BATS_TEST_TMPDIR}/gitcalls"
  grep -qF -- '-c pack.useBitmaps=false' "${BATS_TEST_TMPDIR}/gitcalls"
  # the environment's configuration is below -c: a caller that turns the cache on loses
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.commitGraph GIT_CONFIG_VALUE_0=true \
    git -c core.commitGraph=false config --get core.commitGraph | grep -qx false
}

@test "hardening (supporting, proves no scenario): the header and the docs list the same residuals — what the floor does not close (SR-13)" {
  local f p
  for f in "$RECORD_SH" "$DOCS"; do
    for p in 'core.logAllRefUpdates=false' 'reftable' 'only while something else still holds the commit' \
             'derived' 'forges objects' 'HEAD reflog' 'moved off' \
             'reaches a commit descending from it' 'a stash is a commit' 'git checkout --detach' \
             'counts as a lowering made by a commit' \
             'git worktree remove' 'git worktree prune' 'git remote remove' 'git refs migrate --no-reflog'; do
      tr '\n#' '  ' <"$f" | tr -s ' ' | grep -qF -- "$p" || { echo "$f: does not say '$p'" >&2; return 1; }
    done
  done
}

@test "hardening (supporting, proves no scenario): the refusal says a HEAD reflog holds a commit only until a ref or HEAD reaches a commit descending from it, and that a stash is one (SR-14)" {
  floor_history
  git -C "$TARGET" reset -q --hard HEAD~1
  lowered_in_tree
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  tr '\n' ' ' <<<"$output" | tr -s ' ' | grep -qF 'a stash is a commit' || { echo "$output" >&2; return 1; }
  tr '\n' ' ' <<<"$output" | tr -s ' ' | grep -qF 'reaches a commit descending from it'
}

@test "hardening (supporting, proves no scenario): the header and the docs say plainly that a session that rewrites or deletes every ref and reflog holding the rung can still lower it, and that git does not re-hash what it reads (SR-1, SR-3)" {
  local f
  for f in "$RECORD_SH" "$DOCS"; do
    tr '\n#' '  ' <"$f" | tr -s ' ' | grep -qF 'rewrites or deletes every ref and reflog that holds the rung' || { echo "$f: residual not stated" >&2; return 1; }
    tr '\n#' '  ' <"$f" | tr -s ' ' | grep -qF 'only the process prevents that' || { echo "$f: process not named" >&2; return 1; }
    tr '\n#' '  ' <"$f" | tr -s ' ' | grep -qF 'does not re-hash' || { echo "$f: object forging not stated" >&2; return 1; }
  done
}
