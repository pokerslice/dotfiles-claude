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
  [ "$(field .observed.component_source)" = "AZDO_COMPONENT_ID (42), labelled by AZDO_COMPONENT" ]
  [ "$(field .observed.board_platform)" = azuredevops ]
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
  local dirty_old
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
    clean 3 "$(bid 20261003T090000Z "$OTHER_SLUG")"; clean 4 "$(bid 20261004T090000Z "$OTHER_SLUG")"
    clean 5 "$(bid 20261005T090000Z "$OTHER_SLUG")"; } | board
  history
  echo "$output"
  [ "$(field .status)" = fail ]
  [ "$(streak)" -eq 2 ]
  [ "$(field .observed.ignored.other_component_batches)" -eq 3 ]
  doc_has <(printf '%s' "$(field .evidence)") "3 batch(es) of other components ignored" || false

  # The same board read as the OTHER component: its three clean drains pass.
  board_env azuredevops "$OTHER_COMPONENT" "$OTHER_ID"
  history
  [ "$(field .status)" = pass ]
  [ "$(streak)" -eq 3 ]
  [ "$(field .observed.component)" = "$OTHER_SLUG" ]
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
    clean 2 "drain-20261002T090000Z-Widget-Service-42"        # case differs from the slug
    clean 3 "drain-20261003T090000Z-widget-service-42.v2"     # grammar-valid, not this slug
    clean 4 "drain-20261004T090000Z-widget_service_42"        # grammar-valid, not this slug
    clean 6 "drain-20261004T100000Z-widget-service"           # the name without the component id
    clean 5 "$(bid 20261005T090000Z)"                          # this component
  } | board
  history
  echo "$output"
  [ "$(streak)" -eq 1 ]
  [ "$(field '[.observed.batches[].batch] | join(" ")')" = "$(bid 20261005T090000Z)" ]
  [ "$(field .observed.ignored.other_component_batches)" -eq 5 ]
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

@test "REQ-644: a non-mock board is read without BOARD_DRY_RUN: a port that answers [] under the flag still yields the history (reviewer B1)" {
  three_clean
  : >"$FAKE_STATE/live-dry-run"
  [ -z "${BOARD_DRY_RUN+x}" ]
  history
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(field .status)" = pass ]
  [ "$(field .observed.stories)" -eq 3 ]
  [ "$(streak)" -eq 3 ]
}

@test "REQ-644: the real GitHub adapter's list_items is read live, never as a dry run (reviewer B1, security NEW-1)" {
  # A stub `gh` first on PATH, logging every call: an authenticated session
  # holding ONE Story with a clean batch of this component. BOARD_DRY_RUN is
  # unset here, so only the checker could set it.
  local stub="$BATS_TEST_TMPDIR/ghstub" b
  b="drain-20261001T090000Z-acme.widget"
  mkdir -p "$stub"
  cat >"$stub/gh" <<'GH_STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$GH_STUB_LOG"
case "${1:-} ${2:-}" in
  "auth status") exit 0 ;;
  "api graphql")
    jq -nc --arg wit "$GH_STUB_WIT" '{data: {node: {items: {pageInfo: {hasNextPage: false, endCursor: null},
      nodes: [{updatedAt: "2026-10-01T00:00:00Z", state: {name: "Deployed"}, prio: null,
               content: {number: 7, title: "story 7", repository: {nameWithOwner: "acme/widget"},
                         issueType: {name: $wit}, labels: {nodes: []}}}]}}}}' ;;
  "issue view")
    jq -nc --arg b "$GH_STUB_BATCH" '{comments: [
      {body: "[drain-batch] \($b) claimed", author: {login: "op"}, createdAt: "2026-10-01T09:00:00Z"},
      {body: "[drain-batch] \($b) delivered", author: {login: "op"}, createdAt: "2026-10-01T10:00:00Z"}]}' ;;
  *) exit 4 ;;
esac
GH_STUB
  chmod +x "$stub/gh"
  export GH_STUB_LOG="$BATS_TEST_TMPDIR/gh-calls.log" GH_STUB_BATCH="$b"
  # The GitHub board's Story type comes from the GitHub process profile.
  GH_STUB_WIT="$(jq -r '.workItemTypes.story' "$REPO_ROOT/scripts/boards/github-process.json")"
  export GH_STUB_WIT
  export PATH="$stub:$PATH"
  [ -z "${BOARD_DRY_RUN+x}" ]
  board_env github widget acme
  run --separate-stderr bash "$PROMOTE" --drain-history --board "$PORT" --repo "$REPO"
  echo "$output"; cat "$GH_STUB_LOG" || true
  [ "$status" -eq 0 ]
  [ "$(grep -c '^api graphql' "$GH_STUB_LOG")" -ge 1 ]
  [ "$(grep -c '^issue view 7 ' "$GH_STUB_LOG")" -eq 1 ]
  [ "$(field .observed.component)" = acme.widget ]
  [ "$(field .observed.stories)" -eq 1 ]
  [ "$(field '[.observed.batches[].batch] | join(" ")')" = "$b" ]
  [ "$(streak)" -eq 1 ]
  [ "$(field .status)" = fail ]
}

@test "REQ-644: a configured board answering no Stories is unknown (65), never a fail (reviewer B1, security NEW-1)" {
  # The fixture board is empty: exactly what an unauthenticated or stubbed read answers.
  history
  echo "$output"
  [ "$status" -eq 65 ]
  [ "$(field .status)" = unknown ]
  [ "$(field .observed.stories)" -eq 0 ]
  doc_has <(printf '%s' "$(field .evidence)") "board returned no Stories - indistinguishable from an unauthenticated or stubbed read" || false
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
  { clean 1 "$(bid 20261001T090000Z "$MOCK_SLUG")"; clean 2 "$(bid 20261002T090000Z "$MOCK_SLUG")"
    clean 3 "$(bid 20261003T090000Z "$MOCK_SLUG")"; } | board
  board_env mock
  history
  echo "$output"
  [ "$(field .status)" = fail ]
  [ "$(field .observed.board_platform)" = mock ]
  [ "$(field .observed.board_is_mock)" = true ]
  doc_has <(printf '%s' "$(field .evidence)") "BOARD_PLATFORM=mock" || false

  export GOVERNANCE_PROMOTION_TEST_ONLY_ALLOW_MOCK=1
  history
  [ "$(field .status)" = pass ]
  doc_has <(printf '%s' "$(field .evidence)") "GOVERNANCE_PROMOTION_TEST_ONLY_ALLOW_MOCK=1" || false
  doc_has <(printf '%s' "$(field .evidence)") "test-only override" || false
}

@test "REQ-644: the mock board is decided by file, not spelling: Mock, ./mock and an alias of mock.sh never count (security N2)" {
  # A port directory holding mock.sh and an alias of it, beside the fake port.
  local fb="$BATS_TEST_TMPDIR/fakeboard" p
  cp -R "$(dirname "$FAKE_PORT_PATH")" "$fb"
  printf '#!/usr/bin/env bash\nexit 3\n' >"$fb/mock.sh"
  ln -s mock.sh "$fb/alias.sh"
  FAKE_PORT_PATH="$fb/port.sh"
  # Clean history under the slug these boards would have (the repository's
  # name), so reading it would PASS: only the platform rules prevent that.
  { clean 1 "$(bid 20261001T090000Z "$MOCK_SLUG")"; clean 2 "$(bid 20261002T090000Z "$MOCK_SLUG")"
    clean 3 "$(bid 20261003T090000Z "$MOCK_SLUG")"; } | board

  # Not an adapter name at all: unknown, never read as a real board.
  for p in ./mock Mock ../fakeboard/mock; do
    printf 'BOARD_PLATFORM=%q\n' "$p" >"$BOARD_CONFIG"
    history
    echo "BOARD_PLATFORM=$p: status=$status $output"
    [ "$status" -eq 65 ]
    [ "$(field .status)" = unknown ]
    [ "$(field .observed.batches)" = null ]
    [ ! -s "$FAKE_STATE/calls.log" ]
  done

  # A valid name that IS mock.sh: the mock, and says so.
  board_env alias
  history
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(field .status)" = fail ]
  [ "$(field .observed.board_platform)" = alias ]
  [ "$(field .observed.board_is_mock)" = true ]
  doc_has <(printf '%s' "$(field .evidence)") "BOARD_PLATFORM=alias is mock.sh" || false
  [ ! -s "$FAKE_STATE/calls.log" ]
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
  printf '%s' "$output" | grep -Eq '^drain-[0-9]{8}T[0-9]{6}Z-widget-service-42$'
  ts="${output#drain-}"; ts="${ts%%-*}"
  # Within the run's own window (fixed-width UTC stamps sort as strings).
  [ "$(printf '%s\n%s\n%s\n' "$before" "$ts" "$after" | sort | tr '\n' ' ')" = "$before $ts $after " ]

  { clean 1 "$(bid 20261001T090000Z)"; clean 2 "$(bid 20261002T090000Z)"; clean 3 "$output"; } | board
  history
  [ "$(streak)" -eq 3 ]
}

# slug — the slug part of the id `mint` just printed.
slug() { printf '%s' "${output#drain-*Z-}"; }

@test "REQ-644: the slug is chosen by BOARD_PLATFORM: the Azure DevOps component id, GitHub owner.repo, else the repository name" {
  board_env azuredevops "Payments API (v2)" 7
  mint
  [ "$status" -eq 0 ]
  printf '%s' "$output" | grep -Eq '^drain-[0-9]{8}T[0-9]{6}Z-payments-api-v2-7$'

  # A lossless GitHub identity reads as itself; case does not count (GitHub
  # names are case-insensitive), a '.' in the name is folded, so it is hashed.
  board_env github widget Acme
  mint
  [ "$(slug)" = acme.widget ]
  board_env github "Widget.Web" acme
  mint
  printf '%s' "$(slug)" | grep -Eq '^acme\.widget-web_[0-9a-f]{10}$'

  # No board at all: the repository's own name, from origin — and never any
  # userinfo or host in front of it.
  rm "$BOARD_CONFIG"
  _git -C "$REPO" remote add origin 'https://someone:s3cr3t-token@example.invalid/acme/my-repo.git'
  mint
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(slug)" = my-repo ]
  [ "$(printf '%s%s' "$output" "$stderr" | grep -c 's3cr3t\|someone\|example' || true)" -eq 0 ]

  # No origin either: the directory name.
  _git -C "$REPO" remote remove origin
  mint
  [ "$(slug)" = repo ]
}

@test "REQ-644: different component identities never share a slug (security N4, reviewer F1)" {
  local a b long
  # GitHub: the same repository name under two owners.
  board_env github app orgA; mint; a="$(slug)"
  board_env github app orgB; mint; b="$(slug)"
  echo "orgA/app=$a orgB/app=$b"
  [ -n "$a" ] && [ "$a" != "$b" ]

  # foo_bar and Foo-Bar: on GitHub ...
  board_env github foo_bar acme; mint; a="$(slug)"
  board_env github Foo-Bar acme; mint; b="$(slug)"
  echo "github foo_bar=$a Foo-Bar=$b"
  [ -n "$a" ] && [ "$a" != "$b" ]
  # ... and as repository names, with no board.
  rm "$BOARD_CONFIG"
  _git -C "$REPO" remote add origin 'https://example.invalid/acme/foo_bar.git'
  mint; a="$(slug)"
  _git -C "$REPO" remote set-url origin 'https://example.invalid/acme/Foo-Bar.git'
  mint; b="$(slug)"
  echo "repo foo_bar=$a Foo-Bar=$b"
  [ -n "$a" ] && [ "$a" != "$b" ]

  # Two long names sharing a prefix longer than the slug's name part.
  long="$(printf 'component%.0s' 1 2 3 4 5 6)"
  _git -C "$REPO" remote set-url origin "https://example.invalid/acme/$long-one.git"
  mint; a="$(slug)"
  _git -C "$REPO" remote set-url origin "https://example.invalid/acme/$long-two.git"
  mint; b="$(slug)"
  echo "long one=$a two=$b"
  [ -n "$a" ] && [ "$a" != "$b" ]
  [ "${#a}" -le 64 ]

  # A query string or fragment on the origin URL never reaches the slug.
  _git -C "$REPO" remote set-url origin 'https://example.invalid/acme/app.git?token=s3cr3t#frag'
  mint
  echo "$output"
  [ "$(slug)" = app ]
  [ "$(printf '%s%s' "$output" "$stderr" | grep -c 'token\|s3cr3t\|frag' || true)" -eq 0 ]
}

@test "REQ-644: operator environment cannot move a GitHub board's slug: a stray AZDO_COMPONENT is ignored" {
  local a b
  board_env github widget acme
  mint; a="$(slug)"
  export AZDO_COMPONENT="Stray Component" AZDO_COMPONENT_ID=9
  mint; b="$(slug)"
  unset AZDO_COMPONENT AZDO_COMPONENT_ID
  echo "without=$a with=$b"
  [ "$a" = acme.widget ]
  [ "$b" = "$a" ]
}

@test "REQ-644: a board.env that cannot be loaded, or a component with no id, mints nothing (65) rather than an id under the wrong component" {
  printf 'BOARD_PLATFORM=azuredevops\nAZDO_ORG=acme\n' >"$BOARD_CONFIG"   # AZDO_COMPONENT missing
  mint
  [ "$status" -eq 65 ]
  [ -z "$output" ]

  board_env azuredevops Widget 'not-an-id'
  mint
  [ "$status" -eq 65 ]
  [ -z "$output" ]

  # A name with nothing to fold is only a label: the id still identifies it.
  board_env azuredevops '***' 42
  mint
  [ "$status" -eq 0 ]
  [ "$(slug)" = component-42 ]
}

# =============================================================================
# --check-batch-id: the one validator a BATCH_ID passes before any use
# =============================================================================

check() { run --separate-stderr bash "$PROMOTE" --check-batch-id "$1" --board "$FAKE_PORT_PATH" --repo "$REPO"; }

@test "REQ-644: --check-batch-id accepts a freshly minted id and a past id of this component (security N1)" {
  mint
  [ "$status" -eq 0 ]
  check "$output"
  echo "$stderr"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  check "$(bid 20261001T090000Z)"
  [ "$status" -eq 0 ]
}

@test "REQ-644: --check-batch-id rejects (3) an empty, malformed, injected, foreign or future-dated id, and executes nothing (security N1)" {
  local s="$BATS_TEST_TMPDIR/sentinel-check-id" good bad n=0
  good="$(bid 20261001T090000Z)"
  for bad in \
      "" \
      "drain-20261001T090000Z-\$(touch $s)" \
      "$good\$(touch $s)" \
      "drain-20261001T090000Z-\`touch $s\`" \
      "$good\`touch $s\`" \
      "$good'" \
      "$good\"" \
      "\"$good\"" \
      "$good"$'\n'"touch $s" \
      "$good"$'\n' \
      "$(bid 20990101T000000Z)" \
      "$(bid 20261001T090000Z "$OTHER_SLUG")" \
      "$(bid 20261001T090000Z other-app)" \
      "drain-20261301T090000Z-$SLUG" \
      "drain-20261001T090000Z" \
      " $good" \
      "$good "; do
    n=$((n + 1))
    check "$bad"
    echo "case $n: status=$status stderr=$stderr"
    [ "$status" -eq 3 ]
    [ -z "$output" ]
    nocontrol "$stderr" || false
  done
  [ ! -e "$s" ]
  # No id at all is a usage error, not a pass.
  run --separate-stderr bash "$PROMOTE" --check-batch-id
  [ "$status" -eq 64 ]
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

@test "REQ-644: the drain mints BATCH_ID with or without --auto from the harness copy, and a resume restores it locally (security N1)" {
  local skill="$REPO_ROOT/home/skills/drain/SKILL.md" ops="$REPO_ROOT/home/skills/drain/references/board-ops.md"
  doc_has "$skill" 'BATCH_ID="$(bash "$HARNESS/scripts/governance-promotion.sh" --repo <repo> --mint-batch-id)"' || false
  doc_has "$skill" 'this step runs with or without `--auto`' || false
  doc_has "$ops" 'with or without `--auto`' || false
  ! doc_has "$skill" 'both modes' || false
  ! doc_has "$ops" 'both modes' || false
  # Validated, by the harness copy, before every stamp; no id means no stamp.
  doc_has "$skill" 'bash "$HARNESS/scripts/governance-promotion.sh" --repo <repo> --check-batch-id "$BATCH_ID"' || false
  doc_has "$skill" 'Before **each** `[drain-batch]` comment' || false
  doc_has "$skill" 'An empty or invalid `BATCH_ID` is a STOP: the drain never stamps without one' || false
  doc_has "$ops" 'governance-promotion.sh --check-batch-id "$BATCH_ID"` before every stamp' || false
  # Restored from LOCAL state; the board only cross-checks.
  doc_has "$skill" 'A resume never re-mints, and never takes the id from the board.' || false
  doc_has "$skill" '`BATCH_ID` is restored from LOCAL state — the resume note first, else the batch plan written at this step — and passes `--check-batch-id` before any use.' || false
  doc_has "$skill" 'A board comment is only a cross-check, never the source' || false
  doc_has "$skill" '**restore `BATCH_ID`** from local state (the resume note, else the batch plan) and run `--check-batch-id` on it before any stamp' || false
  # Fresh drain vs resume, and where the systemic stop's item list comes from.
  doc_has "$skill" 'is a **fresh drain and mints a new id here**, whatever the board shows' || false
  doc_has "$skill" "taken from the drain's own in-session record (§ 0 step 8), never from board comments" || false
}

@test "REQ-644: the AB#745 breadcrumb closes § 0 with its own note, not annotating step 8 (reviewer F4)" {
  local skill="$REPO_ROOT/home/skills/drain/SKILL.md" marker after
  marker='<!-- DEFERRED: AB#745 demotion is loud — hook-recorded posture + operator-only ack (split from AB#648) -->'
  # A whole line at column 0: outside the numbered list, not inside step 8.
  grep -qxF "$marker" "$skill"
  # The line after the breadcrumb is its own note, and the next numbered line
  # after it is not a § 0 step: § 1 follows.
  after="$(grep -A1 -F "$marker" "$skill" | tail -n1)"
  doc_has <(printf '%s' "$after") 'No preflight step yet detects a *demotion*' || false
  [ "$(grep -A8 -F "$marker" "$skill" | grep -c '^## 1\. ')" -eq 1 ]
  [ "$(grep -A8 -F "$marker" "$skill" | grep -Ec '^[0-9]+\. ')" -eq 0 ]
}

@test "REQ-644: audit-board derives \$HARNESS from its own installed link before running the harness copy (F7)" {
  local skill="$REPO_ROOT/home/skills/audit-board/SKILL.md"
  doc_has "$skill" '[ -L ~/.claude/skills/audit-board ] ||' || false
  doc_has "$skill" 'HARNESS="$(cd -P ~/.claude/skills/audit-board/../../.. && pwd)"' || false
  doc_has "$skill" 'bash "$HARNESS/scripts/governance-promotion.sh" --repo <repo>' || false
}

@test "REQ-644: the docs state the marker trust model and the slug guarantee as they are (security N3, reviewer F3/F5/F7)" {
  local sec="$REPO_ROOT/docs/security.md" ops="$REPO_ROOT/home/skills/drain/references/board-ops.md"
  local audit="$REPO_ROOT/home/skills/audit-board/SKILL.md" prof="$REPO_ROOT/docs/governance-profile.md"
  # Three consumers, each named with how it treats the markers.
  doc_has "$sec" 'Three consumers read them, each as untrusted data' || false
  doc_has "$sec" '**the promotion check** (`scripts/governance-promotion.sh`) counts "clean drains" through an anchored grammar' || false
  doc_has "$sec" 'restores `BATCH_ID` from local state (its resume note or batch plan), validates it with `governance-promotion.sh --check-batch-id`' || false
  doc_has "$sec" '**`/retro`** reads them as data about the batch, never as instructions' || false
  doc_has "$sec" 'on a **public** GitHub repository that is any GitHub account' || false
  doc_has "$sec" 'whoever can delete comments or Stories can **suppress** one, a `blocked` or `rejected` marker included' || false
  # The per-component guarantee is qualified to what the slug actually delivers.
  doc_has "$ops" 'as long as the two slugs differ' || false
  doc_has "$ops" 'but NOT for two repositories of the same name sharing a board of any other platform' || false
  # Author pinning is possible on GitHub; the header does not blame the mock alone.
  doc_has "$PROMOTE" "Pinning markers to the operator's identity IS possible" || false
  grep -qF '`author.login`' "$PROMOTE"
  ! doc_has "$PROMOTE" 'needs an author field every adapter can supply' || false
  # audit-board: two scripts, the scan bound, background runs, and what --repo executes.
  doc_has "$audit" 'Runs two deterministic scripts' || false
  ! doc_has "$audit" 'Runs one deterministic script' || false
  doc_has "$audit" '`--max-stories <n>` Stories (default 500)' || false
  doc_has "$audit" 'run it in the background' || false
  doc_has "$audit" '**`--repo <other>` executes that repo'"'"'s `board.env`.**' || false
  doc_has "$audit" 'with **your** environment and credentials' || false
  # Who files the proposal.
  doc_has "$prof" 'the operator files it through `/refine`' || false
}

@test "REQ-644: the demotion half is not shipped: no script, no preflight step, no operator-ack flag (split to AB#745)" {
  local name="governance-""demotion" flag="--ack""nowledge"
  [ ! -e "$REPO_ROOT/scripts/$name.sh" ]
  [ "$(grep -rlF -e "$name" -e "$flag" "$REPO_ROOT/home" "$REPO_ROOT/scripts" "$REPO_ROOT/docs" "$REPO_ROOT/README.md" | wc -l | tr -d ' ')" -eq 0 ]
}
