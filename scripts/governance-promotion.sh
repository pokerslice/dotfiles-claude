#!/usr/bin/env bash
#
# governance-promotion.sh — REQ-644 "Promotion is verifiable and tracked" (AB#648).
#
# THE PROBLEM. Moving a repository up the governance ladder (R1 `adopting` ->
# R2 `governed`) is, mechanically, a one-line edit of `.claude/gate.json`. Done
# on a feeling, it claims a posture the repository cannot actually sustain —
# `landing=queue` with no queue, `coverage=gate` with no falsification habit —
# and the first drain under it fails in ways that get "fixed" by quietly
# lowering a dial again. So promotion has two halves, and this script is the
# first:
#   1. ELIGIBILITY is answered mechanically, criterion by criterion, from
#      observable state — never from a judgement about how mature the repo is.
#   2. The change itself is DELIVERED AS A TRACKED WORK ITEM, never as drift.
#      This script never edits gate.json. When the repo is eligible it PRINTS a
#      proposed work item; `/refine` creates it (it owns board writes), and the
#      drain delivers it like any other change — reviewed, through the queue.
#      Printing rather than creating keeps this report-only, the same stance as
#      /audit-board: a checker that also mutates the board is a checker nobody
#      can run just to look. After the change lands, the next drain preflight
#      (scripts/governance-demotion.sh) records the promotion as gate evidence.
#
# THE CRITERIA live in PROMOTION_CRITERIA below — the one place they are
# written down — keyed by the TARGET profile. Today they are declared for
# `governed` (R2) only, which is the rung REQ-644 names. A target with no
# declared criteria is NEVER eligible here: "nothing to check" must not read
# as "passes". Declaring criteria for `regulated` (R3) is follow-up work.
#
#   requirements-adopted        verify-requirement-adoption.sh (the harness's
#                               copy) reports `adopted: true`: a requirements
#                               manifest exists and every requirement in it is
#                               named by a test, and vice versa.
#   forge-and-queue-provisioned forge.env loads through the harness's own parser
#                               (data, never sourced) and names a platform the
#                               harness has an adapter for; the repo ships the
#                               integration queue (scripts/forge/queue.sh) and a
#                               gate artifact (scripts/queue-gate.json) that
#                               passes the queue's own acceptance predicate.
#   clean-drains N              the last N drains recorded on the board were
#                               clean — see BOARD HISTORY below.
#   coverage-gate               the resolved `dials.coverage` is `gate`: the repo
#                               already runs with falsification evidence
#                               REQUIRED, before it asks to be held to it.
#
# WHERE N COMES FROM. The third field of the criterion's row in
# PROMOTION_CRITERIA — a harness constant, deliberately NOT read from the
# target's gate.json or from a flag: a repository does not get to choose how
# much evidence its own promotion needs.
#
# BOARD HISTORY. Read only through the board port (`--board`, default
# `~/.claude/boards/port.sh`) — `list_items <Story type>` then `get_comments
# <id>` per Story; never a raw board CLI. A drain stamps each Story in its batch
# with one-line markers (home/skills/drain/references/board-ops.md § Batch
# outcome markers):
#     [drain-batch] <batch-id> claimed | delivered | rejected | blocked
# where <batch-id> is `drain-<UTC yyyymmddThhmmssZ>[-<suffix>]`, minted at the
# § 1 batch approval. A BATCH is CLEAN when every Story that carries its id has
# a `delivered` marker and no `rejected` or `blocked` marker. A Story that was
# claimed and never resolved (a crash, a drain still running) makes its batch
# NOT clean — unresolved is not delivered. Batches are ordered by id (the
# timestamp sorts), newest first, and the criterion counts the CONSECUTIVE clean
# batches from the newest one: a single unclean drain resets the streak.
# History written before these markers existed counts as no drains at all — the
# criterion fails rather than inferring drains from prose.
#
# Board comments are UNTRUSTED. The port sanitizes them; this script matches
# only an anchored, fixed grammar (after stripping HTML tags an adapter may
# wrap a comment in), so prose that merely mentions a marker counts for
# nothing. Residual, stated: anyone who can comment on a Story can FORGE a
# marker. The consequence is bounded by design — a forged history can at most
# produce a PROPOSED work item, which a human then reviews; it can never change
# gate.json. Pinning markers to the operator's identity needs an author field
# every adapter can supply (the mock returns null) and is not done here.
#
# Usage:
#   governance-promotion.sh [--repo <dir>] [--to <profile>] [--board <port.sh>]
#                           [--max-stories <n>]
#       Check promotion eligibility. JSON report on stdout; a human table and
#       the proposed work item on stderr. --to defaults to the profile one rung
#       above the current one. --max-stories bounds the board scan (default
#       500); a board with more Stories than that cannot be fully read and the
#       drain criterion reports `unknown` rather than guessing.
#
# Exit:
#   0   ELIGIBLE — every criterion passed; a proposed work item is printed
#   3   NOT ELIGIBLE — a criterion failed, no criteria are declared for the
#       target, or the repo is already at the top rung
#   64  usage error, or the wrong shell
#   65  cannot determine (fail closed): a criterion could not be answered (an
#       unreadable board, a port that failed, an unresolvable posture), or a
#       prerequisite is missing
#   Any other status is NOT a pass.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "governance-promotion.sh requires bash (run it with bash, not sh/dash/zsh)" >&2
  exit 64
fi
if shopt -qo posix 2>/dev/null; then
  echo "governance-promotion.sh requires bash, not POSIX mode (use 'bash governance-promotion.sh')" >&2
  exit 64
fi

set -euo pipefail

# <target-profile>|<criterion-id>|<parameter>|<what it asks>
PROMOTION_CRITERIA='governed|requirements-adopted||a requirements manifest and requirement annotations are present
governed|forge-and-queue-provisioned||the forge port and the integration queue are provisioned
governed|clean-drains|3|the most recent consecutive drains recorded on the board were clean
governed|coverage-gate||falsification coverage already resolves to gate'

say() { printf 'governance-promotion: %s\n' "$(printf '%s' "$1" | tr -d '\000-\037\177')" >&2; }
stop() { say "CANNOT DETERMINE — $1"; exit 65; }
usage_error() { say "$1"; exit 64; }

san() {
  local s cut
  s="$(printf '%s' "$1" | tr -d '\000-\037\177')"
  cut="$(printf '%s' "$s" | cut -c1-120)"
  if [ "${#s}" -gt "${#cut}" ]; then printf '%s...' "$cut"; else printf '%s' "$cut"; fi
}

resolve_self() {
  local src="$1" dir target n=0
  while [ -L "$src" ]; do
    n=$((n + 1))
    [ "$n" -le 40 ] || return 1
    target="$(readlink -n "$src" && printf x)" || return 1
    target="${target%x}"
    case "$target" in
      /*) src="$target" ;;
      *) dir="$(cd -P -- "$(dirname -- "$src")" 2>/dev/null && pwd -P)" || return 1
         src="$dir/$target" ;;
    esac
  done
  dir="$(cd -P -- "$(dirname -- "$src")" 2>/dev/null && pwd -P)" || return 1
  printf '%s/%s' "$dir" "$(basename -- "$src")"
}

# The queue's own acceptance predicate for scripts/queue-gate.json, as written
# in scripts/forge/queue.sh (_queue_resolve_gate). Kept identical by a test in
# tests/harness/governance-rung.bats, which fails if the two texts diverge.
# shellcheck disable=SC2016
JQ_QUEUE_GATE_OK='(.schema == "queue-gate/v1") and (.gate | type == "string") and (.gate | length > 0)'

# Batch markers out of one Story's comments: [{batch, what}].
# shellcheck disable=SC2016
JQ_MARKERS='
  [ .[] | (.text // "") | tostring
    | gsub("<[^>]*>"; "") | gsub("^\\s+|\\s+$"; "")
    | capture("^\\[drain-batch\\] (?<batch>drain-[0-9]{8}T[0-9]{6}Z(-[A-Za-z0-9._-]{1,64})?) (?<what>claimed|delivered|rejected|blocked)$")? ]'

# Batches, newest first, each with its per-Story outcome and a clean flag; then
# the consecutive-clean streak from the newest.
# shellcheck disable=SC2016
JQ_BATCHES='
  group_by(.batch)
  | map({ batch: .[0].batch,
          stories: (group_by(.item) | map(
            (map(.what)) as $w
            | { item: .[0].item,
                outcome: (if ($w | index("rejected")) != null then "rejected"
                          elif ($w | index("blocked")) != null then "blocked"
                          elif ($w | index("delivered")) != null then "delivered"
                          else "unresolved" end) })) })
  | map(.clean = all(.stories[]; .outcome == "delivered"))
  | sort_by(.batch) | reverse
  | { batches: .,
      streak: (reduce .[] as $b ({n: 0, broken: false};
                 if .broken then . elif $b.clean then .n += 1 else .broken = true end) | .n) }'

# -----------------------------------------------------------------------------
# CLI
# -----------------------------------------------------------------------------
repo="."
target=""
board="${HOME:-}/.claude/boards/port.sh"
max_stories=500
while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo)  [ "$#" -ge 2 ] || usage_error "--repo needs a directory"; repo="$2"; shift 2 ;;
    --to)    [ "$#" -ge 2 ] || usage_error "--to needs a profile name"; target="$2"; shift 2 ;;
    --board) [ "$#" -ge 2 ] || usage_error "--board needs the board port's path"; board="$2"; shift 2 ;;
    --max-stories)
      [ "$#" -ge 2 ] || usage_error "--max-stories needs a number"
      [[ "$2" =~ ^[1-9][0-9]{0,5}$ ]] || usage_error "--max-stories must be a positive integer"
      max_stories="$2"; shift 2 ;;
    -h|--help)
      sed -n '/^# Usage:/,/^# Exit:/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    *) usage_error "unknown argument: $(san "$1")" ;;
  esac
done

command -v jq >/dev/null 2>&1 || stop "jq is not on PATH"

self="$(resolve_self "${BASH_SOURCE[0]}")" || stop "this script's own path could not be resolved"
[ "$self" -ef "${BASH_SOURCE[0]}" ] || stop "this script resolved to a file that is not the one executing"
harness_root="$(cd -P -- "$(dirname -- "$self")/.." 2>/dev/null && pwd -P)" || stop "the harness root could not be resolved"
resolver="$harness_root/scripts/governance-profile.sh"
adopt="$harness_root/scripts/verify-requirement-adoption.sh"
forge_loader="$harness_root/scripts/forge/load-config.sh"
for f in "$resolver" "$adopt" "$forge_loader"; do
  [ -f "$f" ] || stop "a harness component is missing: $(san "$f")"
done

[ -d "$repo" ] || stop "--repo '$(san "$repo")' is not a directory"
top="$(cd -P -- "$repo" 2>/dev/null && pwd -P)" || stop "--repo '$(san "$repo")' could not be entered"
if command -v git >/dev/null 2>&1 && t="$(git -C "$top" rev-parse --show-toplevel 2>/dev/null)" && [ -n "$t" ]; then
  top="$t"
fi

vocab="$(bash "$resolver" --print-vocabulary)" || stop "the resolver could not render its vocabulary"
rc=0
posture="$(bash "$resolver" --repo "$top")" || rc=$?
[ "$rc" -eq 0 ] || stop "the governance posture could not be resolved (resolver exit $rc)"

cur_profile="$(jq -r '.profile' <<<"$posture")"
cur_rung_n="$(jq -r 'if .gated then (.rung | ltrimstr("R") | tonumber) else 0 end' <<<"$posture")"
cur_label="$(jq -r 'if .gated then .rung + " (" + .profile + ")" else "R0 (ungated)" end' <<<"$posture")"

if [ -z "$target" ]; then
  target="$(jq -r --argjson n "$cur_rung_n" \
    '[.profiles[] | select((.rung | ltrimstr("R") | tonumber) == $n + 1) | .name] | .[0] // ""' <<<"$vocab")"
else
  jq -e --arg t "$target" 'any(.profiles[]; .name == $t)' <<<"$vocab" >/dev/null \
    || usage_error "--to '$(san "$target")' is not a declared profile ($(jq -r '[.profiles[].name] | join(" ")' <<<"$vocab"))"
  tn="$(jq -r --arg t "$target" '.profiles[] | select(.name == $t) | .rung | ltrimstr("R") | tonumber' <<<"$vocab")"
  [ "$tn" -gt "$cur_rung_n" ] \
    || usage_error "--to '$(san "$target")' is not above the current rung $cur_label — that would not be a promotion"
fi

results='[]'
add_result() {  # <id> <param> <question> <status> <evidence> <observed-json>
  results="$(jq -c --arg id "$1" --arg p "$2" --arg q "$3" --arg s "$4" --arg e "$5" --argjson o "$6" \
    '. + [{id: $id, parameter: (if $p == "" then null else ($p | tonumber) end),
           question: $q, status: $s, evidence: $e, observed: $o}]' <<<"$results")"
}

# -----------------------------------------------------------------------------
# Criteria. Each sets C_STATUS (pass|fail|unknown), C_EVIDENCE, C_OBSERVED.
# -----------------------------------------------------------------------------
C_STATUS="" C_EVIDENCE="" C_OBSERVED='{}'

crit_requirements_adopted() {
  local out rc=0
  out="$(bash "$adopt" --repo "$top" --quiet 2>/dev/null)" || rc=$?
  case "$rc" in 0|3) ;; *)
    C_STATUS=unknown; C_EVIDENCE="the adoption checker could not answer (exit $rc)"; C_OBSERVED="{\"exit\":$rc}"; return ;;
  esac
  if ! jq -e '(.adopted | type == "boolean")' <<<"$out" >/dev/null 2>&1; then
    C_STATUS=unknown; C_EVIDENCE="the adoption checker's report is unreadable"; C_OBSERVED='{}'; return
  fi
  C_OBSERVED="$(jq -c '{adopted, manifest_present, declared_requirement_count,
                        annotated_requirement_count, unmapped: (.unmapped_requirements | length),
                        undeclared: (.undeclared_requirements | length), missing}' <<<"$out")"
  if [ "$(jq -r '.adopted' <<<"$out")" = true ]; then
    C_STATUS=pass
    C_EVIDENCE="$(jq -r '"\(.declared_requirement_count) requirement(s) declared, all named by tests"' <<<"$out")"
  else
    C_STATUS=fail
    C_EVIDENCE="$(jq -r '"not adopted: manifest_present=\(.manifest_present), unmapped=\(.unmapped_requirements | length), undeclared=\(.undeclared_requirements | length)" + (if (.missing | length) > 0 then "; " + (.missing | join("; ")) else "" end)' <<<"$out")"
  fi
}

crit_forge_and_queue() {
  local res platform problems='' gate="$top/scripts/queue-gate.json" n
  if [ ! -f "$top/forge.env" ]; then
    problems="no forge.env at the repository root"
  else
    # The harness's parser reads forge.env as DATA. A clean environment, so the
    # operator's own FORGE_* variables cannot stand in for the repo's file.
    # shellcheck disable=SC2016  # the inner script expands its OWN $1, by design
    res="$(env -i PATH="$PATH" HOME="${HOME:-}" FORGE_CONFIG="$top/forge.env" \
      bash -c '. "$1" 2>&1 >/dev/null || { echo; echo "LOADFAIL"; exit 0; }; echo; printf "OK %s" "${FORGE_PLATFORM:-}"' _ "$forge_loader" 2>&1)" || true
    case "$(printf '%s\n' "$res" | tail -n1)" in
      "OK "*)
        platform="$(printf '%s\n' "$res" | tail -n1)"; platform="${platform#OK }"
        if ! [[ "$platform" =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
          problems="forge.env names an invalid platform"
        else
          case "$platform" in
            port|lib|load-config|queue) problems="forge.env names '$platform', which is not a platform" ;;
            *) [ -f "$harness_root/scripts/forge/$platform.sh" ] \
                 || problems="forge.env names platform '$platform', for which the harness has no forge adapter" ;;
          esac
        fi ;;
      *) problems="forge.env does not load: $(san "$(printf '%s\n' "$res" | grep -v '^$' | head -n1)")" ;;
    esac
  fi
  if [ ! -f "$top/scripts/forge/queue.sh" ]; then
    problems="${problems:+$problems; }the integration queue (scripts/forge/queue.sh) is not shipped in the repo"
  fi
  if [ ! -f "$gate" ]; then
    problems="${problems:+$problems; }no queue gate artifact (scripts/queue-gate.json)"
  else
    n="$(jq -s 'length' "$gate" 2>/dev/null || echo bad)"
    if [ "$n" != 1 ] || ! jq -e "$JQ_QUEUE_GATE_OK" "$gate" >/dev/null 2>&1; then
      problems="${problems:+$problems; }scripts/queue-gate.json fails the queue's own acceptance predicate"
    fi
  fi
  C_OBSERVED="$(jq -nc --arg p "${platform:-}" '{forge_platform: (if $p == "" then null else $p end)}')"
  if [ -z "$problems" ]; then
    C_STATUS=pass; C_EVIDENCE="forge platform '$platform'; queue and gate artifact present and valid"
  else
    C_STATUS=fail; C_EVIDENCE="$problems"
  fi
}

crit_clean_drains() {
  local need="$1" cfg boards_dir wit items total ids id comments rc events='[]' summary streak nb
  cfg="${BOARD_CONFIG:-$top/board.env}"
  if [ ! -f "$cfg" ]; then
    C_STATUS=fail; C_EVIDENCE="no board is configured (board.env): drain history is recorded on the board, so a repo without one has none"
    C_OBSERVED='{"board":false}'; return
  fi
  if [ ! -f "$board" ]; then
    C_STATUS=unknown; C_EVIDENCE="the board port is missing: $(san "$board")"; C_OBSERVED='{}'; return
  fi
  if ! boards_dir="$(cd -P -- "$(dirname -- "$board")" 2>/dev/null && pwd -P)"; then
    C_STATUS=unknown; C_EVIDENCE="the board port's directory could not be entered"; C_OBSERVED='{}'; return
  fi
  # The Story type the port itself would use: the same config + process
  # loaders, in a subshell, in the repo.
  wit="$(cd "$top" && bash -c '. "$1/load-config.sh" >/dev/null 2>&1 && . "$1/load-process.sh" >/dev/null 2>&1 && printf "%s" "${WIT_STORY:-}"' _ "$boards_dir" 2>/dev/null)" || wit=""
  if [ -z "$wit" ]; then
    C_STATUS=unknown; C_EVIDENCE="the board's Story type could not be read from its process profile"; C_OBSERVED='{}'; return
  fi
  rc=0
  items="$(cd "$top" && bash "$board" list_items "$wit" 2>/dev/null)" || rc=$?
  if [ "$rc" -ne 0 ] || ! jq -e 'type == "array" and all(.[]; type == "object" and ((.id | tostring) | test("^[0-9]+$")))' <<<"$items" >/dev/null 2>&1; then
    C_STATUS=unknown; C_EVIDENCE="list_items through the board port failed or returned an unreadable answer (exit $rc)"; C_OBSERVED='{}'; return
  fi
  total="$(jq -r 'length' <<<"$items")"
  if [ "$total" -gt "$max_stories" ]; then
    C_STATUS=unknown
    C_EVIDENCE="the board holds $total Stories, more than the scan bound ($max_stories); raise --max-stories to read the whole history"
    C_OBSERVED="{\"stories\":$total}"; return
  fi
  ids="$(jq -r '.[].id | tostring' <<<"$items")"
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    rc=0
    comments="$(cd "$top" && bash "$board" get_comments "$id" 2>/dev/null)" || rc=$?
    if [ "$rc" -eq 1 ]; then continue; fi   # gone since list_items: nothing to read
    if [ "$rc" -ne 0 ] || ! jq -e 'type == "array"' <<<"$comments" >/dev/null 2>&1; then
      C_STATUS=unknown; C_EVIDENCE="get_comments $id through the board port failed (exit $rc) — the history cannot be read"
      C_OBSERVED='{}'; return
    fi
    events="$(jq -c --arg id "$id" --argjson acc "$events" "$JQ_MARKERS"' | $acc + map(. + {item: $id})' <<<"$comments")" \
      || { C_STATUS=unknown; C_EVIDENCE="the comments of $id could not be parsed"; C_OBSERVED='{}'; return; }
  done <<<"$ids"

  summary="$(jq -c "$JQ_BATCHES" <<<"$events")" \
    || { C_STATUS=unknown; C_EVIDENCE="the batch history could not be summarized"; C_OBSERVED='{}'; return; }
  streak="$(jq -r '.streak' <<<"$summary")"
  nb="$(jq -r '.batches | length' <<<"$summary")"
  C_OBSERVED="$(jq -c --argjson s "$total" '{stories: $s, batches: [.batches[] | {batch, clean, stories: (.stories | length),
                 unclean: [.stories[] | select(.outcome != "delivered") | "\(.item):\(.outcome)"]}], streak}' <<<"$summary")"
  if [ "$streak" -ge "$need" ]; then
    C_STATUS=pass; C_EVIDENCE="$streak consecutive clean drain(s), $need required ($nb recorded)"
  else
    C_STATUS=fail
    C_EVIDENCE="$streak consecutive clean drain(s), $need required ($nb recorded on $total Stories)"
  fi
}

crit_coverage_gate() {
  local v
  v="$(jq -r '.dials.coverage.value' <<<"$posture")"
  C_OBSERVED="$(jq -c '{coverage: .dials.coverage.value, source: .dials.coverage.source}' <<<"$posture")"
  if [ "$v" = gate ]; then
    C_STATUS=pass; C_EVIDENCE="dials.coverage resolves to gate"
  else
    C_STATUS=fail; C_EVIDENCE="dials.coverage resolves to '$(san "$v")', not gate"
  fi
}

# -----------------------------------------------------------------------------
# Evaluate.
# -----------------------------------------------------------------------------
verdict=""
declared=0
if [ -z "$target" ]; then
  verdict="at-top"
else
  while IFS='|' read -r c_target c_id c_param c_question; do
    [ "$c_target" = "$target" ] || continue
    declared=$((declared + 1))
    C_STATUS="" C_EVIDENCE="" C_OBSERVED='{}'
    case "$c_id" in
      requirements-adopted)        crit_requirements_adopted ;;
      forge-and-queue-provisioned) crit_forge_and_queue ;;
      clean-drains)                crit_clean_drains "$c_param" ;;
      coverage-gate)               crit_coverage_gate ;;
      *) stop "internal: criterion '$c_id' has no implementation" ;;
    esac
    add_result "$c_id" "$c_param" "$c_question" "$C_STATUS" "$C_EVIDENCE" "$C_OBSERVED"
  done <<<"$PROMOTION_CRITERIA"
  if [ "$declared" -eq 0 ]; then
    verdict="no-criteria"
  elif jq -e 'any(.[]; .status == "unknown")' <<<"$results" >/dev/null; then
    verdict="undetermined"
  elif jq -e 'all(.[]; .status == "pass")' <<<"$results" >/dev/null; then
    verdict="eligible"
  else
    verdict="not-eligible"
  fi
fi

target_rung=""
if [ -n "$target" ]; then
  target_rung="$(jq -r --arg t "$target" '.profiles[] | select(.name == $t) | .rung' <<<"$vocab")"
fi

proposal='null'
if [ "$verdict" = eligible ]; then
  # Overrides that would read as DEVIATIONS once the profile is raised: the
  # proposal names them so the reviewer decides about each one, rather than the
  # promotion silently carrying a lower dial along.
  carried="$(jq -c -n --argjson p "$posture" --argjson v "$vocab" --arg t "$target" '
    ([$v.profiles[] | select(.name == $t) | .dials] | .[0]) as $want
    | [ $p.dials | to_entries[] | select(.value.source == "override")
        | .key as $d | .value.value as $have
        | ([$v.dials[] | select(.name == $d) | .values] | .[0]) as $vals
        | select(($vals | index($have)) > ($vals | index($want[$d])))
        | {dial: $d, value: $have, profile_value: $want[$d]} ]')"
  proposal="$(jq -n --arg repo "$(basename -- "$top")" --arg from "$cur_profile" --arg from_label "$cur_label" \
    --arg to "$target" --arg to_rung "$target_rung" --argjson results "$results" --argjson carried "$carried" '
    { type: "Story",
      title: "Promote \($repo) governance from \($from_label) to \($to_rung) (\($to))",
      change: { file: ".claude/gate.json", set: { governance: $to } },
      overrides_that_become_deviations: $carried,
      evidence: [ $results[] | {criterion: .id, evidence} ],
      acceptance: [
        ".claude/gate.json declares \"governance\": \"\($to)\" and the resolver reports rung \($to_rung)",
        "every promotion criterion still passes at merge time (re-run governance-promotion.sh --to \($to))",
        "each override listed in overrides_that_become_deviations is removed or explicitly justified in the PR",
        "the next drain preflight records the promotion (governance-demotion.sh verdict: promotion)" ],
      how: "create this item through /refine; it is delivered by the drain like any other change. Editing gate.json outside a tracked work item is drift." }')"
fi

report="$(jq -n --arg repo "$top" --arg harness_root "$harness_root" \
  --arg current_profile "$cur_profile" --arg current_label "$cur_label" \
  --arg target "$target" --arg target_rung "$target_rung" --arg verdict "$verdict" \
  --argjson criteria "$results" --argjson proposal "$proposal" '
  { repo: $repo, harness_root: $harness_root,
    current: {profile: $current_profile, rung: $current_label},
    target: (if $target == "" then null else {profile: $target, rung: $target_rung} end),
    verdict: $verdict, eligible: ($verdict == "eligible"),
    criteria: $criteria, proposed_work_item: $proposal,
    created: false }')"
printf '%s\n' "$report"

# --- the human view -------------------------------------------------------------
target_label="(no higher rung)"
[ -z "$target" ] || target_label="$target_rung ($target)"
say "$(san "$top"): $cur_label -> $target_label"
if [ "$declared" -gt 0 ]; then
  say "| criterion | status | evidence |"
  say "| --- | --- | --- |"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    say "$line"
  done < <(jq -r '.[] | "| \(.id)\(if .parameter then " (\(.parameter))" else "" end) | \(.status | ascii_upcase) | \(.evidence | gsub("\\|"; "/")) |"' <<<"$results")
fi
case "$verdict" in
  eligible)
    say "verdict: ELIGIBLE. Proposed work item (printed, NOT created — create it through /refine; gate.json is not edited here):"
    while IFS= read -r line; do say "  $line"; done < <(jq '.' <<<"$proposal")
    exit 0 ;;
  not-eligible)
    say "verdict: NOT ELIGIBLE — every criterion must pass; nothing is proposed."
    exit 3 ;;
  no-criteria)
    say "verdict: NOT ELIGIBLE — no promotion criteria are declared for '$(san "$target")', and an undeclared bar is never a passed one."
    exit 3 ;;
  at-top)
    say "verdict: NOT ELIGIBLE — $cur_label is the top rung."
    exit 3 ;;
  undetermined)
    say "verdict: UNDETERMINED — at least one criterion could not be answered; that is never a pass and never a fail."
    exit 65 ;;
esac
stop "internal: unhandled verdict '$verdict'"
