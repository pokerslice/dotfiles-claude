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
_FORGE_PUBLIC_FNS="create_branch propose_change get_proposal get_checks get_reviews list_proposals land_proposal get_capability get_auth_capability get_required_authority"

# The capability keys the contract declares (docs/forge-port.md § Capability
# declaration). This is a registry of QUESTIONS, not of answers: every answer is
# resolved by the adapter from the platform's own metadata.
_FORGE_CAPABILITY_KEYS="native_merge_queue batched_merging required_checks_enforcement auto_merge_on_green strategy_squash strategy_rebase"

# _forge_available_platforms — adapters actually present on disk
#
# The exclusions are the files in this directory that are NOT platforms: the
# dispatcher, its config loader, the shared library, the neutral jq
# (jq-neutral.sh, AB#1054), and queue.sh — the
# integration queue, which is a CALLER of this port sitting above it, not a
# code host behind it. Left unexcluded, `FORGE_PLATFORM=queue` would be
# accepted as a platform name and the dispatcher would source the queue as an
# adapter, so every new non-adapter file in this directory belongs here.
_forge_available_platforms() {
  find "$FORGE_PORT_DIR" -maxdepth 1 -name '*.sh' \
    ! -name 'port.sh' ! -name 'load-config.sh' ! -name 'lib.sh' ! -name 'queue.sh' \
    ! -name 'jq-neutral.sh' \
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

# Sourced under errexit, unguarded, so a failing line in the adapter stops the
# load. Its status is not the port's answer: a syntax error makes bash exit 2
# here, and that 2 carries no _FORGE_UNSUPPORTED_MARK — which is how a caller
# tells it from the reserved "not supported".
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

# The reserved exit 2 — "not supported on this platform" — is the PORT's answer,
# never an adapter's. Exit 2 is also what jq says on a usage or I/O error and
# what bash says on a syntax error, so a 2 that merely came back from inside an
# adapter proves nothing about the platform. The port therefore says it in one
# place, _forge_unsupported, which prints this line on stderr with every exit 2
# it answers; a caller that acts on exit 2 checks for the line (docs/forge-port.md
# § Exit vocabulary). An adapter's own exit 2 is mapped to a failure
# (_forge_adapter_rc), and an adapter declines an operation by DECLARING it
# (_adapter_declines_<op>), not by returning 2.
_FORGE_UNSUPPORTED_MARK="forge-port: not supported on this platform (exit 2)"

_forge_unsupported() {
  echo "$_FORGE_UNSUPPORTED_MARK" >&2
  return 2
}

# _forge_require_adapter — an operation's adapter function, or the reserved
# "not supported on this platform" outcome: but ONLY for an operation the
# adapter DECLINES. An adapter that leaves _adapter_<op> out on purpose says why
# in _adapter_declines_<op>, whose lines are printed under the error, and the
# port answers exit 2 with its line. A function that is simply missing, with no
# declaration, is an adapter defect (a typo, a forgotten operation), and is
# reported as a failure (exit 1) — never as the outcome a caller may treat as
# harmless.
_forge_require_adapter() {
  local fn="$1" decline
  declare -F "$fn" >/dev/null && return 0
  decline="_adapter_declines_${fn#_adapter_}"
  if declare -F "$decline" >/dev/null; then
    echo "ERROR: Adapter '${FORGE_PLATFORM}' does not implement ${fn} — not supported on this platform" >&2
    "$decline" >&2 || true
    _forge_unsupported
    return 2
  fi
  echo "ERROR: Adapter '${FORGE_PLATFORM}' does not implement ${fn} and does not decline it (${decline})." >&2
  echo "       An operation an adapter omits without declaring why is an adapter defect, not 'not supported'." >&2
  return 1
}

# _forge_require_hook — a REQUIRED adapter hook (docs/forge-port.md § Adapter
# requirements): there is no declining one, so a missing hook is a failure
# whatever the adapter declares.
_forge_require_hook() {
  declare -F "$1" >/dev/null && return 0
  echo "ERROR: Adapter '${FORGE_PLATFORM}' does not define the required hook $1 — an adapter defect." >&2
  return 1
}

# _forge_adapter_rc <fn> <rc> — an adapter's exit status, as the port answers it.
# Every adapter call in this file passes its non-zero status through here, so an
# incidental 2 from inside an adapter is reported as the failure it is (1) and
# never as the reserved "not supported".
_forge_adapter_rc() {
  local fn="$1" rc="$2"
  if [ "$rc" -eq 2 ]; then
    echo "ERROR: adapter '${FORGE_PLATFORM}' ${fn} ended with exit 2, which only the port answers (not supported);" >&2
    echo "       an exit 2 from inside an adapter is a failure, and is reported as one (exit 1)." >&2
    return 1
  fi
  return "$rc"
}

# _forge_run <dest|-> <fn> [args...] — call <fn> with ERREXIT IN FORCE.
#
# Adapters are written for `set -e`: a command whose failure they do not check
# stops the operation. A function called on the left of `||` or `&&`, in an
# `if` condition, or after `!` runs with errexit OFF for its whole body, and bash
# offers no way to turn it back on from inside — `set -e` in that body, or in a
# subshell under it, is ignored too. So the port never calls an adapter like
# that: it calls it here, as a plain statement, in a subshell (or command
# substitution) that sets -e itself, and reads the status afterwards. An
# unchecked failure inside the adapter then ends the adapter, and the operation
# fails, instead of the adapter carrying on and returning whatever its last
# command did — success, with nothing performed.
#
# The subshell starts with no EXIT/INT/TERM handler. Bash shows a subshell its
# parent's handlers in `trap -p`, so an adapter that composes its own handler
# with the existing one (the mock's landing lock does) would otherwise install
# the CALLER's cleanup in the subshell and run it when the adapter returned.
#
# Always returns 0, so it is called as a plain statement; <fn>'s exit status is
# left in _FORGE_RC. dest "-" passes <fn>'s stdout through; any other dest is the
# name of a variable that receives it.
#
# The guarantee holds as far as the chain of calls above it is plain too: the
# CLI is (port.sh dispatches the operation as a plain statement), and so is
# every call the port makes to itself. A caller that sources port.sh and calls an
# operation in a ||/&&/if/! context has switched errexit off beneath that call,
# adapters included, and nothing below can undo it.
# DEFERRED: AB#814 — queue-calls-port-under-or
_FORGE_RC=0
# DEFERRED: AB#812 — adapter-cache-lost-per-call
_forge_run() {
  local _fr_dest="$1" _fr_fn="$2" _fr_out="" _fr_e=0
  shift 2
  case $- in *e*) _fr_e=1 ;; esac
  set +e
  if [ "$_fr_dest" = "-" ]; then
    ( trap - EXIT INT TERM; set -e; "$_fr_fn" "$@" )
    _FORGE_RC=$?
  else
    _fr_out="$(trap - EXIT INT TERM; set -e; "$_fr_fn" "$@")"
    _FORGE_RC=$?
    printf -v "$_fr_dest" '%s' "$_fr_out"
  fi
  [ "$_fr_e" -eq 0 ] || set -e
  return 0
}

# _forge_adapter <dest|-> <fn> [args...] — _forge_run for an ADAPTER function:
# its status, as the port answers it (_forge_adapter_rc), in _FORGE_RC. Every
# adapter call in this file goes through here, except the two that are
# predicates (_adapter_is_nowrite, whose status IS its answer) and the decline
# reason (printed, never acted on).
_forge_adapter() {
  _forge_run "$@"
  if [ "$_FORGE_RC" -ne 0 ]; then
    _forge_adapter_rc "$2" "$_FORGE_RC" || _FORGE_RC=$?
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
  _forge_adapter - _adapter_create_branch "$name" "$from"
  return "$_FORGE_RC"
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
  _forge_adapter - _adapter_propose_change "$branch" "$base" "$title" "$body_file"
  return "$_FORGE_RC"
}

# get_proposal <id> — proposal record in the contract's vocabulary (JSON)
get_proposal() {
  if [ $# -ne 1 ] || [ -z "${1:-}" ]; then
    echo "usage: get_proposal <id>" >&2; return 64
  fi
  _forge_require_adapter _adapter_get_proposal || return $?
  _forge_adapter - _adapter_get_proposal "$1"
  return "$_FORGE_RC"
}

# get_checks <id> — check results in the contract's vocabulary (JSON)
get_checks() {
  if [ $# -ne 1 ] || [ -z "${1:-}" ]; then
    echo "usage: get_checks <id>" >&2; return 64
  fi
  _forge_require_adapter _adapter_get_checks || return $?
  _forge_adapter - _adapter_get_checks "$1"
  return "$_FORGE_RC"
}

# get_reviews <id> — review verdicts in the contract's vocabulary (JSON)
get_reviews() {
  if [ $# -ne 1 ] || [ -z "${1:-}" ]; then
    echo "usage: get_reviews <id>" >&2; return 64
  fi
  _forge_require_adapter _adapter_get_reviews || return $?
  _forge_adapter - _adapter_get_reviews "$1"
  return "$_FORGE_RC"
}

# _forge_one_verdict <vocabulary> — the .verdict of an adapter's answer on
# stdin, or "unreadable". The answer must be exactly ONE JSON document whose
# verdict is one of the space-separated words given: an empty answer, two
# concatenated documents, or a word outside the vocabulary is not a verdict,
# and the landing gate refuses on "unreadable" rather than reading through it.
_forge_one_verdict() {
  local vocab="$1" v
  # shellcheck disable=SC2016  # jq source; $vocab is jq's
  v="$(jq -s -r --arg vocab "$vocab" '
        if length == 1 and (.[0] | type) == "object"
           and ((.[0].verdict // "") | type) == "string"
           and (.[0].verdict as $v | any($vocab | split(" ")[]; . == $v))
        then .[0].verdict else "unreadable" end' 2>/dev/null)" || v="unreadable"
  printf '%s\n' "${v:-unreadable}"
}

# The aggregate check verdict, from per-check verdicts in the contract's
# vocabulary (passing|failing|pending|skipped). It is the get_checks rule
# (docs/forge-port.md § get_checks) written ONCE for list_proposals, here at the
# port, so no adapter carries its own copy of it for this operation: an adapter
# only translates its platform's per-check states into the contract's.
# shellcheck disable=SC2016  # jq source; nothing in it is the shell's
_FORGE_CHECKS_VERDICT_JQ='def forge_checks_verdict:
  if   length == 0                        then "none"
  elif any(.[]; .verdict == "failing")    then "failing"
  elif any(.[]; .verdict == "pending")    then "pending"
  else "passing" end;'

# _forge_is_calendar_date <YYYY-MM-DD> — a day that exists: the shape, a month
# of 01-12, and a day no later than that month's last (leap years included).
# Arithmetic, not date(1): BSD and GNU date disagree on how to parse a date.
_forge_is_calendar_date() {
  local d="$1" y m day dim
  [[ "$d" =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2})$ ]] || return 1
  y=$((10#${BASH_REMATCH[1]})) m=$((10#${BASH_REMATCH[2]})) day=$((10#${BASH_REMATCH[3]}))
  [ "$m" -ge 1 ] && [ "$m" -le 12 ] && [ "$day" -ge 1 ] || return 1
  case "$m" in
    2) if [ $((y % 4)) -eq 0 ] && { [ $((y % 100)) -ne 0 ] || [ $((y % 400)) -eq 0 ]; }; then dim=29; else dim=28; fi ;;
    4|6|9|11) dim=30 ;;
    *) dim=31 ;;
  esac
  [ "$day" -le "$dim" ]
}

# list_proposals --state open|merged [--merged-since YYYY-MM-DD] [--limit N] [--no-checks]
#
# A READ. It lists proposals with each one's aggregate check verdict, and says
# whether the platform had more than --limit to give (truncated) — the port
# carries truncation, so no caller has to guess it from a count. In no-write
# mode it fails like every read: a list nobody asked the platform for is not
# fakeable either. --no-checks asks for the list without check results (a
# caller listing merged proposals rarely wants them, and on some platforms they
# are most of the cost of the read): every `checks` is then null.
#
# The verdict is ADVISORY — for showing, never for landing. A platform may cap
# the check results it returns per proposal in a list (GitHub's rollup does);
# land_proposal reads get_checks for the one proposal it lands, always.
#
# The adapter is called as _adapter_list_proposals <state> <since> <limit>
# <with-checks 1|0> and answers {"truncated":bool,"proposals":[{number,title,url,
# merged_at,updated_at,head_ref,is_cross_repository,check_runs:[{name,verdict}]}]}
# (check_runs null under --no-checks). The port validates that answer — ONE
# document, every documented invariant — and a malformed one is a failure, never
# a partial list; it replaces check_runs with the aggregate `checks` verdict.
list_proposals() {
  local state="" since="" limit="100" with_checks=1
  local u="usage: list_proposals --state open|merged [--merged-since YYYY-MM-DD] [--limit N] [--no-checks]"
  while [ $# -gt 0 ]; do
    case "$1" in
      --state) _forge_need_value --state $# || return 64; state="$2"; shift 2 ;;
      --state=*) state="${1#--state=}"; shift ;;
      --merged-since) _forge_need_value --merged-since $# || return 64; since="$2"; shift 2 ;;
      --merged-since=*) since="${1#--merged-since=}"; shift ;;
      --limit) _forge_need_value --limit $# || return 64; limit="$2"; shift 2 ;;
      --limit=*) limit="${1#--limit=}"; shift ;;
      --no-checks) with_checks=0; shift ;;
      *) echo "$u" >&2; return 64 ;;
    esac
  done
  case "$state" in
    open|merged) ;;
    "") echo "ERROR: list_proposals requires --state open|merged" >&2; echo "$u" >&2; return 64 ;;
    *)  echo "ERROR: unknown proposal state '$state' (expected open|merged)" >&2; return 64 ;;
  esac
  # Whole-string matches ([[ =~ ]] anchors against the entire value, newline
  # included): the date is interpolated into the platform's query. And a date
  # that does not exist (2026-02-31) is a usage error, not a query the platform
  # answers in its own way (or, compared as a string, silently).
  if [ -n "$since" ]; then
    if [ "$state" != "merged" ]; then
      echo "ERROR: --merged-since applies only to --state merged" >&2
      return 64
    fi
    if ! _forge_is_calendar_date "$since"; then
      echo "ERROR: --merged-since must be a calendar date YYYY-MM-DD" >&2
      return 64
    fi
  fi
  if ! [[ "$limit" =~ ^[1-9][0-9]{0,4}$ ]]; then
    echo "ERROR: --limit must be a positive integer (at most 99999)" >&2
    return 64
  fi
  _forge_require_adapter _adapter_list_proposals || return $?

  local out="" doc="" why=""
  _forge_adapter out _adapter_list_proposals "$state" "$since" "$limit" "$with_checks"
  [ "$_FORGE_RC" -eq 0 ] || return "$_FORGE_RC"
  # Slurped: an empty answer, or two documents one after the other, is not ONE
  # list, and is refused like any other malformed answer. The answer is either
  # {"ok": <the port's document>} or {"bad": <what is wrong, and with which
  # proposal>}, so the refusal can name the record and the field that failed.
  # DEFERRED: AB#812 — list-reparsed-several-times
  # shellcheck disable=SC2016  # jq source; $state, $limit and $wc are jq's
  if ! doc="$(jq -s -c --arg state "$state" --argjson limit "$limit" --argjson wc "$with_checks" "${_FORGE_CHECKS_VERDICT_JQ}"'
      def timestamp: type == "string"
        and test("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]+)?Z\\z");
      def problems:
        if type != "object" then ["not an object"] else
          [ (if (.number | type) == "number" and .number > 0 and (.number | floor) == .number
             then empty else "number" end),
            (if (.is_cross_repository | type) == "boolean" then empty else "is_cross_repository" end),
            (if .updated_at == null or (.updated_at | timestamp) then empty else "updated_at" end),
            (if $state == "merged"
             then (if (.merged_at | timestamp) then empty else "merged_at (a merged proposal needs a UTC timestamp)" end)
             else (if .merged_at == null then empty else "merged_at (null on an open proposal)" end) end),
            (if $wc == 1
             then (if (.check_runs | type) == "array"
                      and all(.check_runs[]; type == "object"
                            and (.verdict | IN("passing", "failing", "pending", "skipped")))
                   then empty else "check_runs" end)
             else (if .check_runs == null then empty else "check_runs (null under --no-checks)" end) end) ]
        end;
      if length != 1 then {bad: "the answer is \(length) documents, not one"} else .[0]
      | if type != "object" or (.truncated | type) != "boolean" or (.proposals | type) != "array"
        then {bad: "the answer is not one object with a boolean truncated and a proposals array"}
        elif (.proposals | length) > $limit
        then {bad: "the answer holds \(.proposals | length) proposals, more than --limit \($limit)"}
        else ([.proposals | to_entries[] | {key, value, p: (.value | problems)} | select(.p | length > 0)] | first) as $b
        | if $b != null
          then {bad: ("proposal "
                      + (if ($b.value | type) == "object" and ($b.value.number | type) == "number"
                         then "number \($b.value.number)" else "at index \($b.key)" end)
                      + " fails: " + ($b.p | join(", ")))}
          else {ok: {state: $state, truncated,
                     proposals: [.proposals[] | {number, title: ((.title // "") | tostring), url: ((.url // "") | tostring),
                                                 merged_at, updated_at, head_ref: ((.head_ref // "") | tostring),
                                                 is_cross_repository,
                                                 checks: (if $wc == 1 then (.check_runs | forge_checks_verdict) else null end)}]}}
          end
        end
      end' <<<"$out" 2>/dev/null)"; then
    why="the answer is not JSON"
  elif [ "$(jq -r 'has("ok")' <<<"$doc")" != "true" ]; then
    why="$(jq -r '.bad' <<<"$doc")"
  fi
  if [ -n "$why" ]; then
    echo "ERROR: adapter '${FORGE_PLATFORM}' answered list_proposals with a document that is not the contract's shape: ${why}" >&2
    echo "       (ONE object with a boolean 'truncated' and at most --limit proposals, each with an integer number," >&2
    echo "        a boolean is_cross_repository, merged_at a UTC timestamp on a merged proposal and null on an open one," >&2
    echo "        updated_at a UTC timestamp or null, and check_runs in the contract's verdict vocabulary — null under --no-checks)." >&2
    return 1
  fi
  jq '.ok' <<<"$doc"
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
      _forge_run v _forge_capability_answer "$k"
      rc=$_FORGE_RC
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
  _forge_adapter v _adapter_get_capability "$key"
  rc=$_FORGE_RC
  [ "$rc" -eq 0 ] || return "$rc"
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
  _forge_adapter v _adapter_get_auth_capability
  rc=$_FORGE_RC
  [ "$rc" -eq 0 ] || return "$rc"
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
  _forge_adapter out _adapter_get_required_authority
  rc=$_FORGE_RC
  [ "$rc" -eq 0 ] || return "$rc"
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
  _forge_require_hook _adapter_is_nowrite || return $?
  # DEFERRED: AB#814 — nowrite-predicate-errexit-off
  if _adapter_is_nowrite; then
    local nowrite_requested="land"
    [ "$enqueue" -eq 1 ] && nowrite_requested="enqueue"
    _forge_announce "no-write mode: capabilities were not resolved and nothing will be landed"
    _forge_adapter - _adapter_land_proposal "$id" "$strategy" "$enqueue"
    [ "$_FORGE_RC" -eq 0 ] || return "$_FORGE_RC"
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
  # The port's own reads, called as plain statements so the adapter calls
  # beneath them keep errexit (_forge_run).
  _forge_run prop_json get_proposal "$id"
  prc=$_FORGE_RC
  if [ "$prc" -ne 0 ]; then
    echo "ERROR: refusing to land proposal ${id}: the proposal could not be read." >&2
    echo "       Nothing about its state is known, so nothing about it is safe to assume." >&2
    return 3
  fi
  # ONE document naming one target: an empty answer or two concatenated ones
  # would otherwise read as no target, or as two branch names on two lines.
  target="$(jq -s -r 'if length == 1 and (.[0].target_branch | type) == "string" then .[0].target_branch else "" end' \
              <<<"$prop_json" 2>/dev/null || echo "")"
  if [ -z "$target" ]; then
    echo "ERROR: refusing to land proposal ${id}: its target branch could not be determined." >&2
    return 3
  fi

  _forge_require_hook _adapter_enforcement_for_branch || return $?
  local enforced="false"
  _forge_adapter enforced _adapter_enforcement_for_branch "$target"
  rc=$_FORGE_RC
  [ "$rc" -eq 0 ] || return "$rc"
  case "$enforced" in
    true|false) ;;
    *) echo "ERROR: adapter '${FORGE_PLATFORM}' answered '$enforced' for enforcement on '${target}' (expected true/false)" >&2
       return 1 ;;
  esac

  local check_verdict="unreadable" review_verdict="unreadable"
  local blocked_checks="" blocked_reviews=""
  local checks_json reviews_json crc=0 rrc=0
  _forge_run checks_json get_checks "$id"
  crc=$_FORGE_RC
  # Exactly one document with a verdict in the contract's vocabulary, else
  # "unreadable" (a refusal): an empty answer, or "passing" and "failing" on two
  # lines, used to match no case below and so blocked nothing.
  [ "$crc" -eq 0 ] && check_verdict="$(_forge_one_verdict "passing failing pending none" <<<"$checks_json")"
  _forge_run reviews_json get_reviews "$id"
  rrc=$_FORGE_RC
  [ "$rrc" -eq 0 ] && review_verdict="$(_forge_one_verdict "approved changes_requested pending none" <<<"$reviews_json")"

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

  _forge_run declared get_capability "$want"
  rc=$_FORGE_RC
  [ "$rc" -ne 0 ] && return "$rc"
  if [ "$declared" != "true" ]; then
    local alt_declared
    _forge_run alt_declared get_capability "strategy_${other}"
    rc=$_FORGE_RC
    [ "$rc" -ne 0 ] && return "$rc"
    if [ "$alt_declared" = "true" ]; then
      _forge_announce "'$strategy' is not a declared strategy here; using declared alternative '$other'"
      strategy="$other"
      substituted="true"
    else
      echo "ERROR: neither squash nor rebase is declared available on '${FORGE_PLATFORM}' for this repository." >&2
      echo "       Not attempting the merge; cannot proceed." >&2
      _forge_unsupported
      return 2
    fi
  fi

  local outcome="landed" requested_outcome="land"
  if [ "$enqueue" -eq 1 ]; then
    requested_outcome="enqueue"
    local queue
    _forge_run queue get_capability native_merge_queue
    rc=$_FORGE_RC
    [ "$rc" -ne 0 ] && return "$rc"
    if [ "$queue" = "true" ]; then
      outcome="enqueued"
    else
      _forge_announce "no native merge queue is declared here; landing directly with '$strategy' instead"
      enqueue=0
      substituted="true"
    fi
  fi

  _forge_adapter - _adapter_land_proposal "$id" "$strategy" "$enqueue"
  [ "$_FORGE_RC" -eq 0 ] || return "$_FORGE_RC"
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
