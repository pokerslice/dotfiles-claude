#!/usr/bin/env bash
# shellcheck disable=SC2016
# (jq filters are intentionally single-quoted: `$id`, `$st`, `$r` etc. are jq
#  variables bound with --arg/--argjson, so the SHELL must not expand them.)
#
# queue.sh — the integration queue: the only route by which a change reaches a
# default branch.
#
# This is NOT a forge adapter and NOT a port operation. It sits one layer ABOVE
# scripts/forge/port.sh and calls it, the way the drain used to call
# land_proposal directly. The port makes a *single* landing safe; the queue
# makes *many parallel* landings safe, which is a different problem:
#
#   - a proposal that was green three hours ago was green against a base that
#     has since moved, and that result says nothing about what will merge now;
#   - N agents producing N changes in parallel must not cost N full gate runs
#     when they can be gated as one unit;
#   - and when a unit fails, the change that caused it must be identified and
#     removed, not the whole unit discarded.
#
# ---------------------------------------------------------------------------
# THE ONE INVARIANT
# ---------------------------------------------------------------------------
# Every mandatory gate executes against the PROSPECTIVE MERGED RESULT — base
# tip + every change in the unit — exactly once per merged unit, in every mode.
# A pass recorded against a stale base is discarded, not reused. There is no
# mode, flag or degradation that merges without it: the modes differ only in
# how many changes share one execution, never in whether the execution happens.
#
# ---------------------------------------------------------------------------
# MODE NEGOTIATION (never assumed, always reported)
# ---------------------------------------------------------------------------
# The mode is derived from the forge port's CAPABILITY DECLARATIONS
# (docs/forge-port.md § Capability declaration) — never from the platform's
# name, and never from a feature nobody declared:
#
#   batching disabled or unsafe                     -> serialized
#   native_merge_queue && batched_merging           -> native-batched
#   otherwise (native queue that cannot batch, or
#   no native queue at all)                         -> harness-batched
#
# The resolved mode and its REASON are announced on every run and recorded in
# the queue state. Silent degradation is the failure this file exists to
# prevent, so a degradation (attribution gave up, batching turned out unsafe)
# is announced and written down, never inferred by a reader from behaviour.
#
# `native-batched` hands the gated unit to the platform's own queue; the
# harness still executes the mandatory gates for that unit first, because the
# platform's required checks are the platform's list, not ours, and "the queue
# ran something" is not the same claim as "our mandatory gates ran". Residual,
# stated rather than hidden: a native queue may re-batch the unit with entries
# from elsewhere, so in that mode the platform's own required-checks
# enforcement is what covers the train it actually builds.
#
# ---------------------------------------------------------------------------
# CONFIGURATION (environment only — never forge.env)
# ---------------------------------------------------------------------------
# forge.env is parsed as data and accepts only the coordinate keys in
# load-config.sh, so none of these can be set there. That is deliberate: the
# gate command is *executed*, and executable configuration does not belong in
# a committed file the port treats as data.
#
#   FORGE_QUEUE_GATE          REQUIRED. The mandatory gate command, run with
#                             cwd = the prospective merged tree. Unset means
#                             fail closed: a queue with no gate is a bypass.
#   FORGE_QUEUE_STATE         queue state file (default
#                             <repo>/.claude/integration-queue.json)
#   FORGE_QUEUE_BATCHING      auto (default) | off
#   FORGE_QUEUE_MAX_BATCH     max entries per harness batch (default 8)
#   FORGE_QUEUE_STRATEGY      squash (default) | rebase
#   FORGE_QUEUE_MERGE_BUILDER command building the prospective merged tree;
#                             default is the built-in git builder below
#   FORGE_QUEUE_BASE_TIP      command printing the base branch's current tip;
#                             default is `git rev-parse` on the base ref
#
# The gate is invoked with FORGE_QUEUE_UNIT (space-separated proposal ids),
# FORGE_QUEUE_BASE (target branch) and FORGE_QUEUE_GATED_TIP (the base tip the
# result was built on) exported, so a gate can report what it gated.
#
# Exit vocabulary (mirrors docs/forge-port.md § Exit vocabulary):
#   0   success
#   3   refused — the queue declined to accept or to merge; nothing was landed
#   4   integration finished with at least one change ejected
#   64  usage error
#   65  configuration error (fail closed)
#   other non-zero: failure

if [ -z "${BASH_VERSION:-}" ]; then
  echo "queue.sh requires bash (run with bash or from a bash shell)" >&2
  exit 64  # EX_USAGE
fi

set -euo pipefail

_QUEUE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# The port is SOURCED, so the queue calls the same gated functions a CLI caller
# would — the landing gate, the capability gate and the no-write resolution all
# still run. The queue adds a gate, it never routes around one.
# shellcheck source=/dev/null
source "${_QUEUE_DIR}/port.sh"

_QUEUE_PUBLIC_FNS="enqueue status mode integrate outcomes"
_QUEUE_STATE_VERSION=1

# -----------------------------------------------------------------------------
# Announcements
# -----------------------------------------------------------------------------

# _queue_announce — the operator-visible channel, same discipline as
# _forge_announce: always stderr, so it never contaminates the machine-readable
# stdout a caller parses.
_queue_announce() {
  echo "  queue[${FORGE_PLATFORM:-?}]: $*" >&2
}

_queue_now() {
  date -u +%Y-%m-%dT%H:%M:%SZ
}

# -----------------------------------------------------------------------------
# State
# -----------------------------------------------------------------------------
#
# The queue's state is the harness's, not the platform's, so it lives in a file
# next to the other drain state. It is written atomically (mktemp + mv) so a
# READER never needs the lock — which is what makes `status` answerable while
# `integrate` is mid-run, holding the lock and rewriting the file.

_queue_state_path() {
  if [ -n "${FORGE_QUEUE_STATE:-}" ]; then
    echo "$FORGE_QUEUE_STATE"
    return 0
  fi
  local root
  if root="$(git rev-parse --show-toplevel 2>/dev/null)" && [ -n "$root" ]; then
    echo "${root}/.claude/integration-queue.json"
  else
    echo "./.claude/integration-queue.json"
  fi
}

_queue_seed() {
  cat <<JSON
{
  "version": ${_QUEUE_STATE_VERSION},
  "mode": "",
  "mode_reason": "",
  "batching": "auto",
  "batching_reason": "",
  "entries": [],
  "outcomes": [],
  "gate_runs": []
}
JSON
}

_queue_init() {
  local f; f="$(_queue_state_path)"
  if [ ! -f "$f" ]; then
    mkdir -p "$(dirname "$f")"
    _queue_seed >"$f"
  fi
  if ! jq empty "$f" >/dev/null 2>&1; then
    echo "ERROR: integration queue state is not valid JSON: $f" >&2
    return 1
  fi
  return 0
}

_queue_jq() {
  local f; f="$(_queue_state_path)"
  jq "$@" "$f"
}

_queue_update() {
  local filter="$1"; shift
  local f tmp
  f="$(_queue_state_path)"
  tmp="$(mktemp)"
  if jq "$@" "$filter" "$f" >"$tmp"; then
    mv "$tmp" "$f"
    return 0
  fi
  rm -f "$tmp"
  echo "ERROR: integration queue state update failed" >&2
  return 1
}

# -----------------------------------------------------------------------------
# Lock
# -----------------------------------------------------------------------------
#
# Phase 4c ships alongside parallel dispatch, so two runners WILL offer changes
# at the same time. `mkdir` is the atomic primitive available on every platform
# this runs on (no flock on macOS). WRITERS take it; readers never do.

_QUEUE_LOCK_DIR=""

_queue_lock() {
  local f lock tries i
  f="$(_queue_state_path)"
  lock="${f}.lock"
  tries="${FORGE_QUEUE_LOCK_TRIES:-50}"
  mkdir -p "$(dirname "$f")"
  i=0
  while ! mkdir "$lock" 2>/dev/null; do
    i=$((i + 1))
    if [ "$i" -ge "$tries" ]; then
      echo "ERROR: the integration queue is held by another runner: $lock" >&2
      echo "       Waited ${i} attempts. If no runner is active, remove it: rmdir '$lock'" >&2
      return 1
    fi
    sleep 0.2
  done
  _QUEUE_LOCK_DIR="$lock"
  trap '_queue_unlock' EXIT INT TERM
  return 0
}

_queue_unlock() {
  if [ -n "$_QUEUE_LOCK_DIR" ]; then
    rmdir "$_QUEUE_LOCK_DIR" 2>/dev/null || true
    _QUEUE_LOCK_DIR=""
  fi
  return 0
}

# -----------------------------------------------------------------------------
# Entry helpers
# -----------------------------------------------------------------------------

# _queue_valid_id — proposal ids are split on whitespace when a unit is passed
# around, and they are interpolated into git and jq arguments. Constrain them
# at the door rather than trusting every downstream use.
_queue_valid_id() {
  case "$1" in
    ""|*[!A-Za-z0-9._/-]*) return 1 ;;
  esac
  return 0
}

_queue_field() {
  local id="$1" field="$2"
  _queue_jq -r --arg id "$id" --arg f "$field" \
    '(.entries[] | select(.id == $id) | .[$f]) // ""'
}

_queue_ids_json() {
  printf '%s\n' "$@" | jq -R . | jq -s .
}

_queue_mark() {
  local st="$1"; shift
  local ids_json; ids_json="$(_queue_ids_json "$@")"
  # `.id as $i` first: inside `$ids | index(...)` the input is the ARRAY, so a
  # bare `.id` there indexes the array with the string "id" and jq errors out.
  _queue_update '.entries = [.entries[] | .id as $i
                             | if ($ids | index($i)) then .state = $st else . end]' \
    --argjson ids "$ids_json" --arg st "$st"
}

# -----------------------------------------------------------------------------
# Mode negotiation
# -----------------------------------------------------------------------------

# _queue_resolve_mode — prints "<mode>|<reason>".
#
# Capabilities are ASKED, never assumed: an undeclared native queue is simply
# never attempted, and the declared alternative is used and reported instead.
_queue_resolve_mode() {
  local batching native batched rc=0
  batching="$(_queue_jq -r '.batching')"
  if [ "${FORGE_QUEUE_BATCHING:-auto}" = "off" ]; then
    echo "serialized|batching is disabled by configuration (FORGE_QUEUE_BATCHING=off)"
    return 0
  fi
  if [ "$batching" = "unsafe" ]; then
    echo "serialized|batching is unsafe here: $(_queue_jq -r '.batching_reason')"
    return 0
  fi

  native="$(get_capability native_merge_queue)" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  batched="$(get_capability batched_merging)" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"

  if [ "$native" = "true" ] && [ "$batched" = "true" ]; then
    echo "native-batched|the platform declares a native merge queue that batches"
  elif [ "$native" = "true" ]; then
    echo "harness-batched|the platform declares a native merge queue that does not batch; the harness batches and gates the unit itself"
  else
    echo "harness-batched|the platform declares no native merge queue; the harness batches and gates the unit itself"
  fi
  return 0
}

_queue_set_mode() {
  local answer mode reason rc=0
  answer="$(_queue_resolve_mode)" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  mode="${answer%%|*}"
  reason="${answer#*|}"
  _queue_update '.mode = $m | .mode_reason = $r' --arg m "$mode" --arg r "$reason" || return 1
  _queue_announce "mode in effect: ${mode} — ${reason}"
  echo "$mode"
}

# _queue_degrade — batching stops here, EXPLICITLY. Called when a failing batch
# cannot be attributed to a single change; the queue serializes until it can be.
_queue_degrade() {
  local reason="$1"
  _queue_update '.batching = "unsafe" | .batching_reason = $r | .mode = "serialized"
                 | .mode_reason = ("degraded to serialized: " + $r)' --arg r "$reason" || return 1
  _queue_announce "DEGRADED to serialized — ${reason}"
  _queue_announce "this degradation is reported, not inferred: batching stays off until $(_queue_state_path) is reset by hand"
  return 0
}

# -----------------------------------------------------------------------------
# The prospective merged result
# -----------------------------------------------------------------------------

# _queue_ref_in <dir> <name> — resolve a branch name to a ref that exists in dir
_queue_ref_in() {
  local d="$1" n="${2#origin/}" c
  for c in "refs/remotes/origin/${n}" "refs/heads/${n}" "${n}"; do
    if git -C "$d" rev-parse --verify --quiet "${c}^{commit}" >/dev/null 2>&1; then
      printf '%s\n' "$c"
      return 0
    fi
  done
  return 1
}

# _queue_git_build <workdir> <base> <source>... — the default builder.
#
# Prints the path of a tree holding base + every source merged in. A throwaway
# `git clone --shared` rather than `git worktree add`, because a clone leaves no
# registry entry behind in the real repository: removing the directory is the
# whole cleanup, even when the run is killed mid-gate.
#
# Exit: 0 built, 3 the set does not combine (conflict), non-zero failure.
_queue_git_build() {
  local work="$1" base="$2"; shift 2
  local repo tree ref src
  repo="$(git rev-parse --show-toplevel 2>/dev/null || true)"
  if [ -z "$repo" ]; then
    echo "ERROR: no git repository here — cannot build the prospective merged result" >&2
    return 1
  fi
  tree="${work}/tree"
  if ! git clone --quiet --shared --no-tags "$repo" "$tree" >/dev/null 2>&1; then
    echo "ERROR: could not clone '$repo' to build the prospective merged result" >&2
    return 1
  fi
  git -C "$tree" config user.email "integration-queue@localhost"
  git -C "$tree" config user.name "integration queue"
  if ! ref="$(_queue_ref_in "$tree" "$base")"; then
    echo "ERROR: base branch '$base' does not resolve to a commit" >&2
    return 1
  fi
  git -C "$tree" checkout --quiet --detach "$ref" || return 1
  for src in "$@"; do
    if ! ref="$(_queue_ref_in "$tree" "$src")"; then
      echo "ERROR: branch '$src' does not resolve to a commit" >&2
      return 1
    fi
    if ! git -C "$tree" merge --no-ff --no-edit --quiet "$ref" >/dev/null 2>&1; then
      git -C "$tree" merge --abort >/dev/null 2>&1 || true
      return 3
    fi
  done
  printf '%s\n' "$tree"
  return 0
}

_queue_build() {
  local work="$1"; shift
  if [ -n "${FORGE_QUEUE_MERGE_BUILDER:-}" ]; then
    bash -c "${FORGE_QUEUE_MERGE_BUILDER} \"\$@\"" queue-merge-builder "$work" "$@"
    return $?
  fi
  _queue_git_build "$work" "$@"
}

# _queue_base_tip <branch> — the identity of what the base is RIGHT NOW.
# Comparing this before and after the gate is what stops a pass against a stale
# base from being treated as a pass against what will actually merge.
_queue_base_tip() {
  local base="$1" repo ref
  if [ -n "${FORGE_QUEUE_BASE_TIP:-}" ]; then
    bash -c "${FORGE_QUEUE_BASE_TIP} \"\$@\"" queue-base-tip "$base"
    return $?
  fi
  repo="$(git rev-parse --show-toplevel 2>/dev/null || true)"
  if [ -z "$repo" ]; then
    echo "ERROR: cannot resolve the tip of '$base' without a git repository" >&2
    return 1
  fi
  if ! ref="$(_queue_ref_in "$repo" "$base")"; then
    echo "ERROR: no such branch: $base" >&2
    return 1
  fi
  git -C "$repo" rev-parse "$ref"
}

# -----------------------------------------------------------------------------
# The mandatory gate
# -----------------------------------------------------------------------------

_queue_gate_declared() {
  if [ -z "${FORGE_QUEUE_GATE:-}" ]; then
    echo "ERROR: no mandatory gate is declared (FORGE_QUEUE_GATE is unset)." >&2
    echo "       A queue that merges without executing a gate is a merge bypass," >&2
    echo "       so this fails closed rather than integrating unguarded." >&2
    echo "       Set FORGE_QUEUE_GATE to the project's mandatory verification command." >&2
    return 65
  fi
  return 0
}

# _queue_gate_set <purpose> <base> <id>... — build the prospective merged result
# for exactly this set and execute the mandatory gates against it, ONCE.
#
# Exit: 0 passed, 1 failed, 3 the set does not combine.
_queue_gate_set() {
  local purpose="$1" base="$2"; shift 2
  local work tree tip rc=0 verdict ids
  local -a srcs=()
  local id src

  for id in "$@"; do
    src="$(_queue_field "$id" source_branch)"
    if [ -z "$src" ]; then
      echo "ERROR: queue entry '$id' has no source branch recorded" >&2
      return 1
    fi
    srcs+=("$src")
  done
  ids="$*"

  tip="$(_queue_base_tip "$base")" || return 1
  work="$(mktemp -d)"
  rc=0
  tree="$(_queue_build "$work" "$base" "${srcs[@]}")" || rc=$?
  if [ "$rc" -eq 3 ]; then
    rm -rf "$work"
    _queue_record_gate "$purpose" "$ids" "$base" "$tip" "unmergeable"
    _queue_announce "unit [${ids}] does not combine onto '${base}'"
    return 3
  fi
  if [ "$rc" -ne 0 ] || [ -z "$tree" ] || [ ! -d "$tree" ]; then
    rm -rf "$work"
    echo "ERROR: could not build the prospective merged result for [${ids}] onto '${base}'" >&2
    return 1
  fi

  _queue_announce "gating [${ids}] against the prospective merge of '${base}'@${tip} (${purpose})"
  rc=0
  (
    cd "$tree" || exit 1
    FORGE_QUEUE_UNIT="$ids" \
    FORGE_QUEUE_BASE="$base" \
    FORGE_QUEUE_GATED_TIP="$tip" \
    FORGE_QUEUE_TREE="$tree" \
      bash -c "${FORGE_QUEUE_GATE}"
  ) || rc=$?
  rm -rf "$work"

  if [ "$rc" -eq 0 ]; then verdict="pass"; else verdict="fail"; fi
  _queue_record_gate "$purpose" "$ids" "$base" "$tip" "$verdict"
  if [ "$rc" -eq 0 ]; then
    return 0
  fi
  return 1
}

_queue_record_gate() {
  local purpose="$1" ids="$2" base="$3" tip="$4" verdict="$5"
  _queue_update '.gate_runs += [{purpose:$p, unit:$u, base:$b, base_tip:$t, verdict:$v, at:$at}]' \
    --arg p "$purpose" --arg u "$ids" --arg b "$base" --arg t "$tip" \
    --arg v "$verdict" --arg at "$(_queue_now)"
}

# -----------------------------------------------------------------------------
# Outcomes
# -----------------------------------------------------------------------------

# _queue_eject — the offender leaves; the innocents stay queued.
#
# The work item is deliberately NOT recorded as delivered: the record says
# integration REJECTED it, and why. The queue does not talk to the board — the
# drain reads this ledger and writes it back (change-flow.md § Publishing) —
# because a forge-side component reaching into the board port would be exactly
# the boundary violation both contracts exist to forbid.
_queue_eject() {
  local id="$1" reason="$2" wi
  wi="$(_queue_field "$id" work_item)"
  _queue_update '
      .entries  = [.entries[] | select(.id != $id)]
    | .outcomes += [{id:$id, work_item:$wi, outcome:"rejected", reason:$r, at:$at}]' \
    --arg id "$id" --arg wi "$wi" --arg r "$reason" --arg at "$(_queue_now)" || return 1
  _queue_announce "EJECTED ${id}${wi:+ (${wi})} — ${reason}"
  _queue_announce "${wi:-that change} is NOT delivered: integration rejected it. Record the rejection and the reason against the work item."
  jq -n --arg id "$id" --arg wi "$wi" --arg r "$reason" \
    '{id:$id, work_item:$wi, outcome:"rejected", reason:$r}'
  return 0
}

_queue_finish() {
  local id="$1" outcome="$2" detail="$3" wi
  wi="$(_queue_field "$id" work_item)"
  _queue_update '
      .entries  = [.entries[] | select(.id != $id)]
    | .outcomes += [{id:$id, work_item:$wi, outcome:$o, reason:$r, at:$at}]' \
    --arg id "$id" --arg wi "$wi" --arg o "$outcome" --arg r "$detail" \
    --arg at "$(_queue_now)" || return 1
  _queue_announce "${outcome} ${id}${wi:+ (${wi})} — ${detail}"
  return 0
}

# -----------------------------------------------------------------------------
# Attribution
# -----------------------------------------------------------------------------

# _queue_attribute <base> <failure-code> <id>... — a unit failed; find the
# offender.
#
# Narrow by halving and re-gating each half against the same base. A single
# entry that fails IS the offender. When every narrowed subset passes on its
# own, the failure is an interaction between changes and no single offender
# exists: that is stated and the queue degrades to serialized, which localizes
# the interaction to the change that actually cannot go on top.
#
# <failure-code> is the code that condemned the CURRENT set (1 gate red, 3 the
# set does not combine), so the ejection record names the real reason rather
# than assuming one.
_queue_attribute() {
  local base="$1" code="$2"; shift 2
  local n=$#
  local rc=0 id

  if [ "$n" -eq 1 ]; then
    if [ "$code" -eq 3 ]; then
      _queue_eject "$1" "it does not combine onto '${base}' — rebase it onto the current base and offer it again" >/dev/null
    else
      _queue_eject "$1" "the mandatory gates failed against the prospective merged result" >/dev/null
    fi
    return 0
  fi

  local half=$(( n / 2 ))
  local -a left=() right=()
  local i=1
  for id in "$@"; do
    if [ "$i" -le "$half" ]; then left+=("$id"); else right+=("$id"); fi
    i=$((i + 1))
  done

  _queue_announce "batch of ${n} failed — narrowing to attribute it (${#left[@]} then ${#right[@]})"

  rc=0
  _queue_gate_set attribution "$base" "${left[@]}" || rc=$?
  if [ "$rc" -ne 0 ]; then
    _queue_attribute "$base" "$rc" "${left[@]}"
    return 0
  fi
  rc=0
  _queue_gate_set attribution "$base" "${right[@]}" || rc=$?
  if [ "$rc" -ne 0 ]; then
    _queue_attribute "$base" "$rc" "${right[@]}"
    return 0
  fi

  _queue_degrade "the failing batch could not be attributed to one change — every narrowed subset passed on its own, so the failure is an interaction between changes"
  return 0
}

# -----------------------------------------------------------------------------
# Landing
# -----------------------------------------------------------------------------

_queue_land_entry() {
  local id="$1" mode="$2" strategy out rc=0
  strategy="$(_queue_field "$id" strategy)"
  [ -n "$strategy" ] || strategy="squash"
  local -a args=("$id" --strategy "$strategy")
  if [ "$mode" = "native-batched" ]; then
    args+=(--enqueue)
  fi
  out="$(land_proposal "${args[@]}")" || rc=$?
  if [ "$rc" -ne 0 ]; then
    return "$rc"
  fi
  printf '%s\n' "$out"
  return 0
}

# -----------------------------------------------------------------------------
# Unit selection
# -----------------------------------------------------------------------------

_QUEUE_UNIT_IDS=""
_QUEUE_UNIT_BASE=""

# _queue_next_unit <mode> <max> — the next unit to integrate, in queue order.
#
# Serialized takes one. A batching mode takes up to <max> CONSECUTIVE entries
# sharing the head entry's target branch: two changes onto different branches
# are not one merged unit, and gating them together would prove nothing about
# either.
_queue_next_unit() {
  local mode="$1" max="$2"
  [ "$mode" = "serialized" ] && max=1
  _QUEUE_UNIT_BASE="$(_queue_jq -r '.entries[0].target_branch // ""')"
  [ -n "$_QUEUE_UNIT_BASE" ] || { _QUEUE_UNIT_IDS=""; return 1; }
  _QUEUE_UNIT_IDS="$(_queue_jq -r --arg b "$_QUEUE_UNIT_BASE" --argjson max "$max" \
    '[.entries[] | select(.target_branch == $b) | .id] | .[0:$max] | join(" ")')"
  [ -n "$_QUEUE_UNIT_IDS" ] || return 1
  return 0
}

# -----------------------------------------------------------------------------
# Public operations
# -----------------------------------------------------------------------------

# enqueue <proposal-id> [--work-item <id>] [--strategy squash|rebase]
#
# ELIGIBILITY IS CHECKED HERE, and refusing is the whole point: a change that
# has not satisfied its mandatory review must not be able to reach the default
# branch by way of the queue. "Approved" is required — not merely "not
# rejected" — because `none` and `pending` are what an unreviewed change looks
# like, and the queue is the last place that distinction still exists.
enqueue() {
  local id="" work_item="" strategy="${FORGE_QUEUE_STRATEGY:-squash}"
  while [ $# -gt 0 ]; do
    case "$1" in
      --work-item) _forge_need_value --work-item $# || return 64; work_item="$2"; shift 2 ;;
      --work-item=*) work_item="${1#--work-item=}"; shift ;;
      --strategy) _forge_need_value --strategy $# || return 64; strategy="$2"; shift 2 ;;
      --strategy=*) strategy="${1#--strategy=}"; shift ;;
      -*) echo "usage: queue.sh enqueue <proposal-id> [--work-item <id>] [--strategy squash|rebase]" >&2; return 64 ;;
      *) if [ -z "$id" ]; then id="$1"; shift; else
           echo "usage: queue.sh enqueue <proposal-id> [--work-item <id>] [--strategy squash|rebase]" >&2; return 64
         fi ;;
    esac
  done
  if [ -z "$id" ]; then
    echo "usage: queue.sh enqueue <proposal-id> [--work-item <id>] [--strategy squash|rebase]" >&2
    return 64
  fi
  if ! _queue_valid_id "$id"; then
    echo "ERROR: '$id' is not a valid proposal id (expected [A-Za-z0-9._/-]+)" >&2
    return 64
  fi
  case "$strategy" in
    squash|rebase) ;;
    *) echo "ERROR: unknown merge strategy '$strategy' (expected squash|rebase)" >&2; return 64 ;;
  esac

  _queue_init || return 1
  _queue_lock || return 1

  local rc=0 refusal=""

  local already
  already="$(_queue_jq -r --arg id "$id" '[.entries[] | select(.id == $id)] | length')"
  if [ "$already" != "0" ]; then
    refusal="it is already in the queue"
  fi

  local prop="" state="" target="" src_branch=""
  if [ -z "$refusal" ]; then
    rc=0
    prop="$(get_proposal "$id")" || rc=$?
    if [ "$rc" -ne 0 ]; then
      refusal="the proposal could not be read, so nothing about it is known"
    else
      state="$(jq -r '.state // ""' <<<"$prop")"
      target="$(jq -r '.target_branch // ""' <<<"$prop")"
      src_branch="$(jq -r '.source_branch // ""' <<<"$prop")"
      if [ "$state" != "open" ]; then
        refusal="the proposal is '${state:-unknown}', not open"
      elif [ -z "$target" ] || [ -z "$src_branch" ]; then
        refusal="its source or target branch could not be determined"
      fi
    fi
  fi

  if [ -z "$refusal" ]; then
    rc=0
    local reviews="" verdict=""
    reviews="$(get_reviews "$id")" || rc=$?
    if [ "$rc" -ne 0 ]; then
      refusal="its mandatory review could not be read, and an unreadable review is not an approval"
    else
      verdict="$(jq -r '.verdict // "unreadable"' <<<"$reviews")"
      case "$verdict" in
        approved) ;;
        changes_requested) refusal="a reviewer requested changes" ;;
        *) refusal="its mandatory review is not satisfied (reviews: ${verdict})" ;;
      esac
    fi
  fi

  if [ -n "$refusal" ]; then
    _queue_unlock
    echo "ERROR: refusing to queue proposal ${id}: ${refusal}." >&2
    echo "       The integration queue is not a way around a gate; it is the gate." >&2
    echo "       Resolve it and offer the change again — there is no override flag." >&2
    return 3
  fi

  _queue_update '.entries += [{id:$id, work_item:$wi, source_branch:$s, target_branch:$b,
                               strategy:$st, state:"queued", enqueued_at:$at}]' \
    --arg id "$id" --arg wi "$work_item" --arg s "$src_branch" --arg b "$target" \
    --arg st "$strategy" --arg at "$(_queue_now)" || { _queue_unlock; return 1; }

  local position
  position="$(_queue_jq -r '.entries | length')"
  _queue_unlock
  _queue_announce "queued ${id}${work_item:+ (${work_item})} onto '${target}' at position ${position}"
  jq -n --arg id "$id" --arg wi "$work_item" --arg b "$target" --argjson p "$position" \
    '{id:$id, work_item:$wi, target_branch:$b, position:$p, state:"queued"}'
  return 0
}

# status — what is queued, in what order, and under which mode. Readable WHILE
# integration is running: readers never take the lock and the state file is
# replaced atomically, so this answers mid-run rather than blocking on it.
status() {
  _queue_init || return 1
  local mode="" reason="" rc=0 in_flight
  # The RECORDED mode is authoritative only while an integration is in flight —
  # that is the mode actually in effect, degradations included. Once the run is
  # over, reporting the recorded value would answer a question about the past
  # with the confidence of the present, so the mode is resolved fresh.
  in_flight="$(_queue_jq -r '[.entries[] | select(.state == "integrating")] | length')"
  if [ "$in_flight" != "0" ]; then
    mode="$(_queue_jq -r '.mode')"
    reason="$(_queue_jq -r '.mode_reason')"
  fi
  if [ -z "$mode" ]; then
    local answer
    answer="$(_queue_resolve_mode)" || rc=$?
    [ "$rc" -ne 0 ] && return "$rc"
    mode="${answer%%|*}"
    reason="${answer#*|}"
  fi
  _queue_jq --arg m "$mode" --arg r "$reason" \
    '{mode: $m,
      mode_reason: $r,
      batching: .batching,
      batching_reason: .batching_reason,
      depth: (.entries | length),
      entries: [.entries | to_entries[] | {position: (.key + 1)} + (.value | {id, work_item, target_branch, state})],
      gate_executions: (.gate_runs | length)}'
}

# mode — the negotiated mode, on stdout; the reason on stderr.
mode() {
  _queue_init || return 1
  local answer rc=0
  answer="$(_queue_resolve_mode)" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  _queue_announce "mode in effect: ${answer%%|*} — ${answer#*|}"
  echo "${answer%%|*}"
}

# outcomes — the integration ledger: what merged, what was handed to a native
# queue, and what integration rejected (and why).
outcomes() {
  _queue_init || return 1
  _queue_jq '.outcomes'
}

# integrate — drain the queue.
integrate() {
  local max_batch="${FORGE_QUEUE_MAX_BATCH:-8}"
  while [ $# -gt 0 ]; do
    case "$1" in
      --max) _forge_need_value --max $# || return 64; max_batch="$2"; shift 2 ;;
      --max=*) max_batch="${1#--max=}"; shift ;;
      *) echo "usage: queue.sh integrate [--max <n>]" >&2; return 64 ;;
    esac
  done
  case "$max_batch" in
    ''|*[!0-9]*) echo "ERROR: --max must be a positive integer" >&2; return 64 ;;
  esac
  [ "$max_batch" -ge 1 ] || { echo "ERROR: --max must be at least 1" >&2; return 64; }

  _queue_gate_declared || return $?
  _queue_init || return 1
  _queue_lock || return 1

  local mode rc=0 ejected=0 landed=0 dry_run=0 rounds=0 max_rounds="${FORGE_QUEUE_MAX_ROUNDS:-200}"

  # No-write is resolved and ANNOUNCED before anything runs, for the same
  # reason the port resolves it first: a run that gates honestly and lands
  # nothing must not look like a run that landed everything.
  _forge_require_adapter _adapter_is_nowrite || { _queue_unlock; return $?; }
  if _adapter_is_nowrite; then
    _queue_announce "the forge adapter is in no-write mode — the mandatory gates will run, and NOTHING will be landed"
  fi

  mode="$(_queue_set_mode)" || { _queue_unlock; return 1; }

  while :; do
    rounds=$((rounds + 1))
    if [ "$rounds" -gt "$max_rounds" ]; then
      echo "ERROR: the integration queue made no progress in ${max_rounds} rounds — stopping" >&2
      _queue_unlock
      return 1
    fi

    # Re-read the mode every round: attribution may have degraded it, and a
    # degraded mode that only took effect on the NEXT run would be exactly the
    # silent-degradation failure this file exists to prevent.
    mode="$(_queue_jq -r '.mode')"

    if ! _queue_next_unit "$mode" "$max_batch"; then
      break
    fi
    local base="$_QUEUE_UNIT_BASE"
    local -a unit=()
    local u
    for u in $_QUEUE_UNIT_IDS; do unit+=("$u"); done

    _queue_mark integrating "${unit[@]}"

    local tip_before
    tip_before="$(_queue_base_tip "$base")" || { _queue_unlock; return 1; }

    rc=0
    _queue_gate_set unit "$base" "${unit[@]}" || rc=$?

    if [ "$rc" -ne 0 ]; then
      _queue_mark queued "${unit[@]}"
      local before_depth after_depth
      before_depth="$(_queue_jq -r '.entries | length')"
      _queue_attribute "$base" "$rc" "${unit[@]}"
      after_depth="$(_queue_jq -r '.entries | length')"
      ejected=$((ejected + before_depth - after_depth))
      continue
    fi

    # A pass against a base that has since moved is a pass against something
    # that is not what will merge. It is discarded, not reused.
    local tip_after
    tip_after="$(_queue_base_tip "$base")" || { _queue_unlock; return 1; }
    if [ "$tip_after" != "$tip_before" ]; then
      _queue_announce "'${base}' advanced from ${tip_before} to ${tip_after} while [${_QUEUE_UNIT_IDS}] was gating"
      _queue_announce "that result was against a stale base and is NOT sufficient to merge — re-gating against the new base"
      _queue_mark queued "${unit[@]}"
      continue
    fi

    # The unit passed against what will actually merge. Land its members in
    # queue order — one gate execution, N merges, which is what batching buys.
    local failed=0 id out
    for id in "${unit[@]}"; do
      rc=0
      out="$(_queue_land_entry "$id" "$mode")" || rc=$?
      if [ "$rc" -ne 0 ]; then
        _queue_eject "$id" "the forge port refused to land it (exit ${rc}) after it passed the mandatory gates" >/dev/null
        ejected=$((ejected + 1))
        failed=1
        break
      fi
      # The port's own outcome vocabulary is carried through verbatim. Reading
      # `dry-run` as `merged` would be the exact failure the forge contract was
      # written to prevent — reporting a landing that never happened — and a
      # no-write run is precisely when nothing has happened.
      local outcome
      outcome="$(jq -r '.outcome // "landed"' <<<"$out" 2>/dev/null || echo landed)"
      case "$outcome" in
        enqueued)
          _queue_finish "$id" "enqueued" "handed to the platform's native merge queue after passing the mandatory gates"
          landed=$((landed + 1)) ;;
        dry-run)
          _queue_finish "$id" "dry-run" "no-write mode: the mandatory gates ran, and NOTHING was landed"
          dry_run=$((dry_run + 1)) ;;
        *)
          _queue_finish "$id" "merged" "landed on '${base}' after the mandatory gates passed against the prospective merged result"
          landed=$((landed + 1)) ;;
      esac
    done
    if [ "$failed" -eq 1 ]; then
      # The rest of the unit keeps its place but loses its gate result: the
      # content it was gated with is no longer what would merge.
      _queue_mark queued "${unit[@]}"
    fi
  done

  _queue_unlock
  local remaining
  remaining="$(_queue_jq -r '.entries | length')"
  _queue_announce "integration finished in mode '${mode}': ${landed} landed, ${dry_run} announced-only (no-write), ${ejected} ejected, ${remaining} still queued"
  jq -n --arg m "$mode" --argjson l "$landed" --argjson d "$dry_run" \
        --argjson e "$ejected" --argjson r "$remaining" \
    '{mode:$m, landed:$l, dry_run:$d, ejected:$e, queued:$r}'
  # An ejection is not a crash, but it is NOT success either: the caller has a
  # work item to write back as rejected, and a 0 here would let it skip that.
  if [ "$ejected" -gt 0 ]; then
    return 4
  fi
  return 0
}

# -----------------------------------------------------------------------------
# CLI dispatch — active ONLY when executed, not when sourced (same reasoning as
# port.sh: an executed file that silently sources-and-exits reads as an empty
# result rather than a wrong invocation).
# -----------------------------------------------------------------------------
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  _qcmd="${1:-}"; shift || true
  if [ -n "$_qcmd" ] && case " $_QUEUE_PUBLIC_FNS " in *" $_qcmd "*) true ;; *) false ;; esac; then
    "$_qcmd" "$@"
  else
    echo "usage: queue.sh <command> [args...]" >&2
    echo "commands: $_QUEUE_PUBLIC_FNS" >&2
    echo "contract: docs/forge-port.md (v${FORGE_CONTRACT_VERSION}) — the queue calls that port" >&2
    exit 64  # EX_USAGE
  fi
fi
