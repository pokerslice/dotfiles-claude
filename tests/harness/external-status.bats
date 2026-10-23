#!/usr/bin/env bats
#
# The /external-status skill (AB#798): collect.sh (facts, read-only, through the
# board port) -> narrative.json (words, no figures) -> render.py (the page).
#
# What this proves:
#   * every count on the page is the one computed from the snapshot, and the
#     renderer names (and with --strict refuses) a figure typed into the
#     narrative, wherever it is typed: only the reference fields are exempt, by
#     their place in the narrative, and units/ordinals count as figures while
#     ids, id lists and versions do not;
#   * hostile board text is shown as text, no script element comes from data,
#     and no link is built from a base that is not https://;
#   * a recent merged PR no theme lists is named as not yet mapped;
#   * no data, no page: a DRY-RUN, unreachable or empty board, an unreadable
#     forge, an incomplete or failed fan-out, a relative override, or a failure
#     after the temporary snapshot was created stops the collector with no
#     snapshot — and the previous run's snapshot is gone too;
#   * Feature and Epic progress count Stories through hierarchy links even when
#     they carry no component, Stories parented to an Epic count in it, and a
#     missing state is its own "(no state)" bucket;
#   * on a component-scoped board an Epic naming another component is not on
#     the page unless it is an ancestor of this component's work, while an
#     Epic, Feature or Story with NO component on the board is kept, marked
#     component_stamped false, counted, and every such Epic and Feature is
#     counted in one note, whether or not the roadmap names it;
#   * a per-item read that exits 1 for a listed item is an incomplete read (65),
#     and a marker with an impossible or future date is dropped and counted;
#   * a port cannot replace the collector's own functions;
#   * a PR is attributed to the batch whose marker it follows; PRs from forks
#     are dropped; a Story's PR is never matched by its title; merged PRs are
#     read by merge date and a capped list is flagged;
#   * only the newest batch can be current, an abandoned one is "unfinished",
#     the stepper shows only what the snapshot proves, and a current item that
#     reported an outcome shows that outcome instead;
#   * a mock-board project renders end to end, its work-item ids as text, and
#     every forge call is the forge port's list_proposals (AB#800) — the
#     collector never calls gh, and a mock forge works through the real port
#     on a private copy of its state file, which is left byte-identical;
#   * an adapter answering exit 2 (UNSUPPORTED) for list_items stops the
#     collector with exit 2, naming the op and the platform, and no snapshot;
#     a forge that cannot list proposals (the port's exit 2 with its
#     not-supported line; Azure DevOps) is a note, and the page is built; an
#     exit 2 without that line is an unreadable forge (65);
#   * whether PRs were read is the snapshot's answer (a forge and no note),
#     never the forge's vendor name.
#
# Hermetic: a per-test mock board (MOCK_BOARD_STATE under $BATS_TEST_TMPDIR), a
# throwaway git repository, and a stub forge port printing fixture
# list_proposals documents (or the real port over the mock forge). A gh on PATH
# only records that it was called. No network, no credentials.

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
  unset AZDO_ORG AZDO_PROJECT AZDO_COMPONENT AZDO_COMPONENT_ID AZURE_DEVOPS_EXT_PAT AZDO_DISABLE_AAD \
        BOARD_DRY_RUN BOARD_PROFILE BOARD_PLATFORM BOARD_CONFIG MOCK_BOARD_STATE \
        FORGE_CONFIG FORGE_PLATFORM FORGE_GITHUB_OWNER FORGE_GITHUB_REPO FORGE_MOCK_STATE \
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

  # A gh that only records that it was called: the collector reads the forge
  # through the forge port and must never reach for a vendor CLI itself.
  export GH_LOG="${T}/gh.log"
  printf '#!/usr/bin/env bash\nprintf "ARGV: %%s\\n" "$*" >>"%s"\nexit 99\n' "$GH_LOG" >"${T}/bin/gh"
  chmod +x "${T}/bin/gh"
  export PATH="${T}/bin:${PATH}"

  # Forge port stub: a copy of scripts/forge (the collector reads forge.env
  # through the load-config.sh beside the port) whose port.sh answers
  # list_proposals from $FORGE_MERGED / $FORGE_OPEN, logs every call, and exits
  # $FORGE_STUB_RC when that is set — with the real port's not-supported line
  # on stderr first when $FORGE_STUB_MARK is set.
  export FORGE_LOG="${T}/forge.log" FORGE_MERGED="${T}/forge-merged.json" FORGE_OPEN="${T}/forge-open.json"
  echo '{"state": "merged", "truncated": false, "proposals": []}' >"$FORGE_MERGED"
  echo '{"state": "open", "truncated": false, "proposals": []}' >"$FORGE_OPEN"
  cp -R "${REPO_ROOT}/scripts/forge" "${T}/forge"
  cat >"${T}/forge/port.sh" <<'STUB'
#!/usr/bin/env bash
printf 'ARGV: %s\n' "$*" >>"$FORGE_LOG"
[ -z "${FORGE_STUB_MARK:-}" ] || echo "forge-port: not supported on this platform (exit 2)" >&2
[ -z "${FORGE_STUB_RC:-}" ] || { echo "forge stub: failing with exit $FORGE_STUB_RC" >&2; exit "$FORGE_STUB_RC"; }
case "$1 $2 $3" in
  "list_proposals --state merged") cat "$FORGE_MERGED" ;;
  "list_proposals --state open") cat "$FORGE_OPEN" ;;
  *) echo "forge stub: unexpected call: $*" >&2; exit 99 ;;
esac
STUB
  export EXTERNAL_STATUS_FORGE="${T}/forge/port.sh"
  export EXTERNAL_STATUS_BOARD="${REPO_ROOT}/scripts/boards/port.sh"
  SNAP="${T}/out/snapshot.json"
  PAGE="${T}/out/status.html"
}

# port <op> <args...> — the real port, run in the project repository.
port() { (cd "$R" && bash "${REPO_ROOT}/scripts/boards/port.sh" "$@"); }

# stub_port <mode> — a copy of scripts/boards whose port.sh (which the
# collector SOURCES) is a stub:
#   unsupported  list_items answers the dispatcher's not-implemented exit 2
#   dryrun       list_items announces DRY-RUN and answers [] (a live adapter
#                without an identity)
#   fail         list_items is FAILED (exit 3): an unreachable board
#   noworker     the real port, but the fan-out worker records nothing
#   workerfail   the real port, but every fan-out worker exits 7
#   extra        the real port, but the fan-out records every requested read
#                as an empty success AND one read nobody asked for
#   itemobj      the real port, but get_item answers `{}`
#   relobj       the real port, but get_relations answers `{}`
#   rel1 item1 comm1   the real port, but get_relations / get_item /
#                get_comments exits 1 (DECLINED, or a bare errexit exit 1)
#   shadow:<fn>  the real port, then a definition of the collector's own <fn>
stub_port() {
  rm -rf "${T}/boards"
  cp -R "${REPO_ROOT}/scripts/boards" "${T}/boards"
  local body
  case "$1" in
    unsupported) body='list_items() { echo "Error: Adapter mock does not implement _adapter_list_items" >&2; return 2; }' ;;
    dryrun) body='list_items() { echo "  [DRY-RUN] Would list items (type=$1)" >&2; echo "[]"; }' ;;
    fail) body='list_items() { echo "  ERROR: board unreachable" >&2; return 3; }' ;;
    noworker) body='_es_read_stripe() { return 0; }' ;;
    itemobj) body='get_item() { echo "{}"; }' ;;
    relobj) body='get_relations() { echo "{}"; }' ;;
    rel1) body='get_relations() { return 1; }' ;;
    item1) body='get_item() { return 1; }' ;;
    comm1) body='get_comments() { return 1; }' ;;
    shadow:*) body="${1#shadow:}() { return 0; }" ;;
    workerfail) body='_es_read_stripe() { return 7; }' ;;
    extra) body='_es_read_stripe() {
  [ "$1" -eq 0 ] || return 0
  local op id
  while read -r op id; do echo "[]" >"$work/$op/$id.json"; : >"$work/$op/$id.err"; echo 0 >"$work/$op/$id.rc"; done <"$3"
  echo 0 >"$work/get_relations/424242.rc"; return 0; }' ;;
  esac
  case "$1" in
    noworker|workerfail|extra|itemobj|relobj|rel1|item1|comm1|shadow:*)
      mv "${T}/boards/port.sh" "${T}/boards/port-real.sh"
      printf '# shellcheck shell=bash\n. "${BASH_SOURCE[0]%%/*}/port-real.sh"\n%s\n' "$body" >"${T}/boards/port.sh" ;;
    *)
      printf '# shellcheck shell=bash\n%s\n' "$body" >"${T}/boards/port.sh" ;;
  esac
  export EXTERNAL_STATUS_BOARD="${T}/boards/port.sh"
}

# shellcheck disable=SC2120  # a test may pass collector flags (--batches, --since-days)
collect() { run --separate-stderr bash "$COLLECT" --repo "$R" --out "$SNAP" "$@"; }

render() { run --separate-stderr python3 -I "$RENDER" "$@"; }

# kpi <label-prefix> — the number in the KPI tile whose label starts so.
kpi() { grep -o "<span class=\"n\">[^<]*</span><span class=\"l\">$1" "$PAGE" | sed 's/<span class="n">\([^<]*\)<.*/\1/'; }

# no_snapshot — nothing at --out, and no temporary snapshot left beside it.
no_snapshot() {
  [ ! -e "$SNAP" ]
  run find "${T}/out" -name '.snapshot.*'
  [ -z "$output" ]
}

# merged_pr <number> <title> <branch> [cross] [days-ago] — one merged proposal
# in the forge port's list_proposals --no-checks shape (the collector reads
# merged ones without check results, so checks is null), merged <days-ago>
# (default 2) days ago; cross=true makes it a fork's.
merged_pr() {
  jq -n --argjson n "$1" --arg t "$2" --arg b "$3" --argjson x "${4:-false}" --argjson d "${5:-2}" \
    '{number: $n, title: $t, url: "u", merged_at: (now - $d * 86400 | todate), updated_at: null,
      head_ref: $b, is_cross_repository: $x, checks: null}'
}

# open_pr <number> <title> <branch> <cross> <checks> — one open proposal.
open_pr() {
  jq -n --argjson n "$1" --arg t "$2" --arg b "$3" --argjson x "$4" --arg c "$5" \
    '{number: $n, title: $t, url: "u", merged_at: null, updated_at: null,
      head_ref: $b, is_cross_repository: $x, checks: $c}'
}

# proposals <state> [truncated] — the proposals on stdin as one list_proposals
# document.
proposals() { jq -s --arg s "$1" --argjson t "${2:-false}" '{state: $s, truncated: $t, proposals: .}'; }

# --- the page's numbers come only from the snapshot ---------------------------

@test "AB798: every KPI on the page equals the value computed from the snapshot" {
  render --strict "$FIX/snapshot.json" "$FIX/narrative.json" "$PAGE"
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
  # Roadmap progress: done / total Stories under the Epic, its own Stories
  # included, from the snapshot.
  local d t
  d="$(jq '.done_states as $ds | [.epics[] | select(.id == 10) | (.stories, .features[].stories) | to_entries[] | select(.key as $k | $ds | index($k)) | .value] | add' "$FIX/snapshot.json")"
  t="$(jq '[.epics[] | select(.id == 10) | (.stories, .features[].stories)[]] | add' "$FIX/snapshot.json")"
  # Non-vacuous: the fixture Epic has a Story of its own.
  [ "$(jq '[.epics[] | select(.id == 10) | .stories[]] | add' "$FIX/snapshot.json")" -gt 0 ]
  grep -qF "${d} of ${t} stories done &middot; AB#10" "$PAGE"
  # The attention figure is computed too: open (not done) Stories without a parent.
  local u; u="$(jq '.done_states as $ds | [.unparented_stories | to_entries[] | select(.key as $k | $ds | index($k) | not) | .value] | add' "$FIX/snapshot.json")"
  grep -qF "(${u} open Stories outside any Epic or Feature)" "$PAGE"
}

@test "AB798: the fixture narrative carries no figures, and the renderer names one typed in" {
  # The fixture narrative's own text values hold no digit at all. Exempt are
  # exactly render.py's reference fields, by PATH — the same key elsewhere is text.
  run jq -r '
    def ref($p): ($p | length) as $n
      | ($p[0] == "themes" and ($p[1] | type) == "number" and ($p[2] == "id" or $p[2] == "loop" or $p[2] == "prs"))
        or ($n == 3 and $p[0] == "loop" and $p[2] == "id")
        or ($n == 3 and $p[0] == "batch_notes" and $p[2] == "theme")
        or ($n == 3 and $p[0] == "attention" and ($p[2] == "level" or $p[2] == "figure"))
        or ($n == 4 and $p[0] == "roadmap" and ($p[3] == "epic" or $p[3] == "feature"));
    [paths(type == "string") as $p | select(ref($p) | not) | getpath($p)] | map(select(test("[0-9]"))) | length' "$FIX/narrative.json"
  [ "$status" -eq 0 ]
  [ "$output" = "0" ]
  render --strict "$FIX/snapshot.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  [[ "$stderr" != *"figure in narrative"* ]] || return 1

  # A count typed into the narrative: named, and refused under --strict.
  jq '.attention[0].text = "Backlog hygiene: 98 open Stories have no parent Feature." | .themes[0].summary = "Shipped on 24 Sep, see AB#12 and v2."' \
    "$FIX/narrative.json" >"${T}/figured.json"
  rm -f "$PAGE"
  render --strict "$FIX/snapshot.json" "${T}/figured.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"figure in narrative attention[0].text"* ]] || return 1
  [[ "$stderr" == *"figure in narrative themes[0].summary"* ]] || return 1
  [ ! -e "$PAGE" ]
  # Ids and words with digits are not figures: AB#12 and v2 alone pass.
  jq '.themes[0].summary = "See AB#12, #12 and the v2 redesign."' "$FIX/narrative.json" >"${T}/ids.json"
  render --strict "$FIX/snapshot.json" "${T}/ids.json" "$PAGE"
  [ "$status" -eq 0 ]
  [[ "$stderr" != *"figure in narrative"* ]] || return 1
  # Without --strict the figure is still named, and the page is written.
  rm -f "$PAGE"
  render "$FIX/snapshot.json" "${T}/figured.json" "$PAGE"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"figure in narrative attention[0].text"* ]] || return 1
  [ -s "$PAGE" ]
}

@test "AB798: a figure in a loop stage's text or label is refused; only reference-shaped fields are exempt" {
  # The top-level loop's label and text are prose, rendered on the page.
  jq '.loop[0].text = "Runs 3x a day" | .loop[1].label = "Stage 2"' "$FIX/narrative.json" >"${T}/loop.json"
  render --strict "$FIX/snapshot.json" "${T}/loop.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"figure in narrative loop[0].text"* ]] || return 1
  [[ "$stderr" == *"figure in narrative loop[1].label"* ]] || return 1
  [ ! -e "$PAGE" ]
  # A themes[].loop entry that is not a stage id is text, and so is a `loop`
  # key anywhere else.
  jq '.themes[0].loop = ["verify", "98 stages"] | .project.loop = "in 5 steps"' "$FIX/narrative.json" >"${T}/loop2.json"
  render --strict "$FIX/snapshot.json" "${T}/loop2.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"figure in narrative themes[0].loop[1]"* ]] || return 1
  [[ "$stderr" == *"figure in narrative project.loop"* ]]
}

@test "AB798: units and ordinals are figures; ids, id lists and versions are not" {
  local t
  for t in "Shipped on the 24th" "Now 3x faster" "Holds 10k rows" "Answers in 5ms" "Took 2wk" "Done in 3h"; do
    jq --arg t "$t" '.themes[0].summary = $t' "$FIX/narrative.json" >"${T}/u.json"
    render --strict "$FIX/snapshot.json" "${T}/u.json" "$PAGE"
    echo "case: $t / stderr: $stderr"
    [ "$status" -eq 65 ] || return 1
    [[ "$stderr" == *"figure in narrative themes[0].summary"* ]] || return 1
  done
  for t in "See AB#12, 13" "See AB#12/13" "The R0-R3 ladder" "The v2 redesign, v1.2.3" "AB#12, 13 and AB#14 shipped"; do
    jq --arg t "$t" '.themes[0].summary = $t' "$FIX/narrative.json" >"${T}/u.json"
    render --strict "$FIX/snapshot.json" "${T}/u.json" "$PAGE"
    echo "case: $t / stderr: $stderr"
    [ "$status" -eq 0 ] || return 1
  done
  # An id list does not hide a figure that follows it.
  jq '.themes[0].summary = "See AB#12, 98 open Stories"' "$FIX/narrative.json" >"${T}/u.json"
  render --strict "$FIX/snapshot.json" "${T}/u.json" "$PAGE"
  [ "$status" -eq 65 ]
}

@test "AB798: a bare JSON number in a prose field is a figure; reference ids stay exempt" {
  # Non-vacuous: the fixture's reference fields hold JSON numbers, and pass.
  jq -e '[.roadmap[][] | .epic, .feature | numbers] | length > 0' "$FIX/narrative.json"
  jq -e '[.themes[].prs[]] | length > 0' "$FIX/narrative.json"
  jq '.project.tagline = 24 | .batch_notes["drain-20261022T080000Z-widget-7"].summary = 3.5' \
    "$FIX/narrative.json" >"${T}/num.json"
  render --strict "$FIX/snapshot.json" "${T}/num.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"figure in narrative project.tagline: '24'"* ]] || return 1
  [[ "$stderr" == *"figure in narrative batch_notes.drain-20261022T080000Z-widget-7.summary: '3.5'"* ]] || return 1
  [ ! -e "$PAGE" ]
}

# --- hostile board text is shown, never executed ------------------------------

@test "AB798: a title holding <script> and an HTML entity renders as text; no script element comes from data" {
  jq -r '.batches[1].items[0].title' "$FIX/snapshot.json" | grep -qF '<script>alert(1)</script> Tom &amp; Jerry'
  jq '.open_prs[0].title = "<script>alert(2)</script>\" onmouseover=\"x"' "$FIX/snapshot.json" >"${T}/hostile.json"
  render --strict "${T}/hostile.json" "$FIX/narrative.json" "$PAGE"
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
  render "$FIX/snapshot.json" "${T}/bad-theme.json" "$PAGE"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"theme id"* ]] || return 1
  [ ! -e "$PAGE" ]
}

@test "AB798: a link base that is not https:// is never used; ids render as text" {
  jq '.forge.repo_url = "javascript:alert(1)//" | .board.item_url_base = "http://boards.example.test/"' \
    "$FIX/snapshot.json" >"${T}/bases.json"
  render --strict "${T}/bases.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  run grep -c 'javascript:' "$PAGE"
  [ "$output" = "0" ]
  run grep -c 'http://boards' "$PAGE"
  [ "$output" = "0" ]
  grep -qF '<span class="wi">AB#13</span>' "$PAGE"
  # control: the fixture's own https bases do become links
  render --strict "$FIX/snapshot.json" "$FIX/narrative.json" "$PAGE"
  grep -qF '<a class="wi" href="https://boards.example.test/acme/_workitems/edit/13">' "$PAGE"
}

# --- an unmapped change is visible --------------------------------------------

@test "AB798: a PR merged in the last thirty days that no theme lists is named as not yet mapped" {
  # Fixture: PR 104 merged inside the window and is in no theme; PR 103 is outside it.
  run jq -e '[.themes[].prs[]] | index(104) | not' "$FIX/narrative.json"
  [ "$status" -eq 0 ]
  render --strict "$FIX/snapshot.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  run grep -o 'Not yet mapped to a theme:.*</p>' "$PAGE"
  [ "$status" -eq 0 ]
  [[ "$output" == *">#104</a>"* ]] || return 1
  [[ "$output" != *"#101"* ]] || return 1
  [[ "$output" != *"#103"* ]] || return 1

  # Mapped, the line goes away.
  jq '.themes[1].prs += [104]' "$FIX/narrative.json" >"${T}/mapped.json"
  render --strict "$FIX/snapshot.json" "${T}/mapped.json" "$PAGE"
  [ "$status" -eq 0 ]
  run grep -c 'Not yet mapped' "$PAGE"
  [ "$output" = "0" ]
}

@test "AB798: a capped pull-request list is flagged on the page as incomplete" {
  render --strict "$FIX/snapshot.json" "$FIX/narrative.json" "$PAGE"
  run grep -c 'Incomplete:' "$PAGE"
  [ "$output" = "0" ]
  jq '.forge.truncated = {merged: true, open: false}' "$FIX/snapshot.json" >"${T}/trunc.json"
  render --strict "${T}/trunc.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  grep -qF '<b>Incomplete:</b> the forge had more merged pull requests than were asked for (or may have had)' "$PAGE"
}

@test "AB800: whether PRs were read is the snapshot's answer, not the forge's vendor name" {
  # A mock (or any non-GitHub) forge whose lists were read: real numbers, and
  # the footer names that forge.
  jq '.forge.platform = "mock" | .forge.repo_url = null' "$FIX/snapshot.json" >"${T}/mock.json"
  render --strict "${T}/mock.json" "$FIX/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  [ "$(kpi 'changes in flight')" = "$(jq '.open_prs | length' "${T}/mock.json")" ]
  [ "$(kpi 'changes in flight')" != "n/a" ]
  grep -qF 'merged and open pull requests from the forge (mock)' "$PAGE"
  run grep -c 'no pull-request data' "$PAGE"
  [ "$output" = "0" ]
  # A forge named WITH a note (it could not list them): not read, whatever the
  # vendor — GitHub included.
  jq '.forge.note = "forge cannot list pull requests: pull requests were not read" | .merged_prs = [] | .open_prs = []' \
    "$FIX/snapshot.json" >"${T}/noted.json"
  render "${T}/noted.json" "$FIX/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  [ "$(kpi 'changes in flight')" = "n/a" ]
  grep -qF 'no pull-request data' "$PAGE"
}

# --- the current batch and the stepper ----------------------------------------

@test "AB798: the current batch shows its note once, one card per item headed by its title, and only proven steps" {
  render --strict "$FIX/snapshot.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  # The batch note once, above the cards; the card is headed by the item.
  [ "$(grep -o 'Teach the widget a new trick.' "$PAGE" | wc -l | tr -d ' ')" = "1" ]
  grep -qF '<div class="card current"><h3>Story in flight</h3>' "$PAGE"
  # Item 12's open PR is found by the drain branch feat/12-x; nothing the
  # snapshot cannot prove is marked done.
  grep -qF '<li class="st-done"><span class="dot"></span>PR open</li>' "$PAGE"
  grep -qF '<li class="st-done"><span class="dot"></span>CI</li>' "$PAGE"
  grep -qF '<li class="st-todo"><span class="dot"></span>Landed</li>' "$PAGE"
  run grep -cE '<span class="dot"></span>(Verified|Reviewed|Built)</li>' "$PAGE"
  [ "$output" = "0" ]
  # Merged instead of open: Landed is done.
  jq '.open_prs = [] | .merged_prs += [{number: 106, title: "feat: x", mergedAt: "2026-10-22T10:00:00Z", headRefName: "feat/12-x"}]' \
    "$FIX/snapshot.json" >"${T}/landed.json"
  render "${T}/landed.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  grep -qF '<li class="st-done"><span class="dot"></span>Landed</li>' "$PAGE"
  grep -qF 'PR <a href="https://github.com/acme/widget/pull/106"' "$PAGE"
}

@test "AB798: a PR is never matched to a Story by its title" {
  # An open PR whose title names AB#12 but whose branch is not the drain's.
  jq '.open_prs = [{number: 107, title: "spoof: (AB#12) #12", headRefName: "someone/else", checks: "passing"}]' \
    "$FIX/snapshot.json" >"${T}/spoof.json"
  render "${T}/spoof.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  grep -qF '<li class="st-now"><span class="dot"></span>PR open</li>' "$PAGE"
  run grep -c 'pull/107' "$PAGE"
  [ "$output" = "0" ]
}

@test "AB798: a current-batch item that reported rejected or blocked shows its outcome pill, not the stepper" {
  jq '.batches[0].items += [{id: 14, title: "Rejected one", state: "New", outcome: "rejected", prs: []},
                            {id: 15, title: "Blocked one", state: "New", outcome: "blocked", prs: [104]}]' \
    "$FIX/snapshot.json" >"${T}/mixed.json"
  render --strict "${T}/mixed.json" "$FIX/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  # Still the current batch (item 12 is only claimed), with one stepper: its own.
  grep -qF '<div class="card current"><h3>Story in flight</h3><ol class="stepper"' "$PAGE"
  [ "$(grep -o '<ol class="stepper"' "$PAGE" | wc -l | tr -d ' ')" = "1" ]
  grep -qF '<div class="card current"><h3>Rejected one</h3><p><span class="pill p-rejected">rejected</span></p>' "$PAGE"
  grep -qF '<div class="card current"><h3>Blocked one</h3><p><span class="pill p-blocked">blocked</span></p>' "$PAGE"
  grep -qF 'AB#15</a> &middot; PR <a href="https://github.com/acme/widget/pull/104">' "$PAGE"
}

@test "AB798: only a fresh newest batch is current; an abandoned claimed-only batch is unfinished" {
  # The newest batch, claimed-only, three weeks old, no open PR for its item.
  jq '.batches[0].batch = "drain-20261001T080000Z-widget-7" | .batches[0].started = "20261001T080000Z"
      | .batches[0].last = "2026-10-01T09:00:00Z" | .open_prs = []' \
    "$FIX/snapshot.json" >"${T}/old.json"
  render "${T}/old.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  grep -qF 'No batch is in flight.' "$PAGE"
  grep -qF '<span class="pill p-unfinished">unfinished</span>' "$PAGE"
  # A recent last marker keeps it current.
  jq '.batches[0].last = "2026-10-21T08:00:00Z"' "${T}/old.json" >"${T}/recent.json"
  render "${T}/recent.json" "$FIX/narrative.json" "$PAGE"
  run grep -c 'No batch is in flight.' "$PAGE"
  [ "$output" = "0" ]
  # A claimed-only batch that is not the newest is never current.
  jq '.batches = [{batch: "drain-20261022T090000Z-widget-7", started: "20261022T090000Z",
       items: [{id: 14, title: "Done one", state: "Deployed", outcome: "delivered", prs: []}]}] + .batches' \
    "$FIX/snapshot.json" >"${T}/second.json"
  render "${T}/second.json" "$FIX/narrative.json" "$PAGE"
  grep -qF 'No batch is in flight.' "$PAGE"
  grep -qF '<span class="pill p-unfinished">unfinished</span>' "$PAGE"
}

# --- no data, no page ---------------------------------------------------------

@test "AB798: a DRY-RUN board stops the collector with 65 and no snapshot" {
  stub_port dryrun
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"DRY-RUN"* ]] || return 1
  no_snapshot
  run find "${T}/out" -type f
  [ -z "$output" ]
}

@test "AB798: an unreachable board stops the collector with 65 and removes an earlier snapshot" {
  echo '{"stale": true}' >"$SNAP"
  stub_port fail
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"could not be read"* ]] || return 1
  [[ "$stderr" == *"port: "*"board unreachable"* ]] || return 1
  no_snapshot
  run find "${T}/out" -type f
  [ -z "$output" ]
}

@test "AB798: a board that answers no items at all is no data: 65 and no snapshot" {
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"no Epics, Features or Stories"* ]] || return 1
  no_snapshot
}

@test "AB798: a forge that cannot be read stops the collector with 65 and no snapshot" {
  port create_item "$WIT_EPIC" "An epic" --field "State=New" >/dev/null
  # The forge port fails outright (a failed read, or no-write mode) — exit 2
  # included when it does not carry the port's not-supported line: a syntax
  # error in the port, or a jq error, exits 2 too...
  for rc in 1 2 3 65; do
    FORGE_STUB_RC="$rc" collect
    echo "stderr: $stderr"
    [ "$status" -eq 65 ] || return 1
    [[ "$stderr" == *"merged pull requests could not be read: list_proposals failed on forge platform 'github' (port exit $rc)"* ]] || return 1
    [[ "$stderr" == *"forge: forge stub: failing with exit $rc"* ]] || return 1
    no_snapshot
  done
  # ...or answers something that is not a list_proposals document...
  printf 'not json' >"$FORGE_MERGED"
  collect
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"list_proposals document of merged pull requests"* ]] || return 1
  no_snapshot
  echo '[]' >"$FORGE_MERGED"
  collect
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"list_proposals document of merged pull requests"* ]] || return 1
  no_snapshot
  # ...or one whose items do not say, as a boolean, whether they come from a fork...
  for bad in 'del(.is_cross_repository)' '.is_cross_repository = "false"'; do
    merged_pr 1 "t" "b" | jq "$bad" | proposals merged >"$FORGE_MERGED"
    collect
    [ "$status" -eq 65 ] || return 1
    [[ "$stderr" == *"is_cross_repository"* ]] || return 1
    no_snapshot
  done
  # ...or does not say whether it was truncated, or gives no check verdict.
  merged_pr 1 "t" "b" | proposals merged | jq 'del(.truncated)' >"$FORGE_MERGED"
  collect
  [ "$status" -eq 65 ]
  no_snapshot
  merged_pr 1 "t" "b" | proposals merged >"$FORGE_MERGED"
  open_pr 2 "t" "b" false "green" | proposals open >"$FORGE_OPEN"
  collect
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"list_proposals document of open pull requests"* ]] || return 1
  no_snapshot
  # Control: the same lists, well formed, make a snapshot.
  open_pr 2 "t" "b" false "pending" | proposals open >"$FORGE_OPEN"
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  [ ! -e "$GH_LOG" ]
}

@test "AB800: a forge that cannot list proposals is a note, and the page is still built from the board" {
  port create_item "$WIT_EPIC" "An epic" --field "State=New" >/dev/null
  # The port's exit 2 WITH its not-supported line: pull requests are not read.
  FORGE_STUB_RC=2 FORGE_STUB_MARK=1 collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"forge: forge-port: not supported on this platform (exit 2)"* ]] || return 1
  [[ "$stderr" == *"note: forge 'github' cannot list pull requests"* ]] || return 1
  jq -e '.forge.platform == "github" and (.forge.note | test("cannot list pull requests.*were not read"))
         and .merged_prs == [] and .open_prs == [] and .forge.truncated == {merged: false, open: false}
         and (.epics | length) == 1' "$SNAP"
  # One read was asked, and the second was not tried.
  [ "$(grep -c '^ARGV: list_proposals ' "$FORGE_LOG")" -eq 1 ]
  jq '.themes = [] | .roadmap = {shipped: [], now: [], next: [], later: []} | .batch_notes = {} | .attention = []' \
    "$FIX/narrative.json" >"${T}/narrative.json"
  render --strict "$SNAP" "${T}/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  [ "$(kpi 'changes landed')" = "n/a" ]
  grep -qF "cannot list pull requests" "$PAGE"
  # The same mark with exit 0 is just a successful read (the mark matters only
  # beside exit 2).
  FORGE_STUB_MARK=1 collect
  [ "$status" -eq 0 ]
  jq -e '.forge.note == null' "$SNAP"
}

@test "AB800: an Azure DevOps forge declines list_proposals through the real port; the collector notes it and goes on" {
  port create_item "$WIT_EPIC" "An epic" --field "State=New" >/dev/null
  printf 'FORGE_PLATFORM=azuredevops\nFORGE_AZDO_ORG=o\nFORGE_AZDO_PROJECT=p\nFORGE_AZDO_REPO=r\n' >"${R}/forge.env"
  # An az that records any call: the adapter must decline without asking.
  mkdir -p "${T}/azbin"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>"%s/az.log"\nexit 1\n' "$T" >"${T}/azbin/az"
  chmod +x "${T}/azbin/az"
  EXTERNAL_STATUS_FORGE="${REPO_ROOT}/scripts/forge/port.sh" PATH="${T}/azbin:$PATH" collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"forge: ERROR: Adapter 'azuredevops' does not implement _adapter_list_proposals"* ]] || return 1
  [[ "$stderr" == *"forge:        Azure DevOps reports check results per pull request"* ]] || return 1
  [[ "$stderr" == *"note: forge 'azuredevops' cannot list pull requests"* ]] || return 1
  jq -e '.forge.platform == "azuredevops" and (.forge.note | test("were not read")) and .merged_prs == []' "$SNAP"
  [ ! -e "${T}/az.log" ]
  [ ! -e "$GH_LOG" ]
}

# mock_forge_state <file> — a simulated forge platform with merged, fork,
# open and closed proposals, written to <file>.
mock_forge_state() {
  local merged_at; merged_at="$(jq -rn 'now - 2 * 86400 | todate')"
  jq -n --arg m "$merged_at" '{
    contract_version: "1.3.0", account: {plan: "team", visibility: "private"},
    settings: {allow_squash_merge: true, allow_rebase_merge: true, allow_auto_merge: true,
               merge_queue_configured: true, max_entries_to_merge: 5, required_status_checks: {"*": ["ci"]}},
    default_branch: "main", branches: ["main"], branch_tips: {main: "tip-0"}, next_tip: 1,
    seed_checks: [], seed_reviews: [], next_id: 5, attempts: [],
    proposals: {
      "1": {id: "1", title: "landed", url: "mock://proposal/1", source_branch: "feat/landed", state: "merged",
            merged_at: $m, updated_at: $m, is_cross_repository: false, checks: [{name: "ci", verdict: "passing"}]},
      "2": {id: "2", title: "fork landed", url: "mock://proposal/2", source_branch: "feat/fork", state: "merged",
            merged_at: $m, updated_at: $m, is_cross_repository: true, checks: []},
      "3": {id: "3", title: "red", url: "mock://proposal/3", source_branch: "feat/red", state: "open",
            merged_at: null, updated_at: $m, is_cross_repository: false,
            checks: [{name: "ci", verdict: "failing"}, {name: "lint", verdict: "pending"}]},
      "4": {id: "4", title: "closed", url: "mock://proposal/4", source_branch: "feat/closed", state: "closed",
            merged_at: null, updated_at: $m, is_cross_repository: false, checks: []}}}' >"$1"
}

@test "AB800: a mock-forge project reads its pull requests through the real forge port, and its state file is never written" {
  port create_item "$WIT_EPIC" "An epic" --field "State=New" >/dev/null
  # The state file outside the repository, named from the environment (the
  # operator's own choice; forge.env may only name one inside the repository).
  printf 'FORGE_PLATFORM=mock\n' >"${R}/forge.env"
  mock_forge_state "${T}/mock-forge.json"
  cp "${T}/mock-forge.json" "${T}/mock-forge.before"
  FORGE_MOCK_STATE="${T}/mock-forge.json" EXTERNAL_STATUS_FORGE="${REPO_ROOT}/scripts/forge/port.sh" collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  jq -e '.forge.platform == "mock" and .forge.repo_url == null and .forge.note == null
         and .forge.truncated == {merged: false, open: false}' "$SNAP"
  jq -e '[.merged_prs[] | {number, headRefName}] == [{number: 1, headRefName: "feat/landed"}]' "$SNAP"
  jq -e '.open_prs == [{number: 3, title: "red", headRefName: "feat/red", checks: "failing"}]' "$SNAP"
  # Read-only: the simulated platform's state file is byte-identical — the
  # mock's call log went to a private copy — and nothing was created in the repo.
  cmp "${T}/mock-forge.json" "${T}/mock-forge.before"
  [ ! -e "${R}/.claude/mock-forge.json" ]
  [ ! -e "$GH_LOG" ]
}

@test "AB800: a mock forge with no state file is a note, and none is created" {
  port create_item "$WIT_EPIC" "An epic" --field "State=New" >/dev/null
  # The default state path (the repository's .claude/mock-forge.json)...
  printf 'FORGE_PLATFORM=mock\n' >"${R}/forge.env"
  EXTERNAL_STATUS_FORGE="${REPO_ROOT}/scripts/forge/port.sh" collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  jq -e '.forge.platform == "mock" and (.forge.note | test("no state file")) and .merged_prs == []' "$SNAP"
  [ ! -e "${R}/.claude/mock-forge.json" ]
  [ ! -d "${R}/.claude" ]
  # ...and one forge.env names, relative to the repository.
  printf 'FORGE_PLATFORM=mock\nFORGE_MOCK_STATE=state/forge.json\n' >"${R}/forge.env"
  EXTERNAL_STATUS_FORGE="${REPO_ROOT}/scripts/forge/port.sh" collect
  [ "$status" -eq 0 ]
  jq -e '.forge.note | test("no state file")' "$SNAP"
  [ ! -e "${R}/state" ]
  # Control: that relative path, once it exists, is read — from a copy.
  mkdir -p "${R}/state"
  mock_forge_state "${R}/state/forge.json"
  cp "${R}/state/forge.json" "${T}/state.before"
  EXTERNAL_STATUS_FORGE="${REPO_ROOT}/scripts/forge/port.sh" collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  jq -e '.forge.note == null and [.open_prs[].number] == [3]' "$SNAP"
  cmp "${R}/state/forge.json" "${T}/state.before"
}

@test "AB800: a mock state file forge.env names outside the repository is not read" {
  port create_item "$WIT_EPIC" "An epic" --field "State=New" >/dev/null
  mock_forge_state "${T}/outside.json"
  ln -s "${T}/outside.json" "${R}/link.json"
  # An absolute path elsewhere, a relative one that climbs out, and a symbolic
  # link in the tree that points out of it: each is a note, and no PR is read.
  for named in "${T}/outside.json" "../outside.json" "link.json"; do
    printf 'FORGE_PLATFORM=mock\nFORGE_MOCK_STATE=%s\n' "$named" >"${R}/forge.env"
    EXTERNAL_STATUS_FORGE="${REPO_ROOT}/scripts/forge/port.sh" collect
    [ "$status" -eq 0 ] || { echo "'$named' answered $status: $stderr"; return 1; }
    jq -e '.forge.note | test("not a file inside the repository")' "$SNAP" >/dev/null || { echo "'$named' was read"; return 1; }
    jq -e '.merged_prs == [] and .open_prs == []' "$SNAP" >/dev/null || { echo "'$named' gave PRs"; return 1; }
  done
  # Control: the same file named from the environment is read.
  printf 'FORGE_PLATFORM=mock\n' >"${R}/forge.env"
  FORGE_MOCK_STATE="${T}/outside.json" EXTERNAL_STATUS_FORGE="${REPO_ROOT}/scripts/forge/port.sh" collect
  [ "$status" -eq 0 ]
  jq -e '.forge.note == null and [.open_prs[].number] == [3]' "$SNAP"
}

@test "AB800: the collector calls no vendor CLI: no gh call site and no gh override" {
  run grep -nE '(^|[^A-Za-z0-9_./-])gh([[:space:]]|\(|$)' "$COLLECT"
  echo "$output"
  [ "$status" -eq 1 ]
  run grep -n 'EXTERNAL_STATUS_GH' "$COLLECT" "${SKILL_DIR}/SKILL.md"
  [ "$status" -eq 1 ]
}

@test "AB800: with no forge port installed, PR numbers are not read and the page says so" {
  port create_item "$WIT_EPIC" "An epic" --field "State=New" >/dev/null
  mkdir -p "${T}/home"
  HOME="${T}/home" EXTERNAL_STATUS_FORGE="" collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  jq -e '.merged_prs == [] and .open_prs == [] and (.forge.note | test("the forge port is not installed"))' "$SNAP"
  [ ! -e "$FORGE_LOG" ]
  # An explicit override that names nothing is a configuration error, not a note.
  EXTERNAL_STATUS_FORGE="${T}/nowhere/port.sh" collect
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"EXTERNAL_STATUS_FORGE is missing"* ]] || return 1
  no_snapshot
}

@test "AB798: a fan-out that records nothing, fails, or records an unrequested read stops the collector with 65" {
  port create_item "$WIT_EPIC" "An epic" --field "State=New" >/dev/null
  stub_port noworker
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"no answer was recorded for get_relations"* ]] || return 1
  no_snapshot
  stub_port workerfail
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"a parallel read worker failed"* ]] || return 1
  no_snapshot
  stub_port extra
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"answers were recorded for"* ]] || return 1
  no_snapshot
  # control: the real port through the same copy path succeeds
  export EXTERNAL_STATUS_BOARD="${T}/boards/port-real.sh"
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  [ -s "$SNAP" ]
}

@test "AB798: a read that answers JSON of the wrong shape stops the collector with 65" {
  local epic
  epic="$(port create_item "$WIT_EPIC" "An epic" --field "State=New")"
  port create_item "$WIT_STORY" "A story" --field "State=New" --parent "$epic" >/dev/null
  stub_port itemobj
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"get_item"*"did not answer the op's documented JSON shape"* ]] || return 1
  no_snapshot
  stub_port relobj
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"get_relations ${epic} did not answer the op's documented JSON shape"* ]] || return 1
  no_snapshot
}

@test "AB798: a per-item read that exits 1 for a listed item is an incomplete read: 65, op and id named, no snapshot" {
  local epic story
  epic="$(port create_item "$WIT_EPIC" "An epic" --field "State=New")"
  story="$(port create_item "$WIT_STORY" "A story" --field "State=New" --parent "$epic")"
  port add_comment "$story" "[drain-batch] drain-20261020T101010Z-widget claimed"
  stub_port rel1
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"get_relations ${epic} answered exit 1 for an item list_items named"* ]] || return 1
  no_snapshot
  stub_port item1
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"get_item ${story} answered exit 1 for an item list_items named"* ]] || return 1
  no_snapshot
  stub_port comm1
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"get_comments ${story} answered exit 1 for an item list_items named"* ]] || return 1
  no_snapshot
  # control: the real port through the same copy path succeeds, Story counted
  EXTERNAL_STATUS_BOARD="${T}/boards/port-real.sh" collect
  [ "$status" -eq 0 ]
  jq -e --argjson e "$epic" '.epics[] | select(.id == $e) | .stories == {"New": 1}' "$SNAP"
}

@test "AB798: a port that defines one of the collector's own functions cannot replace it, and the load fails loudly" {
  port create_item "$WIT_EPIC" "An epic" --field "State=New" >/dev/null
  local fn
  for fn in die progress outcome fetch_all _es_list; do
    stub_port "shadow:$fn"
    collect
    echo "fn: $fn / status: $status / stderr: $stderr"
    [ "$status" -eq 65 ] || return 1
    [[ "$stderr" == *"port: "*"${fn}: readonly function"* ]] || return 1
    no_snapshot
  done
  # _es_read_stripe stays replaceable (the noworker / workerfail / extra stubs
  # above replace it): the same shadow of it loads and runs.
  stub_port "shadow:_es_read_stripe"
  collect
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"no answer was recorded"* ]] || return 1
  [[ "$stderr" != *"readonly function"* ]]
}

@test "AB798: a marker with an impossible or future date is dropped and counted; a real one, a leap day included, is kept" {
  local epic s s2 fut
  epic="$(port create_item "$WIT_EPIC" "An epic" --field "State=New")"
  s="$(port create_item "$WIT_STORY" "A story" --field "State=$DEPLOYED" --parent "$epic")"
  s2="$(port create_item "$WIT_STORY" "Leap story" --field "State=$DEPLOYED" --parent "$epic")"
  fut="$(jq -rn 'now + 30 * 86400 | strftime("%Y%m%dT%H%M%SZ")')"
  port add_comment "$s" "[drain-batch] drain-20261020T101010Z-widget claimed"
  port add_comment "$s" "[drain-batch] drain-99999999T999999Z-x claimed"
  # read as prose, so this PR stays with the batch opened above
  port add_comment "$s" "https://github.com/acme/widget/pull/7"
  port add_comment "$s" "[drain-batch] drain-20260230T000000Z-x blocked"
  port add_comment "$s" "[drain-batch] drain-${fut}-x claimed"
  port add_comment "$s" "[drain-batch] drain-20261020T101010Z-widget delivered"
  port add_comment "$s2" "[drain-batch] drain-20240229T120000Z-leap delivered"
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  jq -e --argjson s "$s" '[.batches[].batch] == ["drain-20261020T101010Z-widget", "drain-20240229T120000Z-leap"]
    and .batches[0].items == [{id: $s, title: "A story", state: "Deployed", outcome: "delivered", prs: [7]}]' "$SNAP"
  [[ "$stderr" == *"collect.sh: markers: 2 batches on 2 Stories; 3 marker(s) dropped for an impossible or future date"* ]] || return 1
  jq -n '{project: {name: "widget", tagline: "Widgets", what: "A widget service.", purpose: "Make widgets.", principles: []},
          loop: [], themes: [], batch_notes: {}, attention: [], roadmap: {shipped: [], now: [], next: [], later: []}}' >"${T}/narrative.json"
  render --strict "$SNAP" "${T}/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
}

@test "AB798: a relative EXTERNAL_STATUS_BOARD, EXTERNAL_STATUS_FORGE or FORGE_CONFIG is refused before any read" {
  port create_item "$WIT_EPIC" "An epic" --field "State=New" >/dev/null
  echo '{"stale": true}' >"$SNAP"
  EXTERNAL_STATUS_BOARD="scripts/boards/port.sh" run --separate-stderr bash -c 'cd "$1" && bash "$2" --repo "$3" --out "$4"' _ "$REPO_ROOT" "$COLLECT" "$R" "$SNAP"
  echo "stderr: $stderr"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"EXTERNAL_STATUS_BOARD must be an absolute path"* ]] || return 1
  no_snapshot
  EXTERNAL_STATUS_FORGE="forge/port.sh" run --separate-stderr bash -c 'cd "$1" && bash "$2" --repo "$3" --out "$4"' _ "$T" "$COLLECT" "$R" "$SNAP"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"EXTERNAL_STATUS_FORGE must be an absolute path"* ]] || return 1
  no_snapshot
  # The forge port's own override is checked for existence here and loaded
  # in the repository: relative, it is refused too.
  FORGE_CONFIG="forge.env" run --separate-stderr bash -c 'cd "$1" && bash "$2" --repo "$3" --out "$4"' _ "$R" "$COLLECT" "$R" "$SNAP"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"FORGE_CONFIG must be an absolute path"* ]] || return 1
  no_snapshot
  # Refused before any read: the forge was never asked.
  [ ! -e "$FORGE_LOG" ]
  [ ! -e "$GH_LOG" ]
}

@test "AB798: a failure after the temporary snapshot exists leaves no --out and no temporary file" {
  port create_item "$WIT_EPIC" "An epic" --field "State=New" >/dev/null
  echo '{"stale": true}' >"$SNAP"
  # jq that fails only for the final assembly (the one call slurping the
  # hierarchy), i.e. after the temporary snapshot beside --out was created.
  local real; real="$(command -v jq)"
  mkdir -p "${T}/jqbin"
  printf '#!/bin/bash\ncase " $* " in *" --slurpfile hier "*) touch "%s/assembly-ran"; exit 5 ;; esac\nexec "%s" "$@"\n' "$T" "$real" >"${T}/jqbin/jq"
  chmod +x "${T}/jqbin/jq"
  PATH="${T}/jqbin:$PATH" collect
  echo "stderr: $stderr"
  [ "$status" -eq 65 ]
  [ -e "${T}/assembly-ran" ]
  [[ "$stderr" == *"the snapshot could not be assembled"* ]] || return 1
  no_snapshot
  # control: the same run with the real jq writes the snapshot, and only it
  collect
  [ "$status" -eq 0 ]
  [ -s "$SNAP" ]
  run find "${T}/out" -name '.snapshot.*'
  [ -z "$output" ]
}

# --- an adapter without a needed op is named ----------------------------------

@test "AB798: an adapter answering exit 2 for list_items stops the collector with 2, naming op and platform" {
  stub_port unsupported
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"list_items"* ]] || return 1
  [[ "$stderr" == *"'mock'"* ]] || return 1
  [[ "$stderr" == *"port: Error: Adapter mock does not implement"* ]] || return 1
  no_snapshot
  run find "${T}/out" -type f
  [ -z "$output" ]
}

# --- hierarchy, scope and counts ------------------------------------------------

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

@test "AB798: on a component-scoped board another component's Epic is dropped; Epic Stories and empty states count" {
  local comp_id e_in e_far e_via f_via
  comp_id="$(port create_item "$WIT_COMPONENT" "widget")"
  printf 'BOARD_PLATFORM=mock\nAZDO_COMPONENT=widget\nAZDO_COMPONENT_ID=%s\n' "$comp_id" >"${R}/board.env"
  e_in="$(port create_item "$WIT_EPIC" "Our epic" --field "State=New")"
  e_far="$(port create_item "$WIT_EPIC" "Their epic" --field "State=New" --field "${FIELD}=other")"
  e_via="$(port create_item "$WIT_EPIC" "Shared epic" --field "State=New" --field "${FIELD}=other")"
  f_via="$(port create_item "$WIT_FEATURE" "Shared feature" --field "State=New" --field "${FIELD}=other" --parent "$e_via")"
  port create_item "$WIT_STORY" "Our story there" --field "State=$READY" --parent "$f_via" >/dev/null
  port create_item "$WIT_STORY" "Story on the epic" --field "State=$DEPLOYED" --parent "$e_in" >/dev/null
  port create_item "$WIT_STORY" "No state" --field "State=" >/dev/null
  # Non-vacuous: the far Epic is on the board and carries another component.
  port list_items "$WIT_EPIC" | jq -e --argjson e "$e_far" 'any(.[]; .id == $e)'
  port get_item "$e_far" | jq -e --arg f "$FIELD" '.fields[$f] == "other"'

  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  # Kept: our Epic (by its field) and the shared Epic and Feature (an ancestor
  # of our Story). Dropped: their Epic.
  jq -e --argjson a "$e_in" --argjson b "$e_via" '[.epics[].id] | sort == ([$a, $b] | sort)' "$SNAP"
  jq -e --argjson f "$f_via" '[.epics[].features[].id] == [$f]' "$SNAP"
  run jq -r --argjson e "$e_far" '[.. | objects | select(.id? == $e)] | length' "$SNAP"
  [ "$output" = "0" ]
  # A Story parented to the Epic counts in the Epic; a missing state is a bucket.
  jq -e --argjson e "$e_in" --arg d "$DEPLOYED" '.epics[] | select(.id == $e) | .stories == {($d): 1}' "$SNAP"
  jq -e '.unparented_stories == {"(no state)": 1}' "$SNAP"

  jq -n --argjson e "$e_in" '{
    project: {name: "widget", tagline: "Widgets", what: "A widget service.", purpose: "Make widgets.", principles: []},
    loop: [], themes: [], batch_notes: {}, attention: [],
    roadmap: {shipped: [], now: [{epic: $e, label: "Our epic", text: "In progress."}], next: [], later: []}}' >"${T}/narrative.json"
  render --strict "$SNAP" "${T}/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  grep -qF "1 of 1 stories done &middot; #${e_in}" "$PAGE"
  run grep -c 'Their epic' "$PAGE"
  [ "$output" = "0" ]
  [ "$(kpi 'active roadmap Epics')" = "2" ]
  # Every kept item here is stamped: no note about unstamped items.
  jq -e '[.epics[] | .component_stamped, (.features[] | .component_stamped)] | all(. == true)' "$SNAP"
  run grep -c 'unstamped-note' "$PAGE"
  [ "$output" = "0" ]
}

# unstamped_narrative <epic-id> — a figure-free narrative naming one Epic.
unstamped_narrative() {
  jq -n --argjson e "$1" '{
    project: {name: "widget", tagline: "Widgets", what: "A widget service.", purpose: "Make widgets.", principles: []},
    loop: [], themes: [], batch_notes: {}, attention: [],
    roadmap: {shipped: [], now: [{epic: $e, label: "Old epic", text: "In progress."}], next: [], later: []}}' >"${T}/narrative.json"
}

@test "AB798: on a component-scoped board an Epic and Feature with no component are kept, counted and named in one note" {
  local comp_id e_in e_old f_old
  comp_id="$(port create_item "$WIT_COMPONENT" "widget")"
  printf 'BOARD_PLATFORM=mock\nAZDO_COMPONENT=widget\nAZDO_COMPONENT_ID=%s\n' "$comp_id" >"${R}/board.env"
  e_in="$(port create_item "$WIT_EPIC" "Our epic" --field "State=New")"
  e_old="$(port create_item "$WIT_EPIC" "Old epic" --field "State=New" --field "${FIELD}=")"
  f_old="$(port create_item "$WIT_FEATURE" "Old feature" --field "State=New" --field "${FIELD}=" --parent "$e_old")"
  port create_item "$WIT_STORY" "Old story" --field "State=$DEPLOYED" --field "${FIELD}=" --parent "$f_old" >/dev/null
  port create_item "$WIT_STORY" "Old loose story" --field "State=$READY" --field "${FIELD}=" >/dev/null
  # Non-vacuous: the board stamps a component, and the old Epic and Feature carry none.
  run port get_item "$e_in"
  [ "$status" -eq 0 ]
  jq -e --arg f "$FIELD" '.fields[$f] == "widget"' <<<"$output"
  for i in "$e_old" "$f_old"; do
    run port get_item "$i"
    [ "$status" -eq 0 ] || return 1
    jq -e --arg f "$FIELD" '(.fields[$f] // "") == ""' <<<"$output"
  done

  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  run jq -c '[.epics[] | {id, component_stamped}] | sort_by(.id)' "$SNAP"
  [ "$status" -eq 0 ]
  [ "$output" = "$(jq -cn --argjson a "$e_in" --argjson b "$e_old" '[{id: $a, component_stamped: true}, {id: $b, component_stamped: false}] | sort_by(.id)')" ]
  run jq -c --argjson e "$e_old" '.epics[] | select(.id == $e) | [.features[] | {id, component_stamped, stories}]' "$SNAP"
  [ "$status" -eq 0 ]
  [ "$output" = "[{\"id\":${f_old},\"component_stamped\":false,\"stories\":{\"${DEPLOYED}\":1}}]" ]
  # An unstamped Story without a parent counts as this component's too.
  run jq -c '.unparented_stories' "$SNAP"
  [ "$status" -eq 0 ]
  [ "$output" = "{\"${READY}\":1}" ]

  unstamped_narrative "$e_old"
  render --strict "$SNAP" "${T}/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  [ "$(kpi 'active roadmap Epics')" = "2" ]
  grep -qF "1 of 1 stories done &middot; #${e_old}" "$PAGE"
  run grep -c 'unstamped-note' "$PAGE"
  [ "$output" = "1" ]
  grep -qF "2 board items (Epics and Features) carry no component; they are included as this project's." "$PAGE"
}

@test "AB798: on a component-scoped board an Epic naming another component is still dropped beside an unstamped one" {
  local comp_id e_far f_far e_old
  comp_id="$(port create_item "$WIT_COMPONENT" "widget")"
  printf 'BOARD_PLATFORM=mock\nAZDO_COMPONENT=widget\nAZDO_COMPONENT_ID=%s\n' "$comp_id" >"${R}/board.env"
  e_far="$(port create_item "$WIT_EPIC" "Their epic" --field "State=New" --field "${FIELD}=other")"
  f_far="$(port create_item "$WIT_FEATURE" "Their feature" --field "State=New" --field "${FIELD}=other" --parent "$e_far")"
  port create_item "$WIT_STORY" "Their loose story" --field "State=$READY" --field "${FIELD}=other" >/dev/null
  e_old="$(port create_item "$WIT_EPIC" "Old epic" --field "State=New" --field "${FIELD}=")"
  # Non-vacuous: their Epic is on the board, naming another component.
  run port get_item "$e_far"
  [ "$status" -eq 0 ]
  jq -e --arg f "$FIELD" '.fields[$f] == "other"' <<<"$output"

  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  run jq -c '[.epics[].id]' "$SNAP"
  [ "$status" -eq 0 ]
  [ "$output" = "[${e_old}]" ]
  run jq -r --argjson e "$e_far" --argjson f "$f_far" '[.. | objects | select(.id? == $e or .id? == $f)] | length' "$SNAP"
  [ "$status" -eq 0 ]
  [ "$output" = "0" ]
  run jq -c '.unparented_stories' "$SNAP"
  [ "$output" = "{}" ]

  unstamped_narrative "$e_old"
  render --strict "$SNAP" "${T}/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  [ "$(kpi 'active roadmap Epics')" = "1" ]
  run grep -c 'Their epic\|Their feature' "$PAGE"
  [ "$output" = "0" ]
  grep -qF "1 board item (an Epic or Feature) carries no component; it is included as this project's." "$PAGE"
}

@test "AB798: a mock board with a component set (padeltournament's shape) keeps its Features that carry no component" {
  local comp_id epic f_in f_a f_b
  comp_id="$(port create_item "$WIT_COMPONENT" "padel")"
  printf 'BOARD_PLATFORM=mock\nAZDO_COMPONENT=padel\nAZDO_COMPONENT_ID=%s\n' "$comp_id" >"${R}/board.env"
  epic="$(port create_item "$WIT_EPIC" "Tournament" --field "State=New")"
  f_in="$(port create_item "$WIT_FEATURE" "Draw" --field "State=New" --parent "$epic")"
  f_a="$(port create_item "$WIT_FEATURE" "Scoring" --field "State=New" --field "${FIELD}=" --parent "$epic")"
  f_b="$(port create_item "$WIT_FEATURE" "Courts" --field "State=New" --field "${FIELD}=")"
  port create_item "$WIT_STORY" "Score a set" --field "State=$READY" --field "${FIELD}=" --parent "$f_a" >/dev/null
  run port get_item "$f_b"
  [ "$status" -eq 0 ]
  jq -e --arg f "$FIELD" '(.fields[$f] // "") == ""' <<<"$output"

  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  run jq -c --argjson e "$epic" '.epics[] | select(.id == $e) | [.features[] | {id, component_stamped}] | sort_by(.id)' "$SNAP"
  [ "$status" -eq 0 ]
  [ "$output" = "$(jq -cn --argjson a "$f_in" --argjson b "$f_a" '[{id: $a, component_stamped: true}, {id: $b, component_stamped: false}] | sort_by(.id)')" ]
  run jq -c '[.features_without_epic[] | {id, component_stamped}]' "$SNAP"
  [ "$status" -eq 0 ]
  [ "$output" = "[{\"id\":${f_b},\"component_stamped\":false}]" ]

  unstamped_narrative "$epic"
  # The roadmap names only the (stamped) Epic: the note still counts both
  # unstamped Features, the one under it and the one under no Epic.
  run jq -e --argjson a "$f_a" --argjson b "$f_b" 'all(.. ; . != $a and . != $b)' "${T}/narrative.json"
  [ "$status" -eq 0 ]
  render --strict "$SNAP" "${T}/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  grep -qF "2 board items (Epics and Features) carry no component; they are included as this project's." "$PAGE"
}

# --- the Azure DevOps adapter, end to end, against a curl stub -----------------

# azdo_stub — curl and az stubs serving the board in $AZDO_STUB_BOARD
# ({items: {"<id>": {type, title, state, changed, component, children, comments}}})
# the way Azure DevOps answers the adapter's requests; every URL is logged to
# $AZDO_STUB_LOG and every az call to $AZ_LOG. Comments are answered NEWEST
# FIRST, so the collector has to order them by date.
azdo_stub() {
  mkdir -p "${T}/azbin"
  export AZDO_STUB_BOARD="${T}/azdo-board.json" AZDO_STUB_LOG="${T}/azdo-urls.log" AZ_LOG="${T}/az.log"
  : >"$AZDO_STUB_LOG"; : >"$AZ_LOG"
  cat >"${T}/azbin/curl" <<'SH'
#!/bin/bash
out=""; data=""; prev=""
for a in "$@"; do
  [ "$prev" = "-o" ] && out="$a"; [ "$prev" = "-d" ] && data="$a"; prev="$a"
done
url="${*: -1}"
B="$AZDO_STUB_BOARD"
printf '%s\n' "$url" >>"$AZDO_STUB_LOG"
case "$url" in
  */wit/wiql\?*)
    wit="$(jq -r '.query' <<<"$data" | sed -n "s/.*WorkItemType\] = '\([^']*\)'.*/\1/p")"
    jq --arg t "$wit" '{workItems: [.items | to_entries[] | select(.value.type == $t) | {id: (.key | tonumber)}]}' "$B" >"$out" ;;
  */wit/workitems\?ids=*)
    ids="${url#*ids=}"; ids="${ids%%&*}"
    jq --arg ids "$ids" '. as $b | {value: [($ids | split(","))[] as $i | $b.items[$i]
      | {id: ($i | tonumber), fields: {"System.Title": .title, "System.State": .state}}]}' "$B" >"$out" ;;
  */wit/workitems/*)
    id="${url##*/workitems/}"; id="${id%%\?*}"
    jq --arg i "$id" '.items[$i] as $x | {id: ($i | tonumber),
      fields: {"System.Title": $x.title, "System.ChangedDate": $x.changed, "Custom.targetComponentID": $x.component},
      relations: [$x.children[]? | {rel: "System.LinkTypes.Hierarchy-Forward", url: ("https://dev.azure.com/o/p/_apis/wit/workItems/\(.)")}]}' "$B" >"$out" ;;
  */wit/workItems/*/comments\?*)
    id="${url##*/workItems/}"; id="${id%%/*}"
    jq --arg i "$id" '{comments: ([.items[$i].comments[]? | {text, createdDate: .date, createdBy: {displayName: "drain"}}] | reverse)}' "$B" >"$out" ;;
  *) printf '404'; exit 0 ;;
esac
printf '200'
SH
  printf '#!/bin/bash\nprintf "%%s\\n" "$*" >>"$AZ_LOG"\necho stub-token\n' >"${T}/azbin/az"
  chmod +x "${T}/azbin/curl" "${T}/azbin/az"
  printf 'BOARD_PLATFORM=azuredevops\nAZDO_ORG=o\nAZDO_PROJECT=p\nAZDO_COMPONENT=widget\nAZDO_COMPONENT_ID=1\n' >"${R}/board.env"
}

@test "AB798: on Azure DevOps the collector resolves the identity once, scopes to the component, and orders comments by date" {
  azdo_stub
  local recent old
  recent="$(jq -rn 'now - 86400 | todate')"; old="2020-01-01T00:00:00Z"
  jq -n --arg e "$WIT_EPIC" --arg f "$WIT_FEATURE" --arg s "$WIT_STORY" --arg r "$recent" --arg o "$old" '{items: {
    "10": {type: $e, title: "Ours", state: "Active", changed: $r, component: "widget", children: [11]},
    "11": {type: $f, title: "Our feature", state: "Active", changed: $r, component: "widget", children: [12, 13]},
    "12": {type: $s, title: "Delivered story", state: "Deployed", changed: $r, component: "widget", comments: [
            {text: "<div>[drain-batch] drain-20261020T101010Z-widget-1 claimed</div>", date: "2026-10-20T10:10:10.5Z"},
            {text: "https://github.com/acme/widget/pull/7", date: "2026-10-21T09:00:00.25Z"},
            {text: "[drain-batch] drain-20261020T101010Z-widget-1 delivered", date: "2026-10-21T09:00:01.125Z"}]},
    "13": {type: $s, title: "Unstamped story", state: "New", changed: $r, component: null,
           comments: [{text: "[drain-batch] drain-20261021T000000Z-widget-1 claimed", date: "2026-10-21T00:00:00Z"}]},
    "20": {type: $e, title: "Theirs", state: "Active", changed: $r, component: "other", children: [21]},
    "21": {type: $f, title: "Their feature", state: "Active", changed: $r, component: "other", children: [22]},
    "22": {type: $s, title: "Their story", state: "New", changed: $r, component: "other"},
    "30": {type: $e, title: "Shared", state: "Active", changed: $r, component: "other", children: [31]},
    "31": {type: $f, title: "Shared feature", state: "Active", changed: $r, component: "other", children: [32]},
    "32": {type: $s, title: "Our story there", state: "New", changed: $r, component: "widget"},
    "40": {type: $s, title: "Old loose story", state: "", changed: $o, component: "widget"},
    "50": {type: $e, title: "Unstamped epic", state: "Active", changed: $o, component: null, children: [51]},
    "51": {type: $f, title: "Unstamped feature", state: "Active", changed: $o, component: ""}}}' >"$AZDO_STUB_BOARD"

  PATH="${T}/azbin:$PATH" collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  # One identity resolution for the whole run (not one per read).
  [ "$(wc -l <"$AZ_LOG" | tr -d ' ')" = "1" ]
  # Scope: ours by field, the shared Epic and Feature as ancestors of our Story,
  # the Epic and Feature with no component (null, and "") as ours; theirs is gone.
  run jq -c '[.epics[] | {id, component_stamped, features: [.features[] | {id, component_stamped}]}]' "$SNAP"
  [ "$status" -eq 0 ]
  [ "$output" = '[{"id":10,"component_stamped":true,"features":[{"id":11,"component_stamped":true}]},{"id":30,"component_stamped":true,"features":[{"id":31,"component_stamped":true}]},{"id":50,"component_stamped":false,"features":[{"id":51,"component_stamped":false}]}]' ]
  run jq -r '[.. | objects | select(.id? == 20 or .id? == 21)] | length' "$SNAP"
  [ "$output" = "0" ]
  # Hierarchy from get_item's relations; the unstamped Story still counts.
  jq -e '(.epics[] | select(.id == 10) | .features[0].stories) == {"Deployed": 1, "New": 1}' "$SNAP"
  jq -e '.unparented_stories == {"(no state)": 1}' "$SNAP"
  # Comments read for every Story changed in the window that is not another
  # component's: the unstamped one too.
  run grep -oE '/workItems/[0-9]+/comments' "$AZDO_STUB_LOG"
  [ "$(printf '%s\n' "$output" | sort | tr '\n' ' ')" = "/workItems/12/comments /workItems/13/comments /workItems/32/comments " ]
  # Answered newest first, ordered by date: the PR follows the claimed marker.
  jq -e '.batches == [
          {batch: "drain-20261021T000000Z-widget-1", started: "20261021T000000Z", last: "2026-10-21T00:00:00Z",
           items: [{id: 13, title: "Unstamped story", state: "New", outcome: "claimed", prs: []}]},
          {batch: "drain-20261020T101010Z-widget-1", started: "20261020T101010Z", last: "2026-10-21T09:00:01Z",
           items: [{id: 12, title: "Delivered story", state: "Deployed", outcome: "delivered", prs: [7]}]}]' "$SNAP"
  jq -e '.board.item_url_base == "https://dev.azure.com/o/p/_workitems/edit/"' "$SNAP"
  # get_item per listed item, no separate get_relations request.
  [ "$(grep -cE '/wit/workitems/[0-9]+\?' "$AZDO_STUB_LOG")" -eq 13 ]
}

# --- batches and PRs from the board and the forge ------------------------------

@test "AB798: a PR is attributed to the batch whose marker it follows; forks are dropped; merged PRs are read by date" {
  local epic s1 s2
  epic="$(port create_item "$WIT_EPIC" "Make widgets" --field "State=New")"
  s1="$(port create_item "$WIT_STORY" "Retried widget" --field "State=$DEPLOYED" --parent "$epic")"
  s2="$(port create_item "$WIT_STORY" "Abandoned widget" --field "State=$READY" --parent "$epic")"
  port add_comment "$s1" "[drain-batch] drain-20260301T000000Z-widget claimed"
  port add_comment "$s1" "[drain-batch] drain-20260301T000000Z-widget rejected"
  port add_comment "$s1" "[drain-batch] drain-20260302T000000Z-widget claimed"
  port add_comment "$s1" "https://github.com/acme/widget/pull/7"
  port add_comment "$s1" "[drain-batch] drain-20260302T000000Z-widget delivered"
  port add_comment "$s2" "[drain-batch] drain-20260303T000000Z-widget claimed"
  local slug2="abandoned-widget"
  { merged_pr 7 "feat: retried widget" "feat/retried-widget"
    merged_pr 9 "fix: #${s1} from a fork" "feat/retried-widget" true; } | proposals merged >"$FORGE_MERGED"
  # The port's verdict is carried as it is answered (the github adapter's
  # STARTUP_FAILURE -> failing is pinned in forge-conformance.bats).
  { open_pr 11 "fork: #${s2}" "feat/${slug2}" true none
    open_pr 12 "names it: #${s2}" "someone/else" false failing; } | proposals open >"$FORGE_OPEN"

  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  # A shows no PR, B shows PR 7; C is claimed-only.
  jq -e --argjson s "$s1" '.batches[] | select(.batch == "drain-20260301T000000Z-widget") | .items == [{id: $s, title: "Retried widget", state: "Deployed", outcome: "rejected", prs: []}]' "$SNAP"
  jq -e --argjson s "$s1" '.batches[] | select(.batch == "drain-20260302T000000Z-widget") | .items[0] | .id == $s and .outcome == "delivered" and .prs == [7]' "$SNAP"
  jq -e '.batches[0].batch == "drain-20260303T000000Z-widget" and .batches[0].items[0].outcome == "claimed"' "$SNAP"
  # Forks never reach the snapshot; the port's failing verdict is carried.
  jq -e '[.merged_prs[].number] == [7] and [.open_prs[].number] == [12] and .open_prs[0].checks == "failing"' "$SNAP"
  jq -e '.forge.truncated == {merged: false, open: false}' "$SNAP"
  # The merged list is asked for by merge date, with a limit and without check
  # results (the page does not show them); the open one with its own limit.
  grep -qxE -- 'ARGV: list_proposals --state merged --limit 1000 --no-checks --merged-since [0-9]{4}-[0-9]{2}-[0-9]{2}' "$FORGE_LOG"
  grep -qx -- 'ARGV: list_proposals --state open --limit 200' "$FORGE_LOG"

  jq -n '{project: {name: "widget", tagline: "Widgets", what: "A widget service.", purpose: "Make widgets.", principles: []},
          loop: [], themes: [{id: "core", name: "Core", summary: "Core.", loop: [], prs: [7]}], batch_notes: {}, attention: [],
          roadmap: {shipped: [], now: [], next: [], later: []}}' >"${T}/narrative.json"
  render --strict "$SNAP" "${T}/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  # The abandoned batch is not current (old, and the only PR naming its Story
  # is a fork's or matches by title only); it is unfinished.
  grep -qF 'No batch is in flight.' "$PAGE"
  grep -qF '<span class="pill p-unfinished">unfinished</span>' "$PAGE"
  run grep -c 'pull/9"' "$PAGE"
  [ "$output" = "0" ]
}

@test "AB798: the PR-URL scan reads only the first 8192 characters of a comment" {
  local epic s pad
  epic="$(port create_item "$WIT_EPIC" "An epic" --field "State=New")"
  s="$(port create_item "$WIT_STORY" "A story" --field "State=$DEPLOYED" --parent "$epic")"
  port add_comment "$s" "[drain-batch] drain-20261020T101010Z-widget delivered"
  pad="$(head -c 9000 /dev/zero | tr '\0' 'a')"
  # inside the cap: attributed; past it: never scanned
  port add_comment "$s" "https://github.com/acme/widget/pull/5 ${pad} https://github.com/acme/widget/pull/99"
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  jq -e '.batches[0].items[0].prs == [5]' "$SNAP"
}

@test "AB798: a capped forge answer is carried as truncated" {
  port create_item "$WIT_EPIC" "An epic" --field "State=New" >/dev/null
  # Truncation is the port's answer: it is carried as given...
  jq -n '[range(0; 200) | {number: (. + 1), title: "t", url: "u", merged_at: null, updated_at: null,
          head_ref: "b", is_cross_repository: false, checks: "none"}]' >"${T}/two-hundred.json"
  jq '{state: "open", truncated: true, proposals: .}' "${T}/two-hundred.json" >"$FORGE_OPEN"
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  jq -e '.forge.truncated == {merged: false, open: true} and (.open_prs | length) == 200' "$SNAP"
  # ...never guessed from the count: exactly the limit, not truncated, is not.
  jq '{state: "open", truncated: false, proposals: .}' "${T}/two-hundred.json" >"$FORGE_OPEN"
  merged_pr 1 "t" "b" | proposals merged true >"$FORGE_MERGED"
  collect
  [ "$status" -eq 0 ]
  jq -e '.forge.truncated == {merged: true, open: false} and (.open_prs | length) == 200' "$SNAP"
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
  { merged_pr 7 "feat: second widget" "feat/second-widget"; merged_pr 8 "chore: tidy" "chore/tidy" false 3; } \
    | proposals merged >"$FORGE_MERGED"
  open_pr 9 "feat: first widget" "feat/x" false passing | proposals open >"$FORGE_OPEN"

  local before; before="$(cksum <"$MOCK_BOARD_STATE")"
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  [ -s "$SNAP" ]
  # Read-only: the board file is byte-identical after the collector ran.
  [ "$(cksum <"$MOCK_BOARD_STATE")" = "$before" ]
  # Progress, per phase, on stderr; nothing temporary is left beside --out.
  [[ "$stderr" == *"collect.sh: board: listed 1 Epics, 2 Features, 2 Stories"* ]] || return 1
  [[ "$stderr" == *"collect.sh: board: hierarchy and item reads: 5 reads"* ]] || return 1
  [[ "$stderr" == *"collect.sh: board: comment reads: 2 reads"* ]] || return 1
  run find "${T}/out" -name '.snapshot.*'
  [ -z "$output" ]
  jq -e '.board.item_url_base == null and .forge.repo_url == "https://github.com/acme/widget"' "$SNAP"
  jq -e --argjson e "$epic" --argjson f "$feat" '.epics | length == 1 and .[0].id == $e and .[0].features[0].id == $f' "$SNAP"
  jq -e --argjson l "$lone" '[.features_without_epic[].id] == [$l]' "$SNAP"
  jq -e --argjson s "$s2" '.batches == [{batch: "drain-20261020T101010Z-widget", started: "20261020T101010Z", last: null,
        items: [{id: $s, title: "Second widget", state: "Deployed", outcome: "delivered", prs: [7]}]}]' "$SNAP"
  jq -e '[.merged_prs[].number] == [7, 8] and .open_prs[0].checks == "passing"' "$SNAP"
  # Exactly the two list_proposals reads reached the forge port, nothing else
  # did, and no vendor CLI was called.
  [ "$(grep -c '^ARGV: ' "$FORGE_LOG")" -eq 2 ]
  run grep -vc '^ARGV: list_proposals ' "$FORGE_LOG"
  [ "$output" = "0" ]
  [ ! -e "$GH_LOG" ]

  jq -n --argjson e "$epic" --argjson f "$feat" --argjson l "$lone" '{
    project: {name: "widget", tagline: "Widgets for everyone", what: "A widget service.", purpose: "Make widgets.",
              principles: [{name: "Small", text: "Small changes."}]},
    loop: [{id: "build", label: "Build", text: "Make it"}],
    themes: [{id: "core", name: "Core", summary: "The core widget.", loop: ["build"], prs: [7, 8]}],
    batch_notes: {},
    roadmap: {shipped: [], now: [{epic: $e, label: "Make widgets", text: "In progress."}],
              next: [{feature: $l, label: "Widget extras", text: "Planned."}], later: []},
    attention: []}' >"${T}/narrative.json"
  render --strict "$SNAP" "${T}/narrative.json" "$PAGE"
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
  [ ! -e "$FORGE_LOG" ]
  [ ! -e "$GH_LOG" ]
  jq '.themes = [] | .roadmap = {shipped: [], now: [], next: [], later: []} | .batch_notes = {} | .attention = []' \
    "$FIX/narrative.json" >"${T}/narrative.json"
  render --strict "$SNAP" "${T}/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  [ "$(kpi 'changes landed')" = "n/a" ]
  grep -qF "no forge.env: pull requests were not read" "$PAGE"
}
