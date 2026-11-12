#!/usr/bin/env bats
# @verifies REQ-635
# @verifies REQ-479
#
# AB#639 security round — home/hooks/gate-forge-landing.sh.
#
# THE HOLE THIS CLOSES. `permissions.ask` is what makes a merge onto a default
# branch prompt, and permission matching is LITERAL-PREFIX on the command
# string, so home/settings.base.json can only enumerate spellings it can write
# down. Before AB#639 that was enough: the only port was repo-relative
# (`[bash ][./]scripts/forge/port.sh` + the operation), all four listed.
# AB#639 projects the port to ~/.claude/forge/ — which is the point, an
# onboarded project has no repo-local port — and the call an onboarded project
# actually makes is spelled with the operator's real home directory
# (/Users/<name>/.claude/forge/port.sh …). That string matches no ask entry,
# falls through `allow: Bash(*)`, and merges with NO PROMPT AT ALL. No settings
# file can fix it: the absolute path differs per machine.
#
# So the guard is a hook, and it is PATH-INDEPENDENT — it matches the command
# token's BASENAME. These fixtures are the proof of that property: every
# spelling an onboarded repo can produce must reach the same decision, and the
# ordinary read operations must reach none.
#
# Fixtures only ever feed the hook a command STRING on stdin. Nothing here
# executes a landing (see validate-config.sh's queue-exclusivity exemption for
# this file, which is granted on exactly that basis).

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
HOOKS="${REPO_ROOT}/home/hooks"
HOOK="${HOOKS}/gate-forge-landing.sh"
OP='land_proposal'

setup() {
  FAKE_HOME="$(mktemp -d "${TMPDIR:-/tmp}/gate-forge-landing-fake-home.XXXXXX")"; FAKE_HOME="$(cd -P "$FAKE_HOME" && pwd)"
  export HOME="$FAKE_HOME"
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/gate-forge-landing-work.XXXXXX")"; WORK="$(cd -P "$WORK" && pwd)"
  # A leaked override would turn every ask assertion below into a vacuous pass.
  unset CLAUDE_GATE_OVERRIDE
  LOG="$FAKE_HOME/.claude/gate-log.jsonl"
}

teardown() {
  [ -n "${FAKE_HOME:-}" ] && rm -rf "$FAKE_HOME"
  [ -n "${WORK:-}" ] && rm -rf "$WORK"
  true
}

# gate <command> — feed one PreToolUse payload to the hook.
gate() {
  printf '{"tool_name":"Bash","tool_input":{"command":%s},"cwd":"%s"}' \
    "$(jq -Rn --arg c "$1" '$c')" "$WORK" | "$HOOK"
}

# asked — did the last `run gate` return the ask decision?
#
# The empty check is NOT belt-and-braces: `jq -e` fed EMPTY input exits 0 (there
# is no last output value for it to judge), so a version of this helper without
# it returned success for a hook that allowed SILENTLY — which is the exact
# failure this whole file exists to detect. Caught by falsifying the hook and
# finding these assertions still green; the self-control below pins it.
asked() {
  [ "$status" -eq 0 ] || { echo "hook exited $status"; return 1; }
  [ -n "$output" ] || { echo "hook produced NO decision at all (silent allow)"; return 1; }
  jq -e '.hookSpecificOutput.permissionDecision == "ask"' <<<"$output" >/dev/null
}

@test "REQ-635: control — the asked helper rejects a silent allow and a non-ask decision" {
  # Without this, every `asked` assertion in this file could go vacuous again
  # the next time the helper is touched. Called DIRECTLY, not through `run`:
  # `run` rewrites the very $status/$output globals the helper reads.
  status=0; output=""
  if asked >/dev/null 2>&1; then echo "asked() accepted a SILENT ALLOW"; return 1; fi

  status=0; output='{"hookSpecificOutput":{"permissionDecision":"allow"}}'
  if asked >/dev/null 2>&1; then echo "asked() accepted an 'allow' decision"; return 1; fi

  status=2; output='{"hookSpecificOutput":{"permissionDecision":"ask"}}'
  if asked >/dev/null 2>&1; then echo "asked() ignored a non-zero hook exit"; return 1; fi

  status=0; output='{"hookSpecificOutput":{"permissionDecision":"ask"}}'
  asked || { echo "asked() rejected a genuine ask decision"; return 1; }
}

# --- the gate fires, whatever the path is spelled like -----------------------

# @falsifies hook:gate-forge-landing
@test "REQ-635: the runtime-path spelling of the landing call is asked, not silently allowed" {
  # THE regression. This exact string matched no ask entry and merged unprompted.
  run gate "bash /Users/someone/.claude/forge/port.sh $OP 42"
  echo "status=$status output=$output"
  asked
  [[ "$output" == *"merges onto a default branch"* ]]
  # REQ-479: the decision leaves evidence
  run grep -c '"hook":"gate-forge-landing"' "$LOG"; [ "$output" = "1" ]
  run grep -c '"event":"ask"' "$LOG"; [ "$output" = "1" ]
}

@test "REQ-635: every other spelling of the same call reaches the same decision" {
  local c
  for c in \
    "bash ~/.claude/forge/port.sh $OP 42" \
    "~/.claude/forge/port.sh $OP 42" \
    "bash \$HOME/.claude/forge/port.sh $OP 42" \
    "bash ../../.claude/forge/port.sh $OP 42" \
    "bash ./scripts/forge/port.sh $OP 42" \
    "bash scripts/forge/port.sh $OP 42" \
    "bash /opt/harness/forge/port.sh $OP 42" \
    "bash \"/Users/someone/.claude/forge/port.sh\" $OP 42"
  do
    run gate "$c"
    asked || { echo "NOT asked for: $c"; return 1; }
  done
}

@test "REQ-635: interpreter and env indirection do not hide the landing call" {
  # `sh -c '<command>'` hands the whole call in as ONE quoted token, whose own
  # basename is not port.sh — the cheapest way to walk past a token scan.
  #
  # The last four are QUOTE-OBFUSCATED spellings of the operation, and they are
  # the regression test for a real silent bypass: the hook used to fast-path out
  # on `case "$cmd" in *<operation>*)` before tokenizing, which tested the RAW
  # command string while the scan it guarded compares QUOTE-REMOVED tokens. The
  # shell reads all of these as the same word, none of them contains the literal
  # substring, and all four were therefore allowed with no prompt at all. Both
  # copies of that pre-filter are gone; these fixtures are what keeps them gone.
  local c
  for c in \
    "sh -c 'bash /Users/someone/.claude/forge/port.sh $OP 42'" \
    "bash -c \"bash ~/.claude/forge/port.sh $OP 42\"" \
    "env FOO=1 bash /Users/someone/.claude/forge/port.sh $OP 42" \
    "cd /tmp && bash ~/.claude/forge/port.sh $OP 42" \
    "echo start; bash ~/.claude/forge/port.sh $OP 42" \
    "bash ~/.claude/forge/port.sh land'_'proposal 42" \
    "bash ~/.claude/forge/port.sh land_pro\"posal\" 42" \
    "bash ~/.claude/forge/port.sh land\\_proposal 42" \
    "sh -c \"bash ~/.claude/forge/port.sh land'_'proposal 42\""
  do
    run gate "$c"
    asked || { echo "NOT asked for: $c"; return 1; }
  done
}

@test "REQ-635: a landing spelled with flags before the operation is still asked" {
  run gate "bash ~/.claude/forge/port.sh --verbose $OP 42"
  asked
  # the flag form of the landing route is a landing, not a stand-down
  run gate "bash ~/.claude/forge/port.sh $OP --enqueue 42"
  asked
}

# --- and does NOT fire on anything else --------------------------------------

@test "REQ-635: ordinary port reads are not gated" {
  # Gating reads would make the prompt routine, and a routine prompt is one that
  # gets clicked through — which is how this guard would stop working.
  local c
  for c in \
    "bash ~/.claude/forge/port.sh get_capability native_merge_queue" \
    "bash ~/.claude/forge/port.sh get_proposal 42" \
    "bash ~/.claude/forge/port.sh get_checks 42" \
    "bash ~/.claude/forge/port.sh propose_change --title x" \
    "bash ~/.claude/forge/port.sh get_required_authority" \
    "bash scripts/forge/queue.sh integrate" \
    "bash scripts/boards/port.sh get_item 42" \
    "git commit -m wip"
  do
    run gate "$c"
    [ "$status" -eq 0 ] || { echo "unexpected exit $status for: $c"; return 1; }
    [ -z "$output" ] || { echo "unexpected decision for: $c -> $output"; return 1; }
  done
  [ ! -f "$LOG" ]
}

@test "REQ-635: a mere MENTION of the operation is not a call" {
  local c
  for c in \
    "echo please $OP this one" \
    "grep -rn $OP docs/" \
    "git commit -m \"wire $OP through the queue\""
  do
    run gate "$c"
    [ "$status" -eq 0 ] || { echo "unexpected exit $status for: $c"; return 1; }
    [ -z "$output" ] || { echo "unexpected decision for: $c -> $output"; return 1; }
  done
}

@test "REQ-635: the operation must be the port's FIRST positional, not a later word" {
  # `port.sh get_proposal` followed by a separate command mentioning the
  # operation must not be read as one landing call.
  run gate "bash ~/.claude/forge/port.sh get_proposal 42 && echo $OP"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# --- evidence and the escape hatch -------------------------------------------

@test "REQ-479: CLAUDE_GATE_OVERRIDE=1 allows the landing without a prompt and records it" {
  export CLAUDE_GATE_OVERRIDE=1
  run gate "bash /Users/someone/.claude/forge/port.sh $OP 42"
  [ "$status" -eq 0 ]
  [ -z "$output" ]                       # no ask — the override is the point
  run grep -c '"event":"override"' "$LOG"; [ "$output" = "1" ]
}

@test "REQ-479: the evidence line names the spelling that was used" {
  run gate "bash /Users/someone/.claude/forge/port.sh $OP 42"
  asked
  run jq -r 'select(.hook=="gate-forge-landing") | .path' "$LOG"
  [ "$output" = "/Users/someone/.claude/forge/port.sh" ]
}

# --- the wiring, without which none of the above runs at all -----------------

@test "REQ-635: the hook is executable and wired into the shipped PreToolUse Bash matcher" {
  [ -x "$HOOK" ]
  run jq -e '[.hooks.PreToolUse[]
              | select(.matcher | test("Bash"))
              | .hooks[].command]
             | any(endswith("/gate-forge-landing.sh"))' \
    "$REPO_ROOT/home/settings.base.json"
  [ "$status" -eq 0 ]
}

@test "REQ-635: the runtime spellings the settings file CAN express are in the ask list" {
  # Defence in depth behind the hook — and the four that a settings file is able
  # to name at all. The machine-specific absolute path is why the hook exists.
  local want
  for want in \
    "Bash(bash ~/.claude/forge/port.sh $OP:*)" \
    "Bash(~/.claude/forge/port.sh $OP:*)" \
    "Bash(bash \$HOME/.claude/forge/port.sh $OP:*)" \
    "Bash(\$HOME/.claude/forge/port.sh $OP:*)"
  do
    run jq -e --arg w "$want" '.permissions.ask | index($w)' \
      "$REPO_ROOT/home/settings.base.json"
    [ "$status" -eq 0 ] || { echo "missing ask entry: $want"; return 1; }
  done
}
