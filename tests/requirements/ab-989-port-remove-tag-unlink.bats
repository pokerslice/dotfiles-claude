#!/usr/bin/env bats
# @verifies REQ-509
#
# AB#989 — the board port can remove ONE tag from an item (remove_tag) and ONE
# link between two items (unlink_items), on every adapter, under the normative
# contract (docs/board-port.md, contract 1.1.0).
#
#   remove_tag   <id> <tag>                          0 removed · 1 not on the item
#   unlink_items <from_id> <to_id> <Parent|Related>  0 removed · 1 no such link
#
# Proven through:
#   - the contract document and the dispatcher (the operations are declared,
#     exposed, and an adapter that lacks one is UNSUPPORTED, exit 2);
#   - mock (scripts/boards/mock.sh), the reference adapter, through port.sh,
#     by inspecting the board file directly;
#   - azuredevops, sourced, with curl stubbed on PATH as a request-recording
#     stub (dummy PAT, AZDO_DISABLE_AAD=1): one PATCH that opens with
#     `test /rev`, a stale revision is FAILED, and nothing is written when the
#     tag or link is absent;
#   - github, sourced, with gh stubbed on PATH: the label is removed under its
#     own spelling, Parent removes the sub-issue, Related is UNSUPPORTED.
#
# The order links (Predecessor, Successor; AB#1135) are covered here on the live
# adapters: what link_items writes and refuses, what unlink_items removes, and
# what get_relations answers, on GitHub against a stub that keeps the links.
#
# Tests named "REQ-509: ..." demonstrate the contract's behavior; "AB989 ..."
# tests are robustness coverage of the adapters' read-then-write paths.
#
# Hermetic: no network, no live board, no credential. Temp files live under
# BATS_TEST_TMPDIR only.
bats_require_minimum_version 1.5.0

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
PORT="${REPO_ROOT}/scripts/boards/port.sh"
PROFILE="${REPO_ROOT}/scripts/boards/default-process.json"

setup() {
  cd "$REPO_ROOT" || exit 1
  # Never inherit a developer's board selection, coordinates, profile or state.
  unset AZDO_ORG AZDO_PROJECT AZDO_COMPONENT AZDO_COMPONENT_ID AZDO_READY_TAG
  unset AZURE_DEVOPS_EXT_PAT BOARD_DRY_RUN BOARD_PROFILE BOARD_PLATFORM BOARD_CONFIG
  unset GITHUB_OWNER GITHUB_REPO GITHUB_PROJECT_ID GH_TOKEN GITHUB_TOKEN
  unset MOCK_BOARD_STATE CLAUDE_SESSION_ID
  export RUNNER_ID=ab989-test-runner

  WIT_STORY="$(jq -r '.workItemTypes.story' "$PROFILE")"
  export MOCK_BOARD_STATE="${BATS_TEST_TMPDIR}/mock-board.json"
  MOCK_CFG="${BATS_TEST_TMPDIR}/board-mock.env"
  printf 'BOARD_PLATFORM=mock\n' >"$MOCK_CFG"
}

# --------------------------------------------------------------------------
# contract and dispatcher
# --------------------------------------------------------------------------

@test "REQ-509: the contract declares remove_tag and unlink_items, each with its own section, at a version that says so" {
  # shellcheck source=/dev/null
  source scripts/boards/contract.sh
  local ops; ops="$(board_contract_operations)"
  grep -qx remove_tag <<<"$ops"
  grep -qx unlink_items <<<"$ops"
  [ "$(board_contract_operation_args remove_tag)" = "<id> <tag>" ]
  [ "$(board_contract_operation_args unlink_items)" = "<from_id> <to_id> <link_type>" ]
  grep -qE '^### remove_tag$' docs/board-port.md
  grep -qE '^### unlink_items$' docs/board-port.md
  # Adding operations is a minor change (the document's own rule): the contract
  # is at 1.1 or later within major 1, and every adapter answers to it.
  local v; v="$(board_contract_version)"
  [ "${v%%.*}" = "1" ]
  local minor="${v#*.}"; minor="${minor%%.*}"
  [ "$minor" -ge 1 ] || { echo "contract $v still carries the version that lacked these operations"; return 1; }
  local adapter declared dminor
  while IFS= read -r adapter; do
    declared="$(board_adapter_declaration "$adapter" port-contract)"
    dminor="${declared#*.}"; dminor="${dminor%%.*}"
    [ "${declared%%.*}" = "1" ] && [ "$dminor" -ge 1 ] \
      || { echo "$adapter declares contract $declared, written before remove_tag/unlink_items existed"; return 1; }
  done < <(board_adapter_files)
}

@test "REQ-509: the dispatcher exposes both operations, and every shipped adapter implements them" {
  # shellcheck source=/dev/null
  source scripts/boards/contract.sh
  local pub; pub="$(board_port_public_operations)"
  grep -qx remove_tag <<<"$pub"
  grep -qx unlink_items <<<"$pub"
  local p
  for p in azuredevops github mock; do
    board_adapter_declares_operation "$p" remove_tag || { echo "$p does not implement remove_tag"; return 1; }
    board_adapter_declares_operation "$p" unlink_items || { echo "$p does not implement unlink_items"; return 1; }
  done
}

@test "REQ-509: an adapter without remove_tag or unlink_items is UNSUPPORTED (exit 2), naming the operation" {
  local dst="${BATS_TEST_TMPDIR}/boards"
  mkdir -p "$dst"
  cp scripts/boards/*.sh scripts/boards/*.json "$dst/"
  cat >"$dst/bare.sh" <<'EOF'
#!/usr/bin/env bash
# @port-adapter: bare
# @port-contract: 1.1.0
# @auth-capability: user-session
# @auth-least-authority: none at all, this is a fixture
# @auth-fallback-var: none
# @failure-vocabulary: strict
set -euo pipefail
_adapter_get_item() { echo '{}'; }
EOF
  local cfg="${BATS_TEST_TMPDIR}/bare.env"
  printf 'BOARD_PLATFORM=bare\n' >"$cfg"
  run env BOARD_CONFIG="$cfg" BOARD_PLATFORM=bare bash "$dst/port.sh" remove_tag 1 some-tag
  [ "$status" -eq 2 ]
  [[ "$output" == *"does not implement _adapter_remove_tag"* ]]
  run env BOARD_CONFIG="$cfg" BOARD_PLATFORM=bare bash "$dst/port.sh" unlink_items 1 2 Related
  [ "$status" -eq 2 ]
  [[ "$output" == *"does not implement _adapter_unlink_items"* ]]
}

@test "REQ-509: /refine's port verb list names remove_tag and unlink_items" {
  grep -qE '^remove_tag <id> <tag>' home/skills/refine/SKILL.md
  grep -qE 'unlink_items <from> <to> Parent\|Related' home/skills/refine/SKILL.md
}

@test "AB989 /refine is told that any non-zero exit is 'not removed', that 2 is ambiguous on the live adapters, and to re-read after 0" {
  local block
  block="$(awk '/^remove_tag <id> <tag>/ {on=1} on && !/^(remove_tag|#)/ {exit} on' home/skills/refine/SKILL.md)"
  [ -n "$block" ]
  grep -qi 'any non-zero exit = NOT removed' <<<"$block"
  grep -q 'azuredevops/github, 2 = unsupported OR failed' <<<"$block"
  grep -q 'stderr names which' <<<"$block"
  grep -qi 'after exit 0, re-read the item' <<<"$block"
  # The old reading, "2 means unsupported", must not survive anywhere in it.
  run ! grep -q '2: unsupported' <<<"$block"
}

# --------------------------------------------------------------------------
# mock adapter (the reference) — board state inspected directly
# --------------------------------------------------------------------------

# BOARD_PLATFORM pinned too: an azdo_setup/gh_setup earlier in a test exports
# another platform, and the port must never reach a live board from here.
mock_port() { env BOARD_PLATFORM=mock BOARD_CONFIG="$MOCK_CFG" bash "$PORT" "$@"; }
mock_story() { mock_port create_item "$WIT_STORY" "ab989 story" --field State=New ${1:+--field "Tags=$1"}; }
tags_of() { jq -c --arg id "$1" '.items[$id].tags' "$MOCK_BOARD_STATE"; }
links() { jq -c '[.relations[] | [.from, .to, .type]] | sort' "$MOCK_BOARD_STATE"; }

@test "REQ-509: mock — remove_tag removes the one tag (ASCII case ignored) and leaves the others" {
  local id other
  # Neighbours that contain the tag, or that it contains, are other tags.
  id="$(mock_story "agent-ready,Keep,Drop-Me,drop-me-v2,drop,xdrop-me,other")"
  other="$(mock_story "drop-me")"
  run --separate-stderr mock_port remove_tag "$id" DROP-me
  [ "$status" -eq 0 ]
  [ "$(tags_of "$id")" = '["agent-ready","Keep","drop-me-v2","drop","xdrop-me","other"]' ]
  [ "$(tags_of "$other")" = '["drop-me"]' ]
}

@test "REQ-509: mock — removing a tag the item does not carry returns 1 and changes nothing" {
  local id; id="$(mock_story "agent-ready,Keep")"
  local before; before="$(cat "$MOCK_BOARD_STATE")"
  run --separate-stderr mock_port remove_tag "$id" absent-tag
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"not on the item"* ]]
  [ "$(cat "$MOCK_BOARD_STATE")" = "$before" ]
  run --separate-stderr mock_port remove_tag 4242 Keep
  [ "$status" -eq 1 ]
  [ "$(cat "$MOCK_BOARD_STATE")" = "$before" ]
  # Only neighbours of the tag: a superstring and a substring are not the tag.
  local near; near="$(mock_story "drop-me-v2,xdrop-me,drop")"
  before="$(cat "$MOCK_BOARD_STATE")"
  run --separate-stderr mock_port remove_tag "$near" drop-me
  [ "$status" -eq 1 ]
  run --separate-stderr mock_port remove_tag "$near" dro
  [ "$status" -eq 1 ]
  [ "$(cat "$MOCK_BOARD_STATE")" = "$before" ]
}

@test "REQ-509: mock — unlink_items removes exactly the named link" {
  local a b c
  a="$(mock_story)"; b="$(mock_story)"; c="$(mock_story)"
  mock_port link_items "$a" "$b" Parent
  mock_port link_items "$a" "$b" Related
  mock_port link_items "$a" "$c" Related
  mock_port link_items "$c" "$b" Child          # Parent(b,c), stored as Child(c,b)

  run --separate-stderr mock_port unlink_items "$a" "$b" Related
  [ "$status" -eq 0 ]
  [ "$(links)" = "$(jq -nc --argjson a "$a" --argjson b "$b" --argjson c "$c" \
      '[[$a,$b,"Parent"],[$a,$c,"Related"],[$c,$b,"Child"]] | sort')" ]

  # Parent(b,c) names the link stored as Child(c,b); case is ignored.
  run --separate-stderr mock_port unlink_items "$b" "$c" PARENT
  [ "$status" -eq 0 ]
  [ "$(links)" = "$(jq -nc --argjson a "$a" --argjson b "$b" --argjson c "$c" \
      '[[$a,$b,"Parent"],[$a,$c,"Related"]] | sort')" ]
}

@test "REQ-509: mock — unlinking a link that does not exist returns 1 and changes nothing" {
  local a b
  a="$(mock_story)"; b="$(mock_story)"
  mock_port link_items "$a" "$b" Parent
  local before; before="$(cat "$MOCK_BOARD_STATE")"
  run --separate-stderr mock_port unlink_items "$b" "$a" Parent   # the reverse direction
  [ "$status" -eq 1 ]
  run --separate-stderr mock_port unlink_items "$a" "$b" Related  # the other type
  [ "$status" -eq 1 ]
  run --separate-stderr mock_port unlink_items "$a" 4242 Parent   # an end not found
  [ "$status" -eq 1 ]
  [ "$(cat "$MOCK_BOARD_STATE")" = "$before" ]
}

@test "AB989 mock — malformed input is FAILED (3), and no-write mode writes nothing" {
  local a b
  a="$(mock_story "agent-ready,Keep")"; b="$(mock_story)"
  mock_port link_items "$a" "$b" Related
  local before; before="$(cat "$MOCK_BOARD_STATE")"
  local bad
  for bad in "" "a,b" "a;b" " Keep" "Keep " $'Ke\tep'; do
    run --separate-stderr mock_port remove_tag "$a" "$bad"
    [ "$status" -eq 3 ] || { echo "tag '$bad' exited $status"; return 1; }
  done
  run --separate-stderr mock_port remove_tag "$a"
  [ "$status" -eq 3 ]
  run --separate-stderr mock_port unlink_items "$a" "$b" Satisfies
  [ "$status" -eq 3 ]
  run --separate-stderr mock_port unlink_items "$a" "$b"
  [ "$status" -eq 3 ]
  BOARD_DRY_RUN=1 run --separate-stderr mock_port remove_tag "$a" Keep
  [ "$status" -eq 0 ]
  [[ "$output" == *"Would remove tag"* ]]
  BOARD_DRY_RUN=1 run --separate-stderr mock_port unlink_items "$a" "$b" Related
  [ "$status" -eq 0 ]
  [[ "$output" == *"Would unlink"* ]]
  [ "$(cat "$MOCK_BOARD_STATE")" = "$before" ]
}

@test "AB989 mock — an id that is not a plain integer is FAILED (3), a zero-padded id names the same item, and a board that cannot be evaluated is FAILED, not DECLINED" {
  local a b
  a="$(mock_story "agent-ready,Keep")"; b="$(mock_story)"
  mock_port link_items "$a" "$b" Parent
  local before; before="$(cat "$MOCK_BOARD_STATE")"
  run --separate-stderr mock_port remove_tag x Keep
  [ "$status" -eq 3 ] || { echo "remove_tag x exited $status"; return 1; }
  run --separate-stderr mock_port unlink_items "$a" x Parent
  [ "$status" -eq 3 ] || { echo "unlink_items $a x exited $status"; return 1; }
  run --separate-stderr mock_port unlink_items "../$a" "$b" Parent
  [ "$status" -eq 3 ]
  [ "$(cat "$MOCK_BOARD_STATE")" = "$before" ]

  # "0<id>" is item <id>: the item lookup and the relation lookup agree.
  run --separate-stderr mock_port unlink_items "0$a" "00$b" Parent
  [ "$status" -eq 0 ] || { echo "zero-padded unlink exited $status: $stderr"; return 1; }
  [ "$(links)" = '[]' ]
  run --separate-stderr mock_port remove_tag "0$a" keep
  [ "$status" -eq 0 ] || { echo "zero-padded remove_tag exited $status: $stderr"; return 1; }
  [ "$(tags_of "$a")" = '["agent-ready"]' ]

  # A tag list or relation list of the wrong shape is a board that cannot be
  # read: FAILED, never "the tag/link is not there".
  jq --arg id "$a" '.items[$id].tags = "agent-ready"' "$MOCK_BOARD_STATE" >"$MOCK_BOARD_STATE.new"
  mv "$MOCK_BOARD_STATE.new" "$MOCK_BOARD_STATE"
  run --separate-stderr mock_port remove_tag "$a" agent-ready
  [ "$status" -eq 3 ] || { echo "remove_tag on a string tag list exited $status"; return 1; }
  jq '.relations = "x"' "$MOCK_BOARD_STATE" >"$MOCK_BOARD_STATE.new"
  mv "$MOCK_BOARD_STATE.new" "$MOCK_BOARD_STATE"
  run --separate-stderr mock_port unlink_items "$a" "$b" Parent
  [ "$status" -eq 3 ] || { echo "unlink_items on a string relation list exited $status"; return 1; }
}

@test "AB989 mock — link_items matches the type ignoring case, as unlink_items does, and stores it canonically" {
  local a b
  a="$(mock_story)"; b="$(mock_story)"
  run --separate-stderr mock_port link_items "$a" "$b" parent
  [ "$status" -eq 0 ] || { echo "link_items parent exited $status: $stderr"; return 1; }
  [ "$(links)" = "$(jq -nc --argjson a "$a" --argjson b "$b" '[[$a,$b,"Parent"]]')" ]
  run --separate-stderr mock_port unlink_items "$a" "$b" PARENT
  [ "$status" -eq 0 ]
  [ "$(links)" = '[]' ]
}

# --------------------------------------------------------------------------
# azuredevops adapter — curl stubbed on PATH, every request recorded
# --------------------------------------------------------------------------

# azdo_setup — configure and source the adapter, and install a curl stub that
# answers a GET of a work item from $STUB_ITEM (served verbatim) and a PATCH
# with 200. $STUB_GET_STATUS / $STUB_PATCH_STATUS replace those statuses (the
# PATCH body is then an AzDO-style error message). Every request is logged to
# $STUB_LOG as "<METHOD> <URL> <BODY>", one per line.
azdo_setup() {
  export AZDO_ORG=dummy-org AZDO_PROJECT=DummyProject AZDO_COMPONENT=dummy AZDO_COMPONENT_ID=1
  export BOARD_PLATFORM=azuredevops AZDO_DISABLE_AAD=1
  # shellcheck source=/dev/null
  source "${REPO_ROOT}/scripts/boards/azuredevops.sh"
  STUBDIR="${BATS_TEST_TMPDIR}/stub"
  mkdir -p "$STUBDIR"
  export STUB_LOG="${BATS_TEST_TMPDIR}/curl.log" STUB_ITEM="${BATS_TEST_TMPDIR}/item.json"
  export STUB_GET_STATUS="" STUB_PATCH_STATUS="" STUB_PATCH_BODY="" STUB_PATCH_EXIT=""
  : >"$STUB_LOG"
  cat >"$STUBDIR/curl" <<'SH'
#!/bin/bash
method=GET out="" data="" prev=""
for a in "$@"; do
  case "$prev" in -X) method="$a" ;; -o) out="$a" ;; -d) data="$a" ;; esac
  prev="$a"
done
url="${*: -1}"
printf '%s %s %s\n' "$method" "$url" "$data" >>"$STUB_LOG"
case "$method" in
  GET)
    if [ -n "${STUB_GET_STATUS:-}" ]; then echo '{"message":"stub"}' >"$out"; printf '%s' "$STUB_GET_STATUS"; exit 0; fi
    cat "$STUB_ITEM" >"$out"; printf '200' ;;
  PATCH)
    [ -z "${STUB_PATCH_EXIT:-}" ] || exit "$STUB_PATCH_EXIT"
    if [ -n "${STUB_PATCH_STATUS:-}" ]; then
      body="${STUB_PATCH_BODY:-}"
      [ -n "$body" ] || body='{"message":"TF401289: the test operation on /rev failed"}'
      echo "$body" >"$out"; printf '%s' "$STUB_PATCH_STATUS"; exit 0
    fi
    echo '{}' >"$out"; printf '200' ;;
  *) echo '{"message":"unexpected request in stub"}' >"$out"; printf '404' ;;
esac
SH
  chmod +x "$STUBDIR/curl"
}

azdo_live() { PATH="$STUBDIR:$PATH" AZURE_DEVOPS_EXT_PAT=dummy run --separate-stderr "$@"; }
patches() { grep -c '^PATCH ' "$STUB_LOG" || true; }
patch_body() { grep '^PATCH ' "$STUB_LOG" | tail -1 | sed 's/^PATCH [^ ]* //'; }

@test "REQ-509: azuredevops — remove_tag writes the other tags back in ONE PATCH guarded by test /rev" {
  azdo_setup
  echo '{"id":7,"rev":12,"fields":{"System.Tags":"agent-ready; Keep-Me; Drop-Me; drop-me-v2; drop; xDrop-me"}}' >"$STUB_ITEM"
  azdo_live _adapter_remove_tag 7 drop-me
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  [ "$(grep -c '^GET .*/_apis/wit/workitems/7?' "$STUB_LOG")" -eq 1 ]
  [ "$(patches)" -eq 1 ]
  grep -q '^PATCH https://dev.azure.com/dummy-org/DummyProject/_apis/wit/workitems/7?' "$STUB_LOG"
  local body; body="$(patch_body)"
  # The revision test comes first, and is the revision the tags were read at.
  [ "$(jq -c '.[0]' <<<"$body")" = '{"op":"test","path":"/rev","value":12}' ]
  [ "$(jq -r '[.[] | select(.path == "/fields/System.Tags")] | length' <<<"$body")" -eq 1 ]
  [ "$(jq -r '.[] | select(.path == "/fields/System.Tags") | .op' <<<"$body")" = "replace" ]
  # A superstring or substring of the tag is another tag, and stays.
  [ "$(jq -r '.[] | select(.path == "/fields/System.Tags") | .value' <<<"$body")" = "agent-ready; Keep-Me; drop-me-v2; drop; xDrop-me" ]
  [[ "$(jq -r '.[] | select(.path == "/fields/System.History") | .value' <<<"$body")" == *"ab989-test-runner"* ]]
}

@test "REQ-509: azuredevops — remove_tag of a tag the item does not carry returns 1 and sends no write" {
  azdo_setup
  echo '{"id":7,"rev":3,"fields":{"System.Tags":"agent-ready; keep"}}' >"$STUB_ITEM"
  azdo_live _adapter_remove_tag 7 absent
  [ "$status" -eq 1 ]
  [ "$(patches)" -eq 0 ]
  # An item with no tags at all is the same answer.
  echo '{"id":7,"rev":3,"fields":{}}' >"$STUB_ITEM"
  azdo_live _adapter_remove_tag 7 keep
  [ "$status" -eq 1 ]
  # Only neighbours of the tag (a superstring, a substring): not the tag.
  echo '{"id":7,"rev":3,"fields":{"System.Tags":"drop-me-v2; xdrop-me; drop"}}' >"$STUB_ITEM"
  azdo_live _adapter_remove_tag 7 drop-me
  [ "$status" -eq 1 ]
  azdo_live _adapter_remove_tag 7 dro
  [ "$status" -eq 1 ]
  [ "$(patches)" -eq 0 ]
}

@test "AB989 azuredevops — removing the only tag sends replace System.Tags with an empty value (request shape only; AzDO's handling of it is not verified here)" {
  azdo_setup
  echo '{"id":7,"rev":2,"fields":{"System.Tags":"agent-ready"}}' >"$STUB_ITEM"
  azdo_live _adapter_remove_tag 7 Agent-Ready
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  local body; body="$(patch_body)"
  [ "$(jq -c '.[0]' <<<"$body")" = '{"op":"test","path":"/rev","value":2}' ]
  [ "$(jq -c '[.[] | select(.path == "/fields/System.Tags")]' <<<"$body")" = '[{"op":"replace","path":"/fields/System.Tags","value":""}]' ]
}

@test "AB989 azuredevops — the tag in the System.History entry is HTML-escaped, and unlink's entry carries no caller spelling" {
  azdo_setup
  local tag="<a href='x'>ok</a>&b"
  jq -nc --arg t "$tag" '{id: 7, rev: 3, fields: {"System.Tags": ("keep; " + $t)},
      relations: [{rel: "System.LinkTypes.Related", url: "https://dev.azure.com/o/p/_apis/wit/workItems/9"}]}' >"$STUB_ITEM"
  azdo_live _adapter_remove_tag 7 "$tag"
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  local h; h="$(jq -r '.[] | select(.path == "/fields/System.History") | .value' <<<"$(patch_body)")"
  # jq spells an escaped quote &#39; or &apos; by version; the markup is what matters.
  [[ "$h" == "Tag '&lt;a href=&"*"x&"*"&gt;ok&lt;/a&gt;&amp;b' removed by ab989-test-runner" ]] \
    || { echo "History: $h"; return 1; }
  [[ "$h" != *"<"* && "$h" != *">"* && "$h" != *"'x'"* ]] || { echo "History: $h"; return 1; }

  : >"$STUB_LOG"
  azdo_live _adapter_unlink_items 07 9 rElAtEd
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  h="$(jq -r '.[] | select(.path == "/fields/System.History") | .value' <<<"$(patch_body)")"
  [ "$h" = "Link 7 -> 9 (Related) removed by ab989-test-runner" ] || { echo "History: $h"; return 1; }
}

@test "REQ-509: azuredevops — a stale revision fails remove_tag and unlink_items instead of overwriting" {
  azdo_setup
  local st
  for st in 412 409 400; do
    export STUB_PATCH_STATUS="$st"
    : >"$STUB_LOG"
    echo '{"id":7,"rev":5,"fields":{"System.Tags":"a; b"},"relations":[{"rel":"System.LinkTypes.Related","url":"https://dev.azure.com/dummy-org/x/_apis/wit/workItems/9"}]}' >"$STUB_ITEM"
    azdo_live _adapter_remove_tag 7 b
    [ "$status" -eq 2 ] || { echo "remove_tag on a $st exited $status"; return 1; }
    [[ "$stderr" == *"changed after it was read (rev 5)"* ]]
    [ "$(jq -c '.[0]' <<<"$(patch_body)")" = '{"op":"test","path":"/rev","value":5}' ]

    : >"$STUB_LOG"
    azdo_live _adapter_unlink_items 7 9 Related
    [ "$status" -eq 2 ] || { echo "unlink_items on a $st exited $status"; return 1; }
    [[ "$stderr" == *"changed after it was read (rev 5)"* ]]
    [ "$(jq -c '.[0]' <<<"$(patch_body)")" = '{"op":"test","path":"/rev","value":5}' ]
  done
}

@test "REQ-509: azuredevops — unlink_items removes exactly the matching relation index, guarded by test /rev" {
  azdo_setup
  local base="https://dev.azure.com/dummy-org/0f1e-guid/_apis/wit/workItems"
  jq -n -c --arg b "$base" '{id: 7, rev: 4, relations: [
      {rel: "System.LinkTypes.Related",           url: "\($b)/9"},
      {rel: "System.LinkTypes.Hierarchy-Forward", url: "\($b)/9"},
      {rel: "System.LinkTypes.Hierarchy-Forward", url: "\($b)/19"},
      {rel: "System.LinkTypes.Related",           url: "\($b)/8"},
      {rel: "AttachedFile",                       url: "https://example.invalid/a"}]}' >"$STUB_ITEM"

  azdo_live _adapter_unlink_items 7 9 Parent
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  [ "$(patches)" -eq 1 ]
  grep -q '^GET .*/_apis/wit/workitems/7?.*expand=relations' "$STUB_LOG"
  local body; body="$(patch_body)"
  [ "$(jq -c '.[0]' <<<"$body")" = '{"op":"test","path":"/rev","value":4}' ]
  [ "$(jq -c '[.[] | select(.op == "remove") | .path]' <<<"$body")" = '["/relations/1"]' ]
  [[ "$(jq -r '.[] | select(.path == "/fields/System.History") | .value' <<<"$body")" == *"removed by ab989-test-runner"* ]]

  : >"$STUB_LOG"
  azdo_live _adapter_unlink_items 7 9 related
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.[] | select(.op == "remove") | .path]' <<<"$(patch_body)")" = '["/relations/0"]' ]
}

@test "REQ-509: azuredevops — unlinking a link that does not exist returns 1 and sends no write" {
  azdo_setup
  jq -n -c '{id: 7, rev: 4, relations: [
      {rel: "System.LinkTypes.Related", url: "https://dev.azure.com/o/p/_apis/wit/workItems/19"}]}' >"$STUB_ITEM"
  azdo_live _adapter_unlink_items 7 9 Related     # 19 is not 9
  [ "$status" -eq 1 ]
  azdo_live _adapter_unlink_items 7 19 Parent     # right target, other type
  [ "$status" -eq 1 ]
  echo '{"id":7,"rev":4}' >"$STUB_ITEM"           # no relations at all
  azdo_live _adapter_unlink_items 7 19 Related
  [ "$status" -eq 1 ]
  [ "$(patches)" -eq 0 ]
}

@test "REQ-509: azuredevops — unlink_items removes every relation that is the named link, highest index first" {
  azdo_setup
  local base="https://dev.azure.com/dummy-org/0f1e-guid/_apis/wit/workItems"
  jq -n -c --arg b "$base" '{id: 7, rev: 6, relations: [
      {rel: "System.LinkTypes.Related",           url: "\($b)/9"},
      {rel: "System.LinkTypes.Hierarchy-Forward", url: "\($b)/9"},
      {rel: "System.LinkTypes.Related",           url: "\($b)/19"},
      {rel: "System.LinkTypes.Related",           url: "\($b)/9"},
      {rel: "System.LinkTypes.Related",           url: "\($b)/8"}]}' >"$STUB_ITEM"
  azdo_live _adapter_unlink_items 7 9 Related
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  [ "$(patches)" -eq 1 ]
  local body; body="$(patch_body)"
  [ "$(jq -c '.[0]' <<<"$body")" = '{"op":"test","path":"/rev","value":6}' ]
  [ "$(jq -c '[.[] | select(.op == "remove") | .path]' <<<"$body")" = '["/relations/3","/relations/0"]' ]
}

@test "AB989 azuredevops — a zero-padded id names the same item and the same link" {
  azdo_setup
  jq -n -c '{id: 7, rev: 4, fields: {"System.Tags": "a; b"}, relations: [
      {rel: "System.LinkTypes.Related", url: "https://dev.azure.com/o/p/_apis/wit/workItems/9"}]}' >"$STUB_ITEM"
  azdo_live _adapter_unlink_items 007 09 Related
  [ "$status" -eq 0 ] || { echo "unlink 007 09 exited $status: $stderr"; return 1; }
  grep -q '^GET https://dev.azure.com/dummy-org/DummyProject/_apis/wit/workitems/7?' "$STUB_LOG"
  grep -q '^PATCH https://dev.azure.com/dummy-org/DummyProject/_apis/wit/workitems/7?' "$STUB_LOG"
  [ "$(jq -c '[.[] | select(.op == "remove") | .path]' <<<"$(patch_body)")" = '["/relations/0"]' ]
  : >"$STUB_LOG"
  azdo_live _adapter_remove_tag 07 b
  [ "$status" -eq 0 ] || { echo "remove_tag 07 exited $status: $stderr"; return 1; }
  grep -q '^PATCH https://dev.azure.com/dummy-org/DummyProject/_apis/wit/workitems/7?' "$STUB_LOG"
}

@test "AB989 azuredevops — a write that fails for a reason other than a stale revision does not claim nothing was written" {
  azdo_setup
  echo '{"id":7,"rev":5,"fields":{"System.Tags":"a; b"},"relations":[{"rel":"System.LinkTypes.Related","url":"https://dev.azure.com/o/p/_apis/wit/workItems/9"}]}' >"$STUB_ITEM"
  export STUB_PATCH_STATUS=503
  azdo_live _adapter_remove_tag 7 b
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"outcome is unknown"* ]] || { echo "$stderr"; return 1; }
  [[ "$stderr" != *"the write was refused"* ]]
  azdo_live _adapter_unlink_items 7 9 Related
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"outcome is unknown"* ]] || { echo "$stderr"; return 1; }
}

@test "AB989 azuredevops — link-type matching uses no bash-4-only case expansion, so link_items and unlink_items run on bash 3.2" {
  # ${v,,} ${v^^} ${v,} ${v^} are "bad substitution" on bash 3.2 (stock macOS),
  # which exits 1 — DECLINED — instead of doing the work.
  # Code lines only: a comment may name the construct it avoids.
  local hits
  hits="$(grep -nE '\$\{[A-Za-z_][A-Za-z_0-9]*(,,?|\^\^?)\}' scripts/boards/azuredevops.sh | grep -vE '^[0-9]+:[[:space:]]*#' || true)"
  [ -z "$hits" ] || { echo "bash-4-only case expansion in azuredevops.sh: $hits"; return 1; }
  # And on whatever /bin/bash is (3.2 on macOS), both verbs give the real answer.
  azdo_setup
  jq -n -c '{id: 7, rev: 4, relations: [
      {rel: "System.LinkTypes.Related", url: "https://dev.azure.com/o/p/_apis/wit/workItems/9"}]}' >"$STUB_ITEM"
  local cfg="${BATS_TEST_TMPDIR}/board-azdo32.env"
  printf '%s\n' BOARD_PLATFORM=azuredevops AZDO_ORG=dummy-org AZDO_PROJECT=DummyProject \
    AZDO_COMPONENT=dummy AZDO_COMPONENT_ID=1 AZDO_DISABLE_AAD=1 >"$cfg"
  run --separate-stderr env BOARD_CONFIG="$cfg" PATH="$STUBDIR:$PATH" AZURE_DEVOPS_EXT_PAT=dummy \
    /bin/bash "$PORT" unlink_items 7 9 related
  [ "$status" -eq 0 ] || { echo "unlink_items under /bin/bash ($(/bin/bash -c 'echo $BASH_VERSION')) exited $status: $stderr"; return 1; }
  run --separate-stderr env BOARD_CONFIG="$cfg" PATH="$STUBDIR:$PATH" AZURE_DEVOPS_EXT_PAT=dummy \
    /bin/bash "$PORT" unlink_items 7 8 RELATED
  [ "$status" -eq 1 ] || { echo "unlinking a missing link under /bin/bash exited $status: $stderr"; return 1; }
}

@test "AB989 azuredevops — a read that is not a work item is FAILED, a 404 is DECLINED, and neither writes" {
  azdo_setup
  local body
  # Not one work item with an integer revision: FAILED for both verbs.
  for body in '' '[]' 'not json' '{"id":7}' '{"id":7,"rev":"5"}' '{"id":7,"rev":2.5}' \
      '{"id":7,"rev":5} {"id":7,"rev":5}'; do
    printf '%s' "$body" >"$STUB_ITEM"
    azdo_live _adapter_remove_tag 7 x
    [ "$status" -eq 2 ] || { echo "remove_tag on '$body' exited $status"; return 1; }
    azdo_live _adapter_unlink_items 7 9 Related
    [ "$status" -eq 2 ] || { echo "unlink_items on '$body' exited $status"; return 1; }
  done
  # The part each verb reads, malformed: FAILED for that verb.
  echo '{"id":7,"rev":5,"fields":{"System.Tags":["x"]}}' >"$STUB_ITEM"
  azdo_live _adapter_remove_tag 7 x
  [ "$status" -eq 2 ]
  echo '{"id":7,"rev":5,"relations":"x"}' >"$STUB_ITEM"
  azdo_live _adapter_unlink_items 7 9 Related
  [ "$status" -eq 2 ]
  export STUB_GET_STATUS=404
  azdo_live _adapter_remove_tag 7 x
  [ "$status" -eq 1 ]
  azdo_live _adapter_unlink_items 7 9 Related
  [ "$status" -eq 1 ]
  export STUB_GET_STATUS=500
  azdo_live _adapter_remove_tag 7 x
  [ "$status" -eq 2 ]
  [ "$(patches)" -eq 0 ]
}

@test "AB989 azuredevops — invalid input is refused before any request, and no credential is a DRY-RUN" {
  azdo_setup
  echo '{"id":7,"rev":1,"fields":{"System.Tags":"a"}}' >"$STUB_ITEM"
  azdo_live _adapter_remove_tag 7x a;           [ "$status" -eq 2 ]
  azdo_live _adapter_remove_tag 7 "a;b";        [ "$status" -eq 2 ]
  azdo_live _adapter_remove_tag 7 "";           [ "$status" -eq 2 ]
  azdo_live _adapter_remove_tag 7;              [ "$status" -eq 2 ]
  azdo_live _adapter_unlink_items 7 ../9 Related; [ "$status" -eq 2 ]
  azdo_live _adapter_unlink_items 7 9 Satisfies;  [ "$status" -eq 2 ]
  azdo_live _adapter_unlink_items 7 9;            [ "$status" -eq 2 ]
  [ ! -s "$STUB_LOG" ] || { echo "a request was made: $(cat "$STUB_LOG")"; return 1; }

  PATH="$STUBDIR:$PATH" run --separate-stderr _adapter_remove_tag 7 a
  [ "$status" -eq 0 ]
  [[ "$output" == *"[DRY-RUN] Would remove tag \"a\" from work item 7"* ]]
  PATH="$STUBDIR:$PATH" run --separate-stderr _adapter_unlink_items 7 9 Parent
  [ "$status" -eq 0 ]
  [[ "$output" == *"[DRY-RUN] Would unlink"* ]]
  [ ! -s "$STUB_LOG" ]
}

@test "AB989 azuredevops — through port.sh (set -e), every path leaves no temp file behind" {
  azdo_setup
  local cfg="${BATS_TEST_TMPDIR}/board-azdo.env" priv="${BATS_TEST_TMPDIR}/private-tmp"
  printf '%s\n' BOARD_PLATFORM=azuredevops AZDO_ORG=dummy-org AZDO_PROJECT=DummyProject \
    AZDO_COMPONENT=dummy AZDO_COMPONENT_ID=1 AZDO_DISABLE_AAD=1 >"$cfg"
  mkdir -p "$priv"
  echo '{"id":7,"rev":5,"fields":{"System.Tags":"a; b"},"relations":[{"rel":"System.LinkTypes.Related","url":"https://dev.azure.com/o/p/_apis/wit/workItems/9"}]}' >"$STUB_ITEM"
  local how want
  for how in ok:0 stale:2 absent:1 malformed:2; do
    export STUB_PATCH_STATUS=""
    want="${how#*:}"
    case "$how" in
      stale:*) export STUB_PATCH_STATUS=412 ;;
      malformed:*) printf '[]' >"$STUB_ITEM" ;;
    esac
    local tag=b; [ "${how%%:*}" = absent ] && tag=zzz
    run --separate-stderr env BOARD_CONFIG="$cfg" PATH="$STUBDIR:$PATH" \
      AZURE_DEVOPS_EXT_PAT=dummy TMPDIR="$priv" bash "$PORT" remove_tag 7 "$tag"
    [ "$status" -eq "$want" ] || { echo "remove_tag $how exited $status"; return 1; }
    run --separate-stderr env BOARD_CONFIG="$cfg" PATH="$STUBDIR:$PATH" \
      AZURE_DEVOPS_EXT_PAT=dummy TMPDIR="$priv" bash "$PORT" unlink_items 7 "$([ "$tag" = b ] && echo 9 || echo 99)" Related
    [ "$status" -eq "$want" ] || { echo "unlink_items $how exited $status"; return 1; }
    [ -z "$(find "$priv" -name 'board-azdo-*' -print)" ] \
      || { echo "temp file left after $how: $(find "$priv" -name 'board-azdo-*')"; return 1; }
  done
}

# --- azuredevops: order links (AB#1135) ---

# azdo_item <rel>:<id>... — item 7 at rev 4 with these relations, spelled as
# Azure DevOps answers them (project GUID, "workItems").
azdo_item() {
  jq -nc '{id: 7, rev: 4, relations: [$ARGS.positional[] | split(":")
    | {rel: "System.LinkTypes.\(.[0])", url: "https://dev.azure.com/dummy-org/0f1e-guid/_apis/wit/workItems/\(.[1])"}]}' \
    --args "$@" >"$STUB_ITEM"
}

@test "REQ-509: azuredevops — an order link already there is found under either spelling, and nothing is written" {
  azdo_setup
  # On item 7: 9 is its Successor (7 before 9), 8 its Predecessor (8 before 7).
  azdo_item Dependency-Forward:9 Dependency-Reverse:8
  azdo_live _adapter_link_items 7 9 predecessor
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  azdo_live _adapter_link_items 07 08 Successor
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  [ "$(patches)" -eq 0 ] || { cat "$STUB_LOG"; return 1; }
  grep -q '^GET .*/workitems/7?.*expand=relations' "$STUB_LOG"

  # The other direction, another type or another item is not that link.
  azdo_item Dependency-Reverse:9 Related:9 Hierarchy-Forward:9 Dependency-Forward:19
  azdo_live _adapter_link_items 7 9 Predecessor
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  [ "$(patch_body)" = '[{"op":"add","path":"/relations/-","value":{"rel":"System.LinkTypes.Dependency-Forward","url":"https://dev.azure.com/dummy-org/DummyProject/_apis/wit/workitems/9"}}]' ] \
    || { patch_body; return 1; }
}

@test "REQ-509: azuredevops — relations that cannot be searched are FAILED, never taken as 'no such link yet'" {
  azdo_setup
  local relations
  for relations in '["x"]' '[{"rel":"System.LinkTypes.Dependency-Forward","url":7}]'; do
    echo "{\"id\":7,\"rev\":4,\"relations\":$relations}" >"$STUB_ITEM"
    azdo_live _adapter_link_items 7 9 Predecessor
    [ "$status" -eq 2 ] && [ "$(patches)" -eq 0 ] || { echo "$relations: exited $status, $(patch_body)"; return 1; }
    [[ "$stderr" == *"refusing to write"* ]] || { echo "$stderr"; return 1; }
  done
}

@test "REQ-509: azuredevops — an order link to itself is FAILED before any request, and the platform's refusal is a FAILED that names the circle" {
  azdo_setup
  azdo_item
  local type
  for type in Predecessor Successor; do
    azdo_live _adapter_link_items 7 007 "$type"
    [ "$status" -eq 2 ] || { echo "$type exited $status"; return 1; }
    [[ "$stderr" == *"before or after itself"* ]] || { echo "$stderr"; return 1; }
    PATH="$STUBDIR:$PATH" run --separate-stderr _adapter_link_items 7 7 "$type"   # no credential
    [ "$status" -eq 2 ] || { echo "DRY-RUN $type exited $status: $output"; return 1; }
    [ ! -s "$STUB_LOG" ] || { cat "$STUB_LOG"; return 1; }
  done

  export STUB_PATCH_STATUS=400
  azdo_live _adapter_link_items 7 9 Successor
  [ "$status" -eq 2 ] || { echo "a refused write exited $status"; return 1; }
  # Why Azure DevOps refused it is not stated as known.
  [[ "$stderr" == *"If Azure DevOps refused it, the link may close a circle"* ]] || { echo "$stderr"; return 1; }
  # Only an order link is explained that way.
  azdo_live _adapter_link_items 7 9 Related
  [ "$status" -eq 2 ]
  [[ "$stderr" != *"circle"* ]] || { echo "$stderr"; return 1; }
}

@test "REQ-509: azuredevops — unlink_items removes one order link from either end, guarded by test /rev, and declines a missing one" {
  azdo_setup
  azdo_item Related:9 Dependency-Reverse:9 Hierarchy-Forward:9 Dependency-Forward:19 Dependency-Forward:9
  local row type want
  for row in predecessor:4:Predecessor SUCCESSOR:1:Successor; do
    IFS=: read -r type want row <<<"$row"
    : >"$STUB_LOG"
    azdo_live _adapter_unlink_items 7 09 "$type"
    [ "$status" -eq 0 ] || { echo "$type: $stderr"; return 1; }
    [ "$(patches)" -eq 1 ]
    [ "$(patch_body)" = "[{\"op\":\"test\",\"path\":\"/rev\",\"value\":4},{\"op\":\"remove\",\"path\":\"/relations/$want\"},{\"op\":\"add\",\"path\":\"/fields/System.History\",\"value\":\"Link 7 -> 9 ($row) removed by ab989-test-runner\"}]" ] \
      || { echo "$type: $(patch_body)"; return 1; }
  done

  : >"$STUB_LOG"
  azdo_item Related:9 Dependency-Reverse:9 Dependency-Forward:19
  azdo_live _adapter_unlink_items 7 9 Predecessor
  [ "$status" -eq 1 ] || { echo "a missing link exited $status"; return 1; }
  [ "$(patches)" -eq 0 ]
  PATH="$STUBDIR:$PATH" run --separate-stderr _adapter_unlink_items 7 9 Successor     # no credential
  [ "$status" -eq 0 ]
  [[ "$output" == *"[DRY-RUN] Would unlink"*"Successor (System.LinkTypes.Dependency-Reverse)"* ]] || { echo "$output"; return 1; }
}

@test "REQ-509: azuredevops — a refused order link carries the platform's own reason, and a lost request is not reported as a refusal" {
  azdo_setup
  azdo_item
  export STUB_PATCH_STATUS=400
  export STUB_PATCH_BODY='{"$id":"1","message":"stub refusal: this link would create a circular relationship","errorCode":0}'
  azdo_live _adapter_link_items 7 9 Predecessor
  [ "$status" -eq 2 ] || { echo "a refused write exited $status"; return 1; }
  [[ "$stderr" == *"returned 400"*"stub refusal: this link would create a circular relationship"* ]] || { echo "$stderr"; return 1; }

  # Invisible and bidi characters in that reason do not reach the terminal.
  export STUB_PATCH_BODY='{"message":"circle \u202etxet\u200b \u001b[2K"}'
  azdo_live _adapter_link_items 7 9 Predecessor
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"returned 400 (unexpected status): circle ?txet? [2K"* ]] || { printf '%q\n' "$stderr"; return 1; }

  # curl 28, a timeout: FAILED too, told apart only by what stderr says.
  export STUB_PATCH_EXIT=28
  azdo_live _adapter_link_items 7 9 Predecessor
  [ "$status" -eq 2 ] || { echo "a lost request exited $status"; return 1; }
  [[ "$stderr" == *"request did not complete"*"outcome is unknown"* ]] || { echo "$stderr"; return 1; }
  [[ "$stderr" != *"returned 400"* ]] || { echo "$stderr"; return 1; }
}

# --------------------------------------------------------------------------
# github adapter — gh stubbed on PATH, every call recorded
# --------------------------------------------------------------------------

# gh_setup — configure and source the adapter, and install a gh stub that
# reports a logged-in session, answers the labels query from $STUB_LABELS and
# the parent query from $STUB_PARENT (a file holding just NOT_FOUND answers as
# gh does for a missing issue: an error, exit 1), accepts removeSubIssue from #4
# (STUB_REMOVED, when set, is the answer) and
# `issue edit`, and logs every call's argv (one per line) to $STUB_LOG.
gh_setup() {
  export GITHUB_OWNER=Dummy-Owner GITHUB_REPO=dummy-repo GITHUB_PROJECT_ID=PVT_dummy BOARD_PLATFORM=github
  # shellcheck source=/dev/null
  source "${REPO_ROOT}/scripts/boards/github.sh"
  STUBDIR="${BATS_TEST_TMPDIR}/ghstub"
  mkdir -p "$STUBDIR"
  export STUB_LOG="${BATS_TEST_TMPDIR}/gh.log"
  export STUB_LABELS="${BATS_TEST_TMPDIR}/labels.json" STUB_PARENT="${BATS_TEST_TMPDIR}/parent.json"
  : >"$STUB_LOG"
  cat >"$STUBDIR/gh" <<'SH'
#!/bin/bash
printf '%s\n' "$*" >>"$STUB_LOG"
removed='{"data":{"removeSubIssue":{"issue":{"number":4}}}}'
case "$1 $2" in
  "auth status") exit 0 ;;
  "issue edit") [ -z "${STUB_EDIT_FAIL:-}" ] || exit 1; exit 0 ;;
  "api graphql")
    case "$*" in
      *removeSubIssue*) echo "${STUB_REMOVED-"$removed"}"; exit 0 ;;
      *labels*) src="$STUB_LABELS" ;;
      *parent*) src="$STUB_PARENT" ;;
      *) echo "unexpected query" >&2; exit 1 ;;
    esac
    # The file holding NOT_FOUND answers as gh does for a missing issue.
    if [ "$(cat "$src")" = NOT_FOUND ]; then
      echo "GraphQL: Could not resolve to an issue or pull request with the number of 999. (repository.issue)" >&2
      exit 1
    fi
    cat "$src" ;;
  *) echo "unexpected gh call: $*" >&2; exit 1 ;;
esac
SH
  chmod +x "$STUBDIR/gh"
}

gh_live() { PATH="$STUBDIR:$PATH" run --separate-stderr "$@"; }

@test "REQ-509: github — remove_tag removes the label under the spelling the issue carries, and only that label" {
  gh_setup
  # Neighbours that contain the label, or that it contains, are other labels.
  echo '{"data":{"repository":{"issue":{"labels":{"nodes":[{"name":"agent-ready"},{"name":"drop-me-too"},{"name":"drop"},{"name":"xdrop-me"},{"name":"Drop-Me"}]}}}}}' >"$STUB_LABELS"
  gh_live _adapter_remove_tag 5 drop-me
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  [ "$(grep -c '^issue edit' "$STUB_LOG")" -eq 1 ]
  grep -qx 'issue edit 5 --repo Dummy-Owner/dummy-repo --remove-label Drop-Me' "$STUB_LOG"
}

@test "REQ-509: github — remove_tag of a label the issue does not carry returns 1 and edits nothing" {
  gh_setup
  echo '{"data":{"repository":{"issue":{"labels":{"nodes":[{"name":"agent-ready"}]}}}}}' >"$STUB_LABELS"
  gh_live _adapter_remove_tag 5 missing
  [ "$status" -eq 1 ]
  # A label literally named like a sentinel is still just a label.
  echo '{"data":{"repository":{"issue":{"labels":{"nodes":[{"name":"missing"}]}}}}}' >"$STUB_LABELS"
  gh_live _adapter_remove_tag 5 other
  [ "$status" -eq 1 ]
  # Only neighbours of the label (a superstring, a substring): not the label.
  echo '{"data":{"repository":{"issue":{"labels":{"nodes":[{"name":"drop-me-too"},{"name":"xdrop-me"},{"name":"drop"}]}}}}}' >"$STUB_LABELS"
  gh_live _adapter_remove_tag 5 drop-me
  [ "$status" -eq 1 ]
  # A missing issue is GitHub's NOT_FOUND error: DECLINED.
  echo NOT_FOUND >"$STUB_LABELS"
  gh_live _adapter_remove_tag 5 agent-ready
  [ "$status" -eq 1 ]
  # A successful answer with no issue object in it is malformed: FAILED.
  for body in '' '{}' '{"data":null}' '{"data":{"repository":null}}' '{"data":{"repository":{"issue":null}}}' \
      '{"data":{"repository":{"issue":{"labels":{"nodes":"x"}}}}}'; do
    printf '%s' "$body" >"$STUB_LABELS"
    gh_live _adapter_remove_tag 5 agent-ready
    [ "$status" -eq 2 ] || { echo "labels answer '$body' exited $status"; return 1; }
  done
  [ "$(grep -c '^issue edit' "$STUB_LOG" || true)" -eq 0 ]
}

@test "REQ-509: github — unlink_items Parent removes the sub-issue only when that link exists" {
  gh_setup
  echo '{"data":{"repository":{"issue":{"id":"I_child","repository":{"nameWithOwner":"Dummy-Owner/dummy-repo"},"parent":{"id":"I_parent","number":4,"repository":{"nameWithOwner":"dummy-owner/DUMMY-repo"}}}}}}' >"$STUB_PARENT"
  gh_live _adapter_unlink_items 4 5 Parent
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  [ "$(grep -c 'removeSubIssue' "$STUB_LOG")" -eq 1 ]
  grep 'removeSubIssue' "$STUB_LOG" | grep -q -- '-f p=I_parent -f c=I_child'

  : >"$STUB_LOG"
  gh_live _adapter_unlink_items 3 5 Parent            # #5's parent is #4, not #3
  [ "$status" -eq 1 ]
  echo '{"data":{"repository":{"issue":{"id":"I_child","repository":{"nameWithOwner":"Dummy-Owner/dummy-repo"},"parent":{"id":"I_x","number":4,"repository":{"nameWithOwner":"other/repo"}}}}}}' >"$STUB_PARENT"
  gh_live _adapter_unlink_items 4 5 Parent            # #4 of another repository
  [ "$status" -eq 1 ]
  echo '{"data":{"repository":{"issue":{"id":"I_child","repository":{"nameWithOwner":"Dummy-Owner/dummy-repo"},"parent":null}}}}' >"$STUB_PARENT"
  gh_live _adapter_unlink_items 4 5 Parent
  [ "$status" -eq 1 ]
  printf '' >"$STUB_PARENT"
  gh_live _adapter_unlink_items 4 5 Parent            # an empty answer is not "no link"
  [ "$status" -eq 2 ]
  local body
  for body in '{}' '{"data":null}' '{"data":{"repository":null}}' '{"data":{"repository":{"issue":null}}}'; do
    printf '%s' "$body" >"$STUB_PARENT"
    gh_live _adapter_unlink_items 4 5 Parent
    [ "$status" -eq 2 ] || { echo "parent answer '$body' exited $status"; return 1; }
  done
  echo NOT_FOUND >"$STUB_PARENT"                      # #5 does not exist
  gh_live _adapter_unlink_items 4 5 Parent
  [ "$status" -eq 1 ]
  [ "$(grep -c 'removeSubIssue' "$STUB_LOG" || true)" -eq 0 ]
}

@test "AB989 github — zero-padded numbers name the same issues, and unlink leaves no temp file on any path" {
  gh_setup
  echo '{"data":{"repository":{"issue":{"id":"I_child","repository":{"nameWithOwner":"Dummy-Owner/dummy-repo"},"parent":{"id":"I_parent","number":4,"repository":{"nameWithOwner":"Dummy-Owner/dummy-repo"}}}}}}' >"$STUB_PARENT"
  gh_live _adapter_unlink_items 004 05 Parent
  [ "$status" -eq 0 ] || { echo "unlink 004 05 exited $status: $stderr"; return 1; }
  grep 'parent' "$STUB_LOG" | grep -q -- '-F n=5$'
  [ "$(grep -c 'removeSubIssue' "$STUB_LOG")" -eq 1 ]
  echo '{"data":{"repository":{"issue":{"labels":{"nodes":[{"name":"agent-ready"}]}}}}}' >"$STUB_LABELS"
  : >"$STUB_LOG"
  gh_live _adapter_remove_tag 0005 agent-ready
  [ "$status" -eq 0 ] || { echo "remove_tag 0005 exited $status: $stderr"; return 1; }
  grep -qx 'issue edit 5 --repo Dummy-Owner/dummy-repo --remove-label agent-ready' "$STUB_LOG"

  # Through the port, with a private TMPDIR: removed, not linked, and a failed
  # mutation all leave nothing behind.
  local cfg="${BATS_TEST_TMPDIR}/board-gh.env" priv="${BATS_TEST_TMPDIR}/private-tmp"
  printf '%s\n' BOARD_PLATFORM=github GITHUB_OWNER=Dummy-Owner GITHUB_REPO=dummy-repo GITHUB_PROJECT_ID=PVT_dummy >"$cfg"
  mkdir -p "$priv"
  local from want
  for from in 4:0 3:1; do
    want="${from#*:}"
    run --separate-stderr env BOARD_CONFIG="$cfg" PATH="$STUBDIR:$PATH" TMPDIR="$priv" bash "$PORT" unlink_items "${from%%:*}" 5 Parent
    [ "$status" -eq "$want" ] || { echo "unlink from ${from%%:*} exited $status: $stderr"; return 1; }
  done
  [ -z "$(find "$priv" -name 'board-github*' -print)" ] || { echo "temp file left: $(find "$priv" -name 'board-github*')"; return 1; }
}

@test "REQ-509: github — unlink_items Related is UNSUPPORTED (exit 2; under legacy-exit2 told apart from FAILED by stderr only), and calls nothing" {
  gh_setup
  gh_live _adapter_unlink_items 4 5 Related
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"UNSUPPORTED"* ]]
  [[ "$stderr" == *"not supported"* ]]
  [ ! -s "$STUB_LOG" ]
  # The same answer through the port, in either write mode.
  local cfg="${BATS_TEST_TMPDIR}/board-gh.env"
  printf '%s\n' BOARD_PLATFORM=github GITHUB_OWNER=Dummy-Owner GITHUB_REPO=dummy-repo GITHUB_PROJECT_ID=PVT_dummy >"$cfg"
  run --separate-stderr env BOARD_CONFIG="$cfg" PATH="$STUBDIR:$PATH" bash "$PORT" unlink_items 4 5 related
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"UNSUPPORTED"* ]]
  run --separate-stderr env BOARD_CONFIG="$cfg" BOARD_DRY_RUN=1 PATH="$STUBDIR:$PATH" bash "$PORT" unlink_items 4 5 Related
  [ "$status" -eq 2 ]
  # An unknown type is an error, not UNSUPPORTED.
  gh_live _adapter_unlink_items 4 5 Satisfies
  [ "$status" -eq 2 ]
  [[ "$stderr" != *"UNSUPPORTED"* ]]
}

# --- github: order links (AB#1135) ---

# gh_order_setup <first>:<second>... — gh_setup, with a gh that keeps issue
# dependencies in $STUB_ORDER (one "<first> <second>" line each: #second is
# blocked by #first), answers the queries from it and applies the two mutations.
# As GraphQL does, it answers totalCount and the issue's own repository only
# where the query selects them. An issue number from 900 up is in another
# repository, from 990 up GitHub does not show it (null); #404 does not exist.
# What a test can change:
#   STUB_NODE     the whole answer to a query by node id. Here and in STUB_ISSUE
#                 EMPTY is no body, BLANK only whitespace, DOWN a 502, GONE an
#                 error "no such node"
#   STUB_ISSUE    "<n> <the whole answer to a query for issue n>"
#   STUB_MORE     how many links of each list are counted but not in its nodes
#   STUB_REPO     what the repository is called now
#   STUB_PROJECT  the Project the issue is in, none when empty
#   STUB_WRITE    DOWN: a mutation fails with STUB_ERROR (a 502). Anything else
#                 is the whole answer to a mutation (as in STUB_NODE), once done
#   STUB_PARTIAL  an error that comes with every answer that holds an issue, and
#                 with STUB_WRITE's answer
gh_order_setup() {
  gh_setup
  export STUB_ORDER="${BATS_TEST_TMPDIR}/order.txt" STUB_NODE="" STUB_ISSUE="" STUB_MORE=0 STUB_WRITE="" STUB_PARTIAL=""
  export STUB_REPO=dummy-owner/Dummy-Repo STUB_PROJECT=PVT_dummy STUB_ERROR="HTTP 502: Bad Gateway"
  printf '%s\n' "$@" | tr ':' ' ' | grep . >"$STUB_ORDER" || true
  cat >"$STUBDIR/gh" <<'SH'
#!/bin/bash
printf '%s\n' "$*" >>"$STUB_LOG"
[ "$1 $2" != "auth status" ] || exit 0
[ "$1 $2" = "api graphql" ] || { echo "unexpected gh call: $*" >&2; exit 1; }
q="" n="" i="" b="" p="" c=""
for a in "$@"; do
  case "$a" in query=*) q="${a#*=}" ;; n=*) n="${a#*=}" ;; i=*) i="${a#*=}" ;; b=*) b="${a#*=}" ;; p=*) p="${a#*=}" ;; c=*) c="${a#*=}" ;; esac
done
partial() { [ -z "$STUB_PARTIAL" ] || { printf '%s\n' "$STUB_PARTIAL" >&2; exit 1; }; }
canned() {
  case "$1" in
    DOWN) echo "HTTP 502: Bad Gateway" >&2; exit 1 ;;
    GONE) echo "GraphQL: Could not resolve to a node with the global id of '$i'." >&2; exit 1 ;;
    EMPTY) ;;
    BLANK) printf ' \n' ;;
    *) printf '%s' "$1"; partial ;;
  esac
  exit 0
}
# done_as <mutation> <issue number> — the mutation's answer: the issue it names.
done_as() { [ -z "$STUB_WRITE" ] || canned "$STUB_WRITE"; echo '{"data":{"'"$1"'":{"issue":{"number":'"$2"'}}}}'; exit 0; }
case "$q" in mutation*) [ "$STUB_WRITE" != DOWN ] || { printf '%s\n' "$STUB_ERROR" >&2; exit 1; } ;; esac
case "$q" in
  mutation*"{addBlockedBy(input:{issueId:\$i,blockingIssueId:\$b})"*)
    echo "${b#I_} ${i#I_}" >>"$STUB_ORDER"; done_as addBlockedBy "${i#I_}" ;;
  mutation*"{removeBlockedBy(input:{issueId:\$c,blockingIssueId:\$p})"*)
    grep -vx "${p#I_} ${c#I_}" "$STUB_ORDER" >"$STUB_ORDER.new"; mv "$STUB_ORDER.new" "$STUB_ORDER"; done_as removeBlockedBy "${c#I_}" ;;
  mutation*) echo "unexpected mutation" >&2; exit 1 ;;
  *"node(id:"*) [ -z "$STUB_NODE" ] || canned "$STUB_NODE"; n="${i#I_}" ;;
  *) [ "$n" != "${STUB_ISSUE%% *}" ] || canned "${STUB_ISSUE#* }" ;;
esac
[ "$n" != 404 ] || { echo "GraphQL: Could not resolve to an Issue with the number of 404." >&2; exit 1; }
flat="$(printf '%s' "$q" | tr -d ' \n')"
has() { local t; for t in "$@"; do case "$flat" in *"$t"*) echo true; return ;; esac; done; echo false; }
jq -Rn --argjson n "$n" --argjson more "$STUB_MORE" --arg repo "$STUB_REPO" --arg project "$STUB_PROJECT" \
  --argjson own "$(has 'issue(number:$n){repository{nameWithOwner}' 'issue(number:$n){idrepository{nameWithOwner}')" \
  --argjson before "$(has 'blockedBy(first:100){totalCount')" --argjson after "$(has 'blocking(first:100){totalCount')" '
  def issue: if . >= 990 then null else
    {id: "I_\(.)", number: ., repository: {nameWithOwner: (if . >= 900 then "other/repo" else $repo end)}} end;
  def listed($total): {nodes: .} + if $total then {totalCount: (length + $more)} else {} end;
  [inputs | split(" ") | map(tonumber)] as $o
  | ($n | issue) + {parent: null, subIssues: {nodes: []},
      projectItems: {nodes: [{project: {id: ($project | select(. != ""))}, sa: {text: "#3"}}]},
      blockedBy: ([$o[] | select(.[1] == $n) | .[0] | issue] | listed($before)),
      blocking: ([$o[] | select(.[0] == $n) | .[1] | issue] | listed($after))}
  | if $own then . else del(.repository) end
  | {data: {repository: {issue: .}, node: .}}' "$STUB_ORDER"
partial
SH
}
order_links() { sort "$STUB_ORDER" | tr ' \n' ':,'; }
gh_writes() { grep -c 'mutation' "$STUB_LOG" || true; }
# gh_refuses <text> <op> <args...> — FAILED (2) saying <text>, no mutation sent.
gh_refuses() {
  local text="$1"; shift
  : >"$STUB_LOG"
  gh_live "$@"
  [ "$status" -eq 2 ] || { echo "$* exited $status: $stderr"; return 1; }
  [[ "$stderr" == *"$text"* ]] || { echo "$*: $stderr"; return 1; }
  [ "$(gh_writes)" -eq 0 ] || { echo "$* wrote: $(cat "$STUB_LOG")"; return 1; }
}

@test "REQ-509: github — an order link is an issue dependency: recorded from either end, read back with its direction, and removed" {
  gh_order_setup
  gh_live _adapter_link_items 4 5 predecessor
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  gh_live _adapter_link_items 06 05 Successor
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  [ "$(order_links)" = "4:5,5:6," ] || { order_links; return 1; }

  # The type says what the OTHER issue is, as Parent and Child do here.
  gh_live _adapter_get_relations 5
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  [ "$(jq -c . <<<"$output")" = '[{"type":"Predecessor","number":4},{"type":"Successor","number":6},{"type":"Satisfies","number":3}]' ] || { echo "$output"; return 1; }

  # Already there, under either spelling: nothing written.
  : >"$STUB_LOG"
  gh_live _adapter_link_items 4 5 Predecessor
  [ "$status" -eq 0 ]
  gh_live _adapter_link_items 5 4 Successor
  [ "$status" -eq 0 ]
  [ "$(gh_writes)" -eq 0 ] || { cat "$STUB_LOG"; return 1; }

  # Not there: declined, whichever end is named. #404 does not exist.
  local row
  for row in "5 4 Predecessor" "4 5 Successor" "4 6 Predecessor" "4 404 Predecessor"; do
    # shellcheck disable=SC2086  # three arguments
    gh_live _adapter_unlink_items $row
    [ "$status" -eq 1 ] || { echo "unlink $row exited $status: $stderr"; return 1; }
  done
  gh_live _adapter_link_items 404 4 Predecessor
  [ "$status" -eq 1 ]
  gh_live _adapter_link_items 4 404 Predecessor
  [ "$status" -eq 1 ]
  [ "$(gh_writes)" -eq 0 ] || { cat "$STUB_LOG"; return 1; }

  gh_live _adapter_unlink_items 5 04 SUCCESSOR
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  [ "$(order_links)" = "5:6," ] || { order_links; return 1; }
  gh_live _adapter_unlink_items 5 6 Predecessor
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  [ -z "$(order_links)" ] || { order_links; return 1; }
}

@test "REQ-509: github — an order link to itself or one that closes a circle is FAILED and nothing is written" {
  # 1 before 2 before 3 before 1 is a circle GitHub already holds.
  gh_order_setup 4:5 5:6 6:7 4:7 1:2 2:3 3:1
  gh_refuses "before or after itself" _adapter_link_items 4 04 Predecessor
  [ ! -s "$STUB_LOG" ] || { cat "$STUB_LOG"; return 1; }
  gh_refuses "would close a circle" _adapter_link_items 5 4 Predecessor
  gh_refuses "would close a circle" _adapter_link_items 7 4 Predecessor
  gh_refuses "would close a circle" _adapter_link_items 4 7 Successor
  gh_refuses "would close a circle" _adapter_link_items 6 4 Predecessor

  # The search ends on a board that holds a circle, and each issue is read once.
  : >"$STUB_LOG"
  gh_live _adapter_link_items 2 8 Predecessor
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  [ "$(grep -c 'node(id:' "$STUB_LOG")" -eq 3 ] || { cat "$STUB_LOG"; return 1; }
  # Two ways lead from #7 back to #4: 4, 5 and 6 are read once each.
  : >"$STUB_LOG"
  gh_live _adapter_link_items 7 1 Predecessor
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  [ "$(grep -c 'node(id:' "$STUB_LOG")" -eq 3 ] || { cat "$STUB_LOG"; return 1; }
  gh_refuses "would close a circle" _adapter_link_items 3 5 Predecessor
}

# gh_unread_lists — what is not one issue with its whole list of blocking
# issues, one per line, ISSUE(...) being an answer with that issue in it.
gh_unread_lists() {
  local list whole='ISSUE({"id":"I_3","blockedBy":{"totalCount":0,"nodes":[]}})'
  printf '%s\n' EMPTY BLANK 'not json' '{}' '{"data":null}' '[]' 'ISSUE(null)' 'ISSUE("x")' 'ISSUE({"id":"I_3"})' \
    "${whole/\"id\":\"I_3\",/}" "${whole/\"I_3\"/7}" "$whole$whole"
  for list in null '[]' '{"totalCount":0}' '{"totalCount":0,"nodes":null}' '{"totalCount":1,"nodes":"x"}' '{"nodes":[]}' \
      '{"totalCount":null,"nodes":[]}' '{"totalCount":"0","nodes":[]}' '{"totalCount":1,"nodes":[]}' '{"totalCount":0,"nodes":[{"id":"I_2"}]}' \
      '{"totalCount":1,"nodes":[null]}' '{"totalCount":1,"nodes":["I_2"]}' '{"totalCount":1,"nodes":[{}]}' \
      '{"totalCount":1,"nodes":[{"id":null}]}' '{"totalCount":1,"nodes":[{"id":7}]}' '{"totalCount":1,"nodes":[{"id":""}]}'; do
    printf '%s\n' "ISSUE({\"id\":\"I_3\",\"blockedBy\":$list})"
  done
}

@test "REQ-509: github — an order that cannot be read is FAILED, never taken as free of a circle" {
  # 3 before 4, and the link asked for is 4 before 5: 4, 5 and then 3 are read.
  gh_order_setup 3:4
  local body answer n=0 node='{"data":{"node":' issue='{"data":{"repository":{"issue":'
  while IFS= read -r body; do
    n=$((n + 1))
    answer="${body//ISSUE(/$node}"
    export STUB_ISSUE="" STUB_NODE="${answer//)/"}}"}"
    gh_refuses "a circle cannot be ruled out" _adapter_link_items 4 5 Predecessor || { echo "3: $body"; return 1; }
    answer="${body//ISSUE(/$issue}"
    answer="${answer//)/"}}}"}"
    export STUB_NODE="" STUB_ISSUE="4 $answer"
    gh_refuses "whole list of the issues that come before it" _adapter_link_items 4 5 Predecessor || { echo "4: $body"; return 1; }
    export STUB_ISSUE="5 $answer"
    gh_refuses "whole list of the issues that come before it" _adapter_link_items 5 4 Successor || { echo "5: $body"; return 1; }
  done < <(gh_unread_lists)
  [ "$n" -eq 28 ] || { echo "$n answers"; return 1; }
  # The same link, once the order can be read.
  export STUB_ISSUE=""
  gh_live _adapter_link_items 4 5 Predecessor
  [ "$status" -eq 0 ] && [ "$(order_links)" = "3:4,4:5," ] || { order_links; echo "$stderr"; return 1; }
}

@test "REQ-509: github — an order link beyond an issue GitHub does not show, or a list it cuts short, is FAILED" {
  # What comes before #3 is hidden, and could lead back to #5.
  gh_order_setup 990:3 3:4
  gh_refuses "a circle cannot be ruled out" _adapter_link_items 4 5 Predecessor
  gh_refuses "whole list of the issues that come before it" _adapter_link_items 3 5 Predecessor
  echo "3 4" >"$STUB_ORDER"
  export STUB_MORE=1
  gh_refuses "whole list of the issues that come before it" _adapter_link_items 4 5 Predecessor
}

@test "REQ-509: github — what the issues of an order link block does not count against it" {
  # Whoever may edit #6 to #305 can say that #4 and #5 block them.
  gh_order_setup
  local i; for i in $(seq 6 305); do echo "5 $i"; echo "4 $i"; done >"$STUB_ORDER"
  gh_live _adapter_link_items 4 5 Predecessor
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  [ "$(grep -c 'node(id:' "$STUB_LOG" || true)" -eq 0 ] || { cat "$STUB_LOG"; return 1; }
  grep -qx "4 5" "$STUB_ORDER"
}

@test "REQ-509: github — a failed read while following the order is FAILED and nothing is written" {
  gh_order_setup 3:4
  local how
  # GONE is what reads as DECLINED on the first issue; part way it is FAILED.
  for how in DOWN GONE; do
    export STUB_NODE="$how"
    gh_refuses "a circle cannot be ruled out" _adapter_link_items 4 5 Predecessor
  done
}

@test "REQ-509: github — a circle is found along any branch, and exactly 200 issues may be followed" {
  # 5 and 10 come before #4; 11 is reached through 10 only, after 5 has added to the queue.
  gh_order_setup 5:4 10:4 6:5 11:10
  gh_refuses "would close a circle" _adapter_link_items 4 11 Predecessor

  # 6 through 205 come before #4: 200 issues.
  local i
  { echo "6 4"; for i in $(seq 6 204); do echo "$((i + 1)) $i"; done; } >"$STUB_ORDER"
  : >"$STUB_LOG"
  gh_live _adapter_link_items 4 5 Predecessor
  [ "$status" -eq 0 ] || { echo "200 issues: $stderr"; return 1; }
  [ "$(grep -c 'node(id:' "$STUB_LOG")" -eq 200 ] || { grep -c 'node(id:' "$STUB_LOG"; return 1; }
  grep -qx "4 5" "$STUB_ORDER" || return 1
  # One more, and the same link is refused.
  { echo "6 4"; for i in $(seq 6 205); do echo "$((i + 1)) $i"; done; } >"$STUB_ORDER"
  gh_refuses "more than 200 issues" _adapter_link_items 4 5 Predecessor
}

@test "REQ-509: github — unlink_items removes the named order link of several, and says 'no such link' only of a list it can see whole" {
  gh_order_setup 4:5 6:5 7:5
  gh_live _adapter_unlink_items 6 5 Predecessor
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  [ "$(order_links)" = "4:5,7:5," ] || { order_links; return 1; }

  # Something is missing from the list, hidden (990) or left out: a link that is
  # in it still goes, one that is not may be the missing one.
  echo "990 5" >>"$STUB_ORDER"
  gh_refuses "not every issue that comes before #5" _adapter_unlink_items 6 5 Predecessor
  gh_live _adapter_unlink_items 5 7 Successor
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  echo "4 5" >"$STUB_ORDER"
  export STUB_MORE=1
  gh_refuses "not every issue that comes before #5" _adapter_unlink_items 6 5 Predecessor
  gh_live _adapter_unlink_items 4 5 Predecessor
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  [ -z "$(order_links)" ] || { order_links; return 1; }

  # An answer without the list, or without the issue's repository, is FAILED.
  local issue own='"id":"I_5","repository":{"nameWithOwner":"o/r"}'
  for issue in '"id":"I_5"' "$own" '"id":"I_5","blockedBy":{"totalCount":0,"nodes":[]}' "$own"',"blockedBy":{"nodes":[]}'; do
    export STUB_ISSUE="5 {\"data\":{\"repository\":{\"issue\":{$issue}}}}"
    gh_refuses "not an issue with its Predecessor links" _adapter_unlink_items 4 5 Predecessor || { echo "$issue"; return 1; }
  done
  # Two documents are not one answer, though the first holds the link.
  issue="{\"data\":{\"repository\":{\"issue\":{$own,\"blockedBy\":{\"totalCount\":1,\"nodes\":[{\"id\":\"I_4\",\"number\":4,\"repository\":{\"nameWithOwner\":\"o/r\"}}]}}}}}"
  export STUB_ISSUE="5 $issue{}"
  gh_refuses "not an issue with its Predecessor links" _adapter_unlink_items 4 5 Predecessor
}

@test "REQ-509: github — an order link to an issue in another repository is answered with a null number, never as this repository's" {
  gh_order_setup 904:5 5:906 4:5
  export STUB_PROJECT=""
  gh_live _adapter_get_relations 5
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  [ "$(jq -c 'sort_by([.type, .number])' <<<"$output")" = \
    '[{"type":"Predecessor","number":null},{"type":"Predecessor","number":4},{"type":"Successor","number":null}]' ] || { echo "$output"; return 1; }
  gh_live _adapter_unlink_items 904 5 Predecessor      # not #904 of this repository
  [ "$status" -eq 1 ]
  [ "$(gh_writes)" -eq 0 ]
}

# gh_relations <id> <json> — get_relations <id> is PERFORMED and answers <json>.
gh_relations() {
  gh_live _adapter_get_relations "$1"
  [ "$status" -eq 0 ] && [ "$(jq -c . <<<"$output")" = "$2" ] || { echo "#$1 exited $status: '$output' $stderr"; return 1; }
}

@test "REQ-509: github — get_relations answers an issue outside the Project, and shows that a link is hidden or missing from the list" {
  gh_order_setup
  export STUB_PROJECT=""
  # An array all the same, without the Satisfies text that the Project holds.
  gh_relations 9 '[]'
  gh_live _adapter_link_items 4 9 Predecessor
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  gh_relations 9 '[{"type":"Predecessor","number":4}]'
  export STUB_PROJECT=PVT_another
  gh_relations 9 '[{"type":"Predecessor","number":4}]'

  # A null node: GitHub holds the link and does not show the issue.
  printf '%s\n' "990 5" "5 991" >"$STUB_ORDER"
  gh_relations 5 '[{"type":"Predecessor","number":null},{"type":"Successor","number":null}]'
  # More links counted than answered: neither list reads as complete.
  echo "4 5" >"$STUB_ORDER"
  export STUB_MORE=2
  gh_relations 5 '[{"type":"Predecessor","number":4},{"type":"Predecessor","number":null},{"type":"Successor","number":null}]'
}

@test "REQ-509: github — get_relations is FAILED, with nothing on stdout, for an answer that is not an issue with its order lists" {
  gh_order_setup
  local ok='{"totalCount":0,"nodes":[]}' repo='"repository":{"nameWithOwner":"o/r"}' body n=0
  while IFS= read -r body; do
    n=$((n + 1))
    export STUB_ISSUE="5 $body"
    gh_live _adapter_get_relations 5
    [ "$status" -eq 2 ] && [ -z "$output" ] && [[ "$stderr" == *"not an issue with its order links"* ]] \
      || { echo "'$body' exited $status: '$output' $stderr"; return 1; }
  done <<JSON
EMPTY
BLANK
not json
{}
{"data":null}
{"data":{"repository":null}}
{"data":{"repository":{"issue":null}}}
{"data":{"repository":{"issue":{$repo,"blocking":$ok}}}}
{"data":{"repository":{"issue":{$repo,"blockedBy":$ok}}}}
{"data":{"repository":{"issue":{$repo,"blockedBy":null,"blocking":$ok}}}}
{"data":{"repository":{"issue":{$repo,"blockedBy":{"totalCount":0,"nodes":null},"blocking":$ok}}}}
{"data":{"repository":{"issue":{$repo,"blockedBy":{"nodes":[]},"blocking":$ok}}}}
{"data":{"repository":{"issue":{$repo,"blockedBy":$ok,"blocking":{"totalCount":0,"nodes":"x"}}}}}
{"data":{"repository":{"issue":{"blockedBy":$ok,"blocking":$ok}}}}
{"data":{"repository":{"issue":{$repo,"blockedBy":$ok,"blocking":$ok}}}}{"data":{}}
JSON
  [ "$n" -eq 15 ] || { echo "$n answers"; return 1; }
}

@test "REQ-509: github — after the repository was renamed its links are still its own" {
  # board.env still says Dummy-Owner/dummy-repo; GitHub answers the new name.
  gh_order_setup 4:5 5:6
  export STUB_REPO=New-Owner/new-name STUB_PROJECT=""
  gh_relations 5 '[{"type":"Predecessor","number":4},{"type":"Successor","number":6}]'
  gh_live _adapter_unlink_items 4 5 Predecessor
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  [ "$(order_links)" = "5:6," ] || { order_links; return 1; }

  # The parent and a Satisfies text likewise, the text under either name; what
  # is in another repository still is not this one's.
  local lists='"blockedBy":{"totalCount":0,"nodes":[]},"blocking":{"totalCount":0,"nodes":[]}'
  local text='#1 New-owner/new-name#2 dummy-owner/dummy-repo#3 other/new-name#4'
  local issue='"id":"I_5","repository":{"nameWithOwner":"New-Owner/new-name"},'"$lists"',"projectItems":{"nodes":[{"project":{"id":"PVT_dummy"},"sa":{"text":"'"$text"'"}}]}'
  local satisfies='{"type":"Satisfies","number":1},{"type":"Satisfies","number":2},{"type":"Satisfies","number":3}'
  export STUB_ISSUE="5 {\"data\":{\"repository\":{\"issue\":{$issue,\"parent\":{\"number\":4,\"repository\":{\"nameWithOwner\":\"new-owner/new-name\"}}}}}}"
  gh_relations 5 '[{"type":"Parent","number":4},'"$satisfies"']'
  export STUB_ISSUE="${STUB_ISSUE/new-owner/other}"
  gh_relations 5 "[$satisfies]"
  # Where both names are the same one, a reference still counts once.
  export STUB_ISSUE="${STUB_ISSUE//[Nn]ew-[Oo]wner\/new-name/dummy-owner/dummy-repo}"
  gh_relations 5 "[$satisfies]"
}

@test "REQ-509: github — order links are recorded and removed for ids given with leading zeros" {
  gh_order_setup
  local op want
  # The issue that GitHub's answer names, #5, has its zero on either side.
  while read -r want op; do
    # shellcheck disable=SC2086  # an operation and its arguments
    gh_live $op
    [ "$status" -eq 0 ] && [ "$(order_links)" = "${want#-}" ] || { echo "$op exited $status, links '$(order_links)': $stderr"; return 1; }
  done <<'ROWS'
4:5, _adapter_link_items 04 05 Predecessor
- _adapter_unlink_items 04 05 Predecessor
4:5, _adapter_link_items 05 04 Successor
- _adapter_unlink_items 05 04 Successor
ROWS
}

@test "REQ-509: github — an order link already there is FAILED, not PERFORMED, when either list is not whole" {
  local hidden
  # A blocker that GitHub does not show (#990), of the earlier or of the later issue.
  for hidden in 990:4 990:5; do
    gh_order_setup 4:5 "$hidden"
    gh_refuses "whole list of the issues that come before it" _adapter_link_items 4 5 Predecessor || { echo "$hidden"; return 1; }
  done
}

@test "REQ-509: github — an order link whose write is lost is FAILED, and its outcome is called unknown" {
  gh_order_setup 6:5
  export STUB_WRITE=DOWN
  local op
  for op in "_adapter_link_items 4 5" "_adapter_unlink_items 6 5"; do
    # shellcheck disable=SC2086  # an operation and two ids
    gh_live $op Predecessor
    [ "$status" -eq 2 ] || { echo "$op exited $status"; return 1; }
    [[ "$stderr" == *"HTTP 502"*"outcome is unknown"* ]] || { echo "$op: $stderr"; return 1; }
  done
}

@test "REQ-509: github — a write is PERFORMED only when GitHub's answer is one document naming the issue that was changed" {
  gh_order_setup
  local op name issue body gone="GraphQL: Could not resolve to an Issue." # what gh says of a missing one
  # The issue named is the later one, #5, whichever end is given first.
  while read -r name op; do
    for body in EMPTY BLANK 'not json' '{}' '{"data":null}' '{"data":{}}' "{\"data\":{\"$name\":null}}" "{\"data\":{\"$name\":{\"issue\":null}}}" \
        "{\"data\":{\"$name\":{\"issue\":{\"number\":4}}}}" "{\"data\":{\"$name\":{\"issue\":{\"number\":\"5\"}}}}" \
        "{\"data\":{\"other\":{\"issue\":{\"number\":5}}}}" "{\"data\":{\"$name\":{\"issue\":{\"number\":5}}}}{}"; do
      if [ "$name" = addBlockedBy ]; then : >"$STUB_ORDER"; else echo "4 5" >"$STUB_ORDER"; fi
      export STUB_WRITE="$body"
      # shellcheck disable=SC2086  # an operation and its arguments
      gh_live $op
      [ "$status" -eq 2 ] && [[ "$stderr" == *"outcome is unknown"* ]] || { echo "$op, '$body': exited $status: $stderr"; return 1; }
    done
  done <<'ROWS'
addBlockedBy _adapter_link_items 4 5 Predecessor
addBlockedBy _adapter_link_items 5 4 Successor
removeBlockedBy _adapter_unlink_items 4 5 Predecessor
removeBlockedBy _adapter_unlink_items 5 4 Successor
ROWS

  # "Not found" is DECLINED when GitHub did nothing (a null payload), not when
  # its answer holds one.
  for issue in 'null:1' '{"issue":null}:2'; do
    : >"$STUB_ORDER"
    export STUB_WRITE="{\"data\":{\"addBlockedBy\":${issue%:*}},\"errors\":[{}]}"
    # Only the write's answer comes with the error.
    export STUB_PARTIAL="$gone"
    sed -i.bak 's/^partial$/:/' "$STUBDIR/gh"
    gh_live _adapter_link_items 4 5 Predecessor
    [ "$status" -eq "${issue##*:}" ] || { echo "$issue exited $status: $stderr"; return 1; }
  done

  # A sub-issue's removal names the parent, #4.
  gh_setup
  echo '{"data":{"repository":{"issue":{"id":"I_child","repository":{"nameWithOwner":"o/r"},"parent":{"id":"I_parent","number":4,"repository":{"nameWithOwner":"o/r"}}}}}}' >"$STUB_PARENT"
  for body in '' '{"data":{"removeSubIssue":null}}' '{"data":{"removeSubIssue":{"issue":{"number":5}}}}'; do
    export STUB_REMOVED="$body"
    gh_live _adapter_unlink_items 4 5 Parent
    [ "$status" -eq 2 ] && [[ "$stderr" == *"outcome is unknown"* ]] || { echo "Parent, '$body': exited $status: $stderr"; return 1; }
  done
}

@test "REQ-509: github — an answer that holds the issue and an error about something in it is FAILED, not 'issue not found'" {
  gh_order_setup 990:5
  export STUB_PARTIAL="GraphQL: Could not resolve to an Issue with the number of 990. (repository.issue.blockedBy.nodes.0)"
  gh_refuses "with the number of 990" _adapter_get_relations 5
  [ -z "$output" ] || { echo "$output"; return 1; }
  gh_refuses "with the number of 990" _adapter_unlink_items 4 5 Predecessor
  gh_refuses "with the number of 990" _adapter_link_items 5 6 Predecessor
  gh_refuses "with the number of 990" _adapter_link_items 5 6 Parent
  gh_refuses "with the number of 990" _adapter_get_item 5
  # An answer that holds no issue still says that it is missing, as #404 does without a body.
  export STUB_ISSUE='5 {"data":{"repository":{"issue":null}},"errors":[{}]}'
  local op
  for op in "get_relations 5" "unlink_items 4 5 Predecessor" "link_items 5 6 Predecessor" "get_item 404"; do
    # shellcheck disable=SC2086  # an operation and its arguments
    gh_live _adapter_$op
    [ "$status" -eq 1 ] || { echo "$op exited $status: $stderr"; return 1; }
  done
  [ "$(gh_writes)" -eq 0 ]
}

@test "REQ-509: github and azuredevops — a refused id is shown without control, invisible or bidi characters" {
  local bad=$'4\xe2\x80\xae\e[2K\xe2\x80\x8b"' shown='"4?[2K?\""'
  gh_setup
  gh_live _adapter_link_items "$bad" 5 Predecessor
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"got $shown; refusing"* ]] || { printf 'github: %q\n' "$stderr"; return 1; }
  azdo_setup
  azdo_live _adapter_link_items "$bad" 5 Predecessor
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"got $shown; refusing"* ]] || { printf 'azuredevops: %q\n' "$stderr"; return 1; }
}

@test "REQ-509: github — a first answer without an issue is FAILED, not 'issue not found'" {
  gh_order_setup
  local body
  for body in EMPTY BLANK 'not json' '{}' '{"data":{"repository":{"issue":null}}}' '{"data":{"repository":{"issue":{"id":7}}}}'; do
    export STUB_ISSUE="4 $body"
    gh_refuses "not one issue with an id" _adapter_link_items 4 5 Parent || { echo "$body"; return 1; }
    # Satisfies looks up the issue's Project item: the same rule.
    gh_refuses "not one issue with an id" _adapter_link_items 4 5 Satisfies || { echo "Satisfies: $body"; return 1; }
  done
  # A missing issue is GitHub's own error, and still DECLINED.
  gh_live _adapter_link_items 404 5 Parent
  [ "$status" -eq 1 ] || { echo "a missing issue exited $status: $stderr"; return 1; }
}

@test "REQ-509: github — through port.sh (set -e), a link operation leaves no temp file behind on any path" {
  gh_order_setup 4:5
  local cfg="${BATS_TEST_TMPDIR}/board-gh.env" priv="${BATS_TEST_TMPDIR}/private-tmp" down want op n=0
  printf '%s\n' BOARD_PLATFORM=github GITHUB_OWNER=Dummy-Owner GITHUB_REPO=dummy-repo GITHUB_PROJECT_ID=PVT_dummy >"$cfg"
  mkdir -p "$priv"
  # <STUB_WRITE>|<expected exit>|<operation>. The stub knows no sub-issue
  # mutation, so Parent fails at the write.
  while IFS='|' read -r down want op; do
    n=$((n + 1))
    # shellcheck disable=SC2086  # an operation and its arguments
    run --separate-stderr env STUB_WRITE="$down" BOARD_CONFIG="$cfg" PATH="$STUBDIR:$PATH" TMPDIR="$priv" bash "$PORT" $op
    [ "$status" -eq "$want" ] || { echo "$op exited $status: $stderr"; return 1; }
    [ -z "$(ls -A "$priv")" ] || { echo "left after $op ($want): $(ls -A "$priv")"; return 1; }
  done <<'ROWS'
|0|link_items 4 5 Predecessor
|2|link_items 5 4 Predecessor
|1|link_items 4 404 Predecessor
DOWN|2|link_items 5 6 Predecessor
|0|link_items 5 6 Predecessor
DOWN|2|unlink_items 5 6 Predecessor
|1|unlink_items 4 6 Predecessor
|0|unlink_items 6 5 Successor
|2|link_items 4 5 Parent
|0|get_relations 5
|1|get_relations 404
ROWS
  [ "$n" -eq 11 ]
  export STUB_ISSUE="5 not json"
  run --separate-stderr env BOARD_CONFIG="$cfg" PATH="$STUBDIR:$PATH" TMPDIR="$priv" bash "$PORT" get_relations 5
  [ "$status" -eq 2 ] || { echo "a malformed answer exited $status: $stderr"; return 1; }
  [ -z "$(ls -A "$priv")" ] || { echo "left after a malformed answer: $(ls -A "$priv")"; return 1; }
}

@test "REQ-509: github — what GitHub says in an error is shown on one line, without control, invisible or bidi characters" {
  gh_order_setup
  export STUB_WRITE=DOWN
  STUB_ERROR=$'HTTP 502 \e[2K\e[32m\xc2\x9b2Kbad\n  INFO: recorded \xe2\x80\xaetxet\xe2\x80\x8b'
  gh_live _adapter_link_items 4 5 Predecessor
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"HTTP 502 [2K[32m 2Kbad INFO: recorded ?txet?"* ]] || { printf '%q\n' "$stderr"; return 1; }
  # get_comments reads through another gh command.
  # shellcheck disable=SC2016  # written for the stub to expand
  printf '%s\n' '#!/bin/bash' '[ "$1" != auth ] || exit 0' 'printf "%s\n" "$STUB_ERROR" >&2; exit 1' >"$STUBDIR/gh"
  gh_live _adapter_get_comments 5
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"HTTP 502 [2K[32m 2Kbad INFO: recorded ?txet?"* ]] || { printf '%q\n' "$stderr"; return 1; }
}

@test "REQ-509: github — a malformed order link is FAILED before any gh call, in any locale, and no-write mode names the order" {
  gh_order_setup
  local op bad l
  for op in _adapter_link_items _adapter_unlink_items; do
    for l in C "$(ab989_utf8_locale)"; do
      [ -n "$l" ] || continue
      for bad in $'Predecessor\xff\e[2J' $'Successor\n' "Successor'"; do
        LC_ALL="$l" gh_refuses 'link type' "$op" 4 5 "$bad"
        [ ! -s "$STUB_LOG" ] && [ "$(LC_ALL=C tr -cd '\033\377' <<<"$stderr" | wc -c)" -eq 0 ] \
          || { echo "$op ($l): a call, or raw bytes: $(printf '%q' "$stderr")"; return 1; }
      done
    done
    for bad in x '@/etc/hosts' -1 ''; do
      gh_refuses "must be a plain integer" "$op" 4 "$bad" Predecessor
      gh_refuses "must be a plain integer" "$op" "$bad" 4 Successor
      [ ! -s "$STUB_LOG" ] || { cat "$STUB_LOG"; return 1; }
    done
    BOARD_DRY_RUN=1 gh_live "$op" 5 4 Successor
    [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
    [[ "$output" == *"[DRY-RUN] Would "*"#4 lands before #5"* ]] || { echo "$op: $output"; return 1; }
    [ ! -s "$STUB_LOG" ] || { cat "$STUB_LOG"; return 1; }
  done
  BOARD_DRY_RUN=1 gh_refuses "before or after itself" _adapter_link_items 4 4 Predecessor
}

@test "AB989 github — no-write mode announces both writes and makes no board call" {
  gh_setup
  BOARD_DRY_RUN=1 gh_live _adapter_remove_tag 5 agent-ready
  [ "$status" -eq 0 ]
  [[ "$output" == *"[DRY-RUN] Would remove label \"agent-ready\" from #5"* ]]
  BOARD_DRY_RUN=1 gh_live _adapter_unlink_items 4 5 Parent
  [ "$status" -eq 0 ]
  [[ "$output" == *"[DRY-RUN] Would remove sub-issue #5 from #4"* ]]
  [ ! -s "$STUB_LOG" ]
  gh_live _adapter_remove_tag 5 "a,b"
  [ "$status" -eq 2 ]
  gh_live _adapter_unlink_items x 5 Parent
  [ "$status" -eq 2 ]
  [ ! -s "$STUB_LOG" ]
}

@test "AB989 github — a tag containing a double quote is FAILED before any gh call, because gh re-reads the label value as CSV" {
  gh_setup
  # gh would unquote '"agent-ready"' to agent-ready and remove the real label.
  echo '{"data":{"repository":{"issue":{"labels":{"nodes":[{"name":"\"agent-ready\""},{"name":"agent-ready"}]}}}}}' >"$STUB_LABELS"
  local bad
  for bad in '"agent-ready"' 'a"b' '"'; do
    gh_live _adapter_remove_tag 5 "$bad"
    [ "$status" -eq 2 ] || { echo "tag '$bad' exited $status"; return 1; }
  done
  [ ! -s "$STUB_LOG" ] || { echo "a gh call was made: $(cat "$STUB_LOG")"; return 1; }
}

# The tags every adapter must refuse before any request, because an accepted tag
# is echoed as it is: C0/C1 controls (CSI U+009B, NEL), U+2028/2029, bidi
# overrides and isolates, invisible characters, and a run of whitespace that
# sanitize_untrusted_text would collapse.
ab989_unsafe_tags() {
  printf '%s\n' $'a\xc2\x9b2Kb' $'a\xc2\x85b' $'a\xe2\x80\xa8b' $'a\xe2\x80\xa9b' \
    $'a\xe2\x80\xaeb' $'a\xe2\x80\x8eb' $'a\xe2\x81\xa6b' $'a\xe2\x81\xa9b' $'a\xe2\x80\x8bb' \
    $'a\xd8\x9cb' $'a\x1b[2Kb' $'a\x7fb' 'a  b'
}
# A UTF-8 locale this host has, if any, so the refusal is shown in both kinds.
ab989_utf8_locale() { locale -a 2>/dev/null | grep -iE '^(C|en_US)\.utf-?8$' | head -n 1; }

@test "AB989 every adapter refuses a tag that is not terminal-inert, in any locale, and accepts ordinary non-ASCII tags" {
  local locales=(C) l bad
  l="$(ab989_utf8_locale)"; [ -n "$l" ] && locales+=("$l")

  # mock, sourced (a port process per tag is slow; the end-to-end path is
  # shown below): FAILED (3), board unchanged.
  local id; id="$(mock_story "agent-ready,étape,größe")"
  local before; before="$(cat "$MOCK_BOARD_STATE")"
  (
    export BOARD_PLATFORM=mock
    # shellcheck source=/dev/null
    source "${REPO_ROOT}/scripts/boards/mock.sh"
    for l in "${locales[@]}"; do
      while IFS= read -r bad; do
        rc=0; LC_ALL="$l" _adapter_remove_tag "$id" "$bad" 2>/dev/null || rc=$?
        [ "$rc" -eq 3 ] || { echo "mock ($l): tag $(printf '%q' "$bad") exited $rc"; exit 1; }
      done < <(ab989_unsafe_tags)
    done
  )
  local rlo=$'\xe2\x80\xae'
  run --separate-stderr mock_port remove_tag "$id" "a${rlo}b"
  [ "$status" -eq 3 ]
  # A refused value is shown with the formatting character neutralised, never raw.
  [[ "$stderr" == *"\"a?b\""* && "$stderr" != *"$rlo"* ]] || { echo "shown: $(printf '%q' "$stderr")"; return 1; }
  run --separate-stderr mock_port unlink_items "$id" "$id" "Rel${rlo}ated"
  [ "$status" -eq 3 ]
  [[ "$stderr" != *"$rlo"* ]] || { echo "shown: $(printf '%q' "$stderr")"; return 1; }
  [ "$(cat "$MOCK_BOARD_STATE")" = "$before" ]
  # Ordinary tags, non-ASCII included, still work, in either locale.
  run --separate-stderr env LC_ALL="${locales[0]}" BOARD_PLATFORM=mock BOARD_CONFIG="$MOCK_CFG" bash "$PORT" remove_tag "$id" "étape"
  [ "$status" -eq 0 ] || { echo "mock (${locales[0]}): étape exited $status: $stderr"; return 1; }
  l="${locales[${#locales[@]}-1]}"
  run --separate-stderr env LC_ALL="$l" BOARD_PLATFORM=mock BOARD_CONFIG="$MOCK_CFG" bash "$PORT" remove_tag "$id" "größe"
  [ "$status" -eq 0 ] || { echo "mock ($l): größe exited $status: $stderr"; return 1; }
  [ "$(tags_of "$id")" = '["agent-ready"]' ] || { echo "tags left: $(tags_of "$id")"; return 1; }

  # azuredevops and github, sourced: FAILED (2) before any request.
  azdo_setup
  echo '{"id":7,"rev":1,"fields":{"System.Tags":"x"}}' >"$STUB_ITEM"
  for l in "${locales[@]}"; do
    while IFS= read -r bad; do
      LC_ALL="$l" azdo_live _adapter_remove_tag 7 "$bad"
      [ "$status" -eq 2 ] || { echo "azuredevops ($l): tag $(printf '%q' "$bad") exited $status"; return 1; }
    done < <(ab989_unsafe_tags)
  done
  [ ! -s "$STUB_LOG" ] || { echo "azuredevops made a request: $(cat "$STUB_LOG")"; return 1; }
  # A refused value is shown with the formatting character neutralised, never raw.
  azdo_live _adapter_remove_tag 7 "a${rlo}b"
  [[ "$stderr" == *"\"a?b\""* && "$stderr" != *"$rlo"* ]] || { echo "shown: $(printf '%q' "$stderr")"; return 1; }
  azdo_live _adapter_unlink_items 7 9 "Rel${rlo}ated"
  [ "$status" -eq 2 ]
  [[ "$stderr" != *"$rlo"* ]] || { echo "shown: $(printf '%q' "$stderr")"; return 1; }
  gh_setup
  for l in "${locales[@]}"; do
    while IFS= read -r bad; do
      LC_ALL="$l" gh_live _adapter_remove_tag 5 "$bad"
      [ "$status" -eq 2 ] || { echo "github ($l): tag $(printf '%q' "$bad") exited $status"; return 1; }
    done < <(ab989_unsafe_tags)
  done
  [ ! -s "$STUB_LOG" ] || { echo "github made a gh call: $(cat "$STUB_LOG")"; return 1; }
  gh_live _adapter_remove_tag 5 "a${rlo}b"
  [[ "$stderr" == *"\"a?b\""* && "$stderr" != *"$rlo"* ]] || { echo "shown: $(printf '%q' "$stderr")"; return 1; }
  gh_live _adapter_unlink_items 4 5 "Rel${rlo}ated"
  [ "$status" -eq 2 ]
  [[ "$stderr" != *"$rlo"* ]] || { echo "shown: $(printf '%q' "$stderr")"; return 1; }

  # And on azuredevops: a single inner space and non-ASCII are one tag name.
  azdo_setup
  echo '{"id":7,"rev":1,"fields":{"System.Tags":"a b; Größe"}}' >"$STUB_ITEM"
  azdo_live _adapter_remove_tag 7 "a b"
  [ "$status" -eq 0 ] || { echo "azuredevops: 'a b' exited $status: $stderr"; return 1; }
  azdo_live _adapter_remove_tag 7 "Größe"
  [ "$status" -eq 0 ] || { echo "azuredevops: Größe exited $status: $stderr"; return 1; }
}

# --------------------------------------------------------------------------
# the caller's state, and the messages a caller reads
# --------------------------------------------------------------------------

# The interpreters a caller may run an adapter under: macOS's /bin/bash (3.2)
# where there is one, and the bash on PATH (5 on CI). RETURN-trap semantics
# differ between them, so each is run.
ab989_shells() { { [ -x /bin/bash ] && echo /bin/bash; command -v bash; } | awk '!seen[$0]++'; }

# ab989_caller_probe <platform> <adapter> <var> <verb>... — write a caller
# script that sources <adapter> and, around each <verb>, (1) holds a file in a
# `local <var>` of a calling function, (2) holds one in a top-level <var>, and
# (3) sets its own self-clearing RETURN trap; it fails when a verb deletes
# either file, leaves a RETURN trap set, or replaces the caller's own trap.
# Prints the script's path. The caller runs it with BOARD_PLATFORM pinned and
# the stubs first on PATH.
ab989_caller_probe() {
  local probe="${BATS_TEST_TMPDIR}/caller-probe.sh"
  cat >"$probe" <<'SH'
set -euo pipefail
platform="$1" adapter="$2" var="$3" keep="$4"; shift 4
# shellcheck source=/dev/null
source "$adapter"
call() {
  case "$platform:$1" in
    github:remove_tag)          _adapter_remove_tag 5 agent-ready ;;
    github:unlink_items)        _adapter_unlink_items 4 5 Parent ;;
    github:get_item)            _adapter_get_item 5 ;;
    azuredevops:remove_tag)     _adapter_remove_tag 7 b ;;
    azuredevops:unlink_items)   _adapter_unlink_items 7 9 Related ;;
    azuredevops:get_item)       _adapter_get_item 7 ;;
    azuredevops:get_relations)  _adapter_get_relations 7 ;;
    mock:remove_tag)            _adapter_remove_tag "$PROBE_A" agent-ready ;;
    mock:unlink_items)          _adapter_unlink_items "$PROBE_A" "$PROBE_B" Related ;;
    *) echo "probe: no call for $platform:$1" >&2; exit 64 ;;
  esac >/dev/null 2>&1 || true
}
in_function() {
  local "$var=$keep/local-$1"
  eval "p=\$$var"; : >"$p"
  call "$1"
  [ -e "$p" ] || { echo "$1 deleted the calling function's local \$$var"; exit 1; }
}
own_trap() {
  trap 'echo ran >>"$keep/own.log"; trap - RETURN' RETURN
  call "$1"
}
for verb in "$@"; do
  in_function "$verb"
  eval "$var=\$keep/top-\$verb"; eval "p=\$$var"; : >"$p"
  call "$verb"
  [ -e "$p" ] || { echo "$verb deleted the caller's top-level \$$var"; exit 1; }
  [ -z "$(trap -p RETURN)" ] || { echo "$verb left a RETURN trap set: $(trap -p RETURN)"; exit 1; }
  rm -f "$keep/own.log"
  own_trap "$verb"
  [ "$(cat "$keep/own.log" 2>/dev/null)" = ran ] || { echo "$verb replaced the caller's own RETURN trap"; exit 1; }
  [ -z "$(trap -p RETURN)" ] || { echo "a RETURN trap is set after the caller's own returned: $(trap -p RETURN)"; exit 1; }
  [ -e "$keep/local-$verb" ] && [ -e "$keep/top-$verb" ] || { echo "a caller file is gone after $verb"; exit 1; }
done
echo probe-ok
SH
  printf '%s' "$probe"
}

@test "AB989 github — a caller's own f (a local or a top-level one) and its own RETURN trap survive remove_tag, unlink_items and get_item" {
  gh_setup
  printf '#!/bin/sh\nexit 97\n' >"$STUBDIR/curl"; chmod +x "$STUBDIR/curl"
  echo '{"data":{"repository":{"issue":{"labels":{"nodes":[{"name":"agent-ready"}]}}}}}' >"$STUB_LABELS"
  echo '{"data":{"repository":{"issue":{"id":"I_child","repository":{"nameWithOwner":"Dummy-Owner/dummy-repo"},"parent":{"id":"I_parent","number":4,"repository":{"nameWithOwner":"Dummy-Owner/dummy-repo"}}}}}}' >"$STUB_PARENT"
  local probe keep="${BATS_TEST_TMPDIR}/keep" priv="${BATS_TEST_TMPDIR}/private-tmp" sh
  probe="$(ab989_caller_probe)"
  mkdir -p "$keep" "$priv"
  while IFS= read -r sh; do
    run --separate-stderr env BOARD_PLATFORM=github PATH="$STUBDIR:$PATH" TMPDIR="$priv" \
      "$sh" "$probe" github "${REPO_ROOT}/scripts/boards/github.sh" f "$keep" remove_tag unlink_items get_item
    [ "$status" -eq 0 ] && [ "$output" = probe-ok ] || { echo "$sh: $output $stderr"; return 1; }
    # The probe's verbs reached the stub: the traps it checks were really set.
    grep -q 'removeSubIssue' "$STUB_LOG" && grep -q '^issue edit' "$STUB_LOG"
    : >"$STUB_LOG"
  done < <(ab989_shells)
  [ -z "$(find "$priv" -name 'board-github*' -print)" ] || { echo "temp file left: $(find "$priv" -name 'board-github*')"; return 1; }
}

@test "AB989 azuredevops — a caller's own response_file and its own RETURN trap survive get_item, get_relations, remove_tag and unlink_items" {
  azdo_setup
  echo '{"id":7,"rev":5,"fields":{"System.Tags":"a; b"},"relations":[{"rel":"System.LinkTypes.Related","url":"https://dev.azure.com/o/p/_apis/wit/workItems/9"}]}' >"$STUB_ITEM"
  local probe keep="${BATS_TEST_TMPDIR}/keep" priv="${BATS_TEST_TMPDIR}/private-tmp" sh
  probe="$(ab989_caller_probe)"
  mkdir -p "$keep" "$priv"
  while IFS= read -r sh; do
    run --separate-stderr env BOARD_PLATFORM=azuredevops PATH="$STUBDIR:$PATH" TMPDIR="$priv" AZURE_DEVOPS_EXT_PAT=dummy \
      "$sh" "$probe" azuredevops "${REPO_ROOT}/scripts/boards/azuredevops.sh" response_file "$keep" \
      get_item get_relations remove_tag unlink_items
    [ "$status" -eq 0 ] && [ "$output" = probe-ok ] || { echo "$sh: $output $stderr"; return 1; }
    grep -q '^GET ' "$STUB_LOG"
    : >"$STUB_LOG"
  done < <(ab989_shells)
  [ -z "$(find "$priv" -name 'board-azdo*' -print)" ] || { echo "temp file left: $(find "$priv" -name 'board-azdo*')"; return 1; }
}

@test "AB989 mock — a caller's own RETURN trap survives remove_tag and unlink_items, and no trap is left set" {
  local a b probe keep="${BATS_TEST_TMPDIR}/keep" sh
  a="$(mock_story "agent-ready")"; b="$(mock_story)"
  mock_port link_items "$a" "$b" Related
  probe="$(ab989_caller_probe)"
  mkdir -p "$keep"
  while IFS= read -r sh; do
    run --separate-stderr env BOARD_PLATFORM=mock PROBE_A="$a" PROBE_B="$b" \
      "$sh" "$probe" mock "${REPO_ROOT}/scripts/boards/mock.sh" f "$keep" remove_tag unlink_items
    [ "$status" -eq 0 ] && [ "$output" = probe-ok ] || { echo "$sh: $output $stderr"; return 1; }
  done < <(ab989_shells)
  [ "$(tags_of "$a")" = '[]' ]
  [ "$(links)" = '[]' ]
}

# A tag that, shown between single quotes, would end early and make the rest of
# the line read as a second, spoofed clause.
AB989_SPOOF_TAG="x' from #12 [DRY-RUN] Would remove label 'agent-ready"

@test "AB989 every adapter shows a caller's tag, link type and refused id JSON-quoted, so a quote inside one cannot end it early" {
  local t="$AB989_SPOOF_TAG" q="\"$AB989_SPOOF_TAG\""
  local t2='a"b\c' q2='"a\"b\\c"' rlo=$'\xe2\x80\xae'

  # mock, through the port.
  local id; id="$(mock_story "agent-ready")"
  BOARD_DRY_RUN=1 run --separate-stderr mock_port remove_tag "$id" "$t"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[DRY-RUN] Would remove tag $q from $id"* ]] || { echo "mock dry-run: $output"; return 1; }
  run --separate-stderr mock_port remove_tag "$id" "$t"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"tag $q is not on the item"* ]] || { echo "mock info: $stderr"; return 1; }
  run --separate-stderr mock_port remove_tag "$id" "$t2"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"tag $q2 is not on the item"* ]] || { echo "mock info: $stderr"; return 1; }
  run --separate-stderr mock_port remove_tag "$id" "a'b${rlo}"
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"\"a'b?\" is not one tag name"* ]] || { echo "mock refusal: $stderr"; return 1; }
  run --separate-stderr mock_port remove_tag "1'x" agent-ready
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"got \"1'x\""* ]] || { echo "mock id refusal: $stderr"; return 1; }
  run --separate-stderr mock_port unlink_items "$id" "$id" "Rel'ated"
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"unknown link type \"Rel'ated\""* ]] || { echo "mock unlink type: $stderr"; return 1; }
  run --separate-stderr mock_port link_items "$id" "$id" "Rel'ated"
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"unknown link type \"Rel'ated\""* ]] || { echo "mock link type: $stderr"; return 1; }

  # azuredevops, sourced, curl stubbed.
  azdo_setup
  echo '{"id":7,"rev":1,"fields":{"System.Tags":"a"}}' >"$STUB_ITEM"
  PATH="$STUBDIR:$PATH" run --separate-stderr _adapter_remove_tag 7 "$t"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[DRY-RUN] Would remove tag $q from work item 7"* ]] || { echo "azdo dry-run: $output"; return 1; }
  azdo_live _adapter_remove_tag 7 "$t"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"tag $q is not on the item"* ]] || { echo "azdo info: $stderr"; return 1; }
  azdo_live _adapter_remove_tag 7 "$t2"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"tag $q2 is not on the item"* ]] || { echo "azdo info: $stderr"; return 1; }
  azdo_live _adapter_remove_tag 7 "a'b${rlo}"
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"\"a'b?\" is not one tag name"* ]] || { echo "azdo refusal: $stderr"; return 1; }
  azdo_live _adapter_unlink_items 7 9 "Rel'ated"
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"unknown link type \"Rel'ated\""* ]] || { echo "azdo unlink type: $stderr"; return 1; }
  azdo_live _adapter_link_items 7 9 "Rel'ated"
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"Unsupported link type: \"Rel'ated\""* ]] || { echo "azdo link type: $stderr"; return 1; }
  [ "$(patches)" -eq 0 ]

  # github, sourced, gh stubbed.
  gh_setup
  BOARD_DRY_RUN=1 gh_live _adapter_remove_tag 5 "$t"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[DRY-RUN] Would remove label $q from #5"* ]] || { echo "github dry-run: $output"; return 1; }
  echo '{"data":{"repository":{"issue":{"labels":{"nodes":[{"name":"agent-ready"}]}}}}}' >"$STUB_LABELS"
  gh_live _adapter_remove_tag 5 "$t"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"label $q is not on the issue"* ]] || { echo "github info: $stderr"; return 1; }
  jq -n --arg n "$t" '{data:{repository:{issue:{labels:{nodes:[{name:$n}]}}}}}' >"$STUB_LABELS"
  STUB_EDIT_FAIL=1 gh_live _adapter_remove_tag 5 "$t"
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"could not remove label $q from #5"* ]] || { echo "github error: $stderr"; return 1; }
  gh_live _adapter_remove_tag 5 "a'b${rlo}"
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"\"a'b?\" is not one tag name"* ]] || { echo "github refusal: $stderr"; return 1; }
  gh_live _adapter_unlink_items 4 5 "Rel'ated"
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"unknown link type \"Rel'ated\""* ]] || { echo "github unlink type: $stderr"; return 1; }
}
