# tests/harness/governance-promotion.bash — fixtures shared by
# governance-promotion.bats and governance-drain-history.bats (AB#648).
#
# COST IS A DESIGN CONSTRAINT HERE. A first version built every board through
# the real mock port (~1.3 s per create_item/add_comment, ~160 calls) and
# re-ran git init + commit per test; the file took ~25 minutes serially. Now:
#   * the eligible repo is built ONCE per file (setup_file) and copied per test;
#   * a board is ONE JSON document written with ONE jq call, served by a fake
#     port (fake_board) that answers list_items/get_comments from it;
#   * the fake board's load-process.sh is a stub that names the Story type —
#     the real one costs ~1.2 s of jq per run, and the promotion check reads
#     only WIT_STORY from it. Its load-config.sh is the REAL one (cheap), so
#     platform and component come out of board.env exactly as the port reads
#     them. ONE end-to-end test in governance-promotion.bats keeps the real
#     mock port and the real loaders in the loop.
#
# Fixture repos are "really provisioned" — a GitHub forge.env, an Azure DevOps
# board.env — so the promotion check accepts them WITHOUT the test-only mock
# override; the tests that need a mock name the override themselves.
#
# Loaded by the .bats files: the constants are used there (SC2034), and
# $output/$stderr are set by bats' `run` (SC2154).
# shellcheck disable=SC2034,SC2154

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
PROMOTE="${REPO_ROOT}/scripts/governance-promotion.sh"
RESOLVER="${REPO_ROOT}/scripts/governance-profile.sh"
PORT="${REPO_ROOT}/scripts/boards/port.sh"
PROCESS_JSON="${REPO_ROOT}/scripts/boards/default-process.json"

# The component the fixture board is configured for, and its batch-id slug
# (Azure DevOps: the folded name labels the component id, which is the identity).
COMPONENT="Widget Service"
COMPONENT_ID=42
SLUG="widget-service-42"
# A second component on the same board, and its slug.
OTHER_COMPONENT="Other App"
OTHER_ID=43
OTHER_SLUG="other-app-43"
# A board that is neither Azure DevOps nor GitHub (the mock) has no component
# identity: the slug is the repository's name, and the fixture repo is "repo".
MOCK_SLUG="repo"

GOVERNED='{"governance":"governed","protected":["src/**"]}'
ADOPTING='{"governance":"adopting","protected":["src/**"]}'
REGULATED='{"governance":"regulated","protected":["src/**"]}'

# Annotation tokens for fixture repos are assembled at runtime, for the reason
# tests/harness/requirement-adoption.bats gives: tests/ is a scanned adoption
# root of this harness, and a literal fixture annotation here would enrol the
# fixture id into the harness's own manifest check.
tapname() { printf '@%s "REQ-%s: a scenario assertion" { true; }\n' 'test' "$1"; }

_git() { git -c user.name=t -c user.email=t@example.invalid -c core.hooksPath=/dev/null -c init.defaultBranch=main "$@"; }

# promotion_setup_file — the per-file template repo and fake board code.
promotion_setup_file() {
  export GIT_CONFIG_NOSYSTEM=1
  local t="$BATS_FILE_TMPDIR/template"
  mkdir -p "$t/.claude" "$t/tests" "$t/scripts/forge"
  printf '{"governance":"adopting","dials":{"coverage":"gate"},"protected":["src/**"]}' >"$t/.claude/gate.json"
  printf '{"test_roots":["tests"],"requirements":[{"id":"REQ-%s"}]}' 9001 >"$t/.claude/requirements.json"
  tapname 9001 >"$t/tests/sample-9001.bats"
  printf 'FORGE_PLATFORM=github\nFORGE_GITHUB_OWNER=acme\nFORGE_GITHUB_REPO=widget\n' >"$t/forge.env"
  printf '#!/usr/bin/env bash\n' >"$t/scripts/forge/queue.sh"
  printf '{"schema":"queue-gate/v1","gate":"true"}' >"$t/scripts/queue-gate.json"
  _git -C "$t" init -q
  _git -C "$t" add -A
  _git -C "$t" commit -qm fixture

  local f="$BATS_FILE_TMPDIR/fakeboard"
  mkdir -p "$f"
  cp "$REPO_ROOT/scripts/boards/load-config.sh" "$f/load-config.sh"
  printf 'WIT_STORY=%q\nexport WIT_STORY\n' "$(jq -r '.workItemTypes.story' "$PROCESS_JSON")" >"$f/load-process.sh"
  # The fake port: comments are returned VERBATIM (never sanitized), so the
  # checker's own handling of hostile text is what is under test. Every call is
  # logged, so a test can count them.
  cat >"$f/port.sh" <<'FAKE_PORT'
#!/usr/bin/env bash
printf '%s %s\n' "$1" "${2:-}" >>"$FAKE_STATE/calls.log"
case "$1" in
  list_items)
    [ ! -f "$FAKE_STATE/list-fails" ] || exit 3
    # Behave as a LIVE adapter does under BOARD_DRY_RUN=1: announce a dry run
    # and answer [] without reading the board.
    if [ -f "$FAKE_STATE/live-dry-run" ] && [ "${BOARD_DRY_RUN:-}" = 1 ]; then echo '[]'; exit 0; fi
    jq -c '[keys_unsorted[] | {id: .}]' "$FAKE_STATE/board.json" ;;
  get_comments)
    [ ! -f "$FAKE_STATE/comments-fail" ] || exit 3
    # A port that reads its stdin: it must not be able to eat the checker's
    # list of ids still to read.
    [ ! -f "$FAKE_STATE/eats-stdin" ] || cat >/dev/null
    jq -c --arg id "$2" 'if has($id) then .[$id] | map({text: ., author: null, date: null}) else error("gone") end' \
      "$FAKE_STATE/board.json" 2>/dev/null || exit 1 ;;
  *) exit 2 ;;
esac
FAKE_PORT
  FAKE_PORT_PATH="$f/port.sh"
  export FAKE_PORT_PATH
}

# promotion_setup — per test: a private HOME, a copy of the template repo, an
# empty fake board, and a board.env naming the fixture component.
promotion_setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  export GIT_CONFIG_NOSYSTEM=1
  unset GIT_DIR GIT_WORK_TREE
  unset BOARD_PLATFORM BOARD_CONFIG MOCK_BOARD_STATE BOARD_PROFILE BOARD_DRY_RUN
  unset AZDO_ORG AZDO_PROJECT AZDO_COMPONENT AZDO_COMPONENT_ID GITHUB_OWNER GITHUB_REPO GITHUB_PROJECT_ID
  unset FORGE_PLATFORM FORGE_CONFIG GOVERNANCE_PROMOTION_TEST_ONLY_ALLOW_MOCK
  REPO="$BATS_TEST_TMPDIR/repo"
  cp -R "$BATS_FILE_TMPDIR/template" "$REPO"
  export FAKE_STATE="$BATS_TEST_TMPDIR/fakestate"
  mkdir -p "$FAKE_STATE"
  printf '{}' >"$FAKE_STATE/board.json"
  export BOARD_CONFIG="$BATS_TEST_TMPDIR/board.env"
  board_env azuredevops "$COMPONENT"
}

# board_env azuredevops <component> [component-id]
# board_env github <repo> [owner]
# board_env <other-platform> [component] — rewrite the board.env the check reads
# (board.env is data parsed by scripts/boards/load-config.sh, never sourced
# (AB#742): each value is double-quoted the way an operator writes it. The
# parser takes it literally and refuses `"`, `$`, `\` or a backtick inside double
# quotes, so no caller may pass a value containing one).
# DEFERRED: AB#762 the refused-characters list above omits ';' (refused in any quoting)
board_env() {
  case "$1" in
    azuredevops)
      printf 'BOARD_PLATFORM=azuredevops\nAZDO_ORG=acme\nAZDO_PROJECT=widgets\nAZDO_COMPONENT="%s"\nAZDO_COMPONENT_ID="%s"\n' \
        "$2" "${3:-$COMPONENT_ID}" >"$BOARD_CONFIG" ;;
    github)
      printf 'BOARD_PLATFORM=github\nGITHUB_OWNER="%s"\nGITHUB_REPO="%s"\nGITHUB_PROJECT_ID=PVT_1\n' "${3:-acme}" "$2" >"$BOARD_CONFIG" ;;
    *)
      if [ -n "${2:-}" ]; then printf 'BOARD_PLATFORM="%s"\nAZDO_COMPONENT="%s"\n' "$1" "$2" >"$BOARD_CONFIG"
      else printf 'BOARD_PLATFORM="%s"\n' "$1" >"$BOARD_CONFIG"; fi ;;
  esac
}

# board — the whole fake board in ONE jq call. Reads lines on stdin:
#     <story-id> <comment text>
# one comment per line, in order; Stories appear on the board in the order of
# their first line.
board() {
  jq -R -s -c '
    [ split("\n")[] | select(length > 0) | capture("\\A(?<id>[0-9]+) (?<text>.*)\\z") ]
    | reduce .[] as $c ({}; .[$c.id] += [$c.text])' >"$FAKE_STATE/board.json"
}

# board_json <json> — a board given as {"<id>": ["comment", ...]} verbatim (for
# comments carrying newlines or control bytes).
board_json() { printf '%s' "$1" >"$FAKE_STATE/board.json"; }

# clean <story-id> <batch-id> — the two lines of one delivered Story.
clean() { printf '%s [drain-batch] %s claimed\n%s [drain-batch] %s delivered\n' "$1" "$2" "$1" "$2"; }

# bid <ts> [slug] — a batch id of this component (or of <slug>).
bid() { printf 'drain-%s-%s' "$1" "${2:-$SLUG}"; }

# three_clean — three clean batches of this component, Stories 1..3.
three_clean() {
  { clean 1 "$(bid 20261001T090000Z)"; clean 2 "$(bid 20261002T090000Z)"; clean 3 "$(bid 20261003T090000Z)"; } | board
}

history() { run --separate-stderr bash "$PROMOTE" --drain-history --board "$FAKE_PORT_PATH" --repo "$REPO" "$@"; }
promote() { run --separate-stderr bash "$PROMOTE" --board "$FAKE_PORT_PATH" --repo "$REPO" "$@"; }

verdict() { jq -r '.verdict' <<<"$output"; }
crit() { jq -r --arg c "$1" '.criteria[] | select(.id == $c) | .status' <<<"$output"; }
statuses() { jq -r '[.criteria[] | .status] | join(",")' <<<"$output"; }
field() { jq -r "$1" <<<"$output"; }

# setgate <repo> <gate-json> — change the declaration and commit it.
setgate() {
  printf '%s' "$2" >"$1/.claude/gate.json"
  _git -C "$1" commit -qam "gate change"
}

# nocontrol <string> — success when the string holds no control characters
# (newlines excepted: stderr is line oriented). Always call as `nocontrol x || false`.
nocontrol() {
  local s
  s="$(printf '%s' "$1" | tr -d '\n')"
  [ "$(printf '%s' "$s" | tr -d '\000-\037\177' | wc -c)" -eq "$(printf '%s' "$s" | wc -c)" ]
}

# ascii_inert <string> — success when the string holds no byte >= 0x80 (so no
# C1 control, bidi control, LS/PS or BOM in any encoding) and no ESC. Always
# call as `ascii_inert x || false`.
ascii_inert() {
  [ "$(printf '%s' "$1" | LC_ALL=C tr -d '\000-\177' | wc -c | tr -d ' ')" -eq 0 ] \
    && [ "$(printf '%s' "$1" | LC_ALL=C tr -dc '\033' | wc -c | tr -d ' ')" -eq 0 ]
}

# long_prefix <dir> — create, and print, a directory nested 10 levels below
# <dir> that adds 250 characters to its path, so an evidence test does not
# depend on how long TMPDIR happens to be.
long_prefix() {
  local d="$1" i
  for i in 0 1 2 3 4 5 6 7 8 9; do d="$d/long-prefix-segment-$i-xxx"; done
  mkdir -p "$d"
  printf '%s' "$d"
}

# doc_has <file> <phrase> — the phrase occurs in the file once all whitespace
# runs (line breaks included) are folded to one space, so re-wrapping a
# paragraph cannot break the assertion and a hard-wrapped phrase still matches.
doc_has() {
  local norm
  norm="$(tr -s '[:space:]' ' ' <"$1")"
  case "$norm" in *"$2"*) return 0 ;; *) return 1 ;; esac
}
