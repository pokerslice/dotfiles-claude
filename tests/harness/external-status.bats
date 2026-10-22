#!/usr/bin/env bats
#
# The /external-status skill (AB#798): collect.sh (facts, read-only, through the
# board port) -> narrative.json (words, no figures) -> render.py (the page).
#
# What this proves:
#   * every count on the page is the one computed from the snapshot, and the
#     renderer names (and with --strict refuses) a figure typed into the narrative;
#   * hostile board text is shown as text, and no script element comes from data;
#   * a recent merged PR no theme lists is named as not yet mapped;
#   * no data, no page: a DRY-RUN, unreachable or empty board stops the
#     collector with exit 65 and no snapshot;
#   * Feature progress counts Stories through hierarchy links even when they
#     carry no component;
#   * a mock-board project renders end to end, its work-item ids as text;
#   * an adapter answering exit 2 (UNSUPPORTED) for list_items stops the
#     collector with exit 2, naming the op and the platform, and no snapshot.
#
# Hermetic: a per-test mock board (MOCK_BOARD_STATE under $BATS_TEST_TMPDIR), a
# throwaway git repository, and a `gh` stub printing fixture JSON. No network,
# no credentials.

bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd -P)"
  SKILL_DIR="${REPO_ROOT}/home/skills/external-status"
  COLLECT="${SKILL_DIR}/collect.sh"
  RENDER="${SKILL_DIR}/render.py"
  FIX="${BATS_TEST_DIRNAME}/fixtures/external-status"
  PROFILE="${REPO_ROOT}/scripts/boards/default-process.json"
  T="$BATS_TEST_TMPDIR"

  # Never inherit a developer's board or forge selection, coordinates or state.
  unset AZDO_ORG AZDO_PROJECT AZDO_COMPONENT AZDO_COMPONENT_ID AZURE_DEVOPS_EXT_PAT \
        BOARD_DRY_RUN BOARD_PROFILE BOARD_PLATFORM BOARD_CONFIG MOCK_BOARD_STATE \
        FORGE_CONFIG FORGE_PLATFORM FORGE_GITHUB_OWNER FORGE_GITHUB_REPO \
        GITHUB_OWNER GITHUB_REPO GH_TOKEN GITHUB_TOKEN \
        GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
  export MOCK_BOARD_STATE="${T}/mock-board.json"

  WIT_EPIC="$(jq -r '.workItemTypes.epic' "$PROFILE")"
  WIT_FEATURE="$(jq -r '.workItemTypes.feature' "$PROFILE")"
  WIT_STORY="$(jq -r '.workItemTypes.story' "$PROFILE")"
  WIT_COMPONENT="$(jq -r '.workItemTypes.component' "$PROFILE")"
  FIELD="$(jq -r '.fields.targetComponentId' "$PROFILE")"
  READY="$(jq -r '.states.storyReady' "$PROFILE")"
  DEPLOYED="$(jq -r '.states.storyDeployed' "$PROFILE")"

  # The project repository: a mock board, a GitHub forge.
  R="${T}/repo"
  mkdir -p "$R" "${T}/bin" "${T}/out"
  git -C "$R" init -q
  printf 'BOARD_PLATFORM=mock\n' >"${R}/board.env"
  printf 'FORGE_PLATFORM=github\nFORGE_GITHUB_OWNER=acme\nFORGE_GITHUB_REPO=widget\n' >"${R}/forge.env"

  # gh stub: prints $GH_MERGED / $GH_OPEN for the two reads, logs every call.
  export GH_LOG="${T}/gh.log" GH_MERGED="${T}/gh-merged.json" GH_OPEN="${T}/gh-open.json"
  echo '[]' >"$GH_MERGED"; echo '[]' >"$GH_OPEN"
  cat >"${T}/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf 'ARGV: %s\n' "$*" >>"$GH_LOG"
[ -z "${GH_STUB_FAIL:-}" ] || { echo "gh stub: HTTP 502" >&2; exit 1; }
case "$*" in
  "pr list --repo acme/widget --state merged "*) cat "$GH_MERGED" ;;
  "pr list --repo acme/widget --state open "*) cat "$GH_OPEN" ;;
  *) echo "gh stub: unexpected call: $*" >&2; exit 99 ;;
esac
STUB
  chmod +x "${T}/bin/gh"
  export EXTERNAL_STATUS_GH="${T}/bin/gh"
  export EXTERNAL_STATUS_BOARD="${REPO_ROOT}/scripts/boards/port.sh"
  SNAP="${T}/out/snapshot.json"
  PAGE="${T}/out/status.html"
}

# port <op> <args...> — the real port, run in the project repository.
port() { (cd "$R" && bash "${REPO_ROOT}/scripts/boards/port.sh" "$@"); }

# stub_port <mode> — a copy of scripts/boards whose port.sh is a stub:
#   unsupported  list_items answers the dispatcher's not-implemented exit 2
#   dryrun       list_items announces DRY-RUN and answers [] (a live adapter
#                without an identity)
#   fail         every op is FAILED (exit 3): an unreachable board
stub_port() {
  cp -R "${REPO_ROOT}/scripts/boards" "${T}/boards"
  cat >"${T}/boards/port.sh" <<STUB
#!/usr/bin/env bash
case "${1}:\${1:-}" in
  unsupported:list_items) echo "Error: Adapter mock does not implement _adapter_list_items" >&2; exit 2 ;;
  dryrun:list_items) echo "  [DRY-RUN] Would list items (type='\$2')" >&2; echo '[]'; exit 0 ;;
  *) echo "  ERROR: board unreachable" >&2; exit 3 ;;
esac
STUB
  export EXTERNAL_STATUS_BOARD="${T}/boards/port.sh"
}

collect() { run --separate-stderr bash "$COLLECT" --repo "$R" --out "$SNAP" "$@"; }

# kpi <label-prefix> — the number in the KPI tile whose label starts so.
kpi() { grep -o "<span class=\"n\">[^<]*</span><span class=\"l\">$1" "$PAGE" | sed 's/<span class="n">\([^<]*\)<.*/\1/'; }

# --- the page's numbers come only from the snapshot ---------------------------

@test "AB798: every KPI on the page equals the value computed from the snapshot" {
  run --separate-stderr python3 -I "$RENDER" --strict "$FIX/snapshot.json" "$FIX/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  local recent open active closed suites
  recent="$(jq '.generated_at as $g | ($g | fromdateiso8601) as $now
    | [.merged_prs[] | select((.mergedAt | fromdateiso8601) >= ($now - 30 * 86400))] | length' "$FIX/snapshot.json")"
  open="$(jq '.open_prs | length' "$FIX/snapshot.json")"
  active="$(jq '.done_states as $d | [.epics[] | select(.state as $s | $d | index($s) | not)] | length' "$FIX/snapshot.json")"
  closed="$(jq '.done_states as $d | [.epics[] | select(.state as $s | $d | index($s))] | length' "$FIX/snapshot.json")"
  suites="$(jq '.inventory.test_suites' "$FIX/snapshot.json")"
  # The fixture is not degenerate: the 30-day window excludes something.
  [ "$recent" -gt 0 ]
  [ "$recent" -lt "$(jq '.merged_prs | length' "$FIX/snapshot.json")" ]
  [ "$(kpi 'changes landed')" = "$recent" ]
  [ "$(kpi 'changes in flight')" = "$open" ]
  [ "$(kpi 'active roadmap Epics')" = "$active" ]
  grep -qF "active roadmap Epics (${closed} closed)" "$PAGE"
  [ "$(kpi 'test suites')" = "$suites" ]
  [ "$(kpi 'agents / skills')" = "$(jq -r '.inventory | "\(.agents) / \(.skills) / \(.hooks)"' "$FIX/snapshot.json")" ]
  # Roadmap progress: done / total Stories under the Epic, from the snapshot.
  local d t
  d="$(jq '.done_states as $ds | [.epics[] | select(.id == 10) | .features[].stories | to_entries[] | select(.key as $k | $ds | index($k)) | .value] | add' "$FIX/snapshot.json")"
  t="$(jq '[.epics[] | select(.id == 10) | .features[].stories[]] | add' "$FIX/snapshot.json")"
  grep -qF "${d} of ${t} stories done &middot; AB#10" "$PAGE"
  # The attention figure is computed too: open (not done) Stories without a parent.
  local u; u="$(jq '.done_states as $ds | [.unparented_stories | to_entries[] | select(.key as $k | $ds | index($k) | not) | .value] | add' "$FIX/snapshot.json")"
  grep -qF "(${u} open Stories outside any Epic or Feature)" "$PAGE"
}

@test "AB798: the fixture narrative carries no figures, and the renderer names one typed in" {
  # The fixture narrative's own text values hold no digit at all.
  run jq -r '[.. | objects | to_entries[] | select(.key | IN("id","theme","level","loop","prs","epic","feature","figure") | not) | .value | strings] | map(select(test("[0-9]"))) | length' "$FIX/narrative.json"
  [ "$status" -eq 0 ]
  [ "$output" = "0" ]
  run --separate-stderr python3 -I "$RENDER" --strict "$FIX/snapshot.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  [[ "$stderr" != *"figure in narrative"* ]]

  # A count typed into the narrative: named, and refused under --strict.
  jq '.attention[0].text = "Backlog hygiene: 98 open Stories have no parent Feature." | .themes[0].summary = "Shipped on 24 Sep, see AB#12 and v2."' \
    "$FIX/narrative.json" >"${T}/figured.json"
  rm -f "$PAGE"
  run --separate-stderr python3 -I "$RENDER" --strict "$FIX/snapshot.json" "${T}/figured.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"figure in narrative attention[0].text"* ]]
  [[ "$stderr" == *"figure in narrative themes[0].summary"* ]]
  [ ! -e "$PAGE" ]
  # Ids and words with digits are not figures: AB#12 and v2 alone pass.
  jq '.themes[0].summary = "See AB#12, #12 and the v2 redesign."' "$FIX/narrative.json" >"${T}/ids.json"
  run --separate-stderr python3 -I "$RENDER" --strict "$FIX/snapshot.json" "${T}/ids.json" "$PAGE"
  [ "$status" -eq 0 ]
  [[ "$stderr" != *"figure in narrative"* ]]
  # Without --strict the figure is still named, and the page is written.
  rm -f "$PAGE"
  run --separate-stderr python3 -I "$RENDER" "$FIX/snapshot.json" "${T}/figured.json" "$PAGE"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"figure in narrative attention[0].text"* ]]
  [ -s "$PAGE" ]
}

# --- hostile board text is shown, never executed ------------------------------

@test "AB798: a title holding <script> and an HTML entity renders as text; no script element comes from data" {
  jq -r '.batches[1].items[0].title' "$FIX/snapshot.json" | grep -qF '<script>alert(1)</script> Tom &amp; Jerry'
  jq '.open_prs[0].title = "<script>alert(2)</script>\" onmouseover=\"x"' "$FIX/snapshot.json" >"${T}/hostile.json"
  run --separate-stderr python3 -I "$RENDER" --strict "${T}/hostile.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  # The title appears, escaped, exactly once as the batch row's text...
  grep -qF '&lt;script&gt;alert(1)&lt;/script&gt; Tom &amp;amp; Jerry' "$PAGE"
  # ...and nothing of it, or of the hostile PR title, is markup.
  run grep -ciF '<script' "$PAGE"
  [ "$output" = "0" ]
  run grep -cF 'onmouseover="x' "$PAGE"
  [ "$output" = "0" ]
}

@test "AB798: a theme id that is not a plain name is refused (it reaches the stylesheet)" {
  jq '.themes[0].id = "x{}</style><script>alert(1)</script>"' "$FIX/narrative.json" >"${T}/bad-theme.json"
  run --separate-stderr python3 -I "$RENDER" "$FIX/snapshot.json" "${T}/bad-theme.json" "$PAGE"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"theme id"* ]]
  [ ! -e "$PAGE" ]
}

# --- an unmapped change is visible --------------------------------------------

@test "AB798: a PR merged in the last thirty days that no theme lists is named as not yet mapped" {
  # Fixture: PR 104 merged inside the window and is in no theme; PR 103 is outside it.
  run jq -e '[.themes[].prs[]] | index(104) | not' "$FIX/narrative.json"
  [ "$status" -eq 0 ]
  run --separate-stderr python3 -I "$RENDER" --strict "$FIX/snapshot.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  run grep -o 'Not yet mapped to a theme:.*</p>' "$PAGE"
  [ "$status" -eq 0 ]
  [[ "$output" == *">#104</a>"* ]]
  [[ "$output" != *"#101"* ]]
  [[ "$output" != *"#103"* ]]

  # Mapped, the line goes away.
  jq '.themes[1].prs += [104]' "$FIX/narrative.json" >"${T}/mapped.json"
  run --separate-stderr python3 -I "$RENDER" --strict "$FIX/snapshot.json" "${T}/mapped.json" "$PAGE"
  [ "$status" -eq 0 ]
  run grep -c 'Not yet mapped' "$PAGE"
  [ "$output" = "0" ]
}

# --- no data, no page ---------------------------------------------------------

@test "AB798: a DRY-RUN board stops the collector with 65 and no snapshot" {
  stub_port dryrun
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"DRY-RUN"* ]]
  [ ! -e "$SNAP" ]
  run find "${T}/out" -type f
  [ -z "$output" ]
}

@test "AB798: an unreachable board stops the collector with 65 and no snapshot" {
  stub_port fail
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"could not be read"* ]]
  [ ! -e "$SNAP" ]
  run find "${T}/out" -type f
  [ -z "$output" ]
}

@test "AB798: a board that answers no items at all is no data: 65 and no snapshot" {
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"no Epics, Features or Stories"* ]]
  [ ! -e "$SNAP" ]
}

@test "AB798: a forge that cannot be read stops the collector with 65 and no snapshot" {
  port create_item "$WIT_EPIC" "An epic" --field "State=New" >/dev/null
  # gh fails outright...
  GH_STUB_FAIL=1 collect
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"merged pull requests could not be read"* ]]
  [ ! -e "$SNAP" ]
  # ...or answers something that is not a pull-request list.
  printf 'not json' >"$GH_MERGED"
  collect
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"JSON array of merged pull requests"* ]]
  [ ! -e "$SNAP" ]
}

# --- an adapter without a needed op is named ----------------------------------

@test "AB798: an adapter answering exit 2 for list_items stops the collector with 2, naming op and platform" {
  stub_port unsupported
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"list_items"* ]]
  [[ "$stderr" == *"'mock'"* ]]
  [ ! -e "$SNAP" ]
  run find "${T}/out" -type f
  [ -z "$output" ]
}

# --- Feature progress counts Stories without a component -----------------------

@test "AB798: a Feature's Stories with no component are counted through the hierarchy links" {
  local comp_id epic feat s1 s2
  comp_id="$(port create_item "$WIT_COMPONENT" "widget")"
  printf 'BOARD_PLATFORM=mock\nAZDO_COMPONENT=widget\nAZDO_COMPONENT_ID=%s\n' "$comp_id" >"${R}/board.env"
  epic="$(port create_item "$WIT_EPIC" "Epic" --field "State=New")"
  feat="$(port create_item "$WIT_FEATURE" "Feature" --field "State=New" --parent "$epic")"
  s1="$(port create_item "$WIT_STORY" "Unstamped one" --field "State=$READY" --field "${FIELD}=" --parent "$feat")"
  s2="$(port create_item "$WIT_STORY" "Unstamped two" --field "State=$DEPLOYED" --field "${FIELD}=" --parent "$feat")"
  # Non-vacuous: the board is component-stamping, and these Stories carry none.
  port get_item "$feat" | jq -e --arg f "$FIELD" '.fields[$f] == "widget"'
  port get_item "$s1" | jq -e --arg f "$FIELD" '(.fields[$f] // "") == ""'
  port get_item "$s2" | jq -e --arg f "$FIELD" '(.fields[$f] // "") == ""'

  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  run jq -c --argjson f "$feat" '.epics[0].features[] | select(.id == $f) | .stories' "$SNAP"
  [ "$output" = "{\"$DEPLOYED\":1,\"$READY\":1}" ]
  run jq -r '.board.component' "$SNAP"
  [ "$output" = "widget" ]
}

# --- the page renders for a mock-board project ---------------------------------

@test "AB798: a mock-board, GitHub-forge project renders Epics, Features, batches and PRs; ids are text" {
  local epic feat s1 s2 lone
  epic="$(port create_item "$WIT_EPIC" "Make widgets" --field "State=New")"
  feat="$(port create_item "$WIT_FEATURE" "Widget core" --field "State=New" --parent "$epic")"
  s1="$(port create_item "$WIT_STORY" "First widget" --field "State=$READY" --parent "$feat")"
  s2="$(port create_item "$WIT_STORY" "Second widget" --field "State=$DEPLOYED" --parent "$feat")"
  lone="$(port create_item "$WIT_FEATURE" "Widget extras" --field "State=New")"
  port add_comment "$s2" "[drain-batch] drain-20261020T101010Z-widget delivered"
  port add_comment "$s2" "https://github.com/acme/widget/pull/7"
  # Prose that merely mentions a marker is not one.
  port add_comment "$s1" "see [drain-batch] drain-20261021T101010Z-widget claimed for context"
  jq -n '[{number: 7, title: "feat: second widget", mergedAt: (now - 2 * 86400 | todate), url: "u"},
          {number: 8, title: "chore: tidy", mergedAt: (now - 3 * 86400 | todate), url: "u"}]' >"$GH_MERGED"
  jq -n '[{number: 9, title: "feat: first widget", url: "u", headRefName: "feat/x", statusCheckRollup: [{conclusion: "SUCCESS"}]}]' >"$GH_OPEN"

  local before; before="$(cksum <"$MOCK_BOARD_STATE")"
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  [ -s "$SNAP" ]
  # Read-only: the board file is byte-identical after the collector ran.
  [ "$(cksum <"$MOCK_BOARD_STATE")" = "$before" ]
  jq -e '.board.item_url_base == null and .forge.repo_url == "https://github.com/acme/widget"' "$SNAP"
  jq -e --argjson e "$epic" --argjson f "$feat" '.epics | length == 1 and .[0].id == $e and .[0].features[0].id == $f' "$SNAP"
  jq -e --argjson l "$lone" '[.features_without_epic[].id] == [$l]' "$SNAP"
  jq -e --argjson s "$s2" '.batches == [{batch: "drain-20261020T101010Z-widget", started: "20261020T101010Z",
        items: [{id: $s, title: "Second widget", state: "Deployed", outcome: "delivered", prs: [7]}]}]' "$SNAP"
  jq -e '[.merged_prs[].number] == [7, 8] and .open_prs[0].checks == "passing"' "$SNAP"
  # Exactly the two pull-request reads reached the forge.
  [ "$(grep -c 'pr list' "$GH_LOG")" -eq 2 ]

  jq -n --argjson e "$epic" --argjson f "$feat" --argjson l "$lone" '{
    project: {name: "widget", tagline: "Widgets for everyone", what: "A widget service.", purpose: "Make widgets.",
              principles: [{name: "Small", text: "Small changes."}]},
    loop: [{id: "build", label: "Build", text: "Make it"}],
    themes: [{id: "core", name: "Core", summary: "The core widget.", loop: ["build"], prs: [7, 8]}],
    batch_notes: {},
    roadmap: {shipped: [], now: [{epic: $e, label: "Make widgets", text: "In progress."}],
              next: [{feature: $l, label: "Widget extras", text: "Planned."}], later: []},
    attention: []}' >"${T}/narrative.json"
  run --separate-stderr python3 -I "$RENDER" --strict "$SNAP" "${T}/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  # Epic progress and the Feature, by id as text.
  grep -qF "1 of 2 stories done &middot; #${epic}" "$PAGE"
  grep -qF "not broken into stories yet &middot; #${lone}" "$PAGE"
  # The batch row: its Story's title and id, the id as text, never a link.
  grep -qF "Second widget" "$PAGE"
  grep -qF "<span class=\"wi\">#${s2}</span>" "$PAGE"
  run grep -c '<a class="wi"' "$PAGE"
  [ "$output" = "0" ]
  # PRs link to the forge's repository.
  grep -qF '<a href="https://github.com/acme/widget/pull/7"' "$PAGE"
  [ "$(kpi 'changes landed')" = "2" ]
  [ "$(kpi 'changes in flight')" = "1" ]
}

@test "AB798: with no forge.env, PR numbers are not read and the page says so" {
  rm -f "${R}/forge.env"
  port create_item "$WIT_EPIC" "An epic" --field "State=New" >/dev/null
  collect
  [ "$status" -eq 0 ]
  jq -e '.forge.repo_url == null and .merged_prs == [] and (.forge.note | test("no forge.env"))' "$SNAP"
  [ ! -s "$GH_LOG" ]
  jq '.themes = [] | .roadmap = {shipped: [], now: [], next: [], later: []} | .batch_notes = {} | .attention = []' \
    "$FIX/narrative.json" >"${T}/narrative.json"
  run --separate-stderr python3 -I "$RENDER" --strict "$SNAP" "${T}/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  [ "$(kpi 'changes landed')" = "n/a" ]
  grep -qF "no forge.env: pull requests were not read" "$PAGE"
}
