#!/usr/bin/env bats
# @verifies REQ-509
# Regression coverage for the board-port AzDO adapter defects found during v2
# refinement (Story 517): (a) unencoded WIT in create_item's URL + silent curl
# failure, (b) JSON payloads built by naive string concatenation, (c) no
# add_comment operation in the port, (d) claim_item's AssignedTo identity
# validation surfacing as an unhelpful generic error, (e) port.sh's stale
# update_item usage doc, (f) port.sh's confusing failure under a non-bash shell,
# (g) query_stale_claims' date-only WIQL literal rejected by AzDO without
# timePrecision=true (AB#525), (h) create_item/update_item aborting with
# 'fields[@]: unbound variable' under bash 3.2 + set -u when no --field is
# given (AB#528).
#
# Hermetic: curl/az are stubbed on PATH; no live network calls.
#
# (i) PAT-mode runs now print a REQ-524 fallback NOTICE on stderr (AB#527);
#     `run --separate-stderr` (bats >= 1.5) keeps that out of $output for the
#     tests that assert an exact stdout value. Defensive use — on a test that
#     doesn't strictly need it — is also fine; it costs nothing and guards
#     against a future assertion tightening into one that would.
#
# (j) AB#518 — the AB#517 curl-exit-capture pattern (declare-then-assign with
#     `|| curl_rc=$?`, so a curl-level failure under `set -e` is a diagnosed
#     error, never a silent bare exit) extended to the sites AB#517 missed:
#     http_get, http_patch, _adapter_query_ready, _adapter_query_stale_claims,
#     _adapter_delete_item, _adapter_query. Also: a shared http_post wrapper
#     (DRYs the add_comment POST boilerplate and is reused by the three POST
#     query/comment sites above), a dead `local IFS` removed from
#     _azdo_join_ops, and a guard against double-encoding the WIT type in
#     create_item's @uri-encoded URL.
bats_require_minimum_version 1.5.0

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

setup() {
  cd "$REPO_ROOT" || exit 1

  # Config for direct _adapter_* function tests (source azuredevops.sh below).
  export AZDO_ORG=dummy-org
  export AZDO_PROJECT=DummyProject
  export AZDO_COMPONENT=dummy
  export AZDO_COMPONENT_ID=1
  export BOARD_PLATFORM=azuredevops
  export AZDO_DISABLE_AAD=1
  unset AZURE_DEVOPS_EXT_PAT
  unset RUNNER_ID CLAUDE_SESSION_ID

  # shellcheck source=/dev/null
  source "${REPO_ROOT}/scripts/boards/azuredevops.sh"

  # board.env fixtures for full port.sh dispatch tests.
  AZ_CFG="$(mktemp "${TMPDIR:-/tmp}/board-port-adapter-defects-az-cfg.XXXXXX")"
  cat >"$AZ_CFG" <<EOF
BOARD_PLATFORM=azuredevops
AZDO_ORG=dummy-org
AZDO_PROJECT=DummyProject
AZDO_COMPONENT=dummy
AZDO_COMPONENT_ID=1
EOF

  GH_CFG="$(mktemp "${TMPDIR:-/tmp}/board-port-adapter-defects-gh-cfg.XXXXXX")"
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
}

teardown() {
  rm -f "${AZ_CFG:-}" "${GH_CFG:-}"
}

# -----------------------------------------------------------------------------
# (a) create_item URL-encodes the work-item type; curl failures are diagnosed,
#     never a silent bare exit.
# -----------------------------------------------------------------------------

@test "REQ-509: (a) create_item with a spaced work-item type never puts a literal space in the request URL" {
  local stubdir; stubdir="$(mktemp -d "${TMPDIR:-/tmp}/board-port-adapter-defects-stubdir.XXXXXX")"
  local url_file; url_file="$(mktemp "${TMPDIR:-/tmp}/board-port-adapter-defects-url-file.XXXXXX")"

  cat >"$stubdir/curl" <<SH
#!/bin/bash
printf '%s' "\${@: -1}" > "$url_file"
out=""; prev=""
for a in "\$@"; do [ "\$prev" = "-o" ] && out="\$a"; prev="\$a"; done
[ -n "\$out" ] && echo '{"id": 321}' > "\$out"
printf '%s' "201"
SH
  chmod +x "$stubdir/curl"
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
exit 1
SH
  chmod +x "$stubdir/az"

  # --separate-stderr: PAT mode now prints the REQ-524 fallback NOTICE on
  # stderr, which `run` would otherwise merge into $output ahead of "321".
  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy \
    run --separate-stderr _adapter_create_item "Agent Enabled User Story" "Test Story"

  [ "$status" -eq 0 ]
  [ "$output" = "321" ]
  grep -qi 'NOTICE.*AZURE_DEVOPS_EXT_PAT.*rotation' <<<"$stderr"
  run grep -qF ' ' "$url_file"
  [ "$status" -ne 0 ]   # no literal space reached curl's URL argument
  run grep -qE '(%20|Agent%20Enabled)' "$url_file"
  [ "$status" -eq 0 ]   # the space was percent-encoded, not dropped

  rm -rf "$stubdir"; rm -f "$url_file"
}

@test "REQ-509: (a) create_item surfaces a curl-level failure as a stderr diagnostic, never a silent bare exit" {
  local stubdir; stubdir="$(mktemp -d "${TMPDIR:-/tmp}/board-port-adapter-defects-stubdir.XXXXXX")"

  # Simulate a curl-level failure (e.g. CURLE_URL_MALFORMAT): curl still
  # prints the -w placeholder but exits non-zero, as real curl does.
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
printf '%s' "000"
exit 3
SH
  chmod +x "$stubdir/curl"
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
exit 1
SH
  chmod +x "$stubdir/az"

  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy \
    run _adapter_create_item "Agent Enabled User Story" "Test Story"

  [ "$status" -eq 2 ]
  [ -n "$output" ]
  grep -qiE 'curl.*fail|error.*curl' <<<"$output"

  rm -rf "$stubdir"
}

# -----------------------------------------------------------------------------
# (b) JSON payloads are built with jq, not string concatenation — a description
#     with newlines/quotes must round-trip as valid JSON.
# -----------------------------------------------------------------------------

@test "REQ-509: (b) create_item produces a valid JSON payload for a description containing newlines and quotes" {
  local stubdir; stubdir="$(mktemp -d "${TMPDIR:-/tmp}/board-port-adapter-defects-stubdir.XXXXXX")"
  local payload_file; payload_file="$(mktemp "${TMPDIR:-/tmp}/board-port-adapter-defects-payload-file.XXXXXX")"

  cat >"$stubdir/curl" <<SH
#!/bin/bash
prev=""; body=""
for a in "\$@"; do
  [ "\$prev" = "-d" ] && body="\$a"
  prev="\$a"
done
printf '%s' "\$body" > "$payload_file"
out=""; prev=""
for a in "\$@"; do [ "\$prev" = "-o" ] && out="\$a"; prev="\$a"; done
[ -n "\$out" ] && echo '{"id": 42}' > "\$out"
printf '%s' "201"
SH
  chmod +x "$stubdir/curl"
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
exit 1
SH
  chmod +x "$stubdir/az"

  local desc
  desc=$'Line one with "quotes"\nLine two\ttabbed\nLine three'

  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy \
    run _adapter_create_item "Story" "Title" --description-html "$desc"

  [ "$status" -eq 0 ]

  run jq -e . "$payload_file"
  [ "$status" -eq 0 ]

  run jq -r '.[] | select(.path=="/fields/System.Description") | .value' "$payload_file"
  [ "$output" = "$desc" ]

  rm -rf "$stubdir"; rm -f "$payload_file"
}

@test "REQ-509: (b) update_item produces a valid JSON payload for a field value containing a newline" {
  local stubdir; stubdir="$(mktemp -d "${TMPDIR:-/tmp}/board-port-adapter-defects-stubdir.XXXXXX")"
  local payload_file; payload_file="$(mktemp "${TMPDIR:-/tmp}/board-port-adapter-defects-payload-file.XXXXXX")"

  cat >"$stubdir/curl" <<SH
#!/bin/bash
prev=""; body=""
for a in "\$@"; do
  [ "\$prev" = "-d" ] && body="\$a"
  prev="\$a"
done
printf '%s' "\$body" > "$payload_file"
out=""; prev=""
for a in "\$@"; do [ "\$prev" = "-o" ] && out="\$a"; prev="\$a"; done
[ -n "\$out" ] && echo '{}' > "\$out"
printf '%s' "200"
SH
  chmod +x "$stubdir/curl"
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
exit 1
SH
  chmod +x "$stubdir/az"

  local val
  val=$'multi\nline "value"'

  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy \
    run _adapter_update_item 123 --field "Custom.Notes=$val"

  [ "$status" -eq 0 ]
  run jq -e . "$payload_file"
  [ "$status" -eq 0 ]
  run jq -r '.[] | select(.path=="/fields/Custom.Notes") | .value' "$payload_file"
  [ "$output" = "$val" ]

  rm -rf "$stubdir"; rm -f "$payload_file"
}

# -----------------------------------------------------------------------------
# (c) add_comment — new port operation.
# -----------------------------------------------------------------------------

@test "REQ-509: (c) port.sh exposes add_comment and dispatches to the adapter" {
  run env BOARD_CONFIG="$AZ_CFG" AZDO_DISABLE_AAD=1 AZURE_DEVOPS_EXT_PAT= bash -c '
    source scripts/boards/port.sh
    declare -F add_comment >/dev/null && echo ADD_COMMENT_EXPOSED
  '
  [ "$status" -eq 0 ]
  grep -q 'ADD_COMMENT_EXPOSED' <<<"$output"
}

@test "REQ-509: (c) add_comment on an adapter that doesn't implement it returns 2 (not-implemented), never fakes success" {
  run env BOARD_CONFIG="$AZ_CFG" AZDO_DISABLE_AAD=1 AZURE_DEVOPS_EXT_PAT= bash -c '
    source scripts/boards/port.sh
    unset -f _adapter_add_comment
    add_comment 1 "hello"
  '
  [ "$status" -eq 2 ]
  grep -qi 'does not implement' <<<"$output"
}

@test "REQ-509: (c) azdo add_comment posts to the comments API with a jq-escaped text body" {
  local stubdir; stubdir="$(mktemp -d "${TMPDIR:-/tmp}/board-port-adapter-defects-stubdir.XXXXXX")"
  local payload_file; payload_file="$(mktemp "${TMPDIR:-/tmp}/board-port-adapter-defects-payload-file.XXXXXX")"
  local url_file; url_file="$(mktemp "${TMPDIR:-/tmp}/board-port-adapter-defects-url-file.XXXXXX")"

  cat >"$stubdir/curl" <<SH
#!/bin/bash
prev=""; body=""
for a in "\$@"; do
  [ "\$prev" = "-d" ] && body="\$a"
  prev="\$a"
done
printf '%s' "\$body" > "$payload_file"
printf '%s' "\${@: -1}" > "$url_file"
out=""; prev=""
for a in "\$@"; do [ "\$prev" = "-o" ] && out="\$a"; prev="\$a"; done
[ -n "\$out" ] && echo '{"id": 1}' > "\$out"
printf '%s' "200"
SH
  chmod +x "$stubdir/curl"
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
exit 1
SH
  chmod +x "$stubdir/az"

  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy \
    run _adapter_add_comment 517 'Deciding to supersede X in favor of Y with "quotes"'

  [ "$status" -eq 0 ]

  run grep -qE '/comments' "$url_file"
  [ "$status" -eq 0 ]
  run grep -qE 'api-version=7\.1-preview\.3' "$url_file"
  [ "$status" -eq 0 ]

  run jq -e . "$payload_file"
  [ "$status" -eq 0 ]
  run jq -r '.text' "$payload_file"
  [ "$output" = 'Deciding to supersede X in favor of Y with "quotes"' ]

  rm -rf "$stubdir"; rm -f "$payload_file" "$url_file"
}

@test "REQ-509: (c) github add_comment posts via gh issue comment (dry-run logs intent)" {
  run env BOARD_CONFIG="$GH_CFG" BOARD_DRY_RUN=1 bash -c \
    'source scripts/boards/port.sh; add_comment 42 "hello from the port"'
  [ "$status" -eq 0 ]
  grep -qiE 'DRY-RUN.*comment' <<<"$output"
}

@test "REQ-509: (c) docs/board-port.md documents the add_comment operation" {
  grep -qE '^### add_comment' docs/board-port.md
  grep -qE 'add_comment <id> <text>' docs/board-port.md
}

# -----------------------------------------------------------------------------
# (d) claim_item's owner is identity-validated by AzDO; a 400 must explain why,
#     not surface as a generic "unexpected status" error.
# -----------------------------------------------------------------------------

@test "REQ-509: (d) claim_item surfaces an identity-requirement diagnostic on HTTP 400 (AssignedTo rejected)" {
  local stubdir; stubdir="$(mktemp -d "${TMPDIR:-/tmp}/board-port-adapter-defects-stubdir.XXXXXX")"

  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
is_patch=false
for a in "$@"; do [[ "$a" == *"PATCH"* ]] && is_patch=true; done
if [ -n "$out" ]; then
  if [ "$is_patch" = true ]; then
    echo '{"message":"TF401349: An identity that is not a member of the project could not be found."}' > "$out"
    printf '%s' "400"
  else
    echo '{"id": 900, "rev": 1, "fields": {"System.State": "New"}}' > "$out"
    printf '%s' "200"
  fi
fi
SH
  chmod +x "$stubdir/curl"

  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy \
    run _adapter_claim_item 900 "orchestrator-1"

  [ "$status" -eq 2 ]
  grep -qiE 'identity' <<<"$output"

  rm -rf "$stubdir"
}

# -----------------------------------------------------------------------------
# (e) port.sh's update_item usage doc must match the adapter's real --state /
#     --field form, not the stale positional field=value form.
# -----------------------------------------------------------------------------

@test "REQ-509: (e) port.sh update_item usage comment documents --state/--field, not the stale field=value form" {
  run grep -A2 '^# update_item —' scripts/boards/port.sh
  [ "$status" -eq 0 ]
  grep -qE -- '--state' <<<"$output"
  grep -qE -- '--field' <<<"$output"
}

@test "REQ-509: (e) docs/board-port.md update_item snippet documents --state/--field, not the stale field=value form" {
  run grep -A4 '^update_item <id>' docs/board-port.md
  [ "$status" -eq 0 ]
  grep -qE -- '--state' <<<"$output"
  grep -qE -- '--field' <<<"$output"
  ! grep -qE '\[field=value' <<<"$output"
}

# -----------------------------------------------------------------------------
# (f) port.sh must fail with an actionable message under a non-bash shell,
#     not a confusing bash-internals error.
# -----------------------------------------------------------------------------

@test "REQ-509: (f) port.sh sourced under zsh fails with an actionable 'requires bash' message" {
  if ! command -v zsh >/dev/null 2>&1; then skip "zsh not available on this host"; fi
  run env BOARD_CONFIG="$AZ_CFG" zsh -c 'source scripts/boards/port.sh'
  [ "$status" -eq 64 ]
  grep -qi 'requires bash' <<<"$output"
}

@test "REQ-509: (f) docs/board-port.md documents the bash requirement" {
  grep -qi 'requires bash' docs/board-port.md
}

# -----------------------------------------------------------------------------
# (g) query_stale_claims (AB#525) — WIQL comparisons against a full date-TIME
#     literal (as opposed to a date-only literal) are rejected by AzDO with
#     HTTP 400 unless the request opts in to time precision. The captured
#     response body below is the real AzDO error, recorded live against
#     kjell0687/KjellDev on 2026-09-20:
#       {"...","message":"You cannot supply a time with the date when running
#       a query using date precision. The error is caused by
#       «[System.ChangedDate] < '2026-09-20T14:50:03Z'».", ...}
# -----------------------------------------------------------------------------

@test "REQ-509: (g) query_stale_claims sends timePrecision=true so AzDO accepts the ChangedDate/time comparison" {
  local stubdir; stubdir="$(mktemp -d "${TMPDIR:-/tmp}/board-port-adapter-defects-stubdir.XXXXXX")"
  local url_file; url_file="$(mktemp "${TMPDIR:-/tmp}/board-port-adapter-defects-url-file.XXXXXX")"

  # Recorded-fixture stub: behaves exactly like the real AzDO wit/wiql
  # endpoint did on 2026-09-20 — 400 with the captured
  # VssPropertyValidationException body when timePrecision=true is absent from
  # the query string, 200 with a captured-shaped result when present. This
  # reproduces the live 400 (AB#525) whenever the adapter regresses the URL,
  # rather than merely asserting today's implementation detail.
  cat >"$stubdir/curl" <<SH
#!/bin/bash
url="\${@: -1}"
printf '%s' "\$url" > "$url_file"
out=""; prev=""
for a in "\$@"; do [ "\$prev" = "-o" ] && out="\$a"; prev="\$a"; done
if [[ "\$url" == *"timePrecision=true"* ]]; then
  [ -n "\$out" ] && echo '{"queryType":"flat","queryResultType":"workItem","workItems":[{"id":457,"url":"https://dev.azure.com/kjell0687/_apis/wit/workItems/457"}]}' > "\$out"
  printf '%s' "200"
else
  [ -n "\$out" ] && echo '{"\$id":"1","innerException":null,"message":"You cannot supply a time with the date when running a query using date precision. The error is caused by «[System.ChangedDate] < '"'"'2026-09-20T14:50:03Z'"'"'».","typeName":"Microsoft.VisualStudio.Services.Common.VssPropertyValidationException, Microsoft.VisualStudio.Services.Common","typeKey":"VssPropertyValidationException","errorCode":0,"eventId":3000}' > "\$out"
  printf '%s' "400"
fi
SH
  chmod +x "$stubdir/curl"
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
exit 1
SH
  chmod +x "$stubdir/az"

  # --separate-stderr: PAT mode now prints the REQ-524 fallback NOTICE on
  # stderr, which `run` would otherwise merge into $output ahead of "457".
  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy \
    run --separate-stderr _adapter_query_stale_claims 60

  [ "$status" -eq 0 ]
  [ "$output" = "457" ]
  grep -qi 'NOTICE.*AZURE_DEVOPS_EXT_PAT.*rotation' <<<"$stderr"

  run grep -qF 'timePrecision=true' "$url_file"
  [ "$status" -eq 0 ]

  rm -rf "$stubdir"; rm -f "$url_file"
}

@test "REQ-509: (g) query_stale_claims surfaces the real AzDO 400 diagnostic and exits non-zero, never a success-lie" {
  local stubdir; stubdir="$(mktemp -d "${TMPDIR:-/tmp}/board-port-adapter-defects-stubdir.XXXXXX")"

  # Simulates a regression back to the pre-fix request shape (no
  # timePrecision=true): AzDO rejects it every time, and the adapter must
  # report that as a hard failure — never exit 0 with an empty/partial list.
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
[ -n "$out" ] && echo '{"message":"You cannot supply a time with the date when running a query using date precision. The error is caused by «[System.ChangedDate] < '"'"'2026-09-20T14:50:03Z'"'"'».","typeKey":"VssPropertyValidationException"}' > "$out"
printf '%s' "400"
SH
  chmod +x "$stubdir/curl"
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
exit 1
SH
  chmod +x "$stubdir/az"

  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy \
    run _adapter_query_stale_claims 60

  [ "$status" -eq 2 ]
  [ "$status" -ne 0 ]
  [ -z "$output" ] || grep -qi '400' <<<"$output"

  rm -rf "$stubdir"
}

@test "REQ-509: (g) port.sh query_stale_claims exits non-zero end-to-end on a 400, not just the adapter function" {
  local stubdir; stubdir="$(mktemp -d "${TMPDIR:-/tmp}/board-port-adapter-defects-stubdir.XXXXXX")"

  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
[ -n "$out" ] && echo '{"message":"You cannot supply a time with the date when running a query using date precision.","typeKey":"VssPropertyValidationException"}' > "$out"
printf '%s' "400"
SH
  chmod +x "$stubdir/curl"
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
exit 1
SH
  chmod +x "$stubdir/az"

  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy BOARD_CONFIG="$AZ_CFG" \
    run bash scripts/boards/port.sh query_stale_claims 60

  [ "$status" -eq 2 ]
  [ "$status" -ne 0 ]

  rm -rf "$stubdir"
}

# -----------------------------------------------------------------------------
# (h) create_item/update_item must not abort under bash 3.2 + `set -u` when no
#     --field is given. `"${fields[@]}"` on a declared-but-empty array is a
#     fatal "unbound variable" on bash 3.2 (fixed on 4.4+); macOS ships 3.2 as
#     /bin/bash, so this is the shell a real run hits, not a lab-only shell.
#     These tests run the adapter explicitly under /bin/bash rather than
#     whatever bash the bats harness itself uses (Homebrew bash 5 does not
#     reproduce the bug at all).
# -----------------------------------------------------------------------------

@test "REQ-509: (h) create_item with no --field does not abort with 'unbound variable' under bash 3.2" {
  [ -x /bin/bash ] || skip "no /bin/bash on this platform"

  local stubdir; stubdir="$(mktemp -d "${TMPDIR:-/tmp}/board-port-adapter-defects-stubdir.XXXXXX")"
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
[ -n "$out" ] && echo '{"id":42}' > "$out"
printf '%s' "201"
SH
  chmod +x "$stubdir/curl"
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
exit 1
SH
  chmod +x "$stubdir/az"

  # --separate-stderr: PAT mode now prints the REQ-524 fallback NOTICE on
  # stderr, which `run` would otherwise merge into $output ahead of "42".
  PATH="$stubdir:$PATH" AZDO_ORG=dummy-org AZDO_PROJECT=DummyProject \
    AZDO_COMPONENT=dummy AZDO_COMPONENT_ID=1 BOARD_PLATFORM=azuredevops \
    AZDO_DISABLE_AAD=1 AZURE_DEVOPS_EXT_PAT=dummy \
    run --separate-stderr /bin/bash -c 'source scripts/boards/azuredevops.sh; _adapter_create_item "Bug" "Test title"'

  [ "$status" -eq 0 ]
  [ "$output" = "42" ]
  ! grep -qi 'unbound variable' <<<"$output"
  grep -qi 'NOTICE.*AZURE_DEVOPS_EXT_PAT.*rotation' <<<"$stderr"

  rm -rf "$stubdir"
}

@test "REQ-509: (h) update_item with no --field does not abort with 'unbound variable' under bash 3.2" {
  [ -x /bin/bash ] || skip "no /bin/bash on this platform"

  local stubdir; stubdir="$(mktemp -d "${TMPDIR:-/tmp}/board-port-adapter-defects-stubdir.XXXXXX")"
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
[ -n "$out" ] && echo '{"id":42}' > "$out"
printf '%s' "200"
SH
  chmod +x "$stubdir/curl"
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
exit 1
SH
  chmod +x "$stubdir/az"

  PATH="$stubdir:$PATH" AZDO_ORG=dummy-org AZDO_PROJECT=DummyProject \
    AZDO_COMPONENT=dummy AZDO_COMPONENT_ID=1 BOARD_PLATFORM=azuredevops \
    AZDO_DISABLE_AAD=1 AZURE_DEVOPS_EXT_PAT=dummy \
    run /bin/bash -c 'source scripts/boards/azuredevops.sh; _adapter_update_item 42 --state Active'

  [ "$status" -eq 0 ]
  ! grep -qi 'unbound variable' <<<"$output"

  rm -rf "$stubdir"
}

@test "REQ-509: (h) create_item DRY-RUN with no --field does not abort with 'unbound variable' under bash 3.2" {
  [ -x /bin/bash ] || skip "no /bin/bash on this platform"

  AZDO_ORG=dummy-org AZDO_PROJECT=DummyProject AZDO_COMPONENT=dummy \
    AZDO_COMPONENT_ID=1 BOARD_PLATFORM=azuredevops AZDO_DISABLE_AAD=1 \
    run /bin/bash -c 'unset AZURE_DEVOPS_EXT_PAT; source scripts/boards/azuredevops.sh; _adapter_create_item "Bug" "Test title"'

  [ "$status" -eq 0 ]
  ! grep -qi 'unbound variable' <<<"$output"
  grep -qi 'DRY-RUN' <<<"$output"
}

# -----------------------------------------------------------------------------
# (j) AB#518 — curl-exit-capture at the sites AB#517 missed, a shared
#     http_post wrapper, a dead IFS local removed, and a WIT @uri
#     double-encoding guard. See docblock note (j) above.
# -----------------------------------------------------------------------------

@test "REQ-509: (j) http_get surfaces a curl-level failure as a stderr diagnostic, never a silent bare exit" {
  local stubdir; stubdir="$(mktemp -d "${TMPDIR:-/tmp}/board-port-adapter-defects-stubdir.XXXXXX")"
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
printf '%s' "000"
exit 6
SH
  chmod +x "$stubdir/curl"

  local outfile; outfile="$(mktemp "${TMPDIR:-/tmp}/board-port-adapter-defects-outfile.XXXXXX")"
  AZURE_DEVOPS_EXT_PAT=dummy
  _AZDO_AUTH_HEADER=PAT
  PATH="$stubdir:$PATH" run http_get "https://example.invalid/x" "$outfile" "test get"

  [ "$status" -eq 2 ]
  [ -n "$output" ]
  grep -qiE 'curl.*fail|error.*curl' <<<"$output"

  rm -rf "$stubdir"; rm -f "$outfile"
}

@test "REQ-509: (j) http_patch surfaces a curl-level failure as a stderr diagnostic, never a silent bare exit" {
  local stubdir; stubdir="$(mktemp -d "${TMPDIR:-/tmp}/board-port-adapter-defects-stubdir.XXXXXX")"
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
printf '%s' "000"
exit 6
SH
  chmod +x "$stubdir/curl"

  AZURE_DEVOPS_EXT_PAT=dummy
  _AZDO_AUTH_HEADER=PAT
  PATH="$stubdir:$PATH" run http_patch "https://example.invalid/x" '{"a":1}' "test patch"

  [ "$status" -eq 2 ]
  [ -n "$output" ]
  grep -qiE 'curl.*fail|error.*curl' <<<"$output"

  rm -rf "$stubdir"
}

@test "REQ-509: (j) query_ready surfaces a curl-level failure as a stderr diagnostic, never a silent bare exit" {
  local stubdir; stubdir="$(mktemp -d "${TMPDIR:-/tmp}/board-port-adapter-defects-stubdir.XXXXXX")"
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
printf '%s' "000"
exit 6
SH
  chmod +x "$stubdir/curl"
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
exit 1
SH
  chmod +x "$stubdir/az"

  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy \
    run _adapter_query_ready

  [ "$status" -eq 2 ]
  [ -n "$output" ]
  grep -qiE 'curl.*fail|error.*curl' <<<"$output"

  rm -rf "$stubdir"
}

@test "REQ-509: (j) query_stale_claims surfaces a curl-level failure as a stderr diagnostic, never a silent bare exit" {
  local stubdir; stubdir="$(mktemp -d "${TMPDIR:-/tmp}/board-port-adapter-defects-stubdir.XXXXXX")"
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
printf '%s' "000"
exit 6
SH
  chmod +x "$stubdir/curl"
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
exit 1
SH
  chmod +x "$stubdir/az"

  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy \
    run _adapter_query_stale_claims 60

  [ "$status" -eq 2 ]
  [ -n "$output" ]
  grep -qiE 'curl.*fail|error.*curl' <<<"$output"

  rm -rf "$stubdir"
}

@test "REQ-509: (j) delete_item surfaces a curl-level failure as a stderr diagnostic, never a silent bare exit" {
  local stubdir; stubdir="$(mktemp -d "${TMPDIR:-/tmp}/board-port-adapter-defects-stubdir.XXXXXX")"
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
printf '%s' "000"
exit 6
SH
  chmod +x "$stubdir/curl"
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
exit 1
SH
  chmod +x "$stubdir/az"

  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy \
    run _adapter_delete_item 900

  [ "$status" -eq 2 ]
  [ -n "$output" ]
  grep -qiE 'curl.*fail|error.*curl' <<<"$output"

  rm -rf "$stubdir"
}

@test "REQ-509: (j) query (WIQL passthrough) surfaces a curl-level failure as a stderr diagnostic, never a silent bare exit" {
  local stubdir; stubdir="$(mktemp -d "${TMPDIR:-/tmp}/board-port-adapter-defects-stubdir.XXXXXX")"
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
printf '%s' "000"
exit 6
SH
  chmod +x "$stubdir/curl"
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
exit 1
SH
  chmod +x "$stubdir/az"

  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy \
    run _adapter_query "SELECT [System.Id] FROM WorkItems"

  [ "$status" -eq 2 ]
  [ -n "$output" ]
  grep -qiE 'curl.*fail|error.*curl' <<<"$output"

  rm -rf "$stubdir"
}

@test "REQ-509: (j) http_post exists as a shared POST wrapper and diagnoses a curl-level failure" {
  declare -F http_post >/dev/null

  local stubdir; stubdir="$(mktemp -d "${TMPDIR:-/tmp}/board-port-adapter-defects-stubdir.XXXXXX")"
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
printf '%s' "000"
exit 6
SH
  chmod +x "$stubdir/curl"

  local outfile; outfile="$(mktemp "${TMPDIR:-/tmp}/board-port-adapter-defects-outfile.XXXXXX")"
  AZURE_DEVOPS_EXT_PAT=dummy
  _AZDO_AUTH_HEADER=PAT
  PATH="$stubdir:$PATH" run http_post "https://example.invalid/x" "application/json" '{"a":1}' "$outfile" "test post"

  [ "$status" -eq 2 ]
  [ -n "$output" ]
  grep -qiE 'curl.*fail|error.*curl' <<<"$output"

  rm -rf "$stubdir"; rm -f "$outfile"
}

@test "REQ-509: (j) add_comment is implemented via the shared http_post wrapper, not a duplicated curl call" {
  run declare -f _adapter_add_comment
  [ "$status" -eq 0 ]
  grep -q 'http_post' <<<"$output"
  ! grep -q 'curl -s' <<<"$output"
}

@test "REQ-509: (j) add_comment still posts to the comments API correctly after the http_post refactor" {
  local stubdir; stubdir="$(mktemp -d "${TMPDIR:-/tmp}/board-port-adapter-defects-stubdir.XXXXXX")"
  local payload_file; payload_file="$(mktemp "${TMPDIR:-/tmp}/board-port-adapter-defects-payload-file.XXXXXX")"
  local url_file; url_file="$(mktemp "${TMPDIR:-/tmp}/board-port-adapter-defects-url-file.XXXXXX")"

  cat >"$stubdir/curl" <<SH
#!/bin/bash
prev=""; body=""
for a in "\$@"; do
  [ "\$prev" = "-d" ] && body="\$a"
  prev="\$a"
done
printf '%s' "\$body" > "$payload_file"
printf '%s' "\${@: -1}" > "$url_file"
out=""; prev=""
for a in "\$@"; do [ "\$prev" = "-o" ] && out="\$a"; prev="\$a"; done
[ -n "\$out" ] && echo '{"id": 1}' > "\$out"
printf '%s' "200"
SH
  chmod +x "$stubdir/curl"
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
exit 1
SH
  chmod +x "$stubdir/az"

  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy \
    run _adapter_add_comment 517 'hello again'

  [ "$status" -eq 0 ]
  run grep -qE '/comments' "$url_file"
  [ "$status" -eq 0 ]
  run jq -r '.text' "$payload_file"
  [ "$output" = 'hello again' ]

  rm -rf "$stubdir"; rm -f "$payload_file" "$url_file"
}

@test "REQ-509: (j) _azdo_join_ops joins ops into a JSON array regardless of the caller's IFS" {
  IFS=", "
  run _azdo_join_ops '{"op":"add"}' '{"op":"remove"}'
  [ "$status" -eq 0 ]
  run jq -e . <<<"$output"
  [ "$status" -eq 0 ]
  run jq -r 'length' <<<"$output"
  [ "$output" = "2" ]
}

@test "REQ-509: (j) create_item does not double-encode a work-item type that already contains a percent sign" {
  local stubdir; stubdir="$(mktemp -d "${TMPDIR:-/tmp}/board-port-adapter-defects-stubdir.XXXXXX")"
  local url_file; url_file="$(mktemp "${TMPDIR:-/tmp}/board-port-adapter-defects-url-file.XXXXXX")"

  cat >"$stubdir/curl" <<SH
#!/bin/bash
printf '%s' "\${@: -1}" > "$url_file"
out=""; prev=""
for a in "\$@"; do [ "\$prev" = "-o" ] && out="\$a"; prev="\$a"; done
[ -n "\$out" ] && echo '{"id": 654}' > "\$out"
printf '%s' "201"
SH
  chmod +x "$stubdir/curl"
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
exit 1
SH
  chmod +x "$stubdir/az"

  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy \
    run --separate-stderr _adapter_create_item "50% Done" "Test title"

  [ "$status" -eq 0 ]

  # Encoded once: the literal "%" becomes "%25". Double-encoded, it would be
  # "%2525" instead — assert the single-encoding form is present and the
  # double-encoding form is absent.
  run grep -qF '50%25' "$url_file"
  [ "$status" -eq 0 ]
  run grep -qF '%2525' "$url_file"
  [ "$status" -ne 0 ]

  rm -rf "$stubdir"; rm -f "$url_file"
}

# -----------------------------------------------------------------------------
# AB#643 — a READ never gates on write authority / dry-run. The live azuredevops
# adapter's no-credentials mode used to make get_item / get_relations /
# get_comments answer a stub (`{"id":N,"fields":{}}`, `[]`) with exit 0, which is a
# lie about the board. A read that cannot be performed is an honest error (FAILED,
# legacy exit 2), and a read with credentials returns the real answer even under
# BOARD_DRY_RUN=1. curl is stubbed: no live network call.
# -----------------------------------------------------------------------------

# _ab643_curl_stub — a curl that answers the work-item GET and the comments GET with
# canned JSON and logs every request URL.
_ab643_curl_stub() {
  local stubdir="$BATS_TEST_TMPDIR/ab643bin"; mkdir -p "$stubdir"
  : >"$BATS_TEST_TMPDIR/curl.log"
  cat >"$stubdir/curl" <<SH
#!/bin/bash
out=""; prev=""; url=""
for a in "\$@"; do [ "\$prev" = "-o" ] && out="\$a"; prev="\$a"; url="\$a"; done
printf '%s\n' "\$url" >>"$BATS_TEST_TMPDIR/curl.log"
case "\$url" in
  *comments*) body='{"comments":[{"text":"real board comment","createdBy":{"displayName":"Alice"},"createdDate":"2026-01-01T00:00:00Z"}]}' ;;
  *) body='{"id": 4242, "fields": {"System.Title": "real title"}, "relations": [{"rel":"System.LinkTypes.Hierarchy-Reverse","url":"https://dev.azure.com/o/p/_apis/wit/workItems/7"}]}' ;;
esac
[ -n "\$out" ] && printf '%s' "\$body" >"\$out"
printf '%s' "200"
SH
  chmod +x "$stubdir/curl"
  printf '#!/bin/bash\nexit 1\n' >"$stubdir/az"; chmod +x "$stubdir/az"
  echo "$stubdir"
}

# GUARD, not proof of the AB#643 fix: azuredevops.sh never consults BOARD_DRY_RUN (its
# no-write mode is the no-credentials state only — see docs/board-port.md and AB#688),
# so this passes on base too. It pins that a credentialled read returns the real
# answer and stays unaffected by the flag; the fix itself is proven by the "no usable
# credentials" test below (falsified against base).
@test "REQ-509: AB643 guard — azuredevops reads with credentials return the board's real answer (adapter has no BOARD_DRY_RUN gate, AB688)" {
  local stub; stub="$(_ab643_curl_stub)"

  run --separate-stderr env PATH="$stub:$PATH" BOARD_DRY_RUN=1 AZURE_DEVOPS_EXT_PAT=dummy \
    bash -c 'source scripts/boards/azuredevops.sh; _adapter_get_item 4242'
  echo "get_item: status=$status output=$output"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.fields["System.Title"]' <<<"$output")" = "real title" ]

  run --separate-stderr env PATH="$stub:$PATH" BOARD_DRY_RUN=1 AZURE_DEVOPS_EXT_PAT=dummy \
    bash -c 'source scripts/boards/azuredevops.sh; _adapter_get_relations 4242'
  echo "get_relations: status=$status output=$output"
  [ "$status" -eq 0 ]
  [ "$(jq -r 'length' <<<"$output")" -eq 1 ]

  run --separate-stderr env PATH="$stub:$PATH" BOARD_DRY_RUN=1 AZURE_DEVOPS_EXT_PAT=dummy \
    bash -c 'source scripts/boards/azuredevops.sh; _adapter_get_comments 4242'
  echo "get_comments: status=$status output=$output"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.[0].text' <<<"$output")" = "real board comment" ]
}

@test "REQ-509: AB643 azuredevops reads with no usable credentials are an honest error, never a stub/empty success" {
  # Credentials absent: AAD disabled (setup) and no PAT. A curl that, if reached,
  # would hand back a document proves the read is refused BEFORE any transport.
  local stub; stub="$(_ab643_curl_stub)"
  local op
  for op in "_adapter_get_item 4242" "_adapter_get_relations 4242" "_adapter_get_comments 4242"; do
    run --separate-stderr env -u AZURE_DEVOPS_EXT_PAT PATH="$stub:$PATH" AZDO_DISABLE_AAD=1 \
      bash -c "source scripts/boards/azuredevops.sh; $op"
    echo "$op: status=$status stdout=[$output] stderr=[$stderr]"
    [ "$status" -eq 2 ]          # FAILED (legacy-exit2 adapter), not DECLINED (1) or success
    [ -z "$output" ]             # no stub / empty document on stdout
    grep -qiE 'cannot read' <<<"$stderr"
  done
  # Refused before any request was made.
  [ ! -s "$BATS_TEST_TMPDIR/curl.log" ]
}

@test "REQ-509: AB643 azuredevops reads reject a non-numeric id (FAILED, exit 2) before any auth probe or request" {
  # Credentials ARE present (PAT) and the stub curl would answer, so only the id
  # check can stop the request. az is a recording stub: not even the AAD probe may run.
  local stub; stub="$(_ab643_curl_stub)"
  printf '#!/bin/bash\necho AZ_CALLED >>"%s/az.log"\nexit 1\n' "$BATS_TEST_TMPDIR" >"$stub/az"
  local op id
  for op in _adapter_get_item _adapter_get_relations _adapter_get_comments; do
    for id in '@/etc/hosts' '-x' '' '12 34' '12abc' $'12\nabc' '../1' '1/../2'; do
      run --separate-stderr env PATH="$stub:$PATH" AZURE_DEVOPS_EXT_PAT=dummy \
        bash -c "source scripts/boards/azuredevops.sh; $op \"\$1\"" _ "$id"
      echo "$op id=[$id]: status=$status stdout=[$output] stderr=[$stderr]"
      [ "$status" -eq 2 ]
      [ -z "$output" ]
      grep -q 'plain integer' <<<"$stderr"
    done
  done
  [ ! -s "$BATS_TEST_TMPDIR/curl.log" ]
  [ ! -e "$BATS_TEST_TMPDIR/az.log" ]
}
