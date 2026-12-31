#!/usr/bin/env bash
# shellcheck disable=SC2016
# (GraphQL query/mutation strings are intentionally single-quoted: `gh api graphql`
#  receives them literally and substitutes $variables via -f/-F, so the shell must
#  NOT expand them. This file-wide disable silences SC2016 for those literals.)
# github.sh — GitHub Issues + Projects v2 board adapter.
#
# @port-adapter: github
# @port-contract: 1.2.0
# @auth-capability: user-session
# @auth-least-authority: Issues read & write and Projects v2 read & write on the configured repository and project; no admin, no org-wide write, no packages
# @auth-fallback-var: none
# @failure-vocabulary: legacy-exit2
#
# The block above is this adapter's machine-readable declaration against
# contract 1.2.0 (docs/board-port.md). It is what identifies this file as an
# adapter to the conformance suite and to validate-config.sh, and it is read
# WITHOUT sourcing — asking an adapter what authority it provides must not
# require executing it. `user-session` is the `gh` CLI's logged-in session;
# under GitHub Actions that is the workflow's own per-repository token, so
# automation needs no stored secret either. `legacy-exit2` records that this
# adapter predates the contract and still collapses FAILED onto exit 2; it is
# closed to new adapters.
#
# Implements the board-port contract (see docs/board-port.md) against GitHub:
#   - work items     → Issues (org Issue Types: Requirement/Epic/Feature/Story)
#   - state/priority → Project v2 single-select "State" + number "Priority" fields
#   - hierarchy      → native sub-issues (Epic ⊃ Feature ⊃ Story)
#   - Satisfies link → the "Satisfies" Project v2 text field (Story → Requirement)
#   - order link     → native issue dependencies (blocked by / blocking)
#   - tags           → labels (agent-ready / blocked / needs-design)
#
# A work-item ID is the **issue number** (per GITHUB_REPO). Field reads/writes
# resolve the issue to its Project v2 item id on demand.
#
# Config: board.env, parsed by load-config.sh (GITHUB_OWNER, GITHUB_REPO,
# GITHUB_PROJECT_ID, GH_FIELD_*). Process names from load-process.sh.
#
# Auth: uses the `gh` CLI's logged-in token. WRITES enter DRY-RUN when `gh` is
# absent / not authenticated, or when BOARD_DRY_RUN=1 — they log intended actions
# and succeed, keeping CI green without secrets (parity with the AzDO adapter).
# READS (get_item, get_relations, get_comments) never gate on BOARD_DRY_RUN: a read
# needs no write suppression, so under BOARD_DRY_RUN=1 with a usable `gh` session
# it returns the board's real answer. A read that genuinely cannot be performed
# (no usable `gh` session) is an honest FAILED error — never a stub/empty success
# (AB#643; the mock adapter got the same rule in AB#628).
#
# Claim atomicity (REQ-337): GitHub has no conditional write, so claim_item is
# best-effort (verify State==ready, then flip + assign + comment). This is correct
# for a single runner and small-race-window for a few. True fleet-scale atomic
# claims need an external authority (e.g. a Firestore transactional lock); the
# claim is structured so that authority can be swapped into _gh_try_lock later.
set -euo pipefail
# Every jq here runs without the user's ~/.jq (AB#1054): see home/hooks/jq-neutral.sh.
# shellcheck source=/dev/null
[ ! -f "$(dirname -- "${BASH_SOURCE[0]}")/../../home/hooks/jq-neutral.sh" ] \
  || . "$(dirname -- "${BASH_SOURCE[0]}")/../../home/hooks/jq-neutral.sh"

# Load process profile (WIT types, states, ready tag) — sourced once at load.
_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
if ! source "${_SCRIPT_DIR}/load-process.sh"; then
  echo "ERROR: Failed to load board process profile" >&2
  exit 1
fi
unset _SCRIPT_DIR

# shellcheck source=/dev/null
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/resolve-runner-id.sh"   # durable RUNNER_ID (AB#595)
# shellcheck source=/dev/null
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/sanitize-untrusted-text.sh"   # get_comments sanitizes untrusted comment prose (AB#628)

# Every RETURN trap in this adapter clears itself: trap '…; trap - RETURN' RETURN.
# bash keeps a RETURN trap set after the function that set it returns, so a
# plain one runs again as each calling function returns — and its "${f:-}"
# then names the CALLER's variable of that name, deleting the caller's file, and
# it replaces the caller's own RETURN trap (AB#989). Self-clearing, it runs
# once, in its own function, on bash 3.2 and 5.
# A function with such a trap does not end in a bare gh call: port.sh, when
# executed, runs under set -e, which ends the shell on a failure before the trap
# runs. It returns the status itself instead ("|| return $?").

# Resolved once per run: LIVE or DRY-RUN (the WRITE mode)
_GH_MODE=""
# Resolved lazily, once per run, by the read gate: 1 = a usable gh session exists,
# 0 = it does not. Independent of BOARD_DRY_RUN (which only governs writes).
_GH_READ_AUTH=""
# Cache of State single-select option ids as newline-delimited "name<TAB>id"
# rows. A plain scalar — NOT `declare -gA` — so github.sh SOURCES on bash 3.2,
# the /bin/bash macOS ships, where associative arrays (`-A`/`-g`) do not parse at
# all and made the whole adapter unusable on that shell (AB#622). The companion
# flag records "loaded" without testing an array under `set -u`.
_GH_STATE_OPT_MAP=""
_GH_STATE_OPT_LOADED=""

# _gh_resolve_auth — decide LIVE vs DRY-RUN (once)
_gh_resolve_auth() {
  [ -n "$_GH_MODE" ] && return 0
  if [ "${BOARD_DRY_RUN:-}" = "1" ]; then _GH_MODE="DRY-RUN"; return 0; fi
  if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
    _GH_MODE="LIVE"
  else
    _GH_MODE="DRY-RUN"
  fi
  return 0
}

# _gh_require_read_auth — gate for READ operations. A read needs a usable identity
# but NO write authority, so it ignores BOARD_DRY_RUN entirely. With no usable `gh`
# session the read cannot be performed: say so (FAILED, exit 2 on this legacy-exit2
# adapter) rather than answer with a stub/empty that would lie about the board.
#
# One `gh auth status` probe per run at most: _gh_check_config → _gh_resolve_auth has
# already probed unless BOARD_DRY_RUN=1 short-circuited it, so reuse that verdict
# (LIVE = usable; DRY-RUN without the flag = the probe already failed) and probe here
# only when the flag forced the mode without one.
_gh_require_read_auth() {
  if [ -z "$_GH_READ_AUTH" ]; then
    if [ "$_GH_MODE" = "LIVE" ]; then
      _GH_READ_AUTH=1
    elif [ "$_GH_MODE" = "DRY-RUN" ] && [ "${BOARD_DRY_RUN:-}" != "1" ]; then
      _GH_READ_AUTH=0
    elif command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
      _GH_READ_AUTH=1
    else
      _GH_READ_AUTH=0
    fi
  fi
  [ "$_GH_READ_AUTH" = "1" ] && return 0
  echo "  ERROR: cannot read the board — the gh CLI is absent or not authenticated (no usable credentials); refusing to return an empty/stub answer (docs/board-port.md § Outcome vocabulary: FAILED)" >&2
  return 2
}

# _gh_require_numeric_id <id> <op> — an issue number is a plain non-negative integer.
# Anything else is FAILED (exit 2) BEFORE any gh/transport call: the id reaches
# `gh api graphql -F n=<id>`, where a value starting with `@` makes gh read a FILE and
# a leading `-` can be taken for a flag. Reject, never "clean up" and use. The id is
# untrusted, so it is shown only through _gh_shown.
_gh_require_numeric_id() {
  case "${1-}" in
    ''|*[!0-9]*)
      echo "  ERROR: $2 — work item id must be a plain integer (digits only), got $(_gh_quoted "$(_gh_shown "${1-}")"); refusing before any request" >&2
      return 2 ;;
  esac
  return 0
}

# _gh_check_config — verify GitHub config is loaded, then resolve auth
_gh_check_config() {
  if [ -z "${GITHUB_OWNER:-}" ] || [ -z "${GITHUB_REPO:-}" ] || [ -z "${GITHUB_PROJECT_ID:-}" ]; then
    echo "ERROR: GitHub board configuration not loaded." >&2
    echo "Board adapters require config from board.env (loaded via load-config.sh)." >&2
    echo "Expected: GITHUB_OWNER, GITHUB_REPO, GITHUB_PROJECT_ID (+ GH_FIELD_* ids)." >&2
    return 2
  fi
  _gh_resolve_auth
}

# _gh_show_err <file> — what gh wrote to stderr, on one indented line. GitHub
# sends that text, so it goes through _gh_shown (NUL bytes go first: bash cannot
# hold them).
_gh_show_err() {
  echo "    $(_gh_shown "$(LC_ALL=C tr -d '\000' <"$1")")" >&2
}

# _gh_gql — run a GraphQL query/mutation. Classifies "not found" as skip(1), but
# not when the answer holds the issue or node that was read: then the error is
# about something in it, and the read is FAILED (2).
# Usage: _gh_gql <output_file> <context> -f query='...' [-f/-F var=val ...]
_gh_gql() {
  local out_file="$1" context="$2"; shift 2
  local err_file; err_file="$(mktemp "${TMPDIR:-/tmp}/board-github-err-file.XXXXXX")"
  if gh api graphql "$@" >"$out_file" 2>"$err_file"; then
    rm -f "$err_file"; return 0
  fi
  if grep -qiE "could not resolve to|NOT_FOUND|Could not resolve a node" "$err_file" \
    && ! jq -es 'any(.[]; .data.repository.issue // .data.node | type == "object")' "$out_file" >/dev/null 2>&1; then
    echo "  WARN: $context — not found, skipping" >&2
    rm -f "$err_file"; return 1
  fi
  echo "  ERROR: $context — GraphQL call failed:" >&2
  _gh_show_err "$err_file"
  rm -f "$err_file"; return 2
}

# _gh_state_opt_id <name> — the cached option id for a State option NAME, or
# empty. A bash-3.2-safe replacement for an associative-array lookup: the map is
# TAB-delimited "name<TAB>id" rows, so an exact field match finds it even when the
# option name contains spaces ("In Development").
_gh_state_opt_id() {
  printf '%s' "$_GH_STATE_OPT_MAP" | awk -F'\t' -v n="$1" '$1 == n { print $2; exit }'
}

# _gh_load_state_opts — populate _GH_STATE_OPT_MAP (name -> option id) once
_gh_load_state_opts() {
  [ -n "$_GH_STATE_OPT_LOADED" ] && return 0
  local f; f="$(mktemp "${TMPDIR:-/tmp}/board-github.XXXXXX")"; trap 'rm -f "${f:-}"; trap - RETURN' RETURN
  local rc=0
  # Load options from the single-select field GH_FIELD_STATE_ID points at (by node
  # id — NOT by field(name:"State"), which does not exist on this board: the real
  # fields are "Status" (kanban) and "Delivery State" (RD governance), and the
  # port's "State" maps to the latter via GH_FIELD_STATE_ID. Looking up a
  # nonexistent "State" field returned no options, so every State= set silently
  # failed. Resolving by the configured field id keeps loader and writer in sync.
  _gh_gql "$f" "load State options" \
    -f query='query($f:ID!){node(id:$f){... on ProjectV2SingleSelectField{options{id name}}}}' \
    -f f="$GH_FIELD_STATE_ID" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  local name id
  while IFS=$'\t' read -r name id; do
    [ -n "$name" ] && _GH_STATE_OPT_MAP+="${name}"$'\t'"${id}"$'\n'
  done < <(jq -r '.data.node.options[]? | "\(.name)\t\(.id)"' "$f")
  _GH_STATE_OPT_LOADED=1
}

# _GH_JQ_ANSWER — jq (run with -s): the parts of an answer an adapter may act on.
# Each is an error, never null or empty, when the answer does not hold it, so an
# empty or malformed answer cannot read as "none".
#   one        the answer, when it is exactly one JSON document
#   node_id    the id of a node, a string without whitespace
#   listed     a list with its nodes and its totalCount
#   whole      the ids in a list that holds as many nodes as it counts, none of
#              them null (a link whose other issue the token may not see)
_GH_JQ_ANSWER='
  def one: if length == 1 then .[0] else error("not one document") end;
  def node_id: if type == "object" and (.id | type) == "string" and (.id | test("\\A\\S+\\z")) then .id else error("no node id") end;
  def listed: if type == "object" and (.nodes | type) == "array" and (.totalCount | type) == "number" then . else error("not a list") end;
  def whole: listed | if .totalCount == (.nodes | length) then [.nodes[] | node_id] else error("not a whole list") end;
'

# _gh_issue_node — issue number -> issue node id (skip 1 if missing). A missing
# issue is GitHub's NOT_FOUND error; an answer without an issue is FAILED.
_gh_issue_node() {
  local num="$1" f rc=0
  f="$(mktemp "${TMPDIR:-/tmp}/board-github.XXXXXX")"; trap 'rm -f "${f:-}"; trap - RETURN' RETURN
  _gh_gql "$f" "lookup issue #$num" \
    -f query='query($o:String!,$r:String!,$n:Int!){repository(owner:$o,name:$r){issue(number:$n){id}}}' \
    -f o="$GITHUB_OWNER" -f r="$GITHUB_REPO" -F n="$num" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  if ! jq -ers "$_GH_JQ_ANSWER"'one | .data.repository.issue | node_id' "$f" 2>/dev/null; then
    echo "  ERROR: lookup issue #$num — the answer is not one issue with an id" >&2; return 2
  fi
}

# _gh_item_id — issue number -> Project v2 item id, adding it to the project if absent
_gh_item_id() {
  local num="$1" f rc=0
  f="$(mktemp "${TMPDIR:-/tmp}/board-github.XXXXXX")"; trap 'rm -f "${f:-}"; trap - RETURN' RETURN
  _gh_gql "$f" "resolve project item for #$num" \
    -f query='query($o:String!,$r:String!,$n:Int!){repository(owner:$o,name:$r){issue(number:$n){id projectItems(first:20){nodes{id project{id}}}}}}' \
    -f o="$GITHUB_OWNER" -f r="$GITHUB_REPO" -F n="$num" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  local issue_node
  if ! issue_node="$(jq -ers "$_GH_JQ_ANSWER"'one | .data.repository.issue | node_id' "$f" 2>/dev/null)"; then
    echo "  ERROR: resolve project item for #$num — the answer is not one issue with an id" >&2; return 2
  fi
  local item; item="$(jq -r --arg p "$GITHUB_PROJECT_ID" '.data.repository.issue.projectItems.nodes[]? | select(.project.id==$p) | .id' "$f" | head -n1)"
  if [ -z "$item" ]; then
    local af; af="$(mktemp "${TMPDIR:-/tmp}/board-github.XXXXXX")"
    _gh_gql "$af" "add #$num to project" \
      -f query='mutation($p:ID!,$c:ID!){addProjectV2ItemById(input:{projectId:$p,contentId:$c}){item{id}}}' \
      -f p="$GITHUB_PROJECT_ID" -f c="$issue_node" || { rm -f "$af"; return 2; }
    item="$(jq -r '.data.addProjectV2ItemById.item.id' "$af")"; rm -f "$af"
  fi
  echo "$item"
}

# _gh_set_text / _gh_set_number / _gh_set_state — write a Project v2 field value
_gh_set_text() {  # <item_id> <field_id> <value>
  local f; f="$(mktemp "${TMPDIR:-/tmp}/board-github.XXXXXX")"; trap 'rm -f "${f:-}"; trap - RETURN' RETURN
  _gh_gql "$f" "set text field" \
    -f query='mutation($p:ID!,$i:ID!,$f:ID!,$v:String!){updateProjectV2ItemFieldValue(input:{projectId:$p,itemId:$i,fieldId:$f,value:{text:$v}}){projectV2Item{id}}}' \
    -f p="$GITHUB_PROJECT_ID" -f i="$1" -f f="$2" -f v="$3" || return $?
}
_gh_set_number() {  # <item_id> <field_id> <number>
  local f; f="$(mktemp "${TMPDIR:-/tmp}/board-github.XXXXXX")"; trap 'rm -f "${f:-}"; trap - RETURN' RETURN
  _gh_gql "$f" "set number field" \
    -f query='mutation($p:ID!,$i:ID!,$f:ID!,$v:Float!){updateProjectV2ItemFieldValue(input:{projectId:$p,itemId:$i,fieldId:$f,value:{number:$v}}){projectV2Item{id}}}' \
    -f p="$GITHUB_PROJECT_ID" -f i="$1" -f f="$2" -F v="$3" || return $?
}
_gh_set_state() {  # <item_id> <state_name>
  _gh_load_state_opts || return 2
  local oid; oid="$(_gh_state_opt_id "$2")"
  if [ -z "$oid" ]; then echo "  ERROR: unknown State option '$2'" >&2; return 2; fi
  local f; f="$(mktemp "${TMPDIR:-/tmp}/board-github.XXXXXX")"; trap 'rm -f "${f:-}"; trap - RETURN' RETURN
  _gh_gql "$f" "set State=$2" \
    -f query='mutation($p:ID!,$i:ID!,$f:ID!,$o:String!){updateProjectV2ItemFieldValue(input:{projectId:$p,itemId:$i,fieldId:$f,value:{singleSelectOptionId:$o}}){projectV2Item{id}}}' \
    -f p="$GITHUB_PROJECT_ID" -f i="$1" -f f="$GH_FIELD_STATE_ID" -f o="$oid" || return $?
}

# _gh_apply_field — map a port "Key=Value" field onto the right Project v2 field
_gh_apply_field() {  # <item_id> <key=value>
  local item="$1" key="${2%%=*}" val="${2#*=}"
  case "$key" in
    State)        _gh_set_state  "$item" "$val" ;;
    Priority)     _gh_set_number "$item" "$GH_FIELD_PRIORITY_ID" "$val" ;;
    Satisfies)    _gh_set_text   "$item" "$GH_FIELD_SATISFIES_ID" "$val" ;;
    Verification) _gh_set_text   "$item" "$GH_FIELD_VERIFICATION_ID" "$val" ;;
    *) echo "  WARN: unmapped field '$key' ignored (github adapter)" >&2; return 0 ;;
  esac
}

# _gh_fetch_all_items — page through ALL project items and emit a single JSON
# array of their nodes. Projects v2 caps a page at 100; query_ready /
# query_stale_claims MUST paginate or they silently truncate on a board with
# >100 items. Each node carries the fields both consumers need (State, Priority,
# updatedAt, content number/type/labels). Echoes the array on stdout; exit 2 on error.
# A Project can hold issues from several repositories, but a work-item id is an
# issue number in GITHUB_REPO, so another repository's #N would be read back as
# this repository's #N. Only items whose issue is in GITHUB_OWNER/GITHUB_REPO are
# kept (compared case-insensitively, as GitHub treats owner and repository
# names); an item with no such repository (a draft, a pull request) is dropped.
# This is the one read behind list_items, query_ready and query_stale_claims.
_gh_fetch_all_items() {
  local after="" f all="[]" page hasNext cursor rc
  local q='query($p:ID!,$after:String){node(id:$p){... on ProjectV2{items(first:100,after:$after){
    pageInfo{hasNextPage endCursor}
    nodes{
      updatedAt
      state: fieldValueByName(name:"Delivery State"){... on ProjectV2ItemFieldSingleSelectValue{name}}
      prio: fieldValueByName(name:"Priority"){... on ProjectV2ItemFieldNumberValue{number}}
      content{... on Issue{number title issueType{name} labels(first:30){nodes{name}} repository{nameWithOwner}}}
    }}}}}'
  while :; do
    f="$(mktemp "${TMPDIR:-/tmp}/board-github.XXXXXX")"; rc=0
    if [ -z "$after" ]; then
      _gh_gql "$f" "list project items" -f query="$q" -f p="$GITHUB_PROJECT_ID" || rc=$?
    else
      _gh_gql "$f" "list project items" -f query="$q" -f p="$GITHUB_PROJECT_ID" -f after="$after" || rc=$?
    fi
    if [ "$rc" -ne 0 ]; then rm -f "$f"; return 2; fi
    page="$(jq -c '.data.node.items.nodes // []' "$f")"
    all="$(jq -c -n --argjson a "$all" --argjson b "$page" '$a + $b')"
    hasNext="$(jq -r '.data.node.items.pageInfo.hasNextPage' "$f")"
    cursor="$(jq -r '.data.node.items.pageInfo.endCursor' "$f")"
    rm -f "$f"
    [ "$hasNext" = "true" ] || break
    after="$cursor"
  done
  printf '%s' "$all" | jq -c --arg r "$GITHUB_OWNER/$GITHUB_REPO" '
    ($r | ascii_downcase) as $r
    | [ .[] | select((.content.repository.nameWithOwner | if type == "string" then ascii_downcase else null end) == $r) ]' \
    || return 2
}

# -----------------------------------------------------------------------------
# Board port adapter functions
# -----------------------------------------------------------------------------

# _adapter_create_item <type> <title> [--field k=v ...] [--parent <id>]
#   [--description-html <s> | --body <s>] [--label <l> ...]
# Returns: issue number on stdout. Exit: 0 success, 1 skip (dry-run), 2 error.
# NOTE: every "${fields[@]}"/"${labels[@]}" expansion below is guarded with the
# ${arr[@]+"${arr[@]}"} idiom — a bare expansion of a declared-but-empty array
# aborts under bash <4.4 + `set -u` (e.g. macOS's /bin/bash 3.2); see AB#528,
# which fixed the identical crash in azuredevops.sh.
# AB#536: see AB#528 — a guard-aware validate-config check for scripts/boards/ is a follow-up.
# AB#665: unlike azuredevops/mock, no component default is stamped here. On
# GitHub the component IS the repository (GITHUB_REPO) the issue is created in,
# so membership is structural; and the profile's targetComponentId collapses
# onto the shared "Verification" text field, which a component stamp would
# clobber. There is no Component work item to link to.
_adapter_create_item() {
  _gh_check_config || return 2
  local wit="$1" title="$2"; shift 2
  local parent="" body="" ; local -a fields=() labels=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --field) fields+=("$2"); shift 2 ;;
      --parent) parent="$2"; shift 2 ;;
      --description-html|--body) body="$2"; shift 2 ;;
      --label) labels+=("$2"); shift 2 ;;
      *) echo "Error: unknown arg to create_item: $1" >&2; return 2 ;;
    esac
  done

  if [ "$_GH_MODE" = "DRY-RUN" ]; then
    echo "  [DRY-RUN] Would create issue:"
    echo "    Type: $wit"; echo "    Title: $title"
    [ -n "$body" ] && echo "    Body: ${body:0:60}"
    [ ${#labels[@]} -gt 0 ] && echo "    Labels: ${labels[*]}"
    for f in ${fields[@]+"${fields[@]}"}; do echo "    Field: $f"; done
    [ -n "$parent" ] && echo "    Parent: #$parent"
    return 0
  fi

  # Create the issue (REST; carries the native issue Type).
  local -a args=(repos/"$GITHUB_OWNER"/"$GITHUB_REPO"/issues -f title="$title" -f type="$wit")
  [ -n "$body" ] && args+=(-f body="$body")
  local l; for l in ${labels[@]+"${labels[@]}"}; do args+=(-f "labels[]=$l"); done
  local resp; resp="$(mktemp "${TMPDIR:-/tmp}/board-github-resp.XXXXXX")"; trap 'rm -f "${resp:-}"; trap - RETURN' RETURN
  if ! gh api "${args[@]}" >"$resp" 2>/dev/null; then
    echo "  ERROR: failed to create issue (type='$wit')" >&2; return 2
  fi
  local num; num="$(jq -r '.number' "$resp")"

  # Add to project + apply fields.
  local item; item="$(_gh_item_id "$num")" || { echo "$num"; return 0; }
  local f; for f in ${fields[@]+"${fields[@]}"}; do _gh_apply_field "$item" "$f" || true; done

  # Parent → native sub-issue.
  if [ -n "$parent" ]; then _adapter_link_items "$parent" "$num" Parent || \
    echo "  WARN: created #$num but could not link under parent #$parent" >&2; fi

  echo "$num"
}

# _adapter_update_item <id> [--state <s>] [--field k=v ...]
# Exit: 0 success, 1 skip (404), 2 error.
_adapter_update_item() {
  _gh_check_config || return 2
  local num="$1"; shift
  local state=""; local -a fields=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --state) state="$2"; shift 2 ;;
      --field) fields+=("$2"); shift 2 ;;
      *) echo "Error: unknown arg to update_item: $1" >&2; return 2 ;;
    esac
  done

  if [ "$_GH_MODE" = "DRY-RUN" ]; then
    echo "  [DRY-RUN] Would update #$num:"
    [ -n "$state" ] && echo "    State: $state"
    for f in ${fields[@]+"${fields[@]}"}; do echo "    Field: $f"; done
    return 0
  fi

  local item rc=0; item="$(_gh_item_id "$num")" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  [ -n "$state" ] && { _gh_set_state "$item" "$state" || return 2; }
  local f; for f in ${fields[@]+"${fields[@]}"}; do _gh_apply_field "$item" "$f" || return 2; done
  return 0
}

# _gh_lower <text> — <text> in ASCII lower case, whole. Via tr, not a bash-4
# case-modification parameter expansion, which is a "bad substitution" on bash
# 3.2 (AB#622); this keeps link_items working on stock macOS /bin/bash, not
# merely sourceable. Under LC_ALL=C, because in a UTF-8 locale macOS tr stops at
# a malformed byte after printing what came before it, so "parent<0xFF>..." would
# read as parent. The '.' keeps a trailing newline until $(...) is done; the
# caller compares with it ("parent."), so no spelling loses its end.
_gh_lower() { printf '%s.' "${1-}" | LC_ALL=C tr '[:upper:]' '[:lower:]'; }

# _gh_blockers <output_file> <context> <n=issue number | i=node id> — an issue's
# node id, then the node id of every issue it is blocked by, one per line.
# Exit: 0 the whole list, 1 issue not found, 2 error, and nothing printed: also
# for an answer that is not one issue with its whole list (_GH_JQ_ANSWER).
_gh_blockers() {
  local list='id blockedBy(first:100){totalCount nodes{id}}'
  case "$3" in
    n=*) _gh_gql "$1" "$2" \
           -f query='query($o:String!,$r:String!,$n:Int!){repository(owner:$o,name:$r){issue(number:$n){'"$list"'}}}' \
           -f o="$GITHUB_OWNER" -f r="$GITHUB_REPO" -F "$3" || return $? ;;
    *)   _gh_gql "$1" "$2" -f query='query($i:ID!){node(id:$i){... on Issue{'"$list"'}}}' -f "$3" || return $? ;;
  esac
  if ! jq -rs "$_GH_JQ_ANSWER"'one | .data | (.repository.issue // .node) | [node_id] + (.blockedBy | whole) | .[]' "$1" 2>/dev/null; then
    echo "  ERROR: $2 — the answer is not one issue with the whole list of the issues that come before it" >&2
    return 2
  fi
}

# _gh_link_order <from> <to> <Predecessor|Successor> — record that one issue
# lands before the other, as GitHub's own issue dependency: the later issue is
# "blocked by" the earlier one (mutation addBlockedBy). from and to are issue
# numbers as _gh_canon_id prints them. Idempotent: the later issue's blockers are
# read first.
# GitHub documents no refusal of a circular order, so it is looked for here: from
# the earlier issue, follow what each issue is blocked by; reaching the later one
# means the new link would close a circle. That way round, because what an issue
# is blocked by is set on it, but what it blocks is set on the other issues,
# which may be anyone's.
# One read per issue passed, none twice, and past 200 the call gives up as FAILED
# rather than write unchecked; so does a list that is not whole. Best-effort like
# every write here: GitHub has no conditional write, so a link another runner
# adds between the reads and the write is not seen.
# Exit: 0 recorded, 1 skip (an issue not found), 2 error — nothing written,
# unless the write itself failed: then its outcome is unknown.
_gh_link_order() {
  local first="$1" second="$2" type="$3" at="link_items #$1 -> #$2 ($3)"
  if [ "$first" = "$second" ]; then
    echo "  ERROR: $at — an issue cannot be ordered before or after itself; refusing before any request" >&2
    return 2
  fi
  if [ "$type" = Successor ]; then first="$2"; second="$1"; fi
  _gh_check_config || return 2
  if [ "$_GH_MODE" = "DRY-RUN" ]; then
    echo "  [DRY-RUN] Would record that #$first lands before #$second ($type)"
    return 0
  fi

  local f answer first_node second_node todo
  f="$(mktemp "${TMPDIR:-/tmp}/board-github.XXXXXX")" || { echo "  ERROR: link_items: cannot allocate temp file" >&2; return 2; }
  trap 'rm -f "${f:-}"; trap - RETURN' RETURN
  answer="$(_gh_blockers "$f" "read the order of #$first" n="$first")" || return $?
  first_node="${answer%%$'\n'*}"
  todo="${answer#"$first_node"}"; todo="${todo#$'\n'}"
  answer="$(_gh_blockers "$f" "read the order of #$second" n="$second")" || return $?
  second_node="${answer%%$'\n'*}"
  case "${answer#"$second_node"}"$'\n' in
    *$'\n'"$first_node"$'\n'*)
      echo "  INFO: $at already exists; nothing to write" >&2
      return 0 ;;
  esac

  local seen=" " cur more n=0
  while [ -n "$todo" ]; do
    cur="${todo%%$'\n'*}"
    case "$todo" in *$'\n'*) todo="${todo#*$'\n'}" ;; *) todo="" ;; esac
    if [ "$cur" = "$second_node" ]; then
      echo "  ERROR: $at — #$first already comes after #$second, so this would close a circle; nothing written" >&2
      return 2
    fi
    case "$seen" in *" $cur "*) continue ;; esac
    seen="$seen$cur "; n=$((n + 1))
    if [ "$n" -gt 200 ]; then
      echo "  ERROR: $at — more than 200 issues come before #$first, so a circle cannot be ruled out; nothing written" >&2
      return 2
    fi
    if ! more="$(_gh_blockers "$f" "follow the order back from #$first" i="$cur")"; then
      echo "  ERROR: $at — what comes before #$first could not be read, so a circle cannot be ruled out; nothing written" >&2
      return 2
    fi
    more="${more#"${more%%$'\n'*}"}"; more="${more#$'\n'}"
    todo="$todo${todo:+${more:+$'\n'}}$more"
  done

  _gh_write "$f" "$at" .data.addBlockedBy.issue.number "$second" \
    -f query='mutation($i:ID!,$b:ID!){addBlockedBy(input:{issueId:$i,blockingIssueId:$b}){issue{number}}}' \
    -f i="$second_node" -f b="$first_node" || return $?
}

# _gh_write <output_file> <what> <jq path> <json value> -f query=... — _gh_gql for
# a mutation of link_items or unlink_items. It is done (0) only when the answer
# is one document that names what was changed: <jq path> is <json value>.
# GitHub's schema lets the issue or item there be null even after a write that
# worked. That cannot be told from a lost answer, so it is FAILED too.
# Exit: 0 done, 1 not found and no payload in the answer, 2 anything else, with
# the outcome called unknown: GitHub may have refused the write, or done it.
_gh_write() {
  local file="$1" what="$2" path="$3" value="$4" rc=0; shift 4
  _gh_gql "$file" "$what" "$@" || rc=$?
  case "$rc" in
    0) jq -es --argjson v "$value" "$_GH_JQ_ANSWER""one | $path == \$v" "$file" >/dev/null 2>&1 \
         || { echo "  ERROR: $what — GitHub's answer does not name what was changed" >&2; rc=2; } ;;
    1) ! jq -es 'any(.[].data[]?; . != null)' "$file" >/dev/null 2>&1 || rc=2 ;;
  esac
  [ "$rc" -ne 2 ] || echo "  ERROR: $what — the write was not confirmed (see above). Unless GitHub refused it, its outcome is unknown: read the relations again before retrying." >&2
  return "$rc"
}

# _adapter_link_items <from_id> <to_id> <link_type>
# Parent (from parent-of to) / Child (from child-of to) → sub-issues.
# Satisfies (from satisfies to) → from's Satisfies field. Related → cross-ref comment.
# Predecessor (from lands before to) / Successor (from lands after to) → issue
# dependencies, see _gh_link_order.
# Exit: 0 success, 1 skip (404), 2 error.
_adapter_link_items() {
  _gh_require_numeric_id "${1-}" "link_items (from_id)" || return 2
  _gh_require_numeric_id "${2-}" "link_items (to_id)" || return 2
  local from to type
  from="$(_gh_canon_id "$1")"
  to="$(_gh_canon_id "$2")"
  case "$(_gh_lower "${3-}")" in
    predecessor.) _gh_link_order "$from" "$to" Predecessor; return ;;
    successor.)   _gh_link_order "$from" "$to" Successor; return ;;
    parent.)      type=Parent ;;
    child.)       type=Child ;;
    satisfies.)   type=Satisfies ;;
    related.)     type=Related ;;
    *) echo "Error: unsupported link type: $(_gh_quoted "$(_gh_shown "${3-}")")" >&2; return 2 ;;
  esac
  _gh_check_config || return 2

  if [ "$_GH_MODE" = "DRY-RUN" ]; then
    echo "  [DRY-RUN] Would link #$from -> #$to ($type)"; return 0
  fi

  case "$type" in
    Parent|Child)
      # sub-issue parent is the "from" for Parent, the "to" for Child
      local parent_num child_num
      if [ "$type" = Parent ]; then parent_num="$from"; child_num="$to"; else parent_num="$to"; child_num="$from"; fi
      local pnode cnode rc=0
      pnode="$(_gh_issue_node "$parent_num")" || rc=$?; [ "$rc" -ne 0 ] && return "$rc"
      cnode="$(_gh_issue_node "$child_num")" || rc=$?; [ "$rc" -ne 0 ] && return "$rc"
      local f; f="$(mktemp "${TMPDIR:-/tmp}/board-github.XXXXXX")"; trap 'rm -f "${f:-}"; trap - RETURN' RETURN
      _gh_write "$f" "link_items #$from -> #$to ($type)" .data.addSubIssue.issue.number "$parent_num" \
        -f query='mutation($p:ID!,$c:ID!){addSubIssue(input:{issueId:$p,subIssueId:$c}){issue{number}}}' \
        -f p="$pnode" -f c="$cnode" || return $?
      ;;
    Satisfies)
      # Record on the "from" (Story) item's Satisfies field; append if present.
      # The text is read from the very item that is written, and a read that is
      # not that item with its text (null: empty) is FAILED: taken as empty, the
      # references already there would be overwritten. It is read by name but
      # written by id, and another name answers null too: so the field with that
      # id must have the name.
      local item rc=0; item="$(_gh_item_id "$from")" || rc=$?; [ "$rc" -ne 0 ] && return "$rc"
      local cur f; f="$(mktemp "${TMPDIR:-/tmp}/board-github.XXXXXX")"; trap 'rm -f "${f:-}"; trap - RETURN' RETURN
      if ! _gh_gql "$f" "read Satisfies for #$from" \
          -f query='query($i:ID!,$f:ID!){node(id:$i){... on ProjectV2Item{id fieldValueByName(name:"Satisfies"){... on ProjectV2ItemFieldTextValue{text}}}} field:node(id:$f){... on ProjectV2Field{name}}}' \
          -f i="$item" -f f="${GH_FIELD_SATISFIES_ID:-}" \
        || ! cur="$(jq -rs --arg i "$item" "$_GH_JQ_ANSWER"'one | .data
            | if .field.name == "Satisfies" then .node else error("not the field that is written") end
            | if node_id == $i and has("fieldValueByName") then .fieldValueByName else error("not the item") end
            | if . == null then "" elif has("text") then (.text // "") else error("not a text") end
            | if type == "string" then . else error("not a text") end' "$f" 2>/dev/null)"; then
        echo "  ERROR: link_items #$from -> #$to (Satisfies) — could not read what the Satisfies field holds (the field with the id GH_FIELD_SATISFIES_ID must be a text field named Satisfies); nothing written" >&2
        return 2
      fi
      local ref="#$to"
      if [ -n "$cur" ] && ! printf '%s' "$cur" | grep -qw "$ref"; then ref="$cur $ref"; elif [ -n "$cur" ]; then ref="$cur"; fi
      _gh_write "$f" "link_items #$from -> #$to (Satisfies)" .data.updateProjectV2ItemFieldValue.projectV2Item.id "$(_gh_quoted "$item")" \
        -f query='mutation($p:ID!,$i:ID!,$f:ID!,$v:String!){updateProjectV2ItemFieldValue(input:{projectId:$p,itemId:$i,fieldId:$f,value:{text:$v}}){projectV2Item{id}}}' \
        -f p="$GITHUB_PROJECT_ID" -f i="$item" -f f="$GH_FIELD_SATISFIES_ID" -f v="$ref" || return $?
      ;;
    Related)
      gh issue comment "$from" --repo "$GITHUB_OWNER/$GITHUB_REPO" --body "Related to #$to" >/dev/null 2>&1 \
        || { echo "  ERROR: could not add related cross-ref #$from -> #$to" >&2; return 2; }
      ;;
  esac
}

# _adapter_add_comment <id> <text> — add a comment to an issue.
# Exit: 0 success, 1 skip (404), 2 error.
_adapter_add_comment() {
  _gh_check_config || return 2
  local num="$1" text="$2"
  if [ "$_GH_MODE" = "DRY-RUN" ]; then
    echo "  [DRY-RUN] Would add comment to #$num:"
    echo "    ${text:0:60}"
    return 0
  fi
  if gh issue comment "$num" --repo "$GITHUB_OWNER/$GITHUB_REPO" --body "$text" >/dev/null 2>&1; then
    return 0
  fi
  echo "  ERROR: could not add comment to #$num (issue missing or gh call failed)" >&2
  return 2
}

# _adapter_get_comments <id> — an issue's comments as a JSON array of {text, author,
# date} on stdout. Comment bodies are UNTRUSTED — each is run through
# sanitize_untrusted_text before it is returned. Exit: 0 success, 1 skip (404), 2 error.
_adapter_get_comments() {
  _gh_require_numeric_id "${1-}" "get_comments" || return 2
  _gh_check_config || return 2
  local num="$1"
  _gh_require_read_auth || return 2
  local rf ef; rf="$(mktemp "${TMPDIR:-/tmp}/board-github.XXXXXX")"; ef="$(mktemp "${TMPDIR:-/tmp}/board-github.XXXXXX")"; trap 'rm -f "${rf:-}" "${ef:-}"; trap - RETURN' RETURN
  if ! gh issue view "$num" --repo "$GITHUB_OWNER/$GITHUB_REPO" --json comments >"$rf" 2>"$ef"; then
    # Distinguish "not found" (DECLINED, skip) from any OTHER failure (error) — auth
    # expiry, rate limiting, a 5xx, a network drop. Collapsing them into skip would
    # read as "no comments" and silently hide a real outage from a caller like /retro
    # (which treats only a non-skip failure as "the retrieval failed"). Same discipline
    # as _gh_gql above.
    if grep -qiE "could not resolve|not found|no issue|could not find" "$ef"; then
      echo "  WARN: get_comments #$num — issue not found, skipping" >&2
      return 1
    fi
    echo "  ERROR: get_comments #$num — gh call failed:" >&2
    _gh_show_err "$ef"
    return 2
  fi
  jq empty "$rf" 2>/dev/null || { echo "  ERROR: get_comments #$num — response is not valid JSON" >&2; return 2; }
  local out="[]" n i text author date
  n="$(jq '(.comments // []) | length' "$rf")"
  i=0
  while [ "$i" -lt "$n" ]; do
    text="$(jq -r --argjson i "$i" '.comments[$i].body // ""' "$rf")"
    text="$(sanitize_untrusted_text "$text")"
    author="$(jq -r --argjson i "$i" '.comments[$i].author.login // ""' "$rf")"
    author="$(sanitize_untrusted_text "$author")"
    date="$(jq -r --argjson i "$i" '.comments[$i].createdAt // ""' "$rf")"
    out="$(jq -c --arg t "$text" --arg a "$author" --arg d "$date" \
      '. += [{text:$t, author:(if $a=="" then null else $a end), date:(if $d=="" then null else $d end)}]' <<<"$out")"
    i=$((i + 1))
  done
  printf '%s\n' "$out"
}

# _adapter_query_ready [filter ...]
# Stories with State=storyReady + agent-ready label, not blocked. Issue numbers,
# ordered by Priority asc (lower = higher). Exit: 0 (empty ok), 1 skip, 2 error.
# AB#988: the backlog rank (fields.rank) that orders azuredevops and mock has no
# counterpart on this board (github-process.json declares none), so this order
# is deliberately unchanged; docs/board-port.md § query_ready states it.
_adapter_query_ready() {
  _gh_check_config || return 2
  if [ "$_GH_MODE" = "DRY-RUN" ]; then
    echo "  [DRY-RUN] Would query ready Stories (type='$WIT_STORY', State=$STATE_STORY_READY, label:$READY_TAG)" >&2
    return 0
  fi
  local items rc=0
  items="$(_gh_fetch_all_items)" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  printf '%s' "$items" | jq -r --arg wit "$WIT_STORY" --arg ready "$STATE_STORY_READY" --arg tag "$READY_TAG" '
    [ .[]
      | select(.content.issueType.name == $wit)
      | select(.state.name == $ready)
      | { n: .content.number,
          p: (.prio.number // 9999),
          labels: [ .content.labels.nodes[]?.name ] }
      | select(.labels | index($tag))
      | select(.labels | index("blocked") | not) ]
    | sort_by(.p) | .[] | .n'
}

# _adapter_claim_item <id> [owner]
# Best-effort claim: verify State==ready (and not owned by another), then flip to
# InDevelopment + assign + comment. Exit: 0 claimed, 1 already-claimed, 2 error.
_adapter_claim_item() {
  _gh_check_config || return 2
  local num="$1" owner="${2:-$RUNNER_ID}"
  if [ "$_GH_MODE" = "DRY-RUN" ]; then
    echo "  [DRY-RUN] Would claim #$num for $owner"; return 0
  fi

  local f rc=0; f="$(mktemp "${TMPDIR:-/tmp}/board-github.XXXXXX")"; trap 'rm -f "${f:-}"; trap - RETURN' RETURN
  _gh_gql "$f" "read #$num for claim" \
    -f query='query($o:String!,$r:String!,$n:Int!){repository(owner:$o,name:$r){issue(number:$n){
      assignees(first:5){nodes{login}}
      projectItems(first:20){nodes{project{id} state: fieldValueByName(name:"Delivery State"){... on ProjectV2ItemFieldSingleSelectValue{name}}}}}}}' \
    -f o="$GITHUB_OWNER" -f r="$GITHUB_REPO" -F n="$num" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"

  local cur_state; cur_state="$(jq -r --arg p "$GITHUB_PROJECT_ID" '[.data.repository.issue.projectItems.nodes[]? | select(.project.id==$p) | .state.name // ""] | first // ""' "$f")"
  if [ "$cur_state" != "$STATE_STORY_READY" ]; then echo "already-claimed"; return 1; fi

  # Respect explicit assignment to a different owner (REQ-338).
  local viewer; viewer="$(gh api user -q .login 2>/dev/null || echo "")"
  local assignees; assignees="$(jq -r '[.data.repository.issue.assignees.nodes[]?.login] | join(",")' "$f")"
  if [ -n "$assignees" ] && [ -n "$viewer" ] && ! printf '%s' "$assignees" | grep -qw "$viewer"; then
    echo "already-claimed"; return 1
  fi

  # Flip State → InDevelopment (the lock signal), assign viewer, stamp attribution.
  local item; item="$(_gh_item_id "$num")" || return 2
  _gh_set_state "$item" "$STATE_STORY_IN_PROGRESS" || return 2
  if [ -n "$viewer" ]; then
    gh issue edit "$num" --repo "$GITHUB_OWNER/$GITHUB_REPO" --add-assignee "$viewer" >/dev/null 2>&1 || true
  fi
  gh issue comment "$num" --repo "$GITHUB_OWNER/$GITHUB_REPO" --body "Claimed by $RUNNER_ID" >/dev/null 2>&1 || true
  echo "claimed"; return 0
}

# _adapter_query_stale_claims [minutes]
# Items in storyInProgress whose project-item updatedAt is older than threshold.
# Exit: 0 (empty ok), 1 skip, 2 error.
_adapter_query_stale_claims() {
  _gh_check_config || return 2
  # `${1-60}` (no colon): defaults ONLY when no argument was passed at all.
  # An explicit empty string ("$1" set-but-empty) must fall through to the
  # guard below and be REJECTED, not silently coerced to the default — the
  # earlier `${1:-60}` form made the `''` arm of the guard dead code (an
  # explicit "" always became 60 before the case statement ever saw it).
  local minutes="${1-60}"

  # Positive-integer guard (AB#531; mirrors mock.sh's validation, which this
  # adapter lacked). An empty/non-numeric value used to reach `date`
  # verbatim; a `0` (or `00`, `000`, ...) silently marks every
  # storyInProgress item stale (cutoff == now), and on GNU `date` a NEGATIVE
  # value runs `date -d "-N minutes ago"`, which resolves to a FUTURE
  # cutoff, so the whole in-progress set reads as stale with no error at
  # all. Reject both here, before either reaches `date` or the DRY-RUN
  # short-circuit below (so a misconfigured threshold is caught even with no
  # live credentials).
  #
  # The digit-only shape check catches empty/non-numeric/negative (a `-` is
  # not a digit), but NOT `00`/`000`: those are all-digit strings that are
  # not literally the string "0", so a naive `|0)` case arm lets them
  # through. The numeric comparison below closes that: `10#` forces base-10
  # interpretation so a leading-zero value like `08`/`09` is read as eight/
  # nine, not rejected as an invalid octal digit.
  case "$minutes" in
    ''|*[!0-9]*)
      echo "  ERROR: query_stale_claims takes a positive whole number of minutes, got '$minutes'" >&2
      return 2
      ;;
  esac
  if [ "$((10#$minutes))" -le 0 ]; then
    echo "  ERROR: query_stale_claims takes a positive whole number of minutes, got '$minutes'" >&2
    return 2
  fi

  if [ "$_GH_MODE" = "DRY-RUN" ]; then
    echo "  [DRY-RUN] Would query stale claims (State=$STATE_STORY_IN_PROGRESS, >${minutes}m)" >&2
    return 0
  fi
  local cutoff
  if date --version >/dev/null 2>&1; then cutoff="$(date -u -d "${minutes} minutes ago" +%Y-%m-%dT%H:%M:%SZ)"
  else cutoff="$(date -u -v-"${minutes}"M +%Y-%m-%dT%H:%M:%SZ)"; fi

  local items rc=0
  items="$(_gh_fetch_all_items)" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  printf '%s' "$items" | jq -r --arg s "$STATE_STORY_IN_PROGRESS" --arg cut "$cutoff" '
    .[]
    | select(.state.name == $s) | select(.updatedAt < $cut)
    | .content.number // empty'
}

# _adapter_query <wiql> — UNSUPPORTED. WIQL is Azure DevOps' query language and
# GitHub has no free-form query language of its own. Returning an empty result
# set with exit 0 (as this used to do) is exactly the "success without
# performing" violation the contract forbids: a caller cannot tell "no matches"
# from "cannot query" (AB#526). 2 UNSUPPORTED, always.
_adapter_query() {
  echo "  UNSUPPORTED: the github adapter has no free-form query language;" >&2
  echo "               WIQL is Azure DevOps-specific — use query_ready / get_item / get_relations" >&2
  return 2
}

# _adapter_get_item <id> — issue + its Project v2 field values as one JSON object.
# `state_changed` is when the item entered its current state (fields.State): the
# time its "Delivery State" value was last set (the field value's updatedAt), or
# null when it has no state value or GitHub answers no such time. The time is
# transport data, so only a strict ISO-8601 UTC timestamp is passed on; any other
# shape is null, never repaired (AB#859).
# Exit: 0 success, 1 skip (404), 2 error.
_adapter_get_item() {
  _gh_require_numeric_id "${1-}" "get_item" || return 2
  _gh_check_config || return 2
  local num="$1"
  _gh_require_read_auth || return 2
  local f rc=0; f="$(mktemp "${TMPDIR:-/tmp}/board-github.XXXXXX")"; trap 'rm -f "${f:-}"; trap - RETURN' RETURN
  _gh_gql "$f" "get #$num" \
    -f query='query($o:String!,$r:String!,$n:Int!){repository(owner:$o,name:$r){issue(number:$n){
      number title body state issueType{name}
      labels(first:30){nodes{name}} assignees(first:5){nodes{login}}
      projectItems(first:20){nodes{project{id}
        st: fieldValueByName(name:"Delivery State"){... on ProjectV2ItemFieldSingleSelectValue{name updatedAt}}
        pr: fieldValueByName(name:"Priority"){... on ProjectV2ItemFieldNumberValue{number}}
        sa: fieldValueByName(name:"Satisfies"){... on ProjectV2ItemFieldTextValue{text}}}}}}}' \
    -f o="$GITHUB_OWNER" -f r="$GITHUB_REPO" -F n="$num" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  jq --arg p "$GITHUB_PROJECT_ID" '
    def iso_utc: if type == "string" and test("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]+)?Z\\z")
      then . else null end;
    .data.repository.issue as $i
    | ($i.projectItems.nodes[]? | select(.project.id==$p)) as $pi
    | { number: $i.number, title: $i.title, state: $i.state, type: $i.issueType.name,
        labels: [ $i.labels.nodes[]?.name ], assignees: [ $i.assignees.nodes[]?.login ],
        fields: { State: ($pi.st.name // null), Priority: ($pi.pr.number // null), Satisfies: ($pi.sa.text // null) },
        state_changed: (if ($pi.st.name // null) == null then null else ($pi.st.updatedAt | iso_utc) end),
        body: $i.body }' "$f"
}

# _adapter_get_relations <id> — parent + sub-issues + issue dependencies +
# Satisfies, as a JSON array of {type, number}: type is what issue <number> is to
# THIS one ("Predecessor": <number> lands first). Only the Satisfies text is held
# by the Project; an issue outside it has none, and is answered all the same.
# A parent or sub-issue can be in another repository, and a Satisfies text can
# name `owner/repo#N`; a number is an issue in this repository, so only its
# (case-insensitive owner/name, a bare `#N` is this repository's) are answered —
# another repository's #N is never read back as this one's. This repository is
# the one GitHub says the issue is in: after a rename that is no longer the name
# in GITHUB_OWNER/GITHUB_REPO, which only a Satisfies text may still use.
# An order link to an issue elsewhere, or one GitHub answers as null, is
# answered with "number": null, and so is a list with fewer issues than it
# counts: left out, this issue would look free to start.
# Exit: 0 success, 1 skip (404), 2 error — an answer without the issue, its
# repository or its two order lists included.
_adapter_get_relations() {
  _gh_require_numeric_id "${1-}" "get_relations" || return 2
  _gh_check_config || return 2
  local num="$1"
  _gh_require_read_auth || return 2
  local f relations; f="$(mktemp "${TMPDIR:-/tmp}/board-github.XXXXXX")"; trap 'rm -f "${f:-}"; trap - RETURN' RETURN
  # DEFERRED: AB#1177 — only the first 50 sub-issues are read.
  _gh_gql "$f" "get relations for #$num" \
    -f query='query($o:String!,$r:String!,$n:Int!){repository(owner:$o,name:$r){issue(number:$n){
      repository{nameWithOwner}
      parent{number repository{nameWithOwner}}
      subIssues(first:50){nodes{number repository{nameWithOwner}}}
      blockedBy(first:100){totalCount nodes{number repository{nameWithOwner}}}
      blocking(first:100){totalCount nodes{number repository{nameWithOwner}}}
      projectItems(first:20){nodes{project{id} sa: fieldValueByName(name:"Satisfies"){... on ProjectV2ItemFieldTextValue{text}}}}}}}' \
    -f o="$GITHUB_OWNER" -f r="$GITHUB_REPO" -F n="$num" || return $?
  if ! relations="$(jq -s --arg p "$GITHUB_PROJECT_ID" --arg r "$GITHUB_OWNER/$GITHUB_REPO" "$_GH_JQ_ANSWER"'
      def lc: if type == "string" then ascii_downcase else null end;
      one | .data.repository.issue as $i
      | ($i.repository.nameWithOwner | lc // error("no repository")) as $here
      | def mine: (.repository.nameWithOwner | lc) == $here;
        def ours: . == null or (lc as $n | $n == $here or $n == ($r | lc));
        def order($t): listed
          | (.nodes[] | {type:$t, number:(if mine then .number else null end)}),
            (if .totalCount == (.nodes | length) then empty else {type:$t, number:null} end);
      ( if $i.parent and ($i.parent | mine) then [{type:"Parent", number:$i.parent.number}] else [] end )
      + [ $i.subIssues.nodes[]? | select(mine) | {type:"Child", number:.number} ]
      + [ $i.blockedBy | order("Predecessor") ]
      + [ $i.blocking | order("Successor") ]
      + ( [ $i.projectItems.nodes[]? | select(.project.id == $p) | .sa.text // empty ] | first // ""
          | [ scan("(?:([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+))?#([0-9]+)") ]
          | map(select(.[0] | ours) | {type:"Satisfies", number:(.[1]|tonumber)}) )' "$f" 2>/dev/null)"; then
    echo "  ERROR: get relations for #$num — the answer is not an issue with its order links; refusing to report a relation set" >&2
    return 2
  fi
  printf '%s\n' "$relations"
}

# _adapter_list_items <wit> [state] — enumerate existing items of a type (optionally
# filtered by state) for plan-matching. Returns a JSON array of {id, title, state}.
# This is the platform-neutral replacement for AzDO WIQL enumeration.
# Exit: 0 success (empty array is valid), 1 skip, 2 error.
_adapter_list_items() {
  _gh_check_config || return 2
  local wit="$1" state="${2:-}"
  if [ "$_GH_MODE" = "DRY-RUN" ]; then
    echo "  [DRY-RUN] Would list items (type='$wit'${state:+, State=$state})" >&2
    echo '[]'; return 0
  fi
  local items rc=0
  items="$(_gh_fetch_all_items)" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  printf '%s' "$items" | jq -c --arg wit "$wit" --arg state "$state" '
    [ .[]
      | select(.content.issueType.name == $wit)
      | select($state == "" or (.state.name == $state))
      | { id: .content.number, title: .content.title, state: (.state.name // null) } ]'
}

# _adapter_delete_item <id> [--destroy] — retire an item the plan dropped.
# Default (retire): close the issue AND archive its Project v2 item — reversible,
# the GitHub analog of AzDO's soft-delete recycle bin. With --destroy: permanently
# delete the issue (irreversible). Exit: 0 success, 1 skip (404), 2 error.
_adapter_delete_item() {
  _gh_check_config || return 2
  local num="$1"; shift || true
  local destroy=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --destroy) destroy=1; shift ;;
      *) echo "Error: unknown arg to delete_item: $1" >&2; return 2 ;;
    esac
  done

  if [ "$_GH_MODE" = "DRY-RUN" ]; then
    if [ -n "$destroy" ]; then echo "  [DRY-RUN] Would DELETE issue #$num (permanent, irreversible)"
    else echo "  [DRY-RUN] Would retire #$num (close issue + archive project item)"; fi
    return 0
  fi

  if [ -n "$destroy" ]; then
    local node rc=0; node="$(_gh_issue_node "$num")" || rc=$?; [ "$rc" -ne 0 ] && return "$rc"
    local f; f="$(mktemp "${TMPDIR:-/tmp}/board-github.XXXXXX")"; trap 'rm -f "${f:-}"; trap - RETURN' RETURN
    _gh_gql "$f" "delete issue #$num" \
      -f query='mutation($id:ID!){deleteIssue(input:{issueId:$id}){repository{id}}}' \
      -f id="$node" || return 2
    return 0
  fi

  # Retire: close the issue, then best-effort archive its project item.
  if ! gh issue close "$num" --repo "$GITHUB_OWNER/$GITHUB_REPO" >/dev/null 2>&1; then
    echo "  ERROR: could not close issue #$num" >&2; return 2
  fi
  local item rc=0; item="$(_gh_item_id "$num")" || rc=$?
  [ "$rc" -ne 0 ] && return 0   # issue closed; item not on board — nothing to archive
  local f; f="$(mktemp "${TMPDIR:-/tmp}/board-github.XXXXXX")"; trap 'rm -f "${f:-}"; trap - RETURN' RETURN
  _gh_gql "$f" "archive project item for #$num" \
    -f query='mutation($p:ID!,$i:ID!){archiveProjectV2Item(input:{projectId:$p,itemId:$i}){item{id}}}' \
    -f p="$GITHUB_PROJECT_ID" -f i="$item" || \
    echo "  WARN: closed #$num but could not archive its project item" >&2
  return 0
}

# _GH_INVISIBLE_CHARS — the invisible and bidi formatting characters (U+061C ALM,
# U+200B-200F zero-width and LRM/RLM, U+202A-202E embeddings and overrides,
# U+2066-2069 isolates) as UTF-8 byte strings. sanitize_untrusted_text leaves
# them in place, and they can reorder or hide what an operator reads (AB#989).
_GH_INVISIBLE_CHARS=(
  $'\xd8\x9c' $'\xe2\x80\x8b' $'\xe2\x80\x8c' $'\xe2\x80\x8d' $'\xe2\x80\x8e' $'\xe2\x80\x8f'
  $'\xe2\x80\xaa' $'\xe2\x80\xab' $'\xe2\x80\xac' $'\xe2\x80\xad' $'\xe2\x80\xae'
  $'\xe2\x81\xa6' $'\xe2\x81\xa7' $'\xe2\x81\xa8' $'\xe2\x81\xa9'
)

# _gh_shown <text> — <text> as it is safe to echo: sanitize_untrusted_text,
# then every character in _GH_INVISIBLE_CHARS replaced by '?'. Byte-wise
# (LC_ALL=C in a subshell body), so the result does not depend on the
# caller's locale and the caller's locale is untouched.
_gh_shown() (
  export LC_ALL=C
  local out s
  out="$(sanitize_untrusted_text "${1-}")"
  for s in "${_GH_INVISIBLE_CHARS[@]}"; do out="${out//"$s"/?}"; done
  printf '%s' "$out"
)

# _gh_quoted <text> — <text> as one JSON string ("a'b", with a '"' or '\' in it
# escaped), the one form every message shows a caller's tag or link type in:
# a quote character inside the value cannot end it early and make the rest of
# the line read as the adapter's own words (AB#989). Quote only text that is
# already terminal-inert — an accepted tag, or the _gh_shown form of one.
_gh_quoted() {
  jq -nr --arg t "${1-}" '$t | @json'
}

# _gh_check_tag <operation> <tag> — a tag (label) is one non-empty name: no ','
# or '"' (`gh issue edit --remove-label` parses its value as one CSV record, so
# a comma splits it and a double quote is unquoted: '"agent-ready"' would
# remove agent-ready) and no ';', no control character, no leading or trailing
# whitespace. An accepted tag is echoed as it is, so it must also be
# terminal-inert already (AB#738): _gh_shown must leave it unchanged — nothing
# sanitize_untrusted_text would rewrite (C0/C1 controls, DEL, NEL, U+2028/2029,
# a run of whitespace) and no character in _GH_INVISIBLE_CHARS. Anything else is
# FAILED (2) before any gh call, and is shown only through _gh_shown.
_gh_check_tag() (
  local LC_ALL=C   # bash's own pattern matching, on bytes; _shown sets its own
  local tag="${2-}"
  case "$tag" in
    ''|*[,\;\"]*|[[:space:]]*|*[[:space:]]|*[[:cntrl:]]*) ;;
    *) [ "$(_gh_shown "$tag")" = "$tag" ] && return 0 ;;
  esac
  echo "  ERROR: $1 — $(_gh_quoted "$(_gh_shown "$tag")") is not one tag name (empty, a separator or double quote, a control, invisible or bidi character, or surrounding or repeated whitespace); refusing before any request" >&2
  return 2
)

# _gh_canon_id <digits> — the issue number without leading zeros ("09" -> "9"),
# so it is compared as the number it names. Textual, not $((10#…)): a long
# digit string must not wrap to a different number. Call it only on a number
# _gh_require_numeric_id has accepted.
_gh_canon_id() {
  local id="${1#"${1%%[!0]*}"}"
  printf '%s' "${id:-0}"
}

# _adapter_remove_tag <id> <tag> — remove one label from an issue (AB#989),
# leaving every other label. The label is matched ignoring ASCII case, as GitHub
# compares label names, and removed under its own spelling. GitHub caps an issue
# at 100 labels, so the one page read here is the whole set. Best-effort, like
# every write on this adapter: GitHub has no conditional write, so a label
# re-added between the read and the removal is removed.
# Exit: 0 removed, 1 skip (issue not found, or the label is not on it), 2 error.
_adapter_remove_tag() {
  _gh_require_numeric_id "${1-}" "remove_tag" || return 2
  if [ $# -lt 2 ]; then
    echo "  ERROR: remove_tag requires <id> <tag>" >&2
    return 2
  fi
  _gh_check_tag "remove_tag" "$2" || return 2
  _gh_check_config || return 2
  local num tag="$2"
  num="$(_gh_canon_id "$1")"

  if [ "$_GH_MODE" = "DRY-RUN" ]; then
    echo "  [DRY-RUN] Would remove label $(_gh_quoted "$tag") from #$num"
    return 0
  fi

  local f rc=0
  f="$(mktemp "${TMPDIR:-/tmp}/board-github.XXXXXX")" || { echo "  ERROR: remove_tag: cannot allocate temp file" >&2; return 2; }
  trap 'rm -f "${f:-}"; trap - RETURN' RETURN
  _gh_gql "$f" "read labels of #$num" \
    -f query='query($o:String!,$r:String!,$n:Int!){repository(owner:$o,name:$r){issue(number:$n){labels(first:100){nodes{name}}}}}' \
    -f o="$GITHUB_OWNER" -f r="$GITHUB_REPO" -F n="$num" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  # One verdict object, so no label name can be mistaken for a sentinel. A
  # missing issue is NOT_FOUND, which _gh_gql has already returned as 1; a
  # successful answer without an issue object in it ({}, "data": null, a null
  # repository or issue) is malformed — FAILED, never "not found".
  local verdict name
  if ! verdict="$(jq -c --arg t "$tag" '
      .data.repository.issue as $i
      | if ($i | type) == "object" and (($i.labels.nodes // []) | type) == "array"
        then {name: ([ $i.labels.nodes[]?.name | select(type == "string" and ascii_downcase == ($t | ascii_downcase)) ] | first // "")}
        else error("not an issue") end' "$f" 2>/dev/null)" || [ -z "$verdict" ]; then
    echo "  ERROR: remove_tag #$num — the answer is not an issue with a label list; refusing to write" >&2
    return 2
  fi
  name="$(printf '%s' "$verdict" | jq -r '.name')"
  if [ -z "$name" ]; then
    echo "  INFO: remove_tag #$num — label $(_gh_quoted "$tag") is not on the issue; nothing to remove" >&2
    return 1
  fi
  if gh issue edit "$num" --repo "$GITHUB_OWNER/$GITHUB_REPO" --remove-label "$name" >/dev/null 2>&1; then
    return 0
  fi
  echo "  ERROR: could not remove label $(_gh_quoted "$tag") from #$num (gh call failed)" >&2
  return 2
}

# _adapter_unlink_items <from_id> <to_id> <Parent|Related|Predecessor|Successor>
# — remove one link (AB#989). Parent (from is the parent of to) removes the
# native sub-issue relation, Predecessor and Successor the issue dependency that
# link_items makes. Related is UNSUPPORTED here (exit 2): link_items records it as a
# cross-reference comment, and there is no link to remove — the caller decides
# whether to proceed without it.
# Exit: 0 removed, 1 skip (no such link, or an issue not found), 2 error or
# UNSUPPORTED — the same code under this adapter's registered legacy-exit2
# deviation; only the "UNSUPPORTED:" line on stderr tells them apart.
_adapter_unlink_items() {
  _gh_require_numeric_id "${1-}" "unlink_items (from_id)" || return 2
  _gh_require_numeric_id "${2-}" "unlink_items (to_id)" || return 2
  if [ $# -lt 3 ]; then
    echo "  ERROR: unlink_items requires <from_id> <to_id> <link_type>" >&2
    return 2
  fi
  # Numbers without leading zeros: from is compared with the parent's number,
  # where "09" would never equal 9.
  local from to type="$3"
  from="$(_gh_canon_id "$1")"
  to="$(_gh_canon_id "$2")"
  # Both kinds hang off one issue that is read (#to), and name another (#from):
  # the sub-issue and its parent, or the later issue and one it is blocked by.
  # So Successor(a,b) is read as Predecessor(b,a). $sel selects the others.
  # $wrote is the mutation, $changed the issue its answer names.
  local sel other='id number repository{nameWithOwner}' mutation wrote changed what type_lc
  type_lc="$(_gh_lower "$type")"
  case "$type_lc" in
    parent.)
      type=Parent sel="parent{$other}" what="a sub-issue of" wrote=removeSubIssue changed="$from"
      mutation='mutation($p:ID!,$c:ID!){removeSubIssue(input:{issueId:$p,subIssueId:$c}){issue{number}}}' ;;
    predecessor.|successor.)
      type=Predecessor sel="blockedBy(first:100){totalCount nodes{$other}}" what="blocked by" wrote=removeBlockedBy
      mutation='mutation($p:ID!,$c:ID!){removeBlockedBy(input:{issueId:$c,blockingIssueId:$p}){issue{number}}}'
      if [ "$type_lc" = successor. ]; then local swap="$from"; from="$to"; to="$swap"; fi
      changed="$to" ;;
    related.)
      echo "  UNSUPPORTED: unlink_items Related is not supported on the github adapter — a Related link there is a cross-reference comment, not a relation that can be removed" >&2
      return 2 ;;
    *)
      echo "  ERROR: unlink_items — unknown link type $(_gh_quoted "$(_gh_shown "$type")") (Parent|Related|Predecessor|Successor)" >&2
      return 2 ;;
  esac
  _gh_check_config || return 2

  if [ "$_GH_MODE" = "DRY-RUN" ]; then
    if [ "$type" = Parent ]; then
      echo "  [DRY-RUN] Would remove sub-issue #$to from #$from (Parent)"
    else
      echo "  [DRY-RUN] Would remove the order link: #$from lands before #$to (Predecessor)"
    fi
    return 0
  fi

  # The link exists when #from in #to's own repository is #to's parent, or is one
  # of the issues #to is blocked by. (Its own: board.env can hold a name from
  # before a rename.)
  local f rc=0
  f="$(mktemp "${TMPDIR:-/tmp}/board-github.XXXXXX")" || { echo "  ERROR: unlink_items: cannot allocate temp file" >&2; return 2; }
  trap 'rm -f "${f:-}"; trap - RETURN' RETURN
  _gh_gql "$f" "read the $type link of #$to" \
    -f query='query($o:String!,$r:String!,$n:Int!){repository(owner:$o,name:$r){issue(number:$n){id repository{nameWithOwner} '"$sel"'}}}' \
    -f o="$GITHUB_OWNER" -f r="$GITHUB_REPO" -F n="$to" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  # One verdict object: an empty or malformed answer is FAILED, never "no link".
  # A missing issue is NOT_FOUND, which _gh_gql has already returned as 1; a
  # successful answer without an issue object in it ({}, "data": null, a null
  # repository or issue, no list of blocking issues) is malformed — FAILED too.
  # The number is compared as a number. A link found in a list that is not whole
  # is there; one not found in it may be what is missing.
  local verdict
  if ! verdict="$(jq -cs --arg p "$from" --arg k "$type" "$_GH_JQ_ANSWER"'
      one | .data.repository.issue as $i | ($i | node_id) as $c
      | ($i.repository.nameWithOwner | ascii_downcase) as $here
      | [ (if $k == "Parent" then $i.parent else ($i.blockedBy | listed | .nodes[]) end)
          | select(type == "object"
             and (.number | type) == "number"
             and .number == ($p | tonumber)
             and (.id | type) == "string"
             and ((.repository.nameWithOwner // "") | ascii_downcase) == $here) ]
      | if length > 0 then {linked: true, p: .[0].id, c: $c}
        else {linked: false, whole: ($k == "Parent" or (try ($i.blockedBy | whole | true) catch false))} end' "$f" 2>/dev/null)"; then
    echo "  ERROR: unlink_items #$from -> #$to — the answer is not an issue with its $type links; refusing to write" >&2
    return 2
  fi
  if [ "$(printf '%s' "$verdict" | jq -r '.linked')" != "true" ]; then
    if [ "$(printf '%s' "$verdict" | jq -r '.whole')" != "true" ]; then
      echo "  ERROR: unlink_items — #$from is not among the issues that GitHub shows, but not every issue that comes before #$to is shown; nothing removed" >&2
      return 2
    fi
    echo "  INFO: unlink_items — #$to is not $what #$from; nothing to remove" >&2
    return 1
  fi
  local pnode cnode
  pnode="$(printf '%s' "$verdict" | jq -r '.p')"
  cnode="$(printf '%s' "$verdict" | jq -r '.c')"
  # The mutation's answer reuses $f (the read is consumed), so the one RETURN
  # trap above covers every temp file this function makes.
  _gh_write "$f" "unlink_items #$from -> #$to ($type)" ".data.$wrote.issue.number" "$changed" \
    -f query="$mutation" -f p="$pnode" -f c="$cnode" || return $?
}
