#!/usr/bin/env bash
# shellcheck disable=SC2016
# (The GraphQL query string is intentionally single-quoted: the GraphQL client
#  receives it literally and substitutes $variables via -f/-F, so the shell must
#  NOT expand them.)
#
# github.sh — GitHub forge adapter (pull requests via the `gh` CLI).
#
# Implements the forge-port contract (docs/forge-port.md) against GitHub:
#   branch        → a git branch published to the configured remote
#   proposal      → a pull request (its id is the PR number)
#   checks        → the PR's check runs / statuses
#   reviews       → the PR's reviews
#   land          → `gh pr merge`, with --auto when the queue is in use
#
# This adapter LIFTS the harness's existing de-facto `gh` usage — the commands
# that lived in the process and specialist definitions being retired — rather
# than reinventing it. The vocabulary translation (PR → proposal, SUCCESS →
# passing) is the new part; the commands are the ones already in use.
#
# Config: FORGE_GITHUB_OWNER, FORGE_GITHUB_REPO (from forge.env), optional
# FORGE_REMOTE (default origin). Never a credential (REQ-524).
#
# Auth: the `gh` CLI's ambient identity. No token is read from configuration.
# With no usable identity the adapter runs in the announced no-write mode.
set -euo pipefail

_FGH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "${_FGH_DIR}/lib.sh"
unset _FGH_DIR

_FGH_MODE=""         # LIVE | NO-WRITE | REJECTED, resolved once
_FGH_REPO_JSON=""    # cached repository resource
_FGH_IDENTITY=""     # what the rejected identity WAS, for the diagnostic
_FGH_REJECT_REASON=""

_fgh_slug() {
  echo "${FORGE_GITHUB_OWNER}/${FORGE_GITHUB_REPO}"
}

# _fgh_capture <out-var> <err-var> <command...> — run a command with its stdout
# and stderr kept APART, into the two named variables; its exit status is
# returned. A read's answer is the JSON on stdout: merged with stderr (`2>&1`),
# a warning gh prints on a successful read made the document unparseable and
# the read a failure. The stderr is kept for the diagnostic.
_fgh_capture() {
  local _fc_out_var="$1" _fc_err_var="$2" _fc_errf _fc_o _fc_rc=0
  shift 2
  if ! _fc_errf="$(mktemp "${TMPDIR:-/tmp}/forge-gh.XXXXXX")"; then
    printf -v "$_fc_out_var" '%s' ""
    printf -v "$_fc_err_var" '%s' "could not create a temporary file for the command's stderr"
    return 1
  fi
  _fc_o="$("$@" 2>"$_fc_errf")" || _fc_rc=$?
  printf -v "$_fc_out_var" '%s' "$_fc_o"
  printf -v "$_fc_err_var" '%s' "$(cat "$_fc_errf" 2>/dev/null)"
  rm -f "$_fc_errf"
  return "$_fc_rc"
}

# _fgh_resolve — decide LIVE / NO-WRITE / REJECTED once, from ambient identity.
#
# The three-way split is the whole point. Treating "a credential exists and the
# platform refuses it" as no-write is the 2026-09 incident verbatim: a
# credential expired, and runs kept reporting success while every write was
# rejected. No-write is reserved for GENUINELY no credential; a credential that
# is present and unusable is a hard failure that names itself.
_fgh_resolve() {
  [ -n "$_FGH_MODE" ] && return 0
  if [ "${FORGE_DRY_RUN:-}" = "1" ]; then
    _FGH_MODE="NO-WRITE"
    _forge_announce "no-write mode requested by FORGE_DRY_RUN"
    return 0
  fi
  if ! command -v gh >/dev/null 2>&1; then
    _FGH_MODE="NO-WRITE"
    _forge_announce "no-write mode: the gh CLI is not installed, so no platform identity exists"
    return 0
  fi

  # DEFERRED: AB#1170
  local status_out=""
  if status_out="$(gh auth status 2>&1)"; then
    _FGH_MODE="LIVE"
    return 0
  fi

  # gh could not authenticate. Was there anything to authenticate WITH?
  if [ -n "${GH_TOKEN:-}" ] || [ -n "${GITHUB_TOKEN:-}" ] || [ -n "${GH_ENTERPRISE_TOKEN:-}" ]; then
    _FGH_MODE="REJECTED"
    _FGH_IDENTITY="the token supplied in the environment (GH_TOKEN/GITHUB_TOKEN/GH_ENTERPRISE_TOKEN)"
    _FGH_REJECT_REASON="the platform rejected it — invalid, expired or revoked"
    return 0
  fi
  # gh naming a configured host/account that failed means a stored credential
  # exists and is unusable — also a rejection, not an absence.
  if grep -qiE 'authentication failed|invalid|expired|revoked|bad credentials|requires authentication' <<<"$status_out"; then
    _FGH_MODE="REJECTED"
    _FGH_IDENTITY="the stored gh credential for $(_fgh_slug)"
    _FGH_REJECT_REASON="gh reports it is no longer accepted: $(head -n 3 <<<"$status_out" | tr '\n' ' ')"
    return 0
  fi
  _FGH_MODE="NO-WRITE"
  _forge_announce "no-write mode: gh reports no authenticated identity at all (run 'gh auth login')"
  return 0
}

_fgh_nowrite() {
  _fgh_resolve
  [ "$_FGH_MODE" = "NO-WRITE" ]
}

# _fgh_guard — every operation calls this first. A rejected identity fails hard,
# names the identity and the remedy, and is never silently downgraded.
_fgh_guard() {
  _fgh_resolve
  if [ "$_FGH_MODE" = "REJECTED" ]; then
    _forge_reject_identity "$_FGH_IDENTITY" "$_FGH_REJECT_REASON" \
      "gh auth login  (or refresh the token supplied in the environment)"
    return 1
  fi
  return 0
}

# _adapter_is_nowrite — lets the port resolve no-write mode before it asks any
# capability question. A REJECTED identity is deliberately not no-write.
_adapter_is_nowrite() {
  _fgh_nowrite
}

# _fgh_repo — the repository resource, fetched once. This is the metadata every
# capability answer is derived from; nothing here is keyed on the vendor name.
_fgh_repo() {
  if [ -n "$_FGH_REPO_JSON" ]; then
    printf '%s' "$_FGH_REPO_JSON"
    return 0
  fi
  local out err rc=0
  _fgh_capture out err gh api "repos/$(_fgh_slug)" || rc=$?
  if [ "$rc" -ne 0 ]; then
    if grep -qiE 'bad credentials|401|token expired|requires authentication' <<<"$err$out"; then
      _forge_reject_identity "the gh CLI identity" "the platform rejected it" "gh auth login --scopes repo"
      return 1
    fi
    echo "ERROR: could not read repository $(_fgh_slug): $err $out" >&2
    return 1
  fi
  _FGH_REPO_JSON="$out"
  printf '%s' "$_FGH_REPO_JSON"
}

_fgh_default_branch() {
  local repo rc=0
  repo="$(_fgh_repo)" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  jq -r '.default_branch' <<<"$repo"
}

# -----------------------------------------------------------------------------
# Operations
# -----------------------------------------------------------------------------

_adapter_create_branch() {
  _fgh_guard || return $?
  local name="$1" from="${2:-}"
  local remote="${FORGE_REMOTE:-origin}"
  if _fgh_nowrite; then
    _forge_nowrite_intent "create branch '$name'" "from '${from:-<default branch>}', publish to '$remote'"
    echo "DRYRUN-$name"
    return 0
  fi
  if [ -z "$from" ]; then
    local rc=0
    from="$(_fgh_default_branch)" || rc=$?
    [ "$rc" -ne 0 ] && return "$rc"
  fi
  if git show-ref --verify --quiet "refs/heads/$name"; then
    echo "ERROR: branch already exists: $name" >&2
    return 1
  fi
  if ! git checkout -b "$name" "$from" >&2; then
    echo "ERROR: could not create branch '$name' from '$from'" >&2
    return 1
  fi
  if ! git push -u "$remote" "$name" >&2; then
    echo "ERROR: branch '$name' was created locally but could not be published to '$remote'" >&2
    return 1
  fi
  echo "$name"
}

_adapter_propose_change() {
  _fgh_guard || return $?
  local branch="$1" base="$2" title="$3" body_file="$4"
  if _fgh_nowrite; then
    _forge_nowrite_intent "propose '$branch' onto '$base'" "title: $title"
    echo "DRYRUN-PROPOSAL"
    return 0
  fi
  local out rc=0
  out="$(gh pr create --repo "$(_fgh_slug)" --base "$base" --head "$branch" \
          --title "$title" --body-file "$body_file" 2>&1)" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "ERROR: could not propose '$branch' onto '$base': $out" >&2
    return 1
  fi
  # gh prints the PR URL; the proposal id is its trailing number.
  local id
  id="$(grep -oE '/pull/[0-9]+' <<<"$out" | tail -1 | grep -oE '[0-9]+' || true)"
  if [ -z "$id" ]; then
    echo "ERROR: proposal was created but its id could not be read from: $out" >&2
    return 1
  fi
  echo "$id"
}

_adapter_get_proposal() {
  _fgh_guard || return $?
  local id="$1"
  _fgh_nowrite && { _forge_nowrite_read_refusal get_proposal; return $?; }
  local out err rc=0
  _fgh_capture out err gh pr view "$id" --repo "$(_fgh_slug)" \
    --json number,title,headRefName,baseRefName,state,isDraft,url || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "ERROR: could not read proposal $id: $err $out" >&2
    return 1
  fi
  # Platform vocabulary (OPEN/MERGED/CLOSED + isDraft) → contract vocabulary.
  jq '{id: (.number|tostring), title: .title,
       source_branch: .headRefName, target_branch: .baseRefName,
       state: (if .state == "MERGED" then "merged"
               elif .state == "CLOSED" then "closed"
               elif .isDraft then "draft"
               else "open" end),
       url: .url}' <<<"$out"
}

# -----------------------------------------------------------------------------
# The check read (docs/forge-port.md § get_checks)
# -----------------------------------------------------------------------------

# get_checks reads over REST, in several requests, and a request that fails
# transiently is made again. FORGE_GH_READ_ATTEMPTS (attempts per request) and
# FORGE_GH_RETRY_SLEEP (seconds before the second attempt, doubled each time)
# tune that, from the environment only. Callers poll this read, so the waiting
# in one call is bounded by _FGH_WAIT_BUDGET whatever the two are set to. The
# budget counts the waits, not how long gh takes over a request.
_FGH_WAIT_BUDGET=30

# _fgh_setting <name> <default> <min> <max> — a whole-number tuning setting.
# Anything else is replaced by the default, and a number above the limit by the
# limit, both announced: a mistyped setting must not lose a read.
_fgh_setting() {
  local name="$1" default="$2" min="$3" max="$4" raw v=""
  raw="${!name:-}"
  if [ -z "$raw" ]; then echo "$default"; return 0; fi
  case "$raw" in
    *[!0123456789]*) ;;
    # Leading zeros are dropped: bash arithmetic would read 010 as octal.
    *) v="${raw#"${raw%%[!0]*}"}"; v="${v:-0}" ;;
  esac
  # Too long a number would overflow the comparisons below.
  [ "${#v}" -le 4 ] || v=$((max + 1))
  if [ -z "$v" ] || [ "$v" -lt "$min" ]; then
    _forge_announce "$name is not a whole number of at least $min; using the default, $default"
    v="$default"
  elif [ "$v" -gt "$max" ]; then
    _forge_announce "$name is above its limit; using $max"
    v="$max"
  fi
  echo "$v"
}

# _fgh_http_status <stderr> — the HTTP status `gh api` reports, or nothing.
_fgh_http_status() {
  local line bare='^gh: HTTP ([0-9]{3})$' said='^gh: .*\(HTTP ([0-9]{3})\)$'
  while IFS= read -r line; do
    if [[ $line =~ $bare ]] || [[ $line =~ $said ]]; then
      echo "${BASH_REMATCH[1]}"
      return 0
    fi
  done <<<"$1"
}

# _fgh_failure <stderr> — what gh says went wrong, by allowlist:
#   transient  HTTP 500/502/503/504, or gh's `error connecting to <host>` line
#   ratelimit  HTTP 429, or a 403 that says it is a rate limit
#   refused    HTTP 401, or any other 403
#   other      everything else
# Only `transient` is ever tried again.
_fgh_failure() {
  local nl=$'\n' connect
  connect="(^|${nl})error connecting to [A-Za-z0-9.:-]+(${nl}|\$)"
  case "$(_fgh_http_status "$1")" in
    500|502|503|504) echo transient ;;
    401) echo refused ;;
    403) if grep -qiE 'rate limit|abuse detection' <<<"$1"; then echo ratelimit; else echo refused; fi ;;
    429) echo ratelimit ;;
    "") if [[ $1 =~ $connect ]]; then echo transient; else echo other; fi ;;
    *) echo other ;;
  esac
}

# _fgh_read_retry <out-var> <err-var> <command...> — _fgh_capture for a READ,
# made again while it fails transiently. Never for a write: a write whose answer
# was lost may have happened. Uses the caller's _FGH_ATTEMPTS, _FGH_SLEEP and
# _FGH_WAITED, and leaves the attempts made in _FGH_TRIES.
_fgh_read_retry() {
  local _rr_out="$1" _rr_err="$2" _rr_rc _rr_wait
  shift 2
  _FGH_TRIES=1
  while :; do
    _rr_rc=0
    _fgh_capture "$_rr_out" "$_rr_err" "$@" || _rr_rc=$?
    [ "$_rr_rc" -ne 0 ] || return 0
    [ "$(_fgh_failure "${!_rr_err}")" = "transient" ] || return "$_rr_rc"
    [ "$_FGH_TRIES" -lt "$_FGH_ATTEMPTS" ] || return "$_rr_rc"
    _rr_wait=$((_FGH_SLEEP << (_FGH_TRIES - 1)))
    if [ "$_rr_wait" -gt $((_FGH_WAIT_BUDGET - _FGH_WAITED)) ]; then
      _rr_wait=$((_FGH_WAIT_BUDGET - _FGH_WAITED))
      [ "$_rr_wait" -gt 0 ] || return "$_rr_rc"
    fi
    _forge_announce "transient platform failure ($(head -n 1 <<<"${!_rr_err}")); retrying in ${_rr_wait}s, attempt $((_FGH_TRIES + 1)) of $_FGH_ATTEMPTS"
    sleep "$_rr_wait"
    _FGH_WAITED=$((_FGH_WAITED + _rr_wait))
    _FGH_TRIES=$((_FGH_TRIES + 1))
  done
}

# _fgh_checks_unread <id> <what> <stderr> — say why the check read failed.
_fgh_checks_unread() {
  local id="$1" what="$2" err status said identity remedy
  err="$(head -n 5 <<<"$3")"
  said="$(tr '\n' ' ' <<<"$err")"
  echo "ERROR: could not read checks for proposal $id: reading $what failed: $err" >&2
  case "$(_fgh_failure "$3")" in
    transient)
      status="$(_fgh_http_status "$3")"
      if [ -n "$status" ]; then status="the platform returned HTTP $status"; else status="gh could not connect"; fi
      echo "       On the last of $_FGH_TRIES attempt(s) $status. This is a transient platform" >&2
      echo "       failure and not a check verdict: nothing is known about the checks. Read again later." >&2 ;;
    ratelimit)
      echo "       GitHub's API rate limit is reached for the identity in force. This is not a check" >&2
      echo "       verdict and not a refused identity: wait for the limit to reset, then read again." >&2 ;;
    refused)
      if [ -n "${GH_TOKEN:-}${GITHUB_TOKEN:-}${GH_ENTERPRISE_TOKEN:-}" ]; then
        identity="the token supplied in the environment (GH_TOKEN/GITHUB_TOKEN/GH_ENTERPRISE_TOKEN)"
      else
        identity="the stored gh credential for $(_fgh_slug)"
      fi
      remedy="gh auth login  (or refresh the token supplied in the environment)"
      if [ "$(_fgh_http_status "$3")" = "403" ]; then
        remedy="gh auth login as an identity that may read pull requests, checks and commit statuses of $(_fgh_slug)  (or give the token in the environment that access)"
      fi
      _forge_reject_identity "$identity" "GitHub refused the read: $said" "$remedy" || true ;;
  esac
}

# _fgh_checks_get <out-var> <id> <what> <gh api arguments...> — one read of the
# check read. A failure is explained and returns 1; what the failed command
# printed on stdout (an error body, or the pages before the one that failed) is
# never an answer and is not looked at.
_fgh_checks_get() {
  local _cg_out="$1" _cg_id="$2" _cg_what="$3" _cg_err=""
  shift 3
  _fgh_read_retry "$_cg_out" _cg_err gh api "$@" && return 0
  _fgh_checks_unread "$_cg_id" "$_cg_what" "$_cg_err"
  return 1
}

# _fgh_checks_misshapen <id> <what> — an answer that is not what was asked for.
_fgh_checks_misshapen() {
  echo "ERROR: could not read checks for proposal $1: GitHub's answer for $2 is not a complete answer in the expected shape." >&2
  echo "       This is not a check verdict: nothing is known about the checks." >&2
}

# _fgh_head_sha <out-var> <id> — the proposal's head commit, as of now.
_fgh_head_sha() {
  local _hs_raw="" _hs_sha sha_re='^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$'
  _fgh_checks_get _hs_raw "$2" "the proposal's head commit" "repos/$(_fgh_slug)/pulls/$2" || return 1
  _hs_sha="$(jq -s -r 'if length == 1 and (.[0].head.sha | type) == "string" then .[0].head.sha else "" end' \
              <<<"$_hs_raw" 2>/dev/null)" || _hs_sha=""
  if ! [[ $_hs_sha =~ $sha_re ]]; then
    _fgh_checks_misshapen "$2" "the proposal's head commit"
    return 1
  fi
  printf -v "$1" '%s' "$_hs_sha"
}

# How often a listing of more than one page is read before it is given up on.
_FGH_LIST_READS=4

# _fgh_listed <field> <item-shape> <item> <key> — stdin is every page of one
# listing, one document per page. Prints two lines: the listing's mark, then its
# items. Fails unless every page is an object holding the list and every item
# has the shape, when the pages hold fewer items than GitHub says there are, and
# when there are several pages and an item has no key.
#
# The mark says whether the read can stand on its own:
#   "whole"     one page: one answer to one request
#   "repeated"  several pages, and a key listed twice: not a whole listing
#   [...]       several pages: every key with its item, sorted, to hold against
#               the next read. A check run's start time is left out.
_fgh_listed() {
  jq -s -c "
    if length >= 1
       and all(.[]; type == \"object\" and (.total_count | type) == \"number\" and .total_count >= 0 and (.$1 | type) == \"array\"
                    and all(.$1[]; type == \"object\" and ($2)))
       and (map(.total_count) | max) <= (map(.$1 | length) | add)
       and (length == 1 or all(.[].$1[]; ($4) != null))
    then [ .[].$1[] | [($4), ($3)] ] as \$all
      | (if length == 1 then \"whole\"
         elif (\$all | map(.[0]) | unique | length) < (\$all | length) then \"repeated\"
         else \$all | map(del(.[1].started)) | sort end),
        (\$all | map(.[1]))
    else error(\"not a complete listing\") end" 2>/dev/null
}

# _fgh_not_granted <stderr> — GitHub refused the read for want of a right: 401,
# 403 or 404, and not a rate limit.
_fgh_not_granted() {
  case "$(_fgh_http_status "$1")" in
    401|403|404) [ "$(_fgh_failure "$1")" != ratelimit ] ;;
    *) return 1 ;;
  esac
}

# _fgh_listing <out-var> <id> <what> <path> <field> <item-shape> <item> <key>
# [may-refuse] — one listing, whole, as a JSON array. `--paginate` prints one
# document per page, and exits non-zero when any page fails.
#
# One page is one answer to one request, and is taken as it is. Several pages
# are several requests, and an item that moves between two of them is listed
# twice, or not at all. So such a listing counts only when two reads in a row
# hold the same items with the same results, none twice.
#
# Returns 1 when the read failed, and says why. With a ninth argument, returns 3
# and says nothing when GitHub did not allow the read.
_fgh_listing() {
  local _ls_out="$1" _ls_id="$2" _ls_what="$3" _ls_path="$4"
  local _ls_raw="" _ls_err="" _ls_both _ls_mark _ls_items _ls_before="" _ls_reads=0
  while :; do
    if ! _fgh_read_retry _ls_raw _ls_err gh api --paginate "$_ls_path"; then
      if [ -n "${9:-}" ] && _fgh_not_granted "$_ls_err"; then return 3; fi
      _fgh_checks_unread "$_ls_id" "$_ls_what" "$_ls_err"
      return 1
    fi
    _ls_mark="" _ls_items=""
    _ls_both="$(_fgh_listed "$5" "$6" "$7" "$8" <<<"$_ls_raw")" \
      && { IFS= read -r _ls_mark && IFS= read -r _ls_items; } <<<"$_ls_both"
    if [ -z "$_ls_items" ]; then
      _fgh_checks_misshapen "$_ls_id" "$_ls_what"
      return 1
    fi
    _ls_reads=$((_ls_reads + 1))
    [ "$_ls_mark" != '"whole"' ] || break
    if [ "$_ls_mark" = '"repeated"' ]; then
      _ls_mark=""
    elif [ "$_ls_mark" = "$_ls_before" ]; then
      break
    fi
    if [ "$_ls_reads" -ge "$_FGH_LIST_READS" ]; then
      echo "ERROR: could not read checks for proposal $_ls_id: $_ls_what did not hold still. A listing of" >&2
      echo "       several pages has to come back the same twice in a row, and $_ls_reads reads did not." >&2
      echo "       This is not a check verdict. Read again later." >&2
      return 1
    fi
    if [ -z "$_ls_mark" ] || [ -n "$_ls_before" ]; then
      _forge_announce "$_ls_what of proposal $_ls_id changed while being read; reading again"
    fi
    _ls_before="$_ls_mark"
  done
  printf -v "$_ls_out" '%s' "$_ls_items"
}

# _fgh_check_runs <out-var> <id> <sha> — the commit's check runs, each with its
# verdict and what tells whether a newer workflow run replaced it.
#
# The per-check verdict is the one list_proposals documents below: only a check
# still queued or running is pending, and whatever ended any other way, or is
# not recognised, is failing. `gh pr checks` filed STALE and STARTUP_FAILURE
# under pending, which is why its buckets are not used.
_fgh_check_runs() {
  _fgh_listing "$1" "$2" "the check runs" \
    "repos/$(_fgh_slug)/commits/$3/check-runs?per_page=100&filter=latest" check_runs \
    '(.name | type) == "string" and (.status | type) == "string"
      and (.conclusion | type | . == "string" or . == "null")
      and (.started_at | type | . == "string" or . == "null")' \
    '{name, app: .app.slug, suite: .check_suite.id, started: .started_at,
      verdict: (if   .status == "completed" then
                  (if   .conclusion == "success" then "passing"
                   elif .conclusion == "skipped" or .conclusion == "neutral" then "skipped"
                   else "failing" end)
                elif (.status | IN("queued", "in_progress", "waiting", "requested", "pending")) then "pending"
                else "failing" end)}' \
    'if (.id | type) == "number" then .id else null end'
}

# _fgh_statuses <out-var> <id> <sha> — the latest status of each context.
_fgh_statuses() {
  _fgh_listing "$1" "$2" "the commit statuses" \
    "repos/$(_fgh_slug)/commits/$3/status?per_page=100" statuses \
    '(.context | type) == "string" and (.state | type) == "string"' \
    '{name: .context, verdict: (if   .state == "success" then "passing"
                                elif .state == "pending" then "pending"
                                else "failing" end)}' \
    '.context'
}

# _fgh_suites_in_reach <id> <sha> — GitHub lists the check runs of only the 1000
# most recent check suites of a commit, and says nothing when it leaves some
# out, however short the list is. So the suites are counted on every read.
_fgh_suites_in_reach() {
  local _su_raw="" _su_count=""
  _fgh_checks_get _su_raw "$1" "the number of check suites" \
    "repos/$(_fgh_slug)/commits/$2/check-suites?per_page=1" || return 1
  _su_count="$(jq -s -r 'if length == 1 and (.[0].total_count | type) == "number" and .[0].total_count >= 0
                         then (if .[0].total_count <= 1000 then "within" else .[0].total_count end)
                         else "" end' <<<"$_su_raw" 2>/dev/null)" || _su_count=""
  case "$_su_count" in
    within) return 0 ;;
    "") _fgh_checks_misshapen "$1" "the number of check suites" ;;
    *)
      echo "ERROR: could not read checks for proposal $1: the head commit has $_su_count check suites, and GitHub" >&2
      echo "       lists the check runs of only 1000 of them. Part of the checks is no check verdict." >&2 ;;
  esac
  return 1
}

# _fgh_drop_replaced <out-var> <id> <sha> <check-runs> — the check runs without
# those a newer run of the same workflow replaced. `filter=latest` leaves out
# the earlier attempts within a check suite, not an earlier suite.
#
# The workflow runs are read only when one app lists a name in two suites. A
# check run is left out when another of the same app and name meets both:
#   - its workflow run is of the same workflow and event, and newer: its latest
#     attempt started later, or in the same second under a higher run number;
#   - its own job started no earlier, or is pending with no start time. A job
#     that ended without a start time replaces nothing.
# The second keeps a result when the two listings disagree: a re-run can show in
# the workflow runs while the check runs still hold the attempt before it.
_fgh_drop_replaced() {
  local _dr_twice="" _dr_flows="" _dr_rc=0 _dr_left=""
  _dr_twice="$(jq -r 'map(select(.app != null and .suite != null)) | group_by([.app, .name])
                      | any(.[]; (map(.suite) | unique | length) > 1)' <<<"$4" 2>/dev/null)" || _dr_twice=""
  if [ "$_dr_twice" = "false" ]; then
    printf -v "$1" '%s' "$4"
    return 0
  fi
  if [ "$_dr_twice" != "true" ]; then
    _fgh_checks_misshapen "$2" "the check runs"
    return 1
  fi
  _fgh_listing _dr_flows "$2" "the workflow runs" \
    "repos/$(_fgh_slug)/actions/runs?head_sha=$3&per_page=100" workflow_runs \
    '(.id | type) == "number" and (.workflow_id | type) == "number" and (.check_suite_id | type) == "number"
      and (.event | type) == "string" and (.run_number | type) == "number" and (.run_started_at | type) == "string"' \
    '{suite: .check_suite_id, workflow: .workflow_id, event, began: .run_started_at, number: .run_number}' \
    '.id' may-refuse || _dr_rc=$?
  case "$_dr_rc" in
    0) ;;
    3)
      _forge_announce "GitHub did not allow the read of the workflow runs (it needs Actions: read): every check run counts, replaced ones too"
      printf -v "$1" '%s' "$4"
      return 0 ;;
    *) return 1 ;;
  esac
  _dr_left="$(printf '%s\n%s\n' "$4" "$_dr_flows" | jq -s -c '
      # The input is the runs of one app, name, workflow and event. They are
      # taken one workflow run at a time, newest first, so that each is held
      # against a summary of the newer ones and not against every other run.
      def unreplaced:
        foreach (group_by([.run.began, .run.number]) | reverse[]) as $tier ({};
          {newer: .seen,
           seen: {queued: (.seen.queued or any($tier[]; .started == null and .verdict == "pending")),
                  latest: ([.seen.latest, $tier[].started] | max)}};
          .newer as $newer | $tier[]
          | select($newer.queued or (.started != null and $newer.latest >= .started) | not));
      (.[1] | map({key: (.suite | tostring), value: .}) | from_entries) as $of
      | .[0] | to_entries
      | map(.value + {at: .key, run: (if .value.app != null and .value.suite != null
                                      then $of[.value.suite | tostring] else null end)})
      | map(select(.run == null))
        + [ map(select(.run != null)) | group_by([.app, .name, .run.workflow, .run.event])[] | unreplaced ]
      | sort_by(.at)')" || _dr_left=""
  if [ -z "$_dr_left" ]; then
    _fgh_checks_misshapen "$2" "the workflow runs"
    return 1
  fi
  printf -v "$1" '%s' "$_dr_left"
}

# Two checks that share a name (two apps, two workflows, a run and a status)
# must not hide one another: only a replaced check run is left out.
_adapter_get_checks() {
  _fgh_guard || return $?
  local id="$1"
  _fgh_nowrite && { _forge_nowrite_read_refusal get_checks; return $?; }
  # The id becomes part of a request path.
  if ! [[ $id =~ ^[0-9]+$ ]]; then
    echo "ERROR: could not read checks: a GitHub proposal id is a pull request number (digits only)" >&2
    return 1
  fi
  local _FGH_ATTEMPTS _FGH_SLEEP _FGH_WAITED=0 _FGH_TRIES=0
  _FGH_ATTEMPTS="$(_fgh_setting FORGE_GH_READ_ATTEMPTS 3 1 5)"
  _FGH_SLEEP="$(_fgh_setting FORGE_GH_RETRY_SLEEP 2 0 10)"

  local sha="" head="" round=1 runs="" statuses=""
  _fgh_head_sha sha "$id" || return 1
  while :; do
    # Every read here is pinned to one commit.
    _fgh_check_runs runs "$id" "$sha" || return 1
    _fgh_statuses statuses "$id" "$sha" || return 1
    _fgh_suites_in_reach "$id" "$sha" || return 1
    _fgh_drop_replaced runs "$id" "$sha" "$runs" || return 1

    # A head that moved while it was being read would leave a verdict about a
    # commit that is no longer proposed.
    _fgh_head_sha head "$id" || return 1
    [ "$head" != "$sha" ] || break
    if [ "$round" -ge 3 ]; then
      echo "ERROR: could not read checks for proposal $id: its head commit moved during each of $round reads." >&2
      echo "       This is not a check verdict. Read again once the branch is at rest." >&2
      return 1
    fi
    _forge_announce "the head of proposal $id moved while its checks were read; reading the new head"
    sha="$head"
    round=$((round + 1))
  done

  # Through stdin, not arguments: a long list would exceed the argument limit.
  printf '%s\n%s\n' "$runs" "$statuses" | jq -s --arg id "$id" '
    [(.[0] + .[1])[] | {name, verdict}] as $c
    | {id: $id,
       verdict: (if   ($c | length) == 0                                     then "none"
                 elif ($c | map(select(.verdict == "failing")) | length) > 0 then "failing"
                 elif ($c | map(select(.verdict == "pending")) | length) > 0 then "pending"
                 else "passing" end),
       checks: $c}'
}

_adapter_get_reviews() {
  _fgh_guard || return $?
  local id="$1"
  _fgh_nowrite && { _forge_nowrite_read_refusal get_reviews; return $?; }
  local out err rc=0
  _fgh_capture out err gh pr view "$id" --repo "$(_fgh_slug)" --json reviews || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "ERROR: could not read reviews for proposal $id: $err $out" >&2
    return 1
  fi
  # Only each reviewer's latest verdict counts; COMMENTED is neither an
  # approval nor a rejection, and DISMISSED verdicts are dropped entirely.
  jq --arg id "$id" '
    [ .reviews[]?
      | select(.state != "DISMISSED" and .state != "PENDING")
      | {reviewer: (.author.login // "unknown"), state: .state, at: .submittedAt} ]
    | group_by(.reviewer)
    | map(sort_by(.at) | last)
    | [ .[] | {reviewer: .reviewer,
               verdict: (if   .state == "APPROVED"          then "approved"
                         elif .state == "CHANGES_REQUESTED" then "changes_requested"
                         else "commented" end)} ] as $r
    | {id: $id,
       verdict: (if   ($r | length) == 0                                               then "none"
                 elif ($r | map(select(.verdict == "changes_requested")) | length) > 0 then "changes_requested"
                 elif ($r | map(select(.verdict == "approved")) | length) > 0          then "approved"
                 else "pending" end),
       reviews: $r}' <<<"$out"
}

# _adapter_list_proposals <state> <merged-since> <limit> <with-checks> — a READ:
# `gh pr list` and nothing else (beside the `gh auth status` identity probe every
# operation makes), so it needs only the read authorities declared below.
#
# One more than the limit is asked for, so "the platform had more" is a fact the
# answer carries rather than a guess from "exactly the limit came back" — with
# one exception. A list filtered by merge date goes through GitHub's search,
# which never answers more than _FGH_SEARCH_CEILING results however many match.
# There the adapter asks for at most the ceiling, and a full ceiling's worth is
# reported truncated unless the limit is below it: when the answer is cut off
# by the platform rather than by the limit, "there were more" cannot be ruled
# out, and an answer that may be short is never reported complete.
#
# Per-check states come from the statusCheckRollup gh reports for each pull
# request (not read at all with-checks 0), in two vocabularies: a check run's
# conclusion (its status while it has none) and a commit status's state. They
# are translated by the same rule as in get_checks: success passing;
# skipped/neutral skipped; a check still queued or running pending; ANYTHING
# else failing — a named failure (STARTUP_FAILURE, ACTION_REQUIRED, STALE
# included), a check that completed with no conclusion, and a state this
# adapter does not know. A state nobody recognises is not a pass, and calling
# it "still running" would show a red pull request as in flight. The aggregate
# is the port's.
_FGH_SEARCH_CEILING=1000
_adapter_list_proposals() {
  _fgh_guard || return $?
  local state="$1" since="$2" limit="$3" with_checks="${4:-1}"
  _fgh_nowrite && { _forge_nowrite_read_refusal list_proposals; return $?; }
  local args=(pr list --repo "$(_fgh_slug)" --state "$state")
  local ask=$((limit + 1)) ceiling=0
  if [ -n "$since" ]; then
    args+=(--search "merged:>=${since}")
    ceiling="$_FGH_SEARCH_CEILING"
    [ "$ask" -le "$ceiling" ] || ask="$ceiling"
  fi
  local fields="number,title,url,mergedAt,updatedAt,headRefName,isCrossRepository"
  [ "$with_checks" = "1" ] && fields="${fields},statusCheckRollup"
  args+=(--limit "$ask" --json "$fields")
  local out err rc=0
  _fgh_capture out err gh "${args[@]}" || rc=$?
  if [ "$rc" -ne 0 ] || ! jq -s -e 'length == 1 and (.[0] | type) == "array"' <<<"$out" >/dev/null 2>&1; then
    echo "ERROR: could not list $state proposals in $(_fgh_slug) (exit $rc): $(head -n 5 <<<"$err$out")" >&2
    return 1
  fi
  # merged_at is null on an open proposal by the contract's definition of open,
  # whatever placeholder the platform prints for "never merged".
  jq --argjson limit "$limit" --argjson ceiling "$ceiling" --arg state "$state" --argjson wc "$with_checks" '
    def verdict: ((.conclusion // "") | tostring | ascii_upcase) as $c
      | ((.state // "") | tostring | ascii_upcase) as $s
      | ((.status // "") | tostring | ascii_upcase) as $st
      | if $c != "" then
          (if $c == "SUCCESS" then "passing" elif $c == "SKIPPED" or $c == "NEUTRAL" then "skipped" else "failing" end)
        elif $s != "" then
          (if $s == "SUCCESS" then "passing" elif $s == "PENDING" or $s == "EXPECTED" then "pending" else "failing" end)
        elif ($st | IN("QUEUED", "IN_PROGRESS", "WAITING", "REQUESTED", "PENDING")) then "pending"
        else "failing" end;
    {truncated: (length > $limit or ($ceiling > 0 and length >= $ceiling)),
     proposals: [.[:$limit][] | {number, title, url,
                  merged_at: (if $state == "open" then null else .mergedAt end), updated_at: .updatedAt,
                  head_ref: .headRefName, is_cross_repository: .isCrossRepository,
                  check_runs: (if $wc == 1
                               then [(.statusCheckRollup // [])[]
                                     | {name: ((.name // .context // "check") | tostring), verdict: verdict}]
                               else null end)}]}' <<<"$out"
}

_adapter_land_proposal() {
  _fgh_guard || return $?
  local id="$1" strategy="$2" enqueue="$3"
  if _fgh_nowrite; then
    local what="land"; [ "$enqueue" = "1" ] && what="enqueue"
    _forge_nowrite_intent "$what proposal '$id'" "strategy: $strategy"
    return 0
  fi
  local args=("$id" "--repo" "$(_fgh_slug)")
  case "$strategy" in
    squash) args+=("--squash") ;;
    rebase) args+=("--rebase") ;;
    *) echo "ERROR: unsupported strategy '$strategy'" >&2; return 1 ;;
  esac
  # On GitHub, enqueueing is `--auto`: with a merge queue configured for the
  # target branch the PR joins the queue, which is exactly why
  # native_merge_queue is resolved from the queue resource rather than assumed.
  [ "$enqueue" = "1" ] && args+=("--auto")
  local out rc=0
  out="$(gh pr merge "${args[@]}" 2>&1)" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "ERROR: could not land proposal $id: $out" >&2
    return 1
  fi
  return 0
}

# -----------------------------------------------------------------------------
# Capability declaration — every answer comes from the platform's own metadata
# -----------------------------------------------------------------------------

# _fgh_merge_queue — the queue resource for the default branch, or non-zero if
# the platform does not answer with one (plan, permission, or none configured).
_fgh_merge_queue() {
  local branch rc=0
  branch="$(_fgh_default_branch)" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  local out
  # The merge queue is reachable only through the GraphQL entrypoint. The
  # board-access scan matches that entrypoint because the BOARD's GitHub adapter
  # reaches work items through it; this query asks about a merge queue and
  # touches no work item, and scripts/forge/ is the sanctioned boundary for
  # code-host access. The query is held in a variable so the marker can sit on
  # the invocation line itself, which is what that scan reads.
  local gql='query($o:String!,$r:String!,$b:String!){repository(owner:$o,name:$r){mergeQueue(branch:$b){id configuration{maximumEntriesToMerge}}}}'
  out="$(gh api graphql -f query="$gql" -f o="$FORGE_GITHUB_OWNER" -f r="$FORGE_GITHUB_REPO" -f b="$branch" 2>/dev/null)" || return 1  # board-port-access-ok: code host, not board
  local node
  node="$(jq -r '.data.repository.mergeQueue // "null"' <<<"$out" 2>/dev/null || echo null)"
  [ "$node" = "null" ] && return 1
  jq '.data.repository.mergeQueue' <<<"$out"
}

# _fgh_enforcement_for_branch — does the platform enforce required status checks
# on THIS branch? Enforcement is a per-branch property: a repository can protect
# main and leave release/1.2 open, so asking about the default branch and
# applying the answer to a different target is simply the wrong question.
_fgh_enforcement_for_branch() {
  local branch="$1" prot rules
  if [ -z "$branch" ]; then
    echo "ERROR: enforcement query needs a branch" >&2
    return 1
  fi
  if prot="$(gh api "repos/$(_fgh_slug)/branches/${branch}/protection" 2>/dev/null)" \
     && jq -e '.required_status_checks != null' <<<"$prot" >/dev/null 2>&1; then
    echo "true"
    return 0
  fi
  if rules="$(gh api "repos/$(_fgh_slug)/rules/branches/${branch}" 2>/dev/null)" \
     && jq -e 'map(select(.type == "required_status_checks")) | length > 0' <<<"$rules" >/dev/null 2>&1; then
    echo "true"
    return 0
  fi
  echo "false"
}

_adapter_enforcement_for_branch() {
  _fgh_guard || return $?
  # No identity means the platform answered nothing; fail closed, so the
  # landing gate refuses rather than waiving on an answer nobody obtained.
  if _fgh_nowrite; then echo "false"; return 0; fi
  _fgh_enforcement_for_branch "$1"
}

_adapter_get_capability() {
  _fgh_guard || return $?
  local key="$1"
  if _fgh_nowrite; then
    # No identity means the platform has answered nothing. Fail closed so no
    # caller reaches for a feature whose availability was never established.
    _forge_announce "capability '$key' declared unavailable — reason: no-identity"
    echo "false"
    return 0
  fi

  local repo rc=0 q branch
  case "$key" in
    strategy_squash)
      repo="$(_fgh_repo)" || rc=$?
      [ "$rc" -ne 0 ] && return "$rc"
      jq -r 'if .allow_squash_merge then true else false end' <<<"$repo" ;;
    strategy_rebase)
      repo="$(_fgh_repo)" || rc=$?
      [ "$rc" -ne 0 ] && return "$rc"
      jq -r 'if .allow_rebase_merge then true else false end' <<<"$repo" ;;
    auto_merge_on_green)
      repo="$(_fgh_repo)" || rc=$?
      [ "$rc" -ne 0 ] && return "$rc"
      jq -r 'if .allow_auto_merge then true else false end' <<<"$repo" ;;
    required_checks_enforcement)
      # The CAPABILITY answers for the default branch, because a capability
      # declaration is a property of the repository. The landing gate asks
      # per-branch instead, through _adapter_enforcement_for_branch.
      branch="$(_fgh_default_branch)" || rc=$?
      [ "$rc" -ne 0 ] && return "$rc"
      _fgh_enforcement_for_branch "$branch" ;;
    native_merge_queue)
      if _fgh_merge_queue >/dev/null 2>&1; then echo "true"; else echo "false"; fi ;;
    batched_merging)
      if q="$(_fgh_merge_queue 2>/dev/null)"; then
        jq -r 'if (.configuration.maximumEntriesToMerge // 1) > 1 then true else false end' <<<"$q"
      else
        echo "false"
      fi ;;
    *)
      echo "ERROR: github adapter cannot answer capability '$key'" >&2
      return 1 ;;
  esac
}

# _adapter_get_auth_capability — resolved from the identity actually in force,
# not declared statically: the same adapter is federated in a workflow with an
# OIDC identity, token-fallback behind an environment token, and user-session
# behind an interactive login.
_adapter_get_auth_capability() {
  if [ "${GITHUB_ACTIONS:-}" = "true" ] && [ -n "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ]; then
    echo "federated"
    return 0
  fi
  if [ -n "${GH_TOKEN:-}" ] || [ -n "${GITHUB_TOKEN:-}" ]; then
    echo "token-fallback"
    return 0
  fi
  # No environment token: authority is (or would be) the human's own gh session.
  echo "user-session"
}

_adapter_get_required_authority() {
  cat <<'EOF'
contents:write — publish a branch to the repository
pull_requests:write — open a proposal and land it
checks:read — read the check results on a proposal
statuses:read — read the commit statuses reported with those check results
metadata:read — read repository settings, protection and queue resources
EOF
}
