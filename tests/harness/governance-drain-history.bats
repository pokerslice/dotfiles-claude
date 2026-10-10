#!/usr/bin/env bats
# @verifies REQ-644
#
# AB#648 — the drain history behind the promotion criterion `clean-drains`, and
# the batch id the drain stamps it with: `governance-promotion.sh
# --drain-history` (the criterion alone) and `--mint-batch-id`.
#
# Every history rule is exercised here, one cheap check run per case, against a
# fake board written in one jq call (see governance-promotion.bash for why).
# governance-promotion.bats proves the full check uses this same answer.
#
# Expected answers are written out LONGHAND, never read back from the
# implementation: a test that asks the code what it prescribes cannot fail.
bats_require_minimum_version 1.5.0

load governance-promotion

setup_file() { promotion_setup_file; }
setup() { promotion_setup; }

streak() { jq -r '.observed.streak' <<<"$output"; }

# =============================================================================
# Clean, streak, order
# =============================================================================

@test "REQ-644: three clean drains of this component pass the criterion (control)" {
  three_clean
  history
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(field .status)" = pass ]
  [ "$(field .parameter)" = 3 ]
  [ "$(streak)" -eq 3 ]
  [ "$(field .observed.component)" = "$SLUG" ]
  [ "$(field .observed.component_source)" = AZDO_COMPONENT ]
}

@test "REQ-644: fewer consecutive clean drains than N fail" {
  { clean 1 "$(bid 20261001T090000Z)"; clean 2 "$(bid 20261002T090000Z)"; } | board
  history
  [ "$status" -eq 0 ]
  [ "$(field .status)" = fail ]
  [ "$(streak)" -eq 2 ]
}

@test "REQ-644: rejected, blocked or unresolved in the newest batch makes it unclean and resets the streak" {
  local word b
  b="$(bid 20261004T090000Z)"
  for word in rejected blocked unresolved after-delivered-rejected after-delivered-blocked; do
    {
      clean 1 "$(bid 20261001T090000Z)"; clean 2 "$(bid 20261002T090000Z)"; clean 3 "$(bid 20261003T090000Z)"
      clean 4 "$b"
      case "$word" in
        rejected|blocked) printf '5 [drain-batch] %s claimed\n5 [drain-batch] %s %s\n' "$b" "$b" "$word" ;;
        unresolved)       printf '5 [drain-batch] %s claimed\n' "$b" ;;
        after-delivered-*) clean 5 "$b"; printf '5 [drain-batch] %s %s\n' "$b" "${word#after-delivered-}" ;;
      esac
    } | board
    history
    echo "case $word: $output"
    [ "$status" -eq 0 ]
    [ "$(field .status)" = fail ]
    [ "$(streak)" -eq 0 ]
    [ "$(field '.observed.batches[0].clean')" = false ]
  done
  [ "$(field '.observed.batches[0].unclean | join(",")')" = "5:blocked" ]
}

@test "REQ-644: the streak counts from the newest batch: an old dirty batch is past it, a newer one resets it" {
  local dirty_old dirty_new
  dirty_old="$(printf '9 [drain-batch] %s claimed\n9 [drain-batch] %s rejected\n' "$(bid 20260901T090000Z)" "$(bid 20260901T090000Z)")"
  { printf '%s\n' "$dirty_old"; clean 1 "$(bid 20261001T090000Z)"; clean 2 "$(bid 20261002T090000Z)"; clean 3 "$(bid 20261003T090000Z)"; } | board
  history
  [ "$(field .status)" = pass ]
  [ "$(streak)" -eq 3 ]

  # A dirty batch newer than the three, then two clean after it: 2 < 3.
  { printf '%s\n' "$dirty_old"; clean 1 "$(bid 20261001T090000Z)"; clean 2 "$(bid 20261002T090000Z)"; clean 3 "$(bid 20261003T090000Z)"
    printf '4 [drain-batch] %s claimed\n4 [drain-batch] %s blocked\n' "$(bid 20261004T090000Z)" "$(bid 20261004T090000Z)"
    clean 5 "$(bid 20261005T090000Z)"; clean 6 "$(bid 20261006T090000Z)"; } | board
  history
  [ "$(field .status)" = fail ]
  [ "$(streak)" -eq 2 ]
}

@test "REQ-644: the order of Stories on the board does not change the streak (batches order by id)" {
  { clean 1 "$(bid 20261003T090000Z)"; clean 2 "$(bid 20261001T090000Z)"
    printf '3 [drain-batch] %s claimed\n3 [drain-batch] %s rejected\n' "$(bid 20261002T090000Z)" "$(bid 20261002T090000Z)"; } | board
  history
  # newest is 1003 (clean), then 1002 (dirty): streak 1.
  [ "$(streak)" -eq 1 ]
  [ "$(field '[.observed.batches[].batch] | join(" ")')" = "$(bid 20261003T090000Z) $(bid 20261002T090000Z) $(bid 20261001T090000Z)" ]
}

# =============================================================================
# Per component (reviewer B1): one board, several components
# =============================================================================

@test "REQ-644: another component's clean drains on the same board do not make this one eligible" {
  { clean 1 "$(bid 20261001T090000Z)"; clean 2 "$(bid 20261002T090000Z)"
    clean 3 "$(bid 20261003T090000Z other-app)"; clean 4 "$(bid 20261004T090000Z other-app)"; clean 5 "$(bid 20261005T090000Z other-app)"; } | board
  history
  echo "$output"
  [ "$(field .status)" = fail ]
  [ "$(streak)" -eq 2 ]
  [ "$(field .observed.ignored.other_component_batches)" -eq 3 ]
  doc_has <(printf '%s' "$(field .evidence)") "3 batch(es) of other components ignored" || false

  # The same board read as the OTHER component: its three clean drains pass.
  board_env azuredevops "Other App"
  history
  [ "$(field .status)" = pass ]
  [ "$(streak)" -eq 3 ]
  [ "$(field .observed.component)" = other-app ]
}

@test "REQ-644: another component's rejected batch does not reset this component's streak" {
  { clean 1 "$(bid 20261001T090000Z)"; clean 2 "$(bid 20261002T090000Z)"; clean 3 "$(bid 20261003T090000Z)"
    printf '4 [drain-batch] %s claimed\n4 [drain-batch] %s rejected\n' "$(bid 20261009T090000Z other-app)" "$(bid 20261009T090000Z other-app)"; } | board
  history
  [ "$(field .status)" = pass ]
  [ "$(streak)" -eq 3 ]
}

@test "REQ-644: the -suffix branch: only a suffix equal to this slug counts — none, another, a near-miss do not" {
  {
    clean 1 "drain-20261001T090000Z"                          # no suffix: no component, never counted
    clean 2 "drain-20261002T090000Z-Widget-Service"           # case differs from the slug
    clean 3 "drain-20261003T090000Z-widget-service.v2"        # grammar-valid, not this slug
    clean 4 "drain-20261004T090000Z-widget_service"           # grammar-valid, not this slug
    clean 5 "$(bid 20261005T090000Z)"                          # this component
  } | board
  history
  echo "$output"
  [ "$(streak)" -eq 1 ]
  [ "$(field '[.observed.batches[].batch] | join(" ")')" = "$(bid 20261005T090000Z)" ]
  [ "$(field .observed.ignored.other_component_batches)" -eq 4 ]
}

@test "REQ-644: only markers for other components or without one read as 'none for this component', not as clean" {
  { clean 1 "drain-20261001T090000Z"; clean 2 "$(bid 20261002T090000Z other-app)"; } | board
  history
  [ "$(field .status)" = fail ]
  [ "$(field '.observed.batches | length')" -eq 0 ]
  doc_has <(printf '%s' "$(field .evidence)") "no [drain-batch] markers for component \"$SLUG\"" || false
}

# =============================================================================
# Forged and legacy history
# =============================================================================

@test "REQ-644: a future-dated batch id is not counted, clean or dirty (F8)" {
  # Two real clean drains + a forged clean one dated 2099: still two.
  { clean 1 "$(bid 20261001T090000Z)"; clean 2 "$(bid 20261002T090000Z)"; clean 3 "$(bid 20990101T000000Z)"; } | board
  history
  echo "$output"
  [ "$(field .status)" = fail ]
  [ "$(streak)" -eq 2 ]
  [ "$(field '.observed.ignored.future_dated | join(" ")')" = "$(bid 20990101T000000Z)" ]
  doc_has <(printf '%s' "$(field .evidence)") "1 future-dated batch id(s) ignored" || false

  # And a forged future REJECTION cannot pin the streak at zero either.
  { three_clean_lines; printf '4 [drain-batch] %s claimed\n4 [drain-batch] %s rejected\n' "$(bid 20990101T000000Z)" "$(bid 20990101T000000Z)"; } | board
  history
  [ "$(field .status)" = pass ]
  [ "$(streak)" -eq 3 ]
}

three_clean_lines() { clean 1 "$(bid 20261001T090000Z)"; clean 2 "$(bid 20261002T090000Z)"; clean 3 "$(bid 20261003T090000Z)"; }

@test "REQ-644: a batch dated just now is counted (the skew bound is not a blanket refusal of recent ids)" {
  local now
  now="$(date -u +%Y%m%dT%H%M%SZ)"
  { clean 1 "$(bid 20261001T090000Z)"; clean 2 "$(bid 20261002T090000Z)"; clean 3 "$(bid "$now")"; } | board
  history
  [ "$(streak)" -eq 3 ]
  [ "$(field '.observed.ignored.future_dated | length')" -eq 0 ]
}

@test "REQ-644: Stories with no markers are announced as uncounted history, never inferred to be drains (N1)" {
  printf '1 Delivered in PR #12\n2 Independent review: APPROVE\n3 note: [drain-batch] %s delivered\n' "$(bid 20261001T090000Z)" | board
  history
  echo "$output"
  [ "$(field .status)" = fail ]
  doc_has <(printf '%s' "$(field .evidence)") "no [drain-batch] markers found; drains before markers existed are not counted" || false
}

@test "REQ-644: prose, a marker behind a newline, case or extra words are not drain history" {
  local b1 b2
  b1="$(bid 20261001T090000Z)"; b2="$(bid 20261002T090000Z)"
  board_json "$(jq -nc --arg a "$b1" --arg b "$b2" '{"1": [
      "note: [drain-batch] \($a) delivered",
      "[drain-batch] \($a) delivered please",
      "[drain-batch] drain-2026 delivered",
      "looks fine\n[drain-batch] \($a) delivered",
      "[drain-batch] \($b) delivered\nand more",
      "ok [drain-batch] \($b) delivered",
      "[drain-batch] \($b) DELIVERED",
      "[drain-batch] \($b) approved",
      "[drain-batch]  \($b) delivered"]}')"
  history
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(field '.observed.batches | length')" -eq 0 ]
}

@test "REQ-644: a marker wrapped in HTML by an adapter still reads (positive control for the strictness above)" {
  board_json "$(jq -nc --arg a "$(bid 20261001T090000Z)" '{"1": ["<div>[drain-batch] \($a) claimed</div>", "<p> [drain-batch] \($a) delivered </p>"]}')"
  history
  [ "$(streak)" -eq 1 ]
}

@test "REQ-644: hostile board comments are inert: no control characters on stderr, nothing executed, nothing counted" {
  local sentinel="$BATS_TEST_TMPDIR/sentinel-board" esc bel b
  esc="$(printf '\033')"; bel="$(printf '\007')"; b="$(bid 20261001T090000Z)"
  board_json "$(jq -nc --arg b "$b" --arg s "$sentinel" --arg esc "$esc" --arg bel "$bel" '{"1": [
      "[drain-batch] \($b) delivered\($esc)[31m",
      "[drain-batch] drain-2026100\($bel)1T090000Z-widget-service delivered",
      "[drain-batch] \($b) $(touch \($s))",
      "`touch \($s)` \($esc)]0;owned\($bel); touch \($s)",
      "<script>touch \($s)</script>"]}')"
  history
  [ "$status" -eq 0 ]
  nocontrol "$stderr" || false
  nocontrol "$output" || false
  [ ! -e "$sentinel" ]
  [ "$(field '.observed.batches | length')" -eq 0 ]
}

# =============================================================================
# Reading the board: fail closed, count what was read
# =============================================================================

@test "REQ-644: a port that reads stdin cannot swallow the Stories still to be read; every Story is read once (N5)" {
  three_clean
  : >"$FAKE_STATE/eats-stdin"
  history
  echo "$output"
  [ "$(field .status)" = pass ]
  [ "$(streak)" -eq 3 ]
  [ "$(grep -c '^get_comments ' "$FAKE_STATE/calls.log")" -eq 3 ]
  [ "$(grep -c '^list_items ' "$FAKE_STATE/calls.log")" -eq 1 ]
}

@test "REQ-644: a long history reaches jq on stdin, not argv (N7)" {
  # ~40k marker events (~3 MB as JSON) from one Story; the next Story's read
  # used to pass all of them back to jq as ONE argument — past the argument-size
  # limit on macOS (ARG_MAX 1 MiB) and far past Linux's 128 KiB per argument.
  local b
  b="$(bid 20261001T090000Z)"
  jq -nc --arg b "$b" '{"1": ([range(40000) | "[drain-batch] \($b) claimed"] + ["[drain-batch] \($b) delivered"]),
                       "2": ["[drain-batch] \($b) claimed", "[drain-batch] \($b) delivered"]}' >"$FAKE_STATE/board.json"
  history
  echo "$stderr" | head -5
  [ "$status" -eq 0 ]
  [ "$(field .status)" = fail ]
  [ "$(streak)" -eq 1 ]
  [ "$(field '.observed.batches[0].stories')" -eq 2 ]
}

@test "REQ-644: a board that cannot be read is unknown (65), never a pass or a fail" {
  three_clean
  : >"$FAKE_STATE/list-fails"
  history
  [ "$status" -eq 65 ]
  [ "$(field .status)" = unknown ]

  rm "$FAKE_STATE/list-fails"
  : >"$FAKE_STATE/comments-fail"
  history
  [ "$status" -eq 65 ]
  [ "$(field .status)" = unknown ]

  rm "$FAKE_STATE/comments-fail"
  run --separate-stderr bash "$PROMOTE" --drain-history --board "$BATS_TEST_TMPDIR/no-such/port.sh" --repo "$REPO"
  [ "$status" -eq 65 ]
  [ "$(field .status)" = unknown ]
}

@test "REQ-644: a Story list larger than --max-stories is unknown, and exactly at the bound is read" {
  three_clean
  history --max-stories 2
  [ "$status" -eq 65 ]
  [ "$(field .status)" = unknown ]
  doc_has <(printf '%s' "$(field .evidence)") "scan bound" || false
  history --max-stories 3
  [ "$status" -eq 0 ]
  [ "$(field .status)" = pass ]
}

@test "REQ-644: no board configured is a definite fail" {
  rm "$BOARD_CONFIG"
  history
  [ "$status" -eq 0 ]
  [ "$(field .status)" = fail ]
  [ "$(field .observed.board)" = false ]
}

@test "REQ-644: the mock board is a test double: its history fails unless the test-only override is set, and says so (N6)" {
  three_clean
  board_env mock "$COMPONENT"
  history
  echo "$output"
  [ "$(field .status)" = fail ]
  doc_has <(printf '%s' "$(field .evidence)") "BOARD_PLATFORM=mock" || false

  export GOVERNANCE_PROMOTION_TEST_ONLY_ALLOW_MOCK=1
  history
  [ "$(field .status)" = pass ]
  doc_has <(printf '%s' "$(field .evidence)") "GOVERNANCE_PROMOTION_TEST_ONLY_ALLOW_MOCK=1" || false
  doc_has <(printf '%s' "$(field .evidence)") "test-only override" || false
}

# =============================================================================
# --mint-batch-id: the writer of the id shares the reader's slug
# =============================================================================

mint() { run --separate-stderr bash "$PROMOTE" --mint-batch-id --board "$FAKE_PORT_PATH" --repo "$REPO" "$@"; }

@test "REQ-644: a minted id is drain-<UTC now>-<component slug>, and a drain stamped with it is counted" {
  local before after
  before="$(date -u +%Y%m%dT%H%M%SZ)"
  mint
  after="$(date -u +%Y%m%dT%H%M%SZ)"
  echo "$output"
  [ "$status" -eq 0 ]
  printf '%s' "$output" | grep -Eq '^drain-[0-9]{8}T[0-9]{6}Z-widget-service$'
  ts="${output#drain-}"; ts="${ts%%-*}"
  # Within the run's own window (fixed-width UTC stamps sort as strings).
  [ "$(printf '%s\n%s\n%s\n' "$before" "$ts" "$after" | sort | tr '\n' ' ')" = "$before $ts $after " ]

  { clean 1 "$(bid 20261001T090000Z)"; clean 2 "$(bid 20261002T090000Z)"; clean 3 "$output"; } | board
  history
  [ "$(streak)" -eq 3 ]
}

@test "REQ-644: the slug comes from the component setting: AZDO_COMPONENT, then GITHUB_REPO, then the repository name" {
  board_env azuredevops "Payments API (v2)"
  mint
  [ "$status" -eq 0 ]
  printf '%s' "$output" | grep -Eq -- '-payments-api-v2$'

  board_env github "Widget.Web"
  mint
  [ "$status" -eq 0 ]
  printf '%s' "$output" | grep -Eq -- '-widget-web$'

  # No board at all: the repository's own name, from origin — and never any
  # userinfo or host in front of it.
  rm "$BOARD_CONFIG"
  _git -C "$REPO" remote add origin 'https://someone:s3cr3t-token@example.invalid/acme/My_Repo.git'
  mint
  echo "$output"
  [ "$status" -eq 0 ]
  printf '%s' "$output" | grep -Eq -- '-my-repo$'
  [ "$(printf '%s%s' "$output" "$stderr" | grep -c 's3cr3t\|someone\|example' || true)" -eq 0 ]

  # No origin either: the directory name.
  _git -C "$REPO" remote remove origin
  mint
  printf '%s' "$output" | grep -Eq -- '-repo$'
}

@test "REQ-644: a board.env that cannot be loaded mints nothing (65) rather than an id under the wrong component" {
  printf 'BOARD_PLATFORM=azuredevops\nAZDO_ORG=acme\n' >"$BOARD_CONFIG"   # AZDO_COMPONENT missing
  mint
  [ "$status" -eq 65 ]
  [ -z "$output" ]

  board_env azuredevops '***'   # nothing slug-able
  mint
  [ "$status" -eq 65 ]
  [ -z "$output" ]
}

@test "REQ-644: --to is refused outside the eligibility check" {
  mint --to governed
  [ "$status" -eq 64 ]
  history --to governed
  [ "$status" -eq 64 ]
}

# =============================================================================
# The drain stamps what this reads (docs are part of the contract)
# =============================================================================

@test "REQ-644: board-ops.md documents exactly the grammar the checker reads, with the PR URL kept out of the marker" {
  local ops="$REPO_ROOT/home/skills/drain/references/board-ops.md" what
  for what in claimed delivered rejected blocked; do
    grep -qF "add_comment \"\$id\" \"[drain-batch] \$BATCH_ID $what\"" "$ops"
  done
  doc_has "$ops" 'drain-<UTC yyyymmddThhmmssZ>-<component slug>' || false
  doc_has "$ops" 'never appended to the marker' || false
  doc_has "$ops" 'not the work-item marker' || false
}

@test "REQ-644: the drain mints BATCH_ID in preflight (both modes) from the harness copy, and a resume reuses it" {
  local skill="$REPO_ROOT/home/skills/drain/SKILL.md"
  doc_has "$skill" 'BATCH_ID="$(bash "$HARNESS/scripts/governance-promotion.sh" --repo <repo> --mint-batch-id)"' || false
  doc_has "$skill" 'runs in both modes, `--auto` included' || false
  doc_has "$skill" 'A resume never re-mints' || false
  grep -qF '<!-- DEFERRED: AB#745 demotion is loud — hook-recorded posture + operator-only ack (split from AB#648) -->' "$skill"
}

@test "REQ-644: audit-board derives \$HARNESS from its own installed link before running the harness copy (F7)" {
  local skill="$REPO_ROOT/home/skills/audit-board/SKILL.md"
  doc_has "$skill" '[ -L ~/.claude/skills/audit-board ] ||' || false
  doc_has "$skill" 'HARNESS="$(cd -P ~/.claude/skills/audit-board/../../.. && pwd)"' || false
  doc_has "$skill" 'bash "$HARNESS/scripts/governance-promotion.sh" --repo <repo>' || false
}

@test "REQ-644: the demotion half is not shipped: no script, no preflight step, no operator-ack flag (split to AB#745)" {
  local name="governance-""demotion" flag="--ack""nowledge"
  [ ! -e "$REPO_ROOT/scripts/$name.sh" ]
  [ "$(grep -rlF -e "$name" -e "$flag" "$REPO_ROOT/home" "$REPO_ROOT/scripts" "$REPO_ROOT/docs" "$REPO_ROOT/README.md" | wc -l | tr -d ' ')" -eq 0 ]
}
