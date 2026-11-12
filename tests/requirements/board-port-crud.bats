#!/usr/bin/env bats
# Platform-neutral list_items + delete_item across both board adapters.
# These close the refinement gap where match (WIQL) and retire (az boards) were
# AzDO-locked. Hermetic: dry-run on both platforms — no network/gh/az mutations.
# The AzDO list_items batching tests (AB#798/AB#799) run the LIVE path against a
# curl stub on PATH — still no network.
bats_require_minimum_version 1.5.0

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

setup() {
  cd "$REPO_ROOT" || exit 1
  GH_CFG="$(mktemp "${TMPDIR:-/tmp}/board-port-crud-gh-cfg.XXXXXX")"
  cat >"$GH_CFG" <<EOF
BOARD_PLATFORM=github
GITHUB_OWNER=pokerslice
GITHUB_REPO=turrar
GITHUB_PROJECT_ID=PVT_dummy
GH_FIELD_STATE_ID=PVTSSF_dummy
GH_FIELD_PRIORITY_ID=PVTF_dummyP
GH_FIELD_SATISFIES_ID=PVTF_dummyS
GH_FIELD_VERIFICATION_ID=PVTF_dummyV
EOF
  AZ_CFG="$(mktemp "${TMPDIR:-/tmp}/board-port-crud-az-cfg.XXXXXX")"
  cat >"$AZ_CFG" <<EOF
BOARD_PLATFORM=azuredevops
AZDO_ORG=dummy-org
AZDO_PROJECT=DummyProject
AZDO_COMPONENT=dummy
AZDO_COMPONENT_ID=1
EOF
}

teardown() { rm -f "${GH_CFG:-}" "${AZ_CFG:-}"; }

# ---- GitHub adapter (BOARD_DRY_RUN=1 forces dry-run) ----

@test "github: list_items returns a JSON array and logs intent (dry-run)" {
  run env BOARD_CONFIG="$GH_CFG" BOARD_DRY_RUN=1 bash -c \
    'source scripts/boards/port.sh; list_items Story New'
  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN.*list items' <<<"$output"
  grep -qE '\[\]' <<<"$output"
}

@test "github: delete_item retires (close + archive) by default (dry-run)" {
  run env BOARD_CONFIG="$GH_CFG" BOARD_DRY_RUN=1 bash -c \
    'source scripts/boards/port.sh; delete_item 42'
  [ "$status" -eq 0 ]
  grep -qiE 'retire.*close issue \+ archive' <<<"$output"
}

@test "github: delete_item --destroy is permanent (dry-run)" {
  run env BOARD_CONFIG="$GH_CFG" BOARD_DRY_RUN=1 bash -c \
    'source scripts/boards/port.sh; delete_item 42 --destroy'
  [ "$status" -eq 0 ]
  grep -qiE 'DELETE issue #42 \(permanent' <<<"$output"
}

# ---- Azure DevOps adapter (AZDO_DISABLE_AAD=1 + no PAT forces dry-run) ----

@test "azdo: list_items returns a JSON array (dry-run)" {
  run env BOARD_CONFIG="$AZ_CFG" AZDO_DISABLE_AAD=1 AZURE_DEVOPS_EXT_PAT= bash -c \
    'source scripts/boards/port.sh; list_items Story Active'
  [ "$status" -eq 0 ]
  grep -qE '\[\]' <<<"$output"
}

# ---- Azure DevOps list_items batching (AB#798, AB#799) ----
# The workitems batch GET accepts at most 200 ids; list_items must chunk the
# WIQL id list. The curl stub answers the WIQL POST with STUB_N ids in a
# DESCENDING (non-sorted) order, logs every batch-GET URL to $STUB_LOG, and
# answers batch call number STUB_FAIL_CALL with HTTP 500. STUB_BODY makes every
# batch answer a 200 that is not a full batch: `empty` (no body), `object`
# (`{}`), or `short` (one item fewer than asked). STUB_WIQL_BAD=1 puts a
# non-numeric id into the WIQL answer.
_azdo_live_stub() {
  STUBDIR="${BATS_TEST_TMPDIR}/stub"; mkdir -p "$STUBDIR"
  STUB_LOG="${BATS_TEST_TMPDIR}/batch-urls.log"; : >"$STUB_LOG"
  cat >"$STUBDIR/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
url="${*: -1}"
case "$url" in
  */wit/wiql\?*)
    if [ -n "${STUB_WIQL_BAD:-}" ]; then
      echo '{"workItems": [{"id": 5000}, {"id": "1&fields=x"}]}' >"$out"
    else
      jq -n --argjson n "$STUB_N" '{workItems: [range(0; $n) | {id: (5000 - .)}]}' >"$out"
    fi
    printf '200' ;;
  */comments\?*)
    case "${STUB_COMMENTS:-}" in
      empty) : >"$out" ;;
      object) echo '{}' >"$out" ;;
      *) echo '{"totalCount": 1, "comments": [{"text": "hello", "createdDate": "2026-10-21T00:00:00Z"}]}' >"$out" ;;
    esac
    printf '200' ;;
  */wit/workitems\?ids=*)
    printf '%s\n' "$url" >>"$STUB_LOG"
    call="$(wc -l <"$STUB_LOG" | tr -d ' ')"
    if [ "$call" = "${STUB_FAIL_CALL:-0}" ]; then
      echo '{"message":"too many ids"}' >"$out"; printf '500'; exit 0
    fi
    ids="${url#*ids=}"; ids="${ids%%&*}"
    case "${STUB_BODY:-}" in
      empty) : >"$out"; printf '200'; exit 0 ;;
      object) echo '{}' >"$out"; printf '200'; exit 0 ;;
      short) ids="${ids%,*}" ;;
    esac
    jq -n --arg ids "$ids" '{value: ($ids | split(",") | map({id: tonumber, fields: {"System.Title": ("T" + .), "System.State": "New"}}))}' >"$out"
    printf '200' ;;
  *) printf '404' ;;
esac
SH
  chmod +x "$STUBDIR/curl"
  printf '#!/bin/bash\nexit 1\n' >"$STUBDIR/az"; chmod +x "$STUBDIR/az"
}

# _azdo_live_list <n_ids> [fail_call] — LIVE (PAT-mode) list_items against the stub.
_azdo_live_list() {
  run --separate-stderr env PATH="$STUBDIR:$PATH" BOARD_CONFIG="$AZ_CFG" \
    AZDO_DISABLE_AAD=1 AZURE_DEVOPS_EXT_PAT=dummy \
    STUB_N="$1" STUB_FAIL_CALL="${2:-0}" STUB_LOG="$STUB_LOG" \
    STUB_BODY="${STUB_BODY:-}" STUB_WIQL_BAD="${STUB_WIQL_BAD:-}" bash -c \
    'source scripts/boards/port.sh; list_items Story'
}

# _batch_sizes — one line per logged batch GET: the number of ids it carried.
_batch_sizes() {
  awk -F'ids=' '{split($2, q, "&"); print split(q[1], x, ",")}' "$STUB_LOG"
}

@test "azdo: list_items with 201 ids issues two batch GETs (200 + 1) and keeps WIQL order (AB798)" {
  _azdo_live_stub
  _azdo_live_list 201
  [ "$status" -eq 0 ]
  local listed="$output"
  run _batch_sizes
  [ "$status" -eq 0 ]
  [ "$output" = $'200\n1' ]
  run jq -r 'length' <<<"$listed"
  [ "$status" -eq 0 ]
  [ "$output" = "201" ]
  # WIQL order (5000, 4999, ..., 4800) survives the chunk concatenation.
  run jq -r '[.[].id] == [range(0; 201) | 5000 - .]' <<<"$listed"
  [ "$status" -eq 0 ]
  [ "$output" = "true" ]
}

@test "azdo: list_items with exactly 200 ids issues ONE batch GET (AB798)" {
  _azdo_live_stub
  _azdo_live_list 200
  [ "$status" -eq 0 ]
  local listed="$output"
  run _batch_sizes
  [ "$status" -eq 0 ]
  [ "$output" = "200" ]
  run jq -r 'length' <<<"$listed"
  [ "$status" -eq 0 ]
  [ "$output" = "200" ]
}

@test "azdo: list_items fails the whole op when the second chunk fails — no partial output (AB798)" {
  _azdo_live_stub
  _azdo_live_list 201 2
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  grep -qF 'list_items batch get returned 500 (server error)' <<<"$stderr"
  run _batch_sizes
  [ "$status" -eq 0 ]
  [ "$output" = $'200\n1' ]   # the first chunk DID succeed — its items were still withheld
}

@test "azdo: list_items with 0 ids prints [] and issues no batch GET (AB798)" {
  _azdo_live_stub
  _azdo_live_list 0
  [ "$status" -eq 0 ]
  [ "$output" = "[]" ]
  [ ! -s "$STUB_LOG" ]
}

# A 200 batch answer that is not the full batch asked for is FAILED (2), never
# a shorter list: an empty body, `{}`, and a `.value` one item short.
@test "azdo: list_items fails (2) on an empty 200 batch body — no partial output (AB798)" {
  _azdo_live_stub
  STUB_BODY=empty _azdo_live_list 3
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  grep -qF 'list_items batch get' <<<"$stderr"
  grep -qF 'not a batch of the 3 work items asked for' <<<"$stderr"
}

@test "azdo: list_items fails (2) on a {} batch answer with no .value (AB798)" {
  _azdo_live_stub
  STUB_BODY=object _azdo_live_list 3
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  grep -qF 'not a batch of the 3 work items asked for' <<<"$stderr"
}

@test "azdo: list_items fails (2) on a .value one item short of the chunk (AB798)" {
  _azdo_live_stub
  STUB_BODY=short _azdo_live_list 3
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  grep -qF 'not a batch of the 3 work items asked for' <<<"$stderr"
  # control: the same stub answering the full chunk succeeds
  _azdo_live_list 3
  [ "$status" -eq 0 ]
  [ "$(jq length <<<"$output")" = "3" ]
}

@test "azdo: list_items fails (2) on a non-numeric WIQL id and builds no batch request from it (AB798)" {
  _azdo_live_stub
  STUB_WIQL_BAD=1 _azdo_live_list 1
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  grep -qF 'not a list of numeric work-item ids' <<<"$stderr"
  [ ! -s "$STUB_LOG" ]
}

# get_comments: a 200 that is not a comment list is FAILED (2), never "no comments".
_azdo_live_comments() {
  run --separate-stderr env PATH="$STUBDIR:$PATH" BOARD_CONFIG="$AZ_CFG" \
    AZDO_DISABLE_AAD=1 AZURE_DEVOPS_EXT_PAT=dummy STUB_LOG="$STUB_LOG" \
    STUB_COMMENTS="${STUB_COMMENTS:-}" bash -c 'source scripts/boards/port.sh; get_comments 42'
}

@test "azdo: get_comments fails (2) on an empty or {} 200 answer, and reads a real one (AB798)" {
  _azdo_live_stub
  STUB_COMMENTS=empty _azdo_live_comments
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  grep -qF 'not a comment list' <<<"$stderr"
  STUB_COMMENTS=object _azdo_live_comments
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  grep -qF 'not a comment list' <<<"$stderr"
  # control: a real comment list is read
  _azdo_live_comments
  [ "$status" -eq 0 ]
  [ "$(jq -r '.[0].text' <<<"$output")" = "hello" ]
}

@test "azdo: delete_item soft-deletes to recycle bin by default (dry-run)" {
  run env BOARD_CONFIG="$AZ_CFG" AZDO_DISABLE_AAD=1 AZURE_DEVOPS_EXT_PAT= bash -c \
    'source scripts/boards/port.sh; delete_item 99'
  [ "$status" -eq 0 ]
  grep -qiE 'recycle bin, restorable' <<<"$output"
}

@test "azdo: delete_item --destroy is permanent (dry-run)" {
  run env BOARD_CONFIG="$AZ_CFG" AZDO_DISABLE_AAD=1 AZURE_DEVOPS_EXT_PAT= bash -c \
    'source scripts/boards/port.sh; delete_item 99 --destroy'
  [ "$status" -eq 0 ]
  grep -qiE 'permanent, destroy=true' <<<"$output"
}

@test "delete_item rejects unknown args (exit 2)" {
  run env BOARD_CONFIG="$GH_CFG" BOARD_DRY_RUN=1 bash -c \
    'source scripts/boards/port.sh; delete_item 42 --bogus'
  [ "$status" -eq 2 ]
}
