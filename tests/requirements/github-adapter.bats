#!/usr/bin/env bats
# @verifies REQ-324
# GitHub adapter — implements the board-port operations against Issues + Projects v2.
# Hermetic: BOARD_DRY_RUN=1 forces dry-run, so no network/gh calls are made.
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
  tmp="$(mktemp)"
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
