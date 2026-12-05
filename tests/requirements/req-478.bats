#!/usr/bin/env bats
# DEFERRED: AB#1084 (R18)
# @verifies REQ-478
# REQ-478 — "Edits to protected paths require an active work-item context"
#
# Board acceptance (Screenplay-Gherkin, REQ-478): the Agent Session Attempts
# to edit a protected path; the Question asked is the gate decision. An
# active work-item context for that project makes it an allowance; its
# absence makes it a denial that states how to obtain one. The Operator can
# force an allowance with an explicit, recorded override. The gate degrades
# open, never closed, on its own faults.
#
# home/hooks/gate-tracked-edit.sh is the mechanism under test; this suite
# drives it exactly as Claude Code does — one PreToolUse JSON document on
# stdin, an exit code and (on denial) a reason on stderr — and asserts only
# on that observable contract, never on the hook's internals.
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
HOOKS="${REPO_ROOT}/home/hooks"

setup() {
  FAKE_HOME="$(mktemp -d "${TMPDIR:-/tmp}/req-478-fake-home.XXXXXX")"; FAKE_HOME="$(cd -P "$FAKE_HOME" && pwd)"
  export HOME="$FAKE_HOME"
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/req-478-work.XXXXXX")"; WORK="$(cd -P "$WORK" && pwd)"
  unset CLAUDE_GATE_OVERRIDE
}

teardown() {
  [ -n "${FAKE_HOME:-}" ] && rm -rf "$FAKE_HOME"
  [ -n "${WORK:-}" ] && rm -rf "$WORK"
  true
}

# --- fixture: a project that declares protected paths -----------------------

mkproject() {
  local r="$1"
  mkdir -p "$r/.claude" "$r/home/hooks" "$r/scripts" "$r/docs"
  git init -q "$r"
  git -C "$r" config user.email tester@example.com
  git -C "$r" config user.name Tester
  git -C "$r" config commit.gpgsign false
  printf '{"protected":["home/**","scripts/**",".github/**"]}\n' >"$r/.claude/gate.json"
  printf 'x\n' >"$r/docs/readme.md"
  git -C "$r" add -f .claude/gate.json docs/readme.md
  git -C "$r" commit -q -m "fixture"
}

mkmarker() {  # mkmarker <toplevel> [id]
  printf '{"id":"%s"}\n' "${2:-AB#500}" >"$1/.claude/wi-context.json"
}

# --- actor: the Agent Session, Attempting to edit a path via the ability ---
# the gate-tracked-edit.sh hook exposes over stdin/exit-code -----------------

agent_session_attempts_to_edit() {  # <tool> <file-path>
  printf '{"tool_name":"%s","tool_input":{"file_path":"%s"}}' "$1" "$2" \
    | "$HOOKS/gate-tracked-edit.sh"
}

# --- REQ-478 scenarios --------------------------------------------------

@test "REQ-478: a protected edit without work-item context is denied and states how to obtain one" {
  R="$WORK/gated"
  mkproject "$R"

  run agent_session_attempts_to_edit Edit "$R/home/hooks/x.sh"

  [ "$status" -eq 2 ]
  grep -qF "BLOCKED" <<<"$output"
  grep -qF ".claude/wi-context.json" <<<"$output"
}

@test "REQ-478: a protected edit with an active work-item context is allowed" {
  R="$WORK/gated"
  mkproject "$R"
  mkmarker "$R"

  run agent_session_attempts_to_edit Edit "$R/home/hooks/x.sh"

  [ "$status" -eq 0 ]
}

@test "REQ-478: a project that declares no protected paths is not gated" {
  R="$WORK/ungated"
  mkproject "$R"
  rm "$R/.claude/gate.json"

  run agent_session_attempts_to_edit Edit "$R/home/hooks/anything.sh"

  [ "$status" -eq 0 ]
}

@test "REQ-478: unprotected paths are never gated even without a work-item context" {
  R="$WORK/gated"
  mkproject "$R"

  run agent_session_attempts_to_edit Edit "$R/docs/readme.md"

  [ "$status" -eq 0 ]
}

@test "REQ-478: a work-item context marker resolves from the EDITED FILE's git toplevel, so an inherited worktree without its own marker is a fresh checkpoint" {
  R="$WORK/main-tree"
  mkproject "$R"
  mkmarker "$R"   # context belongs to the original checkout, not the worktree

  WT="$WORK/inherited"
  git -C "$R" worktree add -q -b feat/inherited "$WT"
  [ ! -f "$WT/.claude/wi-context.json" ]

  run agent_session_attempts_to_edit Edit "$WT/home/hooks/x.sh"

  [ "$status" -eq 2 ]
}

@test "REQ-478: a work-item context marker in a DIFFERENT project's toplevel does not satisfy the gate" {
  A="$WORK/project-a"
  B="$WORK/project-b"
  mkproject "$A"
  mkproject "$B"
  mkmarker "$A"

  run agent_session_attempts_to_edit Edit "$A/home/hooks/x.sh"
  [ "$status" -eq 0 ]

  run agent_session_attempts_to_edit Edit "$B/home/hooks/x.sh"
  [ "$status" -eq 2 ]
}

@test "REQ-478: a gate.json that cannot be parsed fails OPEN (the gate degrades open, never closed, on its own faults)" {
  R="$WORK/broken"
  mkproject "$R"
  printf '{"protected": [ , ]\n' >"$R/.claude/gate.json"

  run agent_session_attempts_to_edit Edit "$R/home/hooks/x.sh"

  [ "$status" -eq 0 ]
}

@test "REQ-478: an Operator's explicit override allows the edit" {
  R="$WORK/gated"
  mkproject "$R"

  run env CLAUDE_GATE_OVERRIDE=1 bash -c \
    "printf '{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$R/home/hooks/x.sh\"}}' | '$HOOKS/gate-tracked-edit.sh'"

  [ "$status" -eq 0 ]
}

# The Requirement asks whether a PROTECTED PATH is being modified — not whether
# the string the tool was handed happens to look protected. A path that reaches
# a protected file by a different spelling is the same attempt, and answering
# "allowance" to it is a wrong answer to the Requirement's question, not a
# missing feature. Both spellings below were verified to sail through an
# earlier revision of the mechanism.

@test "REQ-478: an edit that reaches a protected path through a symlink is denied" {
  R="$WORK/gated"
  mkproject "$R"
  printf 'x\n' >"$R/home/hooks/real.sh"
  ln -s "$R/home/hooks/real.sh" "$R/docs/innocent.md"

  run agent_session_attempts_to_edit Edit "$R/docs/innocent.md"

  [ "$status" -eq 2 ]
  grep -qF "home/hooks/real.sh" <<<"$output"
}

@test "REQ-478: an edit that reaches a protected path through '..' is denied" {
  # The edit tools create missing parents, so <project>/zz/../home/hooks/x.sh
  # is written to home/hooks/x.sh even though 'zz' never existed.
  R="$WORK/gated"
  mkproject "$R"

  run agent_session_attempts_to_edit Write "$R/zz/../home/hooks/x.sh"
  [ "$status" -eq 2 ]

  # …and the same spelling aimed at an unprotected path is still an allowance
  run agent_session_attempts_to_edit Write "$R/zz/../docs/notes.md"
  [ "$status" -eq 0 ]
}

@test "REQ-478: a NotebookEdit of a protected path is denied like any other edit" {
  R="$WORK/gated"
  mkproject "$R"

  run bash -c "printf '{\"tool_name\":\"NotebookEdit\",\"tool_input\":{\"notebook_path\":\"$R/home/analysis.ipynb\"}}' | '$HOOKS/gate-tracked-edit.sh'"

  [ "$status" -eq 2 ]
}

# AB#507: /onboard-project is what turns the gate ON for a target repo — it authors
# a self-protecting .claude/gate.json and makes the ungated trade-off explicit.
ONBOARD="${REPO_ROOT}/home/skills/onboard-project/SKILL.md"
GATE_EXAMPLE="${REPO_ROOT}/templates/gate.json.example"

@test "REQ-478: /onboard-project authors a self-protecting gate.json, ungated trade-off explicit" {
  [ -f "$ONBOARD" ]
  grep -qE '^name:[[:space:]]*onboard-project' "$ONBOARD"
  content=$(cat "$ONBOARD" | tr '\n' ' ')
  grep -qF '.claude/gate.json' <<<"$content"
  grep -qiE 'protect itself|self-protect' <<<"$content"
  grep -qiE 'ungated by design' <<<"$content"
}

@test "REQ-478: templates/gate.json.example is valid JSON, self-protecting, non-empty protected" {
  command -v jq >/dev/null || skip "jq not available"
  [ -f "$GATE_EXAMPLE" ]
  jq -e '.protected | length > 0' "$GATE_EXAMPLE"
  jq -e '.protected | index(".claude/gate.json")' "$GATE_EXAMPLE"
}

# --- AB#1055: the gate's explicit verdict (--verdict) ------------------------
# A caller that must know WHAT the gate decided (scripts/onboard/record.sh)
# cannot read it from the exit code: 0 is both "allowed" and "failed open". With
# the one argument --verdict the gate ends every run with exactly one
# `VERDICT: allow|deny|fault <reason>` line, LAST on stderr. Claude Code passes
# no argument, so a plain run is unchanged (the tests above).

# verdict_of <tool> <file-path> — run the gate with --verdict; sets rc, vout
# (all of stderr) and vline (its last line).
verdict_of() {
  rc=0
  vout="$(printf '{"tool_name":"%s","tool_input":{"file_path":"%s"}}' "$1" "$2" \
    | "$HOOKS/gate-tracked-edit.sh" --verdict 2>&1 >/dev/null)" || rc=$?
  vline="$(printf '%s\n' "$vout" | tail -n 1)"
}

# vcount — how many VERDICT lines the run printed.
vcount() { printf '%s\n' "$vout" | grep -c '^VERDICT: '; }

@test "REQ-478: --verdict - a protected edit without context is 'deny protected-no-marker' (exit 2, BLOCKED before the verdict)" {
  mkproject "$WORK/p"
  verdict_of Write "$WORK/p/home/hooks/x.sh"
  [ "$rc" -eq 2 ]
  [ "$vline" = "VERDICT: deny protected-no-marker" ]
  [ "$(vcount)" -eq 1 ]
  printf '%s\n' "$vout" | grep -q '^BLOCKED: '
}

@test "REQ-478: --verdict - a protected edit with context is 'allow marker-ok', an unprotected one 'allow not-protected'" {
  mkproject "$WORK/p"
  mkmarker "$WORK/p"
  verdict_of Write "$WORK/p/home/hooks/x.sh"
  [ "$rc" -eq 0 ]; [ "$vline" = "VERDICT: allow marker-ok" ]; [ "$(vcount)" -eq 1 ]
  verdict_of Write "$WORK/p/docs/y.md"
  [ "$rc" -eq 0 ]; [ "$vline" = "VERDICT: allow not-protected" ]; [ "$(vcount)" -eq 1 ]
}

@test "REQ-478: --verdict - a project with no gate.json is 'allow no-gate'" {
  mkdir -p "$WORK/bare"; git init -q "$WORK/bare"
  verdict_of Write "$WORK/bare/a.txt"
  [ "$rc" -eq 0 ]; [ "$vline" = "VERDICT: allow no-gate" ]; [ "$(vcount)" -eq 1 ]
}

@test "REQ-478: --verdict - a gate.json the gate cannot understand is 'fault bad-gate-json' at exit 0 and is recorded" {
  mkproject "$WORK/p"
  local g
  for g in '{"protected": [' '{}' '{"protected":null}' '{"protected":false}' '{"protected":"x"}' '[]'; do
    printf '%s' "$g" >"$WORK/p/.claude/gate.json"
    verdict_of Write "$WORK/p/home/hooks/x.sh"
    [ "$rc" -eq 0 ] || { echo "$g: exit $rc" >&2; return 1; }
    [ "$vline" = "VERDICT: fault bad-gate-json" ] || { echo "$g: $vline" >&2; return 1; }
    [ "$(vcount)" -eq 1 ]
  done
  grep -q '"event":"fault"' "$HOME/.claude/gate-log.jsonl"
}

@test "REQ-478: --verdict - a gate.json that is a directory is a fault, not 'no gate'" {
  mkproject "$WORK/p"
  rm "$WORK/p/.claude/gate.json"; mkdir "$WORK/p/.claude/gate.json"
  verdict_of Write "$WORK/p/home/hooks/x.sh"
  [ "$rc" -eq 0 ]; [ "$vline" = "VERDICT: fault bad-gate-json" ]
}

@test "REQ-478: --verdict - another runner's marker is 'deny workspace-held', not a missing marker" {
  mkproject "$WORK/p"
  printf '{"id":"AB#1","runner":"someone-else"}' >"$WORK/p/.claude/wi-context.json"
  RUNNER_ID=me verdict_of Write "$WORK/p/home/hooks/x.sh"
  [ "$rc" -eq 2 ]; [ "$vline" = "VERDICT: deny workspace-held" ]; [ "$(vcount)" -eq 1 ]
}

@test "REQ-478: --verdict - a path that cannot be resolved is 'deny unresolvable-path'" {
  mkproject "$WORK/p"
  rc=0
  vout="$(printf '{"tool_name":"Write","tool_input":{"file_path":"%s"}}' "$WORK/p/home/a\\nb" \
    | "$HOOKS/gate-tracked-edit.sh" --verdict 2>&1 >/dev/null)" || rc=$?
  [ "$rc" -eq 2 ]; [ "$(printf '%s\n' "$vout" | tail -n 1)" = "VERDICT: deny unresolvable-path" ]
  [ "$(printf '%s\n' "$vout" | grep -c '^VERDICT: ')" -eq 1 ]
}

@test "REQ-478: --verdict - the Operator's override is 'allow override' (and still recorded)" {
  mkproject "$WORK/p"
  CLAUDE_GATE_OVERRIDE=1 verdict_of Write "$WORK/p/home/hooks/x.sh"
  [ "$rc" -eq 0 ]; [ "$vline" = "VERDICT: allow override" ]
  grep -q '"event":"override"' "$HOME/.claude/gate-log.jsonl"
}

@test "REQ-478: --verdict - an edit-tool write of the marker is 'deny marker-write', and a plain run prints no verdict" {
  mkproject "$WORK/p"
  local f
  for f in .claude/wi-context.json .claude/.wi-context.tmp1; do
    verdict_of Write "$WORK/p/$f"
    [ "$rc" -eq 2 ] || { echo "$f: exit $rc" >&2; return 1; }
    [ "$vline" = "VERDICT: deny marker-write" ] || { echo "$f: $vline" >&2; return 1; }
    [ "$(vcount)" -eq 1 ]
    printf '%s\n' "$vout" | grep -q '^BLOCKED: '
  done
  # not gated, no marker: refused all the same, in any project
  mkdir -p "$WORK/u/.claude"; git init -q "$WORK/u"
  verdict_of Write "$WORK/u/.claude/wi-context.json"
  [ "$rc" -eq 2 ]; [ "$vline" = "VERDICT: deny marker-write" ]
  rc=0; out="$(agent_session_attempts_to_edit Write "$WORK/p/.claude/wi-context.json" 2>&1 >/dev/null)" || rc=$?
  [ "$rc" -eq 2 ]; ! printf '%s\n' "$out" | grep -q '^VERDICT:'
}

@test "REQ-478: --verdict - a path longer than the gate takes is 'deny path-too-long'" {
  mkproject "$WORK/p"
  local long
  long="$WORK/p/home/$(printf 'a%.0s' $(seq 1 5000))"
  verdict_of Write "$long"
  [ "$rc" -eq 2 ]; [ "$vline" = "VERDICT: deny path-too-long" ]; [ "$(vcount)" -eq 1 ]
  printf '%s\n' "$vout" | grep -q '^BLOCKED: '
}

# nojq_verdict_of <cwd> <json> [<env assignment>...] — run the gate with
# --verdict on a PATH that holds what the hooks use and no jq; sets rc, vout and
# vline.
nojq_verdict_of() {
  local cwd="$1" json="$2" t p bin="$WORK/nojq-bin"
  shift 2
  mkdir -p "$bin"
  for t in bash date mkdir git cat readlink dirname basename ls chmod grep sed wc tr head env; do
    p="$(command -v "$t" 2>/dev/null)" && ln -sf "$p" "$bin/$t"
  done
  [ ! -e "$bin/jq" ]
  rc=0
  vout="$(cd "$cwd" && printf '%s' "$json" \
    | env -i HOME="$HOME" PATH="$bin" "$@" "$HOOKS/gate-tracked-edit.sh" --verdict 2>&1 >/dev/null)" || rc=$?
  vline="$(printf '%s\n' "$vout" | tail -n 1)"
}

@test "REQ-478: --verdict - without jq a gated project's edit is 'deny no-jq-gated', an override is 'allow override'" {
  mkproject "$WORK/p"
  local j
  j="$(printf '{"tool_name":"Edit","tool_input":{"file_path":"%s"}}' "$WORK/p/home/hooks/x.sh")"
  nojq_verdict_of "$WORK/p" "$j"
  [ "$rc" -eq 2 ]; [ "$vline" = "VERDICT: deny no-jq-gated" ]; [ "$(vcount)" -eq 1 ]
  printf '%s\n' "$vout" | grep -q '^BLOCKED: '
  nojq_verdict_of "$WORK/p" "$j" CLAUDE_GATE_OVERRIDE=1
  [ "$rc" -eq 0 ]; [ "$vline" = "VERDICT: allow override" ]; [ "$(vcount)" -eq 1 ]
  # a document with no path is judged by the session's own project
  nojq_verdict_of "$WORK/p" '{"tool_name":"Edit","tool_input":{}}'
  [ "$rc" -eq 2 ]; [ "$vline" = "VERDICT: deny no-jq-gated" ]
}

@test "REQ-478: --verdict - without jq an ungated project's edit is 'fault no-jq' at exit 0, never an allowance" {
  mkdir -p "$WORK/u/.claude"; git init -q "$WORK/u"
  printf '{"protected":[]}' >"$WORK/u/.claude/gate.json"
  nojq_verdict_of "$WORK/u" "$(printf '{"tool_name":"Edit","tool_input":{"file_path":"%s"}}' "$WORK/u/docs/x.md")"
  [ "$rc" -eq 0 ]; [ "$vline" = "VERDICT: fault no-jq" ]; [ "$(vcount)" -eq 1 ]
}

@test "REQ-478: --verdict - without jq the marker stays 'deny marker-write', an undecodable path 'deny no-jq-undecodable-path', an over-long one 'deny no-jq-path-bound'" {
  mkproject "$WORK/p"
  nojq_verdict_of "$WORK/p" "$(printf '{"tool_name":"Write","tool_input":{"file_path":"%s"}}' "$WORK/p/.claude/wi-context.json")"
  [ "$rc" -eq 2 ]; [ "$vline" = "VERDICT: deny marker-write" ]; [ "$(vcount)" -eq 1 ]
  nojq_verdict_of "$WORK/p" "$(printf '{"tool_name":"Edit","tool_input":{"file_path":"%s"}}' "$WORK/p/docs/\\u0061.md")"
  [ "$rc" -eq 2 ]; [ "$vline" = "VERDICT: deny no-jq-undecodable-path" ]; [ "$(vcount)" -eq 1 ]
  nojq_verdict_of "$WORK/p" "$(printf '{"tool_name":"Edit","tool_input":{"file_path":"%s"}}' "$WORK/p/docs/$(printf 'a%.0s' $(seq 1 5000))")"
  [ "$rc" -eq 2 ]; [ "$vline" = "VERDICT: deny no-jq-path-bound" ]; [ "$(vcount)" -eq 1 ]
}

@test "REQ-478: --verdict - an empty path is 'allow no-path'" {
  mkproject "$WORK/p"
  rc=0
  vout="$(printf '{"tool_name":"Write","tool_input":{}}' | "$HOOKS/gate-tracked-edit.sh" --verdict 2>&1 >/dev/null)" || rc=$?
  [ "$rc" -eq 0 ]; [ "$(printf '%s\n' "$vout" | tail -n 1)" = "VERDICT: allow no-path" ]
}

@test "REQ-478: --verdict - without jq on PATH, with nothing to judge by, the gate reports 'fault no-jq', still exit 0" {
  nojq_verdict_of "$WORK" '{}'
  [ "$rc" -eq 0 ]; [ "$vline" = "VERDICT: fault no-jq" ]
  [ "$(vcount)" -eq 1 ]
}

@test "REQ-478: a plain run (no argument) prints no verdict line and keeps its exit codes" {
  mkproject "$WORK/p"
  rc=0; out="$(agent_session_attempts_to_edit Write "$WORK/p/home/hooks/x.sh" 2>&1 >/dev/null)" || rc=$?
  [ "$rc" -eq 2 ]
  ! printf '%s\n' "$out" | grep -q '^VERDICT:'
  mkmarker "$WORK/p"
  rc=0; out="$(agent_session_attempts_to_edit Write "$WORK/p/home/hooks/x.sh" 2>&1 >/dev/null)" || rc=$?
  [ "$rc" -eq 0 ]; [ -z "$out" ]
}

# @verifies REQ-478
@test "REQ-478: --verdict adds one line and changes nothing else - stdout, exit and stderr of a plain run are the run's with --verdict, less that last line" {
  mkproject "$WORK/p"
  local target withmarker input plain_out plain_err plain_rc verd_out verd_err verd_rc
  for target in "$WORK/p/home/hooks/x.sh" "$WORK/p/docs/y.md" "$WORK/p/.claude/wi-context.json" "$WORK/nowhere/z"; do
    for withmarker in 0 1; do
      rm -f "$WORK/p/.claude/wi-context.json"
      if [ "$withmarker" -eq 1 ] && [ "$target" != "$WORK/p/.claude/wi-context.json" ]; then mkmarker "$WORK/p"; fi
      input="$(printf '{"tool_name":"Write","tool_input":{"file_path":"%s"}}' "$target")"
      plain_rc=0
      plain_out="$(printf '%s' "$input" | "$HOOKS/gate-tracked-edit.sh" 2>"$WORK/plain.err")" || plain_rc=$?
      plain_err="$(cat "$WORK/plain.err")"
      verd_rc=0
      verd_out="$(printf '%s' "$input" | "$HOOKS/gate-tracked-edit.sh" --verdict 2>"$WORK/verd.err")" || verd_rc=$?
      verd_err="$(sed '$d' "$WORK/verd.err")"
      [ "$plain_rc" -eq "$verd_rc" ] || { echo "$target: exit $plain_rc vs $verd_rc" >&2; return 1; }
      [ "$plain_out" = "$verd_out" ] || { echo "$target: stdout differs" >&2; return 1; }
      [ "$plain_err" = "$verd_err" ] || { echo "$target: stderr differs" >&2; return 1; }
      tail -n 1 "$WORK/verd.err" | grep -q '^VERDICT: ' || { echo "$target: no verdict line" >&2; return 1; }
      ! grep -q '^VERDICT:' "$WORK/plain.err"
    done
  done
}
