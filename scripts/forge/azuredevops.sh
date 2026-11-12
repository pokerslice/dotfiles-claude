#!/usr/bin/env bash
# azuredevops.sh — Azure DevOps Repos forge adapter (`az repos` / `az devops`).
#
# Implements the forge-port contract (docs/forge-port.md) against Azure DevOps:
#   branch        → a git branch published to the configured remote
#   proposal      → a pull request (its id is the pullRequestId)
#   checks        → the PR's build/status policy evaluations
#   reviews       → the PR's reviewer votes
#   land          → completion with an explicit mergeStrategy
#
# Config: FORGE_AZDO_ORG, FORGE_AZDO_PROJECT, FORGE_AZDO_REPO (from forge.env),
# optional FORGE_REMOTE (default origin). Never a credential (REQ-524).
#
# Auth: the ambient `az` session (or a federated workload identity in CI). The
# legacy AZURE_DEVOPS_EXT_PAT is honoured only as an announced fallback that
# carries a rotation obligation — it is never read from configuration.
set -euo pipefail

_FAZ_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "${_FAZ_DIR}/lib.sh"
unset _FAZ_DIR

_FAZ_MODE=""        # LIVE | NO-WRITE | REJECTED, resolved once
_FAZ_REPO_JSON=""   # cached repository resource
_FAZ_IDENTITY=""    # what the rejected identity WAS, for the diagnostic
_FAZ_REJECT_REASON=""

# The organisation URL for Azure DevOps REPOS, used only by `az repos` and
# `az devops invoke --area git` below. The board-access scan matches the host
# because the BOARD's adapter reaches work items through the same hostname;
# nothing here touches a work item, and scripts/forge/ is the sanctioned
# boundary for code-host access.
_faz_org_url() {
  echo "https://dev.azure.com/${FORGE_AZDO_ORG}"  # board-port-access-ok: code host, not board
}

# _faz_capture <out-var> <err-var> <command...> — run a command with its stdout
# and stderr kept APART, into the two named variables; its exit status is
# returned. A read's answer is the JSON on stdout: merged with stderr (`2>&1`),
# a WARNING az prints on a successful call made the document unparseable and
# the read a failure. The stderr is kept for the diagnostic. (The same helper
# as the GitHub adapter's _fgh_capture.)
_faz_capture() {
  local _fc_out_var="$1" _fc_err_var="$2" _fc_errf _fc_o _fc_rc=0
  shift 2
  if ! _fc_errf="$(mktemp "${TMPDIR:-/tmp}/forge-az.XXXXXX")"; then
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

_faz_common=()
_faz_args() {
  _faz_common=(--organization "$(_faz_org_url)" --project "$FORGE_AZDO_PROJECT")
}

# _faz_resolve — decide LIVE / NO-WRITE / REJECTED once, from ambient identity.
#
# Same three-way split as the GitHub adapter, for the same reason: an az session
# that EXISTS but no longer authenticates is a rejection, and folding it into
# no-write is how an expired credential produces a run that reports success
# while every write is refused.
_faz_resolve() {
  [ -n "$_FAZ_MODE" ] && return 0
  if [ "${FORGE_DRY_RUN:-}" = "1" ]; then
    _FAZ_MODE="NO-WRITE"
    _forge_announce "no-write mode requested by FORGE_DRY_RUN"
    return 0
  fi
  if ! command -v az >/dev/null 2>&1; then
    _FAZ_MODE="NO-WRITE"
    _forge_announce "no-write mode: the az CLI is not installed, so no platform identity exists"
    return 0
  fi
  if az account show >/dev/null 2>&1; then
    _FAZ_MODE="LIVE"
    return 0
  fi
  if [ -n "${AZURE_DEVOPS_EXT_PAT:-}" ]; then
    _FAZ_MODE="LIVE"
    _forge_announce "operating on a fallback credential (AZURE_DEVOPS_EXT_PAT) — it carries a rotation obligation"
    return 0
  fi
  # `az account show` failed. If az nonetheless has a stored account, a session
  # EXISTS and is unusable — expired or revoked, not absent.
  if [ -n "$(az account list --output tsv 2>/dev/null || true)" ]; then
    _FAZ_MODE="REJECTED"
    _FAZ_IDENTITY="the stored az session for ${FORGE_AZDO_ORG}"
    _FAZ_REJECT_REASON="az has an account on file but cannot produce a usable token (expired or revoked)"
    return 0
  fi
  _FAZ_MODE="NO-WRITE"
  _forge_announce "no-write mode: no az session and no fallback credential (run 'az login')"
  return 0
}

_faz_nowrite() {
  _faz_resolve
  [ "$_FAZ_MODE" = "NO-WRITE" ]
}

# _faz_guard — every operation calls this first; a rejected identity is a hard
# failure naming the identity and the remedy, never a silent downgrade.
_faz_guard() {
  _faz_resolve
  if [ "$_FAZ_MODE" = "REJECTED" ]; then
    _forge_reject_identity "$_FAZ_IDENTITY" "$_FAZ_REJECT_REASON" "az login"
    return 1
  fi
  return 0
}

# _adapter_is_nowrite — lets the port resolve no-write mode before asking any
# capability question. A REJECTED identity is deliberately not no-write.
_adapter_is_nowrite() {
  _faz_nowrite
}

# _faz_assert_scope — the pull-request reads are ORG-scoped by the CLI's own
# design: `az repos pr show` and `az repos pr policy list` accept only --id,
# --org and --detect (verified against azure-cli 2.78.0 — they reject --project
# and --repository). So an id belonging to ANOTHER project in the same
# organisation is answered happily, while land_proposal IS repo-scoped — which
# means the verdicts the port gates on and the thing it lands could describe
# two different pull requests.
#
# The scope the CLI will not take is therefore enforced here, against the
# platform's own answer, and loudly.
_faz_assert_scope() {
  local pr_json="$1" id="$2" repo project
  repo="$(jq -r '.repository.name // ""' <<<"$pr_json")"
  project="$(jq -r '.repository.project.name // ""' <<<"$pr_json")"
  if [ "$repo" != "$FORGE_AZDO_REPO" ] || [ "$project" != "$FORGE_AZDO_PROJECT" ]; then
    echo "ERROR: proposal $id belongs to ${project:-<unknown>}/${repo:-<unknown>}, not the configured ${FORGE_AZDO_PROJECT}/${FORGE_AZDO_REPO}." >&2
    echo "       Azure DevOps pull-request ids are organisation-wide; refusing to answer about another repository." >&2
    return 1
  fi
  return 0
}

# _faz_pr_show — the scoped read every other read is built on.
# --detect false matters: with detection left on, az can silently adopt an
# organisation inferred from the local git remote instead of the configured one.
_faz_pr_show() {
  local id="$1" out err rc=0
  _faz_capture out err az repos pr show --id "$id" --organization "$(_faz_org_url)" --detect false -o json || rc=$?
  if [ "$rc" -ne 0 ]; then
    if grep -qiE 'TF400813|401|expired|not authorized|invalid personal access token' <<<"$err$out"; then
      _forge_reject_identity "the az / Azure DevOps identity" "the platform rejected it" "az login"
      return 1
    fi
    echo "ERROR: could not read proposal $id: $err $out" >&2
    return 1
  fi
  _faz_assert_scope "$out" "$id" || return 1
  printf '%s' "$out"
}

# _faz_repo — the repository resource, fetched once: the metadata capability
# answers are derived from.
_faz_repo() {
  if [ -n "$_FAZ_REPO_JSON" ]; then
    printf '%s' "$_FAZ_REPO_JSON"
    return 0
  fi
  _faz_args
  local out err rc=0
  _faz_capture out err az repos show --repository "$FORGE_AZDO_REPO" "${_faz_common[@]}" -o json || rc=$?
  if [ "$rc" -ne 0 ]; then
    if grep -qiE 'TF400813|401|expired|not authorized|invalid personal access token' <<<"$err$out"; then
      _forge_reject_identity "the az / Azure DevOps identity" "the platform rejected it" "az login"
      return 1
    fi
    echo "ERROR: could not read repository ${FORGE_AZDO_REPO}: $err $out" >&2
    return 1
  fi
  _FAZ_REPO_JSON="$out"
  printf '%s' "$_FAZ_REPO_JSON"
}

# _faz_default_branch — short name (the resource reports refs/heads/<name>)
_faz_default_branch() {
  local repo rc=0
  repo="$(_faz_repo)" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  jq -r '.defaultBranch // "refs/heads/main" | sub("^refs/heads/"; "")' <<<"$repo"
}

# _faz_branch_policies [branch] — policy configurations in force on a branch
# (default: the repository's default branch). Policies are per-branch on Azure
# DevOps exactly as protection is per-branch on GitHub, so the branch is a
# parameter: a project can require builds on main and require nothing on
# release/1.2.
_faz_branch_policies() {
  local branch="${1:-}" repo rc=0
  repo="$(_faz_repo)" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  local repo_id
  repo_id="$(jq -r '.id' <<<"$repo")"
  [ -z "$branch" ] && { branch="$(_faz_default_branch)" || return 1; }
  _faz_args
  az repos policy list --repository-id "$repo_id" --branch "$branch" \
    "${_faz_common[@]}" -o json 2>/dev/null
}

# _faz_enforcement_for_branch — is there an enabled, BLOCKING build/status
# policy on this branch? Blocking is the part that matters: a non-blocking
# policy reports a result and lets the merge through anyway.
_faz_enforcement_for_branch() {
  local branch="$1" pol
  if [ -z "$branch" ]; then
    echo "ERROR: enforcement query needs a branch" >&2
    return 1
  fi
  if pol="$(_faz_branch_policies "$branch")"; then
    jq -r 'if (map(select(((.type.displayName // "") | test("build|status"; "i"))
                          and (.isEnabled // false) and (.isBlocking // false))) | length) > 0
           then true else false end' <<<"$pol"
  else
    echo "false"
  fi
}

_adapter_enforcement_for_branch() {
  _faz_guard || return $?
  # Fail closed with no identity: the landing gate must refuse rather than
  # waive on an answer that was never obtained.
  if _faz_nowrite; then echo "false"; return 0; fi
  _faz_enforcement_for_branch "$1"
}

# _faz_policy_types — the policy types this PROJECT offers. Asking the platform
# what it offers is what keeps the merge-queue answer out of a vendor table: if
# Azure DevOps ships a merge queue, this query starts answering differently with
# no change to this adapter.
_faz_policy_types() {
  _faz_args
  az devops invoke --area policy --resource types \
    --route-parameters project="$FORGE_AZDO_PROJECT" \
    --api-version 7.1 --organization "$(_faz_org_url)" -o json 2>/dev/null
}

# -----------------------------------------------------------------------------
# Operations
# -----------------------------------------------------------------------------

_adapter_create_branch() {
  _faz_guard || return $?
  local name="$1" from="${2:-}"
  local remote="${FORGE_REMOTE:-origin}"
  if _faz_nowrite; then
    _forge_nowrite_intent "create branch '$name'" "from '${from:-<default branch>}', publish to '$remote'"
    echo "DRYRUN-$name"
    return 0
  fi
  if [ -z "$from" ]; then
    local rc=0
    from="$(_faz_default_branch)" || rc=$?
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
  _faz_guard || return $?
  local branch="$1" base="$2" title="$3" body_file="$4"
  if _faz_nowrite; then
    _forge_nowrite_intent "propose '$branch' onto '$base'" "title: $title"
    echo "DRYRUN-PROPOSAL"
    return 0
  fi
  # The body goes through a request file, not through argv.
  #
  # `--description "$(cat "$body_file")"` put the entire proposal body on a
  # command line — world-readable in the process table on a shared host, and
  # subject to ARG_MAX — and command substitution silently strips its trailing
  # newlines, so the same body proposed here and on GitHub (--body-file, byte
  # exact) would not be the same text. jq --rawfile preserves the file verbatim,
  # and this is the same --in-file path the completion below already uses.
  local body rc=0 out
  body="$(mktemp "${TMPDIR:-/tmp}/forge-azdo-body.XXXXXX")" || { echo "ERROR: could not create a temporary file for the request body" >&2; return 1; }
  if ! jq -n --rawfile d "$body_file" --arg t "$title" \
        --arg s "refs/heads/${branch}" --arg g "refs/heads/${base}" \
        '{sourceRefName:$s, targetRefName:$g, title:$t, description:$d}' >"$body"; then
    rm -f "$body"
    echo "ERROR: could not build the proposal request body from $body_file" >&2
    return 1
  fi
  # stdout and stderr apart: the id is read from the JSON answer, which an az
  # WARNING on stderr would otherwise make unparseable after the proposal exists.
  local err=""
  _faz_capture out err az devops invoke --area git --resource pullrequests \
    --route-parameters project="$FORGE_AZDO_PROJECT" repositoryId="$FORGE_AZDO_REPO" \
    --http-method POST --in-file "$body" --api-version 7.1 \
    --organization "$(_faz_org_url)" -o json || rc=$?
  rm -f "$body"
  if [ "$rc" -ne 0 ]; then
    echo "ERROR: could not propose '$branch' onto '$base': $err $out" >&2
    return 1
  fi
  local id
  id="$(jq -r '.pullRequestId // empty' <<<"$out" 2>/dev/null || true)"
  if [ -z "$id" ]; then
    echo "ERROR: proposal was created but its id could not be read from: $out" >&2
    return 1
  fi
  echo "$id"
}

_adapter_get_proposal() {
  _faz_guard || return $?
  local id="$1"
  _faz_nowrite && { _forge_nowrite_read_refusal get_proposal; return $?; }
  local out rc=0
  out="$(_faz_pr_show "$id")" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  # Platform vocabulary (active/completed/abandoned) → contract vocabulary.
  jq '{id: (.pullRequestId|tostring), title: .title,
       source_branch: (.sourceRefName | sub("^refs/heads/"; "")),
       target_branch: (.targetRefName | sub("^refs/heads/"; "")),
       state: (if .status == "completed" then "merged"
               elif .status == "abandoned" then "closed"
               elif (.isDraft // false) then "draft"
               else "open" end),
       url: ((.repository.webUrl // "") + "/pullrequest/" + (.pullRequestId|tostring))}' <<<"$out"
}

_adapter_get_checks() {
  _faz_guard || return $?
  local id="$1"
  _faz_nowrite && { _forge_nowrite_read_refusal get_checks; return $?; }
  local out err rc=0
  # Scope first: the policy-list read below is org-scoped and carries nothing
  # identifying the repository, so the proposal is resolved and checked against
  # the configured repository BEFORE its policy evaluations are believed.
  _faz_pr_show "$id" >/dev/null || return 1
  _faz_capture out err az repos pr policy list --id "$id" --organization "$(_faz_org_url)" --detect false -o json || rc=$?
  # Exactly one JSON array: jq accepts empty input, and nothing is not a list.
  if [ "$rc" -ne 0 ] || ! jq -s -e 'length == 1 and (.[0] | type) == "array"' <<<"$out" >/dev/null 2>&1; then
    echo "ERROR: could not read checks for proposal $id: $err $out" >&2
    return 1
  fi
  # Only build/status policies are "checks"; reviewer policies are reviews, and
  # reporting them here would double-count a human approval as a green check.
  jq --arg id "$id" '
    [ .[]
      | select((.configuration.type.displayName // "") | test("build|status"; "i"))
      | {name: (.configuration.type.displayName // "policy"),
         # Only a policy still queued or running is pending. Anything else that
         # is not approved or not applicable — rejected, broken, a status this
         # adapter does not know — is failing: an unrecognised status is not a
         # pass, and reading it as "still running" would show a red change as
         # in flight.
         verdict: (if   .status == "approved"                           then "passing"
                   elif .status == "notApplicable"                      then "skipped"
                   elif .status == "queued" or .status == "running"     then "pending"
                   else "failing" end)} ] as $c
    | {id: $id,
       verdict: (if   ($c | length) == 0                                     then "none"
                 elif ($c | map(select(.verdict == "failing")) | length) > 0 then "failing"
                 elif ($c | map(select(.verdict == "pending")) | length) > 0 then "pending"
                 else "passing" end),
       checks: $c}' <<<"$out"
}

_adapter_get_reviews() {
  _faz_guard || return $?
  local id="$1"
  _faz_nowrite && { _forge_nowrite_read_refusal get_reviews; return $?; }
  local out rc=0
  out="$(_faz_pr_show "$id")" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  # Azure DevOps vote scale → contract verdicts.
  #   10 approved · 5 approved with suggestions · 0 no vote
  #   -5 waiting for author · -10 rejected
  jq --arg id "$id" '
    [ .reviewers[]? | select(.vote != 0)
      | {reviewer: (.displayName // .uniqueName // "unknown"),
         verdict: (if   .vote >= 5   then "approved"
                   elif .vote <= -10 then "changes_requested"
                   else "commented" end)} ] as $r
    | {id: $id,
       verdict: (if   ($r | length) == 0                                               then "none"
                 elif ($r | map(select(.verdict == "changes_requested")) | length) > 0 then "changes_requested"
                 elif ($r | map(select(.verdict == "approved")) | length) > 0          then "approved"
                 else "pending" end),
       reviews: $r}' <<<"$out"
}

# list_proposals is DECLINED: there is no _adapter_list_proposals, and this
# declaration is the reason the port prints with its reserved exit 2 (the
# exit is the port's to answer, never an adapter's — docs/forge-port.md § Exit
# vocabulary).
#
# Not implemented because no single read answers what the contract asks for:
# `az repos pr list` carries no check results (the verdict is a separate,
# org-scoped `az repos pr policy list` per pull request, each needing the scope
# assertion every other read here makes), and it has no merged-since filter (a
# date window would be pages read and filtered client-side, with truncation
# then a property of the paging rather than of the platform's answer). Doing
# that safely is its own story, not a side effect of this one. Nothing is asked
# of the platform, so the answer is the same with or without an identity.
_adapter_declines_list_proposals() {
  echo "       Azure DevOps reports check results per pull request, not in a list, and has no"
  echo "       merged-since filter; see docs/forge-port.md § list_proposals."
}

_adapter_land_proposal() {
  _faz_guard || return $?
  local id="$1" strategy="$2" enqueue="$3"
  if _faz_nowrite; then
    local what="land"; [ "$enqueue" = "1" ] && what="enqueue"
    _forge_nowrite_intent "$what proposal '$id'" "strategy: $strategy"
    return 0
  fi
  if [ "$enqueue" = "1" ]; then
    # Azure DevOps has no merge queue to join. Unreachable through the port
    # (native_merge_queue resolves false, so the port substitutes a direct
    # land), but called directly the adapter answers honestly: a failure (1).
    # Not 2 — that is the port's answer alone, and an adapter declines a whole
    # operation by declaration, which an enqueue (a flag of land_proposal) is
    # not (docs/forge-port.md § Exit vocabulary).
    echo "ERROR: Azure DevOps Repos offers no merge queue to enqueue into; nothing was landed" >&2
    return 1
  fi
  # The completion below is repo-scoped by its route parameters while the reads
  # are org-scoped, so confirm the id really belongs to the configured
  # repository before landing it — otherwise a verdict read about one pull
  # request could authorise a landing of another.
  _faz_pr_show "$id" >/dev/null || return 1
  local merge_strategy
  case "$strategy" in
    squash) merge_strategy="squash" ;;
    rebase) merge_strategy="rebase" ;;
    *) echo "ERROR: unsupported strategy '$strategy'" >&2; return 1 ;;
  esac
  # `az repos pr update` exposes only --squash, which cannot express rebase.
  # Completing through the REST resource states the strategy exactly, so the
  # port never reports "landed with rebase" over a merge commit.
  local body rc=0 out
  body="$(mktemp "${TMPDIR:-/tmp}/forge-azdo-body.XXXXXX")" || { echo "ERROR: could not create a temporary file for the request body" >&2; return 1; }
  if ! jq -n --arg ms "$merge_strategy" \
        '{status:"completed", completionOptions:{mergeStrategy:$ms, deleteSourceBranch:false}}' >"$body"; then
    rm -f "$body"
    echo "ERROR: could not build the completion request body for proposal $id" >&2
    return 1
  fi
  out="$(az devops invoke --area git --resource pullrequests \
          --route-parameters project="$FORGE_AZDO_PROJECT" \
            repositoryId="$FORGE_AZDO_REPO" pullRequestId="$id" \
          --http-method PATCH --in-file "$body" --api-version 7.1 \
          --organization "$(_faz_org_url)" -o json 2>&1)" || rc=$?
  rm -f "$body"
  if [ "$rc" -ne 0 ]; then
    echo "ERROR: could not land proposal $id: $out" >&2
    return 1
  fi
  return 0
}

# -----------------------------------------------------------------------------
# Capability declaration — every answer comes from the platform's own metadata
# -----------------------------------------------------------------------------

# _faz_merge_strategy_policy — the branch's "merge strategy" policy, if any
_faz_merge_strategy_policy() {
  local pol
  pol="$(_faz_branch_policies)" || return 1
  jq -e 'map(select(((.type.displayName // "") | test("merge strategy"; "i")) and (.isEnabled // false)))
         | if length > 0 then .[0] else empty end' <<<"$pol" 2>/dev/null
}

_adapter_get_capability() {
  _faz_guard || return $?
  local key="$1"
  if _faz_nowrite; then
    _forge_announce "capability '$key' declared unavailable — reason: no-identity"
    echo "false"
    return 0
  fi

  local pol types strat
  case "$key" in
    strategy_squash|strategy_rebase)
      # With no merge-strategy policy configured, the platform imposes no
      # restriction and every strategy is permitted.
      if ! strat="$(_faz_merge_strategy_policy)"; then
        echo "true"
        return 0
      fi
      if [ "$key" = "strategy_squash" ]; then
        jq -r 'if (.settings.allowSquash // false) then true else false end' <<<"$strat"
      else
        jq -r 'if ((.settings.allowRebase // false) or (.settings.allowRebaseMerge // false)) then true else false end' <<<"$strat"
      fi ;;
    required_checks_enforcement)
      # The CAPABILITY answers for the default branch, because a capability
      # declaration is a property of the repository. The landing gate asks
      # per-branch instead, through _adapter_enforcement_for_branch.
      local default_branch
      default_branch="$(_faz_default_branch)" || return 1
      _faz_enforcement_for_branch "$default_branch" ;;
    native_merge_queue|batched_merging)
      if types="$(_faz_policy_types)"; then
        jq -r 'if ((.value // []) | map(select((.displayName // "") | test("merge queue|merge train"; "i"))) | length) > 0
               then true else false end' <<<"$types"
      else
        echo "false"
      fi ;;
    auto_merge_on_green)
      # Two parts, and only the second is a platform answer — say so plainly
      # rather than dressing the first up as one:
      #
      #  (a) --auto-complete is a CLIENT-VERSION probe, not a subscription or
      #      tenant check. Azure DevOps exposes no server-side toggle for
      #      auto-complete, so there is nothing to ask the platform about; what
      #      can vary is whether the installed az exposes the flag.
      #  (b) whether the branch actually enforces checks IS a platform answer,
      #      and it is the part that makes auto-complete mean "on green" rather
      #      than "complete immediately".
      #
      # The conjunction is what the capability claims, so both are required.
      local has_autocomplete="false" enforced
      if az repos pr update --help 2>/dev/null | grep -q -- '--auto-complete'; then
        has_autocomplete="true"
      fi
      enforced="$(_adapter_get_capability required_checks_enforcement)"
      if [ "$has_autocomplete" = "true" ] && [ "$enforced" = "true" ]; then
        echo "true"
      else
        echo "false"
      fi ;;
    *)
      echo "ERROR: azuredevops adapter cannot answer capability '$key'" >&2
      return 1 ;;
  esac
}

# _adapter_get_auth_capability — resolved from the identity in force.
_adapter_get_auth_capability() {
  # A workload identity announces itself by the federated-token file the CI
  # platform writes; that is the only case where no secret is stored anywhere.
  if [ -n "${AZURE_FEDERATED_TOKEN_FILE:-}" ]; then
    echo "federated"
    return 0
  fi
  if az account show >/dev/null 2>&1; then
    echo "user-session"
    return 0
  fi
  if [ -n "${AZURE_DEVOPS_EXT_PAT:-}" ]; then
    echo "token-fallback"
    return 0
  fi
  # No identity resolvable: the adapter's primary class is still the az session.
  echo "user-session"
}

_adapter_get_required_authority() {
  cat <<'EOF'
Code (Read) — read repository, branch policies and pull requests
Code (Write) — publish a branch
Code (Contribute to pull requests) — open, update and complete a proposal
Project (Read) — read the project's policy-type catalogue
EOF
}
