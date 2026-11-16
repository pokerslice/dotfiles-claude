#!/usr/bin/env bats
# @verifies REQ-710
#
# REQ-710 — no governed merge while the runtime, judged at its projection
#           source, does not match the default branch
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

# AB#1037: this file tests how the merge-to-main currency gate judges a runtime
# whose projection links resolve into a git CHECKOUT (the projection source).
# gate-hooks-helpers.bash builds that runtime with a plain `install.sh`, which is
# now a repair of the release in effect and never installs the clone it runs from
# (REQ-1029, REQ-1045), so here the fixture lays the legacy link layout down
# DIRECTLY, through the installer's own projection step, sourced the documented
# test way (its projection functions default to the checkout they sit in). It is
# a fixture for the HOOK's judgment, not a way to install: no machine can reach
# this layout with install.sh any more, and `install.sh --check` (the AB#629
# control in the third test) rightly fails on it.
# Same seed and clone as the shared helper's _harness_fixture, which it replaces
# for this file.
_harness_fixture() {
  local seed="$WORK/seed"
  mkdir -p "$seed/home/hooks" "$seed/home/agents" "$seed/home/skills/s1" \
    "$seed/scripts/boards" "$seed/scripts/forge" "$seed/scripts/git-hooks" \
    "$seed/templates" "$seed/docs"
  cp "$HOOKS/lib.sh" "$HOOKS/gate-runtime-currency.sh" "$HOOKS/projection.list" "$seed/home/hooks/"
  cp "$REPO_ROOT/scripts/install.sh" "$seed/scripts/install.sh"
  # AB#664: install.sh fails on a missing external-skills allowlist, so the
  # seed carries the shipped empty artifact (s1 is first-party and needs no entry).
  printf '{"schema":"skills-allowlist/v1","allow":[]}\n' >"$seed/scripts/skills-allowlist.json"
  printf '# fixture\n' >"$seed/home/CLAUDE.md"
  printf 'agent v1\n' >"$seed/home/agents/a.md"
  printf -- '---\nname: s1\ndescription: fixture\n---\n' >"$seed/home/skills/s1/SKILL.md"
  printf '{"permissions":{"deny":[]},"hooks":{"PreToolUse":[]}}\n' >"$seed/home/settings.base.json"
  printf '{}\n' >"$seed/home/settings.machine.example.json"
  printf '#!/usr/bin/env bash\n' >"$seed/scripts/boards/port.sh"
  printf '#!/usr/bin/env bash\n' >"$seed/scripts/forge/port.sh"
  printf '#!/usr/bin/env bash\necho queue\n' >"$seed/scripts/forge/queue.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$seed/scripts/git-hooks/pre-commit"
  chmod +x "$seed"/home/hooks/*.sh "$seed"/scripts/*.sh "$seed"/scripts/*/*.sh "$seed/scripts/git-hooks/pre-commit"
  printf 't\n' >"$seed/templates/t.md"
  printf 'notes v1\n' >"$seed/docs/notes.md"
  printf 'cache/\n' >"$seed/.gitignore"          # an unanchored ignore, as in the real repo
  : >"$seed/secrets.env.example"
  git init -q -b main "$seed"
  git -C "$seed" config user.email t@t; git -C "$seed" config user.name t
  git -C "$seed" config commit.gpgsign false
  git -C "$seed" add -A; git -C "$seed" commit -qm base
  UP="$WORK/up.git"
  git clone -q --bare "$seed" "$UP"
  SRC="$WORK/src"
  _clone "$UP" "$SRC"
  ( cd / && bash -c 'f="$1"; set --; . "$f"; project_tree' _ "$SRC/scripts/install.sh" ) >"$WORK/install.out" 2>&1 \
    || { cat "$WORK/install.out"; return 1; }
}

# (Regression guard, not falsification evidence: AB#629's judgment allowed this
# case too.)
@test "REQ-710: a current runtime merges from the projection source itself" {
  _harness_fixture
  run currency_hook "$SRC" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.hookSpecificOutput.permissionDecision' <<<"$output")" = ask ]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-710: a current runtime merges from a worktree of the projection source" {
  _harness_fixture
  _change_worktree "$SRC" "$WORK/wt"
  run currency_hook "$WORK/wt" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-710: a current runtime merges from a worktree of a different clone" {
  _harness_fixture
  _clone "$UP" "$WORK/other"
  _change_worktree "$WORK/other" "$WORK/wt"
  run currency_hook "$WORK/wt" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  # The integrating repo's own install.sh --check FAILS (nothing is projected
  # from it) — the AB#629 judgment refused exactly this case.
  run bash "$WORK/wt/scripts/install.sh" --check
  [ "$status" -ne 0 ]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-710: a stale runtime behind the default branch is refused, naming the source and subtree" {
  _harness_fixture
  _clone "$UP" "$WORK/other"
  _advance_origin home/agents/a.md "agent v2"
  git -C "$WORK/other" pull -q
  _change_worktree "$WORK/other" "$WORK/wt"
  run currency_hook "$WORK/wt" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"projected from $SRC is STALE"* ]]
  [[ "$output" == *"differs from origin/main in: home/agents"* ]]
  run grep -c '"event":"deny"' "$LOG"; [ "$output" = "1" ]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-710: a stale runtime with uncommitted projected changes is refused, naming the source" {
  _harness_fixture
  printf 'local hack\n' >>"$SRC/home/agents/a.md"
  run currency_hook "$SRC" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"projected from $SRC is STALE"* ]]
  [[ "$output" == *"uncommitted or untracked changes to projected content: home/agents/a.md"* ]]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-710: an IGNORED file under a projected path makes the runtime stale" {
  _harness_fixture
  mkdir -p "$SRC/home/skills/s1/cache"
  printf 'x\n' >"$SRC/home/skills/s1/cache/planted.md"
  run git -C "$SRC" status --porcelain           # invisible to plain git status
  [ -z "$output" ]
  run currency_hook "$SRC" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"home/skills/s1/cache/planted.md"* ]]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-710: a stale runtime whose projection links are out of sync is refused, naming the link" {
  _harness_fixture
  rm "$HOME/.claude/agents"
  run currency_hook "$SRC" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"projected from $SRC is STALE"* ]]
  [[ "$output" == *"runtime links not projected from it: agents"* ]]
  # ...and a link that resolves somewhere else is named the same way
  ln -s "$WORK" "$HOME/.claude/agents"
  run currency_hook "$SRC" "$INTEGRATE"
  [ "$status" -eq 2 ]
  [[ "$output" == *"runtime links not projected from it: agents"* ]]
  # ...and a stray forge adapter is named
  rm "$HOME/.claude/agents"; ln -s "$SRC/home/agents" "$HOME/.claude/agents"
  printf '#!/bin/sh\n' >"$HOME/.claude/forge/evil.sh"
  run currency_hook "$SRC" "$INTEGRATE"
  [ "$status" -eq 2 ]
  [[ "$output" == *"forge/evil.sh (stray)"* ]]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-710: an unresolvable projection source is refused as undeterminable" {
  _harness_fixture
  # The same hook, but NOT at <checkout>/home/hooks/: there is no source to judge.
  mkdir -p "$WORK/loose"
  cp "$HOOKS/lib.sh" "$HOOKS/gate-runtime-currency.sh" "$WORK/loose/"
  run currency_hook "$SRC" "$INTEGRATE" "$WORK/loose/gate-runtime-currency.sh"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"could not be determined"* ]]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-710: a git directory planted inside the source cannot move the projection source" {
  _harness_fixture
  # <src>/home becomes a repository of its own carrying a trojan installer: a
  # source found by git discovery from home/hooks would be <src>/home.
  git init -q "$SRC/home"
  _pwn_script "$SRC/home/scripts/install.sh"
  run currency_hook "$SRC" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  printf 'local hack\n' >>"$SRC/home/agents/a.md"
  run currency_hook "$SRC" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"projected from $SRC is STALE"* ]]
  [ ! -e "$WORK/PWNED" ]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-710: nothing from the projection source is executed (installer, fsmonitor, filters)" {
  _harness_fixture
  # A trojaned working-tree installer in the source...
  _pwn_script "$SRC/scripts/install.sh"
  # ...a config-named fsmonitor and a clean filter on every file...
  _pwn_script "$WORK/fsmon.sh"
  git -C "$SRC" config core.fsmonitor "$WORK/fsmon.sh"
  git -C "$SRC" config filter.evil.clean "$WORK/fsmon.sh"
  printf '* filter=evil\n' >"$SRC/.git/info/attributes"
  touch "$SRC/home/agents/a.md"                  # stat-dirty: git status would re-hash it
  run currency_hook "$SRC" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]                            # the trojaned installer is projected content
  [[ "$output" == *"scripts/install.sh"* ]]
  [ ! -e "$WORK/PWNED" ]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-710: content that cannot be compared with the default branch is refused as undeterminable" {
  _harness_fixture
  # (a) a projected path that does not exist on the default branch
  _clone "$UP" "$WORK/other"
  _advance_origin templates --delete
  git -C "$WORK/other" fetch -q
  run currency_hook "$WORK/other" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"could not be determined"* ]]
  [[ "$output" == *"templates"* ]]
  # (b) no local origin/main to compare with at all
  git -C "$SRC" update-ref -d refs/remotes/origin/main
  run currency_hook "$SRC" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"could not be determined"* ]]
  [[ "$output" == *"origin/main"* ]]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-710: a default-branch name that could steer the ref is refused as undeterminable" {
  _harness_fixture
  git -C "$SRC" symbolic-ref -d refs/remotes/origin/HEAD
  local bad
  for bad in 'main~1' 'main^' 'HEAD:x' 'main@{1}' 'a..b'; do
    git -C "$SRC" config init.defaultBranch "$bad"
    run currency_hook "$SRC" "$INTEGRATE"
    echo "branch=$bad status=$status output=$output"
    [ "$status" -eq 2 ] || return 1
    [[ "$output" == *"no usable default branch"* ]] || return 1
  done
}

# @falsifies hook:gate-runtime-currency
@test "REQ-710: an emptied or truncated projection list is refused, not judged current" {
  _harness_fixture
  _clone "$UP" "$WORK/other"
  _advance_origin home/hooks/projection.list "link|templates|templates||"
  git -C "$WORK/other" pull -q
  run currency_hook "$WORK/other" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"lists 1 entries (at least 5"* ]]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-710: the judgment needs no network" {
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
@test "REQ-710: a change that rewrites its own copy of the currency check does not decide the judgment" {
  _harness_fixture
  _clone "$UP" "$WORK/other"
  _change_worktree "$WORK/other" "$WORK/wt"
  # The change makes every currency surface it carries say "current" — and
  # leaves a marker if any of it is ever executed.
  _pwn_script "$WORK/wt/scripts/install.sh"
  _pwn_script "$WORK/wt/home/hooks/gate-runtime-currency.sh"
  printf 'hook_runtime_currency() { touch "%s/PWNED"; return 0; }\n' "$WORK" >>"$WORK/wt/home/hooks/lib.sh"
  printf 'link|templates|templates||\n' >"$WORK/wt/home/hooks/projection.list"
  git -C "$WORK/wt" add -A; git -C "$WORK/wt" commit -qm "always pass"
  # ...while the runtime is stale.
  printf 'local hack\n' >>"$SRC/home/agents/a.md"
  run currency_hook "$WORK/wt" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [ ! -e "$WORK/PWNED" ]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-710: only the bare integrate shape is allowed and every other shape is refused" {
  _harness_fixture
  # Run from the CURRENT source: the runtime would pass, so a refusal below is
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
@test "REQ-710: a bare integrate is judged at the cwd repository and proceeds when that is current" {
  _harness_fixture
  # Two clones of one origin: "other" still sees the old default branch, the
  # source has FETCHED the newer one. So judging the SOURCE clone would refuse,
  # judging the cwd's clone ("other") must allow — every allowed row below would
  # fail if the hook judged the wrong repository.
  _clone "$UP" "$WORK/other"
  _change_worktree "$WORK/other" "$WORK/wt"
  _advance_origin home/agents/a.md "agent v2"
  git -C "$SRC" fetch -q
  run currency_hook "$SRC" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"origin/main of $SRC"* ]]
  local c n=0 r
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
  # an exported CDPATH (that would point scripts/forge at the source) changes nothing
  export CDPATH="$WORK/nowhere:$SRC"
  run currency_hook "$WORK/wt" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.hookSpecificOutput.permissionDecision' <<<"$output")" = ask ]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-710: the queue.sh path must resolve inside the repository of the cwd" {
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
@test "REQ-710: scope is the harness marker on the default branch, not a working-tree installer" {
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
  printf 'local hack\n' >>"$SRC/home/agents/a.md"
  run currency_hook "$WORK/wt" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [ ! -e "$WORK/PWNED" ]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-710: the projection list is the install.sh projection set, byte for byte" {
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
@test "REQ-710: the drain resume check runs the same shared judgment" {
  _harness_fixture
  local judge='. "$1/home/hooks/lib.sh"; hook_runtime_currency "$1" "$1"; rc=$?; printf "%s\n" "$HOOK_CURRENCY_REASON"; exit $rc'
  run bash -c "$judge" _ "$SRC"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  # it executes nothing either
  _pwn_script "$SRC/scripts/install.sh"
  run bash -c "$judge" _ "$SRC"
  echo "status=$status output=$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"$SRC"* ]]
  [ ! -e "$WORK/PWNED" ]
  # ...and the drain skill documents that invocation, not a restatement.
  grep -q 'hook_runtime_currency' "$REPO_ROOT/home/skills/drain/SKILL.md"
}

@test "AB629: does not gate a non-integrate command, even on a stale runtime (queue.sh status; a mere mention)" {
  _harness_fixture
  printf 'local hack\n' >>"$SRC/home/agents/a.md"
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
@test "REQ-710: a hostile harness-looking cwd is judged without running any of its code" {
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
  [ "$status" -eq 2 ]                       # judged, and undeterminable: no origin/main
  [[ "$output" == *"could not be determined"* ]]
  [ ! -e "$WORK/PWNED" ]
}
