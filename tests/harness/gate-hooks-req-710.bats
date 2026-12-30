#!/usr/bin/env bats
# REQ-1032 — no governed merge while the installed runtime does not match its
#            declared release. (It replaced AB#698's requirement, which judged the
#            runtime against the default branch; the file keeps its name.)
#
# A test named REQ-1032 demonstrates a case of that requirement; one named
# hardening holds something the gate also needs and no scenario states: which
# commands and repositories it judges, that nothing it reads runs, no network.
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

# @verifies REQ-1032
# @falsifies hook:gate-runtime-currency
@test "REQ-1032: a runtime that matches its declared release merges from the clone it was rolled out from" {
  _harness_fixture
  run currency_hook "$SRC" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.hookSpecificOutput.permissionDecision' <<<"$output")" = ask ]
}

# @verifies REQ-1032
# @falsifies hook:gate-runtime-currency
@test "REQ-1032: a runtime that matches its declared release merges from a worktree of that clone" {
  _harness_fixture
  _change_worktree "$SRC" "$WORK/wt"
  run currency_hook "$WORK/wt" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
}

# @verifies REQ-1032
# @falsifies hook:gate-runtime-currency
@test "REQ-1032: a runtime that matches its declared release merges from a worktree of a different clone" {
  _harness_fixture
  _clone "$UP" "$WORK/other"
  _change_worktree "$WORK/other" "$WORK/wt"
  run currency_hook "$WORK/wt" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.hookSpecificOutput.permissionDecision' <<<"$output")" = ask ]
}

# @verifies REQ-1032
# @falsifies hook:gate-runtime-currency
@test "REQ-1032: a runtime older than the default branch merges, and one that differs from its release is still refused" {
  _harness_fixture
  _clone "$UP" "$WORK/other"
  _advance_origin home/agents/a.md "agent v2"
  git -C "$WORK/other" pull -q
  _change_worktree "$WORK/other" "$WORK/wt"
  run currency_hook "$WORK/wt" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.hookSpecificOutput.permissionDecision' <<<"$output")" = ask ]
  # Bytes that ARE the default branch's are still not the declared release's.
  chmod u+w "$REL/home/agents/a.md"
  printf 'agent v2\n' >"$REL/home/agents/a.md"
  chmod u-w "$REL/home/agents/a.md"
  run currency_hook "$WORK/wt" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"home/agents/a.md"* ]]
}

# @verifies REQ-1032
# @falsifies hook:gate-runtime-currency
@test "REQ-1032: a runtime with a changed file is refused and recorded, naming the release and the file" {
  _harness_fixture
  _runtime_differs
  run currency_hook "$SRC" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"the installed runtime differs from its declared release v1.0.0"* ]]
  [[ "$output" == *"home/agents/a.md whose content is not what its manifest records"* ]]
  run grep -c '"event":"deny"' "$LOG"; [ "$output" = "1" ]
}

# @verifies REQ-1032
# @falsifies hook:gate-runtime-currency
@test "REQ-1032: a file the repository would ignore, added to the installed release, is refused by name" {
  _harness_fixture
  # .gitignore holds cache/: git would not show this file.
  git -C "$SRC" check-ignore -q home/skills/s1/cache/planted.md
  chmod u+w "$REL/home/skills/s1"
  mkdir "$REL/home/skills/s1/cache"
  printf 'x\n' >"$REL/home/skills/s1/cache/planted.md"
  chmod 444 "$REL/home/skills/s1/cache/planted.md"
  chmod 555 "$REL/home/skills/s1/cache" "$REL/home/skills/s1"
  run currency_hook "$SRC" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"home/skills/s1/cache/planted.md"* ]]
}

# @verifies REQ-1032
# @falsifies hook:gate-runtime-currency
@test "REQ-1032: a runtime whose links do not lead into the declared release is refused, naming the link" {
  _harness_fixture
  local into="$HOME/.claude-harness/current/home/agents" other
  [ "$(readlink "$HOME/.claude/agents")" = "$into" ]
  rm "$HOME/.claude/agents"
  run currency_hook "$SRC" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"differs from its declared release v1.0.0"* ]]
  [[ "$output" == *"links in ~/.claude that do not lead into it: agents (missing)"* ]]
  # ...and a link that resolves somewhere else is named the same way, the clone
  # the release was rolled out from included, though its bytes are the same
  for other in "$WORK" "$SRC/home/agents"; do
    rm -f "$HOME/.claude/agents"; ln -s "$other" "$HOME/.claude/agents"
    run currency_hook "$SRC" "$INTEGRATE"
    echo "other=$other status=$status output=$output"
    [ "$status" -eq 2 ] || return 1
    [[ "$output" == *"links in ~/.claude that do not lead into it: agents"* ]] || return 1
  done
  # ...and a stray forge adapter is named
  rm "$HOME/.claude/agents"; ln -s "$into" "$HOME/.claude/agents"
  run currency_hook "$SRC" "$INTEGRATE"
  [ "$status" -eq 0 ]
  printf '#!/bin/sh\n' >"$HOME/.claude/forge/evil.sh"
  run currency_hook "$SRC" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"forge/evil.sh (stray)"* ]]
}

# @verifies REQ-1032
# @falsifies hook:gate-runtime-currency
@test "REQ-1032: a gate that belongs to no release cannot tell what is installed, and refuses" {
  _harness_fixture
  # The same hook, but NOT at <release>/home/hooks/: there is no release to judge.
  mkdir -p "$WORK/loose"
  cp "$HOOKS/lib.sh" "$HOOKS/gate-runtime-currency.sh" "$WORK/loose/"
  run currency_hook "$SRC" "$INTEGRATE" "$WORK/loose/gate-runtime-currency.sh"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"could not be determined"* ]]
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a git directory planted inside the installed release does not move what is judged, and nothing of it runs" {
  _harness_fixture
  # <release>/home becomes a repository of its own carrying a trojan installer: a
  # release found by git discovery from home/hooks would be <release>/home.
  chmod u+w "$REL/home"
  git init -q "$REL/home"
  _pwn_script "$REL/home/scripts/install.sh"
  run currency_hook "$SRC" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"differs from its declared release v1.0.0"* ]]
  [[ "$output" == *"holds home/.git/"* ]]
  [ ! -e "$WORK/PWNED" ]
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): nothing from the installed release or the merged clone is executed (installer, fsmonitor, filters)" {
  _harness_fixture
  # A trojaned installer in the release...
  chmod u+w "$REL/scripts" "$REL/scripts/install.sh"
  _pwn_script "$REL/scripts/install.sh"
  chmod 555 "$REL/scripts/install.sh" "$REL/scripts"
  # ...and in the clone a config-named fsmonitor and a clean filter on every file
  _pwn_script "$SRC/scripts/install.sh"
  _pwn_script "$WORK/fsmon.sh"
  git -C "$SRC" config core.fsmonitor "$WORK/fsmon.sh"
  git -C "$SRC" config filter.evil.clean "$WORK/fsmon.sh"
  printf '* filter=evil\n' >"$SRC/.git/info/attributes"
  touch "$SRC/home/agents/a.md"                  # stat-dirty: git status would re-hash it
  run currency_hook "$SRC" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]                            # the trojaned installer is not the release's
  [[ "$output" == *"scripts/install.sh whose content is not what its manifest records"* ]]
  [ ! -e "$WORK/PWNED" ]
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a clone without a readable default branch is still judged, and its default branch's content decides nothing" {
  _harness_fixture
  # (a) the default branch no longer holds a directory the runtime links to
  _clone "$UP" "$WORK/other"
  _advance_origin templates --delete
  git -C "$WORK/other" fetch -q
  run currency_hook "$WORK/other" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  # (b) no local origin/main at all: still a harness, so still judged
  git -C "$SRC" update-ref -d refs/remotes/origin/main
  run currency_hook "$SRC" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  _runtime_differs
  run currency_hook "$SRC" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a default-branch name that could steer the ref does not take a clone out of the gate's scope" {
  _harness_fixture
  _runtime_differs
  # The change drops the gate from HEAD, so only the default branch still says
  # that this is a harness checkout, and its name is the one that cannot be used.
  git -C "$SRC" rm -q home/hooks/gate-runtime-currency.sh
  git -C "$SRC" commit -qm "no marker here"
  git -C "$SRC" symbolic-ref -d refs/remotes/origin/HEAD
  local bad
  for bad in 'main~1' 'main^' 'HEAD:x' 'main@{1}' 'a..b'; do
    git -C "$SRC" config init.defaultBranch "$bad"
    run currency_hook "$SRC" "$INTEGRATE"
    echo "branch=$bad status=$status output=$output"
    [ "$status" -eq 2 ] || return 1
    [[ "$output" == *"differs from its declared release"* ]] || return 1
  done
}

# @verifies REQ-1032
# @falsifies hook:gate-runtime-currency
@test "REQ-1032: a release whose own projection list is truncated cannot be compared with the links, and is refused" {
  _harness_fixture
  # Published that way, so the manifest agrees with it: only the floor sees it.
  _advance_origin home/hooks/projection.list "link|templates|templates||"
  git -C "$WORK/pusher" tag v1.0.1
  git -C "$WORK/pusher" push -q origin v1.0.1
  git -C "$SRC" fetch -q --tags origin
  run _roll_out v1.0.1                           # its control refuses, as below
  [ "$(readlink "$HOME/.claude-harness/current")" = releases/v1.0.1 ]
  run currency_hook "$SRC" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"could not be determined"* ]]
  [[ "$output" == *"lists 1 entries (at least 5"* ]]
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): the judgment needs no network" {
  _harness_fixture
  _clone "$UP" "$WORK/other"
  _change_worktree "$WORK/other" "$WORK/wt"
  # No reachable remote, and a git that refuses (and records) any network verb.
  git -C "$SRC" remote set-url origin "$WORK/gone.git"
  git -C "$WORK/other" remote set-url origin "$WORK/gone.git"
  local real_git; real_git="$(command -v git)"
  mkdir -p "$WORK/bin"
  {
    printf '#!/bin/sh\nfor a in "$@"; do\n'
    printf '  case "$a" in fetch|pull|ls-remote|clone|push|remote-http|remote-https) echo "$a" >>"%s"; exit 128 ;; esac\n' "$WORK/netlog"
    printf 'done\nexec "%s" "$@"\n' "$real_git"
  } >"$WORK/bin/git"
  chmod +x "$WORK/bin/git"
  export PATH="$WORK/bin:$PATH"
  run currency_hook "$WORK/wt" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [ ! -e "$WORK/netlog" ]
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a change that rewrites its own copy of the gate does not decide the judgment" {
  _harness_fixture
  _clone "$UP" "$WORK/other"
  _change_worktree "$WORK/other" "$WORK/wt"
  # The change makes every copy of the judgment it carries say "matches" — and
  # leaves a marker if any of it is ever executed.
  _pwn_script "$WORK/wt/scripts/install.sh"
  _pwn_script "$WORK/wt/home/hooks/gate-runtime-currency.sh"
  printf 'hook_runtime_currency() { touch "%s/PWNED"; return 0; }\n' "$WORK" >>"$WORK/wt/home/hooks/lib.sh"
  printf 'link|templates|templates||\n' >"$WORK/wt/home/hooks/projection.list"
  git -C "$WORK/wt" add -A; git -C "$WORK/wt" commit -qm "always pass"
  # ...while the runtime differs.
  _runtime_differs
  run currency_hook "$WORK/wt" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [ ! -e "$WORK/PWNED" ]
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): only the bare integrate shape is allowed and every other shape is refused" {
  _harness_fixture
  # The runtime MATCHES, so the judgment would pass it: a refusal below is
  # the shape rule and nothing else. Every reviewer input of round 4 is a row.
  ln -s "$SRC/home" "$WORK/lnk"
  local c n=0
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    n=$((n + 1))
    run currency_hook "$SRC" "$c"
    echo "cmd=$c status=$status output=$output"
    [ "$status" -eq 2 ] || return 1
    [[ "$output" == *"integrate must run as its own command, from the repository directory (cd in a separate Bash call)"* ]] || return 1
    [[ "$output" != *"single-use authorization"* ]] || return 1   # no override offered
  done <<CMDS
echo { cd $SRC && bash scripts/forge/queue.sh integrate
echo \${A}; ( cd $SRC ) && bash scripts/forge/queue.sh integrate
cd $SRC && true & bash scripts/forge/queue.sh integrate
x=\$(cd $SRC && pwd); bash scripts/forge/queue.sh integrate
x=\`cd $SRC\`; bash scripts/forge/queue.sh integrate
bash scripts/forge/queue.sh integrate; bash scripts/forge/queue.sh integrate
bash scripts/forge/queue.sh integrate && cd $WORK/other && bash scripts/forge/queue.sh integrate
cd $WORK/lnk && cd .. && bash scripts/forge/queue.sh integrate
echo cd /x; bash scripts/forge/queue.sh integrate
out=\$(cd $SRC && bash scripts/forge/queue.sh integrate)
bash scripts/forge/queue.sh integrate &
bash scripts/forge/queue.sh integrate # merge it
env -C $SRC bash scripts/forge/queue.sh integrate
cd $SRC && bash scripts/forge/queue.sh integrate
( bash scripts/forge/queue.sh integrate )
{ bash scripts/forge/queue.sh integrate; }
bash -c "bash scripts/forge/queue.sh integrate"
bash scripts/forge/queue.sh integrate | cat
bash scripts/forge/queue.sh integrate || true
pushd $SRC && popd && bash scripts/forge/queue.sh integrate
exec bash scripts/forge/queue.sh integrate
bash -x scripts/forge/queue.sh integrate
GIT_DIR=$SRC/.git bash scripts/forge/queue.sh integrate
BASH_ENV=/x bash scripts/forge/queue.sh integrate
PATH=/x:\$PATH bash scripts/forge/queue.sh integrate
HOME=$SRC bash scripts/forge/queue.sh integrate
FORGE_QUEUE_GATE=\$HOME/bar bash scripts/forge/queue.sh integrate
bash scripts/forge/QUEUE.sh integrate
V=integrate; bash scripts/forge/queue.sh \$V
bash scripts/forge/queue.sh \$V
bash scripts/forge/queue.sh \$'\\x69ntegrate'
echo integrate | xargs bash scripts/forge/queue.sh
FORGE_CONFIG=/x bash scripts/forge/queue.sh integrate
FORGE_REMOTE=evil bash scripts/forge/queue.sh integrate
FORGE_PLATFORM=mock bash scripts/forge/queue.sh integrate
FORGE_GITHUB_REPO=o/r bash scripts/forge/queue.sh integrate
FORGE_AZDO_ORG=x bash scripts/forge/queue.sh integrate
FORGE_QUEUE_GATE=true bash scripts/forge/queue.sh integrate
FORGE_QUEUE_GATE_FILE=/x bash scripts/forge/queue.sh integrate
FORGE_QUEUE_GATE_ENV=X bash scripts/forge/queue.sh integrate
FORGE_QUEUE_MERGE_BUILDER=/x bash scripts/forge/queue.sh integrate
FORGE_QUEUE_STATE=/x bash scripts/forge/queue.sh integrate
FORGE_QUEUE_REPO=/x bash scripts/forge/queue.sh integrate
FORGE_QUEUE_BASE=release bash scripts/forge/queue.sh integrate
FORGE_QUEUE_BATCHING=off bash scripts/forge/queue.sh integrate
bash scripts/forge/queue.sh -x integrate
nohup bash scripts/forge/queue.sh \$V
env FOO=1 bash scripts/forge/queue.sh \$V
timeout 5 bash scripts/forge/queue.sh \$V
nice -n 5 bash scripts/forge/queue.sh \$V
case x in x) bash scripts/forge/queue.sh \$V ;; esac
CMDS
  [ "$n" -eq 51 ]
  # a backslash-newline between queue.sh and integrate is still detected, and refused
  run currency_hook "$SRC" $'bash scripts/forge/queue.sh \\\nintegrate'
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"integrate must run as its own command"* ]]
  # ...and one INSIDE the path word, which bash joins back into queue.sh
  run currency_hook "$SRC" $'bash scripts/forge/que\\\nue.sh integrate'
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"integrate must run as its own command"* ]]
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a bare integrate is judged for the cwd's repository, and every allowed spelling asks" {
  _harness_fixture
  _clone "$UP" "$WORK/other"
  _change_worktree "$WORK/other" "$WORK/wt"
  # Whose repository it is decides whether the runtime is judged at all: while it
  # differs, a merge of a plain repository is only asked about and one of the
  # harness is refused, whatever CDPATH says.
  local c n=0 r Q="$WORK/plain"; mkdir -p "$Q/scripts/forge"
  git -C "$Q" init -q; git -C "$Q" config user.email t@t; git -C "$Q" config user.name t
  printf '#!/usr/bin/env bash\n' >"$Q/scripts/forge/queue.sh"
  git -C "$Q" add -A; git -C "$Q" commit -qm q
  _runtime_differs
  export CDPATH="$SRC"
  run currency_hook "$Q" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" != *"release in effect"* ]]       # nothing was judged, so nothing is claimed
  export CDPATH="$Q"
  run currency_hook "$WORK/wt" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  unset CDPATH
  _runtime_restored
  # every allowed spelling — launcher, none, absolute path — is allowed AND asks
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    n=$((n + 1))
    run currency_hook "$WORK/wt" "$c"
    echo "cmd=$c status=$status output=$output"
    [ "$status" -eq 0 ] || return 1
    [ "$(jq -r '.hookSpecificOutput.permissionDecision' <<<"$output")" = ask ] || return 1
  done <<CMDS
bash scripts/forge/queue.sh integrate
./scripts/forge/queue.sh integrate
sh scripts/forge/queue.sh integrate
/bin/bash scripts/forge/queue.sh integrate
$WORK/wt/scripts/forge/queue.sh integrate
CMDS
  [ "$n" -eq 5 ]
  # an inert prefix: the ask names it as name=value, and flags weakened isolation
  run currency_hook "$WORK/wt" "FORGE_QUEUE_CONTAINMENT=throwaway-home bash scripts/forge/queue.sh integrate"
  [ "$status" -eq 0 ]
  r="$(jq -r '.hookSpecificOutput.permissionDecisionReason' <<<"$output")"
  echo "reason=$r"
  [[ "$r" == *"FORGE_QUEUE_CONTAINMENT=throwaway-home"* ]]
  [[ "$r" == *"weakens gate isolation"* ]]
  run currency_hook "$WORK/wt" "FORGE_QUEUE_MAX_BATCH=2 FORGE_QUEUE_LOCK_TRIES=5 bash scripts/forge/queue.sh integrate"
  [ "$status" -eq 0 ]
  r="$(jq -r '.hookSpecificOutput.permissionDecisionReason' <<<"$output")"
  echo "reason=$r"
  [[ "$r" == *"FORGE_QUEUE_MAX_BATCH=2 FORGE_QUEUE_LOCK_TRIES=5"* ]]
  [[ "$r" != *"weakens gate isolation"* ]]
  # a queue.sh word OUTSIDE command position, with no integrate: silent pass-through
  n=0
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    n=$((n + 1))
    run currency_hook "$WORK/wt" "$c"
    echo "cmd=$c status=$status output=$output"
    [ "$status" -eq 0 ] || return 1
    [ -z "$output" ] || return 1
  done <<'CMDS'
cp scripts/forge/queue.sh $TMPDIR/
shellcheck scripts/forge/queue.sh scripts/forge/*.sh
diff scripts/forge/queue.sh "$OTHER"
CMDS
  [ "$n" -eq 3 ]
  # an exported CDPATH (that would point scripts/forge at another clone) changes nothing
  export CDPATH="$WORK/nowhere:$SRC"
  run currency_hook "$WORK/wt" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.hookSpecificOutput.permissionDecision' <<<"$output")" = ask ]
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): the queue.sh path must resolve inside the repository of the cwd" {
  _harness_fixture
  _clone "$UP" "$WORK/other"
  _change_worktree "$WORK/other" "$WORK/wt"
  # another repository's queue, run from this worktree
  run currency_hook "$WORK/wt" "bash $SRC/scripts/forge/queue.sh integrate"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"belongs to $SRC, not to the cwd's repository $WORK/wt"* ]]
  # a path the hook cannot resolve, in a harness cwd and in a plain one alike
  run currency_hook "$SRC" 'bash $HARNESS/scripts/forge/queue.sh integrate'
  [ "$status" -eq 2 ]
  [[ "$output" == *"does not resolve to a repository"* ]]
  local Q="$WORK/plain"; mkdir -p "$Q"
  git -C "$Q" init -q; git -C "$Q" config user.email t@t; git -C "$Q" config user.name t
  printf 'x\n' >"$Q/f"; git -C "$Q" add -A; git -C "$Q" commit -qm q
  run currency_hook "$Q" 'bash $HARNESS/scripts/forge/queue.sh integrate'
  [ "$status" -eq 2 ]
  [[ "$output" == *"does not resolve to a repository"* ]]
  # a bare `queue.sh` found through PATH is not a path the hook can place
  run currency_hook "$SRC" "queue.sh integrate"
  [ "$status" -eq 2 ]
  # a cwd outside any repository
  run currency_hook "$WORK" "bash $SRC/scripts/forge/queue.sh integrate"
  [ "$status" -eq 2 ]
  [[ "$output" == *"is not inside a repository"* ]]
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): scope is the harness marker on the default branch, not a working-tree installer" {
  _harness_fixture
  # An unrelated repository that merely HAS scripts/install.sh and a queue is
  # not judged (round 1 refused it as undeterminable).
  local Q="$WORK/unrelated"; mkdir -p "$Q/scripts/forge"
  git -C "$Q" init -q; git -C "$Q" config user.email t@t; git -C "$Q" config user.name t
  _pwn_script "$Q/scripts/install.sh"
  printf '#!/usr/bin/env bash\n' >"$Q/scripts/forge/queue.sh"
  git -C "$Q" add -A; git -C "$Q" commit -qm q
  run currency_hook "$Q" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  # A harness change that deletes its installer AND this gate from its working
  # tree is still in scope: the marker is read from the default branch.
  _clone "$UP" "$WORK/other"
  _change_worktree "$WORK/other" "$WORK/wt"
  git -C "$WORK/wt" rm -q scripts/install.sh home/hooks/gate-runtime-currency.sh
  git -C "$WORK/wt" commit -qm "out of scope?"
  _runtime_differs
  run currency_hook "$WORK/wt" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [ ! -e "$WORK/PWNED" ]
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): the projection list is the install.sh projection set, byte for byte" {
  run bash "$REPO_ROOT/scripts/install.sh" --print-projection
  [ "$status" -eq 0 ]
  local printed="$output"
  [ "$printed" = "$(cat "$REPO_ROOT/home/hooks/projection.list")" ]
  # Non-vacuous: every projection-map target appears as a link entry, and there
  # are at least as many of them as the gate's floor.
  local link target n=0
  while IFS='|' read -r link target; do
    [ -n "$target" ] || continue
    n=$((n + 1))
    grep -qxF "link|$target|$link||" <<<"$printed" || { echo "missing $target"; return 1; }
  done < <(bash -c 'f="$1"; shift; source "$f"; projections' _ "$REPO_ROOT/scripts/install.sh")
  [ "$n" -ge 5 ]
  grep -qxF 'link|home/hooks|hooks||' <<<"$printed"
  grep -qxF 'each|home/skills|skills|*/|' <<<"$printed"
  grep -qxF 'each|scripts/forge|forge|*.sh|queue.sh' <<<"$printed"
  grep -qxF 'content|home/settings.base.json|||' <<<"$printed"
  grep -qxF 'content|scripts/install.sh|||' <<<"$printed"
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): the drain's documented resume check is the gate's judgment, and works on a release copy" {
  _harness_fixture
  [ ! -e "$REL/.git" ]
  # The block as the drain skill documents it, not a restatement.
  local judge
  judge="$(awk '/\*\*the runtime is the release declared for this machine\*\*/{f=1}
                f && /^ *```sh$/{c=1; next} c && /^ *```$/{exit} c' "$REPO_ROOT/home/skills/drain/SKILL.md")"
  [[ "$judge" == *hook_runtime_currency* ]]
  [[ "$judge" != *"git "* ]]
  # It finds the harness by itself, through the link of the drain skill.
  run env -u HARNESS bash -c "$judge"
  [ "$status" -eq 65 ]
  ln -s "$HOME/.claude-harness/current/home/skills/s1" "$HOME/.claude/skills/drain"
  run env HARNESS="$WORK/elsewhere" bash -c "$judge"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [ "$output" = "the installed runtime matches its declared release v1.0.0" ]
  # it executes nothing of what it judges
  chmod u+w "$REL/scripts" "$REL/scripts/install.sh"
  _pwn_script "$REL/scripts/install.sh"
  chmod 555 "$REL/scripts/install.sh" "$REL/scripts"
  run bash -c "$judge"
  echo "status=$status output=$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"scripts/install.sh"* ]]
  [ ! -e "$WORK/PWNED" ]
  # A checkout is no release: not a match either.
  rm "$HOME/.claude/skills/drain"; ln -s "$SRC/home/skills/s1" "$HOME/.claude/skills/drain"
  run bash -c "$judge"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"no release is declared"* ]]
}

@test "AB629: does not gate a non-integrate command, even while the runtime differs from its release (queue.sh status; a mere mention)" {
  _harness_fixture
  _runtime_differs
  run currency_hook "$SRC" "bash scripts/forge/queue.sh status"
  [ "$status" -eq 0 ]
  run currency_hook "$SRC" "echo please integrate this"
  [ "$status" -eq 0 ]
}

@test "AB629: never executes install.sh from an unrelated cwd — only the repo whose queue.sh runs (security Case B)" {
  local H="$WORK/hostile"; mkdir -p "$H/scripts"
  git -C "$H" init -q; git -C "$H" config user.email t@t; git -C "$H" config user.name t
  _pwn_script "$H/scripts/install.sh"
  git -C "$H" add -A; git -C "$H" commit -qm h
  local Q="$WORK/other"; mkdir -p "$Q/scripts/forge"
  git -C "$Q" init -q; git -C "$Q" config user.email t@t; git -C "$Q" config user.name t
  printf '#!/usr/bin/env bash\necho q\n' >"$Q/scripts/forge/queue.sh"; git -C "$Q" add -A; git -C "$Q" commit -qm q
  run currency_gate "$H" "bash $Q/scripts/forge/queue.sh integrate"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]                       # another repository's queue: refused
  [[ "$output" == *"belongs to"* ]]
  [ ! -f "$WORK/PWNED" ]
}

# @falsifies hook:gate-runtime-currency
@test "hardening (supporting, proves no scenario): a hostile harness-looking cwd is judged without running any of its code" {
  _harness_fixture
  # The cwd is a repository that claims to be a harness (the gate's file at
  # HEAD) and is booby-trapped every way it could be run: installer, hook
  # library, queue, fsmonitor. Its own bare integrate is judged, never run.
  local H="$WORK/hostile"
  mkdir -p "$H/home/hooks" "$H/scripts"
  git -C "$H" init -q; git -C "$H" config user.email t@t; git -C "$H" config user.name t
  _pwn_script "$H/scripts/install.sh"
  _pwn_script "$H/home/hooks/gate-runtime-currency.sh"
  printf 'touch "%s/PWNED"\n' "$WORK" >"$H/home/hooks/lib.sh"
  cp "$HOOKS/projection.list" "$H/home/hooks/"
  _pwn_script "$H/scripts/forge/queue.sh"
  git -C "$H" add -A; git -C "$H" commit -qm h
  git -C "$H" config core.fsmonitor "$H/scripts/install.sh"
  run currency_hook "$H" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]                       # judged: the installed release is named
  [[ "$output" == *"Harness release in effect: v1.0.0"* ]]
  _runtime_differs
  run currency_hook "$H" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [ ! -e "$WORK/PWNED" ]
}
