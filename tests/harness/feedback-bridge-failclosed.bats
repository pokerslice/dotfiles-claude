#!/usr/bin/env bats
#
# The intake bridge (AB#656, towards REQ-652): what it does when something
# answers badly. Two kinds of failure, kept apart:
#   STOP  the intake, the board or the board's configuration cannot be trusted:
#         nothing (more) is created, exit 3;
#   SKIP  one issue cannot be read, built or created: that issue is named on
#         stderr, the others are imported, exit 3.
# Plus the dry run, and which board the bridge reaches. The per-run caps and
# the issue-list checks are in feedback-bridge-caps.bats. Fixtures:
# feedback-bridge.bash.

bats_require_minimum_version 1.5.0

load feedback-bridge

setup() { bridge_setup; }

# --- STOP: the board cannot say what was imported -------------------------------

# @verifies REQ-652: a board that cannot say what was imported gets nothing written.
@test "REQ-652: an unreadable board, or a list_items that fails, answers a non-array or nothing, imports nothing and FAILS (exit 3); no issue is even read" {
  pin_bridge
  patch_mock
  mock_board
  issue 1 "first" "one"
  cp "$MOCK_BOARD_STATE" "${T}/good-state.json"
  printf 'not json\n' >"$MOCK_BOARD_STATE"
  run --separate-stderr bash "$BRIDGE"
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"the board could not list its existing items"* ]] || false
  [ "$(cat "$MOCK_BOARD_STATE")" = "not json" ]
  cp "${T}/good-state.json" "$MOCK_BOARD_STATE"
  for mode in fail shape none; do
    run --separate-stderr env MOCK_LIST="$mode" bash "$BRIDGE"
    [ "$status" -eq 3 ] || { echo "MOCK_LIST=$mode: exit $status"; false; }
    [[ "$stderr" == *"the board could not list its existing items"* ]] || { echo "MOCK_LIST=$mode: $stderr"; false; }
  done
  [ "$(story_count)" -eq 0 ]
  [ "$(views)" -eq 0 ]
}

@test "REQ-652: list_items answered in DRY-RUN mode (an empty-looking board) is not trusted: no import, exit 3, so no duplicates can follow" {
  pin_bridge
  patch_mock
  mock_board
  issue 1 "first" "one"
  seed_imported 1 1
  run --separate-stderr env MOCK_LIST=dry bash "$BRIDGE"
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"no-write (DRY-RUN) mode"* ]] || false
  [ "$(story_count)" -eq 1 ]
  [ "$(views)" -eq 0 ]
}

# @verifies REQ-652: no-write mode is read from the adapter's own marker line, never from a quoted word.
@test "REQ-652: only an adapter's own [DRY-RUN] marker line is its no-write mode: a diagnostic quoting DRY-RUN mid-line stops nothing; the marker still does (falsified with a substring match)" {
  issue 1 "first" "one"
  for v in guarded mutant; do
    if [ "$v" = guarded ]; then pin_bridge; else mutant - "s/^_BR_DRY_RE=.*/_BR_DRY_RE='DRY-RUN'/"; fi
    patch_mock
    rm -f "${T}/mock-board.json"
    mock_board
    if [ "$v" = guarded ]; then
      run --separate-stderr env MOCK_LIST=quote MOCK_CREATE=quote bash "$BRIDGE"
      [ "$status" -eq 0 ] || { echo "guarded: exit $status: $stderr"; false; }
      [[ "$stderr" == *"board: "*"note: an item title quotes"* ]] || { echo "the list diagnostic was not relayed: $stderr"; false; }
      [[ "$stderr" == *"board: "*"note: a title here says DRY-RUN"* ]] || { echo "the create diagnostic was not relayed: $stderr"; false; }
      [[ "$stderr" != *"no-write (DRY-RUN) mode"* ]] || false
      [[ "$output" == *"imported acme/harness#1 as board item"* ]] || false
      [ "$(story_count)" -eq 1 ]
      # the positive control: the adapter's real marker line, on a read and on a create, still stops
      rm -f "${T}/mock-board.json"
      mock_board
      run --separate-stderr env MOCK_LIST=dry bash "$BRIDGE"
      [ "$status" -eq 3 ]
      [[ "$stderr" == *"answered list_items in its no-write (DRY-RUN) mode"* ]] || false
      run --separate-stderr env MOCK_CREATE=dry bash "$BRIDGE"
      [ "$status" -eq 3 ]
      [[ "$stderr" == *"no-write (DRY-RUN) mode; acme/harness#1 was not created"* ]] || false
    else
      # a substring match takes the quoted word for the mode: on the read, and on the create
      run --separate-stderr env MOCK_LIST=quote bash "$BRIDGE"
      [ "$status" -eq 3 ] || { echo "mutant: list exit $status"; false; }
      [[ "$stderr" == *"answered list_items in its no-write (DRY-RUN) mode"* ]] || { echo "mutant: the anchor was not load-bearing (list)"; false; }
      run --separate-stderr env MOCK_CREATE=quote bash "$BRIDGE"
      [ "$status" -eq 3 ] || { echo "mutant: create exit $status"; false; }
      [[ "$stderr" == *"no-write (DRY-RUN) mode; acme/harness#1 was not created"* ]] || { echo "mutant: the anchor was not load-bearing (create)"; false; }
    fi
  done
}

@test "REQ-652: an Azure DevOps board with no credential answers list_items in DRY-RUN; the bridge fails closed and sends nothing" {
  pin_bridge
  issue 1 "first" "one"
  mkdir -p "${T}/net"
  for c in curl az; do
    printf '#!/usr/bin/env bash\necho "%s $*" >>"%s/net.log"\nexit 1\n' "$c" "$T" >"${T}/net/${c}"
    chmod +x "${T}/net/${c}"
  done
  printf 'BOARD_PLATFORM=azuredevops\nAZDO_ORG=example-org\nAZDO_PROJECT=example-project\nAZDO_COMPONENT=%s\nAZDO_COMPONENT_ID=252\n' "$COMP" >"${T}/azdo.env"
  run --separate-stderr env PATH="${T}/net:${PATH}" BOARD_CONFIG="${T}/azdo.env" bash "$BRIDGE"
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"no-write (DRY-RUN) mode"* ]] || false
  [[ "$stderr" == *"nothing was imported"* ]] || false
  [ ! -e "${T}/net.log" ]
  no_match "$GH_LOG" '^ARGV: <issue>'
}

# --- the dry run -----------------------------------------------------------------

# @verifies REQ-652: a dry run says what it would import and creates nothing.
@test "REQ-652: with BOARD_DRY_RUN set (environment or board.env) the bridge lists what it would import, creates nothing, exits 1" {
  pin_bridge
  mock_board
  issue 7 "a question" "how do I x?"
  hostile_fixture
  issue 8 "$HOSTILE_TITLE" "$HOSTILE_BODY"
  before="$(cat "$MOCK_BOARD_STATE")"
  run --separate-stderr env BOARD_DRY_RUN=1 bash "$BRIDGE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"would import acme/harness#7 (unparsed)"* ]] || false
  [[ "$output" == *"would import acme/harness#8 (unparsed) FLAGGED instruction-like: ignore-instructions"* ]] || false
  [[ "$output" == *"nothing was created"* ]] || false
  [ "$(cat "$MOCK_BOARD_STATE")" = "$before" ]
  printf 'BOARD_DRY_RUN=1\n' >>"$BOARD_CONFIG"
  run --separate-stderr bash "$BRIDGE"
  [ "$status" -eq 1 ]
  [ "$(cat "$MOCK_BOARD_STATE")" = "$before" ]
}

# github_env <owner> <repo> [extra...] — a github board.env. Offline: the gh
# stub answers `auth status` and FAILS every `gh api` call, so a board read
# that gets past the bridge's guards fails as "could not list its existing
# items".
github_env() {
  printf 'BOARD_PLATFORM=github\nGITHUB_OWNER=%s\nGITHUB_REPO=%s\nGITHUB_PROJECT_ID=PVT_kwHOexample\nGITHUB_PROJECT_NUMBER=1\n' "$1" "$2" >"${T}/github.env"
  shift 2
  for kv in "$@"; do printf '%s\n' "$kv" >>"${T}/github.env"; done
  export BOARD_CONFIG="${T}/github.env"
}

@test "REQ-652: a dry run on a github board cannot read what is already imported (the adapter stubs list_items in that mode): exit 3, nothing created" {
  pin_bridge
  issue 1 "first" "one"
  github_env acme board-elsewhere BOARD_DRY_RUN=1
  run --separate-stderr bash "$BRIDGE"
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"answered list_items in its no-write (DRY-RUN) mode"* ]] || false
  [[ "$output" != *"would import"* ]] || false
  no_match "$GH_LOG" '^ARGV: <issue> <view>|^ARGV: <api>'
}

# --- the board the bridge reaches ---------------------------------------------------

# @verifies REQ-652: the bridge never files its items on the public intake itself.
@test "REQ-652: a github board that IS the intake repository (any case) is refused (exit 3) before the board is read; another repository is not (falsified without the guard)" {
  pin_bridge
  issue 1 "first" "one"
  for coords in "acme harness" "ACME Harness" "Acme HARNESS"; do
    # shellcheck disable=SC2086  # owner and repo
    github_env $coords
    run --separate-stderr bash "$BRIDGE"
    [ "$status" -eq 3 ] || { echo "board ${coords}: exit $status"; false; }
    [[ "$stderr" == *"which is the public intake itself"* ]] || { echo "board ${coords}: $stderr"; false; }
    no_match "$GH_LOG" '^ARGV: <api>|^ARGV: <issue> <view>'
  done
  # the positive control: another repository passes the guard and the board is read (the stub then fails the read)
  github_env acme board-elsewhere
  run --separate-stderr bash "$BRIDGE"
  [ "$status" -eq 3 ]
  [[ "$stderr" != *"public intake itself"* ]] || false
  [[ "$stderr" == *"the board could not list its existing items"* ]] || { echo "$stderr"; false; }
  # falsification: without the guard the intake repository is read as the board
  mutant intake-board
  github_env ACME Harness
  run --separate-stderr bash "$BRIDGE"
  [[ "$stderr" != *"public intake itself"* ]] || false
  [[ "$stderr" == *"the board could not list its existing items"* ]] || { echo "mutant: the guard was not load-bearing: $stderr"; false; }
}

# @verifies REQ-652: an inherited git environment cannot point the bridge at another repository's board.
@test "REQ-652: an inherited GIT_DIR/GIT_WORK_TREE naming another repository with its own board.env does not move the import there (falsified without the git-env guard)" {
  mkdir -p "${T}/other"
  git -C "${T}/other" init -q
  for v in guarded mutant; do
    if [ "$v" = guarded ]; then pin_bridge; else mutant git-env; fi
    mock_board_at "$HROOT"
    rm -f "${T}/other/board-state.json"
    mock_board_at "${T}/other"
    issue 1 "first" "one"
    run --separate-stderr env -u BOARD_CONFIG -u MOCK_BOARD_STATE \
      GIT_DIR="${T}/other/.git" GIT_WORK_TREE="${T}/other" GIT_CEILING_DIRECTORIES="${T}" \
      bash "$BRIDGE"
    [ "$status" -eq 0 ] || { echo "$v: $stderr"; false; }
    here="$(jq --arg w "$WIT_STORY" '[.items[] | select(.type == $w)] | length' "${HROOT}/board-state.json")"
    there="$(jq --arg w "$WIT_STORY" '[.items[] | select(.type == $w)] | length' "${T}/other/board-state.json")"
    if [ "$v" = guarded ]; then
      [ "${here}:${there}" = "1:0" ] || { echo "guarded: harness board ${here}, other board ${there}"; false; }
    else
      [ "${here}:${there}" = "0:1" ] || { echo "mutant: the git-env guard was not load-bearing (harness ${here}, other ${there})"; false; }
    fi
  done
}

# @verifies REQ-652: a relative BOARD_CONFIG cannot silently name the harness checkout's board.env.
@test "REQ-652: a relative BOARD_CONFIG is refused (exit 3) before the board is read (falsified: without the guard it names the harness checkout's board.env, not the caller's)" {
  issue 1 "first" "one"
  for v in guarded mutant; do
    if [ "$v" = guarded ]; then pin_bridge; else mutant relative-config; fi
    mock_board_at "$HROOT"
    rm -f "${T}/work/board-state.json"
    mock_board_at "${T}/work"
    [ "$PWD" = "${T}/work" ]
    run --separate-stderr env -u MOCK_BOARD_STATE BOARD_CONFIG=board.env bash "$BRIDGE"
    here="$(jq --arg w "$WIT_STORY" '[.items[] | select(.type == $w)] | length' "${HROOT}/board-state.json")"
    there="$(jq --arg w "$WIT_STORY" '[.items[] | select(.type == $w)] | length' "${T}/work/board-state.json")"
    if [ "$v" = guarded ]; then
      [ "$status" -eq 3 ] || { echo "guarded: exit $status"; false; }
      [[ "$stderr" == *"BOARD_CONFIG 'board.env' is a relative path"*"Nothing was imported."* ]] || { echo "$stderr"; false; }
      [ "${here}:${there}" = "0:0" ]
      [ "$(views)" -eq 0 ]
    else
      [ "$status" -eq 0 ] || { echo "mutant: exit $status: $stderr"; false; }
      [ "${here}:${there}" = "1:0" ] || { echo "mutant: harness ${here}, caller ${there}"; false; }
    fi
  done
}

# --- SKIP: one issue never halts the rest -------------------------------------------

# @verifies REQ-652: an issue that cannot be read or created is skipped and named; the rest are imported, and the run FAILS.
@test "REQ-652: an issue gh cannot read and one whose create fails are each skipped and named (exit 3, no success summary); the others are imported; a re-run imports exactly the two" {
  pin_bridge
  patch_mock
  mock_board
  gh_variant
  for i in 1 2 3 4; do issue "$i" "issue $i" "body $i"; done
  run --separate-stderr env GH_VIEW_FAIL=2 MOCK_FAIL_KEY="#3]" bash "$BRIDGE"
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"gh could not read issue 2"* ]] || false
  [[ "$stderr" == *"issue #2 was NOT imported"* ]] || false
  [[ "$stderr" == *"the board did not create an item for acme/harness#3"*"issue #3 was NOT imported"* ]] || false
  [[ "$stderr" == *"bridge: FAILED: not imported: #2 #3."* ]] || false
  [[ "$output" == *"imported acme/harness#1 as board item"* ]] || false
  [[ "$output" == *"imported acme/harness#4 as board item"* ]] || false
  [[ "$output" != *"acme/harness#2 as"* ]] || false
  [[ "$output" != *"acme/harness#3 as"* ]] || false
  [[ "$output" != *"bridge: "*" imported, "* ]] || false
  [ "$(story_count)" -eq 2 ]
  [ "$(story 2)" = "null" ]
  [ "$(story 3)" = "null" ]
  : >"$GH_LOG"
  run --separate-stderr bash "$BRIDGE"
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  [ "$(story_count)" -eq 4 ]
  [[ "$output" == *"bridge: 2 imported, 2 already imported"* ]] || false
  [ "$(views)" -eq 2 ]
}

@test "REQ-652: a gh view answering non-JSON, the wrong issue, a record without a title or a non-string body skips that issue (exit 3); the next issue is still imported" {
  pin_bridge
  mock_board
  issue 2 "the good one" "fine"
  for bad in '<html>oops</html>' '{"number":99,"title":"someone else","body":"x"}' '{"number":1,"body":"no title"}' \
             '{"number":1,"title":"t","body":["not","a","string"]}'; do
    printf '%s\n' "$bad" >"${GH_STUB_DIR}/1.json"
    run --separate-stderr bash "$BRIDGE"
    [ "$status" -eq 3 ] || { echo "view '$bad': exit $status"; false; }
    [[ "$stderr" == *"gh returned an unreadable record for issue 1"* ]] || { echo "view '$bad': $stderr"; false; }
    [[ "$stderr" == *"not imported: #1."* ]] || false
    [ "$(story 1)" = "null" ]
  done
  [ "$(story_count)" -eq 1 ]
  [ "$(story 2 | jq -r '.title')" = "[intake acme/harness#2] the good one" ]
}

# @verifies REQ-652: an issue whose item cannot be built is never imported degraded.
@test "REQ-652: an issue whose title cannot be extracted fails that issue (exit 3) instead of importing it as '(no title)' (falsified without the explicit check)" {
  issue 1 "a real title" "body"
  issue 2 "fine" "fine"
  for v in guarded mutant; do
    if [ "$v" = guarded ]; then
      mutant - "s/_fb_jq -j '.title | explode/false | _fb_jq -j '.title | explode/"
    else
      mutant build-check "s/_fb_jq -j '.title | explode/false | _fb_jq -j '.title | explode/"
    fi
    rm -f "${T}/mock-board.json"
    mock_board
    run --separate-stderr bash "$BRIDGE"
    if [ "$v" = guarded ]; then
      [ "$status" -eq 3 ] || { echo "guarded: exit $status"; false; }
      [[ "$stderr" == *"could not build the item for issue 1 (title)"* ]] || false
      [[ "$stderr" == *"not imported: #1 #2."* ]] || false
      [ "$(story_count)" -eq 0 ]
    else
      [ "$(story 1 | jq -r '.title')" = "[intake acme/harness#1] (no title)" ] || { echo "mutant: the check was not load-bearing"; false; }
    fi
  done
}

# --- the read-back ---------------------------------------------------------------

# @verifies REQ-652: an item counts as imported only when the board returns it with its key.
@test "REQ-652: a create whose id the read-back cannot find, or whose item lost its key, is not counted (exit 3) and stops further creates: at most one unconfirmed item per run (falsified without the read-back)" {
  pin_bridge
  patch_mock
  mock_board
  issue 1 "first" "one"
  issue 2 "second" "two"
  run --separate-stderr env MOCK_CREATE=ghost bash "$BRIDGE"
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"the board reported item 999999 for acme/harness#1, but reading it back did not return that item with its key '[intake acme/harness#1]' and type '${WIT_STORY}'"* ]] || false
  [[ "$stderr" == *"No further items are created in this run"* ]] || false
  [[ "$stderr" == *"not imported: #1."*"1 left for a later run"* ]] || false
  [[ "$output" != *"imported acme/harness#1 as board item"* ]] || false
  [ "$(story_count)" -eq 0 ]
  # an item that lost its key is the duplicate risk: the next run cannot see it.
  # It is reported, and it is the ONLY item that run creates.
  run --separate-stderr env MOCK_CREATE=retitle bash "$BRIDGE"
  [ "$status" -eq 3 ]
  [ "$(story_count)" -eq 1 ]
  lost="$(stories | jq -r '.[0].id')"
  [[ "$stderr" == *"the board reported item ${lost} for acme/harness#1"* ]] || false
  [[ "$stderr" == *"1 left for a later run"* ]] || false

  # falsification: without the read-back (its type check included) the ghost id is claimed as an import
  mutant read-back '/# falsify:read-back-type$/d'
  patch_mock
  rm -f "${T}/mock-board.json"
  mock_board
  run --separate-stderr env MOCK_CREATE=ghost bash "$BRIDGE"
  [ "$status" -eq 0 ] || { echo "mutant: exit $status"; false; }
  [[ "$output" == *"imported acme/harness#1 as board item 999999"* ]] || { echo "mutant: the read-back was not load-bearing"; false; }
}

# @verifies REQ-652: an item counts as imported only when the board returns it as the profile's story type.
@test "REQ-652: a create whose read-back returns an item of another work-item type is not counted (exit 3) and stops further creates (falsified without the type check)" {
  other="$(jq -r '.workItemTypes.feature' "$PROFILE")"
  [ "$other" != "$WIT_STORY" ]
  issue 1 "first" "one"
  issue 2 "second" "two"
  for v in guarded mutant; do
    if [ "$v" = guarded ]; then pin_bridge; else mutant read-back-type; fi
    patch_mock
    rm -f "${T}/mock-board.json"
    mock_board
    run --separate-stderr env MOCK_CREATE=retype MOCK_RETYPE_WIT="$other" bash "$BRIDGE"
    typed="$(jq -c --arg w "$other" '[.items[] | select(.type == $w) | .title]' "$MOCK_BOARD_STATE")"
    if [ "$v" = guarded ]; then
      [ "$status" -eq 3 ] || { echo "guarded: exit $status"; false; }
      # the item exists, with its key, but as the wrong type: reported, not counted, and the only one created
      [ "$typed" = '["[intake acme/harness#1] first"]' ] || { echo "guarded: $typed"; false; }
      id="$(jq -r --arg w "$other" '.items[] | select(.type == $w) | .id' "$MOCK_BOARD_STATE")"
      [[ "$stderr" == *"the board reported item ${id} for acme/harness#1, but reading it back did not return that item with its key '[intake acme/harness#1]' and type '${WIT_STORY}'"* ]] || { echo "$stderr"; false; }
      [[ "$stderr" == *"not imported: #1."*"1 left for a later run"* ]] || false
      [[ "$output" != *"as board item"* ]] || false
      [ "$(story_count)" -eq 0 ]
    else
      [ "$status" -eq 0 ] || { echo "mutant: exit $status: $stderr"; false; }
      [[ "$output" == *"imported acme/harness#1 as board item"* ]] || { echo "mutant: the type check was not load-bearing"; false; }
      [ "$(jq 'length' <<<"$typed")" -eq 2 ]
    fi
  done
}

@test "REQ-652: a create_item that returns no id, a non-numeric id or a failure is never reported as an import (exit 3); one answered in DRY-RUN stops the creates" {
  pin_bridge
  patch_mock
  mock_board
  issue 1 "first" "one"
  issue 2 "second" "two"
  for mode in noid junk fail; do
    run --separate-stderr env MOCK_CREATE="$mode" bash "$BRIDGE"
    [ "$status" -eq 3 ] || { echo "MOCK_CREATE=$mode: exit $status"; false; }
    [[ "$output" != *"as board item"* ]] || { echo "MOCK_CREATE=$mode: claimed an import"; false; }
    [[ "$output" != *"bridge: "*" imported, "* ]] || { echo "MOCK_CREATE=$mode: printed a success summary"; false; }
    [[ "$stderr" == *"not imported: #1 #2."*"Imported in this run: 0;"* ]] || { echo "MOCK_CREATE=$mode: $stderr"; false; }
    if [ "$mode" = fail ]; then
      [[ "$stderr" == *"the board did not create an item for acme/harness#1 (create_item exit 3); issue #1 was NOT imported (the run goes on; a re-run retries it)"* ]] || { echo "fail: $stderr"; false; }
    else
      # exit 0 without an id: the board may have created it, so it is unconfirmed, not "not created"
      [[ "$stderr" == *"create_item for acme/harness#1 exited 0 but printed no item id, so its result is unconfirmed; issue #1 is NOT counted as imported (the run goes on; if the board did create the item, a re-run's dedupe finds it)"* ]] || { echo "$mode: $stderr"; false; }
      [[ "$stderr" != *"did not create an item"* ]] || { echo "$mode: says the board did not create it"; false; }
      [[ "$stderr" != *"a re-run retries it"* ]] || { echo "$mode: promises a retry"; false; }
    fi
  done
  run --separate-stderr env MOCK_CREATE=dry bash "$BRIDGE"
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"no-write (DRY-RUN) mode; acme/harness#1 was not created, and nothing more will be"* ]] || false
  [[ "$stderr" == *"not imported: #1."*"1 left for a later run"* ]] || false
  [ "$(story_count)" -eq 0 ]
}

@test "REQ-652: a mock board with no write identity creates nothing; the bridge FAILS rather than report an import" {
  pin_bridge
  mock_board
  issue 7 "a question" "how do I x?"
  # The mock's identity is write access to its state file (REQ-524).
  chmod 444 "$MOCK_BOARD_STATE"
  before="$(cat "$MOCK_BOARD_STATE")"
  run --separate-stderr bash "$BRIDGE"
  chmod 644 "$MOCK_BOARD_STATE"
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"no-write (DRY-RUN) mode; acme/harness#7 was not created"* ]] || false
  [[ "$output" != *"imported acme/harness#7"* ]] || false
  [ "$(cat "$MOCK_BOARD_STATE")" = "$before" ]
}

# --- an empty intake ------------------------------------------------------------------

@test "REQ-652: an empty intake (no open issues) is a clean no-op with exit 0" {
  pin_bridge
  mock_board
  run --separate-stderr bash "$BRIDGE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"0 open issue(s) considered"* ]] || false
  [[ "$output" == *"bridge: 0 imported, 0 already imported"* ]] || false
  [ "$(story_count)" -eq 0 ]
}
