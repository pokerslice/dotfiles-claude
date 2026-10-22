#!/usr/bin/env bash
# collect.sh — gather the facts an external status page is built from, as ONE
# JSON snapshot. The /external-status skill's fact layer (SKILL.md § 1).
# DEFERRED: AB#770 — CI's lint-shell.sh does not cover home/skills/**; shellcheck this file by hand until it does.
#
#   collect.sh --repo <dir> --out <snapshot.json> [--batches N] [--since-days D]
#     --repo        the project repository (its board.env / forge.env are read)
#     --out         where the snapshot goes. It is written to a temporary file
#                   beside it and moved into place only when every read worked,
#                   so a failed run leaves no snapshot behind to be published.
#     --batches     how many most-recent drain batches to detail (default 5)
#     --since-days  only Stories changed in this window are scanned for batch
#                   markers (default 60)
#
# WHY A SCRIPT AND NOT THE AGENT. Every number on the page is computed from this
# snapshot by render.py, so the snapshot has to be the board's and the forge's
# own answer, read the same way on every run. A page that guesses is worse than
# no page: any read that does not work stops the run with no snapshot.
#
# READ-ONLY, AND PLATFORM-NEUTRAL. Board reads go only through the board port
# (docs/board-port.md): `list_items <type>` for each of the process profile's
# Epic, Feature and Story types, `get_item` per Story (its change date and
# component), `get_relations` per Epic and Feature (the hierarchy) and
# `get_comments` per recent Story (the `[drain-batch]` markers). Type names and
# the component field come from the board's process profile, and the board's
# coordinates from board.env, both through the port's OWN loaders
# (load-config.sh, load-process.sh) in a subshell, so this asks the board for
# exactly what the port would and never sources board.env or forge.env. Forge
# reads are `gh` pull-request lists against forge.env's repository (see
# DIRECT FORGE READ below). Nothing is written
# anywhere but the snapshot and a private temporary directory.
#   * The mock board gets BOARD_DRY_RUN=1, as scripts/governance-promotion.sh
#     does: its one write-on-read (upgrading an older board's vocabulary) then
#     happens in memory only. A live adapter never gets it — its list reads
#     answer [] under it without reading the board.
#   * The port returns each platform's own document, so the hierarchy and the
#     change date are projected per platform below (children_jq, item_jq). An
#     unknown platform has no projection and stops the run (65).
#   * Feature progress counts a Feature's children through its hierarchy
#     links, NOT through the component field: Stories filed before create_item
#     stamped the component (AB#665) carry none and would otherwise vanish.
#     The component scopes only which Stories are scanned for batch markers and
#     counted as unparented, and only on a board that stamps it (azuredevops,
#     or mock with AZDO_COMPONENT set). On github the repository is the
#     component.
#
# Board and forge text (titles, comments) is UNTRUSTED. It is carried as JSON
# string data and never evaluated; render.py escapes every string it prints.
# Markers match the anchored grammar of drain references/board-ops.md
# § Batch outcome markers, so prose that mentions a marker counts for nothing.
#
# Overrides (tests, development):
#   EXTERNAL_STATUS_BOARD  the board port to call (default: the projected
#                          ~/.claude/boards/port.sh). Its directory must hold
#                          the port's load-config.sh and load-process.sh; the
#                          forge loader is looked for at <that dir>/../forge/.
#   EXTERNAL_STATUS_GH     the gh executable (default: gh on PATH)
#
# DIRECT FORGE READ. The two pull-request lists call gh directly: the forge
# port's contract (docs/forge-port.md) has no operation that lists proposals,
# so there is nothing to route them through. They are spelled `gh pr list` so
# validate-config.sh's forge-access scan sees them; the scan lists this file in
# forge_access_out_of_scope until the port grows that operation (see the
# DEFERRED breadcrumb at gh() below).
#
# Exit codes:
#   0   snapshot written to --out
#   2   the board adapter does not support a read this needs (port exit 2 —
#       UNSUPPORTED; on a legacy-exit2 adapter also a failure, see its stderr).
#       The op and the platform are named. No snapshot.
#   64  usage error
#   65  configuration, an unreachable or DRY-RUN board, an empty board, an
#       unreadable forge, or a missing tool. No snapshot.
set -uo pipefail

usage() { echo "usage: collect.sh --repo <dir> --out <snapshot.json> [--batches N] [--since-days D]" >&2; exit 64; }
die() { echo "collect.sh: $2" >&2; exit "$1"; }

repo="" out="" batches=5 since=60
while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo) [ "$#" -ge 2 ] || usage; repo="$2"; shift 2 ;;
    --out) [ "$#" -ge 2 ] || usage; out="$2"; shift 2 ;;
    --batches) [ "$#" -ge 2 ] || usage; batches="$2"; shift 2 ;;
    --since-days) [ "$#" -ge 2 ] || usage; since="$2"; shift 2 ;;
    *) echo "collect.sh: unknown argument: $1" >&2; usage ;;
  esac
done
[ -n "$repo" ] && [ -n "$out" ] || usage
[[ "$batches" =~ ^[1-9][0-9]{0,2}$ ]] || die 64 "--batches must be a positive integer"
[[ "$since" =~ ^[1-9][0-9]{0,3}$ ]] || die 64 "--since-days must be a positive integer"
[ -d "$repo" ] || die 64 "--repo is not a directory"
out_dir="$(dirname -- "$out")"
[ -d "$out_dir" ] || die 64 "the directory for --out does not exist"
command -v jq >/dev/null 2>&1 || die 65 "jq is required"

top="$(cd -P -- "$repo" 2>/dev/null && pwd -P)" || die 64 "--repo could not be entered"
if t="$(git -C "$top" rev-parse --show-toplevel 2>/dev/null </dev/null)" && [ -n "$t" ]; then top="$t"; fi

port="${EXTERNAL_STATUS_BOARD:-$HOME/.claude/boards/port.sh}"
[ -f "$port" ] || die 65 "the board port is missing: $port"
boards_dir="$(cd -P -- "$(dirname -- "$port")" && pwd -P)" || die 65 "the board port's directory could not be entered"
for f in load-config.sh load-process.sh; do
  [ -f "$boards_dir/$f" ] || die 65 "the board port's $f is missing beside it"
done
GH="${EXTERNAL_STATUS_GH:-gh}"
# DEFERRED: AB#800 — the forge port has no list_proposals; route the two `gh pr list` reads through it and drop this file from validate-config.sh's forge_access_out_of_scope.
# shellcheck disable=SC2329  # called below; the override is for tests
gh() { command "$GH" "$@"; }

work="$(mktemp -d "${TMPDIR:-/tmp}/external-status.XXXXXX")" || die 65 "cannot create a temporary directory"
tmp_out=""
# shellcheck disable=SC2329  # invoked by the EXIT trap
cleanup() { rm -rf "$work"; [ -z "$tmp_out" ] || rm -f "$tmp_out"; }
trap cleanup EXIT

# --- board context: the port's own loaders, in a subshell, in the repo --------
# NUL-separated: a board.env value may hold any byte but NUL.
fields=()
# shellcheck disable=SC2016  # the inner script expands its OWN variables
while IFS= read -r -d '' f; do fields+=("$f"); done < <(
  cd "$top" && bash -c '
    . "$1/load-config.sh" >/dev/null 2>&1 || exit 0
    . "$1/load-process.sh" >/dev/null 2>&1 || exit 0
    printf "%s\0" "${BOARD_PLATFORM:-azuredevops}" "${WIT_EPIC:-}" "${WIT_FEATURE:-}" "${WIT_STORY:-}" \
      "${FIELD_TARGET_COMPONENT_ID:-}" "${STATE_STORY_DEPLOYED:-}" "${STATE_STORY_RELEASED:-}" \
      "${AZDO_ORG:-}" "${AZDO_PROJECT:-}" "${AZDO_COMPONENT:-}" "${GITHUB_OWNER:-}" "${GITHUB_REPO:-}" OK' \
    _ "$boards_dir" </dev/null 2>/dev/null)
if [ "${#fields[@]}" -ne 13 ] || [ "${fields[12]}" != OK ]; then
  die 65 "the board's configuration (board.env) or process profile could not be loaded through the port's loaders"
fi
platform="${fields[0]}" wit_epic="${fields[1]}" wit_feature="${fields[2]}" wit_story="${fields[3]}"
comp_field="${fields[4]}" st_deployed="${fields[5]}" st_released="${fields[6]}"
azdo_org="${fields[7]}" azdo_project="${fields[8]}" component="${fields[9]}"
gh_owner="${fields[10]}" gh_repo="${fields[11]}"
[[ "$platform" =~ ^[a-z0-9][a-z0-9_-]*$ ]] || die 65 "board.env names a BOARD_PLATFORM that is not an adapter name"
for v in "$wit_epic" "$wit_feature" "$wit_story"; do
  [ -n "$v" ] || die 65 "the process profile names no Epic, Feature or Story type"
done

# The mock by name or by FILE (an alias of mock.sh is the mock too).
dry=""
if [ "$platform" = mock ] || [ "$boards_dir/$platform.sh" -ef "$boards_dir/mock.sh" ]; then dry=1; fi

# Per-platform projections of the port's platform-specific documents.
#   children_jq: get_relations of a parent -> its child ids.
#     azuredevops  Hierarchy-Forward relations point at the children.
#     mock         {type:"Parent", id} on X means X is the Parent of id.
#     github       {type:"Child", number} is a sub-issue.
#   item_jq: get_item -> {changed, component}; $f is jq's, bound at the call.
# shellcheck disable=SC2016
case "$platform" in
  azuredevops)
    children_jq='.[]? | select(.rel == "System.LinkTypes.Hierarchy-Forward") | (.url // "") | split("/") | last'
    item_jq='{changed: (.fields["System.ChangedDate"] // null), component: (.fields[$f] // null)}'
    scoped=1
    item_url_base="$(jq -rn --arg o "$azdo_org" --arg p "$azdo_project" \
      '"https://dev.azure.com/\($o | @uri)/\($p | @uri)/_workitems/edit/"')" ;; # board-port-access-ok: a display link only, never fetched
  mock)
    children_jq='.[]? | select(.type == "Parent") | .id'
    item_jq='{changed: (.changed // null), component: (.fields[$f] // null)}'
    scoped=0; [ -z "$component" ] || scoped=1
    item_url_base="" ;;
  github)
    children_jq='.[]? | select(.type == "Child") | .number'
    item_jq='{changed: null, component: null}'
    scoped=0
    component="$gh_owner/$gh_repo"
    item_url_base="$(jq -rn --arg o "$gh_owner" --arg r "$gh_repo" '"https://github.com/\($o | @uri)/\($r | @uri)/issues/"')" ;;
  *)
    die 65 "no hierarchy projection for board platform '$platform' (supported: azuredevops, github, mock)" ;;
esac
[ "$scoped" -eq 0 ] || [ -n "$comp_field" ] || die 65 "the process profile names no component field"

# --- port calls ----------------------------------------------------------------
# port_call <op> <args...>: one read, stdout to $work/out, stderr to $work/err.
port_call() {
  ( cd "$top" && env ${dry:+BOARD_DRY_RUN=1} bash "$port" "$@" ) \
    >"$work/out" 2>"$work/err" </dev/null
}

# outcome <op> <rc> <errfile>: stop the run unless the read worked.
outcome() {
  local op="$1" rc="$2" err="$3"
  if grep -qF '[DRY-RUN]' "$err" 2>/dev/null; then
    sed 's/^/  port: /' "$err" | head -5 >&2
    die 65 "the board is in DRY-RUN (no usable identity) on platform '$platform': no data, no page"
  fi
  case "$rc" in
    0) return 0 ;;
    2) sed 's/^/  port: /' "$err" | head -5 >&2
       die 2 "the '$platform' board adapter does not support $op (port exit 2: UNSUPPORTED; on a legacy-exit2 adapter this may also be a failure, see above)" ;;
    *) sed 's/^/  port: /' "$err" | head -5 >&2
       die 65 "the board could not be read: $op failed on platform '$platform' (port exit $rc)" ;;
  esac
}

# list_ids <wit> -> $work/list-<n>.json, the validated {id,title,state} array.
n_list=0
list_type() {
  local wit="$1" rc=0
  n_list=$((n_list + 1))
  port_call list_items "$wit" || rc=$?
  outcome "list_items '$wit'" "$rc" "$work/err"
  jq -e 'type == "array" and all(.[]; type == "object" and ((.id | tostring) | test("\\A[0-9]{1,12}\\z")))' \
    "$work/out" >/dev/null 2>&1 \
    || die 65 "list_items '$wit' did not answer a JSON array of items (unreachable board?)"
  jq -c --arg t "$wit" '[.[] | {id: (.id | tonumber), type: $t, title: (.title // "" | tostring), state: (.state // "" | tostring)}]' \
    "$work/out" >"$work/list-$n_list.json"
}
list_type "$wit_epic"; list_type "$wit_feature"; list_type "$wit_story"
listed="$(jq -cs 'add' "$work/list-1.json" "$work/list-2.json" "$work/list-3.json")"
[ "$(jq 'length' <<<"$listed")" -gt 0 ] \
  || die 65 "the board answered no Epics, Features or Stories: indistinguishable from an unreachable or stubbed read; no data, no page"

ids_of() { jq -r --arg t "$1" '.[] | select(.type == $t) | .id' <<<"$listed"; }
epics="$(ids_of "$wit_epic")" features="$(ids_of "$wit_feature")" stories="$(ids_of "$wit_story")"

# fetch_all <op> <id...>: read <op> for every id, 8 at a time, each answer in
# $work/<op>/<id>.json with its exit status in <id>.rc. Exit 1 (DECLINED: the
# item is gone since list_items) is skipped; anything else stops the run.
# shellcheck disable=SC2329  # invoked by xargs through the exported function
fetch_one() {
  local op="$1" id="$2" d="$work/$1" rc=0
  ( cd "$top" && env ${dry:+BOARD_DRY_RUN=1} bash "$port" "$op" "$id" ) \
    >"$d/$id.json" 2>"$d/$id.err" </dev/null || rc=$?
  printf '%s\n' "$rc" >"$d/$id.rc"
}
export -f fetch_one
export work top port dry
fetch_all() {
  local op="$1" f id rc
  shift
  mkdir -p "$work/$op"
  # ids are digits (validated by list_type, or by the projections below)
  if [ "$#" -gt 0 ]; then
    # shellcheck disable=SC2016  # $0/$1 are the child shell's own arguments
    for id in "$@"; do printf '%s %s\n' "$op" "$id"; done | xargs -n 2 -P 8 bash -c 'fetch_one "$0" "$1"'
  fi
  for f in "$work/$op"/*.rc; do
    [ -e "$f" ] || continue
    id="$(basename "$f" .rc)"; rc="$(cat "$f")"
    if [ "$rc" = 1 ]; then rm -f "$work/$op/$id.json"; continue; fi
    outcome "$op $id" "$rc" "$work/$op/$id.err"
    jq -e . "$work/$op/$id.json" >/dev/null 2>&1 || die 65 "$op $id did not answer JSON"
  done
}

# shellcheck disable=SC2086  # word-split on purpose: newline-separated digit ids
fetch_all get_relations $epics $features
# shellcheck disable=SC2086
fetch_all get_item $stories

# Children, per parent, through the hierarchy (never the component field).
hierarchy="$(for p in $epics $features; do
  f="$work/get_relations/$p.json"; [ -s "$f" ] || continue
  jq -c --argjson p "$p" "{parent: \$p, children: [($children_jq) | tostring | select(test(\"^[0-9]{1,12}\$\")) | tonumber] | unique}" "$f" \
    || exit 1
done | jq -cs '.')" || die 65 "a relation set could not be projected"

# Per Story: change date and component, projected from get_item.
story_meta="$(for s in $stories; do
  f="$work/get_item/$s.json"; [ -s "$f" ] || continue
  jq -c --argjson id "$s" --arg f "$comp_field" "{id: \$id} + ($item_jq)" "$f" || exit 1
done | jq -cs '.')" || die 65 "a work item could not be projected"

# Stories scanned for markers: this component's (where the board stamps one),
# changed inside the window (no change date on the platform: all of them).
cutoff="$(jq -rn --argjson d "$since" 'now - ($d * 86400) | strftime("%Y-%m-%dT%H:%M:%SZ")')"
recent="$(jq -r --argjson scoped "$scoped" --arg c "$component" --arg cut "$cutoff" '
  .[] | select($scoped == 0 or ((.component // "") | tostring) == $c)
  | select(.changed == null or ((.changed | tostring) >= $cut)) | .id' <<<"$story_meta")"
# shellcheck disable=SC2086
fetch_all get_comments $recent

# --- forge ---------------------------------------------------------------------
# forge.env through the forge port's own loader. No forge.env: PRs are not read
# and the page says so. A forge.env that does not load is a config error.
forge_platform="" repo_url="" merged='[]' open='[]' forge_note=""
forge_loader="$boards_dir/../forge/load-config.sh"
forge_cfg="${FORGE_CONFIG:-$top/forge.env}"
if [ ! -f "$forge_cfg" ]; then
  forge_note="no forge.env: pull requests were not read"
elif [ ! -f "$forge_loader" ]; then
  forge_note="the forge port's loader is not installed: pull requests were not read"
else
  ffields=()
  # shellcheck disable=SC2016  # the inner script expands its OWN variables
  while IFS= read -r -d '' f; do ffields+=("$f"); done < <(
    cd "$top" && bash -c '
      . "$1" >/dev/null 2>&1 || exit 0
      printf "%s\0" "${FORGE_PLATFORM:-}" "${FORGE_GITHUB_OWNER:-}" "${FORGE_GITHUB_REPO:-}" OK' \
      _ "$forge_loader" </dev/null 2>/dev/null)
  if [ "${#ffields[@]}" -ne 4 ] || [ "${ffields[3]}" != OK ]; then
    die 65 "forge.env could not be loaded through the forge port's loader"
  fi
  forge_platform="${ffields[0]}"
  if [ "$forge_platform" = github ]; then
    fo="${ffields[1]}" fr="${ffields[2]}"
    [[ "$fo/$fr" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || die 65 "forge.env names a GitHub owner/repo that is not a plain name"
    repo_url="https://github.com/$fo/$fr"
    command -v "$GH" >/dev/null 2>&1 || die 65 "gh is required to read pull requests from GitHub"
    merged="$(gh pr list --repo "$fo/$fr" --state merged --limit 100 --json number,title,mergedAt,url </dev/null 2>"$work/gh.err")" \
      || { sed 's/^/  gh: /' "$work/gh.err" | head -5 >&2; die 65 "merged pull requests could not be read from $fo/$fr"; }
    open="$(gh pr list --repo "$fo/$fr" --state open --limit 100 --json number,title,url,headRefName,statusCheckRollup </dev/null 2>"$work/gh.err")" \
      || { sed 's/^/  gh: /' "$work/gh.err" | head -5 >&2; die 65 "open pull requests could not be read from $fo/$fr"; }
    jq -e 'type == "array" and all(.[]; (.number | type) == "number")' <<<"$merged" >/dev/null 2>&1 \
      || die 65 "gh did not answer a JSON array of merged pull requests"
    jq -e 'type == "array" and all(.[]; (.number | type) == "number")' <<<"$open" >/dev/null 2>&1 \
      || die 65 "gh did not answer a JSON array of open pull requests"
  else
    forge_note="forge '$forge_platform' is not GitHub: pull requests were not read"
  fi
fi
[ -z "$forge_note" ] || echo "collect.sh: note: $forge_note" >&2

# --- batch markers -------------------------------------------------------------
# PR numbers come from this repository's pull-request URLs in the same comments
# (§ Write-back puts the PR URL in a comment of its own). Without a known
# repository URL, any .../pull/<n> is taken, and rendered as text only.
markers="$(for s in $recent; do
  f="$work/get_comments/$s.json"; [ -s "$f" ] || continue
  jq -c --argjson id "$s" --arg base "$repo_url" '
    [.[]? | (.text // "") | tostring] as $t
    | ($t | map(gsub("<[^>]*>"; "") | gsub("\\A\\s+|\\s+\\z"; "")
          | capture("\\A\\[drain-batch\\] (?<batch>drain-(?<ts>[0-9]{8}T[0-9]{6}Z)(-[A-Za-z0-9._-]{1,64})?) (?<outcome>claimed|delivered|rejected|blocked)\\z")?)) as $m
    | ($t | map(if $base == "" then [scan("https?://[^ \"<>)]+/pull/([0-9]{1,9})")]
                else [scan(($base | gsub("[.]"; "\\.")) + "/pull/([0-9]{1,9})")] end)
          | flatten | map(tonumber) | unique) as $prs
    | $m[] | {id: $id, batch, ts, outcome, prs: $prs}' "$f" || exit 1
done | jq -cs '.')" || die 65 "the comments could not be read for batch markers"

# --- repository ----------------------------------------------------------------
branch="$(git -C "$top" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null </dev/null)"
branch="${branch#origin/}"
if [ -n "$branch" ]; then
  sha="$(git -C "$top" rev-parse --short "origin/$branch" 2>/dev/null </dev/null)"
else
  branch="$(git -C "$top" rev-parse --abbrev-ref HEAD 2>/dev/null </dev/null)"
  sha="$(git -C "$top" rev-parse --short HEAD 2>/dev/null </dev/null)"
fi
count() { find "$top/$1" -maxdepth "$2" "${@:3}" 2>/dev/null | wc -l | tr -d ' '; }

# --- assemble ------------------------------------------------------------------
tmp_out="$(mktemp "$out_dir/.snapshot.XXXXXX")" || die 65 "cannot write beside --out"
printf '%s\n' "$listed" >"$work/items.json"
printf '%s\n' "$hierarchy" >"$work/hierarchy.json"
printf '%s\n' "$story_meta" >"$work/meta.json"
printf '%s\n' "$markers" >"$work/markers.json"
printf '%s\n' "$merged" >"$work/merged.json"
printf '%s\n' "$open" >"$work/open.json"
jq -n \
  --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg platform "$platform" \
  --arg component "$component" --argjson scoped "$scoped" \
  --arg item_url_base "$item_url_base" --arg repo_url "$repo_url" \
  --arg forge_platform "$forge_platform" --arg forge_note "$forge_note" \
  --arg branch "$branch" --arg sha "$sha" --argjson nbatches "$batches" \
  --arg epic "$wit_epic" --arg feature "$wit_feature" --arg story "$wit_story" \
  --arg dep "$st_deployed" --arg rel "$st_released" \
  --argjson agents "$(count home/agents 1 -name '*.md')" \
  --argjson hooks "$(count home/hooks 1 -name '*.sh')" \
  --argjson skills "$(count home/skills 1 -mindepth 1 -type d)" \
  --argjson suites "$(count tests 9 -name '*.bats')" \
  --slurpfile items "$work/items.json" --slurpfile hier "$work/hierarchy.json" \
  --slurpfile meta "$work/meta.json" --slurpfile markers "$work/markers.json" \
  --slurpfile merged "$work/merged.json" --slurpfile open "$work/open.json" '
  def nn: if . == "" then null else . end;
  $items[0] as $items | $hier[0] as $hier | $meta[0] as $meta
  | ($items | map({key: (.id | tostring), value: .}) | from_entries) as $I
  | ($meta | map({key: (.id | tostring), value: .}) | from_entries) as $M
  | def kids($p): ([$hier[] | select(.parent == $p) | .children[]]);
    def counts: group_by(.state) | map({key: .[0].state, value: length}) | from_entries;
    def feat($f): $f + {stories: ([kids($f.id)[] | ($I[tostring] // empty) | select(.type == $story)] | counts)};
    ([$items[] | select(.type == $epic) | kids(.id)[]]) as $under_epic
  | ([$hier[] | .children[]] | unique) as $parented
  | def in_component: $scoped == 0 or ((($M[.id | tostring].component) // "") | tostring) == $component;
    ($markers[0] | group_by(.batch) | map({
        batch: .[0].batch,
        started: .[0].ts,
        items: (group_by(.id) | map({
          id: .[0].id,
          title: ($I[(.[0].id | tostring)].title // null),
          state: ($I[(.[0].id | tostring)].state // null),
          outcome: ([.[].outcome] | if index("delivered") then "delivered" elif index("rejected") then "rejected"
                                     elif index("blocked") then "blocked" else "claimed" end),
          prs: ([.[].prs[]] | unique)}))})
      | sort_by(.started) | reverse) as $allb
  | {
    generated_at: $at,
    board: {platform: $platform, component: ($component | nn), item_url_base: ($item_url_base | nn),
            types: {epic: $epic, feature: $feature, story: $story}},
    forge: {platform: ($forge_platform | nn), repo_url: ($repo_url | nn), note: ($forge_note | nn)},
    done_states: ([$dep, $rel, "Closed", "Resolved", "Done"] | map(select(. != "")) | unique),
    default_branch: ($branch | nn), main_sha: ($sha | nn),
    inventory: {agents: $agents, hooks: $hooks, skills: $skills, test_suites: $suites},
    epics: [$items[] | select(.type == $epic) | . as $e
      | $e + {features: [kids($e.id)[] | ($I[tostring] // empty) | select(.type == $feature) | feat(.)]}],
    features_without_epic: [$items[] | select(.type == $feature) | select(.id as $id | $under_epic | index($id) | not) | feat(.)],
    unparented_stories: ([$items[] | select(.type == $story) | select(in_component)
                          | select(.id as $id | $parented | index($id) | not)] | counts),
    batches: $allb[:$nbatches],
    batches_seen: ($allb | length),
    merged_prs: ($merged[0] | map({number, title: (.title // "" | tostring), mergedAt}) | sort_by(.mergedAt) | reverse | .[:60]),
    open_prs: ($open[0] | map({number, title: (.title // "" | tostring), headRefName,
          checks: ([.statusCheckRollup[]? | (.conclusion // .state // .status // "PENDING") | tostring | ascii_upcase]
                   | if length == 0 then "none"
                     elif any(. == "FAILURE" or . == "ERROR" or . == "CANCELLED" or . == "TIMED_OUT") then "failing"
                     elif all(. == "SUCCESS" or . == "SKIPPED" or . == "NEUTRAL") then "passing"
                     else "pending" end)}))
  }' >"$tmp_out" || die 65 "the snapshot could not be assembled"
mv -f "$tmp_out" "$out" || die 65 "the snapshot could not be moved into place"
tmp_out=""
echo "collect.sh: snapshot written: $(jq '.epics | length' "$out") Epics, $(jq '[.batches[]] | length' "$out") batches, $(jq '.merged_prs | length' "$out") merged PRs" >&2
exit 0
