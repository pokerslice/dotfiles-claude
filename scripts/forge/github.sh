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

_adapter_get_checks() {
  _fgh_guard || return $?
  local id="$1"
  _fgh_nowrite && { _forge_nowrite_read_refusal get_checks; return $?; }
  local out err rc=0
  # `gh pr checks` exits non-zero when checks are FAILING or PENDING. That is a
  # successful READ of a failing verdict, not a failed operation — so the exit
  # code is deliberately not treated as an error; the payload is. An empty
  # payload is not one (jq accepts empty input), so it must be exactly one
  # JSON array.
  _fgh_capture out err gh pr checks "$id" --repo "$(_fgh_slug)" --json name,state,bucket || rc=$?
  if ! jq -s -e 'length == 1 and (.[0] | type) == "array"' <<<"$out" >/dev/null 2>&1; then
    if grep -qi 'no checks reported' <<<"$err$out"; then
      jq -n --arg id "$id" '{id: $id, verdict: "none", checks: []}'
      return 0
    fi
    echo "ERROR: could not read checks for proposal $id (exit $rc): $err $out" >&2
    return 1
  fi
  jq --arg id "$id" '
    [ .[] | {name: .name,
             verdict: (if   .bucket == "pass"     then "passing"
                       elif .bucket == "pending"  then "pending"
                       elif .bucket == "skipping" then "skipped"
                       else "failing" end)} ] as $c
    | {id: $id,
       verdict: (if   ($c | length) == 0                                     then "none"
                 elif ($c | map(select(.verdict == "failing")) | length) > 0 then "failing"
                 elif ($c | map(select(.verdict == "pending")) | length) > 0 then "pending"
                 else "passing" end),
       checks: $c}' <<<"$out"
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
# are translated as get_checks translates gh's buckets: success passing;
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
