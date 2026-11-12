#!/usr/bin/env bats
# @verifies REQ-337
#
# AB#595 — RUNNER_ID must be DURABLE across a session restart. AB#529/REQ-550
# make the marker's `runner` a one-writer lock compared against RUNNER_ID; if
# RUNNER_ID is the bare $(hostname)-$$ default it changes on every restart, so a
# resumed session — same worktree, new PID — is denied by its own earlier
# marker. resolve-runner-id.sh adds a durable tier so the honest self-resume is
# admitted.

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
RESOLVER="${REPO_ROOT}/scripts/boards/resolve-runner-id.sh"
HOOK="${REPO_ROOT}/home/hooks/gate-tracked-edit.sh"

setup() {
  TMP="$(mktemp -d "${TMPDIR:-/tmp}/req-337-runner-id.XXXXXX")"; TMP="$(cd -P "$TMP" && pwd)"
  CFG="$TMP/cfg"; mkdir -p "$CFG"
}

teardown() {
  [ -n "${TMP:-}" ] && rm -rf "$TMP"
  true
}

# _resolve_in_new_process — resolve RUNNER_ID in a FRESH process (a new $$),
# which is what "a resumed session" is from the marker's point of view.
_resolve_in_new_process() {
  env -u RUNNER_ID -u CLAUDE_SESSION_ID CLAUDE_CONFIG_DIR="$CFG" \
    bash -c "source '$RESOLVER'; printf '%s' \"\$RUNNER_ID\""
}

_gate_edit() {  # _gate_edit <file>  — feed the hook contract JSON on stdin
  jq -n --arg f "$1" '{tool_name:"Edit",tool_input:{file_path:$f}}' | "$HOOK"
}

@test "REQ-337: a durable runner-id file yields the SAME id across sessions (new PID)" {
  printf 'runner-durable-1\n' >"$CFG/runner-id"
  a="$(_resolve_in_new_process)"
  b="$(_resolve_in_new_process)"
  [ "$a" = "runner-durable-1" ]
  [ "$a" = "$b" ]
}

@test "REQ-337: the bare hostname-\$\$ fallback is NOT durable across sessions" {
  # No durable file and no session id: two processes get two different ids —
  # exactly the AB#595 friction the durable tier removes. (CFG has no runner-id.)
  a="$(_resolve_in_new_process)"
  b="$(_resolve_in_new_process)"
  [ -n "$a" ]
  [ "$a" != "$b" ]
}

@test "REQ-337: an unreadable runner-id file degrades to the fallback, not an adapter-killing error" {
  printf 'runner-durable-1\n' >"$CFG/runner-id"
  chmod 000 "$CFG/runner-id"
  # Sourced exactly as an adapter does — under set -euo pipefail. A present but
  # unreadable file (-f/-s pass, read fails) must degrade to $(hostname)-$$, not
  # abort the whole adapter.
  run env -u RUNNER_ID -u CLAUDE_SESSION_ID CLAUDE_CONFIG_DIR="$CFG" \
    bash -c "set -euo pipefail; source '$RESOLVER'; printf '%s' \"\$RUNNER_ID\""
  chmod 644 "$CFG/runner-id" 2>/dev/null || true
  echo "status=$status output=[$output]"
  [ "$status" -eq 0 ]                  # sourcing did not abort
  [ -n "$output" ]                     # RUNNER_ID is never empty
  [ "$output" != "runner-durable-1" ]  # fell through to the fallback, not the unreadable file
}

@test "REQ-337: a resumed session (durable id) is admitted to its own one-writer worktree" {
  # A worktree whose one-writer marker was written by an earlier session, whose
  # RUNNER_ID came from the durable file.
  R="$TMP/wt"; mkdir -p "$R/.claude" "$R/home/hooks"
  git init -q "$R"
  git -C "$R" config user.email t@e.test
  git -C "$R" config user.name Tester
  git -C "$R" config commit.gpgsign false
  printf '{"protected":["home/**"]}\n' >"$R/.claude/gate.json"
  printf 'x\n' >"$R/home/hooks/x.sh"
  git -C "$R" add -A
  git -C "$R" commit -q -m fixture

  printf 'runner-durable-1\n' >"$CFG/runner-id"
  earlier_id="$(_resolve_in_new_process)"
  jq -n --arg r "$earlier_id" '{id:"AB#595", branch:"fix/x", runner:$r}' \
    >"$R/.claude/wi-context.json"

  # The RESUMED session: a new process resolves the SAME durable id, then edits.
  export CLAUDE_CONFIG_DIR="$CFG"
  unset CLAUDE_SESSION_ID
  RUNNER_ID="$(_resolve_in_new_process)"
  export RUNNER_ID
  [ "$RUNNER_ID" = "$earlier_id" ]   # the id survived the "restart"

  run _gate_edit "$R/home/hooks/x.sh"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]   # admitted, not denied by its own marker
}
