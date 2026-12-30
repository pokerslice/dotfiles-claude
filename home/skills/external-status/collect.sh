#!/usr/bin/env bash
# collect.sh — gather the facts an external status page is built from, as ONE
# JSON snapshot. The /external-status skill's fact layer (SKILL.md § 1).
# DEFERRED: AB#770 — CI's lint-shell.sh does not cover home/skills/**; shellcheck this file by hand until it does.
#
#   collect.sh --repo <dir> --out <snapshot.json> [--batches N] [--since-days D]
#     --repo        the project repository (its board.env / forge.env are read)
#     --out         where the snapshot goes. Any file already there is removed
#                   as soon as the arguments are checked, and the new snapshot is
#                   written to a temporary file beside it and moved into place
#                   only when every read worked: a failed run leaves NO snapshot,
#                   neither a partial one nor the previous run's.
#     --batches     how many most-recent drain batches to detail (default 5)
#     --since-days  only Stories changed in this window are scanned for batch
#                   markers (default 60)
#
# WHY A SCRIPT AND NOT THE AGENT. Every number on the page is computed from this
# snapshot by render.py, so the snapshot has to be the board's and the forge's
# own answer, read the same way on every run. A page that guesses is worse than
# no page: any read that does not work stops the run with no snapshot.
#
# READ-ONLY, AND PLATFORM-NEUTRAL. Board reads go only through the board port's
# functions (docs/board-port.md): `list_items <type>` for each of the process
# profile's Epic, Feature and Story types, then per item `get_item` and/or
# `get_relations` (what each platform's projection needs, see below), and
# `get_comments` per recent Story (the `[drain-batch]` markers). Type names and
# the component field come from the board's process profile, and the board's
# coordinates from board.env, both through the port's OWN loaders
# (load-config.sh, load-process.sh), so this asks the board for exactly what
# the port would and never sources board.env or forge.env itself. Forge reads
# are the forge port's `list_proposals` (docs/forge-port.md), see FORGE READS
# below; this file calls no vendor CLI. Nothing is written anywhere but the
# snapshot and a private temporary directory.
#   * The mock board gets BOARD_DRY_RUN=1, as scripts/governance-promotion.sh
#     does: its one write-on-read (upgrading an older board's vocabulary) then
#     happens in memory only. A live adapter never gets it — its list reads
#     answer [] under it without reading the board.
#   * The port returns each platform's own document, so the hierarchy, the
#     change date and the component are projected per platform below. An
#     unknown platform has no projection and stops the run (65).
#   * Feature and Epic progress count their Stories through hierarchy links,
#     never by asking the board for this component's Stories: those filed before
#     create_item stamped the component (AB#665) carry none and would otherwise
#     vanish.
#   * SCOPE. On a board that stamps a component (azuredevops, or mock with
#     AZDO_COMPONENT set) list_items is project-wide, so it answers other
#     components' items too. Each item is judged by its OWN component field:
#       - set to ANOTHER, non-empty value: dropped — except an Epic or Feature
#         that is an ancestor (through the hierarchy) of a Story or Feature
#         whose field is this component, which is kept;
#       - empty or absent: KEPT as this component's (most Epics, Features and
#         older Stories predate create_item stamping the component, AB#665),
#         and each such Epic and Feature carries `component_stamped: false`
#         so the page counts them in one note;
#       - this component: kept.
#     Dropped means: no Epic or Feature on the page, no batch-marker scan, not
#     counted as an unparented Story, and not in the progress of a kept Epic or
#     Feature above it. One rule scopes both views of a kept item: its progress
#     counts and the delivery facts (parented_stories) hold the same Stories,
#     those that do not name another component. How many were left out of a kept
#     item's progress is recorded on it (other_component_stories, a count only),
#     so the page never takes them for no Stories at all. It is null, not known,
#     where the reads do not show every child: hier_all below is false, or a
#     child is one list_items did not answer (another project's, or of a type
#     not asked for). An unstamped Epic or Feature inherits nothing from its
#     ancestors: one under another component's Epic is still kept (an unstamped
#     Feature there is listed as without an Epic on the page). One step of
#     inheritance applies to Stories only: an unstamped Story whose Epic and
#     Feature parents are ALL another component's is left to that component, out
#     of the work outside the Epics and the delivery facts, and only counted
#     (left_to_other_component). DEFERRED: AB#805 (see the rules in the assembly
#     below).
#     On github the repository is the component, nothing is dropped, and
#     `component_stamped` is null: the adapter itself answers only the
#     configured repository's issues from a Project that holds several.
#
# ONE PROCESS, BOUNDED FAN-OUT. The port is sourced ONCE, in a subshell in the
# project repository, and every board read is a call to its functions — never a
# fresh `bash port.sh` per read, which paid the port's start-up and (on Azure
# DevOps) an `az account get-access-token` per call. The three list_items calls
# run in that shell, so the adapter resolves its identity once and caches it;
# the per-item reads then fan out to at most 8 background workers forked from
# it, which inherit the resolved identity. Each read runs in its own subshell
# with errexit on (exactly as `bash port.sh <op>` would) and writes its answer,
# stderr and exit status to files of its own. A worker that fails, or a fan-out
# that leaves any requested read without a recorded answer (or records one
# nobody asked for), stops the run (65): no partial snapshot. The worker is the
# named function _es_read_stripe, defined before the port is sourced, so a test
# port can replace it with one that does nothing and prove that check.
#   An adapter's `trap ... RETURN` re-fires when the function that called it
#   returns, naming that caller's variables; so the in-shell list_items calls
#   run from a function that shadows the names the adapters' traps use, and
#   clear the trap straight after.
#
# Board and forge text (titles, comments) is UNTRUSTED. It is carried as JSON
# string data and never evaluated; render.py escapes every string it prints.
# Markers match the anchored grammar of drain references/board-ops.md
# § Batch outcome markers, so prose that mentions a marker counts for nothing.
# A PR URL in a Story's comments is attributed to the batch whose marker it
# follows on that Story (up to the next batch's marker), never to every batch
# the Story was in.
#
# Overrides (tests, development). Each must be an ABSOLUTE path when set
# (FORGE_CONFIG too, the forge port's own override, which this checks for
# existence): the board and forge reads run after a `cd` into the project
# repository, so a relative path would be checked against one directory and
# used in another. The private temporary directory is made absolute for the
# same reason.
#   EXTERNAL_STATUS_BOARD  the board port to source (default: the projected
#                          ~/.claude/boards/port.sh). Its directory must hold
#                          the port's load-config.sh and load-process.sh.
#   EXTERNAL_STATUS_FORGE  the forge port to run (default: the projected
#                          ~/.claude/forge/port.sh). Its directory must hold
#                          the port's load-config.sh, which reads forge.env.
#
# FORGE READS. The two pull-request lists are `list_proposals` through the forge
# port, run in the project repository: merged ones by merge date (the six weeks
# the page shows, --merged-since, without check results: --no-checks) and open
# ones with each one's check verdict, which the port computes. The port says
# whether a list was truncated (more than --limit, or possibly more), and that
# is carried so the page can say so. PRs from forks (is_cross_repository, which
# must be a boolean) are dropped. A forge that cannot list proposals (the port's
# exit 2 with its not-supported line, e.g. Azure DevOps) is a note: the page is
# built from the board and says the PRs were not read. Any other port failure
# stops the run (65). A mock forge reads a private copy of its state file,
# since its reads write to it (see the forge section).
#
# Progress goes to stderr, one `collect.sh:` line per phase with its counts.
#
# Exit codes:
#   0   snapshot written to --out
#   2   the board adapter does not support a read this needs (port exit 2 —
#       UNSUPPORTED; on a legacy-exit2 adapter also any failure: read the
#       `port:` lines above the message). The op and the platform are named.
#       No snapshot. (A forge that cannot list proposals is NOT this: it is a
#       note, and the run goes on.)
#   64  usage error
#   65  configuration, an unreachable or DRY-RUN board, an empty board, an
#       unreadable forge (any forge port failure, an exit 2 without the port's
#       not-supported line included), an incomplete fan-out, a read answering
#       the wrong JSON shape, a relative override, or a missing tool. No snapshot.
set -uo pipefail

usage() { echo "usage: collect.sh --repo <dir> --out <snapshot.json> [--batches N] [--since-days D]" >&2; exit 64; }
# die <code> <message>. Inside the board-read subshell it also leaves a mark,
# so the parent knows the message was already printed.
die() {
  echo "collect.sh: $2" >&2
  [ -z "${work:-}" ] || [ -z "${es_in_reader:-}" ] || : >"$work/died"
  exit "$1"
}
progress() { echo "collect.sh: $*" >&2; }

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
[ ! -d "$out" ] || die 64 "--out is a directory"
# From here on, whatever happens, no earlier run's snapshot is left to publish.
rm -f -- "$out" || die 65 "the previous snapshot at --out could not be removed"
type -P jq >/dev/null 2>&1 || die 65 "jq is required"
# Every jq here runs without the user's ~/.jq (AB#1054): see home/hooks/jq-neutral.sh,
# reached through the projection symlink (the kernel resolves the path).
# shellcheck source=/dev/null
[ ! -f "$(dirname -- "${BASH_SOURCE[0]}")/../../hooks/jq-neutral.sh" ] \
  || . "$(dirname -- "${BASH_SOURCE[0]}")/../../hooks/jq-neutral.sh"
# "Installed" is the neutral jq RUNNING, after the source (AB#1054).
{ type -P jq >/dev/null 2>&1 && jq -n true >/dev/null 2>&1; } || die 65 "jq is required (the jq on PATH does not run with HOME=/dev/null)"

for ov in EXTERNAL_STATUS_BOARD EXTERNAL_STATUS_FORGE FORGE_CONFIG; do
  if [ -n "${!ov:-}" ]; then
    case "${!ov}" in /*) ;; *) die 65 "$ov must be an absolute path" ;; esac
  fi
done

top="$(cd -P -- "$repo" 2>/dev/null && pwd -P)" || die 64 "--repo could not be entered"
if t="$(git -C "$top" rev-parse --show-toplevel 2>/dev/null </dev/null)" && [ -n "$t" ]; then top="$t"; fi

port="${EXTERNAL_STATUS_BOARD:-$HOME/.claude/boards/port.sh}"
[ -f "$port" ] || die 65 "the board port is missing: $port"
boards_dir="$(cd -P -- "$(dirname -- "$port")" && pwd -P)" || die 65 "the board port's directory could not be entered"
for lf in load-config.sh load-process.sh; do
  [ -f "$boards_dir/$lf" ] || die 65 "the board port's $lf is missing beside it"
done
# The forge port is RUN (`bash port.sh list_proposals`), never sourced: two
# reads need no shared identity, and a run cannot replace this file's functions.
# An explicit override must exist; the default may be absent (no PRs, a note).
forge_port="${EXTERNAL_STATUS_FORGE:-$HOME/.claude/forge/port.sh}"
[ -z "${EXTERNAL_STATUS_FORGE:-}" ] || [ -f "$forge_port" ] || die 65 "the forge port named by EXTERNAL_STATUS_FORGE is missing: $forge_port"

work="$(mktemp -d "${TMPDIR:-/tmp}/external-status.XXXXXX")" || die 65 "cannot create a temporary directory"
work="$(cd -P -- "$work" && pwd -P)" || die 65 "the temporary directory could not be entered"
tmp_out=""
# shellcheck disable=SC2329  # invoked by the EXIT trap
cleanup() { rm -rf "$work"; [ -z "$tmp_out" ] || rm -f "$tmp_out"; }
trap cleanup EXIT

# --- board context: the port's own loaders, in a subshell, in the repo --------
# NUL-separated: a board.env value may hold any byte but NUL.
# What load-process.sh sets is always the profile's, so each such name is unset
# first: one exported by the calling shell (another project's, say) must not pass
# for the answer of a loader that does not set it. The board.env names stay: for
# those the environment wins by contract (load-config.sh § Precedence), and the
# port read below follows the same rule.
fields=()
# shellcheck disable=SC2016  # the inner script expands its OWN variables
while IFS= read -r -d '' fv; do fields+=("$fv"); done < <(
  cd "$top" && bash -c '
    unset WIT_EPIC WIT_FEATURE WIT_STORY FIELD_TARGET_COMPONENT_ID STATE_STORY_DEPLOYED STATE_STORY_RELEASED \
      STATES_STORY_OPEN_JSON STATES_STORY_ACTIVE_JSON STATES_STORY_REMOVED_JSON
    . "$1/load-config.sh" >/dev/null 2>&1 || exit 0
    . "$1/load-process.sh" >/dev/null 2>&1 || exit 0
    printf "%s\0" "${BOARD_PLATFORM:-azuredevops}" "${WIT_EPIC:-}" "${WIT_FEATURE:-}" "${WIT_STORY:-}" \
      "${FIELD_TARGET_COMPONENT_ID:-}" "${STATE_STORY_DEPLOYED:-}" "${STATE_STORY_RELEASED:-}" \
      "${AZDO_ORG:-}" "${AZDO_PROJECT:-}" "${AZDO_COMPONENT:-}" "${GITHUB_OWNER:-}" "${GITHUB_REPO:-}" \
      "${STATES_STORY_OPEN_JSON:-}" "${STATES_STORY_ACTIVE_JSON:-}" "${STATES_STORY_REMOVED_JSON:-}" OK' \
    _ "$boards_dir" </dev/null 2>/dev/null)
if [ "${#fields[@]}" -ne 16 ] || [ "${fields[15]}" != OK ]; then
  die 65 "the board's configuration (board.env) or process profile could not be loaded through the port's loaders"
fi
platform="${fields[0]}" wit_epic="${fields[1]}" wit_feature="${fields[2]}" wit_story="${fields[3]}"
comp_field="${fields[4]}" st_deployed="${fields[5]}" st_released="${fields[6]}"
azdo_org="${fields[7]}" azdo_project="${fields[8]}" component="${fields[9]}"
gh_owner="${fields[10]}" gh_repo="${fields[11]}"
# The Story state lists are the loader's one-line JSON arrays.
st_open="${fields[12]}" st_active="${fields[13]}" st_removed="${fields[14]}"
for v in "$st_open" "$st_active" "$st_removed"; do
  jq -en --argjson v "$v" '$v | type == "array"' >/dev/null 2>&1 \
    || die 65 "the board port's load-process.sh names no Story state lists (an older board port?)"
done
[[ "$platform" =~ ^[a-z0-9][a-z0-9_-]*$ ]] || die 65 "board.env names a BOARD_PLATFORM that is not an adapter name"
for v in "$wit_epic" "$wit_feature" "$wit_story"; do
  [ -n "$v" ] || die 65 "the process profile names no Epic, Feature or Story type"
done

# The mock by name or by FILE (an alias of mock.sh is the mock too).
dry=""
if [ "$platform" = mock ] || [ "$boards_dir/$platform.sh" -ef "$boards_dir/mock.sh" ]; then dry=1; fi

# Per-platform projections of the port's platform-specific documents.
#   hier_op     the read whose answer holds an Epic's or Feature's children
#   children_jq that answer -> its child ids
#     azuredevops  get_item: the work item ($expand=relations, the SAME request
#                  get_relations makes) — so one read per Epic/Feature gives the
#                  children AND the component. Hierarchy-Forward = a child.
#     mock         get_relations: {type:"Parent", id} on X means X is the
#                  Parent of id.
#     github       get_relations: {type:"Child", number} is a sub-issue.
#   hier_all    whether that answer names EVERY child the board links there.
#               false for github: the adapter leaves out sub-issues in other
#               repositories and its answer does not show that it did, so this
#               cannot be read from the data and is declared with the projection.
#   item_jq     get_item -> {changed, state_changed, component}; $f is jq's,
#               bound at the call. changed is the last change of any kind;
#               state_changed the date the item entered its current state, where
#               the board records one (null otherwise). Empty: the platform's
#               get_item carries none of them, so it is not read (no platform
#               today; delivery_dates is then false).
# shellcheck disable=SC2016
case "$platform" in
  azuredevops)
    hier_op=get_item
    children_jq='(.relations // []) | if type == "array" then .[] else error("relations is not an array") end
      | select(.rel == "System.LinkTypes.Hierarchy-Forward") | (.url // "") | split("/") | last'
    hier_all=true
    item_jq='{changed: (.fields["System.ChangedDate"] // null),
              state_changed: (.fields["Microsoft.VSTS.Common.StateChangeDate"] // null),
              component: (.fields[$f] // null)}'
    scoped=1
    item_url_base="$(jq -rn --arg o "$azdo_org" --arg p "$azdo_project" \
      '"https://dev.azure.com/\($o | @uri)/\($p | @uri)/_workitems/edit/"')" ;; # board-port-access-ok: a display link only, never fetched
  mock)
    hier_op=get_relations
    children_jq='.[]? | select(.type == "Parent") | .id'
    hier_all=true
    item_jq='{changed: (.changed // null), state_changed: (.state_changed // null), component: (.fields[$f] // null)}'
    scoped=0; [ -z "$component" ] || scoped=1
    item_url_base="" ;;
  github)
    hier_op=get_relations
    children_jq='.[]? | select(.type == "Child") | .number'
    hier_all=false
    # get_item answers state_changed (when the Delivery State value was last
    # set) and no change date, so every Story is scanned for markers; the
    # repository is the component, so none is read.
    item_jq='{changed: (.changed // null), state_changed: (.state_changed // null), component: null}'
    scoped=0
    component="$gh_owner/$gh_repo"
    item_url_base="$(jq -rn --arg o "$gh_owner" --arg r "$gh_repo" '"https://github.com/\($o | @uri)/\($r | @uri)/issues/"')" ;;
  *)
    die 65 "no hierarchy projection for board platform '$platform' (supported: azuredevops, github, mock)" ;;
esac
[ "$scoped" -eq 0 ] || [ -n "$comp_field" ] || die 65 "the process profile names no component field"

# --- port outcomes -------------------------------------------------------------
# outcome <op> <rc> <errfile>: stop the run unless the read worked.
outcome() {
  local op="$1" rc="$2" err="$3"
  if grep -qF '[DRY-RUN]' "$err" 2>/dev/null; then
    sed 's/^/  port: /' "$err" | head -5 >&2
    die 65 "the board is in DRY-RUN (no usable identity) on platform '$platform': no data, no page"
  fi
  case "$rc" in
    0) return 0 ;;
    2) sed 's/^/  port: /' "$err" 2>/dev/null | head -5 >&2
       die 2 "the '$platform' board adapter does not support $op (port exit 2: UNSUPPORTED; on a legacy-exit2 adapter this may also be a failure, see the port: lines above)" ;;
    *) sed 's/^/  port: /' "$err" 2>/dev/null | head -5 >&2
       die 65 "the board could not be read: $op failed on platform '$platform' (port exit $rc)" ;;
  esac
}

# --- the fan-out worker (see ONE PROCESS, BOUNDED FAN-OUT) ---------------------
# _es_read_stripe <w> <par> <pairs-file>: every <par>-th "<op> <id>" line of the
# file, starting at line <w>, read through the port and recorded under
# $work/<op>/<id>.{json,err,rc}. Each read is its own errexit subshell, so the
# adapter behaves as under `bash port.sh <op> <id>`.
_es_read_stripe() {
  local es_w="$1" es_par="$2" es_list="$3" es_i=0 es_op es_id
  set +e
  while read -r es_op es_id; do
    if [ $((es_i % es_par)) -eq "$es_w" ]; then
      ( set -e; "$es_op" "$es_id" ) >"$work/$es_op/$es_id.json" 2>"$work/$es_op/$es_id.err" </dev/null
      printf '%s\n' "$?" >"$work/$es_op/$es_id.rc"
    fi
    es_i=$((es_i + 1))
  done <"$es_list"
  return 0
}

# fetch_all <pairs-file> <label>: run every "<op> <id>" read in the file, at
# most 8 at a time; then require one recorded answer per requested read and no
# other, and every answer a success of the op's documented shape: get_item ONE
# object for that id, get_relations and get_comments ONE array (of objects). A
# `{}` or an empty answer would otherwise project to "no children, no
# component, no markers" and quietly shrink the page. Exit 1 on an id that
# list_items just named is an incomplete read too, not "the item is gone": the
# item is still in the lists, and a bare errexit `exit 1` inside an adapter
# (an unchecked mktemp, say) answers the same; a false page is worse than a
# rare 404 between the list and the read.
fetch_all() {
  local es_list="$1" es_label="$2" es_n es_par es_k es_p es_pids="" es_failed=0 es_op es_id es_rc es_have es_shape es_t0="$SECONDS"
  sort -u -o "$es_list" "$es_list"
  es_n="$(wc -l <"$es_list" | tr -d ' ')"
  [ "$es_n" -gt 0 ] || return 0
  es_par=8; [ "$es_n" -ge "$es_par" ] || es_par="$es_n"
  progress "board: $es_label: $es_n reads, $es_par in parallel"
  while read -r es_op _; do mkdir -p "$work/$es_op"; done <"$es_list"
  for ((es_k = 0; es_k < es_par; es_k++)); do
    _es_read_stripe "$es_k" "$es_par" "$es_list" &
    es_pids="$es_pids $!"
  done
  for es_p in $es_pids; do wait "$es_p" || es_failed=1; done
  [ "$es_failed" -eq 0 ] || die 65 "$es_label: a parallel read worker failed: no partial snapshot"
  es_have=0
  while read -r es_op es_id; do
    [ -f "$work/$es_op/$es_id.rc" ] || die 65 "$es_label: no answer was recorded for $es_op $es_id: no partial snapshot"
  done <"$es_list"
  while read -r es_op; do
    es_have=$((es_have + $(find "$work/$es_op" -name '*.rc' | wc -l)))
  done < <(cut -d' ' -f1 "$es_list" | sort -u)
  [ "$es_have" -eq "$es_n" ] || die 65 "$es_label: $es_have answers were recorded for $es_n requested reads: no partial snapshot"
  while read -r es_op es_id; do
    es_rc="$(cat "$work/$es_op/$es_id.rc")"
    if [ "$es_rc" = 1 ]; then
      sed 's/^/  port: /' "$work/$es_op/$es_id.err" 2>/dev/null | head -5 >&2
      die 65 "$es_op $es_id answered exit 1 for an item list_items named: an incomplete read, no partial snapshot"
    fi
    outcome "$es_op $es_id" "$es_rc" "$work/$es_op/$es_id.err"
    # shellcheck disable=SC2016  # $id is jq's, bound with --arg below
    case "$es_op" in
      get_item) es_shape='length == 1 and (.[0] | type == "object" and (((.id // .number) | tostring) == $id))' ;;
      *) es_shape='length == 1 and (.[0] | type == "array" and all(.[]; type == "object"))' ;;
    esac
    jq -s -e --arg id "$es_id" "$es_shape" "$work/$es_op/$es_id.json" >/dev/null 2>&1 \
      || die 65 "$es_op $es_id did not answer the op's documented JSON shape: no partial snapshot"
  done <"$es_list"
  progress "board: $es_label: done in $((SECONDS - es_t0))s"
}

# _es_list <wit> -> $work/list.out / list.err, IN this shell (the adapter's
# identity is resolved and cached here). The locals shadow the names the
# adapters' RETURN traps use (f acc ef rf resp response_file relations_file
# rd_relations_file claim_response_file): a re-fired trap sees them empty.
_es_list() {
  # shellcheck disable=SC2034  # shadows only; see above
  local f="" acc="" ef="" rf="" resp="" response_file="" relations_file="" rd_relations_file="" claim_response_file=""
  printf 'list_items %s\n' "'$1'" >"$work/op"
  set -e
  list_items "$1" >"$work/list.out" 2>"$work/list.err" </dev/null
  set +e
  trap - RETURN
}

# The functions the board-read subshell relies on after the port is sourced are
# read-only, so a port (or an adapter it sources) that defines one of these
# names cannot replace it: bash refuses the definition ("readonly function")
# and the collector's own runs. _es_read_stripe stays replaceable (the tests
# replace it to prove fetch_all's checks).
readonly -f die progress outcome fetch_all _es_list

# --- board reads: ONE subshell, the port sourced once, in the project repo -----
# shellcheck disable=SC2030,SC2031  # the subshell's own variables never reach the parent
(
  es_in_reader=1
  cd "$top" || die 65 "--repo could not be entered"
  [ -z "$dry" ] || export BOARD_DRY_RUN=1
  t0="$SECONDS"
  printf 'load the board port\n' >"$work/op"; : >"$work/list.err"
  # shellcheck source=/dev/null
  . "$port" </dev/null 2>"$work/list.err"
  set +e
  progress "board: $platform port loaded; listing $wit_epic, $wit_feature, $wit_story"

  n_list=0
  for wit in "$wit_epic" "$wit_feature" "$wit_story"; do
    n_list=$((n_list + 1))
    _es_list "$wit"
    outcome "list_items '$wit'" 0 "$work/list.err"
    jq -e 'type == "array" and all(.[]; type == "object" and ((.id | tostring) | test("\\A[0-9]{1,12}\\z")))' \
      "$work/list.out" >/dev/null 2>&1 \
      || die 65 "list_items '$wit' did not answer a JSON array of items (unreachable board?)"
    jq -c --arg t "$wit" '[.[] | {id: (.id | tonumber), type: $t, title: (.title // "" | tostring), state: (.state // "" | tostring)}]' \
      "$work/list.out" >"$work/list-$n_list.json" || die 65 "list_items '$wit' could not be projected"
  done
  jq -cs 'add' "$work/list-1.json" "$work/list-2.json" "$work/list-3.json" >"$work/items.json" \
    || die 65 "the item lists could not be joined"
  n_items="$(jq 'length' "$work/items.json")"
  [ "$n_items" -gt 0 ] \
    || die 65 "the board answered no Epics, Features or Stories: indistinguishable from an unreachable or stubbed read; no data, no page"
  progress "board: listed $(jq -r --arg e "$wit_epic" --arg f "$wit_feature" --arg s "$wit_story" '
    "\([.[] | select(.type == $e)] | length) Epics, \([.[] | select(.type == $f)] | length) Features, \([.[] | select(.type == $s)] | length) Stories"' \
    "$work/items.json") in $((SECONDS - t0))s"

  ids_of() { jq -r --arg t "$1" '.[] | select(.type == $t) | .id' "$work/items.json"; }
  parents="$(ids_of "$wit_epic"; ids_of "$wit_feature")"
  stories="$(ids_of "$wit_story")"

  # Which reads the projection needs, per item.
  : >"$work/pairs-1"
  for p in $parents; do
    printf '%s %s\n' "$hier_op" "$p" >>"$work/pairs-1"
    [ "$scoped" -eq 0 ] || [ "$hier_op" = get_item ] || printf 'get_item %s\n' "$p" >>"$work/pairs-1"
  done
  if [ -n "$item_jq" ]; then
    for s in $stories; do printf 'get_item %s\n' "$s" >>"$work/pairs-1"; done
  fi
  fetch_all "$work/pairs-1" "hierarchy and item reads"

  # Children, per parent, through the hierarchy (never the component field).
  # whole: the answer names every child, each by an id that can be read.
  for p in $parents; do
    hf="$work/$hier_op/$p.json"; [ -s "$hf" ] || continue
    jq -c --argjson p "$p" --argjson all "$hier_all" "[($children_jq) | tostring] as \$c | def an_id: test(\"^[0-9]{1,12}\$\");
      {parent: \$p, children: [\$c[] | select(an_id) | tonumber] | unique, whole: (\$all and all(\$c[]; an_id))}" "$hf" \
      || die 65 "the relation set of $p could not be projected"
  done | jq -cs '.' >"$work/hierarchy.json" || die 65 "a relation set could not be projected"

  # Per item read with get_item: change date and component.
  if [ -n "$item_jq" ]; then
    for i in $parents $stories; do
      hf="$work/get_item/$i.json"; [ -s "$hf" ] || continue
      jq -c --argjson id "$i" --arg f "$comp_field" "{id: \$id} + ($item_jq)" "$hf" \
        || die 65 "work item $i could not be projected"
    done | jq -cs '.' >"$work/meta.json" || die 65 "a work item could not be projected"
  else
    echo '[]' >"$work/meta.json"
  fi

  # Stories scanned for markers: all but another component's (where the board
  # stamps one; an empty field is this component's), changed inside the window
  # (no change date on the platform: all of them).
  cutoff="$(jq -rn --argjson d "$since" 'now - ($d * 86400) | strftime("%Y-%m-%dT%H:%M:%SZ")')"
  if [ -n "$item_jq" ]; then
    # Only Stories: meta also holds the Epics and Features read for their component.
    jq -r --argjson scoped "$scoped" --arg c "$component" --arg cut "$cutoff" --arg st "$wit_story" \
      --slurpfile items "$work/items.json" '
      ([$items[0][] | select(.type == $st) | .id]) as $s
      | .[] | select(.id as $i | $s | any(. == $i))
      | select($scoped == 0 or (((.component // "") | tostring) as $v | ($v | test("\\S") | not) or $v == $c))
      | select(.changed == null or ((.changed | tostring) >= $cut)) | .id' \
      "$work/meta.json" >"$work/recent" || die 65 "the recent Stories could not be selected"
  else
    printf '%s\n' "$stories" | sed '/^$/d' >"$work/recent"
  fi
  sed 's/^/get_comments /' "$work/recent" >"$work/pairs-2"
  fetch_all "$work/pairs-2" "comment reads"
  progress "board: all reads done in $((SECONDS - t0))s"
) </dev/null
reader_rc=$?
if [ "$reader_rc" -ne 0 ]; then
  [ -e "$work/died" ] && exit "$reader_rc"
  # The reader exited without a message of its own: a port call ended it
  # (errexit, or the port's own `exit` while it was being sourced).
  outcome "$(cat "$work/op" 2>/dev/null || echo 'a board read')" "$reader_rc" "$work/list.err"
  die 65 "the board reads ended with exit $reader_rc"
fi

# --- forge ---------------------------------------------------------------------
# forge.env through the forge port's own loader (beside the port), and both
# pull-request lists through the port's list_proposals, run in the project
# repository. No forge.env, or no installed forge port: PRs are not read and the
# page says so. A forge.env that does not load is a config error.
# forge_list <state> <limit> <checks 1|0> [<merged-since>] -> the port's
# document in $work/forge-<state>.json. Run in THIS shell (not in a command
# substitution), so its die ends the run. Returns 2 when the forge cannot list
# proposals: a port exit 2 WITH the port's own not-supported line on stderr
# (docs/forge-port.md § Exit vocabulary) — a 2 without it (a syntax error in
# the port, a jq error) is a failure like any other. Any failure is an
# unreadable forge (65). Never a partial list.
forge_unsupported_mark="forge-port: not supported on this platform (exit 2)"
forge_list() {
  local fl_state="$1" fl_limit="$2" fl_checks="$3" fl_since="${4:-}" fl_rc=0 fl_doc fl_shape
  local fl_args=(list_proposals --state "$fl_state" --limit "$fl_limit")
  [ "$fl_checks" = 1 ] || fl_args+=(--no-checks)
  [ -z "$fl_since" ] || fl_args+=(--merged-since "$fl_since")
  fl_doc="$(cd "$top" && "${forge_env[@]}" bash "$forge_port" "${fl_args[@]}" </dev/null 2>"$work/forge.err")" || fl_rc=$?
  if [ "$fl_rc" -eq 2 ] && grep -qxF "$forge_unsupported_mark" "$work/forge.err" 2>/dev/null; then
    sed 's/^/  forge: /' "$work/forge.err" | head -5 >&2
    return 2
  fi
  case "$fl_rc" in
    0) ;;
    *) sed 's/^/  forge: /' "$work/forge.err" | head -5 >&2
       die 65 "$fl_state pull requests could not be read: list_proposals failed on forge platform '$forge_platform' (port exit $fl_rc)" ;;
  esac
  # The checks verdict is the port's vocabulary when asked for, null when not.
  if [ "$fl_checks" = 1 ]; then fl_shape='(.checks | IN("passing", "failing", "pending", "none"))'; else fl_shape='.checks == null'; fi
  jq -e 'type == "object" and (.truncated | type) == "boolean" and (.proposals | type) == "array"
         and all(.proposals[]; type == "object" and (.number | type) == "number"
                 and (.is_cross_repository | type) == "boolean"
                 and '"$fl_shape"')' <<<"$fl_doc" >/dev/null 2>&1 \
    || die 65 "the forge port did not answer a list_proposals document of $fl_state pull requests (each with a number, a boolean is_cross_repository and a checks verdict)"
  printf '%s\n' "$fl_doc" >"$work/forge-$fl_state.json" || die 65 "the $fl_state pull requests could not be kept"
}
forge_platform="" repo_url="" merged='[]' open='[]' forge_note="" merged_trunc=false open_trunc=false
merged_limit=1000 open_limit=200 window_days=42
forge_dir="$(dirname -- "$forge_port")"
forge_loader="$forge_dir/load-config.sh"
forge_cfg="${FORGE_CONFIG:-$top/forge.env}"
# The environment the port runs with: `env` alone, or `env FORGE_MOCK_STATE=<copy>`
# for a mock forge (below).
forge_env=(env)
if [ ! -f "$forge_cfg" ]; then
  forge_note="no forge.env: pull requests were not read"
elif [ ! -f "$forge_port" ] || [ ! -f "$forge_loader" ]; then
  forge_note="the forge port is not installed: pull requests were not read"
else
  ffields=()
  # shellcheck disable=SC2016  # the inner script expands its OWN variables
  while IFS= read -r -d '' fv; do ffields+=("$fv"); done < <(
    cd "$top" && bash -c '
      . "$1" >/dev/null 2>&1 || exit 0
      printf "%s\0" "${FORGE_PLATFORM:-}" "${FORGE_GITHUB_OWNER:-}" "${FORGE_GITHUB_REPO:-}" "${FORGE_MOCK_STATE:-}" OK' \
      _ "$forge_loader" </dev/null 2>/dev/null)
  if [ "${#ffields[@]}" -ne 5 ] || [ "${ffields[4]}" != OK ]; then
    die 65 "forge.env could not be loaded through the forge port's loader"
  fi
  forge_platform="${ffields[0]}"
  [[ "$forge_platform" =~ ^[a-z0-9][a-z0-9_-]*$ ]] || die 65 "forge.env names a FORGE_PLATFORM that is not an adapter name"
  # The repository URL is only a display base for PR links (GitHub's form);
  # on any other forge PR numbers render as text.
  forge_where="forge '$forge_platform'"
  if [ "$forge_platform" = github ]; then
    fo="${ffields[1]}" fr="${ffields[2]}"
    [[ "$fo/$fr" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || die 65 "forge.env names a GitHub owner/repo that is not a plain name"
    repo_url="https://github.com/$fo/$fr"
    forge_where="$fo/$fr"
  fi
  # A MOCK forge (by name, or a file that is the mock) keeps its simulated
  # platform in a state file, and its reads WRITE to it: they log every call
  # there, and create it, seeded, when it is missing. This collector writes
  # nothing but the snapshot, so the mock reads a private COPY in $work: its
  # state file is resolved as the mock resolves it (FORGE_MOCK_STATE from the
  # environment or forge.env, relative to the repository it runs in; else the
  # repository's .claude/mock-forge.json), and when there is none, no PRs are
  # read (a note) rather than one created.
  # A path COMMITTED in forge.env must resolve inside the repository: the
  # collector copies the file and reads it, so a forge.env naming ../../x, an
  # absolute path elsewhere, or a symbolic link out of the tree is a note (no PRs
  # read), not a read of whatever file it names. A path from the ENVIRONMENT is
  # the operator's own choice, and may be anywhere.
  if [ "$forge_platform" = mock ] || [ "$forge_dir/$forge_platform.sh" -ef "$forge_dir/mock.sh" ]; then
    mock_state="${ffields[3]:-.claude/mock-forge.json}"
    case "$mock_state" in /*) ;; *) mock_state="$top/$mock_state" ;; esac
    mock_inside=1
    # DEFERRED: AB#813 — default-mock-path-symlink-note
    if [ -z "${FORGE_MOCK_STATE:-}" ] && { [ -e "$mock_state" ] || [ -L "$mock_state" ]; }; then
      mock_real=""
      if [ ! -L "$mock_state" ]; then
        mock_real="$(cd -P -- "$(dirname -- "$mock_state")" 2>/dev/null && pwd -P)" || mock_real=""
      fi
      case "$mock_real/" in "$top"/*) ;; *) mock_inside=0 ;; esac
    fi
    if [ "$mock_inside" -ne 1 ]; then
      forge_note="the mock forge's state file named by forge.env is not a file inside the repository: pull requests were not read"
    elif [ ! -f "$mock_state" ]; then
      forge_note="the mock forge has no state file: pull requests were not read"
    else
      # DEFERRED: AB#813 — mock-state-copy-toctou
      cp -- "$mock_state" "$work/mock-forge.json" || die 65 "the mock forge's state file could not be copied: $mock_state"
      forge_env=(env "FORGE_MOCK_STATE=$work/mock-forge.json")
    fi
  fi
fi
if [ -n "$forge_platform" ] && [ -z "$forge_note" ]; then
  msince="$(jq -rn --argjson d "$window_days" 'now - ($d * 86400) | strftime("%Y-%m-%d")')"
  progress "forge: reading pull requests merged since $msince and open ones from $forge_where"
  # The merged list without check results: the page does not show them, and on
  # GitHub they are most of the cost of a thousand-PR read.
  forge_rc=0
  forge_list merged "$merged_limit" 0 "$msince" || forge_rc=$?
  [ "$forge_rc" -ne 0 ] || forge_list open "$open_limit" 1 || forge_rc=$?
  if [ "$forge_rc" -eq 2 ]; then
    # Pull requests are supplementary: a forge that cannot list them still gets
    # its board-derived page, which says the PRs were not read.
    forge_note="forge '$forge_platform' cannot list pull requests (list_proposals is not supported there): pull requests were not read"
    rm -f "$work/forge-merged.json" "$work/forge-open.json"
  else
    # In the snapshot's (unchanged) vocabulary; forks are dropped at assembly.
    merged="$(jq -c '[.proposals[] | {number, title, mergedAt: .merged_at, url, headRefName: .head_ref,
                       isCrossRepository: .is_cross_repository}]' "$work/forge-merged.json")" \
      || die 65 "the merged pull requests could not be projected"
    open="$(jq -c '[.proposals[] | {number, title, url, headRefName: .head_ref,
                     isCrossRepository: .is_cross_repository, checks}]' "$work/forge-open.json")" \
      || die 65 "the open pull requests could not be projected"
    merged_trunc="$(jq -r '.truncated' "$work/forge-merged.json")" || die 65 "the merged pull requests could not be projected"
    open_trunc="$(jq -r '.truncated' "$work/forge-open.json")" || die 65 "the open pull requests could not be projected"
    progress "forge: $(jq 'length' <<<"$merged") merged (truncated: $merged_trunc), $(jq 'length' <<<"$open") open (truncated: $open_trunc)"
  fi
fi
[ -z "$forge_note" ] || echo "collect.sh: note: $forge_note" >&2

# --- batch markers -------------------------------------------------------------
# Per Story, its comments in order (by date where every comment has one; the
# port's order otherwise). A marker opens (or continues) that batch on the
# Story; a PR URL belongs to the batch whose marker it follows, until another
# batch's marker. PR numbers come from this repository's pull-request URLs
# (§ Write-back puts the PR URL in a comment of its own); without a known
# repository URL, any .../pull/<n> is taken, and rendered as text only. Comment
# text is capped before the URL scan, and the scan's patterns are anchored or
# bounded, so a hostile comment cannot make it quadratic.
# A marker's timestamp must be a real UTC date-time (1970 or later, a day that
# exists in its month) no more than a day ahead of now. Anyone who can comment
# can write a marker; one with an impossible date would sort first and stop
# the page, so it is DROPPED: read as prose (it neither opens a batch nor
# takes the PR URLs after it), and counted in the progress line. Checked by
# arithmetic, not strptime/mktime: jq 1.6's mktime on macOS applies local DST.
while read -r s; do
  cf="$work/get_comments/$s.json"; [ -s "$cf" ] || continue
  jq -c --argjson id "$s" --arg base "$repo_url" '
    def grammar: "\\A\\[drain-batch\\] (?<batch>drain-(?<ts>[0-9]{8}T[0-9]{6}Z)(-[A-Za-z0-9._-]{1,64})?) (?<outcome>claimed|delivered|rejected|blocked)\\z";
    def real_ts: . as $t | ($t[0:4] | tonumber) as $y | ($t[4:6] | tonumber) as $mo | ($t[6:8] | tonumber) as $d
      | (if $mo == 2 then (if $y % 4 == 0 and ($y % 100 != 0 or $y % 400 == 0) then 29 else 28 end)
         elif ([4, 6, 9, 11] | index($mo)) != null then 30 else 31 end) as $dim
      | $y >= 1970 and $mo >= 1 and $mo <= 12 and $d >= 1 and $d <= $dim
        and ($t[9:11] | tonumber) <= 23 and ($t[11:13] | tonumber) <= 59 and ($t[13:15] | tonumber) <= 59
        and $t <= (now + 86400 | strftime("%Y%m%dT%H%M%SZ"));
    def pr_re: if $base == "" then "https?://[A-Za-z0-9.-]{1,253}(/[A-Za-z0-9._~-]{1,100}){0,8}/pull/([0-9]{1,9})(?![0-9])"
               else ($base | gsub("[.]"; "\\.")) + "/pull/([0-9]{1,9})(?![0-9])" end;
    [.[]? | {text: ((.text // "") | tostring | .[:8192]),
             date: (if (.date | type) == "string" then (.date | sub("\\.[0-9]+"; "")) else null end)}] as $c
    | (if ($c | length) > 0 and all($c[]; .date != null) then ($c | sort_by(.date)) else $c end)
    | reduce .[] as $x ({cur: null, b: {}, dropped: 0};
        ([$x.text | gsub("<[^>]*>"; "") | gsub("\\A\\s+|\\s+\\z"; "") | capture(grammar)?] | .[0]) as $m
        | if $m != null and ($m.ts | real_ts | not) then
            .dropped += 1
          elif $m != null then
            .cur = $m.batch
            | .b[$m.batch] = ((.b[$m.batch] // {batch: $m.batch, ts: $m.ts, outcomes: [], prs: [], last: null})
                | .outcomes += [$m.outcome]
                | .last = ([.last, $x.date] | map(select(. != null)) | max))
          elif .cur != null then
            .b[.cur].prs += ([$x.text | scan(pr_re)] | map(.[-1] | tonumber))
          else . end)
    | (.b[] | {id: $id, batch, ts, outcomes, prs: (.prs | unique), last}),
      (select(.dropped > 0) | {dropped_on: $id, dropped})' "$cf" \
    || die 65 "the comments of $s could not be read for batch markers"
done <"$work/recent" >"$work/markers-raw.json" || die 65 "the comments could not be read for batch markers"
jq -cs '[.[] | select(has("dropped_on") | not)]' "$work/markers-raw.json" >"$work/markers.json" \
  || die 65 "the comments could not be read for batch markers"
n_dropped="$(jq -s '[.[] | .dropped // 0] | add // 0' "$work/markers-raw.json")" \
  || die 65 "the dropped batch markers could not be counted"
progress "markers: $(jq '[.[].batch] | unique | length' "$work/markers.json") batches on $(jq '[.[].id] | unique | length' "$work/markers.json") Stories; $n_dropped marker(s) dropped for an impossible or future date"

# --- repository ----------------------------------------------------------------
branch="$(git -C "$top" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null </dev/null)"
branch="${branch#origin/}"
if [ -n "$branch" ]; then
  sha="$(git -C "$top" rev-parse --short "origin/$branch" 2>/dev/null </dev/null)"
else
  branch="$(git -C "$top" rev-parse --abbrev-ref HEAD 2>/dev/null </dev/null)"
  sha="$(git -C "$top" rev-parse --short HEAD 2>/dev/null </dev/null)"
fi
# DEFERRED: AB#1091 (CR-7) — status-counts-libs-as-hooks
count() { find "$top/$1" -maxdepth "$2" "${@:3}" 2>/dev/null | wc -l | tr -d ' '; }

# --- assemble ------------------------------------------------------------------
tmp_out="$(mktemp "$out_dir/.snapshot.XXXXXX")" || die 65 "cannot write beside --out"
printf '%s\n' "$merged" >"$work/merged.json"
printf '%s\n' "$open" >"$work/open.json"
gen_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
jq -n \
  --arg at "$gen_at" --arg platform "$platform" \
  --arg component "$component" --argjson scoped "$scoped" \
  --arg item_url_base "$item_url_base" --arg repo_url "$repo_url" \
  --arg forge_platform "$forge_platform" --arg forge_note "$forge_note" \
  --argjson merged_trunc "$merged_trunc" --argjson open_trunc "$open_trunc" --argjson window "$window_days" \
  --arg branch "$branch" --arg sha "$sha" --argjson nbatches "$batches" \
  --arg epic "$wit_epic" --arg feature "$wit_feature" --arg story "$wit_story" \
  --arg dep "$st_deployed" --arg rel "$st_released" \
  --argjson active "$st_active" --argjson open_st "$st_open" --argjson removed "$st_removed" \
  --argjson dated "$([ -n "$item_jq" ] && echo true || echo false)" \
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
  | def comp_of($id): (($M[$id | tostring].component) // "") | tostring;
    def stamped($id): comp_of($id) | test("\\S");
    # in_component: the field names this component. foreign: it names another.
    # An empty field is neither, and is kept as this component s (AB#665).
    def in_component($id): $scoped == 0 or comp_of($id) == $component;
    def foreign($id): $scoped == 1 and stamped($id) and comp_of($id) != $component;
    def stamp_flag($id): if $scoped == 0 then null else stamped($id) end;
    # Scope: every Epic and Feature that is not another component s, plus every
    # ancestor of an in-component Story or Feature (fixpoint over the hierarchy).
    # DEFERRED: AB#805 — an unstamped item should inherit the component of its nearest stamped ancestor; today it is kept as ours.
    def ancestors: . as $s
      | ([$hier[] | select(any(.children[]; . as $c | $s | any(. == $c))) | .parent] | unique) as $p
      | ($p - $s) as $new | if ($new | length) == 0 then $s else ($s + $new | unique | ancestors) end;
    ([$items[] | select(.type == $story or .type == $feature) | select(in_component(.id)) | .id] | ancestors) as $reach
  | ([$items[] | select(.type == $epic or .type == $feature)
      | select((foreign(.id) | not) or (.id as $i | $reach | any(. == $i))) | .id]) as $keep
  | ($keep | map({key: tostring, value: true}) | from_entries) as $KEEP
  | def kept: $KEEP[.id | tostring] == true;
    # Each parent s children, looked up once per parent rather than by a scan
    # of the whole hierarchy per call.
    (reduce $hier[] as $h ({}; .[$h.parent | tostring] += $h.children)) as $KIDS
  | ($hier | map({key: (.parent | tostring), value: .whole}) | from_entries) as $WHOLE
  | def kids($p): ($KIDS[$p | tostring] // []);
    def state_of: if . == "" then "(no state)" else . end;
    def counts: map(.state | state_of) | group_by(.) | map({key: .[0], value: length}) | from_entries;
    # Scoped as parented_stories is: a Story naming another component is in neither.
    def stories_of($p): [kids($p)[] | ($I[tostring] // empty) | select(.type == $story) | select(foreign(.id) | not)] | counts;
    # How many Stories under the items $all are left out of the progress of the
    # items $shown among them: each once, a number only (no id, no title). $all
    # also holds an Epic s Features that are another component s and so not on
    # the page, or an Epic with only those would look like one with no Stories.
    # null, not known, unless every child of every item in $all is one that
    # list_items answered: of any other child, type and component are not known.
    def children_known($p): $WHOLE[$p | tostring] == true and all(kids($p)[]; $I[tostring] != null);
    def left_out($all; $shown):
      def under: [.[] | kids(.)[] | ($I[tostring] // empty) | select(.type == $story) | .id] | unique;
      if all($all[]; children_known(.))
      then ($all | under) - ($shown | under | map(select(foreign(.) | not))) | length
      else null end;
    # component_own: the item s field names THIS component (null on a board
    # that stamps none). Only then is its board title this component s to show.
    def own_flag($id): if $scoped == 0 then null else comp_of($id) == $component end;
    def feat($f): $f + {component_stamped: stamp_flag($f.id), component_own: own_flag($f.id), stories: stories_of($f.id),
                       other_component_stories: left_out([$f.id]; [$f.id])};
    # A Story s date field $k, to the second, or null when the board has none,
    # one of another shape, or one more than a day after this snapshot (the
    # batch-marker rule): only a dated Story can be placed in a window.
    ($at | fromdateiso8601 + 86400 | todate) as $ahead
  | def date_of($id; $k): ($M[$id | tostring][$k] // null)
      | if type == "string" and test("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]+)?Z\\z")
        then sub("\\.[0-9]+"; "") | if . <= $ahead then . else null end else null end;
    def dates($id): {changed: date_of($id; "changed"), state_changed: date_of($id; "state_changed")};
    # The kind of a Story outside the Epics, from the title s LEADING
    # conventional prefix only, `<type>[(<scope>)][!]:` (the title is
    # untrusted: nothing past that prefix and the first word after it is read,
    # and the title itself is not carried). fix, feat (-> feature), chore and
    # docs name themselves; any of them whose scope is `retro`, or whose
    # subject starts with the word retro or retrospective, delivers retro
    # mechanisms (-> retro); every other title is other.
    def kind_of:
      ((. // "") | tostring | .[:200]) as $t
      | ([$t | capture("\\A\\s*(?<type>[A-Za-z]{1,16})(\\((?<scope>[^()]{0,64})\\))?!?:\\s*(?<rest>.{0,32})")] | .[0]) as $m
      | if $m == null then "other"
        else ($m.type | ascii_downcase) as $ty
        | if ($ty | IN("fix", "feat", "chore", "docs")) | not then "other"
          elif ((($m.scope // "") | ascii_downcase) == "retro")
               or (($m.rest // "") | ascii_downcase | test("\\Aretro(spective)?(?![\\w-])")) then "retro"
          elif $ty == "feat" then "feature"
          else $ty end
        end;
    # A profile state name, or nothing: a blank one, or the literal text null
    # (what a missing or null profile key reads as through jq -r), names no state.
    # DEFERRED: AB#862 — literal-null-state: filtered here and in render.py state_names; the source is load-process.sh reading a missing profile key as the text null, fixed once there.
    def state_names: map(select(type == "string" and test("\\S") and . != "null")) | unique;
    ([$items[] | select(.type == $epic) | select(kept) | kids(.id)[]]
      | map({key: tostring, value: true}) | from_entries) as $UNDER_EPIC
  | # Where a parented Story delivers into, built from the SAME lists as the
    # page s Epics (epics[], with their kept Features) and Features with no Epic
    # on the page (features_without_epic), so a share row always names an item on the page.
    # A Story under more than one of them (the board allows several parents) is
    # counted once: in an Epic before a Feature with no Epic, the lowest id first.
    # DEFERRED: AB#861 — linear-membership-scan: kids($e) is read twice per kept Epic, and non-Story children are grouped and kept in $TARGET.
    # DEFERRED: AB#861 — untested-tiebreak: no test lists items out of id order, so the explicit id key of the sort is not pinned.
    ([ ($items[] | select(.type == $epic) | select(kept) | .id as $e
        | (kids($e)[], (kids($e)[] | ($I[tostring] // empty) | select(.type == $feature) | select(kept) | kids(.id)[]))
        | {s: ., epic: $e, feature: null}),
       ($items[] | select(.type == $feature) | select(kept) | select($UNDER_EPIC[.id | tostring] != true) | .id as $f
        | kids($f)[] | {s: ., epic: null, feature: $f}) ]
     | group_by(.s) | map(sort_by([(.epic == null), (.epic // .feature)]) | .[0]
       | {key: (.s | tostring), value: {epic, feature}}) | from_entries) as $TARGET
  | # Each item s parents, from the same hierarchy links.
    (reduce $hier[] as $h ({}; reduce $h.children[] as $c (.; .[$c | tostring] += [$h.parent]))) as $PARENTS
  | def plan_parents($id): [($PARENTS[$id | tostring] // [])[] | ($I[tostring] // empty)
      | select(.type == $epic or .type == $feature) | .id];
    # Left to another component: an UNSTAMPED Story (field empty, blank or
    # absent) with at least one Epic or Feature parent, every one of them
    # another component s. Its component is the one its parents name, one step
    # up: it is not this component s outside work, its kinds or its delivery,
    # and it is only counted (left_to_other_component), so none vanishes
    # silently. A Story with a kept parent is under a page item (in $TARGET)
    # and stays ours; one with no Epic or Feature parent stays outside.
    # DEFERRED: AB#805 — cross-component-attribution: one step only; full nearest-stamped-ancestor inheritance (a Story two levels under another component s item, every other unstamped item) stays AB#805 s.
    def left_to_other($id): $scoped == 1 and (stamped($id) | not)
      | if . then plan_parents($id) as $p | ($p | length) > 0 and all($p[]; foreign(.)) else false end;
    ([$items[] | select(.type == $story) | select(foreign(.id) | not)
      | select($TARGET[.id | tostring] == null)]) as $unplaced
  | # Outside the Epics: every Story that is not another component s, has no
    # parent ON THIS PAGE and is not left to another component (above), so
    # with $TARGET and that count it splits those Stories in three and none
    # drops out of all of them.
    ([$unplaced[] | select(left_to_other(.id) | not)]) as $outside
  | ([$unplaced[] | select(left_to_other(.id))] | length) as $left_other
  | ($markers[0] | group_by(.batch) | map({
        batch: .[0].batch,
        started: .[0].ts,
        last: ([.[].last] | map(select(. != null)) | max),
        items: (group_by(.id) | map({
          id: .[0].id,
          title: ($I[(.[0].id | tostring)].title // null),
          state: ($I[(.[0].id | tostring)].state // null),
          outcome: ([.[].outcomes[]] | if index("delivered") then "delivered" elif index("rejected") then "rejected"
                                       elif index("blocked") then "blocked" else "claimed" end),
          prs: ([.[].prs[]] | unique)}))})
      | sort_by(.started) | reverse) as $allb
  | ($at | fromdateiso8601 - $window * 86400) as $since
  | {
    generated_at: $at,
    board: {platform: $platform, component: ($component | nn), item_url_base: ($item_url_base | nn),
            types: {epic: $epic, feature: $feature, story: $story},
            # Whether the platform s projection reads any date for a Story at all.
            delivery_dates: $dated},
    forge: {platform: ($forge_platform | nn), repo_url: ($repo_url | nn), note: ($forge_note | nn),
            merged_window_days: $window, truncated: {merged: $merged_trunc, open: $open_trunc}},
    # An EPIC s or FEATURE s finished states. A Story is never judged by these:
    # a Resolved Epic is finished, a Resolved Story is built but not verified.
    done_states: ([$dep, $rel, "Closed", "Resolved", "Done"] | state_names),
    # A STORY s states, one list per count on the page. Delivered: the profile s
    # Deployed and Released states; in progress: storyInProgress and every
    # storyActive state; open: storyReady and every storyOpen state (the last two
    # as load-process.sh joins them). A state none of the lists holds is counted
    # apart, as one the profile does not name.
    delivered_states: ([$dep, $rel] | state_names),
    in_progress_states: ($active | state_names),
    open_states: ($open_st | state_names),
    # Closed, so neither outstanding nor delivered: every storyRemoved state, and
    # Closed and Done, which finish an item on common processes, unless the
    # profile gives them another meaning above. Only the storyRemoved ones are
    # known to be closed WITHOUT DELIVERY (undelivered_states): what Closed and
    # Done mean on a board whose profile does not say is not known.
    closed_states: ($removed + (["Closed", "Done"] - ([$dep, $rel] + $active + $open_st)) | state_names),
    undelivered_states: ($removed | state_names),
    default_branch: ($branch | nn), main_sha: ($sha | nn),
    inventory: {agents: $agents, hooks: $hooks, skills: $skills, test_suites: $suites},
    # stories: the Epic s own, by state; other_component_stories: left out of the
    # whole Epic, its Features included (left_out), null when not known.
    epics: [$items[] | select(.type == $epic) | select(kept) | . as $e
      | [kids($e.id)[] | ($I[tostring] // empty) | select(.type == $feature)] as $fs
      | $e + {component_stamped: stamp_flag($e.id), component_own: own_flag($e.id), stories: stories_of($e.id),
              other_component_stories: left_out([$e.id, $fs[].id]; [$e.id, ($fs[] | select(kept) | .id)]),
              features: [$fs[] | select(kept) | feat(.)]}],
    features_without_epic: [$items[] | select(.type == $feature) | select(kept)
      | select($UNDER_EPIC[.id | tostring] != true) | feat(.)],
    unparented_stories: ($outside | counts),
    # A count only (no id, no title): unstamped Stories whose Epic and Feature
    # parents are all another component s, left out of every view below.
    left_to_other_component: $left_other,
    # Work outside the Epics, one entry per Story: the same Stories as
    # unparented_stories (no parent on this page, see $outside), with each one s
    # kind and dates.
    outside_stories: [$outside[] | {id, state: (.state | state_of), kind: (.title | kind_of)} + dates(.id)]
      | sort_by(.id),
    # Every Story under a kept Epic or Feature that is not ANOTHER component s
    # (scoped like outside_stories: its own field decides), with where it
    # delivers into and its dates: the facts the delivery-share view is built
    # from. The progress counts (stories_of) hold the same Stories.
    parented_stories: [$items[] | select(.type == $story) | select(foreign(.id) | not)
      | $TARGET[.id | tostring] as $t | select($t != null)
      | {id, state: (.state | state_of)} + dates(.id) + $t] | sort_by(.id),
    batches: $allb[:$nbatches],
    batches_seen: ($allb | length),
    merged_prs: ($merged[0] | map(select(.isCrossRepository == false))
      | map({number, title: (.title // "" | tostring), mergedAt, headRefName: (.headRefName // "" | tostring)})
      | map(select((.mergedAt | type) == "string" and ((.mergedAt | sub("\\.[0-9]+"; "") | fromdateiso8601) >= $since)))
      | sort_by(.mergedAt) | reverse),
    open_prs: ($open[0] | map(select(.isCrossRepository == false))
      | map({number, title: (.title // "" | tostring), headRefName: (.headRefName // "" | tostring), checks}))
  }' >"$tmp_out" || die 65 "the snapshot could not be assembled"
mv -f "$tmp_out" "$out" || die 65 "the snapshot could not be moved into place"
tmp_out=""
echo "collect.sh: snapshot written: $(jq '.epics | length' "$out") Epics, $(jq '[.batches[]] | length' "$out") batches, $(jq '.merged_prs | length' "$out") merged PRs" >&2
exit 0
