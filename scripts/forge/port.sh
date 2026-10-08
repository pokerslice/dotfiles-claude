#!/usr/bin/env bash
# port.sh — Platform-neutral forge-port dispatcher.
#
# Selects the active code-host adapter via FORGE_PLATFORM and delegates every
# operation to it. This file contains NO vendor-specific logic; all platform
# details live in the adapters (scripts/forge/<platform>.sh).
#
# Usage:
#   bash scripts/forge/port.sh <operation> [args...]
#   # or: source scripts/forge/port.sh && propose_change …
#
# See docs/forge-port.md for the full, versioned interface contract.

# Must run under bash — BASH_SOURCE plus the bashisms here and in the adapters
# are undefined in zsh/dash and fail with a confusing bash-internals error
# instead of an actionable message (same guard as the board port).
if [ -z "${BASH_VERSION:-}" ]; then
  echo "port.sh requires bash (run with bash or from a bash shell)" >&2
  exit 64  # EX_USAGE
fi

set -euo pipefail

FORGE_PORT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=/dev/null
source "${FORGE_PORT_DIR}/lib.sh"

# The contract version this dispatcher implements. Must match the
# Contract-Version line in docs/forge-port.md (validate-config.sh gates it).
FORGE_CONTRACT_VERSION="1.3.0"

# The operations the contract declares. The normative list is the heading set in
# docs/forge-port.md § Operation set; this registry is what the CLI dispatches,
# and the conformance suite asserts the two agree — so an operation added to the
# contract and not wired here fails immediately.
_FORGE_PUBLIC_FNS="create_branch propose_change get_proposal get_queue_entry get_checks get_reviews land_proposal get_capability get_auth_capability get_required_authority"

# The capability keys the contract declares (docs/forge-port.md § Capability
# declaration). This is a registry of QUESTIONS, not of answers: every answer is
# resolved by the adapter from the platform's own metadata.
_FORGE_CAPABILITY_KEYS="native_merge_queue batched_merging required_checks_enforcement auto_merge_on_green strategy_squash strategy_rebase"

# _forge_available_platforms — adapters actually present on disk
#
# The exclusions are the files in this directory that are NOT platforms: the
# dispatcher, its config loader, the shared library, and queue.sh — the
# integration queue, which is a CALLER of this port sitting above it, not a
# code host behind it. Left unexcluded, `FORGE_PLATFORM=queue` would be
# accepted as a platform name and the dispatcher would source the queue as an
# adapter, so every new non-adapter file in this directory belongs here.
_forge_available_platforms() {
  find "$FORGE_PORT_DIR" -maxdepth 1 -name '*.sh' \
    ! -name 'port.sh' ! -name 'load-config.sh' ! -name 'lib.sh' ! -name 'queue.sh' \
    -exec basename {} .sh \; | LC_ALL=C sort | tr '\n' ' '
}

# Load per-project forge configuration (fail closed if missing)
# shellcheck source=/dev/null
if ! source "${FORGE_PORT_DIR}/load-config.sh"; then
  # load-config.sh already printed the reason
  exit 65
fi

# The platform name is interpolated into a path AND that path is then SOURCED,
# so the value is validated as a whole STRING before either happens.
#
# It is a `[[ =~ ]]` match and not a grep for a specific reason: grep matches
# line by line, so a value containing a newline — FORGE_PLATFORM=$'../../evil\nmock'
# — satisfies a grep-based anchor check on its SECOND line while the FIRST line
# is what gets interpolated into the path and sourced. That is arbitrary code
# execution from a config value. Bash's `=~` anchors against the entire string,
# newline included, and rejects it.
if ! [[ "${FORGE_PLATFORM}" =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
  echo "ERROR: FORGE_PLATFORM is not a valid platform name" >&2
  printf "       received: %q\n" "${FORGE_PLATFORM}" >&2
  echo "       Available platforms: $(_forge_available_platforms)" >&2
  exit 65
fi

# Fail closed on a platform we do not ship an adapter for: GitLab is specified by
# the contract but deliberately unimplemented, and "no adapter" must announce
# itself rather than degrade into a default.
#
# Membership in the enumerated set, NOT merely "a file exists at that path": the
# two differ whenever something else can put a .sh file in this directory, and
# the enumerated set is also what the error message offers the user, so checking
# anything else lets the two disagree.
_forge_platform_known=0
for _forge_p in $(_forge_available_platforms); do
  [ "$_forge_p" = "$FORGE_PLATFORM" ] && _forge_platform_known=1
done
unset _forge_p
if [ "$_forge_platform_known" -ne 1 ]; then
  echo "ERROR: No forge adapter for FORGE_PLATFORM='${FORGE_PLATFORM}'" >&2
  echo "       Available platforms: $(_forge_available_platforms)" >&2
  echo "       See docs/forge-port.md for what an adapter must answer." >&2
  exit 65
fi
unset _forge_platform_known
_forge_adapter_path="${FORGE_PORT_DIR}/${FORGE_PLATFORM}.sh"

# shellcheck source=/dev/null
source "$_forge_adapter_path"

# _forge_need_value — a flag that takes a value must HAVE one.
#
# The previous form, `shift 2 || true`, swallowed the failed shift when the
# value was missing: $# never reached 0, the while loop saw the same trailing
# flag forever and the port span at 100% CPU instead of reporting a usage error.
# A truncated argv is a mistake, not a hang.
_forge_need_value() {
  local flag="$1" have="$2"
  if [ "$have" -lt 2 ]; then
    echo "ERROR: $flag requires a value" >&2
    return 64
  fi
  return 0
}

# _forge_require_adapter — the reserved "not supported on this platform" outcome
_forge_require_adapter() {
  local fn="$1"
  if ! declare -F "$fn" >/dev/null; then
    echo "ERROR: Adapter '${FORGE_PLATFORM}' does not implement ${fn} — not supported on this platform" >&2
    return 2
  fi
  return 0
}

# -----------------------------------------------------------------------------
# Port interface
# -----------------------------------------------------------------------------

# create_branch <name> [--from <ref>]
# Returns: branch name on stdout. Exit: 0 / 64 usage / non-zero failure.
create_branch() {
  local name="" from=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --from) _forge_need_value --from $# || return 64; from="$2"; shift 2 ;;
      --from=*) from="${1#--from=}"; shift ;;
      -*) echo "usage: create_branch <name> [--from <ref>]" >&2; return 64 ;;
      *) if [ -z "$name" ]; then name="$1"; shift; else
           echo "usage: create_branch <name> [--from <ref>]" >&2; return 64
         fi ;;
    esac
  done
  if [ -z "$name" ]; then
    echo "usage: create_branch <name> [--from <ref>]" >&2
    return 64
  fi
  _forge_require_adapter _adapter_create_branch || return $?
  _adapter_create_branch "$name" "$from"
}

# propose_change <branch> --base <b> --title <t> --body-file <f>
# --base is REQUIRED and has no default (REQ-488 made mechanical): the target
# branch is stated before the proposal exists, and an omission is a usage error
# that never reaches the platform.
propose_change() {
  local branch="" base="" title="" body_file=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --base) _forge_need_value --base $# || return 64; base="$2"; shift 2 ;;
      --base=*) base="${1#--base=}"; shift ;;
      --title) _forge_need_value --title $# || return 64; title="$2"; shift 2 ;;
      --title=*) title="${1#--title=}"; shift ;;
      --body-file) _forge_need_value --body-file $# || return 64; body_file="$2"; shift 2 ;;
      --body-file=*) body_file="${1#--body-file=}"; shift ;;
      -*) echo "usage: propose_change <branch> --base <b> --title <t> --body-file <f>" >&2; return 64 ;;
      *) if [ -z "$branch" ]; then branch="$1"; shift; else
           echo "usage: propose_change <branch> --base <b> --title <t> --body-file <f>" >&2; return 64
         fi ;;
    esac
  done
  if [ -z "$branch" ]; then
    echo "usage: propose_change <branch> --base <b> --title <t> --body-file <f>" >&2
    return 64
  fi
  if [ -z "$base" ]; then
    echo "ERROR: propose_change requires an explicit --base; there is no default target branch." >&2
    echo "       State the branch the change is proposed onto before proposing it." >&2
    return 64
  fi
  if [ -z "$title" ]; then
    echo "ERROR: propose_change requires --title" >&2
    return 64
  fi
  if [ -z "$body_file" ]; then
    echo "ERROR: propose_change requires --body-file" >&2
    return 64
  fi
  if [ ! -f "$body_file" ]; then
    echo "ERROR: propose_change --body-file not found: $body_file" >&2
    return 64
  fi
  _forge_require_adapter _adapter_propose_change || return $?
  _adapter_propose_change "$branch" "$base" "$title" "$body_file"
}

# get_proposal <id> — proposal record in the contract's vocabulary (JSON)
#
# `head_sha` (1.3.0) is OPTIONAL — an adapter that can read the proposal's head
# commit reports it, one that cannot omits it — but when it is present it must
# be a non-empty string: a caller binds "the commit that merged" to "the commit
# that was gated" on it, so a malformed value is a failed read, not a value.
get_proposal() {
  if [ $# -ne 1 ] || [ -z "${1:-}" ]; then
    echo "usage: get_proposal <id>" >&2; return 64
  fi
  _forge_require_adapter _adapter_get_proposal || return $?
  local out rc=0
  out="$(_adapter_get_proposal "$1")" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  if ! jq -e 'if has("head_sha") then (.head_sha | type == "string" and length > 0) else true end' \
       <<<"$out" >/dev/null 2>&1; then
    echo "ERROR: adapter '${FORGE_PLATFORM}' answered get_proposal for proposal $1 with an unusable head_sha" >&2
    return 1
  fi
  printf '%s\n' "$out"
}

# get_queue_entry <id> — the proposal's native-merge-queue standing, together
# with the proposal facts needed to attribute it, in ONE platform read
# (docs/forge-port.md § get_queue_entry):
#   {"id","state","target_branch","head_sha","viewer",
#    "queue_state": queued|unmergeable|armed|not_queued,
#    "entry": {"enqueued_at","enqueuer"}|null,
#    "auto_merge": {"enabled_at","enabled_by"}|null}
#
# Support is declared by IMPLEMENTING the operation: an adapter with no
# per-proposal queue read omits _adapter_get_queue_entry and the caller gets
# the reserved exit 2, never a guessed answer. The adapter is required BEFORE
# the arguments are checked, so "not supported" is the answer on such a
# platform however the operation is called.
#
# The answer is validated HERE, at the port: a caller reconciles a land it
# cannot otherwise prove on this answer, so an answer that is not exactly one
# JSON object of the contract's shape, or that is about a different proposal,
# is a failure — never a "probably queued".
# shellcheck disable=SC2016
# (a jq program: `$xs` and `$v` are jq variables, not shell ones.)
_FORGE_QUEUE_ENTRY_SHAPE='
  def nonempty: type == "string" and length > 0;
  def opt_text: . == null or nonempty;
  def one_of($xs): . as $v | $xs | any(.[]; . == $v);
  type == "object"
  and has("entry") and has("auto_merge")
  and (.id | nonempty)
  and (.state | one_of(["draft","open","merged","closed"]))
  and (.target_branch | nonempty)
  and (.head_sha | nonempty)
  and (.viewer | nonempty)
  and (.queue_state | one_of(["queued","unmergeable","armed","not_queued"]))
  and (.entry == null
       or ((.entry | type) == "object" and (.entry.enqueued_at | opt_text) and (.entry.enqueuer | opt_text)))
  and (.auto_merge == null
       or ((.auto_merge | type) == "object" and (.auto_merge.enabled_at | opt_text) and (.auto_merge.enabled_by | opt_text)))
  and (if   (.queue_state == "queued" or .queue_state == "unmergeable") then (.entry | type) == "object"
       elif .queue_state == "armed" then .entry == null and (.auto_merge | type) == "object"
       else .entry == null and .auto_merge == null end)'

get_queue_entry() {
  _forge_require_adapter _adapter_get_queue_entry || return $?
  if [ $# -ne 1 ] || [ -z "${1:-}" ]; then
    echo "usage: get_queue_entry <id>" >&2; return 64
  fi
  local out rc=0 docs aid
  out="$(_adapter_get_queue_entry "$1")" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  # Exactly ONE JSON document: empty output and a second document appended to
  # a good one are both unreadable answers, not a first-match.
  docs="$(jq -s 'length' <<<"$out" 2>/dev/null || echo "")"
  if [ "$docs" != "1" ]; then
    echo "ERROR: adapter '${FORGE_PLATFORM}' did not answer get_queue_entry for proposal $1 with exactly one JSON object" >&2
    return 1
  fi
  # An answer about a DIFFERENT proposal is not an answer about this one. The
  # adapter must report the id the PLATFORM returned, not echo its input.
  aid="$(jq -r '.id // "" | tostring' <<<"$out" 2>/dev/null || echo "")"
  if [ "$aid" != "$1" ]; then
    echo "ERROR: adapter '${FORGE_PLATFORM}' answered get_queue_entry for '${aid}', not for proposal $1" >&2
    return 1
  fi
  if ! jq -e "$_FORGE_QUEUE_ENTRY_SHAPE" <<<"$out" >/dev/null 2>&1; then
    echo "ERROR: adapter '${FORGE_PLATFORM}' answered get_queue_entry for proposal $1 outside the contract (expected queue_state queued|unmergeable|armed|not_queued with a consistent entry/auto_merge, and state/target_branch/head_sha/viewer)" >&2
    return 1
  fi
  printf '%s\n' "$out"
}

# get_checks <id> — check results in the contract's vocabulary (JSON)
get_checks() {
  if [ $# -ne 1 ] || [ -z "${1:-}" ]; then
    echo "usage: get_checks <id>" >&2; return 64
  fi
  _forge_require_adapter _adapter_get_checks || return $?
  _adapter_get_checks "$1"
}

# get_reviews <id> — review verdicts in the contract's vocabulary (JSON)
get_reviews() {
  if [ $# -ne 1 ] || [ -z "${1:-}" ]; then
    echo "usage: get_reviews <id>" >&2; return 64
  fi
  _forge_require_adapter _adapter_get_reviews || return $?
  _adapter_get_reviews "$1"
}

# get_capability <key> | --all
# Answers come from the adapter, which resolves them from the platform's own
# metadata under the authorization in force.
get_capability() {
  local key="${1:-}"
  if [ -z "$key" ]; then
    echo "usage: get_capability <key>|--all" >&2
    echo "keys: $_FORGE_CAPABILITY_KEYS" >&2
    return 64
  fi
  _forge_require_adapter _adapter_get_capability || return $?

  if [ "$key" = "--all" ]; then
    local k v rc=0 out="{"
    local first=1
    for k in $_FORGE_CAPABILITY_KEYS; do
      v=""
      v="$(_forge_capability_answer "$k")" || rc=$?
      [ "$rc" -ne 0 ] && return "$rc"
      [ "$first" -eq 1 ] || out="${out},"
      out="${out}\"${k}\":${v}"
      first=0
    done
    echo "${out}}"
    return 0
  fi

  case " $_FORGE_CAPABILITY_KEYS " in
    *" $key "*) ;;
    *) echo "ERROR: unknown capability key '$key'" >&2
       echo "keys: $_FORGE_CAPABILITY_KEYS" >&2
       return 64 ;;
  esac
  _forge_capability_answer "$key"
}

# _forge_capability_answer — ask the adapter for ONE key and validate the answer.
#
# Both the single-key and the --all path go through here. They used to differ:
# only --all validated, while the single-key path passed the adapter's raw
# output straight back — and the single-key path is the one land_proposal gates
# on, so an adapter answering "yes" (or an error string, or nothing) was read as
# "not true" and silently degraded the gate instead of failing it.
_forge_capability_answer() {
  local key="$1" v rc=0
  v="$(_adapter_get_capability "$key")" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  case "$v" in
    true|false) ;;
    *) echo "ERROR: adapter '${FORGE_PLATFORM}' answered '$v' for capability '$key' (expected true/false)" >&2
       return 1 ;;
  esac
  echo "$v"
}

# get_auth_capability — exactly one of federated | user-session | token-fallback
get_auth_capability() {
  _forge_require_adapter _adapter_get_auth_capability || return $?
  local v rc=0
  v="$(_adapter_get_auth_capability)" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  case "$v" in
    federated|user-session|token-fallback) ;;
    *) echo "ERROR: adapter '${FORGE_PLATFORM}' declared auth capability '$v', which is not one of federated|user-session|token-fallback" >&2
       return 1 ;;
  esac
  if [ "$v" = "token-fallback" ]; then
    _forge_announce "operating on a fallback credential — it carries a rotation obligation"
  fi
  echo "$v"
}

# get_required_authority — least platform permissions, one per line
get_required_authority() {
  _forge_require_adapter _adapter_get_required_authority || return $?
  local out rc=0
  out="$(_adapter_get_required_authority)" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  if [ -z "$out" ]; then
    echo "ERROR: adapter '${FORGE_PLATFORM}' declared no least-authority set" >&2
    return 1
  fi
  printf '%s\n' "$out"
}

# land_proposal <id> --strategy squash|rebase [--enqueue]
#
# This is the only sanctioned route by which a change lands on a default branch,
# so it carries two gates, both at the PORT boundary:
#
# 1. Landability (docs/forge-port.md § Landing gate). The port reads the checks
#    and the reviews first and REFUSES to land a proposal that is failing,
#    pending, or has changes requested — unless the platform declares
#    required_checks_enforcement, in which case the platform itself is the
#    authority and the port says so and delegates. There is no override flag:
#    a silent bypass is how a red merge happens, and an override nobody sees is
#    the same thing with extra steps.
# 2. Capability (docs/forge-port.md § Capability gating). An undeclared
#    capability is never passed through to the adapter: the port picks a
#    declared alternative and says so, or reports that it cannot proceed
#    (exit 2) without making any platform call.
#
# Enforcing both here rather than in each caller is what makes them properties
# of the system instead of conventions.
land_proposal() {
  local id="" strategy="" enqueue=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --strategy) _forge_need_value --strategy $# || return 64; strategy="$2"; shift 2 ;;
      --strategy=*) strategy="${1#--strategy=}"; shift ;;
      --enqueue) enqueue=1; shift ;;
      -*) echo "usage: land_proposal <id> --strategy squash|rebase [--enqueue]" >&2; return 64 ;;
      *) if [ -z "$id" ]; then id="$1"; shift; else
           echo "usage: land_proposal <id> --strategy squash|rebase [--enqueue]" >&2; return 64
         fi ;;
    esac
  done
  if [ -z "$id" ]; then
    echo "usage: land_proposal <id> --strategy squash|rebase [--enqueue]" >&2
    return 64
  fi
  case "$strategy" in
    squash|rebase) ;;
    "") echo "ERROR: land_proposal requires --strategy squash|rebase" >&2; return 64 ;;
    *)  echo "ERROR: unknown merge strategy '$strategy' (expected squash|rebase)" >&2; return 64 ;;
  esac
  _forge_require_adapter _adapter_land_proposal || return $?

  local substituted="false" rc=0
  local want other declared

  # No-write mode is resolved FIRST, before any capability question.
  #
  # It used to fall through to the capability gate, where an adapter that
  # fail-closes every capability to false (which is the correct no-identity
  # answer) made the port report exit 2 — the code RESERVED for "not supported
  # on this platform" — with the message "neither squash nor rebase is
  # declared". Both were false: the platform supports both, and the real reason
  # was that nobody had asked it. A no-write run announces its intention and
  # succeeds; it does not borrow the not-supported outcome to say so.
  # The hook is REQUIRED, not probed. `declare -F … &&` silently skipped this
  # whole branch for an adapter that lacked the function, putting it straight
  # back into the bug above — a missing obligation must fail loudly, not
  # degrade quietly. The conformance suite enumerates the required hooks from
  # the contract and asserts every adapter defines them.
  _forge_require_adapter _adapter_is_nowrite || return $?
  if _adapter_is_nowrite; then
    local nowrite_requested="land"
    [ "$enqueue" -eq 1 ] && nowrite_requested="enqueue"
    _forge_announce "no-write mode: capabilities were not resolved and nothing will be landed"
    _adapter_land_proposal "$id" "$strategy" "$enqueue" || return $?
    printf '{"id":"%s","outcome":"dry-run","strategy":"%s","requested":"%s","substituted":false}\n' \
      "$id" "$strategy" "$nowrite_requested"
    return 0
  fi

  # --- Landability gate -------------------------------------------------------
  #
  # The proposal is read first, for its TARGET branch. Enforcement used to be
  # asked about the repository's DEFAULT branch and then applied to whatever
  # branch the proposal actually targets — so a red change onto release/1.2 was
  # waved through on main's protection. Enforcement is a property of a branch,
  # so it is asked about the branch being landed onto.
  local prop_json prc=0 target=""
  prop_json="$(get_proposal "$id")" || prc=$?
  if [ "$prc" -ne 0 ]; then
    echo "ERROR: refusing to land proposal ${id}: the proposal could not be read." >&2
    echo "       Nothing about its state is known, so nothing about it is safe to assume." >&2
    return 3
  fi
  target="$(jq -r '.target_branch // ""' <<<"$prop_json" 2>/dev/null || echo "")"
  if [ -z "$target" ]; then
    echo "ERROR: refusing to land proposal ${id}: its target branch could not be determined." >&2
    return 3
  fi

  _forge_require_adapter _adapter_enforcement_for_branch || return $?
  local enforced="false"
  enforced="$(_adapter_enforcement_for_branch "$target")" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  case "$enforced" in
    true|false) ;;
    *) echo "ERROR: adapter '${FORGE_PLATFORM}' answered '$enforced' for enforcement on '${target}' (expected true/false)" >&2
       return 1 ;;
  esac

  local check_verdict="unreadable" review_verdict="unreadable"
  local blocked_checks="" blocked_reviews=""
  local checks_json reviews_json crc=0 rrc=0
  checks_json="$(get_checks "$id")" || crc=$?
  [ "$crc" -eq 0 ] && check_verdict="$(jq -r '.verdict // "unreadable"' <<<"$checks_json" 2>/dev/null || echo unreadable)"
  reviews_json="$(get_reviews "$id")" || rrc=$?
  [ "$rrc" -eq 0 ] && review_verdict="$(jq -r '.verdict // "unreadable"' <<<"$reviews_json" 2>/dev/null || echo unreadable)"

  # Two separate verdicts, because only ONE of them is something a
  # required-checks answer can speak to.
  case "$check_verdict" in
    failing|pending) blocked_checks="checks are ${check_verdict}" ;;
    unreadable)      blocked_checks="the checks could not be read" ;;
    # 'none' is also what "CI has not started yet" looks like — a branch pushed
    # seconds ago reports no checks, and GitHub maps no-checks-reported onto
    # none. It is therefore a block like any other: waivable only by a platform
    # that will hold the merge until checks arrive.
    none)            blocked_checks="the platform reports no checks yet" ;;
  esac
  if [ "$review_verdict" = "changes_requested" ]; then
    blocked_reviews="a reviewer requested changes"
  elif [ "$review_verdict" = "unreadable" ]; then
    blocked_reviews="the reviews could not be read"
  fi

  # A HUMAN VETO IS NEVER WAIVED BY A MACHINE-CHECKS ANSWER.
  #
  # required_checks_enforcement answers a question about status checks —
  # GitHub's required_status_checks says nothing whatsoever about
  # required_pull_request_reviews, and on most well-governed repositories a
  # merge with changes requested succeeds. Waiving the reviewer's veto on the
  # strength of a checks answer silently overrode a human decision with a
  # machine one, and announced a delegation that was false for reviews.
  # If a platform's review enforcement ever needs to be consulted, that is its
  # own capability, not this one.
  if [ -n "$blocked_reviews" ]; then
    echo "ERROR: refusing to land proposal ${id}: ${blocked_reviews}." >&2
    echo "       checks=${check_verdict} reviews=${review_verdict} target=${target}" >&2
    echo "       A review verdict is a human decision; required-checks enforcement does not" >&2
    echo "       speak to it and cannot waive it. Resolve the review — there is no override flag." >&2
    return 3
  fi

  if [ -n "$blocked_checks" ]; then
    if [ "$enforced" = "true" ]; then
      # Explicit, announced delegation — and ONLY about checks. The platform
      # enforces required checks on this target branch, so it is the authority
      # on whether the checks permit the merge, and it will refuse if they
      # do not.
      _forge_announce "proposal ${id} is not green on checks (${blocked_checks}), but the platform declares required-checks enforcement on '${target}'"
      _forge_announce "delegating the CHECKS decision to the platform, which will refuse the merge if its own check rules say so"
    else
      echo "ERROR: refusing to land proposal ${id}: ${blocked_checks}." >&2
      echo "       checks=${check_verdict} reviews=${review_verdict} target=${target}" >&2
      echo "       The platform declares no required-checks enforcement on '${target}'," >&2
      echo "       so nothing but this refusal stands between a red change and that branch." >&2
      echo "       Fix the change, or get the enforcement declared — there is no override flag." >&2
      return 3
    fi
  fi

  # --- Capability gate --------------------------------------------------------
  want="strategy_${strategy}"
  if [ "$strategy" = "squash" ]; then other="rebase"; else other="squash"; fi

  declared="$(get_capability "$want")" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  if [ "$declared" != "true" ]; then
    local alt_declared
    alt_declared="$(get_capability "strategy_${other}")" || rc=$?
    [ "$rc" -ne 0 ] && return "$rc"
    if [ "$alt_declared" = "true" ]; then
      _forge_announce "'$strategy' is not a declared strategy here; using declared alternative '$other'"
      strategy="$other"
      substituted="true"
    else
      echo "ERROR: neither squash nor rebase is declared available on '${FORGE_PLATFORM}' for this repository." >&2
      echo "       Not attempting the merge; cannot proceed." >&2
      return 2
    fi
  fi

  local outcome="landed" requested_outcome="land"
  if [ "$enqueue" -eq 1 ]; then
    requested_outcome="enqueue"
    local queue
    queue="$(get_capability native_merge_queue)" || rc=$?
    [ "$rc" -ne 0 ] && return "$rc"
    if [ "$queue" = "true" ]; then
      outcome="enqueued"
    else
      _forge_announce "no native merge queue is declared here; landing directly with '$strategy' instead"
      enqueue=0
      substituted="true"
    fi
  fi

  _adapter_land_proposal "$id" "$strategy" "$enqueue" || return $?
  # 'requested' is the landing route the caller asked for (land|enqueue);
  # 'strategy' is the one actually used. Either may differ from the request
  # when a declared alternative was substituted — hence 'substituted'.
  printf '{"id":"%s","outcome":"%s","strategy":"%s","requested":"%s","substituted":%s}\n' \
    "$id" "$outcome" "$strategy" "$requested_outcome" "$substituted"
}

# -----------------------------------------------------------------------------
# CLI dispatch — active ONLY when executed, not when sourced. An executed file
# that silently sources-and-exits reads as "empty result" rather than "wrong
# invocation"; dispatch or fail loudly (same lesson as the board port).
# -----------------------------------------------------------------------------
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  _cmd="${1:-}"; shift || true
  if [ -n "$_cmd" ] && case " $_FORGE_PUBLIC_FNS " in *" $_cmd "*) true ;; *) false ;; esac; then
    "$_cmd" "$@"
  else
    echo "usage: port.sh <command> [args...]" >&2
    echo "commands: $_FORGE_PUBLIC_FNS" >&2
    echo "contract: docs/forge-port.md (v${FORGE_CONTRACT_VERSION})" >&2
    echo "(or 'source port.sh' and call the function directly)" >&2
    exit 64  # EX_USAGE
  fi
fi
