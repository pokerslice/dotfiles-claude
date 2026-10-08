#!/usr/bin/env bash
# shellcheck disable=SC2016
# (jq filters are intentionally single-quoted: `$id`, `$n`, `$op` etc. are jq
#  variables bound with --arg, so the SHELL must not expand them.)
#
# mock.sh — the reference forge adapter: file-backed, offline, no credentials.
#
# A complete propose → checks → land cycle is rehearsable with no network and no
# platform account. This is what makes the forge port testable at all, and what
# the pull-request-gating conformance run exercises.
#
# ---------------------------------------------------------------------------
# TWO HALVES, DELIBERATELY SEPARATED
# ---------------------------------------------------------------------------
# _mockapi_*  — the SIMULATED PLATFORM. It stands in for the vendor's servers:
#               it owns the state file, applies the licence/visibility gating a
#               real service applies, refuses resources the account's plan does
#               not include, and records every call it receives.
# _adapter_*  — the ADAPTER. It may only call _mockapi_* and derive from the
#               answers, exactly as github.sh derives from `gh api` answers.
#
# The separation is the point. Capability answers must come from the platform's
# own metadata, so the licence rules live in the simulated service — never in
# the capability logic. Two state files differing ONLY in account.plan (or only
# in account.visibility) therefore produce different capability sets, which is
# the licence-dependence scenario made provable offline.
#
# State: $FORGE_MOCK_STATE, default <repo root>/.claude/mock-forge.json.
# Tests point it at a temp file; nothing here ever touches a network.
#
# Auth: the mock has no credentials by construction. It declares
# $FORGE_MOCK_AUTH_CAPABILITY (default user-session) so the auth contract can be
# exercised for all three classes offline. FORGE_DRY_RUN=1 or
# FORGE_MOCK_NO_IDENTITY=1 puts it in the announced no-write mode;
# FORGE_MOCK_IDENTITY_REJECTED=1 simulates an identity the platform REFUSES,
# which must stay a hard failure and must never degrade into no-write.
#
# CONCURRENCY: most state writes are rewritten read-then-write with no locking,
# so two concurrent runs against the same state can still interleave. The one
# exception is LANDING: land is a check-then-act (read "open", enforce branch
# protection, mark merged, MOVE the target branch), so it runs under a mkdir
# mutex beside the state file (see the landing-mutex note below) — the same
# atomic primitive the integration queue (scripts/forge/queue.sh) locks its own
# state with. Serialized lands are what makes racing integrates rehearsable
# offline: one wins, the loser reads the advanced tip and re-gates rather than
# double-landing. The simulated platform models licence gating, branch
# protection and a branch tip that MOVES when something merges into it.
set -euo pipefail

_MOCK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "${_MOCK_DIR}/lib.sh"
unset _MOCK_DIR

# -----------------------------------------------------------------------------
# State file
# -----------------------------------------------------------------------------

_mock_state_path() {
  if [ -n "${FORGE_MOCK_STATE:-}" ]; then
    echo "$FORGE_MOCK_STATE"
    return 0
  fi
  local root
  if root="$(git rev-parse --show-toplevel 2>/dev/null)" && [ -n "$root" ]; then
    echo "${root}/.claude/mock-forge.json"
  else
    echo "./.claude/mock-forge.json"
  fi
}

# _mock_seed — the default simulated account. Deliberately a plan that DOES
# offer a queue, so the licence tests have to change an input to see a
# difference rather than starting at "everything off".
_mock_seed() {
  cat <<'JSON'
{
  "contract_version": "1.3.0",
  "account": { "plan": "team", "visibility": "private" },
  "settings": {
    "allow_squash_merge": true,
    "allow_rebase_merge": true,
    "allow_auto_merge": true,
    "merge_queue_configured": true,
    "max_entries_to_merge": 5,
    "required_status_checks": { "*": ["ci"] }
  },
  "default_branch": "main",
  "branches": ["main"],
  "branch_tips": { "main": "tip-0" },
  "next_tip": 1,
  "seed_checks": [ { "name": "ci", "verdict": "passing" } ],
  "seed_reviews": [ { "reviewer": "reviewer-1", "verdict": "approved" } ],
  "next_id": 1,
  "proposals": {},
  "attempts": []
}
JSON
}

_mock_init() {
  local f; f="$(_mock_state_path)"
  if [ ! -f "$f" ]; then
    mkdir -p "$(dirname "$f")"
    _mock_seed >"$f"
  fi
  if ! jq empty "$f" >/dev/null 2>&1; then
    echo "ERROR: mock forge state is not valid JSON: $f" >&2
    return 1
  fi
  return 0
}

_mock_jq() {
  local f; f="$(_mock_state_path)"
  jq "$@" "$f"
}

# _mock_update <jq-filter> [jq-args...] — rewrite the state file atomically
_mock_update() {
  local filter="$1"; shift
  local f tmp
  f="$(_mock_state_path)"
  tmp="$(mktemp)"
  if jq "$@" "$filter" "$f" >"$tmp"; then
    mv "$tmp" "$f"
    return 0
  fi
  rm -f "$tmp"
  echo "ERROR: mock forge state update failed" >&2
  return 1
}

# -----------------------------------------------------------------------------
# The simulated platform (_mockapi_*)
# -----------------------------------------------------------------------------

# _mockapi_record — every call that reaches the simulated platform is recorded.
# This is what makes "the caller did NOT attempt an undeclared capability"
# provable: the absence of a record is the evidence.
_mockapi_record() {
  local op="$1" detail="${2:-}"
  _mock_update '.attempts += [{"op":$op,"detail":$d}]' --arg op "$op" --arg d "$detail"
}

# _mock_identity_rejected — an identity EXISTS and the platform refuses it.
# Distinct from no-identity by construction, because conflating the two is the
# 2026-09 incident: an expired credential made every run "succeed" while the
# writes were rejected.
_mock_identity_rejected() {
  [ "${FORGE_MOCK_IDENTITY_REJECTED:-}" = "1" ]
}

_mock_nowrite() {
  # A rejected identity is never no-write: it is a failure, and it must stay
  # distinguishable from "nobody was logged in".
  _mock_identity_rejected && return 1
  [ "${FORGE_DRY_RUN:-}" = "1" ] && return 0
  [ "${FORGE_MOCK_NO_IDENTITY:-}" = "1" ] && return 0
  return 1
}

# _mockapi_auth — the simulated platform's own authorization check. A rejected
# identity is refused HERE, at the service, so a test asserting on the platform
# call log sees the refusal rather than a successful call.
_mockapi_auth() {
  if _mock_identity_rejected; then
    echo "  mock-platform: 401 — the supplied identity was rejected (expired or revoked)" >&2
    return 77
  fi
  return 0
}

# _mock_guard_identity — the adapter's mapping of that refusal onto the
# contract: a hard failure naming the identity and the remedy. Never exit 0 and
# never the reserved exit 2.
_mock_guard_identity() {
  if _mock_identity_rejected; then
    _forge_reject_identity "the mock platform identity" \
      "the platform rejected it (expired or revoked)" \
      "unset FORGE_MOCK_IDENTITY_REJECTED (stands in for re-authenticating)"
    return 1
  fi
  return 0
}

# _mockapi_plan_offers <feature> — the service's own licence gating.
# Modelled on how a real code host gates features: by subscription tier and by
# repository visibility, never by "which vendor am I".
_mockapi_plan_offers() {
  local feature="$1" plan visibility
  plan="$(_mock_jq -r '.account.plan')"
  visibility="$(_mock_jq -r '.account.visibility')"
  case "$feature" in
    merge_queue)
      # Offered on public repositories, or on the paid tiers.
      [ "$visibility" = "public" ] && return 0
      case "$plan" in team|enterprise) return 0 ;; esac
      return 1 ;;
    branch_protection)
      # Offered on public repositories, or on anything above the free tier.
      [ "$visibility" = "public" ] && return 0
      [ "$plan" != "free" ] && return 0
      return 1 ;;
    *) return 1 ;;
  esac
}

# _mockapi_repo — the repository resource (settings the account can actually use)
_mockapi_repo() {
  _mockapi_auth || return $?
  _mockapi_record repo ""
  local auto_merge="false"
  # A real service does not expose auto-merge on an account whose plan has no
  # branch protection, so neither does this one.
  if _mockapi_plan_offers branch_protection; then
    auto_merge="$(_mock_jq -r '.settings.allow_auto_merge')"
  fi
  _mock_jq --argjson am "$auto_merge" \
    '{allow_squash_merge: .settings.allow_squash_merge,
      allow_rebase_merge: .settings.allow_rebase_merge,
      allow_auto_merge: $am,
      default_branch: .default_branch}'
}

# _mockapi_merge_queue — the merge-queue resource. Refuses (non-zero) when the
# account's plan does not include it, the way a real service refuses.
_mockapi_merge_queue() {
  _mockapi_auth || return $?
  _mockapi_record merge_queue ""
  if ! _mockapi_plan_offers merge_queue; then
    echo "  mock-platform: merge queue is not available on this plan/visibility" >&2
    return 1
  fi
  _mock_jq '{configured: .settings.merge_queue_configured,
             maximum_entries_to_merge: .settings.max_entries_to_merge}'
}

# _mockapi_protection <branch> — the branch-protection resource FOR A BRANCH.
#
# Per-branch, because that is how real platforms work and because a simulated
# platform that answered one protection for every branch made the "protected
# main, unprotected release/1.2" divergence structurally untestable — the suite
# could not have caught the port applying main's answer to another target.
# settings.required_status_checks maps branch -> checks, with "*" as the
# fallback for branches not named.
_mockapi_protection() {
  _mockapi_auth || return $?
  local branch="${1:-}"
  [ -z "$branch" ] && branch="$(_mock_jq -r '.default_branch')"
  _mockapi_record protection "$branch"
  if ! _mockapi_plan_offers branch_protection; then
    echo "  mock-platform: branch protection is not available on this plan/visibility" >&2
    return 1
  fi
  _mock_jq --arg b "$branch" \
    '{branch: $b,
      required_status_checks: (.settings.required_status_checks[$b]
                               // .settings.required_status_checks["*"]
                               // [])}'
}

# _mockapi_advance_branch <branch> — MOVE A BRANCH TO A FRESH TIP, the way any
# merge into it would.
#
# Added for the integration queue (REQ-512). "The gates ran against what
# actually merges" is only provable against a platform where a merge moves the
# branch it merged into: without that, a result gated against yesterday's base
# is indistinguishable from one gated against today's, and the staleness check
# the queue exists to perform would be asserted against a constant. Tips are
# opaque tokens, not hashes — the simulated platform has no object store, and
# pretending otherwise would be the kind of fake answer this adapter refuses
# everywhere else.
#
# There is deliberately no READ accessor here. `branch_tip` is not an operation
# in docs/forge-port.md, and an adapter-private reader that no adapter entry
# point calls is dead code wearing a contract's clothes; the queue resolves a
# base tip through git (or through FORGE_QUEUE_BASE_TIP), never through the
# forge port. Should the port ever gain that operation, it arrives with a
# contract entry and a conformance test, not as an orphan function.
_mockapi_advance_branch() {
  local branch="$1" next
  next="$(_mock_jq -r '.next_tip')"
  _mock_update '.branch_tips[$b] = ("tip-" + ($n | tostring)) | .next_tip = (.next_tip + 1)' \
    --arg b "$branch" --argjson n "$next"
}

_mockapi_create_branch() {
  _mockapi_auth || return $?
  local name="$1" from="$2"
  _mockapi_record create_branch "$name from $from"
  local exists
  exists="$(_mock_jq -r --arg n "$name" '[.branches[] | select(. == $n)] | length')"
  if [ "$exists" != "0" ]; then
    echo "  mock-platform: branch already exists: $name" >&2
    return 1
  fi
  local base_exists
  base_exists="$(_mock_jq -r --arg n "$from" '[.branches[] | select(. == $n)] | length')"
  if [ "$base_exists" = "0" ]; then
    echo "  mock-platform: base ref does not exist: $from" >&2
    return 1
  fi
  _mock_update '.branches += [$n] | .branch_tips[$n] = (.branch_tips[$f] // "tip-0")' \
    --arg n "$name" --arg f "$from" || return 1
  echo "$name"
}

_mockapi_propose_change() {
  _mockapi_auth || return $?
  local branch="$1" base="$2" title="$3" body="$4"
  _mockapi_record propose_change "$branch -> $base"
  local have
  have="$(_mock_jq -r --arg n "$branch" '[.branches[] | select(. == $n)] | length')"
  if [ "$have" = "0" ]; then
    echo "  mock-platform: source branch does not exist: $branch" >&2
    return 1
  fi
  have="$(_mock_jq -r --arg n "$base" '[.branches[] | select(. == $n)] | length')"
  if [ "$have" = "0" ]; then
    echo "  mock-platform: target branch does not exist: $base" >&2
    return 1
  fi
  local id
  id="$(_mock_jq -r '.next_id')"
  _mock_update '
    .proposals[$id] = {
      id: $id, title: $t, source_branch: $s, target_branch: $b,
      state: "open", url: ("mock://proposal/" + $id), body: $body,
      head_sha: ("head-" + $id + "-1"),
      checks: .seed_checks, reviews: .seed_reviews, strategy: null
    }
    | .next_id = (.next_id + 1)' \
    --arg id "$id" --arg t "$title" --arg s "$branch" --arg b "$base" --arg body "$body" || return 1
  echo "$id"
}

_mockapi_proposal() {
  _mockapi_auth || return $?
  local id="$1"
  _mockapi_record get_proposal "$id"
  local found
  found="$(_mock_jq -r --arg id "$id" 'if .proposals[$id] then "yes" else "no" end')"
  if [ "$found" != "yes" ]; then
    echo "  mock-platform: no such proposal: $id" >&2
    return 1
  fi
  _mock_jq --arg id "$id" '.proposals[$id]'
}

# _mock_viewer — the identity the simulated platform sees calling it: the
# stand-in for GitHub's Query.viewer. FORGE_MOCK_VIEWER sets it (default
# mock-operator), so "another actor enqueued it" is a different login, exactly
# as it would be on a real code host.
_mock_viewer() {
  echo "${FORGE_MOCK_VIEWER:-mock-operator}"
}

# _mockapi_queue_entry <id> — the proposal's standing in the simulated
# platform's NATIVE merge queue, read in ONE snapshot of the platform record:
# its state, base, head, its queue entry (or null) and its auto-merge request
# (or null), and who is asking. This is the stand-in for GitHub's
# PullRequest.{mergeQueueEntry, autoMergeRequest}: queue membership is a
# resource of its own, NOT a proposal state — a queued proposal is still
# `open`, exactly as it is on a real code host (AB#634).
#
# Test knob: FORGE_MOCK_QUEUE_ENTRY_UNREADABLE makes the service refuse the read
# (a 5xx stands in for an outage), so a caller's fail-closed paths on an
# unreadable answer are testable: `1` refuses every read; `queued` refuses only
# a read of a proposal that HAS an entry (the outage begins after an enqueue);
# `first` refuses only the first read made against this state file (the outage
# ENDS before the next read), recorded in "<state>.qe-first-refused".
_mockapi_queue_entry() {
  _mockapi_auth || return $?
  local id="$1"
  _mockapi_record get_queue_entry "$id"
  local rec
  rec="$(_mock_jq -c --arg id "$id" --arg v "$(_mock_viewer)" '
    if .proposals[$id] then
      .proposals[$id] as $p
      | {number: $id, state: $p.state, target_branch: $p.target_branch,
         head_sha: ($p.head_sha // ("head-" + $id + "-1")), viewer: $v,
         queue_entry: ($p.queue_entry // null), auto_merge: ($p.auto_merge // null)}
    else null end')"
  if [ "$rec" = "null" ] || [ -z "$rec" ]; then
    echo "  mock-platform: no such proposal: $id" >&2
    return 1
  fi
  local outage=0 marker
  case "${FORGE_MOCK_QUEUE_ENTRY_UNREADABLE:-}" in
    1) outage=1 ;;
    queued) [ "$(jq -r '.queue_entry != null' <<<"$rec")" = "true" ] && outage=1 ;;
    first)
      marker="$(_mock_state_path).qe-first-refused"
      if [ ! -e "$marker" ]; then : >"$marker"; outage=1; fi ;;
  esac
  if [ "$outage" -eq 1 ]; then
    echo "  mock-platform: (test) 503 — the merge-queue entry could not be read" >&2
    return 1
  fi
  printf '%s\n' "$rec"
}

# -----------------------------------------------------------------------------
# Landing mutex
# -----------------------------------------------------------------------------
#
# The state file is rewritten read-then-write (see _mock_update), so the land
# critical section — read a proposal's state, enforce branch protection, mark it
# merged, and MOVE the target branch — is a check-then-act. Two concurrent lands
# with no lock both read "open", both pass the gate, and both advance the target
# branch: a double-land, the exact race the integration queue exists to prevent
# and that could not be rehearsed offline until this platform grew a lock.
#
# The lock is a directory beside the state file, taken with mkdir — the same
# atomic primitive scripts/forge/queue.sh locks its own state with, because
# there is no flock on macOS. Held across the whole critical section, it makes
# the loser acquire only after the winner has merged and advanced the tip, so it
# reads the advanced state and re-gates on it (the proposal is no longer "open")
# instead of double-landing. It writes an owner file (pid/host/since) and is
# released by an EXIT/INT/TERM trap — the same discipline scripts/forge/queue.sh
# applies — so a killed or timed-out holder cannot orphan the directory and wedge
# every later land. FORGE_MOCK_LAND_LOCK_TRIES bounds the wait, mkdir attempts
# 0.05s apart, so genuine contention still fails cleanly rather than forever.
_MOCK_LAND_LOCK=""

# _mock_trap_cmd <signal> — the handler currently installed for <signal>, or
# empty. Mirrors scripts/forge/queue.sh: `trap -p` prints a re-inputtable
# `trap -- '<cmd>' SIG`, so it is re-parsed by the shell rather than unquoted by
# hand — a handler containing quotes would otherwise come back mangled.
_mock_trap_cmd() {
  local out
  out="$(trap -p "$1" 2>/dev/null)" || return 0
  [ -n "$out" ] || return 0
  ( eval "set -- $out" >/dev/null 2>&1 || exit 0; printf '%s' "${3:-}" )
}

# _mock_trap_add <command> — install <command> for EXIT/INT/TERM WITHOUT
# discarding a handler the caller already had, and without stacking a duplicate.
# Mirrors scripts/forge/queue.sh's _queue_trap_add: the mock is sourced by
# port.sh, and a sourced library that overwrites its caller's EXIT trap silently
# disables whatever cleanup that caller relied on.
_mock_trap_add() {
  local cmd="$1" sig existing
  for sig in EXIT INT TERM; do
    existing="$(_mock_trap_cmd "$sig")"
    # shellcheck disable=SC2064
    # (the handler is COMPOSED here, from the caller's existing one and ours —
    #  expanding at install time is the whole mechanism, not an accident.)
    if [ -n "$existing" ] && [ "$existing" != "$cmd" ]; then
      case "$existing" in
        *"$cmd"*) trap "$existing" "$sig" ;;
        *) trap "${cmd}; ${existing}" "$sig" ;;
      esac
    else
      trap "$cmd" "$sig"
    fi
  done
}

_mock_land_lock() {
  local lock tries i owner
  lock="$(_mock_state_path).land.lock"
  tries="${FORGE_MOCK_LAND_LOCK_TRIES:-600}"
  case "$tries" in
    ''|*[!0-9]*) echo "ERROR: FORGE_MOCK_LAND_LOCK_TRIES must be a positive integer" >&2; return 1 ;;
  esac
  mkdir -p "$(dirname "$lock")"
  i=0
  while ! mkdir "$lock" 2>/dev/null; do
    i=$((i + 1))
    if [ "$i" -ge "$tries" ]; then
      owner="$(cat "${lock}/owner" 2>/dev/null || true)"
      echo "  mock-platform: landing is held by another runner: $lock" >&2
      echo "                 Holder: ${owner:-unrecorded (the lock has no owner file)}" >&2
      echo "                 Waited ${i} attempts (~$((i / 20))s). If that holder is not running, remove it: rm -rf '$lock'" >&2
      return 1
    fi
    sleep 0.05
  done
  # Record WHO holds it — the only useful thing to say about a lock you cannot
  # get. Same fields queue.sh writes: pid/host/since.
  printf 'pid=%s host=%s since=%s\n' "$$" "$(hostname 2>/dev/null || echo '?')" \
    "$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || echo '?')" \
    >"${lock}/owner" 2>/dev/null || true
  _MOCK_LAND_LOCK="$lock"
  # Release on abnormal exit too: a holder killed or timed-out mid-critical
  # section must not orphan the directory and hard-fail every later land.
  # _mock_land_unlock is guarded on _MOCK_LAND_LOCK, so it is idempotent — the
  # normal release before return clears the guard, leaving this trap firing a
  # no-op that can never clobber a later lock.
  _mock_trap_add '_mock_land_unlock'
  return 0
}

_mock_land_unlock() {
  [ -n "$_MOCK_LAND_LOCK" ] || return 0
  rm -f "${_MOCK_LAND_LOCK}/owner" 2>/dev/null || true
  rmdir "$_MOCK_LAND_LOCK" 2>/dev/null || true
  _MOCK_LAND_LOCK=""
  return 0
}

_mockapi_land() {
  _mockapi_auth || return $?
  # Serialize the check-then-act land critical section under the landing mutex
  # (see the note above): the read of "open" and the write of "merged" must not
  # straddle another lander's write, or both would land and the target branch
  # would advance twice.
  _mock_land_lock || return 1
  local rc=0
  _mockapi_land_locked "$@" || rc=$?
  _mock_land_unlock
  return "$rc"
}

# _mockapi_land_locked — the land critical section, run while the landing mutex
# is held. Everything that reads the proposal's state and then mutates it lives
# here, so a second lander sees the merged state and re-gates instead of
# double-landing.
_mockapi_land_locked() {
  local id="$1" strategy="$2" enqueue="$3"
  if [ "$enqueue" = "1" ]; then
    _mockapi_record enqueue "$id strategy=$strategy"
  else
    _mockapi_record land "$id strategy=$strategy"
  fi
  local state
  state="$(_mock_jq -r --arg id "$id" '.proposals[$id].state // "missing"')"
  if [ "$state" = "missing" ]; then
    echo "  mock-platform: no such proposal: $id" >&2
    return 1
  fi
  if [ "$state" != "open" ]; then
    echo "  mock-platform: proposal $id is '$state', not open — refusing to land" >&2
    return 1
  fi
  # A proposal already in the native merge queue — or armed to join it —
  # belongs to the queue: it is neither merged around it nor handed over again.
  local queued
  queued="$(_mock_jq -r --arg id "$id" 'if .proposals[$id].queue_entry or .proposals[$id].auto_merge then "yes" else "no" end')"
  if [ "$queued" = "yes" ]; then
    echo "  mock-platform: proposal $id is already in (or armed for) the merge queue — refusing to land or enqueue it again" >&2
    return 1
  fi
  # Test knob (AB#634): FORGE_MOCK_ENQUEUE_ARMS=1 models GitHub's
  # `gh pr merge --auto` on a proposal whose checks have not passed yet: the
  # enqueue does NOT enter the queue, it ARMS auto-merge (enabled_at /
  # enabled_by), and the proposal joins the queue later. The platform answers
  # success either way, which is exactly why a reconcile must know both shapes.
  if [ "$enqueue" = "1" ] && [ "${FORGE_MOCK_ENQUEUE_ARMS:-}" = "1" ]; then
    _mock_update '.proposals[$id].strategy = $s
                  | .proposals[$id].auto_merge = {enabled_at: $at, enabled_by: $who}' \
      --arg id "$id" --arg s "$strategy" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
      --arg who "$(_mock_viewer)" || return 1
    if [ "${FORGE_MOCK_LAND_FAIL_AFTER_MERGE:-}" = "1" ]; then
      echo "  mock-platform: (test) simulating a land interrupted AFTER the platform armed auto-merge" >&2
      return 137
    fi
    return 0
  fi
  # A platform that DECLARES required-checks enforcement must ENFORCE it.
  # Without this the simulation advertised protection it did not apply, so a
  # red merge would land here and the port's delegation path — the one that
  # hands the decision to the platform precisely because the platform enforces
  # it — would be tested against a platform that enforces nothing. That is the
  # bug class Phase 4c exists to catch, so the reference platform must not be
  # the thing that hides it.
  # Protection is enforced for the branch being merged INTO, not for the
  # repository's default branch.
  local landing_target
  landing_target="$(_mock_jq -r --arg id "$id" '.proposals[$id].target_branch // ""')"
  local required
  required="$(_mock_jq -r --arg b "$landing_target" \
    '(.settings.required_status_checks[$b] // .settings.required_status_checks["*"] // []) | length')"
  if _mockapi_plan_offers branch_protection && [ "${required:-0}" -gt 0 ]; then
    local red
    red="$(_mock_jq -r --arg id "$id" \
      '[.proposals[$id].checks[]? | select(.verdict == "failing" or .verdict == "pending")] | length')"
    if [ "${red:-0}" -gt 0 ]; then
      echo "  mock-platform: required status checks are not satisfied on proposal $id — merge into '$landing_target' refused by branch protection" >&2
      return 1
    fi
  fi
  if [ "$enqueue" = "1" ]; then
    # An ENQUEUE leaves the proposal `open` and gives it a queue entry. It used
    # to set state "enqueued" — a value outside get_proposal's contract
    # vocabulary (draft|open|merged|closed) that no real code host reports, so
    # anything reconciled against it would have been proven against a fiction
    # (AB#625 review, AB#634). Queue membership is its own resource, read
    # through get_queue_entry.
    # The entry records WHO enqueued it and WHEN, as GitHub's MergeQueueEntry
    # does (enqueuer, enqueuedAt): that is what lets a caller attribute an
    # entry to its own land rather than to anyone's.
    _mock_update '.proposals[$id].strategy = $s
                  | .proposals[$id].queue_entry = {
                      target_branch: $b, state: "QUEUED",
                      enqueued_at: $at, enqueuer: $who,
                      position: ([.proposals[] | select(.queue_entry != null
                                   and .queue_entry.target_branch == $b)] | length + 1)}' \
      --arg id "$id" --arg s "$strategy" --arg b "$landing_target" \
      --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg who "$(_mock_viewer)" || return 1
  else
    _mock_update '.proposals[$id].state = "merged" | .proposals[$id].strategy = $s' \
      --arg id "$id" --arg s "$strategy" || return 1
  fi
  # A merge MOVES the target branch. An enqueue does not: the change is sitting
  # in the platform's queue, and a simulated platform that advanced the branch
  # on enqueue would be claiming a merge that has not happened.
  if [ "$enqueue" != "1" ] && [ -n "$landing_target" ]; then
    _mockapi_advance_branch "$landing_target"
  fi
  # Test knob (AB#625, AB#634): simulate a land INTERRUPTED after the platform
  # completed the write — a killed/timed-out integrate (AB#622). The write above
  # is real (a merge, or an enqueue into the native queue); return non-zero so
  # the queue observes a FAILED land while the platform already holds the result,
  # the race the queue's land-reconcile must resolve to "merged" / "enqueued".
  if [ "${FORGE_MOCK_LAND_FAIL_AFTER_MERGE:-}" = "1" ]; then
    echo "  mock-platform: (test) simulating a land interrupted AFTER the platform completed the write" >&2
    return 137
  fi
  return 0
}

# -----------------------------------------------------------------------------
# The adapter (_adapter_*) — may only call _mockapi_* and derive
# -----------------------------------------------------------------------------

_adapter_create_branch() {
  _mock_guard_identity || return $?
  local name="$1" from="${2:-}"
  _mock_init || return 1
  if _mock_nowrite; then
    _forge_nowrite_intent "create branch '$name'" "from '${from:-<default branch>}'"
    echo "DRYRUN-$name"
    return 0
  fi
  [ -z "$from" ] && from="$(_mock_jq -r '.default_branch')"
  _mockapi_create_branch "$name" "$from"
}

_adapter_propose_change() {
  _mock_guard_identity || return $?
  local branch="$1" base="$2" title="$3" body_file="$4"
  _mock_init || return 1
  if _mock_nowrite; then
    _forge_nowrite_intent "propose '$branch' onto '$base'" "title: $title"
    echo "DRYRUN-PROPOSAL"
    return 0
  fi
  local body; body="$(cat "$body_file")"
  _mockapi_propose_change "$branch" "$base" "$title" "$body"
}

_adapter_get_proposal() {
  _mock_guard_identity || return $?
  local id="$1"
  _mock_init || return 1
  _mock_nowrite && { _forge_nowrite_read_refusal get_proposal; return $?; }
  local raw rc=0
  raw="$(_mockapi_proposal "$id")" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  # The contract's state vocabulary is closed (docs/forge-port.md § get_proposal).
  # A record holding anything else — e.g. the retired mock-only "enqueued" in a
  # state file written before AB#634 — is a failed read, never passed through.
  local st
  st="$(jq -r '.state // ""' <<<"$raw")"
  case "$st" in
    draft|open|merged|closed) ;;
    *) echo "ERROR: mock platform reports proposal $id in state '${st}', which is not in the contract vocabulary (draft|open|merged|closed)" >&2
       return 1 ;;
  esac
  # Expressed in the contract's vocabulary, not the platform's record shape.
  jq -n --argjson p "$raw" \
    '{id: $p.id, title: $p.title, source_branch: $p.source_branch,
      target_branch: $p.target_branch, state: $p.state, url: $p.url,
      head_sha: ($p.head_sha // ("head-" + $p.id + "-1"))}'
}

# _adapter_get_queue_entry — derived from the simulated platform's one-snapshot
# record, the way github.sh derives from PullRequest.{mergeQueueEntry,
# autoMergeRequest}: an UNMERGEABLE entry is `unmergeable`, any other entry is
# `queued`, an auto-merge request with no entry is `armed`, neither is
# `not_queued`. The id is the one the platform record carries, never this
# function's input. A failed read is a failure — never a guess.
_adapter_get_queue_entry() {
  _mock_guard_identity || return $?
  local id="$1"
  _mock_init || return 1
  _mock_nowrite && { _forge_nowrite_read_refusal get_queue_entry; return $?; }
  local rec rc=0
  rec="$(_mockapi_queue_entry "$id")" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  jq '{id: (.number | tostring), state: .state, target_branch: .target_branch,
       head_sha: .head_sha, viewer: .viewer,
       queue_state: (if   .queue_entry != null and .queue_entry.state == "UNMERGEABLE" then "unmergeable"
                     elif .queue_entry != null then "queued"
                     elif .auto_merge != null  then "armed"
                     else "not_queued" end),
       entry: (if .queue_entry == null then null
               else {enqueued_at: (.queue_entry.enqueued_at // null),
                     enqueuer: (.queue_entry.enqueuer // null)} end),
       auto_merge: (if .auto_merge == null then null
                    else {enabled_at: (.auto_merge.enabled_at // null),
                          enabled_by: (.auto_merge.enabled_by // null)} end)}' <<<"$rec"
}

_adapter_get_checks() {
  _mock_guard_identity || return $?
  local id="$1"
  _mock_init || return 1
  _mock_nowrite && { _forge_nowrite_read_refusal get_checks; return $?; }
  local raw rc=0
  raw="$(_mockapi_proposal "$id")" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  _mockapi_record get_checks "$id"
  jq -n --arg id "$id" --argjson p "$raw" '
    ($p.checks // []) as $c
    | {id: $id,
       verdict: (if   ($c | length) == 0                                    then "none"
                 elif ($c | map(select(.verdict == "failing")) | length) > 0 then "failing"
                 elif ($c | map(select(.verdict == "pending")) | length) > 0 then "pending"
                 else "passing" end),
       checks: $c}'
}

_adapter_get_reviews() {
  _mock_guard_identity || return $?
  local id="$1"
  _mock_init || return 1
  _mock_nowrite && { _forge_nowrite_read_refusal get_reviews; return $?; }
  local raw rc=0
  raw="$(_mockapi_proposal "$id")" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  _mockapi_record get_reviews "$id"
  jq -n --arg id "$id" --argjson p "$raw" '
    ($p.reviews // []) as $r
    | {id: $id,
       verdict: (if   ($r | length) == 0                                              then "none"
                 elif ($r | map(select(.verdict == "changes_requested")) | length) > 0 then "changes_requested"
                 elif ($r | map(select(.verdict == "approved")) | length) > 0          then "approved"
                 else "pending" end),
       reviews: $r}'
}

_adapter_land_proposal() {
  _mock_guard_identity || return $?
  local id="$1" strategy="$2" enqueue="$3"
  _mock_init || return 1
  if _mock_nowrite; then
    local what="land"; [ "$enqueue" = "1" ] && what="enqueue"
    _forge_nowrite_intent "$what proposal '$id'" "strategy: $strategy"
    return 0
  fi
  _mockapi_land "$id" "$strategy" "$enqueue"
}

# _adapter_get_capability — derive from what the simulated platform answers.
# There is no branch here on plan or vendor name: the plan gating lives in the
# service, and this half only reads its answers.
_adapter_get_capability() {
  _mock_guard_identity || return $?
  local key="$1"
  _mock_init || return 1
  if _mock_nowrite; then
    # No identity means no answers. Fail closed: declare nothing available, so
    # no caller attempts a feature whose availability was never established.
    _forge_announce "capability '$key' declared unavailable — reason: no-identity"
    echo "false"
    return 0
  fi

  local rc=0 repo queue protection
  case "$key" in
    strategy_squash)
      repo="$(_mockapi_repo)" || rc=$?
      [ "$rc" -ne 0 ] && return "$rc"
      jq -r '.allow_squash_merge' <<<"$repo" ;;
    strategy_rebase)
      repo="$(_mockapi_repo)" || rc=$?
      [ "$rc" -ne 0 ] && return "$rc"
      jq -r '.allow_rebase_merge' <<<"$repo" ;;
    auto_merge_on_green)
      repo="$(_mockapi_repo)" || rc=$?
      [ "$rc" -ne 0 ] && return "$rc"
      jq -r '.allow_auto_merge' <<<"$repo" ;;
    required_checks_enforcement)
      # The CAPABILITY answers for the default branch (a property of the
      # repository); the landing gate asks per-branch via
      # _adapter_enforcement_for_branch.
      if protection="$(_mockapi_protection "$(_mock_jq -r '.default_branch')" 2>/dev/null)"; then
        jq -r 'if (.required_status_checks | length) > 0 then true else false end' <<<"$protection"
      else
        echo "false"
      fi ;;
    native_merge_queue)
      if queue="$(_mockapi_merge_queue 2>/dev/null)"; then
        jq -r '.configured' <<<"$queue"
      else
        echo "false"
      fi ;;
    batched_merging)
      if queue="$(_mockapi_merge_queue 2>/dev/null)"; then
        jq -r 'if .configured and (.maximum_entries_to_merge > 1) then true else false end' <<<"$queue"
      else
        echo "false"
      fi ;;
    *)
      echo "ERROR: mock adapter cannot answer capability '$key'" >&2
      return 1 ;;
  esac
}

# _adapter_is_nowrite — lets the port resolve no-write mode BEFORE it starts
# asking capability questions, so a no-write run reports an announced intention
# instead of borrowing the reserved "not supported on this platform" outcome to
# explain that nobody asked the platform anything.
_adapter_is_nowrite() {
  _mock_nowrite
}

# _adapter_enforcement_for_branch — per-branch, from the simulated platform's
# protection resource for THAT branch.
_adapter_enforcement_for_branch() {
  _mock_guard_identity || return $?
  _mock_init || return 1
  # Fail closed with no identity: the landing gate must refuse rather than
  # waive on an answer that was never obtained.
  if _mock_nowrite; then echo "false"; return 0; fi
  local protection
  if protection="$(_mockapi_protection "$1" 2>/dev/null)"; then
    jq -r 'if (.required_status_checks | length) > 0 then true else false end' <<<"$protection"
  else
    echo "false"
  fi
}

_adapter_get_auth_capability() {
  echo "${FORGE_MOCK_AUTH_CAPABILITY:-user-session}"
}

_adapter_get_required_authority() {
  # The reference adapter needs no platform permission at all — it is offline.
  # It still states a least-authority set, because "none" is an answer and an
  # empty answer is a contract violation.
  cat <<'EOF'
local:read-write on the mock state file
EOF
}
