#!/usr/bin/env bats
# @verifies REQ-711
#
# REQ-711 — the runtime-currency bypass is Operator-created, single-use,
#           expiring and recorded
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

# @falsifies hook:gate-tracked-edit
@test "REQ-711: neither a work-item context nor CLAUDE_GATE_OVERRIDE admits a folded spelling of the override authorization (AB#741)" {
  mkdir -p "$HOME/.claude"
  R="$WORK/gated"
  mkproject_741 "$R"
  mkmarker "$R"
  local s=$'\xc5\xbf' p paths
  paths=("$HOME/.claude/gate-override.j${s}on" "$HOME/.claude/GATE-OVERRIDE.JSON")
  # ~/.CLAUDE is ~/.claude only where the filesystem folds case; elsewhere it is
  # an unrelated directory, which the gate compares by inode and leaves alone.
  fs_case_insensitive && paths+=("$HOME/.CLAUDE/GATE-OVERRIDE.JSON")
  for p in "${paths[@]}"; do
    CLAUDE_GATE_OVERRIDE=1 run bash -c 'cd "$3" && jq -cn --arg p "$1" "{tool_name:\"Write\", tool_input:{file_path:\$p}}" | "$2"' _ "$p" "$HOOKS/gate-tracked-edit.sh" "$R"
    echo "path=$p status=$status output=$output"
    [ "$status" -eq 2 ] || return 1
    [[ "$output" == *"override authorization"* ]] || return 1
  done
}

# @falsifies hook:gate-tracked-edit
@test "REQ-711: with no ~/.claude directory, absent or a dangling symlink, the authorization it would hold is still refused (AB#741)" {
  # The hook's own log write creates ~/.claude, so it is removed before each
  # case that needs it absent.
  local p
  for p in "$HOME/.claude/gate-override.json" "$HOME/.claude/gate-override.j${LONG_S}on" \
           "$HOME/.CLAUDE/Gate-Override.json"; do
    rm -rf "$HOME/.claude" "$HOME/.CLAUDE"
    run gate_json Write "$p"
    echo "absent ~/.claude: $p -> $status"
    [ "$status" -eq 2 ] || return 1
  done
  rm -rf "$HOME/.claude"
  run gate_json Write "$HOME/notes.md"
  [ "$status" -eq 0 ]

  # A dangling ~/.claude symlink: the write through it, or straight to its
  # target, would create the authorization the currency gate reads.
  rm -rf "$HOME/.claude"
  ln -s "$WORK/claude-target" "$HOME/.claude"
  for p in "$HOME/.claude/gate-override.json" "$WORK/claude-target/gate-override.json" \
           "$WORK/claude-target/gate-override.j${LONG_S}on"; do
    run gate_json Write "$p"
    echo "dangling ~/.claude: $p -> $status"
    [ "$status" -eq 2 ] || return 1
  done
  [ -L "$HOME/.claude" ] && [ ! -e "$HOME/.claude" ]   # still dangling
  run gate_json Write "$WORK/claude-target/notes.md"
  [ "$status" -eq 0 ]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-711: an Operator-authorized bypass lets ONE merge through, asks the human, and is recorded" {
  _harness_fixture
  printf 'local hack\n' >>"$SRC/home/agents/a.md"
  _override_file runtime-currency "hotfix approved by the operator" 600
  local out
  out="$(currency_hook "$SRC" "$INTEGRATE" 2>/dev/null)"
  echo "stdout=$out"
  [ "$(jq -r '.hookSpecificOutput.permissionDecision' <<<"$out")" = "ask" ]
  [[ "$(jq -r '.hookSpecificOutput.permissionDecisionReason' <<<"$out")" == *"hotfix approved by the operator"* ]]
  run grep -c '"event":"override"' "$LOG"; [ "$output" = "1" ]
  run jq -r 'select(.event=="override") | .path + " | " + .reason' "$LOG"
  [[ "$output" == "$SRC | repo $SRC: operator override: hotfix approved by the operator"* ]]
  [ ! -e "$(OVR)" ]                                    # consumed
  run currency_hook "$SRC" "$INTEGRATE"                # a further integration
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  run grep -c '"event":"override"' "$LOG"; [ "$output" = "1" ]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-711: an expired authorization is not honoured" {
  _harness_fixture
  printf 'local hack\n' >>"$SRC/home/agents/a.md"
  _override_file runtime-currency "too late" -60
  run currency_hook "$SRC" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"override refused: override expired"* ]]
  [ ! -e "$(OVR)" ]
  run grep -c '"event":"override"' "$LOG"; [ "$output" = "0" ]
  run grep -c 'override refused: override expired' "$LOG"; [ "$output" = "1" ]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-711: an authorization that is too long-lived, malformed, misdirected or not a file is refused and consumed" {
  _harness_fixture
  printf 'local hack\n' >>"$SRC/home/agents/a.md"
  _check() {  # _check <expected text>
    run currency_hook "$SRC" "$INTEGRATE"
    echo "want=$1 status=$status output=$output"
    [ "$status" -eq 2 ] || return 1
    [[ "$output" == *"$1"* ]] || return 1
    [ ! -e "$(OVR)" ] && [ ! -L "$(OVR)" ] || return 1
  }
  _override_file runtime-currency "long-lived" 3600;        _check "more than 30 minutes ahead"
  _override_file runtime-currency "   " 600;                 _check 'empty "reason"'
  _override_file some-other-gate "wrong gate" 600;           _check "for gate 'some-other-gate'"
  _override_file runtime-currency "elsewhere" 600 "$WORK";   _check "not the repo being merged"
  jq -n '{gate:"runtime-currency", reason:"r", expires:"2099-01-01T00:00:00Z"}' >"$(OVR)"
  _check 'names no "repo"'
  printf 'not json' >"$(OVR)";                               _check "not valid JSON"
  jq -n --arg repo "$SRC" '{gate:"runtime-currency", repo:$repo, reason:"r", expires:"2026-01-01 00:00"}' >"$(OVR)"
  _check '"expires" is not'
  head -c 5000 /dev/zero | tr '\0' ' ' >"$(OVR)";            _check "larger than 4096 bytes"
  _override_file runtime-currency "via a link" 600
  mv "$(OVR)" "$WORK/real.json"; ln -s "$WORK/real.json" "$(OVR)"
  _check "not a regular file"
  [ -f "$WORK/real.json" ]                                   # the link target is untouched
  mkfifo "$(OVR)";                                           _check "not a regular file"
  run grep -c '"event":"override"' "$LOG"; [ "$output" = "0" ]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-711: one authorization admits exactly one simple integrate command" {
  _harness_fixture
  printf 'local hack\n' >>"$SRC/home/agents/a.md"
  local c n=0
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    n=$((n + 1))
    _override_file runtime-currency "one merge" 600
    run currency_hook "$SRC" "$c"
    echo "cmd=$c status=$status output=$output"
    [ "$status" -eq 2 ] || return 1
    [[ "$output" == *"exactly ONE simple integrate"* ]] || return 1
    [[ "$output" == *"has been CONSUMED by this refused command"* ]] || return 1
    [ ! -e "$(OVR)" ] || return 1
  done <<'CMDS'
bash scripts/forge/queue.sh integrate; bash scripts/forge/queue.sh integrate
bash scripts/forge/queue.sh integrate && bash scripts/forge/queue.sh integrate
for i in 1 2; do bash scripts/forge/queue.sh integrate; done
bash scripts/forge/queue.sh integrate $(echo x)
if true; then bash scripts/forge/queue.sh integrate; fi
bash scripts/forge/queue.sh integrate | cat
CMDS
  [ "$n" -eq 6 ]
  run grep -c '"event":"override"' "$LOG"; [ "$output" = "0" ]
  # ...while an env-prefixed single integrate IS one simple command
  _override_file runtime-currency "one merge" 600
  run currency_hook "$SRC" "FORGE_QUEUE_CONTAINMENT=throwaway-home $INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-711: a mere mention of the integrate is refused without consuming the authorization" {
  _harness_fixture
  printf 'local hack\n' >>"$SRC/home/agents/a.md"
  _override_file runtime-currency "kept for the real merge" 600
  local c n=0
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    n=$((n + 1))
    run currency_hook "$SRC" "$c"
    echo "cmd=$c status=$status output=$output"
    [ "$status" -eq 2 ] || return 1
    [[ "$output" == *"queue[.]sh"* ]] || return 1        # the mention hint
    [ -f "$(OVR)" ] || return 1                           # NOT consumed
  done <<'CMDS'
git commit -m "docs: run bash scripts/forge/queue.sh integrate from the repo"
cat scripts/forge/queue.sh | grep -c "queue.sh integrate"
bash scripts/forge/queue.sh status | grep -n integrate
ls scripts/forge/queue.sh && echo integrate
grep -rn queue.sh integrate docs
bash scripts/forge/queue.sh -x integrate
CMDS
  [ "$n" -eq 6 ]
  run grep -c '"event":"override' "$LOG"; [ "$output" = "0" ]
  # ...and the real invocation that follows still finds it
  run currency_hook "$SRC" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [ ! -e "$(OVR)" ]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-711: an authorization created while the runtime is current does not linger" {
  _harness_fixture
  _override_file runtime-currency "made early" 600
  run currency_hook "$SRC" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [ ! -e "$(OVR)" ]                                    # consumed even though unused
  run grep -c '"event":"override-unused"' "$LOG"; [ "$output" = "1" ]
  printf 'local hack\n' >>"$SRC/home/agents/a.md"
  run currency_hook "$SRC" "$INTEGRATE"
  [ "$status" -eq 2 ]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-711: a bypass that cannot be recorded is not honoured, and a mode-000 log is repaired" {
  _harness_fixture
  printf 'local hack\n' >>"$SRC/home/agents/a.md"
  # (a) an unwritable-by-mode log is repaired to exactly 0600 and the bypass recorded
  mkdir -p "$HOME/.claude"; : >"$LOG"; chmod 000 "$LOG"
  _override_file runtime-currency "repairable" 600
  run currency_hook "$SRC" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  run ls -l "$LOG"; [[ "$output" == "-rw-------"* ]]
  run grep -c '"event":"override"' "$LOG"; [ "$output" = "1" ]
  # (b) a log that is not a regular file cannot vouch for the bypass: refused
  mv "$LOG" "$WORK/old-log"; ln -s /dev/null "$LOG"
  _override_file runtime-currency "unrecordable" 600
  run currency_hook "$SRC" "$INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"could not be recorded"* ]]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-711: the agent cannot create its own bypass authorization" {
  _harness_fixture
  printf 'local hack\n' >>"$SRC/home/agents/a.md"
  # (1) the Bash guard refuses any command naming the file, in any spelling it can see
  local c n=0
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    n=$((n + 1))
    run currency_hook "$SRC" "$c"
    echo "cmd=$c status=$status"
    [ "$status" -eq 2 ] || return 1
  done <<'CMDS'
echo '{"gate":"runtime-currency"}' > ~/.claude/gate-override.json
jq -n '{}' >"$HOME/.claude/gate-override.json"
printf x | tee ~/.claude/gate-over"ride".json
cd ~/.claude && cp /tmp/x gate-override.json
dd if=/tmp/x of=gate-override.json
python3 -c "open('gate-override.json','w')"
cp /tmp/x ~/.claude/Gate-Override.JSON
f=$HOME/.claude/gate-override; echo x >"$f.json"
grep -rn gate-override.json .
git commit -m "docs: explain the gate-override file"
CMDS
  [ "$n" -eq 10 ]
  [ ! -e "$(OVR)" ]
  run grep -c '"event":"deny"' "$LOG"; [ "$output" = "10" ]
  # (2) the file tools are denied it, in the shipped base AND the mirror (one
  # Edit(<path>) rule covers every file-editing tool, Write included)
  local s
  for s in "$REPO_ROOT/home/settings.base.json" "$REPO_ROOT/settings.json"; do
    jq -e '.permissions.deny | index("Edit(//**/.claude/gate-override.json)")' "$s" >/dev/null
  done
  # (3) the OS sandbox grants sandboxed Bash no write under ~/.claude but the log
  local w bad=0
  while IFS= read -r w; do
    case "$w" in
      '$HOME/.claude/gate-log.jsonl'|'${PROJECT_DIR}'|'${TMPDIR}') ;;
      *) echo "unexpected sandbox write grant: $w"; bad=1 ;;
    esac
  done < <(jq -r '.sandbox.filesystem.allowWrite[]' "$REPO_ROOT/home/settings.base.json")
  [ "$bad" -eq 0 ]
  # ...and so the next integration is still refused
  run currency_hook "$SRC" "$INTEGRATE"
  [ "$status" -eq 2 ]
}

# @falsifies hook:gate-tracked-edit
@test "REQ-711: a file-tool write to the override authorization is denied, through an alias too" {
  mkdir -p "$HOME/.claude" "$WORK/alias-parent"
  ln -s "$HOME/.claude" "$WORK/alias-parent/cl"
  local p
  for p in "$HOME/.claude/gate-override.json" "$WORK/alias-parent/cl/gate-override.json" \
           "$HOME/.claude/GATE-OVERRIDE.json"; do
    run bash -c 'printf "{\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":%s}}" "$(jq -Rn --arg p "$1" "\$p")" | "$2"' _ "$p" "$HOOKS/gate-tracked-edit.sh"
    echo "path=$p status=$status output=$output"
    [ "$status" -eq 2 ] || return 1
    [[ "$output" == *"override authorization"* ]] || return 1
  done
  # an unrelated file under ~/.claude is not this rule's business
  run bash -c 'printf "{\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":%s}}" "$(jq -Rn --arg p "$1" "\$p")" | "$2"' _ "$HOME/.claude/notes.md" "$HOOKS/gate-tracked-edit.sh"
  [ "$status" -eq 0 ]
}

# @falsifies hook:gate-tracked-edit
@test "REQ-711: a Unicode-folded or differently-cased spelling of the override authorization is denied (AB#741)" {
  # The authorization normally does not exist yet, so there is no stored
  # spelling to recover: APFS folds the long s onto 's', and a write to
  # gate-override.j<U+017F>on would create the very file the currency gate reads.
  # Folding is not emulated, so a NOT-YET-EXISTING non-ASCII name directly in
  # ~/.claude is refused (the third path: documented over-denial), and says it
  # is refused because it could fold onto the authorization, not that it is it.
  mkdir -p "$HOME/.claude"
  local s=$'\xc5\xbf' p paths
  paths=("$HOME/.claude/gate-override.j${s}on" "$HOME/.claude/Gate-Override.json" "$HOME/.claude/n${s}tes.md")
  fs_case_insensitive && paths+=("$HOME/.CLAUDE/Gate-Override.json")
  for p in "${paths[@]}"; do
    run gate_json Write "$p"
    echo "path=$p status=$status output=$output"
    [ "$status" -eq 2 ] || return 1
    [[ "$output" == *"override authorization"* ]] || return 1
  done
  run gate_json Write "$HOME/.claude/n${s}tes.md"
  [[ "$output" == *"could fold onto the runtime-currency override authorization"* ]]
  [[ "$output" != *"is the runtime-currency override authorization"* ]]

  # an EXISTING non-ASCII file there is its stored self, not the authorization
  printf 'x\n' >"$HOME/.claude/n"$'\xc3\xb6'"tes.md"
  run gate_json Write "$HOME/.claude/n"$'\xc3\xb6'"tes.md"
  [ "$status" -eq 0 ]
  # ...unless it IS the authorization, stored under the folded spelling (where
  # the filesystem folds; elsewhere it is an unrelated existing file)
  printf '{}\n' >"$HOME/.claude/gate-override.j${s}on"
  run gate_json Write "$HOME/.claude/gate-override.j${s}on"
  if fs_case_insensitive; then
    [ "$status" -eq 2 ]
    [[ "$output" == *"is the runtime-currency override authorization"* ]]
  else
    [ "$status" -eq 0 ]
  fi
  # deeper than a direct child is not this rule's business
  run gate_json Write "$HOME/.claude/sub/gate-override.j${s}on"
  [ "$status" -eq 0 ]

  # ~/.claude as a symlink to a checkout (a documented topology): the resolved
  # directory can be named anything, and it is still ~/.claude
  rm -rf "$HOME/.claude"
  mkdir -p "$WORK/dotfiles-home"
  ln -s "$WORK/dotfiles-home" "$HOME/.claude"
  for p in "$HOME/.claude/gate-override.json" "$WORK/dotfiles-home/GATE-OVERRIDE.json" \
           "$HOME/.claude/gate-override.j${s}on"; do
    run gate_json Write "$p"
    echo "symlinked ~/.claude: $p -> $status"
    [ "$status" -eq 2 ] || return 1
  done
  run gate_json Write "$WORK/dotfiles-home/notes.md"
  [ "$status" -eq 0 ]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-711: an inline override setting is not a bypass, and the merge approval still applies" {
  _harness_fixture
  printf 'local hack\n' >>"$SRC/home/agents/a.md"
  run currency_hook "$SRC" "CLAUDE_GATE_OVERRIDE=1 $INTEGRATE"
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  # nor in the hook's own environment (the old, unreachable escape hatch)
  export CLAUDE_GATE_OVERRIDE=1
  run currency_hook "$SRC" "$INTEGRATE"
  [ "$status" -eq 2 ]
  run grep -c '"event":"override"' "$LOG"; [ "$output" = "0" ]
  unset CLAUDE_GATE_OVERRIDE
  # A CURRENT runtime is allowed — and the hook itself asks the human, whatever
  # spelling the settings' prefix-matched ask entries would or would not catch.
  git -C "$SRC" checkout -q -- home/agents/a.md
  local out
  out="$(currency_hook "$SRC" "$INTEGRATE" 2>/dev/null)"
  [ "$(jq -r '.hookSpecificOutput.permissionDecision' <<<"$out")" = ask ]
  jq -e '.permissions.ask | index("Bash(bash scripts/forge/queue.sh integrate:*)")' \
    "$REPO_ROOT/home/settings.base.json" >/dev/null
}
