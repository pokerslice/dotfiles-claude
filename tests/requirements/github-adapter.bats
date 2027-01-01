#!/usr/bin/env bats
# GitHub adapter — implements the board-port operations against Issues + Projects v2.
# Hermetic: BOARD_DRY_RUN=1 forces dry-run, so no network/gh calls are made.
bats_require_minimum_version 1.5.0   # `run --separate-stderr` (AB#643 tests)
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

setup() {
  export BOARD_PLATFORM=github
  export GITHUB_OWNER=pokerslice
  export GITHUB_REPO=turrar
  export GITHUB_PROJECT_NUMBER=1
  export GITHUB_PROJECT_ID=PVT_dummy
  export GH_FIELD_STATE_ID=PVTSSF_dummy
  export GH_FIELD_PRIORITY_ID=PVTF_dummyP
  export GH_FIELD_SATISFIES_ID=PVTF_dummyS
  export GH_FIELD_VERIFICATION_ID=PVTF_dummyV
  export BOARD_DRY_RUN=1
  # shellcheck source=/dev/null
  source "${REPO_ROOT}/scripts/boards/github.sh"
}

@test "github: all nine adapter functions exist" {
  for fn in _adapter_create_item _adapter_update_item _adapter_link_items \
            _adapter_query_ready _adapter_claim_item _adapter_query_stale_claims \
            _adapter_query _adapter_get_item _adapter_get_relations; do
    declare -F "$fn" >/dev/null || { echo "missing $fn"; return 1; }
  done
}

@test "github: process profile resolves to GitHub names (Story / Approved)" {
  [ "$WIT_STORY" = "Story" ]
  [ "$STATE_STORY_READY" = "New" ]
  [ "$STATE_REQ_APPROVED" = "Approved" ]
  [ "$READY_TAG" = "agent-ready" ]
}

@test "github: DRY-RUN create_item logs intent and exits 0" {
  run _adapter_create_item Story "Test Title" --field Priority=2 --label agent-ready --parent 99
  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN' <<<"$output"
  grep -qE 'Test Title' <<<"$output"
  grep -qE 'Parent.*99' <<<"$output"
}

@test "github: DRY-RUN update_item logs state + field and exits 0" {
  run _adapter_update_item 5 --state InDevelopment --field Priority=1
  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN.*update.*5' <<<"$output"
  grep -qE 'InDevelopment' <<<"$output"
}

@test "github: DRY-RUN link_items satisfies exits 0" {
  run _adapter_link_items 5 9 Satisfies
  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN.*link.*5.*9.*Satisfies' <<<"$output"
}

@test "github: DRY-RUN claim_item logs intent and exits 0" {
  run _adapter_claim_item 5 alice
  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN.*claim.*5.*alice' <<<"$output"
}

@test "github: query (raw WIQL) is UNSUPPORTED — exits 2 and names the limitation, never a lying empty success" {
  run _adapter_query "SELECT [System.Id] FROM WorkItems"
  [ "$status" -eq 2 ]
  grep -qE 'UNSUPPORTED' <<<"$output"
  grep -qiE 'WIQL' <<<"$output"
  # A caller must not be able to mistake this for a successful empty result.
  [[ "$output" != *'"workItems": []'* ]]
}

@test "github: _gh_check_config fails (exit 2) when GITHUB_PROJECT_ID is unset" {
  unset GITHUB_PROJECT_ID
  run _gh_check_config
  [ "$status" -eq 2 ]
}

@test "github: port.sh dispatches query_ready to the github adapter" {
  cd "$REPO_ROOT" || exit 1
  tmp="$(mktemp "${TMPDIR:-/tmp}/github-adapter.XXXXXX")"
  cat >"$tmp" <<EOF
BOARD_PLATFORM=github
GITHUB_OWNER=pokerslice
GITHUB_REPO=turrar
GITHUB_PROJECT_ID=PVT_dummy
EOF
  run bash -c "export BOARD_CONFIG='$tmp' BOARD_DRY_RUN=1; source scripts/boards/port.sh; query_ready"
  rm -f "$tmp"
  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN.*query ready' <<<"$output"
  grep -qE 'agent-ready' <<<"$output"
}

# -----------------------------------------------------------------------------
# AB#536 — create_item/update_item must not abort under bash <4.4 + `set -u`
# (e.g. bash 3.2, which macOS ships as /bin/bash) when no --field/--label is
# given. `"${fields[@]}"`/`"${labels[@]}"` on a declared-but-empty array is a
# fatal "unbound variable" pre-4.4 (fixed in bash 4.4); mirrors the AB#528 fix
# for the identical crash in azuredevops.sh (see board-port-adapter-defects.bats).
#
# github.sh formerly also used an associative array (`declare -gA _GH_STATE_OPT`)
# and a `${type,,}` case-modification expansion, both bash-4+, so real macOS
# /bin/bash (3.2) could not even *source* the adapter. AB#622 replaced both with
# 3.2-safe constructs (a TAB-delimited scalar map + a tr-based lowercase), so
# these tests now RUN on stock /bin/bash instead of skipping — the un-skip is
# itself the AB#622 evidence (revert the fix and github.sh fails to source under
# 3.2 again). See home/skills/drain/references/handoff.md.
# -----------------------------------------------------------------------------

@test "github: create_item with no --field/--label does not abort with 'unbound variable' under bash 3.2" {
  [ -x /bin/bash ] || skip "no /bin/bash on this platform"

  cd "$REPO_ROOT" || exit 1
  run /bin/bash -c '
    export GITHUB_OWNER=pokerslice GITHUB_REPO=turrar GITHUB_PROJECT_ID=PVT_dummy       GH_FIELD_STATE_ID=PVTSSF_dummy GH_FIELD_PRIORITY_ID=PVTF_dummyP       GH_FIELD_SATISFIES_ID=PVTF_dummyS GH_FIELD_VERIFICATION_ID=PVTF_dummyV       BOARD_DRY_RUN=1
    source scripts/boards/github.sh
    _adapter_create_item Story "Test Title"
  '

  [ "$status" -eq 0 ]
  ! grep -qi 'unbound variable' <<<"$output"
  grep -qE 'DRY-RUN' <<<"$output"
}

@test "github: update_item with no --field does not abort with 'unbound variable' under bash 3.2" {
  [ -x /bin/bash ] || skip "no /bin/bash on this platform"

  cd "$REPO_ROOT" || exit 1
  run /bin/bash -c '
    export GITHUB_OWNER=pokerslice GITHUB_REPO=turrar GITHUB_PROJECT_ID=PVT_dummy       GH_FIELD_STATE_ID=PVTSSF_dummy GH_FIELD_PRIORITY_ID=PVTF_dummyP       GH_FIELD_SATISFIES_ID=PVTF_dummyS GH_FIELD_VERIFICATION_ID=PVTF_dummyV       BOARD_DRY_RUN=1
    source scripts/boards/github.sh
    _adapter_update_item 5 --state InDevelopment
  '

  [ "$status" -eq 0 ]
  ! grep -qi 'unbound variable' <<<"$output"
  grep -qE 'DRY-RUN' <<<"$output"
}

@test "github AB622: github.sh uses no bash-4-only case-modification (\${x,,}/\${x^^}), so it runs on bash 3.2" {
  # ${var,,}/${var^^}/${var,}/${var^} are bash 4+; on stock macOS /bin/bash (3.2)
  # they are a runtime 'bad substitution'. The link_items path that used ${type,,}
  # needs a live board to exercise, so guard it statically: a regression reappears
  # here even without a real GitHub project. Reverting AB#622 reddens this.
  # Leading class also allows digits/@/* so a case-mod on a positional or special
  # parameter (${1,,}, ${@,,}) is caught too, not only on named variables.
  run grep -nE '\$\{[A-Za-z0-9_@*][A-Za-z0-9_]*(,,|\^\^|,|\^)' "$REPO_ROOT/scripts/boards/github.sh"
  echo "offending lines: $output"
  [ -z "$output" ]
}

@test "github AB628: get_comments distinguishes not-found (1) from other gh failures (2)" {
  # A stubbed gh: `auth status` succeeds (LIVE mode); `issue view` fails with a
  # controlled stderr. get_comments must map a not-found stderr to DECLINED (1) and
  # ANY other failure (auth/rate-limit/5xx/network) to error (2) — collapsing them to
  # skip would read as "no comments" and hide a real outage (AB#628 review blocker).
  local stub="$BATS_TEST_TMPDIR/bin"; mkdir -p "$stub"
  cat >"$stub/gh" <<'STUB'
#!/usr/bin/env bash
[ "$1 $2" = "auth status" ] && exit 0
if [ "$1" = "issue" ] && [ "$2" = "view" ]; then printf '%s\n' "$GH_STUB_ERR" >&2; exit 1; fi
exit 0
STUB
  chmod +x "$stub/gh"
  cd "$REPO_ROOT" || exit 1
  local cfg='export GITHUB_OWNER=o GITHUB_REPO=r GITHUB_PROJECT_ID=PVT_x GH_FIELD_STATE_ID=s GH_FIELD_PRIORITY_ID=p GH_FIELD_SATISFIES_ID=sa GH_FIELD_VERIFICATION_ID=v; source scripts/boards/github.sh'

  run env -u BOARD_DRY_RUN PATH="$stub:$PATH" GH_STUB_ERR="could not resolve to an Issue with the number of 123" bash -c "$cfg; _adapter_get_comments 123"
  echo "not-found: status=$status output=$output"
  [ "$status" -eq 1 ]

  run env -u BOARD_DRY_RUN PATH="$stub:$PATH" GH_STUB_ERR="HTTP 502: Bad Gateway (rate limit / server error)" bash -c "$cfg; _adapter_get_comments 123"
  echo "other-failure: status=$status output=$output"
  [ "$status" -eq 2 ]
}

# -----------------------------------------------------------------------------
# AB#643 — a READ never gates on BOARD_DRY_RUN. BOARD_DRY_RUN=1 forces announced
# no-WRITE mode even when real credentials are present; a read needs no write
# authority, so it must return the board's real answer (the earlier behaviour
# returned a stub/empty and so lied about the board). Where a read genuinely cannot
# be performed (no usable identity) it is an honest error, never an empty success.
# The gh transport is stubbed — nothing here touches a real board.
# -----------------------------------------------------------------------------

_ab643_cfg='export GITHUB_OWNER=o GITHUB_REPO=r GITHUB_PROJECT_ID=PVT_x GH_FIELD_STATE_ID=s GH_FIELD_PRIORITY_ID=p GH_FIELD_SATISFIES_ID=sa GH_FIELD_VERIFICATION_ID=v; source scripts/boards/github.sh'

# _ab643_gh_stub <auth-rc> — a gh that logs every call to $BATS_TEST_TMPDIR/gh.log,
# answers `auth status` with <auth-rc>, and answers the read shapes with canned JSON.
# Prints the stub dir.
_ab643_gh_stub() {
  local auth_rc="$1"
  local stub="$BATS_TEST_TMPDIR/bin"; mkdir -p "$stub"
  : >"$BATS_TEST_TMPDIR/gh.log"
  cat >"$stub/gh" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$BATS_TEST_TMPDIR/gh.log"
if [ "\$1 \$2" = "auth status" ]; then exit $auth_rc; fi
if [ "\$1 \$2" = "issue view" ]; then
  echo '{"comments":[{"body":"real board comment","author":{"login":"alice"},"createdAt":"2026-01-01T00:00:00Z"}]}'
  exit 0
fi
if [ "\$1 \$2" = "api graphql" ]; then
  case "\$*" in
    *subIssues*)
      echo '{"data":{"repository":{"issue":{"repository":{"nameWithOwner":"o/r"},"blockedBy":{"totalCount":0,"nodes":[]},"blocking":{"totalCount":0,"nodes":[]},"parent":{"number":7,"repository":{"nameWithOwner":"o/r"}},"subIssues":{"nodes":[{"number":11,"repository":{"nameWithOwner":"o/r"}}]},"projectItems":{"nodes":[{"project":{"id":"PVT_x"},"sa":{"text":"#42"}}]}}}}}' ;;
    *)
      echo '{"data":{"repository":{"issue":{"number":123,"title":"real title","body":"b","state":"OPEN","issueType":{"name":"Story"},"labels":{"nodes":[]},"assignees":{"nodes":[]},"projectItems":{"nodes":[{"project":{"id":"PVT_x"},"st":{"name":"New"},"pr":{"number":3},"sa":{"text":null}}]}}}}}' ;;
  esac
  exit 0
fi
exit 0
STUB
  chmod +x "$stub/gh"
  echo "$stub"
}

@test "github AB643: reads (get_item/get_relations/get_comments) return the board's real answer under BOARD_DRY_RUN=1 when credentials are present" {
  local stub; stub="$(_ab643_gh_stub 0)"
  cd "$REPO_ROOT" || exit 1

  run env PATH="$stub:$PATH" BOARD_DRY_RUN=1 bash -c "$_ab643_cfg; _adapter_get_item 123"
  echo "get_item: status=$status output=$output"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.title' <<<"$output")" = "real title" ]
  [ "$(jq -r '.fields.State' <<<"$output")" = "New" ]

  run env PATH="$stub:$PATH" BOARD_DRY_RUN=1 bash -c "$_ab643_cfg; _adapter_get_relations 123"
  echo "get_relations: status=$status output=$output"
  [ "$status" -eq 0 ]
  [ "$(jq -r '[.[] | select(.type=="Parent") | .number] | first' <<<"$output")" = "7" ]
  [ "$(jq -r '[.[] | select(.type=="Child") | .number] | first' <<<"$output")" = "11" ]
  [ "$(jq -r '[.[] | select(.type=="Satisfies") | .number] | first' <<<"$output")" = "42" ]

  run env PATH="$stub:$PATH" BOARD_DRY_RUN=1 bash -c "$_ab643_cfg; _adapter_get_comments 123"
  echo "get_comments: status=$status output=$output"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.[0].text' <<<"$output")" = "real board comment" ]
}

@test "github AB643: BOARD_DRY_RUN=1 still gates WRITES (no gh mutation is issued) even though reads are live" {
  local stub; stub="$(_ab643_gh_stub 0)"
  cd "$REPO_ROOT" || exit 1

  run env PATH="$stub:$PATH" BOARD_DRY_RUN=1 bash -c "$_ab643_cfg; _adapter_add_comment 123 hello; _adapter_update_item 123 --state Done; _adapter_create_item Story T"
  echo "writes: status=$status output=$output"
  [ "$status" -eq 0 ]
  [ "$(grep -c 'DRY-RUN' <<<"$output")" -eq 3 ]
  # No write call reached gh (issue comment / issue create / api mutation).
  ! grep -qE '^(issue |api )' "$BATS_TEST_TMPDIR/gh.log"
}

@test "github AB643: a read that cannot be performed (gh unauthenticated) is an honest error, never an empty success" {
  local stub; stub="$(_ab643_gh_stub 1)"
  cd "$REPO_ROOT" || exit 1
  local op dry
  for op in "_adapter_get_item 123" "_adapter_get_relations 123" "_adapter_get_comments 123"; do
    # With and without BOARD_DRY_RUN: the failure must not depend on the flag.
    for dry in 1 ""; do
      run --separate-stderr env PATH="$stub:$PATH" BOARD_DRY_RUN="$dry" bash -c "$_ab643_cfg; $op"
      echo "$op (BOARD_DRY_RUN='$dry'): status=$status stdout=[$output] stderr=[$stderr]"
      [ "$status" -eq 2 ]          # FAILED (legacy-exit2 adapter), not DECLINED (1) or success
      [ -z "$output" ]             # no stub / empty document on stdout
      grep -qiE 'cannot read' <<<"$stderr"
    done
  done
  # No read was attempted against the board.
  ! grep -qE '^(issue |api )' "$BATS_TEST_TMPDIR/gh.log"
}

@test "github AB643: an unflagged read probes gh auth exactly once (no redundant second probe)" {
  cd "$REPO_ROOT" || exit 1
  local stub op rc
  for rc in 0 1; do
    stub="$(_ab643_gh_stub "$rc")"      # rc=0: usable session; rc=1: probe fails
    for op in "_adapter_get_item 123" "_adapter_get_relations 123" "_adapter_get_comments 123"; do
      : >"$BATS_TEST_TMPDIR/gh.log"
      run env -u BOARD_DRY_RUN PATH="$stub:$PATH" bash -c "$_ab643_cfg; $op"
      echo "$op (auth rc=$rc): status=$status probes=$(grep -c '^auth status' "$BATS_TEST_TMPDIR/gh.log")"
      [ "$(grep -c '^auth status' "$BATS_TEST_TMPDIR/gh.log")" -eq 1 ]
    done
  done
  # A flagged read (BOARD_DRY_RUN=1 skips _gh_resolve_auth's probe) still probes once.
  stub="$(_ab643_gh_stub 0)"
  : >"$BATS_TEST_TMPDIR/gh.log"
  run env PATH="$stub:$PATH" BOARD_DRY_RUN=1 bash -c "$_ab643_cfg; _adapter_get_item 123"
  [ "$status" -eq 0 ]
  [ "$(grep -c '^auth status' "$BATS_TEST_TMPDIR/gh.log")" -eq 1 ]
}

@test "github AB643: a non-numeric id is FAILED (exit 2) before any gh call, never passed to gh" {
  # `gh api -F n=@/etc/hosts` makes gh read a FILE; a leading `-` can become a flag.
  local stub; stub="$(_ab643_gh_stub 0)"
  cd "$REPO_ROOT" || exit 1
  local op id
  for op in _adapter_get_item _adapter_get_relations _adapter_get_comments; do
    for id in '@/etc/hosts' '-x' '' '12 34' '12abc' $'12\nabc' '../1'; do
      : >"$BATS_TEST_TMPDIR/gh.log"
      run --separate-stderr env PATH="$stub:$PATH" BOARD_DRY_RUN=1 bash -c "$_ab643_cfg; $op \"\$1\"" _ "$id"
      echo "$op id=[$id]: status=$status stdout=[$output] stderr=[$stderr]"
      [ "$status" -eq 2 ]
      [ -z "$output" ]
      grep -q 'plain integer' <<<"$stderr"
      # No gh invocation at all — not even the auth probe.
      [ ! -s "$BATS_TEST_TMPDIR/gh.log" ]
    done
  done
}

# -----------------------------------------------------------------------------
# AB#859 — get_item answers `state_changed`: when the item entered its current
# state. On this board the state is the Project v2 "Delivery State" field, so it
# is the time that field value was last set (its updatedAt), and null where the
# item has no state value or GitHub answers no such time. The time is untrusted
# transport data: only a strict ISO-8601 UTC timestamp is passed on, anything
# else is null. The gh transport is stubbed — nothing here touches a real board.
# -----------------------------------------------------------------------------

# _ab859_gh_stub — a gh whose get_item answer carries the Delivery State value
# $GH_STUB_ST (JSON, or null), with its updatedAt only when the query selects it
# INSIDE the `st:` Delivery State single-select fragment (as GraphQL does: an
# unselected field is never answered), so moving updatedAt to another fragment,
# or dropping it there, answers no date. Prints the stub dir.
_ab859_gh_stub() {
  local stub="$BATS_TEST_TMPDIR/bin"; mkdir -p "$stub"
  cat >"$stub/gh" <<'STUB'
#!/usr/bin/env bash
if [ "$1 $2" = "auth status" ]; then exit 0; fi
if [ "$1 $2" = "api graphql" ]; then
  q=""
  for a in "$@"; do case "$a" in query=*) q="${a#query=}" ;; esac; done
  sel=false
  if printf '%s' "$q" | tr '\n\t' '  ' | grep -qE 'st:[[:space:]]*fieldValueByName\(name:[[:space:]]*"Delivery State"\)[[:space:]]*\{[[:space:]]*\.\.\.[[:space:]]*on[[:space:]]+ProjectV2ItemFieldSingleSelectValue[[:space:]]*\{([^{}]*[^{}A-Za-z0-9_])?updatedAt([^{}A-Za-z0-9_][^{}]*)?\}'; then
    sel=true
  fi
  jq -cn --argjson st "$GH_STUB_ST" --argjson sel "$sel" '
    {data: {repository: {issue: {number: 123, title: "t", body: "b", state: "OPEN", issueType: {name: "Story"},
      labels: {nodes: []}, assignees: {nodes: []},
      projectItems: {nodes: [{project: {id: "PVT_x"},
        st: (if $st == null or $sel then $st else ($st | del(.updatedAt)) end),
        pr: null, sa: null}]}}}}}'
  exit 0
fi
exit 0
STUB
  chmod +x "$stub/gh"
  echo "$stub"
}

@test "AB859: get_item answers state_changed, the time its Delivery State value was last set" {
  local stub; stub="$(_ab859_gh_stub)"
  cd "$REPO_ROOT" || exit 1
  run env PATH="$stub:$PATH" GH_STUB_ST='{"name":"Deployed","updatedAt":"2026-07-01T09:00:00Z"}' \
    bash -c "$_ab643_cfg; _adapter_get_item 123"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.fields.State' <<<"$output")" = "Deployed" ]
  [ "$(jq -r '.state_changed' <<<"$output")" = "2026-07-01T09:00:00Z" ]
  # A fractional second is still the strict shape; the collector cuts it.
  run env PATH="$stub:$PATH" GH_STUB_ST='{"name":"Released","updatedAt":"2026-07-01T09:00:00.125Z"}' \
    bash -c "$_ab643_cfg; _adapter_get_item 123"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.state_changed' <<<"$output")" = "2026-07-01T09:00:00.125Z" ]
}

@test "AB859: get_item answers state_changed null when the item has no state value or no usable time" {
  local stub st; stub="$(_ab859_gh_stub)"
  cd "$REPO_ROOT" || exit 1
  for st in 'null' '{"name":"Deployed"}' '{"name":"Deployed","updatedAt":null}' \
            '{"updatedAt":"2026-07-01T09:00:00Z"}' \
            '{"name":"Deployed","updatedAt":""}' \
            '{"name":"Deployed","updatedAt":"yesterday"}' \
            '{"name":"Deployed","updatedAt":"2026-07-01 09:00:00Z"}' \
            '{"name":"Deployed","updatedAt":"2026-07-01T09:00:00+02:00"}' \
            '{"name":"Deployed","updatedAt":"2026-07-01T09:00Z"}' \
            '{"name":"Deployed","updatedAt":"2026-07-01T09:00:00Z\n<script>"}' \
            '{"name":"Deployed","updatedAt":" 2026-07-01T09:00:00Z"}' \
            '{"name":"Deployed","updatedAt":1751360400}' \
            '{"name":"Deployed","updatedAt":["2026-07-01T09:00:00Z"]}'; do
    run env PATH="$stub:$PATH" GH_STUB_ST="$st" bash -c "$_ab643_cfg; _adapter_get_item 123"
    echo "st=$st: status=$status output=$output"
    [ "$status" -eq 0 ]
    # Present and null: the board was read and gives no date, not a missing key.
    jq -e 'has("state_changed") and .state_changed == null' <<<"$output"
  done
}

# -----------------------------------------------------------------------------
# AB#859 — one GitHub Project can hold issues from several repositories, but a
# work-item id is an issue number in GITHUB_REPO. The project-item read keeps
# only this repository's issues (owner/name compared case-insensitively, as
# GitHub does), so another repository's number never reaches get_item,
# get_relations, get_comments, a claim or a page; get_relations likewise answers
# only this repository's parent, sub-issues and Satisfies references.
# -----------------------------------------------------------------------------

# _ab859_multirepo_stub — a gh serving a Project that holds issues of o/r (named
# "O/R" by the Project, to prove the case-insensitive match), of other
# repositories, and a non-Issue item; and an issue whose parent, sub-issues and
# Satisfies text cross repositories. The repository is answered only when the
# query selects it. Prints the stub dir.
_ab859_multirepo_stub() {
  local stub="$BATS_TEST_TMPDIR/bin"; mkdir -p "$stub"
  cat >"$stub/gh" <<'STUB'
#!/usr/bin/env bash
if [ "$1 $2" = "auth status" ]; then exit 0; fi
[ "$1 $2" = "api graphql" ] || exit 0
q=""
for a in "$@"; do case "$a" in query=*) q="${a#query=}" ;; esac; done
case "$q" in *nameWithOwner*) sel=true ;; *) sel=false ;; esac
case "$q" in
  *"items(first:100"*)
    jq -cn --argjson sel "$sel" '
      def node($n; $repo; $state; $labels):
        {updatedAt: "2020-01-01T00:00:00Z", state: {name: $state}, prio: null,
         content: ({number: $n, title: "t\($n)", issueType: {name: "Story"}, labels: {nodes: [$labels[] | {name: .}]}}
                   + if $sel then {repository: {nameWithOwner: $repo}} else {} end)};
      {data: {node: {items: {pageInfo: {hasNextPage: false, endCursor: null}, nodes: [
        node(5; "O/R"; "New"; ["agent-ready"]),
        node(6; "o/other"; "New"; ["agent-ready"]),
        node(7; "o/r2"; "New"; ["agent-ready"]),
        node(8; "oo/r"; "New"; ["agent-ready"]),
        node(9; "o/r"; "InDevelopment"; []),
        node(10; "o/other"; "InDevelopment"; []),
        {updatedAt: "2020-01-01T00:00:00Z", state: {name: "InDevelopment"}, prio: null, content: {}}
      ]}}}}' ;;
  *subIssues*)
    jq -cn --argjson sel "$sel" '
      def r($repo): if $sel then {repository: {nameWithOwner: $repo}} else {} end;
      {totalCount: 0, nodes: []} as $none
      | {data: {repository: {issue: (r("o/r") + {blockedBy: $none, blocking: $none, parent: ({number: 7} + r("o/other")),
        subIssues: {nodes: [({number: 11} + r("O/r")), ({number: 12} + r("o/other")), {number: 13}]},
        projectItems: {nodes: [{project: {id: "PVT_x"}, sa: {text: "#42 o/other#43 O/R#44 oo/r#45"}}]}})}}}' ;;
esac
exit 0
STUB
  chmod +x "$stub/gh"
  echo "$stub"
}

@test "AB859: list_items, query_ready and query_stale_claims answer only this repository's issues from a Project that holds several" {
  local stub; stub="$(_ab859_multirepo_stub)"
  cd "$REPO_ROOT" || exit 1
  run --separate-stderr env -u BOARD_DRY_RUN PATH="$stub:$PATH" bash -c "$_ab643_cfg; _adapter_list_items Story"
  echo "list_items: status=$status output=$output stderr=$stderr"
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.[].id]' <<<"$output")" = "[5,9]" ]
  run --separate-stderr env -u BOARD_DRY_RUN PATH="$stub:$PATH" bash -c "$_ab643_cfg; _adapter_query_ready"
  echo "query_ready: status=$status output=$output stderr=$stderr"
  [ "$status" -eq 0 ]
  [ "$output" = "5" ]
  run --separate-stderr env -u BOARD_DRY_RUN PATH="$stub:$PATH" bash -c "$_ab643_cfg; _adapter_query_stale_claims 60"
  echo "query_stale_claims: status=$status output=$output stderr=$stderr"
  [ "$status" -eq 0 ]
  [ "$output" = "9" ]
}

@test "AB859: get_relations answers only this repository's parent, sub-issues and Satisfies references" {
  local stub; stub="$(_ab859_multirepo_stub)"
  cd "$REPO_ROOT" || exit 1
  run --separate-stderr env -u BOARD_DRY_RUN PATH="$stub:$PATH" bash -c "$_ab643_cfg; _adapter_get_relations 1"
  echo "get_relations: status=$status output=$output stderr=$stderr"
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.[] | select(.type == "Parent")]' <<<"$output")" = "[]" ]
  [ "$(jq -c '[.[] | select(.type == "Child") | .number]' <<<"$output")" = "[11]" ]
  [ "$(jq -c '[.[] | select(.type == "Satisfies") | .number]' <<<"$output")" = "[42,44]" ]
}
