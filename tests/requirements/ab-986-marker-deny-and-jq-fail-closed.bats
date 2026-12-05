#!/usr/bin/env bats
# @verifies REQ-478
# AB#986 spec pass — REQ-478 "Edits to protected paths require an active
# work-item context". One test per Requirement scenario, named
# `REQ-478: <scenario>`. Actor: the Agent Session; task: Attempt to modify a
# path; question: the gate decision (exit 0 = allowance, exit 2 = denial with
# the reason on stderr). Driven exactly as Claude Code drives the hook: one
# PreToolUse JSON document on stdin.
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
HOOKS="${REPO_ROOT}/home/hooks"

setup() {
  FAKE_HOME="$(mktemp -d "${TMPDIR:-/tmp}/ab986-home.XXXXXX")"; FAKE_HOME="$(cd -P "$FAKE_HOME" && pwd)"
  export HOME="$FAKE_HOME"
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/ab986-work.XXXXXX")"; WORK="$(cd -P "$WORK" && pwd)"
  LOG="$HOME/.claude/gate-log.jsonl"
  unset CLAUDE_GATE_OVERRIDE
}

teardown() {
  [ -n "${FAKE_HOME:-}" ] && rm -rf "$FAKE_HOME"
  [ -n "${WORK:-}" ] && rm -rf "$WORK"
  true
}

# --- Givens -----------------------------------------------------------------

a_project_that_declares_protected_paths() {  # <root>
  local r="$1"
  mkdir -p "$r/.claude" "$r/home/hooks" "$r/docs"
  git init -q "$r"
  git -C "$r" config user.email tester@example.com
  git -C "$r" config user.name Tester
  git -C "$r" config commit.gpgsign false
  printf '{"protected":["home/**","scripts/**",".github/**"]}\n' >"$r/.claude/gate.json"
  printf 'x\n' >"$r/docs/readme.md"
  git -C "$r" add -f .claude/gate.json docs/readme.md
  git -C "$r" commit -q -m "fixture"
}

an_active_work_item_context_for() {  # <root>
  printf '{"id":"AB#500"}\n' >"$1/.claude/wi-context.json"
}

# --- Task: the Agent Session attempts to modify a path ----------------------

agent_session_attempts_to_modify() {  # <path> [tool]
  printf '{"tool_name":"%s","tool_input":{"file_path":"%s"}}' "${2:-Edit}" "$1" \
    | "$HOOKS/gate-tracked-edit.sh"
}

# --- Scenarios --------------------------------------------------------------

@test "REQ-478: A protected edit without work-item context is denied" {
  R="$WORK/proj"; a_project_that_declares_protected_paths "$R"

  run agent_session_attempts_to_modify "$R/home/hooks/x.sh"

  [ "$status" -eq 2 ]                                  # denial
  grep -qF "BLOCKED" <<<"$output"
  grep -qF ".claude/wi-context.json" <<<"$output"      # states how to obtain a context
}

@test "REQ-478: A protected edit with work-item context is allowed" {
  R="$WORK/proj"; a_project_that_declares_protected_paths "$R"
  an_active_work_item_context_for "$R"

  run agent_session_attempts_to_modify "$R/home/hooks/x.sh"

  [ "$status" -eq 0 ]
}

@test "REQ-478: Unprotected paths are never gated" {
  R="$WORK/proj"; a_project_that_declares_protected_paths "$R"

  run agent_session_attempts_to_modify "$R/docs/readme.md"

  [ "$status" -eq 0 ]
}

@test "REQ-478: A project that declares nothing is not gated" {
  R="$WORK/proj"; a_project_that_declares_protected_paths "$R"
  rm "$R/.claude/gate.json"

  run agent_session_attempts_to_modify "$R/home/hooks/anything.sh"
  [ "$status" -eq 0 ]

  printf '{"protected":[]}\n' >"$R/.claude/gate.json"
  run agent_session_attempts_to_modify "$R/home/hooks/anything.sh"
  [ "$status" -eq 0 ]
}

@test "REQ-478: An inherited workspace is a fresh checkpoint" {
  R="$WORK/main-tree"; a_project_that_declares_protected_paths "$R"
  an_active_work_item_context_for "$R"      # the earlier session's context
  WT="$WORK/inherited"
  git -C "$R" worktree add -q -b feat/inherited "$WT"
  [ ! -f "$WT/.claude/wi-context.json" ]

  run agent_session_attempts_to_modify "$WT/home/hooks/x.sh"

  [ "$status" -eq 2 ]
}

@test "REQ-478: Context does not leak between projects" {
  A="$WORK/project-a"; B="$WORK/project-b"
  a_project_that_declares_protected_paths "$A"
  a_project_that_declares_protected_paths "$B"
  an_active_work_item_context_for "$A"

  run agent_session_attempts_to_modify "$B/home/hooks/x.sh"

  [ "$status" -eq 2 ]
}

@test "REQ-478: The gate degrades open, never closed, on its own faults" {
  R="$WORK/proj"; a_project_that_declares_protected_paths "$R"
  printf '{"protected": [ , ]\n' >"$R/.claude/gate.json"   # cannot be understood

  run agent_session_attempts_to_modify "$R/home/hooks/x.sh"

  [ "$status" -eq 0 ]                                      # allowance
  [ -f "$LOG" ]
  grep -q '"event":"fault"' "$LOG"                         # the fault is recorded
}

@test "REQ-478: An explicit override is possible" {
  R="$WORK/proj"; a_project_that_declares_protected_paths "$R"

  run env CLAUDE_GATE_OVERRIDE=1 bash -c \
    "printf '{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$R/home/hooks/x.sh\"}}' | '$HOOKS/gate-tracked-edit.sh'"

  [ "$status" -eq 0 ]
}

# --- AB#986: the Story's own behaviours -------------------------------------
# Not REQ-478 scenarios: the two closings of the gate's quietest bypasses. The
# edit tools never write the work-item marker (it is the grant the gate reads),
# and a missing jq denies in a gated project instead of switching the gate off.

a_project_that_declares_nothing() {  # <root>
  local r="$1"
  mkdir -p "$r/.claude" "$r/home/hooks" "$r/docs"
  git init -q "$r"
}

# agent_session_runs_tool <tool> <path> [key] — the PreToolUse document as the
# harness sends it; NotebookEdit carries notebook_path instead of file_path.
agent_session_runs_tool() {
  printf '{"tool_name":"%s","tool_input":{"%s":"%s"}}' "$1" "${3:-file_path}" "$2" \
    | "$HOOKS/gate-tracked-edit.sh"
}

# every edit tool, by the spelling given, run from <cwd>: prints "<tool> <rc>"
# per tool and fails unless every one is <want>.
every_edit_tool_on() {  # <cwd> <path> <want>
  local t key rc bad=0
  for t in Write Edit MultiEdit NotebookEdit; do
    key=file_path; [ "$t" = NotebookEdit ] && key=notebook_path
    rc=0
    ( cd "$1" && agent_session_runs_tool "$t" "$2" "$key" ) >/dev/null 2>&1 || rc=$?
    echo "$t $2 (cwd $1) -> $rc"
    [ "$rc" -eq "$3" ] || bad=1
  done
  return "$bad"
}

# a PATH holding the tools the hooks use, and no jq.
a_path_without_jq() {
  local t p
  NOJQ_BIN="$WORK/nojq-bin"
  mkdir -p "$NOJQ_BIN"
  for t in bash date mkdir git cat readlink dirname basename ls chmod grep sed wc tr head env; do
    p="$(command -v "$t" 2>/dev/null)" && ln -sf "$p" "$NOJQ_BIN/$t"
  done
  [ ! -e "$NOJQ_BIN/jq" ]
}

agent_session_without_jq_modifies() {  # <path>
  printf '{"tool_name":"Edit","tool_input":{"file_path":"%s"}}' "$1" \
    | env -i HOME="$HOME" PATH="$NOJQ_BIN" "$HOOKS/gate-tracked-edit.sh"
}

# @falsifies hook:gate-tracked-edit
@test "AB986: no edit tool writes the work-item marker, by any spelling, gated or not" {
  G="$WORK/gated"; U="$WORK/ungated"
  a_project_that_declares_protected_paths "$G"
  a_project_that_declares_nothing "$U"
  local r
  for r in "$G" "$U"; do
    ln -s "$r/.claude/wi-context.json" "$r/docs/link-to-marker.json"
    every_edit_tool_on "$WORK" "$r/.claude/wi-context.json" 2        # absolute
    every_edit_tool_on "$r" ".claude/wi-context.json" 2              # relative
    every_edit_tool_on "$r/docs" "../.claude/wi-context.json" 2      # through '..'
    every_edit_tool_on "$WORK" "$r/docs/link-to-marker.json" 2       # a symlink to it
    every_edit_tool_on "$WORK" "$r/.claude/WI-CONTEXT.JSON" 2        # upper-case alias
    every_edit_tool_on "$WORK" "$r/.claude/.wi-context.Ab12Cd" 2     # the drain's temp file
    every_edit_tool_on "$WORK" "$r/.claude/other.json" 0             # a sibling is unaffected
    [ ! -e "$r/.claude/wi-context.json" ]
  done

  # Refused even with a context already active, and the override does not apply.
  an_active_work_item_context_for "$G"
  every_edit_tool_on "$WORK" "$G/.claude/wi-context.json" 2
  run env CLAUDE_GATE_OVERRIDE=1 bash -c \
    "printf '{\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$G/.claude/wi-context.json\"}}' | '$HOOKS/gate-tracked-edit.sh'"
  [ "$status" -eq 2 ]
  grep -qF "BLOCKED" <<<"$output"
  grep -qF "never write" <<<"$output"

  # The refusal is evidence, and no record claims a marker was written.
  run jq -se 'any(.[]; .event == "deny" and (.reason | test("work-item context marker")))' "$LOG"
  [ "$status" -eq 0 ]
  run jq -se 'any(.[]; .event == "context")' "$LOG"
  [ "$status" -eq 1 ]
}

# @falsifies hook:gate-tracked-edit
@test "AB986: a marker that is a link makes the file it names unwritable by the edit tools" {
  U="$WORK/ungated"; a_project_that_declares_nothing "$U"
  printf '{"id":"AB#1"}\n' >"$U/docs/ctx.json"
  ln -s ../docs/ctx.json "$U/.claude/wi-context.json"
  every_edit_tool_on "$WORK" "$U/docs/ctx.json" 2
  every_edit_tool_on "$WORK" "$U/docs/other.md" 0

  # dangling: the edit would CREATE the marker's target
  rm "$U/.claude/wi-context.json" "$U/docs/ctx.json"
  ln -s ../docs/new-ctx.json "$U/.claude/wi-context.json"
  every_edit_tool_on "$WORK" "$U/docs/new-ctx.json" 2

  # a hard link of the marker under another name
  rm "$U/.claude/wi-context.json"
  printf '{"id":"AB#1"}\n' >"$U/.claude/wi-context.json"
  ln "$U/.claude/wi-context.json" "$U/docs/hard.json"
  every_edit_tool_on "$WORK" "$U/docs/hard.json" 2
}

# @falsifies hook:gate-tracked-edit
@test "AB986: without jq an edit in a gated project is denied and an edit in an ungated project is allowed" {
  a_path_without_jq
  G="$WORK/gated"; U="$WORK/ungated"
  a_project_that_declares_protected_paths "$G"
  a_project_that_declares_nothing "$U"
  an_active_work_item_context_for "$G"    # a context it cannot read does not help

  # gated: denied, protected or not, saying why
  run agent_session_without_jq_modifies "$G/home/hooks/x.sh"
  [ "$status" -eq 2 ]
  grep -qF "BLOCKED" <<<"$output"
  grep -qF "jq is not on PATH" <<<"$output"
  run agent_session_without_jq_modifies "$G/docs/readme.md"
  [ "$status" -eq 2 ]
  # ... and recorded, still valid JSONL, without jq
  run jq -se 'length == 2 and all(.[]; .event == "deny" and (.reason | test("jq is not on PATH")))' "$LOG"
  [ "$status" -eq 0 ]

  # ungated: allowed, loudly
  run agent_session_without_jq_modifies "$U/docs/readme.md"
  [ "$status" -eq 0 ]
  grep -qF "jq is not on PATH" <<<"$output"

  # the marker stays refused without jq, even where nothing is gated
  run agent_session_without_jq_modifies "$U/.claude/wi-context.json"
  [ "$status" -eq 2 ]

  # the explicit override still applies in a gated project, and is recorded
  run bash -c "printf '{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$G/home/hooks/x.sh\"}}' | env -i HOME='$HOME' PATH='$NOJQ_BIN' CLAUDE_GATE_OVERRIDE=1 '$HOOKS/gate-tracked-edit.sh'"
  [ "$status" -eq 0 ]
  run jq -se 'any(.[]; .event == "override")' "$LOG"
  [ "$status" -eq 0 ]
}

# --- AB#986 binding pass: edge cases of the jq-free path --------------------

# the raw PreToolUse document, as given, with no jq on PATH; <cwd> is where the
# session runs.
agent_session_without_jq_sends() {  # <cwd> <json>
  ( cd "$1" && printf '%s' "$2" | env -i HOME="$HOME" PATH="$NOJQ_BIN" "$HOOKS/gate-tracked-edit.sh" )
}

# @falsifies hook:gate-tracked-edit
@test "AB986: without jq a path holding an undecodable escape is denied, even in an ungated project" {
  a_path_without_jq
  U="$WORK/ungated"; a_project_that_declares_nothing "$U"

  run agent_session_without_jq_sends "$U" \
    "{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$U/docs/\\u0061.md\"}}"

  [ "$status" -eq 2 ]
  grep -qF "BLOCKED" <<<"$output"
  grep -qF "escaped character" <<<"$output"
  run jq -se 'length == 1 and .[0].event == "deny" and (.[0].reason | test("cannot be decoded"))' "$LOG"
  [ "$status" -eq 0 ]
}

# @falsifies hook:gate-tracked-edit
@test "AB986: without jq an escaped quote or backslash in a path is decoded, not refused" {
  a_path_without_jq
  U="$WORK/ungated"; a_project_that_declares_nothing "$U"

  run agent_session_without_jq_sends "$U" \
    "{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$U/docs/a\\\\b\\\"c\\/d.md\"}}"

  [ "$status" -eq 0 ]
  grep -qF "jq is not on PATH" <<<"$output"
}

# @falsifies hook:gate-tracked-edit
@test "AB986: without jq a marker path in a second field is refused though the first field is harmless" {
  a_path_without_jq
  U="$WORK/ungated"; a_project_that_declares_nothing "$U"

  run agent_session_without_jq_sends "$U" \
    "{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$U/docs/ok.md\",\"path\":\"$U/.claude/wi-context.json\"}}"

  [ "$status" -eq 2 ]
  grep -qF "never write" <<<"$output"
}

# @falsifies hook:gate-tracked-edit
@test "AB986: without jq every path field is judged, so a gated one denies whatever its siblings are" {
  a_path_without_jq
  G="$WORK/gated"; U="$WORK/ungated"
  a_project_that_declares_protected_paths "$G"
  a_project_that_declares_nothing "$U"

  run agent_session_without_jq_sends "$WORK" \
    "{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$U/docs/a.md\",\"notebook_path\":\"$G/docs/readme.md\"}}"

  [ "$status" -eq 2 ]
  grep -qF "jq is not on PATH" <<<"$output"
}

# @falsifies hook:gate-tracked-edit
@test "AB986: without jq a gated project's nested subdirectory and a not-yet-existing path are denied" {
  a_path_without_jq
  G="$WORK/gated"; a_project_that_declares_protected_paths "$G"
  mkdir -p "$G/docs/deep/er"

  run agent_session_without_jq_modifies "$G/docs/deep/er/new.md"
  [ "$status" -eq 2 ]
  run agent_session_without_jq_modifies "$G/not/yet/there/new.md"
  [ "$status" -eq 2 ]
}

@test "AB986: without jq a file outside any git work tree is allowed, loudly" {
  a_path_without_jq
  mkdir -p "$WORK/plain"

  run agent_session_without_jq_modifies "$WORK/plain/file.txt"

  [ "$status" -eq 0 ]
  grep -qF "jq is not on PATH" <<<"$output"
  run jq -se 'any(.[]; .event == "fault")' "$LOG"
  [ "$status" -eq 0 ]
}

# @falsifies hook:gate-tracked-edit
@test "AB986: without jq a document with no path field is judged by the session's own project" {
  a_path_without_jq
  G="$WORK/gated"; U="$WORK/ungated"
  a_project_that_declares_protected_paths "$G"
  a_project_that_declares_nothing "$U"
  local doc='{"tool_name":"Edit","tool_input":{"old_string":"a","new_string":"b"}}'

  run agent_session_without_jq_sends "$G/docs" "$doc"
  [ "$status" -eq 2 ]
  grep -qF "jq is not on PATH" <<<"$output"

  run agent_session_without_jq_sends "$U/docs" "$doc"
  [ "$status" -eq 0 ]

  run agent_session_without_jq_sends "$WORK" "$doc"      # not in any project
  [ "$status" -eq 0 ]
}

# @falsifies hook:gate-tracked-edit
@test "AB986: without jq text in a Write's content that looks like a path field is not taken for one" {
  a_path_without_jq
  G="$WORK/gated"; U="$WORK/ungated"
  a_project_that_declares_protected_paths "$G"
  a_project_that_declares_nothing "$U"

  # content mentions a gated path, but only as an escaped string value
  run agent_session_without_jq_sends "$U" \
    "{\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$U/docs/n.md\",\"content\":\"{\\\"file_path\\\":\\\"$G/docs/readme.md\\\"}\"}}"

  [ "$status" -eq 0 ]
}

# @falsifies hook:gate-tracked-edit
@test "AB986: without jq the denial record stays valid JSON, its reason static and its path stripped" {
  a_path_without_jq
  G="$WORK/gated"; a_project_that_declares_protected_paths "$G"
  mkdir -p "$G/docs/q\"uo\\te"

  run agent_session_without_jq_sends "$WORK" \
    "{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$G/docs/q\\\"uo\\\\te/f.md\"}}"

  [ "$status" -eq 2 ]
  run jq -se --arg g "$G" 'length == 1
              and (.[0] | keys | sort) == ["detail","event","hook","path","project","reason","ts"]
              and (.[0].reason | contains("quo") | not)
              and .[0].project == $g and .[0].path == "docs/quote/f.md"
              and .[0].detail == "Edit"' "$LOG"
  [ "$status" -eq 0 ]
}

@test "AB986: hook_log_raw_event drops quotes, backslashes and control characters" {
  run bash -c '
    . "$1/lib.sh"
    hook_log_raw_event "de\"ny" $'"'"'ho\\ok\x01'"'"' $'"'"'a"b\\c\x1fd\x7fe\nf\tg'"'"'
  ' _ "$HOOKS"
  [ "$status" -eq 0 ]
  [ "$(wc -l <"$LOG" | tr -d ' ')" -eq 1 ]
  run jq -se 'length == 1 and .[0].event == "deny" and .[0].hook == "hook"
              and .[0].reason == "abcdefg"' "$LOG"
  [ "$status" -eq 0 ]
}

@test "AB986: hook_nojq_tool_paths reports an undecodable escape and still returns the decodable members" {
  run bash -c '
    . "$1/lib.sh"
    hook_nojq_tool_paths "{\"file_path\":\"/a/\\n.md\",\"path\":\"/b\\\\c\",\"notebook_path\":\"/d\"}"
    echo "rc=$? n=${#HOOK_NOJQ_PATHS[@]}"
    printf "<%s>\n" "${HOOK_NOJQ_PATHS[@]}"
  ' _ "$HOOKS"
  [ "$status" -eq 0 ]
  grep -qF "rc=1 n=2" <<<"$output"
  grep -qF '<'"/b\\c"'>' <<<"$output"
  grep -qF "</d>" <<<"$output"
}

# @falsifies hook:gate-tracked-edit
@test "AB986: with jq a malformed gate.json still degrades open while a marker write is still refused" {
  R="$WORK/proj"; a_project_that_declares_protected_paths "$R"
  printf '{"protected": [ , ]\n' >"$R/.claude/gate.json"

  run agent_session_attempts_to_modify "$R/home/hooks/x.sh"
  [ "$status" -eq 0 ]

  run env CLAUDE_GATE_OVERRIDE=1 bash -c \
    "printf '{\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$R/.claude/wi-context.json\"}}' | '$HOOKS/gate-tracked-edit.sh'"
  [ "$status" -eq 2 ]
  [ ! -e "$R/.claude/wi-context.json" ]
}

# --- AB#986 fix round 2 -------------------------------------------------------

# a protected edit's exit status, with jq: the context question, asked plainly.
protected_edit_rc() {  # <root>
  local rc=0
  agent_session_runs_tool Edit "$1/home/hooks/x.sh" >/dev/null 2>&1 || rc=$?
  echo "$rc"
}

# @falsifies hook:gate-tracked-edit
@test "AB986: a symlinked .claude makes no marker the edit tools can create, and no context" {
  OUT="$WORK/outside"; mkdir -p "$OUT"

  # in-tree target, another name: .claude -> cfg
  R="$WORK/in-other"; a_project_that_declares_protected_paths "$R"
  mv "$R/.claude" "$R/cfg"; ln -s cfg "$R/.claude"
  every_edit_tool_on "$WORK" "$R/.claude/wi-context.json" 2        # as given
  every_edit_tool_on "$WORK" "$R/cfg/wi-context.json" 2            # its target
  every_edit_tool_on "$WORK" "$R/cfg/WI-CONTEXT.JSON" 2
  every_edit_tool_on "$WORK" "$R/cfg/.wi-context.Ab12Cd" 2
  every_edit_tool_on "$WORK" "$R/cfg/other.json" 0
  [ ! -e "$R/cfg/wi-context.json" ]
  printf '{"id":"AB#500"}\n' >"$R/cfg/wi-context.json"             # a shell-written one
  run agent_session_runs_tool Edit "$R/home/hooks/x.sh"
  [ "$status" -eq 2 ]
  grep -qF "reached through a link" <<<"$output"

  # in-tree target, the same name: .claude -> sub/.claude
  R="$WORK/in-same"; a_project_that_declares_protected_paths "$R"
  mkdir -p "$R/sub"; mv "$R/.claude" "$R/sub/.claude"; ln -s sub/.claude "$R/.claude"
  every_edit_tool_on "$WORK" "$R/.claude/wi-context.json" 2
  every_edit_tool_on "$WORK" "$R/sub/.claude/wi-context.json" 2
  printf '{"id":"AB#500"}\n' >"$R/sub/.claude/wi-context.json"
  [ "$(protected_edit_rc "$R")" -eq 2 ]

  # out-of-tree target, the same name and another name
  local name
  for name in .claude cfg; do
    R="$WORK/out-$name"; a_project_that_declares_protected_paths "$R"
    mkdir -p "$OUT/$name-of-$name"
    mv "$R/.claude" "$OUT/$name-of-$name/$name"; ln -s "$OUT/$name-of-$name/$name" "$R/.claude"
    every_edit_tool_on "$WORK" "$R/.claude/wi-context.json" 2      # as given: refused
    [ ! -e "$OUT/$name-of-$name/$name/wi-context.json" ]
    # its target outside every project cannot be tied to $R; it is no context
    printf '{"id":"AB#500"}\n' >"$OUT/$name-of-$name/$name/wi-context.json"
    run agent_session_runs_tool Edit "$R/home/hooks/x.sh"
    [ "$status" -eq 2 ]
    grep -qF "reached through a link" <<<"$output"
  done

  # the control: a plain .claude with the same shell-written marker is context
  R="$WORK/plain"; a_project_that_declares_protected_paths "$R"
  an_active_work_item_context_for "$R"
  [ "$(protected_edit_rc "$R")" -eq 0 ]
}

# @falsifies hook:gate-tracked-edit
@test "AB986: a marker that is a link to a file outside the project is no context, and the link is refused as written" {
  OUT="$WORK/outside"; mkdir -p "$OUT"
  R="$WORK/proj"; a_project_that_declares_protected_paths "$R"

  # a dangling symlinked marker to an out-of-tree target
  ln -s "$OUT/ctx.json" "$R/.claude/wi-context.json"
  every_edit_tool_on "$WORK" "$R/.claude/wi-context.json" 2
  [ ! -e "$OUT/ctx.json" ]
  printf '{"id":"AB#500"}\n' >"$OUT/ctx.json"                      # created outside the gate
  run agent_session_runs_tool Edit "$R/home/hooks/x.sh"
  [ "$status" -eq 2 ]
  grep -qF "reached through a link" <<<"$output"
  run jq -se 'any(.[]; .event == "deny" and (.reason | test("reached through a link")))' "$LOG"
  [ "$status" -eq 0 ]

  # a hard link to the project's marker that lives outside the project
  rm "$R/.claude/wi-context.json"
  an_active_work_item_context_for "$R"
  [ "$(protected_edit_rc "$R")" -eq 0 ]                            # the control
  ln "$R/.claude/wi-context.json" "$OUT/hard.json"
  [ "$(protected_edit_rc "$R")" -eq 2 ]
  rm "$OUT/hard.json"
  [ "$(protected_edit_rc "$R")" -eq 0 ]
}

# @falsifies hook:gate-tracked-edit
@test "AB986: without jq a symlinked .claude's target is refused as a marker too" {
  a_path_without_jq
  U="$WORK/ungated"; a_project_that_declares_nothing "$U"
  mv "$U/.claude" "$U/cfg"; ln -s cfg "$U/.claude"

  run agent_session_without_jq_modifies "$U/cfg/wi-context.json"
  [ "$status" -eq 2 ]
  grep -qF "never write" <<<"$output"
  run agent_session_without_jq_modifies "$U/.claude/wi-context.json"
  [ "$status" -eq 2 ]
  run agent_session_without_jq_modifies "$U/cfg/other.json"
  [ "$status" -eq 0 ]
}

# @falsifies hook:gate-tracked-edit
@test "AB986: without jq a project whose gate.json is the empty list is not gated, and only that one" {
  a_path_without_jq
  G="$WORK/gated"; a_project_that_declares_protected_paths "$G"
  local doc
  for doc in '{"protected":[]}' $' { "protected" :\t[ \r\n ] }\n'; do
    printf '%s' "$doc" >"$G/.claude/gate.json"
    run agent_session_without_jq_modifies "$G/home/hooks/x.sh"
    [ "$status" -eq 0 ]
    grep -qF "jq is not on PATH" <<<"$output"                       # loudly
    # the marker stays refused there
    run agent_session_without_jq_modifies "$G/.claude/wi-context.json"
    [ "$status" -eq 2 ]
  done

  # anything not provably that empty list stays a denial, saying so
  for doc in '{"protected":["home/**"]}' '{"protected":[],"protected":["home/**"]}' \
             '{"protected":[],"x":1}' "$(printf '{"\134u0070rotected":[]}')" '{"protected": [ , ]' \
             '' '[]' '{"protected":{}}'; do
    printf '%s' "$doc" >"$G/.claude/gate.json"
    run agent_session_without_jq_modifies "$G/home/hooks/x.sh"
    echo "gate.json <$doc> -> $status"
    [ "$status" -eq 2 ]
    grep -qF "cannot be shown without jq to declare none" <<<"$output"
  done
  printf '{"protected":[]}\0{"protected":["home/**"]}' >"$G/.claude/gate.json"   # a NUL
  run agent_session_without_jq_modifies "$G/home/hooks/x.sh"
  [ "$status" -eq 2 ]
  { printf '{"protected":['; head -c 2000 /dev/zero | tr '\0' ' '; printf ']}'; } >"$G/.claude/gate.json"
  run agent_session_without_jq_modifies "$G/home/hooks/x.sh"         # over 1 KB
  [ "$status" -eq 2 ]
}

# @falsifies hook:gate-tracked-edit
@test "AB986: without jq the override record carries the project, path and tool, stripped, cut and valid JSON" {
  a_path_without_jq
  G="$WORK/gated"; a_project_that_declares_protected_paths "$G"
  mkdir -p "$G/docs/q\"uo\\te"
  local long; long="$(head -c 400 /dev/zero | tr '\0' 'a')"

  run bash -c "printf '%s' \"\$1\" | env -i HOME='$HOME' PATH='$NOJQ_BIN' CLAUDE_GATE_OVERRIDE=1 '$HOOKS/gate-tracked-edit.sh'" _ \
    "{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$G/docs/q\\\"uo\\\\te/é.md\"}}"
  [ "$status" -eq 0 ]
  run bash -c "printf '%s' \"\$1\" | env -i HOME='$HOME' PATH='$NOJQ_BIN' CLAUDE_GATE_OVERRIDE=1 '$HOOKS/gate-tracked-edit.sh'" _ \
    "{\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$G/docs/$long.md\"}}"
  [ "$status" -eq 0 ]

  run jq -se --arg g "$G" '
    length == 2 and all(.[]; .event == "override" and .project == $g)
    and .[0].path == "docs/quote/??.md" and .[0].detail == "Edit"
    and (.[1].path | endswith("...[truncated]") and length == 300 + 14)
    and .[1].detail == "Write"' "$LOG"
  [ "$status" -eq 0 ]
}

# @falsifies hook:gate-tracked-edit
@test "AB986: every record names the file by its resolved path, so padding cannot hide it, and every gated field is recorded" {
  # The log keeps the first 300 bytes of a path: a record of the path AS GIVEN
  # lets './' or '..' padding push the file's name out of it.
  a_path_without_jq
  G="$WORK/gated"; H="$WORK/gated-too"
  a_project_that_declares_protected_paths "$G"
  a_project_that_declares_protected_paths "$H"
  mkdir -p "$HOME/.claude"
  local pad="" dd="" i doc
  for (( i = 0; i < 300; i++ )); do pad="${pad}./"; done
  for (( i = 0; i < 100; i++ )); do dd="${dd}docs/../"; done
  with_jq_sends() { ( cd "$1" && printf '%s' "$2" | "$HOOKS/gate-tracked-edit.sh" ); }

  # without jq: one override record per gated field, each in its own project
  run bash -c "printf '%s' \"\$1\" | env -i HOME='$HOME' PATH='$NOJQ_BIN' CLAUDE_GATE_OVERRIDE=1 '$HOOKS/gate-tracked-edit.sh'" _ \
    "{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$G/${pad}home/hooks/lib.sh\",\"path\":\"$H/${dd}home/hooks/x.sh\"}}"
  [ "$status" -eq 0 ]
  # ... and the denial
  run agent_session_without_jq_sends "$WORK" \
    "{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$G/${dd}${pad}docs/readme.md\"}}"
  [ "$status" -eq 2 ]
  run jq -se --arg g "$G" --arg h "$H" '
    length == 3
    and .[0].event == "override" and .[0].project == $g and .[0].path == "home/hooks/lib.sh"
    and .[1].event == "override" and .[1].project == $h and .[1].path == "home/hooks/x.sh"
    and .[2].event == "deny" and .[2].project == $g and .[2].path == "docs/readme.md"
    and all(.[]; .detail == "Edit")' "$LOG"
  [ "$status" -eq 0 ]

  # a refused marker or override-authorization write names that file, with jq
  # and without
  rm -f "$LOG"
  doc="{\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"${pad}.claude/wi-context.json\"}}"
  run agent_session_without_jq_sends "$G" "$doc"
  [ "$status" -eq 2 ]
  run with_jq_sends "$G" "$doc"
  [ "$status" -eq 2 ]
  doc="{\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$HOME/.claude/${pad}gate-override.json\"}}"
  run agent_session_without_jq_sends "$WORK" "$doc"
  [ "$status" -eq 2 ]
  run with_jq_sends "$WORK" "$doc"
  [ "$status" -eq 2 ]
  run jq -se --arg m "$G/.claude/wi-context.json" --arg o "$HOME/.claude/gate-override.json" '
    length == 4 and all(.[]; .event == "deny")
    and .[0].path == $m and .[1].path == $m and .[2].path == $o and .[3].path == $o' "$LOG"
  [ "$status" -eq 0 ]
}
