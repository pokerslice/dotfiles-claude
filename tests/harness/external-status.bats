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
  # An attention figure is computed too.
  jq '.attention += [{level: "info", title: "In flight", text: "Changes still open.", figure: "open_prs"}]' \
    "$FIX/narrative.json" >"${T}/figure.json"
  render --strict "$FIX/snapshot.json" "${T}/figure.json" "$PAGE"
  [ "$status" -eq 0 ]
  grep -qF "In flight <span class=\"mono\">(${open} open changes)</span>" "$PAGE"
  # The retired outside-the-Epics figure (AB#857: those Stories are a peer of
  # the Epics, not a risk) is refused under --strict. Without it the item is
  # still shown, its text and tracked work item kept, with no figure.
  jq '.attention += [{level: "warn", title: "Loose work", text: "Some Stories have no parent, tracked by AB#700.", figure: "unparented_open_stories"}]' \
    "$FIX/narrative.json" >"${T}/retired.json"
  rm -f "$PAGE"
  render --strict "$FIX/snapshot.json" "${T}/retired.json" "$PAGE"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"retired figure 'unparented_open_stories'"* ]] || return 1
  [ ! -e "$PAGE" ]
  render "$FIX/snapshot.json" "${T}/retired.json" "$PAGE"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"retired figure 'unparented_open_stories'"*"the item is shown without it"* ]] || return 1
  grep -qF '<div class="warn"><div><b>Loose work</b><p>Some Stories have no parent, tracked by AB#700.</p></div></div>' "$PAGE"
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
  grep -qF '<div class="card current"><h3><bdi>Story in flight</bdi></h3>' "$PAGE"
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
  grep -qF '<div class="card current"><h3><bdi>Story in flight</bdi></h3><ol class="stepper"' "$PAGE"
  [ "$(grep -o '<ol class="stepper"' "$PAGE" | wc -l | tr -d ' ')" = "1" ]
  grep -qF '<div class="card current"><h3><bdi>Rejected one</bdi></h3><p><span class="pill p-rejected">rejected</span></p>' "$PAGE"
  grep -qF '<div class="card current"><h3><bdi>Blocked one</bdi></h3><p><span class="pill p-blocked">blocked</span></p>' "$PAGE"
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
# ({items: {"<id>": {type, title, state, changed, state_changed, component,
# children, comments}}}; state_changed is served as the real field,
# Microsoft.VSTS.Common.StateChangeDate; an item with no component key has no
# component field at all, as Azure DevOps leaves an empty field out)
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
      fields: ({"System.Title": $x.title, "System.ChangedDate": $x.changed,
                "Microsoft.VSTS.Common.StateChangeDate": $x.state_changed}
               + if $x | has("component") then {"Custom.targetComponentID": $x.component} else {} end),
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
    "12": {type: $s, title: "Delivered story", state: "Deployed", changed: $r, state_changed: "2026-07-01T09:00:00.123Z",
           component: "widget", comments: [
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
    "32": {type: $s, title: "Our story there", state: "New", changed: $r, state_changed: "2999-01-01T00:00:00Z", component: "widget"},
    "40": {type: $s, title: "Old loose story", state: "", changed: $o, state_changed: "2019-12-31T09:00:00.5Z", component: "widget"},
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
  # The dates come from Azure DevOps' own fields (System.ChangedDate and
  # Microsoft.VSTS.Common.StateChangeDate), to the second: a fractional date is
  # cut, a date far ahead is no date, and a Story the board gives none has none.
  # Theirs (22) carries none of it.
  run jq -c '[.parented_stories[] | {id, changed, state_changed, epic, feature}]' "$SNAP"
  echo "parented: $output"
  [ "$output" = "$(jq -cn --arg r "$recent" '[
    {id: 12, changed: $r, state_changed: "2026-07-01T09:00:00Z", epic: 10, feature: null},
    {id: 13, changed: $r, state_changed: null, epic: 10, feature: null},
    {id: 32, changed: $r, state_changed: null, epic: 30, feature: null}]')" ]
  run jq -c '[.outside_stories[] | {id, changed, state_changed}]' "$SNAP"
  echo "outside: $output"
  [ "$output" = '[{"id":40,"changed":"2020-01-01T00:00:00Z","state_changed":"2019-12-31T09:00:00Z"}]' ]
  # get_item per listed item, no separate get_relations request.
  [ "$(grep -cE '/wit/workitems/[0-9]+\?' "$AZDO_STUB_LOG")" -eq 13 ]
}

# --- the GitHub adapter, end to end, against a gh stub (AB#859) ----------------

# gh_board_stub — a gh serving the board in $GH_STUB_BOARD ({items: {"<n>":
# {type, title, state, state_set, children, comments}}}) the way GitHub answers
# the github adapter's requests: the project's items for list_items, an issue's
# sub-issues for get_relations, the issue with its Delivery State value for
# get_item — whose updatedAt is state_set, answered only when the query selects
# it inside the `st:` Delivery State single-select fragment, as GraphQL does —
# and its comments for get_comments. Every call is logged to $GH_STUB_LOG.
# A Project can hold other repositories' issues: `foreign: [{repo, number, type,
# title, state, state_set}]` adds them to the project's items, and a child may
# be {repo, number}; `repo` (default acme/widget) is how the Project names this
# repository. An item's repository is answered only when the query selects it.
gh_board_stub() {
  mkdir -p "${T}/ghbin"
  export GH_STUB_BOARD="${T}/gh-board.json" GH_STUB_LOG="${T}/gh-stub.log"
  : >"$GH_STUB_LOG"
  cat >"${T}/ghbin/gh" <<'SH'
#!/bin/bash
printf '%s\n' "$*" >>"$GH_STUB_LOG"
B="$GH_STUB_BOARD"
[ "$1 $2" = "auth status" ] && exit 0
if [ "$1 $2" = "issue view" ]; then
  jq --arg n "$3" '{comments: [.items[$n].comments[]? | {body: .text, author: {login: "drain"}, createdAt: .date}]}' "$B"
  exit 0
fi
[ "$1 $2" = "api graphql" ] || { echo "gh stub: unexpected call: $*" >&2; exit 99; }
query="" n=""
for a in "$@"; do
  case "$a" in query=*) query="${a#query=}" ;; n=*) n="${a#n=}" ;; esac
done
sel=false
if printf '%s' "$query" | tr '\n\t' '  ' | grep -qE 'st:[[:space:]]*fieldValueByName\(name:[[:space:]]*"Delivery State"\)[[:space:]]*\{[[:space:]]*\.\.\.[[:space:]]*on[[:space:]]+ProjectV2ItemFieldSingleSelectValue[[:space:]]*\{([^{}]*[^{}A-Za-z0-9_])?updatedAt([^{}A-Za-z0-9_][^{}]*)?\}'; then
  sel=true
fi
case "$query" in *nameWithOwner*) repo_sel=true ;; *) repo_sel=false ;; esac
case "$query" in
  *"items(first:100"*)
    jq --argjson rs "$repo_sel" '(.repo // "acme/widget") as $r
      | {data: {node: {items: {pageInfo: {hasNextPage: false, endCursor: null},
      nodes: ([.items | to_entries[] | {n: (.key | tonumber), repo: $r, v: .value}] + [.foreign[]? | {n: .number, repo: .repo, v: .}]
        | map({updatedAt: "2026-01-01T00:00:00Z", state: {name: .v.state}, prio: null,
          content: ({number: .n, title: .v.title, issueType: {name: .v.type}, labels: {nodes: []}}
                    + if $rs then {repository: {nameWithOwner: .repo}} else {} end)}))}}}}' "$B" ;;
  *subIssues*)
    jq --arg n "$n" --argjson rs "$repo_sel" '(.repo // "acme/widget") as $r | {totalCount: 0, nodes: []} as $none
      | {data: {repository: {issue: ((if $rs then {repository: {nameWithOwner: ($r | ascii_downcase)}} else {} end)
      + {blockedBy: $none, blocking: $none, parent: null,
      subIssues: {nodes: [.items[$n].children[]? | (if type == "object" then . else {repo: $r, number: .} end)
        | {number} + if $rs then {repository: {nameWithOwner: .repo}} else {} end]},
      projectItems: {nodes: [{project: {id: "PVT_x"}, sa: null}]}})}}}' "$B" ;;
  *issueType*)
    jq --arg n "$n" --argjson sel "$sel" '.items[$n] as $x
      | {data: {repository: {issue: {number: ($n | tonumber), title: $x.title, body: "", state: "OPEN",
          issueType: {name: $x.type}, labels: {nodes: []}, assignees: {nodes: []},
          projectItems: {nodes: [{project: {id: "PVT_x"},
            st: ({name: $x.state} + if $sel and ($x | has("state_set")) then {updatedAt: $x.state_set} else {} end),
            pr: null, sa: null}]}}}}}' "$B" ;;
  *) echo "gh stub: unexpected query" >&2; exit 99 ;;
esac
SH
  chmod +x "${T}/ghbin/gh"
  printf 'BOARD_PLATFORM=github\nGITHUB_OWNER=acme\nGITHUB_REPO=widget\nGITHUB_PROJECT_ID=PVT_x\n' >"${R}/board.env"
}

# @verifies REQ-856: the page shows where recent delivery went (on a GitHub board).
@test "REQ-856: on a GitHub board each Epic and the work outside the Epics shows its share of the Stories delivered in the window; the shares add up" {
  gh_board_stub
  local d2 d3 d5 d5f d100
  d2="$(jq -rn 'now - 2 * 86400 | todate')"; d3="$(jq -rn 'now - 3 * 86400 | todate')"
  d5="$(jq -rn 'now - 5 * 86400 | todate')"; d5f="${d5%Z}.5Z"; d100="$(jq -rn 'now - 100 * 86400 | todate')"
  jq -n --arg d2 "$d2" --arg d3 "$d3" --arg d5f "$d5f" --arg d100 "$d100" '{items: {
    "10": {type: "Epic", title: "Make widgets", state: "Active", children: [11, 12]},
    "11": {type: "Feature", title: "Widget core", state: "Active", children: [13]},
    "12": {type: "Story", title: "feat: on the epic", state: "Deployed", state_set: $d2},
    "13": {type: "Story", title: "fix: in the feature", state: "Released", state_set: $d5f},
    "20": {type: "Story", title: "docs: shipped", state: "Deployed", state_set: $d3},
    "21": {type: "Story", title: "chore: shipped long ago", state: "Released", state_set: $d100},
    "22": {type: "Story", title: "fix: no date on the board", state: "Deployed"},
    "23": {type: "Story", title: "fix: a date of another shape", state: "Deployed", state_set: "2026-07-01 09:00:00"},
    "24": {type: "Story", title: "feat(skills): still open", state: "New", state_set: $d2}}}' >"$GH_STUB_BOARD"

  PATH="${T}/ghbin:$PATH" collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  jq -e '.board.platform == "github" and .board.delivery_dates == true' "$SNAP"
  # Each Story is dated by the board: when its Delivery State was last set, to
  # the second; none, or one of another shape, is no date.
  run jq -c '[(.parented_stories[], .outside_stories[]) | {id, state_changed}] | sort_by(.id)' "$SNAP"
  echo "dates: $output"
  [ "$output" = "$(jq -cn --arg d2 "$d2" --arg d3 "$d3" --arg d5 "$d5" --arg d100 "$d100" '[
    {id: 12, state_changed: $d2}, {id: 13, state_changed: $d5}, {id: 20, state_changed: $d3},
    {id: 21, state_changed: $d100}, {id: 22, state_changed: null}, {id: 23, state_changed: null},
    {id: 24, state_changed: $d2}]')" ]
  run jq -c '[.parented_stories[] | {id, epic, feature}]' "$SNAP"
  [ "$output" = '[{"id":12,"epic":10,"feature":null},{"id":13,"epic":10,"feature":null}]' ]
  # One get_item per Story (and none per Epic or Feature).
  [ "$(grep -c 'number title body state' "$GH_STUB_LOG")" -eq 7 ]

  plain_narrative
  render --strict "$SNAP" "${T}/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  # In the window: 12 and 13 under the Epic, 20 outside; 21 is before it, 24 is
  # not delivered, 22 and 23 carry no usable date. The shares add up to all three.
  run share_values
  echo "shares: $output"
  [ "$output" = "$(printf 'epic 2 67\noutside 1 33')" ]
  grep -qF '<p class="small muted" id="delivery-total">3 Stories delivered in the window in all.</p>' "$PAGE"
  grep -qF 'id="delivery-undated">2 delivered Stories carry no usable date on the board' "$PAGE"
  run ! grep -qF 'cannot be computed' "$PAGE"
  run ! grep -qF 'id="delivery-basis"' "$PAGE"
}

@test "AB859: a GitHub board that gives none of its delivered Stories a date still says the window cannot be computed" {
  gh_board_stub
  jq -n '{items: {
    "10": {type: "Epic", title: "Make widgets", state: "Active", children: [12]},
    "12": {type: "Story", title: "feat: on the epic", state: "Deployed"},
    "20": {type: "Story", title: "docs: shipped", state: "Released", state_set: "not a date"}}}' >"$GH_STUB_BOARD"
  PATH="${T}/ghbin:$PATH" collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  jq -e '[(.parented_stories[], .outside_stories[]) | .state_changed] == [null, null]' "$SNAP"
  plain_narrative
  render --strict "$SNAP" "${T}/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  run share_values
  [ -z "$output" ]
  grep -qF 'id="delivery-total">Where delivery went in the window cannot be computed: the board (github) gives no date for its delivered Stories (2 Stories are delivered in all, when is not known).</p>' "$PAGE"
}

@test "AB859: on a GitHub Project that also holds another repository's issues, only this repository's reach the snapshot and the page, and no number borrows a date" {
  gh_board_stub
  local d1 d2 d3
  d1="$(jq -rn 'now - 1 * 86400 | todate')"; d2="$(jq -rn 'now - 2 * 86400 | todate')"
  d3="$(jq -rn 'now - 3 * 86400 | todate')"
  # The Project names this repository "Acme/Widget" (GitHub owner and repository
  # names are case-insensitive). acme/secretrepo shares the numbers 10 and 21,
  # has a Story (30) this repository has no issue for, and its 21 is this Epic's
  # sub-issue, which does not make this repository's 21 part of the Epic.
  jq -n --arg d1 "$d1" --arg d2 "$d2" --arg d3 "$d3" '{repo: "Acme/Widget", items: {
    "10": {type: "Epic", title: "Make widgets", state: "Active", children: [12, {repo: "acme/secretrepo", number: 21}]},
    "12": {type: "Story", title: "feat: on the epic", state: "Deployed", state_set: $d2},
    "20": {type: "Story", title: "docs: shipped", state: "Deployed", state_set: $d3},
    "21": {type: "Story", title: "chore: still open here", state: "New", state_set: $d1}},
    foreign: [
    {repo: "acme/secretrepo", number: 10, type: "Epic", title: "SECRETREPO acquisition of Falcon Corp", state: "Active"},
    {repo: "acme/secretrepo", number: 21, type: "Story", title: "fix: SECRETREPO layoffs tooling", state: "Released", state_set: $d1},
    {repo: "ACME/SecretRepo", number: 30, type: "Story", title: "feat: SECRETREPO only story", state: "Released", state_set: $d1}]}' >"$GH_STUB_BOARD"

  PATH="${T}/ghbin:$PATH" collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  run grep -c 'SECRETREPO' "$SNAP"
  [ "$output" = "0" ]
  jq -e '[.epics[] | {id, title}] == [{id: 10, title: "Make widgets"}]' "$SNAP"
  # 21 is this repository's open Story outside the Epic, dated by its own state;
  # the other repository's Released 21 and 30 are not counted or read.
  run jq -c '[.parented_stories[] | .id]' "$SNAP"
  [ "$output" = "[12]" ]
  run jq -c '[.outside_stories[] | {id, state, state_changed}] | sort_by(.id)' "$SNAP"
  echo "outside: $output"
  [ "$output" = "$(jq -cn --arg d1 "$d1" --arg d3 "$d3" '[
    {id: 20, state: "Deployed", state_changed: $d3}, {id: 21, state: "New", state_changed: $d1}]')" ]
  [ "$(grep -c 'number title body state' "$GH_STUB_LOG")" -eq 3 ]
  run grep -cE -- '(^| )n=30( |$)|^issue view 30 ' "$GH_STUB_LOG"
  [ "$output" = "0" ]

  plain_narrative
  render --strict "$SNAP" "${T}/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  run grep -c 'SECRETREPO' "$PAGE"
  [ "$output" = "0" ]
  run share_values
  echo "shares: $output"
  [ "$output" = "$(printf 'epic 1 50\noutside 1 50')" ]
  grep -qF '<p class="small muted" id="delivery-total">2 Stories delivered in the window in all.</p>' "$PAGE"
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

# --- work outside the Epics (AB#857, REQ-856) -----------------------------------
#
# A Story with no parent Epic or Feature is a peer of the Epics: a roadmap row
# with its open / in-progress / delivered counts (never a warning), a share of
# the Stories delivered in the recent window beside each Epic's, and a count
# per kind, the kind read from the title's leading conventional prefix only.

# outside_row — the text of the roadmap's Outside-the-Epics row on $PAGE.
outside_row() { grep -o '<g id="outside-row">.*</g>' "$PAGE" | sed 's/<\/g>.*//'; }

# share_values — "<kind> <count> <pct>" per row of the delivery-share chart.
share_values() {
  grep -oE 'data-share="[a-z]+"|<span class="v">[0-9]+ &middot; [0-9]+%' "$PAGE" \
    | sed -E 's/data-share="([a-z]+)"/\1/; s/<span class="v">([0-9]+) &middot; ([0-9]+)%/\1 \2/' \
    | paste -d' ' - -
}

# kind_count <kind> — the Stories cell of that kind's row in the kind table.
kind_count() {
  grep -oE "<tr data-kind=\"$1\"><td class=\"mono\">[a-z]+</td><td>[^<]*</td><td class=\"mono\">[0-9]+" "$PAGE" \
    | sed -E 's/.*>([0-9]+)$/\1/'
}

# plain_narrative — a figure-free narrative with an empty roadmap.
plain_narrative() {
  jq -n '{project: {name: "widget", tagline: "Widgets", what: "A widget service.", purpose: "Make widgets.", principles: []},
          loop: [], themes: [], batch_notes: {}, attention: [],
          roadmap: {shipped: [], now: [], next: [], later: []}}' >"${T}/narrative.json"
}

# @verifies REQ-856: work outside the Epics appears beside the roadmap.
@test "REQ-856: the roadmap shows work outside the Epics as a row with its open, in-progress and delivered counts, not as a warning" {
  render --strict "$FIX/snapshot.json" "$FIX/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  # Each count from the snapshot's facts and the profile's states it carries.
  local counts open prog deliv closed total done
  counts="$(jq -r '.delivered_states as $dl | .closed_states as $dn | .in_progress_states as $ip
    | [.outside_stories[] | .state as $s
       | if ($dl | index($s)) then "d" elif ($dn | index($s)) then "c" elif ($ip | index($s)) then "p" else "o" end]
    | "\(map(select(. == "o")) | length) \(map(select(. == "p")) | length) \(map(select(. == "d")) | length) \(map(select(. == "c")) | length) \(length)"' \
    "$FIX/snapshot.json")"
  read -r open prog deliv closed total <<<"$counts"
  # The bar: delivered over open, in progress and delivered. A closed Story
  # is neither outstanding nor delivered (AB#860).
  done="$deliv" total=$((total - closed))
  # Non-vacuous: the fixture has Stories in every bucket.
  [ "$open" -gt 0 ] && [ "$prog" -gt 0 ] && [ "$deliv" -gt 0 ] && [ "$closed" -gt 0 ]
  # The same Stories as the per-state counts the snapshot has always carried.
  jq -e '(.outside_stories | group_by(.state) | map({key: .[0].state, value: length}) | from_entries) == .unparented_stories' "$FIX/snapshot.json"
  run outside_row
  echo "row: $output"
  [[ "$output" == *">Outside the Epics</text>"* ]] || return 1
  [[ "$output" == *">${done} of ${total} stories done &middot; ${open} open &middot; ${prog} in progress &middot; ${deliv} delivered &middot; ${closed} closed</text>"* ]] || return 1
  # The same progress bar as an Epic: filled done / total of its width.
  [[ "$output" == *'width="956" height="7" rx="3.5" fill="var(--todo)"'* ]] || return 1
  [[ "$output" == *"width=\"$(( (956 * done + total / 2) / total ))\" height=\"7\" rx=\"3.5\" fill=\"var(--ok)\""* ]] || return 1
  # Not a warning: a neutral frame, no warning colour, no attention item.
  [[ "$output" != *"warn"* && "$output" != *"--bad"* ]] || return 1
  run grep -c '<div class="warn">' "$PAGE"
  [ "$output" = "0" ]
  # The skill no longer recommends raising parentless Stories in attention.
  run grep -c 'unparented_open_stories' "${REPO_ROOT}/home/skills/external-status/SKILL.md"
  [ "$output" = "0" ]
}

# @verifies REQ-856: the page shows where recent delivery went.
@test "REQ-856: each Epic and the work outside the Epics shows its share of the Stories delivered in the window; the shares add up" {
  render --strict "$FIX/snapshot.json" "$FIX/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  # Expected, from the snapshot: delivered (the profile's Deployed/Released),
  # placed inside the window by the date it entered its state (its last change
  # where the board records no state change), per Epic and outside.
  local want
  want="$(jq -r '((.generated_at | fromdateiso8601) - .forge.merged_window_days * 86400) as $from
    | .delivered_states as $dl
    | def inwin: (.state as $s | $dl | index($s)) and (.state_changed // .changed) != null
                 and ((.state_changed // .changed) | fromdateiso8601) >= $from;
      [(.parented_stories[], .outside_stories[]) | select(inwin)] | length' "$FIX/snapshot.json")"
  # Non-vacuous: the window, the state and a missing date each exclude a Story,
  # and one Story edited inside the window but delivered before it is out.
  [ "$want" -eq 4 ]
  jq -e '[.parented_stories[], .outside_stories[]] | (map(select(.changed == null)) | length) > 0
         and (map(select(.state == "New")) | length) > 0
         and (map(select(.state_changed != null and .changed >= "2026-09-10" and .state_changed < "2026-09-10")) | length) > 0' \
    "$FIX/snapshot.json"
  run share_values
  echo "shares: $output"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'epic 2 50\nepic 1 25\noutside 1 25')" ]
  # The counts add up to every Story delivered in the window, the percentages to 100.
  [ "$(awk '{ s += $2 } END { print s }' <<<"$output")" -eq "$want" ]
  [ "$(awk '{ s += $3 } END { print s }' <<<"$output")" -eq 100 ]
  grep -qF "<p class=\"small muted\" id=\"delivery-total\">${want} Stories delivered in the window in all.</p>" "$PAGE"
  # Each Epic row names its Epic; the delivered states are the snapshot's.
  grep -qF 'data-share="epic"><span class="lbl"><bdi>Active epic</bdi> <a class="wi" href="https://boards.example.test/acme/_workitems/edit/10">AB#10</a>' "$PAGE"
  grep -qF 'data-share="outside"><span class="lbl"><b>Outside the Epics</b>' "$PAGE"
  grep -qF "This project's Stories delivered (<bdi>Deployed</bdi> or <bdi>Released</bdi>) in the last 6 weeks" "$PAGE"
  # Which date placed each Story is said, with how many fell back.
  grep -qF 'A Story is placed in the window by the date it entered its current state on the board.' "$PAGE"
  grep -qF 'id="delivery-basis">1 Story in the window is placed by the date it last changed instead' "$PAGE"
  grep -qF 'id="delivery-undated">1 delivered Story carries no usable date on the board' "$PAGE"
  # An Epic or Feature with no delivery in the window is not a row, and the page says so.
  grep -qF 'id="delivery-unlisted">1 Epic or Feature with none of these Stories delivered in the window is not listed.' "$PAGE"
  # The by-kind counts are all time, and the table says so.
  grep -qF '<th>Stories (all states)</th><th>Delivered (all time)</th>' "$PAGE"
}

# @verifies REQ-856: the page shows where recent delivery went.
@test "REQ-856: the collector records outside Stories and where each parented Story delivers into; the page computes the views from them" {
  local released inprog epic feat loose s_ep s_ft s_lf o1 o2 o3 o4
  released="$(jq -r '.states.storyReleased' "$PROFILE")"
  inprog="$(jq -r '.states.storyInProgress' "$PROFILE")"
  epic="$(port create_item "$WIT_EPIC" "Make widgets" --field "State=New")"
  feat="$(port create_item "$WIT_FEATURE" "Widget core" --field "State=New" --parent "$epic")"
  loose="$(port create_item "$WIT_FEATURE" "Loose feature" --field "State=New")"
  s_ep="$(port create_item "$WIT_STORY" "feat: on the epic" --field "State=$DEPLOYED" --parent "$epic")"
  s_ft="$(port create_item "$WIT_STORY" "fix: in the feature" --field "State=$released" --parent "$feat")"
  s_lf="$(port create_item "$WIT_STORY" "chore: in a feature with no epic" --field "State=$DEPLOYED" --parent "$loose")"
  o1="$(port create_item "$WIT_STORY" "fix(board): still open" --field "State=$READY")"
  o2="$(port create_item "$WIT_STORY" "feat(skills): going" --field "State=$inprog")"
  o3="$(port create_item "$WIT_STORY" "docs: shipped" --field "State=$DEPLOYED")"
  o4="$(port create_item "$WIT_STORY" "Shipped long ago" --field "State=$released")"
  # o4 last changed before the window.
  jq --arg i "$o4" '.items[$i].changed = "2026-01-01T00:00:00Z"' "$MOCK_BOARD_STATE" >"${T}/board.json"
  mv "${T}/board.json" "$MOCK_BOARD_STATE"

  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  jq -e --arg d "$DEPLOYED" --arg r "$released" --arg p "$inprog" --slurpfile pr "$PROFILE" \
    '.delivered_states == ([$d, $r] | unique) and .in_progress_states == ([$p] + $pr[0].states.storyActive | unique)' "$SNAP"
  jq -e '.board.delivery_dates == true' "$SNAP"
  run jq -c '[.outside_stories[] | del(.changed, .state_changed)]' "$SNAP"
  [ "$output" = "$(jq -cn --argjson a "$o1" --argjson b "$o2" --argjson c "$o3" --argjson e "$o4" \
    --arg n "$READY" --arg p "$inprog" --arg d "$DEPLOYED" --arg r "$released" \
    '[{id: $a, state: $n, kind: "fix"}, {id: $b, state: $p, kind: "feature"}, {id: $c, state: $d, kind: "docs"}, {id: $e, state: $r, kind: "other"}]')" ]
  jq -e --argjson e "$o4" '.outside_stories[] | select(.id == $e) | .changed == "2026-01-01T00:00:00Z"' "$SNAP"
  jq -e 'all(.outside_stories[], .parented_stories[]; (.changed | type) == "string")' "$SNAP"
  jq -e '(.outside_stories | group_by(.state) | map({key: .[0].state, value: length}) | from_entries) == .unparented_stories' "$SNAP"
  # Titles are not carried for these views: only the kind derived from them.
  jq -e 'all(.outside_stories[], .parented_stories[]; has("title") | not)' "$SNAP"
  run jq -c '[.parented_stories[] | {id, epic, feature}]' "$SNAP"
  [ "$output" = "$(jq -cn --argjson e "$epic" --argjson l "$loose" --argjson a "$s_ep" --argjson b "$s_ft" --argjson c "$s_lf" \
    '[{id: $a, epic: $e, feature: null}, {id: $b, epic: $e, feature: null}, {id: $c, epic: null, feature: $l}]')" ]

  plain_narrative
  render --strict "$SNAP" "${T}/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  run outside_row
  [[ "$output" == *">2 of 4 stories done &middot; 1 open &middot; 1 in progress &middot; 2 delivered</text>"* ]] || return 1
  run share_values
  echo "shares: $output"
  [ "$output" = "$(printf 'epic 2 50\nfeature 1 25\noutside 1 25')" ]
  grep -qF "data-share=\"feature\"><span class=\"lbl\"><bdi>Loose feature</bdi> <span class=\"muted small\">(Feature, no Epic here)</span> <span class=\"wi\">#${loose}</span>" "$PAGE"
  grep -qF '<p class="small muted" id="delivery-total">4 Stories delivered in the window in all.</p>' "$PAGE"
}

# kind_row <title> <kind> — one Story outside the Epics titled <title>: the
# collector counts it as <kind>, and the page's breakdown shows one Story of
# that kind and none of any other.
kind_row() {
  local s k
  s="$(port create_item "$WIT_STORY" "$1" --field "State=$READY")"
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ] || return 1
  run jq -c '[.outside_stories[] | {id, kind}]' "$SNAP"
  echo "outside: $output"
  [ "$output" = "[{\"id\":${s},\"kind\":\"$2\"}]" ] || return 1
  plain_narrative
  render --strict "$SNAP" "${T}/narrative.json" "$PAGE"
  [ "$status" -eq 0 ] || return 1
  for k in fix feature chore docs retro other; do
    if [ "$k" = "$2" ]; then
      [ "$(kind_count "$k")" = "1" ] || return 1
    else
      [ "$(kind_count "$k")" = "0" ] || return 1
    fi
  done
}

# @verifies REQ-856: work outside the Epics is broken down by kind (Examples row fix).
@test "REQ-856: kind outline: fix(board): refuse an empty answer is counted as fix" {
  kind_row "fix(board): refuse an empty answer" fix
}

# @verifies REQ-856: work outside the Epics is broken down by kind (Examples row feature).
@test "REQ-856: kind outline: feat(skills): a new status view is counted as feature" {
  kind_row "feat(skills): a new status view" feature
}

# @verifies REQ-856: work outside the Epics is broken down by kind (Examples row chore).
@test "REQ-856: kind outline: chore(settings): drop an unused plugin is counted as chore" {
  kind_row "chore(settings): drop an unused plugin" chore
}

# @verifies REQ-856: work outside the Epics is broken down by kind (Examples row docs).
@test "REQ-856: kind outline: docs: explain the landing path is counted as docs" {
  kind_row "docs: explain the landing path" docs
}

# @verifies REQ-856: work outside the Epics is broken down by kind (Examples row retro).
@test "REQ-856: kind outline: fix(meta): retro mechanisms from the last batch is counted as retro" {
  kind_row "fix(meta): retro mechanisms from the last batch" retro
}

# @verifies REQ-856: work outside the Epics is broken down by kind (Examples row other).
@test "REQ-856: kind outline: Assurance-claim traceability gate is counted as other" {
  kind_row "Assurance-claim traceability gate" other
}

# @verifies REQ-856: work outside the Epics is broken down by kind.
@test "REQ-856: the kind is read only from the title's leading conventional prefix, deterministically" {
  # title<TAB>kind: the type is matched case-insensitively; leading blanks are
  # skipped; `!` marks a breaking change; the retro scope, or a subject whose
  # first word is retro or retrospective, is retro; retro must be a whole
  # word; anything that is not one of the four types at the very start, with
  # its colon, is other.
  local rows
  rows="$(printf '%s\t%s\n' \
    "Fix(Board): upper-case type" fix \
    "  docs: leading blanks" docs \
    "feat!: a breaking change" feature \
    "chore(retro): follow-ups" retro \
    "docs: Retrospective notes" retro \
    "fix: retrofit the widget" fix \
    "fixup: not a conventional type" other \
    "refactor: not one of the four" other \
    "a later fix(board): is not a prefix" other \
    "<script>fix: x</script>" other \
    "fix(meta) retro mechanisms" other)"
  local title kind s
  : >"${T}/kinds.tsv"
  while IFS=$'\t' read -r title kind; do
    s="$(port create_item "$WIT_STORY" "$title" --field "State=$READY")"
    printf '%s\t%s\t%s\n' "$s" "$kind" "$title" >>"${T}/kinds.tsv"
  done <<<"$rows"
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  local got
  while IFS=$'\t' read -r s kind title; do
    got="$(jq -r --argjson s "$s" '.outside_stories[] | select(.id == $s) | .kind' "$SNAP")"
    echo "title: [$title] -> $got (want $kind)"
    [ "$got" = "$kind" ] || return 1
  done <"${T}/kinds.tsv"
  # Deterministic: a second run derives the same kinds.
  cp "$SNAP" "${T}/first.json"
  collect
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.outside_stories[] | {id, kind}]' "$SNAP")" = "$(jq -c '[.outside_stories[] | {id, kind}]' "${T}/first.json")" ]
  # The hostile title never reaches the page: only its kind is counted.
  plain_narrative
  render --strict "$SNAP" "${T}/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  run grep -c '<script>' "$PAGE"
  [ "$output" = "0" ]
  [ "$(kind_count other)" = "5" ]
  [ "$(kind_count retro)" = "2" ]
}

# @verifies REQ-856: every figure comes from the board, never from the narrative.
@test "REQ-856: every count and share in these views is computed from the snapshot; the narrative states none" {
  # The fixture narrative states no figure (its prose holds no digit).
  run jq -r '[.project.name, .project.tagline, .project.what, .project.purpose, (.project.principles[] | .name, .text),
              (.loop[] | .label, .text), (.themes[] | .name, .summary), (.batch_notes[] | .summary, .why),
              .earlier.label, .earlier.text, (.roadmap[][] | .label, .text, .when // empty), (.attention[] | .title, .text)]
             | map(select(test("[0-9]"))) | length' "$FIX/narrative.json"
  [ "$output" = "0" ]
  render --strict "$FIX/snapshot.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  run outside_row
  [[ "$output" == *">2 of 5 stories done &middot; 2 open &middot; 1 in progress &middot; 2 delivered &middot; 1 closed</text>"* ]] || return 1
  # The same narrative over changed board facts: every figure follows the facts.
  jq '.outside_stories += [{id: 60, state: "Released", kind: "docs", changed: "2026-10-21T00:00:00Z"},
                           {id: 61, state: "Deployed", kind: "docs", changed: "2026-10-21T00:00:00Z"}]
      | .parented_stories |= map(if .id == 44 then .state = "New" else . end)' \
    "$FIX/snapshot.json" >"${T}/changed.json"
  render --strict "${T}/changed.json" "$FIX/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  run outside_row
  [[ "$output" == *">4 of 7 stories done &middot; 2 open &middot; 1 in progress &middot; 4 delivered &middot; 1 closed</text>"* ]] || return 1
  run share_values
  echo "shares: $output"
  [ "$output" = "$(printf 'outside 3 60\nepic 2 40')" ]
  grep -qF '<p class="small muted" id="delivery-total">5 Stories delivered in the window in all.</p>' "$PAGE"
  [ "$(kind_count docs)" = "2" ]
  # A delivered state is the snapshot's (the profile's), never a fixed name.
  jq '.delivered_states = ["Shipped"] | .done_states += ["Shipped"]
      | .outside_stories |= map(if .id == 53 then .state = "Shipped" else . end)' "$FIX/snapshot.json" >"${T}/shipped.json"
  render --strict "${T}/shipped.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  run share_values
  [ "$output" = "outside 1 100" ]
  grep -qF 'Stories delivered (<bdi>Shipped</bdi>) in the last' "$PAGE"
  # Board text in these views is escaped (a narrative with no roadmap label
  # for the Epic, so its board title is the label).
  jq '.epics[0].title = "<img src=x onerror=alert(1)> Tom & Jerry"' "$FIX/snapshot.json" >"${T}/hostile.json"
  plain_narrative
  render --strict "${T}/hostile.json" "${T}/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  grep -qF 'data-share="epic"><span class="lbl"><bdi>&lt;img src=x onerror=alert(1)&gt; Tom &amp; Jerry</bdi>' "$PAGE"
  run grep -c '<img' "$PAGE"
  [ "$output" = "0" ]
}

@test "AB857: a snapshot from before these facts renders without the outside views" {
  jq 'del(.outside_stories, .parented_stories, .delivered_states, .in_progress_states, .open_states)' "$FIX/snapshot.json" >"${T}/old.json"
  render --strict "${T}/old.json" "$FIX/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  run grep -c 'outside-row\|id="delivery"\|outside-kinds' "$PAGE"
  [ "$output" = "0" ]
}

# --- AB#857 edge cases: shares, styling, hostile and look-alike titles ----------

# snap_with <jq filter> — the fixture snapshot, changed by the filter, in $T/edge.json.
snap_with() { jq --arg w "2026-10-20T00:00:00Z" "$1" "$FIX/snapshot.json" >"${T}/edge.json"; }

# @verifies REQ-856: the page shows where recent delivery went (the shares add up).
@test "REQ-856: the shares add up to exactly all Stories delivered in the window, however the rounding falls" {
  # Three equal parts (33.33% each), seven parts in an uneven spread, and two
  # parts: whole-number percentages must still sum to 100, counts to the total.
  local filter total
  for filter in \
    '.parented_stories = [{id:1,state:"Deployed",changed:$w,epic:10,feature:null},{id:2,state:"Deployed",changed:$w,epic:20,feature:null}]
     | .outside_stories = [{id:3,state:"Deployed",kind:"fix",changed:$w}]' \
    '.parented_stories = [range(1; 7) | {id:., state:"Deployed", changed:$w, epic:(if . % 3 == 0 then null else (10 * (. % 3)) end), feature:(if . % 3 == 0 then 77 else null end)}]
     | .outside_stories = [{id:9,state:"Released",kind:"fix",changed:$w}]
     | .features_without_epic = [{id:77,title:"Loose",stories:{}}]' \
    '.parented_stories = [{id:1,state:"Deployed",changed:$w,epic:10,feature:null}]
     | .outside_stories = [{id:2,state:"Deployed",kind:"fix",changed:$w}]
     | .features_without_epic = [{id:77,title:"Loose",stories:{}}]'; do
    snap_with "$filter"
    total="$(jq '[.parented_stories[], .outside_stories[] | select(.state == "Deployed" or .state == "Released")] | length' "${T}/edge.json")"
    render --strict "${T}/edge.json" "$FIX/narrative.json" "$PAGE"
    echo "stderr: $stderr"
    [ "$status" -eq 0 ]
    run share_values
    echo "shares: $output (total $total)"
    [ "$(awk '{ s += $2 } END { print s }' <<<"$output")" -eq "$total" ]
    [ "$(awk '{ s += $3 } END { print s }' <<<"$output")" -eq 100 ]
    grep -qF "id=\"delivery-total\">${total} Stories delivered in the window in all." "$PAGE"
  done
}

# @verifies REQ-856: the page shows where recent delivery went (the window bounds).
@test "REQ-856: a delivered Story exactly at the window start counts, one just before it does not, and the shares still add up" {
  # generated_at 2026-10-22T12:00:00Z and a 42 day window: from 2026-09-10T12:00:00Z.
  snap_with '.parented_stories = [{id:1,state:"Deployed",changed:"2026-09-10T12:00:00Z",epic:10,feature:null},
                                  {id:2,state:"Deployed",changed:"2026-09-10T11:59:59Z",epic:10,feature:null}]
             | .outside_stories = [{id:3,state:"Released",changed:"2026-09-10T12:00:01Z",kind:"fix"},
                                   {id:4,state:"Released",changed:"2026-09-10T11:59:00Z",kind:"fix"}]'
  render --strict "${T}/edge.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  run share_values
  echo "shares: $output"
  [ "$output" = "$(printf 'epic 1 50\noutside 1 50')" ]
  grep -qF 'id="delivery-total">2 Stories delivered in the window in all.' "$PAGE"
}

# @verifies REQ-856: the page shows where recent delivery went (nothing delivered in the window).
@test "REQ-856: with Stories delivered only before the window the page says none was delivered in it; an unknown window is never a zero" {
  # Delivered Stories exist, every one dated before the window: the shares in
  # the window add up to zero, and the page says so with no share row.
  snap_with '.parented_stories |= map(.changed = "2026-01-01T00:00:00Z" | del(.state_changed))
             | .outside_stories |= map(.changed = "2026-01-01T00:00:00Z" | del(.state_changed))'
  [ "$(jq '[.parented_stories[], .outside_stories[] | select(.state == "Deployed" or .state == "Released")] | length' "${T}/edge.json")" -gt 0 ]
  render --strict "${T}/edge.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  run share_values
  [ -z "$output" ]
  grep -qF 'id="delivery-total">No Story of this project was delivered in the window.</p>' "$PAGE"
  # The same delivered Stories with no date at all: the window is unknown, so
  # the page says it cannot be computed, never that nothing was delivered.
  snap_with '.parented_stories |= map(.changed = null | del(.state_changed))
             | .outside_stories |= map(.changed = null | del(.state_changed))'
  render --strict "${T}/edge.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  run share_values
  [ -z "$output" ]
  run grep -c 'No Story of this project was delivered\|No Story of this project with a known date' "$PAGE"
  [ "$output" = "0" ]
  local n; n="$(jq '[.parented_stories[], .outside_stories[] | select(.state == "Deployed" or .state == "Released")] | length' "${T}/edge.json")"
  grep -qF "id=\"delivery-total\">Where delivery went in the window cannot be computed: the board (azuredevops) gives no date for its delivered Stories (${n} Stories are delivered in all, when is not known).</p>" "$PAGE"
  # Some dated outside the window, some undated: no false zero either.
  snap_with '.parented_stories |= map(.changed = null | del(.state_changed))
             | .outside_stories |= map(.changed = "2026-01-01T00:00:00Z" | del(.state_changed))'
  render --strict "${T}/edge.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  grep -qF 'id="delivery-total">No Story of this project with a known date was delivered in the window.</p>' "$PAGE"
  grep -qF 'id="delivery-undated">' "$PAGE"
}

# @verifies REQ-856: work outside the Epics appears beside the roadmap (never a warning).
@test "REQ-856: the outside row is never styled as a warning, whatever its counts" {
  local variant
  for variant in \
    '.outside_stories = [range(0; 200) | {id: (1000 + .), state: "New", kind: "other", changed: null}]' \
    '.outside_stories = [range(0; 5) | {id: (1000 + .), state: "Deployed", kind: "fix", changed: $w}]'; do
    snap_with "$variant"
    render --strict "${T}/edge.json" "$FIX/narrative.json" "$PAGE"
    echo "stderr: $stderr"
    [ "$status" -eq 0 ]
    run outside_row
    echo "row: $output"
    [[ "$output" == *">Outside the Epics</text>"* ]] || return 1
    [[ "$output" == *'stroke="var(--line)"'* ]] || return 1
    [[ "$output" != *"warn"* && "$output" != *"--bad"* ]] || return 1
    run grep -c '<div class="warn">' "$PAGE"
    [ "$output" = "0" ]
  done
  # An empty outside set is a row of zeros, not a division by zero.
  snap_with '.outside_stories = []'
  render --strict "${T}/edge.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  run outside_row
  [[ "$output" == *">0 of 0 stories done &middot; 0 open &middot; 0 in progress &middot; 0 delivered</text>"* ]] || return 1
}

# A defensive renderer path (the collector never emits another kind): no @verifies tag.
@test "AB857: a kind in the snapshot that is not one of the six is counted as other and never printed" {
  snap_with '.outside_stories = [{id:1,state:"New",kind:"<img src=x onerror=alert(1)>",changed:null},
                                 {id:2,state:"New",kind:null,changed:null},
                                 {id:3,state:"New",kind:"FIX",changed:null}]'
  render --strict "${T}/edge.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  [ "$(kind_count other)" = "3" ]
  [ "$(kind_count fix)" = "0" ]
  run grep -c 'onerror' "$PAGE"
  [ "$output" = "0" ]
}

# @verifies REQ-856: work outside the Epics is broken down by kind (hostile titles).
@test "REQ-856: hostile titles (markup, quotes, very long, unicode) are never carried or shown; they only decide the kind" {
  local long titles t
  long="$(printf 'x%.0s' $(seq 1 3000))"
  titles=(
    '<script>alert("pwned")</script>'
    'fix: <img src=x onerror=alert(1)> "quoted" & '"'single'"
    'feat(<b>x</b>): bold scope'
    "fix: ${long}"
    "${long}: not a type"
    'docs: café ✓ 日本語 😀 emoji'
    '日本語: unicode type'
    'chore: </td></tr></table><h1>break out</h1>'
  )
  for t in "${titles[@]}"; do
    port create_item "$WIT_STORY" "$t" --field "State=$READY" >/dev/null
  done
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  # Only {id, state, kind, changed, state_changed} per Story: no title, no scope, no text.
  jq -e 'all(.outside_stories[]; (keys | sort) == ["changed", "id", "kind", "state", "state_changed"])' "$SNAP"
  run jq -c '[.outside_stories[].kind] | sort' "$SNAP"
  echo "kinds: $output"
  # The quoted/markup fix, the long fix, the unicode docs, the chore and the
  # feat with a markup scope keep their type (the scope is read, never kept);
  # the script, the long non-type and the unicode type are other.
  [ "$output" = '["chore","docs","feature","fix","fix","other","other","other"]' ] || return 1
  jq -e '[.. | strings | select(test("pwned|onerror|<b>|break out|café|日本語|xxxxxxxx"))] | length == 0' "$SNAP"
  plain_narrative
  render --strict "$SNAP" "${T}/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  run grep -cE 'pwned|onerror|<script|<b>x|break out|café|日本語|xxxxxxxx' "$PAGE"
  [ "$output" = "0" ]
  [ "$(kind_count fix)" = "2" ]
  [ "$(kind_count docs)" = "1" ]
  [ "$(kind_count chore)" = "1" ]
  [ "$(kind_count other)" = "3" ]
  [ "$(kind_count feature)" = "1" ]
  [ "$(kind_count retro)" = "0" ]
}

# @verifies REQ-856: work outside the Epics is broken down by kind (prefix look-alikes).
@test "REQ-856: only the four exact types count; look-alike prefixes are other; leading blanks and the space after the colon are optional, a space before it is not" {
  # `fixes`, `feature`, `bugfix` and `retro` are not fix, feat, chore, docs, so
  # they are other. A colon separated from the type by a space is not the
  # prefix. Space after the colon is optional. A scope over 64 characters is
  # not read as a scope. `retro` is the whole word retro only when a space,
  # punctuation other than a hyphen, or the end follows it: retro-fit is not.
  local scope65 rows title kind s got bad=0
  scope65="$(printf 's%.0s' $(seq 1 65))"
  rows="$(printf '%s\t%s\n' \
    "fixes: plural" other \
    "feature: spelled out" other \
    "features: plural" other \
    "bugfix: not a type" other \
    "retro: type of its own" other \
    "retrospective: type of its own" other \
    "FEAT: shouting" feature \
    "Chore: capitalised" chore \
    "DOCS(Retro): shouting scope" retro \
    "   fix: spaces lead" fix \
    "fix : space before colon" other \
    "fix:no space after colon" fix \
    "fix(a)(b): two scopes" other \
    "fix(): empty scope" fix \
    "fix(${scope65}): scope too long" other \
    "fix: retro-fit the bracket" fix \
    "fix: retro, the follow-ups" retro \
    "fix: retro" retro \
    "fix: retro_fit the bracket" fix \
    "fix: retrospectives are fine" fix \
    "fix:" fix)"
  : >"${T}/kinds.tsv"
  while IFS=$'\t' read -r title kind; do
    s="$(port create_item "$WIT_STORY" "$title" --field "State=$READY")" || return 1
    printf '%s\t%s\t%s\n' "$s" "$kind" "$title" >>"${T}/kinds.tsv"
  done <<<"$rows"
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  while IFS=$'\t' read -r s kind title; do
    got="$(jq -r --argjson s "$s" '.outside_stories[] | select(.id == $s) | .kind' "$SNAP")"
    [ "$got" = "$kind" ] || { echo "MISMATCH: [$title] -> $got (want $kind)"; bad=1; }
  done <"${T}/kinds.tsv"
  [ "$bad" -eq 0 ]
}

# @verifies REQ-856: every figure comes from the board, never from the narrative (strict).
@test "REQ-856: the outside views are the same whatever the narrative; a figure or the retired figure about them is refused" {
  # Two narratives, the fixture's and one with no roadmap, labels or text:
  # the outside row, the shares and the kinds are identical, so no figure in
  # these views comes from the narrative.
  local views_a views_b
  render --strict "$FIX/snapshot.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  views_a="$(outside_row | sed -E 's/y="[0-9]+"//g'; share_values; for k in fix feature chore docs retro other; do kind_count "$k"; done)"
  plain_narrative
  render --strict "$FIX/snapshot.json" "${T}/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  views_b="$(outside_row | sed -E 's/y="[0-9]+"//g'; share_values; for k in fix feature chore docs retro other; do kind_count "$k"; done)"
  echo "a: $views_a"; echo "b: $views_b"
  [ -n "$views_a" ] && [ "$views_a" = "$views_b" ]
  # The retired attention figure for these Stories cannot put a count of them
  # on the page from the narrative's side.
  jq '.attention += [{level: "warn", title: "Outside", text: "Stories with no parent.", figure: "unparented_open_stories"}]' \
    "$FIX/narrative.json" >"${T}/retired.json"
  render --strict "$FIX/snapshot.json" "${T}/retired.json" "$PAGE"
  [ "$status" -eq 65 ]
  jq '.themes[0].summary = "Work outside the Epics took 40% of delivery, 12 Stories in all."
      | .attention[0].text = "3 open Stories sit outside the Epics."' \
    "$FIX/narrative.json" >"${T}/figured.json"
  rm -f "$PAGE"
  render --strict "$FIX/snapshot.json" "${T}/figured.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"figure in narrative themes[0].summary"* ]] || return 1
  [[ "$stderr" == *"figure in narrative attention[0].text"* ]] || return 1
  [ ! -e "$PAGE" ]
  # The page's own figures are not the narrative's: the clean narrative passes.
  render --strict "$FIX/snapshot.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  [[ "$stderr" != *"figure in narrative"* ]] || return 1
}

# --- AB#857 review round 1: scope, dates, unknowns, labels ---------------------

@test "AB857: another component's Epic above one of our Stories: neither its title nor its Stories' deliveries reach the page or the totals" {
  local comp_id e_ours e_far e_old s_ours s_far s_old o1 i
  comp_id="$(port create_item "$WIT_COMPONENT" "widget")"
  printf 'BOARD_PLATFORM=mock\nAZDO_COMPONENT=widget\nAZDO_COMPONENT_ID=%s\n' "$comp_id" >"${R}/board.env"
  e_ours="$(port create_item "$WIT_EPIC" "Our own epic" --field "State=New")"
  e_far="$(port create_item "$WIT_EPIC" "Other team: confidential acquisition work" --field "State=New" --field "${FIELD}=other")"
  e_old="$(port create_item "$WIT_EPIC" "Unstamped other-team plans" --field "State=New" --field "${FIELD}=")"
  s_ours="$(port create_item "$WIT_STORY" "feat: ours on our epic" --field "State=$DEPLOYED" --parent "$e_ours")"
  s_far="$(port create_item "$WIT_STORY" "fix: ours under their epic" --field "State=$DEPLOYED" --parent "$e_far")"
  s_old="$(port create_item "$WIT_STORY" "fix: ours under the unstamped epic" --field "State=$DEPLOYED" --parent "$e_old")"
  for i in 1 2 3; do
    port create_item "$WIT_STORY" "Their delivery $i" --field "State=$DEPLOYED" --field "${FIELD}=other" --parent "$e_far" >/dev/null
  done
  o1="$(port create_item "$WIT_STORY" "docs: ours outside" --field "State=$DEPLOYED")"

  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  # Non-vacuous: their Epic is kept (an ancestor of our Story), its board title
  # is in the snapshot, and three of their delivered Stories sit under it. Its
  # progress counts our one Story there, as its share does (AB#860).
  [ "$(port get_relations "$e_far" | jq '[.[] | select(.type == "Parent")] | length')" -eq 4 ]
  jq -e --argjson e "$e_far" --arg d "$DEPLOYED" \
    '.epics[] | select(.id == $e) | .component_stamped == true and .component_own == false and .stories == {($d): 1}' "$SNAP"
  jq -e --argjson e "$e_old" '.epics[] | select(.id == $e) | .component_stamped == false and .component_own == false' "$SNAP"
  jq -e --argjson e "$e_ours" '.epics[] | select(.id == $e) | .component_own == true' "$SNAP"
  # The delivery facts carry our Stories only.
  run jq -c '[.parented_stories[] | {id, epic, feature}]' "$SNAP"
  [ "$output" = "$(jq -cn --argjson a "$s_ours" --argjson b "$s_far" --argjson c "$s_old" \
    --argjson ea "$e_ours" --argjson eb "$e_far" --argjson ec "$e_old" \
    '[{id: $a, epic: $ea, feature: null}, {id: $b, epic: $eb, feature: null}, {id: $c, epic: $ec, feature: null}] | sort_by(.id)')" ]
  jq -e --argjson o "$o1" '[.outside_stories[].id] == [$o]' "$SNAP"

  plain_narrative
  render --strict "$SNAP" "${T}/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  run share_values
  echo "shares: $output"
  [ "$output" = "$(printf 'epic 1 25\nepic 1 25\nepic 1 25\noutside 1 25')" ]
  # Rows with equal counts: Epics before the outside row, the lowest id first.
  [ "$(grep -o 'id="delivery-share".*' "$PAGE" | sed 's/id="delivery-total".*//' | grep -oE 'class="wi">#[0-9]+' | sed 's/.*#//' | tr '\n' ' ')" \
    = "$(printf '%s\n' "$e_ours" "$e_far" "$e_old" | sort -n | tr '\n' ' ')" ]
  grep -qF 'id="delivery-total">4 Stories delivered in the window in all.</p>' "$PAGE"
  # Their title, and the unstamped Epic's, never reach the page: those rows
  # carry the id alone. Our own Epic's title is shown.
  run grep -c 'confidential\|Their delivery\|Unstamped other-team' "$PAGE"
  [ "$output" = "0" ]
  grep -qF "<span class=\"lbl\"><bdi>Our own epic</bdi> <span class=\"wi\">#${e_ours}</span>" "$PAGE"
  grep -qF "<span class=\"lbl\"><span class=\"muted\">Epic</span> <span class=\"wi\">#${e_far}</span>" "$PAGE"
  grep -qF "<span class=\"lbl\"><span class=\"muted\">Epic</span> <span class=\"wi\">#${e_old}</span>" "$PAGE"
  # A roadmap label the narrative gives their Epic is the label: the agent's
  # words, never the other component's board text.
  jq --argjson e "$e_far" '.roadmap.now = [{epic: $e, label: "Shared platform work", text: "Underway."}]' \
    "${T}/narrative.json" >"${T}/labelled.json"
  render --strict "$SNAP" "${T}/labelled.json" "$PAGE"
  [ "$status" -eq 0 ]
  grep -qF "<span class=\"lbl\"><bdi>Shared platform work</bdi> <span class=\"wi\">#${e_far}</span>" "$PAGE"
  run grep -c 'confidential' "$PAGE"
  [ "$output" = "0" ]
}

@test "AB857: a board title with bidirectional controls cannot reorder the id beside it in the share chart" {
  snap_with '.epics[0].title = "Normal ‮livE⁦x‏"'
  plain_narrative
  render --strict "${T}/edge.json" "${T}/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  grep -qF '<span class="lbl"><bdi>Normal livEx</bdi> <a class="wi"' "$PAGE"
  run python3 -I -c 'import re, sys; t = open(sys.argv[1], encoding="utf-8").read(); print(len(re.findall("[؜‎‏‪-‮⁦-⁩]", t)))' "$PAGE"
  [ "$output" = "0" ]
}

@test "AB857: a delivered Story is placed by the date it entered its state, not by a later edit; a date far ahead is no date" {
  local epic s_old s_new s_fb s_fut recent
  recent="$(jq -rn 'now - 86400 | todate')"
  epic="$(port create_item "$WIT_EPIC" "Make widgets" --field "State=New")"
  s_old="$(port create_item "$WIT_STORY" "Delivered long ago, edited today" --field "State=$DEPLOYED" --parent "$epic")"
  s_new="$(port create_item "$WIT_STORY" "Delivered yesterday" --field "State=$DEPLOYED" --parent "$epic")"
  s_fb="$(port create_item "$WIT_STORY" "fix: no state date on the board" --field "State=$DEPLOYED")"
  s_fut="$(port create_item "$WIT_STORY" "fix: dated far ahead" --field "State=$DEPLOYED")"
  jq --arg o "$s_old" --arg n "$s_new" --arg f "$s_fut" --arg r "$recent" \
    '.items[$o].state_changed = "2026-01-01T00:00:00Z" | .items[$n].state_changed = $r
     | .items[$f].changed = "2099-01-01T00:00:00Z"' "$MOCK_BOARD_STATE" >"${T}/board.json"
  mv "${T}/board.json" "$MOCK_BOARD_STATE"
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  # Non-vacuous: the old one's last change is inside the window.
  jq -e --argjson o "$s_old" '.parented_stories[] | select(.id == $o)
    | .state_changed == "2026-01-01T00:00:00Z" and (.changed | fromdateiso8601) > (now - 7 * 86400)' "$SNAP"
  jq -e --argjson f "$s_fut" '.outside_stories[] | select(.id == $f) | .changed == null' "$SNAP"
  plain_narrative
  render --strict "$SNAP" "${T}/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  run share_values
  echo "shares: $output"
  [ "$output" = "$(printf 'epic 1 50\noutside 1 50')" ]
  grep -qF 'id="delivery-basis">1 Story in the window is placed by the date it last changed instead' "$PAGE"
  grep -qF 'id="delivery-undated">1 delivered Story carries no usable date on the board' "$PAGE"
}

@test "AB857: a hand-edited date more than a day after generation is no date; one within a day counts" {
  # generated_at 2026-10-22T12:00:00Z: a date up to 2026-10-23T12:00:00Z is usable.
  snap_with '.parented_stories = [{id:1,state:"Deployed",changed:"2027-01-01T00:00:00Z",epic:10,feature:null},
                                  {id:2,state:"Deployed",changed:"2026-10-22T18:00:00Z",epic:10,feature:null},
                                  {id:3,state:"Deployed",changed:$w,state_changed:"2030-01-01T00:00:00Z",epic:10,feature:null}]
             | .outside_stories = [{id:4,state:"Released",kind:"fix",changed:"2026-10-23T12:00:01Z"}]'
  render --strict "${T}/edge.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  run share_values
  echo "shares: $output"
  [ "$output" = "$(printf 'epic 2 100\noutside 0 0')" ]
  grep -qF 'id="delivery-total">2 Stories delivered in the window in all.' "$PAGE"
  grep -qF 'id="delivery-undated">2 delivered Stories carry no usable date on the board' "$PAGE"
}

@test "AB857: a board whose projection reads no dates says the window cannot be computed, never a zero" {
  snap_with '.board.platform = "github" | .board.delivery_dates = false
             | .parented_stories |= map(.changed = null | del(.state_changed))
             | .outside_stories |= map(.changed = null | del(.state_changed))'
  render --strict "${T}/edge.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  run share_values
  [ -z "$output" ]
  grep -qF 'id="delivery-total">Where delivery went in the window cannot be computed: the board (github) gives no date for its delivered Stories' "$PAGE"
  run grep -c 'No Story of this project was delivered\|delivery-undated\|delivery-share' "$PAGE"
  [ "$output" = "0" ]
  # With no delivered Story at all it still cannot say "none in the window".
  snap_with '.board.platform = "github" | .board.delivery_dates = false
             | .parented_stories |= map(.state = "New") | .outside_stories |= map(.state = "New")'
  render --strict "${T}/edge.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  grep -qF 'id="delivery-total">Where delivery went in the window cannot be computed: the board (github) gives no date for its Stories.</p>' "$PAGE"
}

@test "AB857: a share that points at an Epic or Feature the snapshot does not list is refused, never an untitled row" {
  local filter
  for filter in \
    '.parented_stories += [{id:90,state:"Deployed",changed:$w,epic:999,feature:null}]' \
    '.parented_stories += [{id:90,state:"Deployed",changed:$w,epic:null,feature:999}]' \
    '.parented_stories += [{id:90,state:"Deployed",changed:$w,epic:null,feature:11}]' \
    '.parented_stories += [{id:90,state:"Deployed",changed:$w,epic:null,feature:null}]'; do
    snap_with "$filter"
    rm -f "$PAGE"
    render --strict "${T}/edge.json" "$FIX/narrative.json" "$PAGE"
    echo "$filter -> $status: $stderr"
    [ "$status" -eq 65 ]
    [[ "$stderr" == *"does not have the expected shape"*"parented Story 90"* ]] || return 1
    [ ! -e "$PAGE" ]
  done
}

@test "AB857: the window and totals read in the singular for one; an absurd window is refused without a traceback" {
  snap_with '.forge.merged_window_days = 7 | .outside_stories = []
             | .parented_stories = [{id:1,state:"Deployed",changed:"2026-10-21T00:00:00Z",epic:10,feature:null}]'
  render --strict "${T}/edge.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  grep -qF "This project's Stories delivered (<bdi>Deployed</bdi> or <bdi>Released</bdi>) in the last week," "$PAGE"
  grep -qF 'id="delivery-total">1 Story delivered in the window in all.</p>' "$PAGE"
  local days want
  for days in "1:day" "14:2 weeks" "10:10 days"; do
    snap_with ".forge.merged_window_days = ${days%%:*}"
    render --strict "${T}/edge.json" "$FIX/narrative.json" "$PAGE"
    [ "$status" -eq 0 ]
    want="in the last ${days#*:},"
    grep -qF "$want" "$PAGE"
  done
  for days in 100000000000 0 '"42"' 3651; do
    snap_with ".forge.merged_window_days = ${days}"
    rm -f "$PAGE"
    render --strict "${T}/edge.json" "$FIX/narrative.json" "$PAGE"
    echo "$days -> $status: $stderr"
    [ "$status" -eq 65 ]
    [[ "$stderr" == *"does not have the expected shape"* && "$stderr" != *"Traceback"* ]] || return 1
    [ ! -e "$PAGE" ]
  done
}

# --- AB#857 review round 2: tie-break, partition, states, labels, wording ------

@test "AB857: a Story under several Epics and Features delivers into one: an Epic before a Feature with no Epic, the lowest id first" {
  local lf1 lf2 e1 e2 s_ee s_fe s_ff
  # The Features are created first, so they hold the lowest ids: "the lowest id
  # first" alone would pick a Feature over an Epic.
  lf1="$(port create_item "$WIT_FEATURE" "Loose one" --field "State=New")"
  lf2="$(port create_item "$WIT_FEATURE" "Loose two" --field "State=New")"
  e1="$(port create_item "$WIT_EPIC" "First epic" --field "State=New")"
  e2="$(port create_item "$WIT_EPIC" "Second epic" --field "State=New")"
  # Each Story's first parent is the one the rule must not pick; the later link is the one it must.
  s_ee="$(port create_item "$WIT_STORY" "under two epics" --field "State=$DEPLOYED" --parent "$e2")"
  port link_items "$e1" "$s_ee" Parent >/dev/null
  s_fe="$(port create_item "$WIT_STORY" "under a loose feature and an epic" --field "State=$DEPLOYED" --parent "$lf1")"
  port link_items "$e2" "$s_fe" Parent >/dev/null
  s_ff="$(port create_item "$WIT_STORY" "under two loose features" --field "State=$DEPLOYED" --parent "$lf2")"
  port link_items "$lf1" "$s_ff" Parent >/dev/null

  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  run jq -c '[.parented_stories[] | {id, epic, feature}]' "$SNAP"
  echo "parented: $output"
  [ "$output" = "$(jq -cn --argjson a "$s_ee" --argjson b "$s_fe" --argjson c "$s_ff" \
    --argjson e1 "$e1" --argjson e2 "$e2" --argjson f1 "$lf1" \
    '[{id: $a, epic: $e1, feature: null}, {id: $b, epic: $e2, feature: null}, {id: $c, epic: null, feature: $f1}] | sort_by(.id)')" ]
  jq -e '.outside_stories == []' "$SNAP"
  # Each Story is counted once: the shares add up to the three delivered.
  plain_narrative
  render --strict "$SNAP" "${T}/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  run share_values
  echo "shares: $output"
  [ "$(awk '{ s += $2 } END { print s }' <<<"$output")" -eq 3 ]
  grep -qF 'id="delivery-total">3 Stories delivered in the window in all.</p>' "$PAGE"
}

@test "AB857: an unstamped Story whose only parent is another component's Feature is left to it and counted; one with no parent stays outside" {
  local comp_id f_far s_left e_ours s_ours s_loose
  comp_id="$(port create_item "$WIT_COMPONENT" "widget")"
  printf 'BOARD_PLATFORM=mock\nAZDO_COMPONENT=widget\nAZDO_COMPONENT_ID=%s\n' "$comp_id" >"${R}/board.env"
  f_far="$(port create_item "$WIT_FEATURE" "Their feature" --field "State=New" --field "${FIELD}=other")"
  s_left="$(port create_item "$WIT_STORY" "fix: unstamped, under their feature" --field "State=$DEPLOYED" --field "${FIELD}=" --parent "$f_far")"
  port create_item "$WIT_STORY" "Their story" --field "State=$DEPLOYED" --field "${FIELD}=other" --parent "$f_far" >/dev/null
  e_ours="$(port create_item "$WIT_EPIC" "Our epic" --field "State=New")"
  s_ours="$(port create_item "$WIT_STORY" "feat: ours on our epic" --field "State=$DEPLOYED" --parent "$e_ours")"
  s_loose="$(port create_item "$WIT_STORY" "chore: unstamped, no parent" --field "State=$DEPLOYED" --field "${FIELD}=")"

  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  # Non-vacuous: their Feature is not on the page, and the left Story is unstamped.
  jq -e --argjson f "$f_far" '[.epics[].features[].id, .features_without_epic[].id] | any(. == $f) | not' "$SNAP"
  run port get_item "$s_left"
  jq -e --arg f "$FIELD" '.fields[$f] == ""' <<<"$output"
  # Every Story that is not another component's is in exactly one place: the
  # outside list, the parented list, or the count left to the other component.
  jq -e --argjson s "$s_loose" '[.outside_stories[].id] == [$s]' "$SNAP"
  jq -e --argjson s "$s_ours" '[.parented_stories[].id] == [$s]' "$SNAP"
  jq -e '.left_to_other_component == 1' "$SNAP"
  jq -e --arg d "$DEPLOYED" '.unparented_stories == {($d): 1}' "$SNAP"
  # A count only: the left Story's id is nowhere in the snapshot's Story facts.
  jq -e --argjson s "$s_left" '[.outside_stories[], .parented_stories[] | .id] | any(. == $s) | not' "$SNAP"
  plain_narrative
  render --strict "$SNAP" "${T}/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  run share_values
  echo "shares: $output"
  [ "$output" = "$(printf 'epic 1 50\noutside 1 50')" ]
  grep -qF 'id="delivery-total">2 Stories delivered in the window in all.</p>' "$PAGE"
  [ "$(kind_count fix)" = "0" ]
  [ "$(kind_count chore)" = "1" ]
  # Disclosed, neutral, a count: never a warning, an id or a title.
  grep -qF "<p class=\"small muted\" id=\"left-other-note\">1 Story carries no component on the board and sits only under another component's Epics or Features; it is left to that component, not counted in the work outside the Epics, its kinds or where delivery went.</p>" "$PAGE"
  run grep -c 'Their\|unstamped, under' "$PAGE"
  [ "$output" = "0" ]
  run grep -c "class=\"wi\">#${s_left}<" "$PAGE"
  [ "$output" = "0" ]
}

@test "AB857: on Azure DevOps an unstamped Story (field absent, empty or blank) under only another component's items is left to it; a kept parent keeps it ours" {
  azdo_stub
  local recent
  recent="$(jq -rn 'now - 86400 | todate')"
  # 20/30: their Epic and Feature. 21 (no field), 22 ("  ") under the Epic and
  # 31 ("") under the Feature are left to them; 23 and 32 are theirs. 33 is
  # unstamped under their Feature AND our Epic 10: a kept parent, so ours. 40
  # has no field and no parent: outside the Epics. 12 is ours under our Epic.
  # 60 is their Feature kept as the ancestor of our Story 61, so the unstamped
  # Story 62 beside it has a kept parent and stays ours.
  jq -n --arg e "$WIT_EPIC" --arg f "$WIT_FEATURE" --arg s "$WIT_STORY" --arg d "$DEPLOYED" --arg r "$recent" '{items: {
    "10": {type: $e, title: "Ours", state: "Active", changed: $r, component: "widget", children: [12, 33]},
    "12": {type: $s, title: "feat: ours", state: $d, changed: $r, state_changed: $r, component: "widget"},
    "20": {type: $e, title: "Their epic", state: "Active", changed: $r, component: "other", children: [21, 22, 23]},
    "21": {type: $s, title: "fix: left absent", state: $d, changed: $r, state_changed: $r},
    "22": {type: $s, title: "fix: left blank", state: $d, changed: $r, state_changed: $r, component: "  "},
    "23": {type: $s, title: "fix: theirs", state: $d, changed: $r, state_changed: $r, component: "other"},
    "30": {type: $f, title: "Their feature", state: "Active", changed: $r, component: "other", children: [31, 32, 33]},
    "31": {type: $s, title: "fix: left empty", state: $d, changed: $r, state_changed: $r, component: ""},
    "32": {type: $s, title: "fix: theirs too", state: $d, changed: $r, state_changed: $r, component: "other"},
    "33": {type: $s, title: "chore: shared", state: $d, changed: $r, state_changed: $r, component: ""},
    "40": {type: $s, title: "docs: loose", state: $d, changed: $r, state_changed: $r},
    "60": {type: $f, title: "Their kept feature", state: "Active", changed: $r, component: "other", children: [61, 62]},
    "61": {type: $s, title: "feat: ours there", state: "New", changed: $r, component: "widget"},
    "62": {type: $s, title: "fix: unstamped beside ours", state: $d, changed: $r, state_changed: $r, component: null}}}' >"$AZDO_STUB_BOARD"

  PATH="${T}/azbin:$PATH" collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  # Non-vacuous: the board answers 21 and 40 with no component field at all,
  # 22 with a blank one and 31 with an empty one.
  local id
  for id in 21 22 31 40; do
    "${T}/azbin/curl" -o "${T}/item-${id}.json" "https://dev.azure.com/o/p/_apis/wit/workitems/${id}?x" >/dev/null
  done
  jq -e '.fields | has("Custom.targetComponentID") | not' "${T}/item-21.json"
  jq -e '.fields | has("Custom.targetComponentID") | not' "${T}/item-40.json"
  jq -e '.fields["Custom.targetComponentID"] == "  "' "${T}/item-22.json"
  jq -e '.fields["Custom.targetComponentID"] == ""' "${T}/item-31.json"
  run jq -c '[.outside_stories[].id]' "$SNAP"
  echo "outside: $output"
  [ "$output" = "[40]" ]
  run jq -c '[.parented_stories[] | {id, epic, feature}]' "$SNAP"
  echo "parented: $output"
  [ "$output" = '[{"id":12,"epic":10,"feature":null},{"id":33,"epic":10,"feature":null},{"id":61,"epic":null,"feature":60},{"id":62,"epic":null,"feature":60}]' ]
  jq -e '.left_to_other_component == 3' "$SNAP"
  jq -e --arg d "$DEPLOYED" '.unparented_stories == {($d): 1}' "$SNAP"
  plain_narrative
  render --strict "$SNAP" "${T}/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  run share_values
  echo "shares: $output"
  [ "$output" = "$(printf 'epic 2 50\nfeature 1 25\noutside 1 25')" ]
  grep -qF 'id="delivery-total">4 Stories delivered in the window in all.</p>' "$PAGE"
  [ "$(kind_count fix)" = "0" ]
  [ "$(kind_count docs)" = "1" ]
  grep -qF "<p class=\"small muted\" id=\"left-other-note\">3 Stories carry no component on the board and sit only under another component's Epics or Features; they are left to that component, not counted in the work outside the Epics, its kinds or where delivery went.</p>" "$PAGE"
  run grep -c 'left absent\|left blank\|left empty\|Their' "$PAGE"
  [ "$output" = "0" ]
}

@test "AB857: a Story fact that is not an object is refused, never dropped from the counts" {
  local filter
  for filter in '.outside_stories += [7]' '.parented_stories += ["x"]' '.parented_stories = {}'; do
    snap_with "$filter"
    rm -f "$PAGE"
    render --strict "${T}/edge.json" "$FIX/narrative.json" "$PAGE"
    echo "$filter -> $status: $stderr"
    [ "$status" -eq 65 ]
    [[ "$stderr" == *"does not have the expected shape"* && "$stderr" != *"Traceback"* ]] || return 1
    [ ! -e "$PAGE" ]
  done
}

@test "AB857: a Story closed without delivery (Removed), or in a state the profile does not name, is not open work: counted apart and left out of the bar" {
  snap_with '.outside_stories = [{id:1,state:"New",kind:"fix",changed:null},
                                 {id:2,state:"InDevelopment",kind:"fix",changed:null},
                                 {id:3,state:"Deployed",kind:"fix",changed:$w},
                                 {id:4,state:"Parked",kind:"fix",changed:null},
                                 {id:6,state:"Removed",kind:"fix",changed:null},
                                 {id:5,state:"(no state)",kind:"other",changed:null}]'
  render --strict "${T}/edge.json" "$FIX/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  run outside_row
  echo "row: $output"
  [[ "$output" == *">1 of 3 stories done &middot; 1 open &middot; 1 in progress &middot; 1 delivered &middot; 1 closed without delivery &middot; 2 in a state the process profile does not name (not counted)</text>"* ]] || return 1
  # The bar is done over the three Stories whose state the profile names.
  [[ "$output" == *'width="319" height="7" rx="3.5" fill="var(--ok)"'* ]] || return 1
  # The kind table still counts every Story, whatever its state.
  [ "$(kind_count fix)" = "5" ]
  [ "$(kind_count other)" = "1" ]
}

@test "AB857: a profile state read as the text null names no state: never delivered, in progress or shown in a heading" {
  local released o1 o2
  released="$(jq -r '.states.storyReleased' "$PROFILE")"
  # No storyActive list, so the in-progress state is storyInProgress alone.
  jq '.states.storyInProgress = "null" | .states.storyDeployed = "null" | del(.states.storyActive)' "$PROFILE" >"${T}/profile.json"
  export BOARD_PROFILE="${T}/profile.json"
  o1="$(port create_item "$WIT_STORY" "fix: shipped" --field "State=$released")"
  o2="$(port create_item "$WIT_STORY" "fix: waiting" --field "State=$READY")"
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  jq -e --arg r "$released" --arg n "$READY" \
    '.delivered_states == [$r] and .in_progress_states == [] and .open_states == [$n]
     and .closed_states == ["Closed", "Done", "Removed"] and all(.done_states[]; . != "null")' "$SNAP"
  jq -e --argjson a "$o1" --argjson b "$o2" '[.outside_stories[].id] == ([$a, $b] | sort)' "$SNAP"
  plain_narrative
  render --strict "$SNAP" "${T}/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  grep -qF "Stories delivered (<bdi>${released}</bdi>) in the last" "$PAGE"
  run outside_row
  [[ "$output" == *">1 of 2 stories done &middot; 1 open &middot; 0 in progress &middot; 1 delivered</text>"* ]] || return 1
  run grep -c 'null' "$PAGE"
  [ "$output" = "0" ]
  # A hand-edited snapshot is read the same way: no blank, null or non-text state.
  snap_with '.delivered_states = ["null", "Released", "", " ", 7] | .in_progress_states = ["null"]'
  render --strict "${T}/edge.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  grep -qF 'Stories delivered (<bdi>Released</bdi>) in the last' "$PAGE"
  run outside_row
  [[ "$output" == *"&middot; 0 in progress &middot;"* ]] || return 1
}

@test "AB857: a share label with no text (empty, blank or only bidirectional controls) is no label; the first roadmap label with text wins" {
  # A first roadmap entry for Epic 10 with an empty label, a later one with a
  # real label: the real one labels the share row.
  jq '.roadmap.shipped = [{epic: 10, label: "", text: "Earlier."}]
      | .roadmap.now = [{epic: 10, label: "Auth rework", text: "Underway."}]' "$FIX/narrative.json" >"${T}/first.json"
  render --strict "$FIX/snapshot.json" "${T}/first.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  grep -qF '<span class="lbl"><bdi>Auth rework</bdi> <a class="wi" href="https://boards.example.test/acme/_workitems/edit/10">AB#10</a>' "$PAGE"
  # A blank roadmap label falls back to the board title.
  jq '.roadmap.shipped = [] | .roadmap.now = [{epic: 10, label: "   ", text: "Underway."}]' "$FIX/narrative.json" >"${T}/blank.json"
  render --strict "$FIX/snapshot.json" "${T}/blank.json" "$PAGE"
  [ "$status" -eq 0 ]
  grep -qF '<span class="lbl"><bdi>Active epic</bdi> <a class="wi"' "$PAGE"
  # Only bidirectional controls and blanks, in the roadmap label and in the
  # board title: the id alone, with the word Epic, never an empty <bdi>.
  jq '.roadmap.shipped = [] | .roadmap.now = [{epic: 10, label: "‮⁦ ", text: "Underway."}]' \
    "$FIX/narrative.json" >"${T}/bidi.json"
  snap_with '.epics[0].title = "‏ ‮"'
  render --strict "${T}/edge.json" "${T}/bidi.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  grep -qF '<span class="lbl"><span class="muted">Epic</span> <a class="wi" href="https://boards.example.test/acme/_workitems/edit/10">AB#10</a>' "$PAGE"
  run grep -cE '<bdi> *</bdi>' "$PAGE"
  [ "$output" = "0" ]
}

@test "AB857: the page says a Story is dated by its latest state change, so a move between delivered states dates it again" {
  render --strict "$FIX/snapshot.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  grep -qF 'A Story is placed in the window by the date it entered its current state on the board. That is its latest state change, not its first delivery: a Story that moved from one delivered state to another in the window counts in it even when it was first delivered earlier.</p>' "$PAGE"
  # With one delivered state there is no such move, and the page does not say it.
  snap_with '.delivered_states = ["Deployed"]'
  render --strict "${T}/edge.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  run grep -c 'latest state change' "$PAGE"
  [ "$output" = "0" ]
}

# --- AB#857 review round 3: one-step inheritance, share labels -----------------

@test "AB857: the count left to another component is a neutral note, a count only; a value that is not a count is refused" {
  local v base
  render --strict "$FIX/snapshot.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  run share_values
  base="$output"
  [ -n "$base" ]
  for v in 0 null; do
    snap_with ".left_to_other_component = ${v}"
    render --strict "${T}/edge.json" "$FIX/narrative.json" "$PAGE"
    [ "$status" -eq 0 ]
    run grep -c 'left-other-note' "$PAGE"
    [ "$output" = "0" ]
  done
  snap_with 'del(.left_to_other_component)'
  render --strict "${T}/edge.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  run grep -c 'left-other-note' "$PAGE"
  [ "$output" = "0" ]
  snap_with '.left_to_other_component = 1'
  render --strict "${T}/edge.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  grep -qF "id=\"left-other-note\">1 Story carries no component on the board and sits only under another component's Epics or Features; it is left to that component," "$PAGE"
  snap_with '.left_to_other_component = 2'
  render --strict "${T}/edge.json" "$FIX/narrative.json" "$PAGE"
  [ "$status" -eq 0 ]
  grep -qF "<p class=\"small muted\" id=\"left-other-note\">2 Stories carry no component on the board and sit only under another component's Epics or Features; they are left to that component," "$PAGE"
  # The note changes no other figure: the shares and the outside row are the fixture's.
  run share_values
  [ "$output" = "$base" ]
  for v in '"x"' -1 true 1.5 '[1]'; do
    snap_with ".left_to_other_component = ${v}"
    rm -f "$PAGE"
    render --strict "${T}/edge.json" "$FIX/narrative.json" "$PAGE"
    echo "$v -> $status: $stderr"
    [ "$status" -eq 65 ]
    [[ "$stderr" == *"left_to_other_component"*"is not a count"* && "$stderr" != *"Traceback"* ]] || return 1
    [ ! -e "$PAGE" ]
  done
}

@test "AB857: a long share label is cut in its name only; the id and the (Feature, no Epic here) tag are outside the ellipsis" {
  snap_with '.epics[0].title = ("A" * 80) | .features_without_epic[0].title = ("B" * 80)
             | .parented_stories += [{id:90,state:"Deployed",changed:$w,epic:null,feature:30}]'
  plain_narrative
  render --strict "${T}/edge.json" "${T}/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  local a60 b60
  a60="$(printf 'A%.0s' $(seq 60))"; b60="$(printf 'B%.0s' $(seq 60))"
  # The id, and the tag, are direct children of the label, after the name's <bdi>.
  grep -qF "data-share=\"epic\"><span class=\"lbl\"><bdi>${a60}</bdi> <a class=\"wi\" href=\"https://boards.example.test/acme/_workitems/edit/10\">AB#10</a></span>" "$PAGE"
  grep -qF "data-share=\"feature\"><span class=\"lbl\"><bdi>${b60}</bdi> <span class=\"muted small\">(Feature, no Epic here)</span> <a class=\"wi\" href=\"https://boards.example.test/acme/_workitems/edit/30\">AB#30</a></span>" "$PAGE"
  # Only the name is cut: the one ellipsis rule is on the label's <bdi>; the
  # label itself hides no overflow, and every other child never shrinks.
  run grep -c 'text-overflow:ellipsis' "$PAGE"
  [ "$output" = "1" ]
  grep -qE '^\.share \.lbl > bdi \{ flex:0 1 auto; min-width:0; overflow:hidden; text-overflow:ellipsis; \}$' "$PAGE"
  grep -qE '^\.share \.lbl \{ min-width:0; display:flex; align-items:baseline; gap:\.35em; white-space:nowrap; \}$' "$PAGE"
  grep -qE '^\.share \.lbl > \* \{ flex:none; \}$' "$PAGE"
}

# --- every Story outside the Epics lands in exactly one count (AB#860) -----------
#
# Which Story states a reader takes as what, from the boards themselves:
#   open         the profile's Ready state, and the inherited New state;
#   in progress  the profile's InProgress state, the inherited Active state and
#                an Agile board's Resolved (built, not yet verified: neither
#                delivered nor closed, scripts/board_audit_report.py);
#   delivered    the profile's Deployed and Released states.
# Any other state is shown in some count of the row, once.

# row_parts — the counts of the outside row on $PAGE, one "<n> <label>" per
# line (everything after the row's "<done> of <total> stories done").
row_parts() {
  outside_row | sed -n 's/.*>[0-9]* of [0-9]* stories done &middot; \([^<]*\)<\/text>.*/\1/p' \
    | awk -F' &middot; ' '{ for (i = 1; i <= NF; i++) print $i }'
}

# row_count <label> — the number the row shows for exactly that label.
row_count() { row_parts | sed -n "s/^\([0-9][0-9]*\) $1\$/\1/p"; }

# row_sum — every count the row shows, added up.
row_sum() { row_parts | awk '{ s += $1 } END { print s + 0 }'; }

# add_board_states <state...> — states the board has beyond the profile's, as a
# process inheriting from User Story keeps them. The board must exist already.
add_board_states() {
  local s
  for s in "$@"; do
    jq --arg s "$s" '.board.states += [$s]' "$MOCK_BOARD_STATE" >"${T}/board.tmp" && mv "${T}/board.tmp" "$MOCK_BOARD_STATE"
  done
}

# parentless <state...> — one Story with no parent per state.
parentless() {
  local s
  for s in "$@"; do
    port create_item "$WIT_STORY" "fix: a Story in ${s:-no state}" --field "State=$s" >/dev/null || return 1
  done
}

# outside_page <stories> — collect and render; the snapshot holds that many
# parentless Stories, and the page has an outside row.
outside_page() {
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ] || return 1
  jq -e --argjson n "$1" '([.unparented_stories[]] | add) == $n and (.outside_stories | length) == $n' "$SNAP" || return 1
  plain_narrative
  render --strict "$SNAP" "${T}/narrative.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ] || return 1
  echo "row: $(outside_row)"
}

# @verifies REQ-856
@test "REQ-856: Work outside the Epics appears beside the roadmap - an Active Story on an Azure DevOps process is in progress" {
  port create_item "$WIT_EPIC" "Make widgets" --field "State=New" >/dev/null
  add_board_states Active Closed Removed
  parentless "$READY" "$(jq -r '.states.storyInProgress' "$PROFILE")" Active \
    "$DEPLOYED" "$(jq -r '.states.storyReleased' "$PROFILE")" Closed Removed
  outside_page 7
  # Removed and Closed are neither open, in progress nor delivered.
  [ "$(row_count 'open')" = "1" ]
  [ "$(row_count 'in progress')" = "2" ]
  [ "$(row_count 'delivered')" = "2" ]
  [ "$(row_sum)" -eq 7 ]
}

# @verifies REQ-856
@test "REQ-856: Work outside the Epics appears beside the roadmap - an Active Story on a GitHub board is in progress" {
  # Active is an option of the GitHub board's one Delivery State field.
  gh_board_stub
  jq -n '{items: ([["New"], ["InDevelopment"], ["Active"], ["Deployed"], ["Released"]] | to_entries
    | map({key: (.key + 20 | tostring), value: {type: "Story", title: "fix: outside", state: .value[0]}}) | from_entries)}' \
    >"$GH_STUB_BOARD"
  PATH="${T}/ghbin:$PATH" outside_page 5
  jq -e '.board.platform == "github"' "$SNAP"
  [ "$(row_count 'open')" = "1" ]
  [ "$(row_count 'in progress')" = "2" ]
  [ "$(row_count 'delivered')" = "2" ]
  [ "$(row_sum)" -eq 5 ]
  [[ "$(outside_row)" == *">2 of 5 stories done &middot; "* ]] || return 1
}

# @verifies REQ-856
@test "REQ-856: Work outside the Epics appears beside the roadmap - a customised profile keeps New open and Active in progress beside its own states" {
  # Its own names for Ready and InProgress; New and Active stay on the board.
  jq '.states.storyReady = "Ready" | .states.storyInProgress = "In Development"' "$PROFILE" >"${T}/profile.json"
  export BOARD_PROFILE="${T}/profile.json"
  port create_item "$WIT_EPIC" "Make widgets" --field "State=Ready" >/dev/null
  add_board_states New Active
  parentless New Ready "In Development" Active "$(jq -r '.states.storyReleased' "$PROFILE")"
  outside_page 5
  [ "$(row_count 'open')" = "2" ]
  [ "$(row_count 'in progress')" = "2" ]
  [ "$(row_count 'delivered')" = "1" ]
  [ "$(row_sum)" -eq 5 ]
}

# @verifies REQ-856
@test "REQ-856: Work outside the Epics appears beside the roadmap - a Resolved Story is in progress, not closed without delivery" {
  port create_item "$WIT_EPIC" "Make widgets" --field "State=New" >/dev/null
  add_board_states Resolved
  parentless "$READY" Resolved "$DEPLOYED"
  outside_page 3
  [ "$(row_count 'open')" = "1" ]
  [ "$(row_count 'in progress')" = "1" ]
  [ "$(row_count 'delivered')" = "1" ]
  [ -z "$(row_count 'closed without delivery')" ]
  [ "$(row_sum)" -eq 3 ]
}

# @verifies REQ-856
@test "REQ-856: Work outside the Epics appears beside the roadmap - every Story is in exactly one count, whatever its state" {
  # A requirement state on a Story, a state the board added, and no state.
  port create_item "$WIT_EPIC" "Make widgets" --field "State=New" >/dev/null
  add_board_states Active Resolved Closed Removed Parked
  parentless "$READY" "$(jq -r '.states.storyInProgress' "$PROFILE")" Active Resolved \
    "$DEPLOYED" "$(jq -r '.states.storyReleased' "$PROFILE")" Closed Removed Parked \
    "$(jq -r '.states.requirementReview' "$PROFILE")" ""
  outside_page 11
  [ "$(row_sum)" -eq 11 ]
  [ "$(row_count 'delivered')" = "2" ]
}

# --- the roadmap bars, the shares and the row agree (AB#860) --------------------

# roadmap_of <epic-id> [<feature-id>] — a figure-free narrative whose roadmap names them.
roadmap_of() {
  plain_narrative
  jq --argjson e "$1" --argjson f "${2:-null}" '.roadmap.now = [{epic: $e, label: "The epic", text: "Underway."}]
    | if $f == null then . else .roadmap.next = [{feature: $f, label: "The feature", text: "Planned."}] end' \
    "${T}/narrative.json" >"${T}/roadmap.json"
}

@test "AB860: a removed Story leaves the Epic and Feature bars and is noted; a Resolved Story is not done, a Resolved Epic is" {
  local epic feat gone
  port create_item "$WIT_EPIC" "Seed" --field "State=New" >/dev/null
  add_board_states Active Resolved Closed Removed Parked
  epic="$(port create_item "$WIT_EPIC" "Make widgets" --field "State=Resolved")"
  feat="$(port create_item "$WIT_FEATURE" "Widget core" --field "State=New" --parent "$epic")"
  gone="$(port create_item "$WIT_FEATURE" "Cut feature" --field "State=New")"
  port create_item "$WIT_STORY" "on the epic, removed" --field "State=Removed" --parent "$epic" >/dev/null
  port create_item "$WIT_STORY" "on the epic, resolved" --field "State=Resolved" --parent "$epic" >/dev/null
  port create_item "$WIT_STORY" "delivered" --field "State=$DEPLOYED" --parent "$feat" >/dev/null
  port create_item "$WIT_STORY" "closed" --field "State=Closed" --parent "$feat" >/dev/null
  # A state the profile does not name is not known to be finished: it stays in the bar.
  port create_item "$WIT_STORY" "parked" --field "State=Parked" --parent "$feat" >/dev/null
  port create_item "$WIT_STORY" "cut" --field "State=Removed" --parent "$gone" >/dev/null
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  jq -e '.closed_states == ["Closed", "Done", "Removed"] and .undelivered_states == ["Removed"] and (.done_states | index("Resolved") != null)' "$SNAP"
  roadmap_of "$epic" "$gone"
  render --strict "$SNAP" "${T}/roadmap.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  grep -oE '[^>]*(stories done|undelivered)[^<]*' "$PAGE"
  grep -qF ">1 of 3 stories done &middot; #${epic}<" "$PAGE"
  grep -qF ">every story closed undelivered &middot; #${gone}<" "$PAGE"
  # Two were removed; of the Closed one the profile does not say it was undelivered.
  grep -qF "id=\"closed-note\">3 of this project's Stories under the Epics and Features were closed (2 of them without delivery), and are not counted in their progress.</p>" "$PAGE"
  # The Epic's own state still reads done_states: Resolved is finished.
  grep -qF 'active roadmap Epics (1 closed)' "$PAGE"
  # A Feature's own bar follows the same rule.
  roadmap_of "$epic" "$feat"
  render --strict "$SNAP" "${T}/roadmap.json" "$PAGE"
  [ "$status" -eq 0 ]
  grep -qF ">1 of 2 stories done &middot; #${feat}<" "$PAGE"
}

@test "AB860: an Epic's bar and its delivery share count the same Stories; another component's Story is in neither" {
  local comp_id epic feat
  comp_id="$(port create_item "$WIT_COMPONENT" "widget")"
  printf 'BOARD_PLATFORM=mock\nAZDO_COMPONENT=widget\nAZDO_COMPONENT_ID=%s\n' "$comp_id" >"${R}/board.env"
  epic="$(port create_item "$WIT_EPIC" "Shared epic" --field "State=New")"
  feat="$(port create_item "$WIT_FEATURE" "Shared feature" --field "State=New" --parent "$epic")"
  port create_item "$WIT_STORY" "ours" --field "State=$DEPLOYED" --parent "$epic" >/dev/null
  port create_item "$WIT_STORY" "unstamped" --field "State=$DEPLOYED" --field "${FIELD}=" --parent "$feat" >/dev/null
  port create_item "$WIT_STORY" "ours, open" --field "State=$READY" --parent "$feat" >/dev/null
  port create_item "$WIT_STORY" "theirs, delivered" --field "State=$DEPLOYED" --field "${FIELD}=other" --parent "$epic" >/dev/null
  port create_item "$WIT_STORY" "theirs, delivered too" --field "State=$DEPLOYED" --field "${FIELD}=other" --parent "$feat" >/dev/null
  port create_item "$WIT_STORY" "theirs, open" --field "State=$READY" --field "${FIELD}=other" --parent "$feat" >/dev/null
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  # The same Stories, state by state, in both facts.
  jq -e '(.parented_stories | length) == 3
         and ([.epics[] | (.stories, .features[].stories) | to_entries[]] | group_by(.key) | map({key: .[0].key, value: (map(.value) | add)}) | from_entries)
             == (.parented_stories | group_by(.state) | map({key: .[0].state, value: length}) | from_entries)' "$SNAP"
  roadmap_of "$epic"
  render --strict "$SNAP" "${T}/roadmap.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  grep -qF ">2 of 3 stories done, +3 other &middot; #${epic}<" "$PAGE"
  run share_values
  [ "$output" = "$(printf 'epic 2 100\noutside 0 0')" ]
  # Nothing here was closed, so there is no note about it.
  run grep -c 'closed-note' "$PAGE"
  [ "$output" = "0" ]
}

@test "AB860: with a profile that has no Story state lists, an extra state is counted apart and disclosed, never guessed" {
  jq 'del(.states.storyOpen, .states.storyActive, .states.storyRemoved)' "$PROFILE" >"${T}/profile.json"
  export BOARD_PROFILE="${T}/profile.json"
  port create_item "$WIT_EPIC" "Make widgets" --field "State=New" >/dev/null
  add_board_states Active Resolved Closed Removed
  parentless "$READY" "$(jq -r '.states.storyInProgress' "$PROFILE")" Active Resolved "$DEPLOYED" Closed Removed
  outside_page 7
  jq -e --arg r "$READY" --slurpfile p "$PROFILE" '.open_states == [$r] and .in_progress_states == [$p[0].states.storyInProgress]
         and .closed_states == ["Closed", "Done"]' "$SNAP"
  [[ "$(outside_row)" == *">1 of 3 stories done &middot; 1 open &middot; 1 in progress &middot; 1 delivered &middot; 1 closed &middot; 3 in a state the process profile does not name (not counted)</text>"* ]] || return 1
}

@test "AB860: a profile that names one Story state as two kinds, or a loader that names no lists, stops the collector: 65 and no snapshot" {
  port create_item "$WIT_STORY" "fix: a Story" --field "State=$READY" >/dev/null
  # The same profile without the clash is collected.
  jq '.states.storyRemoved = ["Cut"]' "$PROFILE" >"${T}/profile.json"
  export BOARD_PROFILE="${T}/profile.json"
  collect
  [ "$status" -eq 0 ]
  jq '.states.storyRemoved = ["Active"]' "$PROFILE" >"${T}/profile.json"
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"process profile could not be loaded"* ]] || return 1
  no_snapshot
  # A board port whose loader names no lists is refused, never read as none.
  unset BOARD_PROFILE
  cp -R "${REPO_ROOT}/scripts/boards" "${T}/boards"
  echo 'unset STATES_STORY_ACTIVE_JSON' >>"${T}/boards/load-process.sh"
  EXTERNAL_STATUS_BOARD="${T}/boards/port.sh" collect
  echo "stderr: $stderr"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"names no Story state lists"* ]] || return 1
  no_snapshot
}

# @verifies REQ-856: work outside the Epics appears beside the roadmap (the open and in-progress counts follow the profile's state names).
@test "REQ-856: Story state names holding spaces, and lists that repeat the single state or are empty, reach the page's counts" {
  local epic s
  jq '.states.storyReady = "Ready"
      | .states.storyOpen = ["Ready", "Not started yet"]
      | .states.storyActive = ["In Review", "InDevelopment", "In Review"]
      | .states.storyRemoved = ["Will not do"]' "$PROFILE" >"${T}/profile.json"
  export BOARD_PROFILE="${T}/profile.json"
  epic="$(port create_item "$WIT_EPIC" "Make widgets" --field "State=Ready")"
  add_board_states "Not started yet" "In Review" "Will not do"
  parentless Ready "Not started yet" InDevelopment "In Review" "$DEPLOYED" "Will not do"
  for s in "In Review" "$DEPLOYED" "Will not do"; do
    port create_item "$WIT_STORY" "under the epic: $s" --field "State=$s" --parent "$epic" >/dev/null
  done
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  # Each name once and whole, never split at its spaces.
  jq -e '.open_states == ["Not started yet", "Ready"] and .in_progress_states == ["In Review", "InDevelopment"]
         and .closed_states == ["Closed", "Done", "Will not do"]' "$SNAP"
  roadmap_of "$epic"
  render --strict "$SNAP" "${T}/roadmap.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  [[ "$(outside_row)" == *">1 of 5 stories done &middot; 2 open &middot; 2 in progress &middot; 1 delivered &middot; 1 closed without delivery</text>"* ]] || return 1
  grep -qF ">1 of 2 stories done &middot; #${epic}<" "$PAGE"
  grep -qF "id=\"closed-note\">1 of this project's Stories under the Epics and Features was closed without delivery, and is not" "$PAGE"
  # The same board with all three lists empty: only the single states are left.
  jq '.states.storyOpen = [] | .states.storyActive = [] | .states.storyRemoved = []' "${T}/profile.json" >"${T}/empty.json"
  export BOARD_PROFILE="${T}/empty.json"
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  jq -e '.open_states == ["Ready"] and .in_progress_states == ["InDevelopment"] and .closed_states == ["Closed", "Done"]' "$SNAP"
  render --strict "$SNAP" "${T}/roadmap.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  [[ "$(outside_row)" == *">1 of 3 stories done &middot; 1 open &middot; 1 in progress &middot; 1 delivered &middot; 3 in a state the process profile does not name (not counted)</text>"* ]] || return 1
  # In the Epic's bar an unnamed state is outstanding, never done or left out.
  grep -qF ">1 of 3 stories done &middot; #${epic}<" "$PAGE"
}

@test "AB860: a snapshot without closed_states, or from before the state lists, still counts the bars sensibly" {
  local facts='.epics = [.epics[0] | .features = [] | .stories = {"Deployed": 1, "Closed": 1, "Resolved": 1, "New": 1}]
               | .features_without_epic = []'
  plain_narrative
  jq '.roadmap.now = [{epic: 10, label: "The epic", text: "Underway."}]' "${T}/narrative.json" >"${T}/roadmap.json"
  # Collected before closed_states: a done state that no list holds is closed
  # for a Story, out of the bar and noted, never delivered. That it was closed
  # without delivery is more than such a snapshot says.
  snap_with "${facts}"' | del(.closed_states, .undelivered_states) | .in_progress_states = ["InDevelopment"]
    | .parented_stories = [["Deployed", "Closed", "Resolved", "New"][] | {id: 90, state: ., changed: $w, epic: 10, feature: null}]
    | .outside_stories = [["Deployed", "Closed", "Resolved", "New"][] | {id: 91, state: ., changed: $w, kind: "fix"}]'
  render --strict "${T}/edge.json" "${T}/roadmap.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  grep -qF '>1 of 2 stories done &middot; AB#10<' "$PAGE"
  grep -qF "id=\"closed-note\">2 of this project's Stories under the Epics and Features were closed, and are not" "$PAGE"
  [[ "$(outside_row)" == *">1 of 2 stories done &middot; 1 open &middot; 0 in progress &middot; 1 delivered &middot; 2 closed</text>"* ]] || return 1
  # From before any Story state list: the bar is filled by done_states, as then.
  snap_with "${facts}"' | del(.closed_states, .undelivered_states, .delivered_states, .in_progress_states, .open_states, .outside_stories, .parented_stories)'
  render --strict "${T}/edge.json" "${T}/roadmap.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  grep -qF '>3 of 4 stories done &middot; AB#10<' "$PAGE"
  run grep -c 'closed-note' "$PAGE"
  [ "$output" = "0" ]
}

# component_board — a board that stamps the component "widget" on what it creates.
component_board() {
  local comp_id
  comp_id="$(port create_item "$WIT_COMPONENT" "widget")" || return 1
  printf 'BOARD_PLATFORM=mock\nAZDO_COMPONENT=widget\nAZDO_COMPONENT_ID=%s\n' "$comp_id" >"${R}/board.env"
}

# story <parent-id-or-empty> <state> [field=value] — one Story.
story() {
  port create_item "$WIT_STORY" "fix: ${2:-no state}" --field "State=$2" \
    ${3:+--field "$3"} ${1:+--parent "$1"} >/dev/null
}

@test "AB860: on one mixed board the Epic's bar, its delivery share and the closed note agree" {
  local epic feat released s
  released="$(jq -r '.states.storyReleased' "$PROFILE")"
  component_board
  add_board_states Resolved Closed Removed Parked
  epic="$(port create_item "$WIT_EPIC" "Make widgets" --field "State=New")"
  feat="$(port create_item "$WIT_FEATURE" "Widget core" --field "State=New" --parent "$epic")"
  for s in "$DEPLOYED" Removed Resolved; do story "$epic" "$s"; done
  for s in "$released" "$READY" "$(jq -r '.states.storyInProgress' "$PROFILE")" Closed Parked ""; do story "$feat" "$s"; done
  for s in "$DEPLOYED" Removed; do story "$epic" "$s" "${FIELD}=other"; done
  story "$feat" "$READY" "${FIELD}=other"
  story "" "$DEPLOYED"
  story "" Removed
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  jq -e '(.parented_stories | length) == 9 and (.outside_stories | length) == 2' "$SNAP"
  roadmap_of "$epic" "$feat"
  render --strict "$SNAP" "${T}/roadmap.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  # Nine of our Stories sit under the Epic: seven in the bar, two closed.
  grep -qF ">2 of 7 stories done, +3 other &middot; #${epic}<" "$PAGE"
  grep -qF ">1 of 5 stories done, +1 other &middot; #${feat}<" "$PAGE"
  # The note counts those two once, the Feature's own bar notwithstanding, and
  # not the closed Story outside the Epics, which the outside row counts.
  grep -qF "id=\"closed-note\">2 of this project's Stories under the Epics and Features were closed (1 of them without delivery), and are not" "$PAGE"
  [[ "$(outside_row)" == *">1 of 1 stories done &middot; 0 open &middot; 0 in progress &middot; 1 delivered &middot; 1 closed without delivery</text>"* ]] || return 1
  # The share is the bar's delivered count, and the shares add up to all three.
  run share_values
  echo "shares: $output"
  [ "$output" = "$(printf 'epic 2 67\noutside 1 33')" ]
}

@test "AB860: an Epic whose Stories are all closed, all in an unnamed state or all another component's never reads as delivered" {
  local closed parked theirs feat
  component_board
  add_board_states Closed Removed Parked
  closed="$(port create_item "$WIT_EPIC" "All cut" --field "State=New")"
  feat="$(port create_item "$WIT_FEATURE" "Cut too" --field "State=New" --parent "$closed")"
  parked="$(port create_item "$WIT_EPIC" "All parked" --field "State=New")"
  theirs="$(port create_item "$WIT_EPIC" "All theirs" --field "State=New")"
  story "$closed" Closed
  story "$feat" Removed
  story "$parked" Parked
  story "$parked" Parked
  story "$theirs" "$DEPLOYED" "${FIELD}=other"
  story "$theirs" Removed "${FIELD}=other"
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  plain_narrative
  # In the Shipped lane, where a finished item with no Story reads "complete".
  jq --argjson a "$closed" --argjson b "$parked" --argjson c "$theirs" \
    '.roadmap.shipped = [{epic: $a, label: "Cut", text: "."}, {epic: $b, label: "Parked", text: "."},
                         {epic: $c, label: "Theirs", text: "."}]' "${T}/narrative.json" >"${T}/roadmap.json"
  render --strict "$SNAP" "${T}/roadmap.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  # One Closed, one Removed: closed, and not all of them known to be undelivered.
  grep -qF ">every story closed &middot; #${closed}<" "$PAGE"
  grep -qF ">0 of 2 stories done &middot; #${parked}<" "$PAGE"
  # Another component's Stories give this Epic no figure and no closed Story, and
  # it says so: never "complete", in the lane where an empty Epic could be.
  grep -qF ">2 stories, none this project's &middot; #${theirs}<" "$PAGE"
  run grep -c 'complete' "$PAGE"
  [ "$output" = "0" ]
  grep -qF "id=\"closed-note\">2 of this project's Stories under the Epics and Features were closed (1 of them without delivery), and are not" "$PAGE"
  run grep -c 'data-share=' "$PAGE"
  [ "$output" = "0" ]
}

# --- AB#860 review round 2: what is left out, and what is not known, is said ----

# card <id> — the progress line of the roadmap item with that id on $PAGE.
card() { grep -oE ">[^<>]* &middot; (AB)?#$1</text>" "$PAGE" | sed 's/^>//; s/ &middot; [A-Z]*#[0-9]*<\/text>$//'; }

# lane_page <snapshot> <lane> <entries> — render the roadmap entries in one lane.
lane_page() {
  plain_narrative
  jq --arg k "$2" --argjson r "$3" '.roadmap[$k] = ($r | map(. + {label: "Item", text: "."}))' \
    "${T}/narrative.json" >"${T}/lane.json"
  render --strict "$1" "${T}/lane.json" "$PAGE"
  echo "$2: $status: $stderr"
  [ "$status" -eq 0 ]
}

@test "AB860: Stories left out as another component's are counted on the Epic or Feature, and no lane reads them as complete, empty or closed" {
  local theirs nested mixed cut feat far lane
  component_board
  add_board_states Closed Removed
  # Epics the board calls finished, so only their Stories speak against "complete".
  theirs="$(port create_item "$WIT_EPIC" "Only theirs" --field "State=Closed")"
  nested="$(port create_item "$WIT_EPIC" "Only their feature" --field "State=Closed")"
  mixed="$(port create_item "$WIT_EPIC" "Ours done" --field "State=Closed")"
  cut="$(port create_item "$WIT_EPIC" "Ours cut" --field "State=Closed")"
  feat="$(port create_item "$WIT_FEATURE" "Loose" --field "State=Closed")"
  story "$theirs" "$READY" "${FIELD}=other"
  story "$theirs" "$(jq -r '.states.storyInProgress' "$PROFILE")" "${FIELD}=other"
  # Their Feature is not on the page; a Story filed under it with no component is theirs too.
  far="$(port create_item "$WIT_FEATURE" "SECRET-FEATURE" --field "State=New" --field "${FIELD}=other" --parent "$nested")"
  port create_item "$WIT_STORY" "SECRET-STORY" --field "State=$READY" --field "${FIELD}=other" --parent "$far" >/dev/null
  story "$far" "$READY" "${FIELD}="
  story "$mixed" "$DEPLOYED"
  story "$mixed" "$READY" "${FIELD}=other"
  story "$mixed" "$READY" "${FIELD}=other"
  story "$cut" Removed
  story "$cut" "$DEPLOYED" "${FIELD}=other"
  story "$cut" "$DEPLOYED" "${FIELD}=other"
  story "$feat" "$READY" "${FIELD}=other"
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  jq -c '[(.epics + .features_without_epic)[] | {id, stories, other_component_stories}]' "$SNAP"
  jq -e '([.epics[].other_component_stories] == [2, 2, 2, 2]) and ([.features_without_epic[].other_component_stories] == [1])' "$SNAP"
  # A number only: nothing else of the other component's Feature and Stories.
  run grep -c 'SECRET' "$SNAP"
  [ "$output" = "0" ]
  jq -e --argjson f "$far" '[.epics[], .features_without_epic[] | .id, (.features // [] | .[].id)] | index($f) == null' "$SNAP"
  for lane in shipped now next later; do
    lane_page "$SNAP" "$lane" "$(jq -nc --argjson a "$theirs" --argjson b "$nested" --argjson c "$mixed" --argjson d "$cut" \
      --argjson f "$feat" '[{epic: $a}, {epic: $b}, {epic: $c}, {epic: $d}, {feature: $f}]')"
    [ "$(card "$theirs")" = "2 stories, none this project's" ]
    [ "$(card "$nested")" = "2 stories, none this project's" ]
    [ "$(card "$mixed")" = "1 of 1 stories done, +2 other" ]
    [ "$(card "$cut")" = "1 closed undelivered, +2 other" ]
    [ "$(card "$feat")" = "1 story, not this project's" ]
    grep -qF 'id="others-note">Stories of another component also sit under some of these items.' "$PAGE"
    run grep -cE 'complete|every story closed|not broken into stories yet &middot;|others-unknown-note' "$PAGE"
    [ "$output" = "0" ]
  done
}

@test "AB860: an item with no Stories reads complete only when the board says it is finished, and only in the Shipped lane" {
  local open done_e done_f removed lane entries
  port create_item "$WIT_STORY" "fix: seed" --field "State=$READY" >/dev/null
  add_board_states Closed Resolved Removed
  open="$(port create_item "$WIT_EPIC" "Open" --field "State=New")"
  done_e="$(port create_item "$WIT_EPIC" "Closed" --field "State=Closed")"
  done_f="$(port create_item "$WIT_FEATURE" "Resolved" --field "State=Resolved")"
  removed="$(port create_item "$WIT_EPIC" "Cut" --field "State=Removed")"
  collect
  [ "$status" -eq 0 ]
  entries="$(jq -nc --argjson a "$open" --argjson b "$done_e" --argjson c "$done_f" --argjson d "$removed" \
    '[{epic: $a}, {epic: $b}, {feature: $c}, {epic: $d}, {when: "Earlier"}, {epic: 999999}]')"
  lane_page "$SNAP" shipped "$entries"
  [ "$(card "$open")" = "not broken into stories yet" ]
  [ "$(card "$done_e")" = "&#10003; complete" ]
  [ "$(card "$done_f")" = "&#10003; complete" ]
  [ "$(card "$removed")" = "not broken into stories yet" ]
  [ "$(card 999999)" = "Epic not on this page" ]
  # An entry that names no board item has no board state to go by.
  grep -qF '>no board item named</text>' "$PAGE"
  [ "$(grep -o 'complete' "$PAGE" | wc -l | tr -d ' ')" = "2" ]
  # No other component's Stories here, so neither note.
  run grep -c 'others-note\|others-unknown-note' "$PAGE"
  [ "$output" = "0" ]
  for lane in now next later; do
    lane_page "$SNAP" "$lane" "$entries"
    [ "$(card "$done_e")" = "not broken into stories yet" ]
    run grep -c 'complete' "$PAGE"
    [ "$output" = "0" ]
  done
}

@test "AB860: a snapshot that does not say how many Stories were left out still renders, and claims nothing it cannot know" {
  local v
  # Epic 20 is Closed on the board: emptied, all closed, then with a delivered Story.
  local base='del(.. | .other_component_stories?) | .epics[1].features = [] | .epics[1].stories = '
  snap_with "${base}{}"
  lane_page "${T}/edge.json" shipped '[{"epic": 20}, {"feature": 30}]'
  [ "$(card 20)" = "no stories counted" ]
  [ "$(card 30)" = "no stories counted" ]
  grep -qF 'id="others-unknown-note">The data for this page does not say whether Stories of another component also sit under these items' "$PAGE"
  run grep -cE 'complete|not broken into stories yet &middot;|id="others-note"' "$PAGE"
  [ "$output" = "0" ]
  snap_with "${base}{\"Removed\": 2}"
  lane_page "${T}/edge.json" now '[{"epic": 20}]'
  [ "$(card 20)" = "2 closed undelivered" ]
  snap_with "${base}{\"Deployed\": 1, \"New\": 1}"
  lane_page "${T}/edge.json" now '[{"epic": 20}]'
  [ "$(card 20)" = "1 of 2 stories done" ]
  grep -qF 'id="others-unknown-note"' "$PAGE"
  # A value that is not a count is refused, never read as none.
  for v in '"x"' -1 true 1.5; do
    snap_with ".epics[1].other_component_stories = ${v}"
    rm -f "$PAGE"
    render --strict "${T}/edge.json" "${T}/lane.json" "$PAGE"
    echo "$v -> $status: $stderr"
    [ "$status" -eq 65 ]
    [[ "$stderr" == *"other_component_stories"*"is not a count"* ]] || return 1
    [ ! -e "$PAGE" ]
  done
}

@test "AB860: Closed and Done are only called closed unless the profile lists them in storyRemoved; Removed is closed without delivery" {
  local plain cut both
  port create_item "$WIT_EPIC" "Seed" --field "State=New" >/dev/null
  add_board_states Closed Done Removed
  plain="$(port create_item "$WIT_EPIC" "Plain" --field "State=New")"
  cut="$(port create_item "$WIT_EPIC" "Cut" --field "State=New")"
  both="$(port create_item "$WIT_EPIC" "Both" --field "State=New")"
  story "$plain" Closed
  story "$plain" Done
  story "$cut" Removed
  story "$both" Removed
  story "$both" Done
  parentless Closed Done Removed "$DEPLOYED"
  collect
  [ "$status" -eq 0 ]
  local entries
  entries="$(jq -nc --argjson a "$plain" --argjson b "$cut" --argjson c "$both" '[{epic: $a}, {epic: $b}, {epic: $c}]')"
  lane_page "$SNAP" now "$entries"
  [ "$(card "$plain")" = "every story closed" ]
  [ "$(card "$cut")" = "every story closed undelivered" ]
  [ "$(card "$both")" = "every story closed" ]
  [[ "$(outside_row)" == *">1 of 1 stories done &middot; 0 open &middot; 0 in progress &middot; 1 delivered &middot; 2 closed &middot; 1 closed without delivery</text>"* ]] || return 1
  grep -qF "id=\"closed-note\">5 of this project's Stories under the Epics and Features were closed (2 of them without delivery), and are not" "$PAGE"
  # Only Closed and Done: nothing on the page says anything about delivery.
  jq '.states.storyRemoved = []' "$PROFILE" >"${T}/profile.json"
  BOARD_PROFILE="${T}/profile.json" collect
  [ "$status" -eq 0 ]
  jq -e '.closed_states == ["Closed", "Done"] and .undelivered_states == []' "$SNAP"
  lane_page "$SNAP" now "$entries"
  run grep -c 'undelivered\|without delivery' "$PAGE"
  [ "$output" = "0" ]
  # The profile says what Closed means: then the page says it too.
  jq '.states.storyRemoved = ["Closed", "Removed"]' "$PROFILE" >"${T}/profile.json"
  BOARD_PROFILE="${T}/profile.json" collect
  [ "$status" -eq 0 ]
  lane_page "$SNAP" now "$entries"
  [[ "$(outside_row)" == *"&middot; 1 closed &middot; 2 closed without delivery</text>"* ]] || return 1
}

@test "AB860: a name exported by the calling shell never passes as the board loader's own answer" {
  local v
  component_board
  port create_item "$WIT_EPIC" "Make widgets" --field "State=New" >/dev/null
  story "" "$(jq -r '.states.storyReleased' "$PROFILE")"
  export EXTERNAL_STATUS_BOARD="${T}/boards/port.sh"
  # loader_without <name>: a board port whose load-process.sh does not set it.
  loader_without() {
    rm -rf "${T}/boards"
    cp -R "${REPO_ROOT}/scripts/boards" "${T}/boards"
    grep -vE "^(export )?$1(=|\$)" "${REPO_ROOT}/scripts/boards/load-process.sh" >"${T}/boards/load-process.sh"
    [ "$(grep -cE "^(export )?$1(=|\$)" "${REPO_ROOT}/scripts/boards/load-process.sh")" -eq 2 ]
  }
  for v in OPEN ACTIVE REMOVED; do
    loader_without "STATES_STORY_${v}_JSON"
    # An older port, and another project's lists left over in the shell.
    run --separate-stderr env "STATES_STORY_${v}_JSON=[\"New\"]" bash "$COLLECT" --repo "$R" --out "$SNAP"
    echo "$v -> $status: $stderr"
    [ "$status" -eq 65 ]
    [[ "$stderr" == *"names no Story state lists"* ]] || return 1
    no_snapshot
  done
  for v in "WIT_EPIC=$WIT_EPIC" "WIT_FEATURE=$WIT_FEATURE" "WIT_STORY=$WIT_STORY" "FIELD_TARGET_COMPONENT_ID=$FIELD"; do
    loader_without "${v%%=*}"
    run --separate-stderr env "$v" bash "$COLLECT" --repo "$R" --out "$SNAP"
    echo "$v -> $status: $stderr"
    [ "$status" -eq 65 ]
    [[ "$stderr" == *"the process profile names no "* ]] || return 1
    no_snapshot
  done
  for v in STATE_STORY_DEPLOYED STATE_STORY_RELEASED; do
    loader_without "$v"
    run --separate-stderr env "$v=New" bash "$COLLECT" --repo "$R" --out "$SNAP"
    echo "$v -> $status: $stderr"
    [ "$status" -eq 0 ]
    jq -e '(.delivered_states | length) == 1 and (.delivered_states | index("New")) == null' "$SNAP"
  done
}

@test "AB860: state names, titles and the component reach the page without bidirectional controls, and isolated" {
  local rlo=$'\xe2\x80\xae' pdi=$'\xe2\x81\xa9' lrm=$'\xe2\x80\x8e' alm=$'\xd8\x9c'  # U+202E U+2069 U+200E U+061C
  jq --arg w "2026-10-20T00:00:00Z" --arg r "$rlo" --arg p "$pdi" --arg l "$lrm" --arg a "$alm" '
      .delivered_states = ["Deployed", ("Rel" + $r + "eased" + $p)] | .board.component = ("wid" + $l + "get")
      | .batches[].items[].title = ("Ti" + $a + "tle" + $r) | .merged_prs[].title = ("P" + $r + "R")
      | .open_prs[].title = ("P" + $r + "R")' "$FIX/snapshot.json" >"${T}/edge.json"
  # No summary for the batches, so the board's titles are the table's text.
  jq '.batch_notes = {}' "$FIX/narrative.json" >"${T}/bare.json"
  render --strict "${T}/edge.json" "${T}/bare.json" "$PAGE"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  grep -qF "This project's Stories delivered (<bdi>Deployed</bdi> or <bdi>Released</bdi>) in the last" "$PAGE"
  grep -qF 'board component: <bdi>widget</bdi>' "$PAGE"
  grep -qF ', component <bdi>widget</bdi>)' "$PAGE"
  grep -qF '<h3><bdi>Title</bdi></h3>' "$PAGE"
  grep -qF '<td><bdi>Title</bdi><div' "$PAGE"
  grep -qF 'title="PR"' "$PAGE"
  python3 -I - "$PAGE" <<'PY'
import re, sys
found = re.findall("[\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]", open(sys.argv[1], encoding="utf-8").read())
sys.exit(f"bidirectional controls on the page: {found}" if found else 0)
PY
}

# --- AB#860 review round 3: a count only where it is known, and only what this page holds ----

@test "AB860: on a GitHub board, where sub-issues in other repositories are not shown, no Epic or Feature claims to know what was left out" {
  local lane entries
  gh_board_stub
  jq -n '{items: {
    "10": {type: "Epic", title: "Ours cut", state: "Active", children: [11, {repo: "acme/far", number: 11}]},
    "11": {type: "Story", title: "fix: cut", state: "Removed"},
    "20": {type: "Epic", title: "Ours done", state: "Active", children: [21, {repo: "acme/far", number: 1}, {repo: "acme/far", number: 2}]},
    "21": {type: "Story", title: "fix: done", state: "Deployed"},
    "30": {type: "Epic", title: "Only theirs", state: "Closed", children: [{repo: "acme/far", number: 3}, {repo: "acme/far", number: 4}]},
    "40": {type: "Epic", title: "Empty", state: "Closed"},
    "50": {type: "Feature", title: "Loose", state: "Closed", children: [{repo: "acme/far", number: 5}]}}}' >"$GH_STUB_BOARD"
  PATH="${T}/ghbin:$PATH" collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  jq -e '[(.epics + .features_without_epic)[] | has("other_component_stories") and .other_component_stories == null] == [true, true, true, true, true]' "$SNAP"
  entries='[{"epic": 10}, {"epic": 20}, {"epic": 30}, {"epic": 40}, {"feature": 50}]'
  for lane in shipped now next later; do
    lane_page "$SNAP" "$lane" "$entries"
    [ "$(card 10)" = "1 closed undelivered" ]
    [ "$(card 20)" = "1 of 1 stories done" ]
    [ "$(card 30)" = "no stories counted" ]
    [ "$(card 40)" = "no stories counted" ]
    [ "$(card 50)" = "no stories counted" ]
    grep -qF 'id="others-unknown-note">The data for this page does not say whether Stories of another component also sit under these items, so a figure here may not cover the whole item.</p>' "$PAGE"
    run grep -cE 'complete|every story closed|not broken into stories yet &middot;|id="others-note"' "$PAGE"
    [ "$output" = "0" ]
  done
}

@test "AB860: a child the item lists did not answer makes the count of left-out Stories not known, for that item only" {
  local r
  r="$(jq -rn 'now - 86400 | todate')"
  azdo_stub
  # 901 to 903 are linked as children but in no list (another project's, say);
  # "gone" is a link whose id cannot be read. 61 is another component's Feature,
  # so not on the page. 10 and 20 have every child answered.
  jq -n --arg e "$WIT_EPIC" --arg f "$WIT_FEATURE" --arg s "$WIT_STORY" --arg d "$DEPLOYED" --arg r "$r" '{items: ({
    "10": {type: $e, state: "Closed", component: "widget"},
    "20": {type: $e, state: "Active", component: "widget", children: [21, 22]},
    "21": {type: $s, state: $d, component: "widget"},
    "22": {type: $s, state: "New", component: "other"},
    "30": {type: $e, state: "Closed", component: "widget", children: [31, 901]},
    "31": {type: $s, state: $d, component: "widget"},
    "40": {type: $e, state: "Closed", component: "widget", children: [41]},
    "41": {type: $f, state: "Closed", component: "widget", children: [902]},
    "50": {type: $e, state: "Closed", component: "widget", children: ["gone"]},
    "60": {type: $e, state: "Closed", component: "widget", children: [61]},
    "61": {type: $f, state: "Closed", component: "other", children: [903]}}
    | map_values(. + {title: "Item", changed: $r}))}' >"$AZDO_STUB_BOARD"
  PATH="${T}/azbin:$PATH" collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  run jq -c '[.epics[] | [.id, .other_component_stories, (.features[] | .id, .other_component_stories)]]' "$SNAP"
  echo "counts: $output"
  [ "$output" = '[[10,0],[20,1],[30,null],[40,null,41,null],[50,null],[60,null]]' ]
  lane_page "$SNAP" shipped '[{"epic": 10}, {"epic": 20}, {"epic": 30}, {"epic": 40}, {"feature": 41}, {"epic": 50}, {"epic": 60}]'
  [ "$(card 10)" = "&#10003; complete" ]
  [ "$(card 20)" = "1 of 1 stories done, +1 other" ]
  [ "$(card 30)" = "1 of 1 stories done" ]
  for r in 40 41 50 60; do
    [ "$(card "$r")" = "no stories counted" ]
  done
  # Which items the page cannot tell is said, beside those it can.
  run bash -c 'grep -o "id=\"others-unknown-note\">.*</p>" "$1" | sed "s/<\/p>.*//; s/<[^>]*>//g"' _ "$PAGE"
  echo "note: $output"
  [ "$output" = 'id="others-unknown-note">For some of these items (AB#30, AB#40, AB#41, AB#50, AB#60) the data for this page does not say whether Stories of another component also sit under them, so a figure there may not cover the whole item.' ]
}

@test "AB860: an Epic, Feature or parent that is on the board but not on this page is never said to be missing from the board" {
  local lane epic feat loose
  component_board
  port create_item "$WIT_EPIC" "Ours" --field "State=New" >/dev/null
  epic="$(port create_item "$WIT_EPIC" "Theirs" --field "State=New" --field "${FIELD}=other")"
  feat="$(port create_item "$WIT_FEATURE" "Their feature" --field "State=New" --field "${FIELD}=other" --parent "$epic")"
  # No component of its own, so on the page, while the Epic it sits under is not.
  loose="$(port create_item "$WIT_FEATURE" "Unstamped" --field "State=New" --field "${FIELD}=" --parent "$epic")"
  story "$loose" "$DEPLOYED" "${FIELD}="
  collect
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  jq -e --argjson l "$loose" '(.epics | length) == 1 and [.features_without_epic[].id] == [$l]' "$SNAP"
  for lane in shipped now next later; do
    lane_page "$SNAP" "$lane" "[{\"epic\": $epic}, {\"feature\": $feat}]"
    [ "$(card "$epic")" = "Epic not on this page" ]
    [ "$(card "$feat")" = "Feature not on this page" ]
    grep -qF "<span class=\"muted small\">(Feature, no Epic here)</span> <span class=\"wi\">#${loose}</span>" "$PAGE"
    grep -qF 'Work outside the Epics (Stories with no parent on this page: ' "$PAGE"
    grep -qF 'Every Story with no parent Epic or Feature on this page, whatever its state, ' "$PAGE"
    run grep -cE 'not on the board|no parent on the board|no Epic\)' "$PAGE"
    [ "$output" = "0" ]
  done
}
