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
# Second residual, of the same kind: the gate EXECUTES the merged result, which
# means code from every change in the unit runs locally before anyone has
# merged it. That is inherent — a gate that does not run the code proves
# nothing — so it is bounded rather than denied, and the bound is stated
# exactly, because a scrub oversold as a sandbox is worse than no scrub:
#
#   WHAT THE SCRUB REMOVES: every exported variable that is not on the
#   allowlist below — API tokens, SSH_AUTH_SOCK, and anything else the drain
#   or the operator's shell happened to export.
#   WHAT CONTAINMENT ADDS (AB#552 / F5): the gate is EXECUTED under a throwaway
#   HOME (and the matching XDG/GNUPG vars), so file-backed credentials reached
#   through $HOME — gh's config/keyring, ~/.azure, ~/.ssh, ~/.claude/secrets.env
#   — are unreachable and `gh auth status` FAILS inside the gate. On macOS the
#   gate additionally runs under sandbox-exec (Apple-deprecated but functional;
#   throwaway-home is the floor, sandbox-exec the strengthened layer), which
#   DENIES read/write to the operator's real credential stores by ABSOLUTE path —
#   the primary creds AND the secondary file-backed stores (git credential.helper
#   =store PATs, npm/docker/kube/pypi/terraform, netrc, the keychain DB file); see
#   _queue_sandbox_profile. Where no mechanism is available (or
#   FORGE_QUEUE_CONTAINMENT=none) the queue FAILS CLOSED to serialized — a gate
#   then runs only its OWN change's code — and says so; it never silently runs a
#   batch uncontained. See change-flow.md § The integration queue.
#   WHAT IT STILL DOES NOT: containment bounds what the gate can READ; it is not
#   a full jail. sandbox-exec uses `(allow default)`, so only the enumerated
#   stores are denied — the rest of the filesystem, the network, the process
#   table and securityd/keychain-over-mach are not. Under throwaway-home ALONE
#   (no sandbox-exec, i.e. off macOS) only the $HOME-relative route is closed, and
#   that bypass is TRIVIAL AND UNIVERSAL, not a corner case: a gate needs no
#   hardcoded path — any passwd-DB home resolution (getpwuid/getent, ssh's own
#   lookup, python expanduser) returns the real home generically, and an absolute
#   read from there is not blocked. Off macOS, treat throwaway-home as "secrets
#   are not hidden from a gate that wants them" and queue accordingly.
#
# It is a scrub PLUS containment, still NOT a jail. Queue only changes you would
# be willing to run.
#
# Third residual, static rather than runtime: validate-config.sh's anti-bypass
# scan matches call-site SPELLINGS, so a landing constructed at runtime —
# `eval "land_proposal $id …"`, or a command assembled from fragments — is
# invisible to it. Documented rather than chased: a pattern that tried to catch
# arbitrary string construction would match prose and never be trusted.
#
# ---------------------------------------------------------------------------
# ELIGIBILITY
# ---------------------------------------------------------------------------
# `enqueue` refuses a change whose review verdict is `changes_requested`, and
# one whose reviews cannot be read — the same two refusals the port's landing
# gate makes, because the landing gate is the platform truth and a queue that
# accepted what the port will refuse would only defer the failure to the point
# where the unit has already been gated. The bar is therefore MIRRORED, not
# invented: `none`, `pending` and `approved` are accepted here exactly as
# land_proposal accepts them (docs/forge-port.md § The landing gate). The
# mandatory review in this process is the local 2e battery that runs before a
# change is proposed at all; inventing a stricter code-host bar here would
# refuse every change in a repository whose ruleset — like this one's —
# requires zero approving reviews.
#
# ---------------------------------------------------------------------------
# CONFIGURATION
# ---------------------------------------------------------------------------
# forge.env is parsed as data and accepts only the coordinate keys in
# load-config.sh, so none of these can be set there. That is deliberate: the
# gate command is *executed*, and executable configuration does not belong in
# a committed file the port treats as data.
#
# The mandatory gate is the exception, and it is NOT taken from the environment
# by default: it is declared by a committed, schema-validated ARTIFACT
# (scripts/queue-gate.json), protected in .claude/gate.json. Whoever changes the
# bar a merge is gated on makes a governed, work-item-scoped edit — not an
# unprompted choice by whoever exported a variable (AB#551 / security F2). The
# artifact is validated on load and the queue FAILS CLOSED when it is missing or
# malformed. FORGE_QUEUE_GATE still works, but only as a loud, recorded override.
#
#   FORGE_QUEUE_GATE          OPTIONAL override. When set, this command is used
#                             as the mandatory gate INSTEAD of the tracked
#                             artifact, an OVERRIDE that is announced loudly and
#                             recorded in every gate_runs[] entry
#                             (gate_source:"override:env"). When UNSET, the
#                             tracked artifact's `gate` is used — the default the
#                             drain relies on. The gate runs with cwd = the
#                             prospective merged tree; it is ANNOUNCED verbatim
#                             before it first runs and recorded with every gate
#                             result, whichever source it came from.
#   FORGE_QUEUE_GATE_FILE     OPTIONAL override of the artifact PATH (default:
#                             scripts/queue-gate.json beside this file). Pointing
#                             it at a different artifact is itself a loud, recorded
#                             override (gate_source:"override:file:<path>"); the
#                             file is still schema-validated and still fails closed.
#   FORGE_QUEUE_GATE_ENV      extra variable NAMES (space separated) to pass
#                             through the environment scrub to the gate. The
#                             gate otherwise sees only PATH, HOME, TMPDIR, the
#                             locale and FORGE_QUEUE_*.
#   FORGE_QUEUE_STATE         queue state file. Default: `.claude/` beside the
#                             COMMON git directory — i.e. the main checkout's
#                             <repo>/.claude/integration-queue.json, shared by
#                             every linked worktree of that repository. It must
#                             be common: N parallel runners in N worktrees are
#                             the case this queue exists for, and a per-worktree
#                             state file would give each of them a private queue
#                             that batches and locks against nobody.
#   FORGE_QUEUE_LOCK_TRIES    writer-lock attempts, 0.2s apart (default 3000 =
#                             ~10 minutes). The wait must outlast a realistic
#                             gate: the lock is held for the whole of one, and
#                             a second runner that gave up after ten seconds
#                             would fail every time the first one was working.
#   FORGE_QUEUE_BATCHING      auto (default) | off
#   FORGE_QUEUE_MAX_BATCH     max entries per harness batch (default 8)
#   FORGE_QUEUE_STRATEGY      squash (default) | rebase
#   FORGE_QUEUE_MERGE_BUILDER command building the prospective merged tree;
#                             default is the built-in git builder below.
#                             Announced when set.
#   FORGE_QUEUE_SOURCE_SHA    command printing the commit a source branch is
#                             gated at. REQUIRED when FORGE_QUEUE_MERGE_BUILDER
#                             is set (integrate exits 65 otherwise): every land
#                             is bound to the commit the gate built (AB#634),
#                             and only the override knows which that is.
#   FORGE_QUEUE_BASE_TIP      command printing the base branch's current tip;
#                             default is `git rev-parse` on the base ref, after
#                             a fetch. Announced when set.
#
# The gate is invoked with FORGE_QUEUE_UNIT (space-separated proposal ids),
# FORGE_QUEUE_BASE (target branch), FORGE_QUEUE_GATED_TIP (the base tip the
# result was built on), FORGE_QUEUE_TREE (the prospective merged tree, which is
# also the gate's cwd) and FORGE_QUEUE_REPO exported. FORGE_QUEUE_REPO is the
# TRUSTED worktree the queue was invoked from — a gate references its OWN scripts
# through it ("$FORGE_QUEUE_REPO/scripts/...") so the trusted copy runs even
# though cwd is the untrusted merged tree; a bare relative path would execute the
# tree's copy, which a change could rewrite to pass itself (AB#594 F1). The
# tracked artifact's default gate uses exactly this form.
#
# ---------------------------------------------------------------------------
# WHAT "THE BASE" IS RESOLVED TO, AND WHERE
# ---------------------------------------------------------------------------
# Once per gate execution, in the REAL repository and after `git fetch origin`,
# the base branch and every source branch are resolved to COMMIT IDS. Those ids
# — never the names — are what the builder is handed. Two reasons, both learned
# the hard way:
#
#   - a `git clone` remaps the source repository's local refs/heads/* onto the
#     clone's refs/remotes/origin/*, so a builder that re-resolved "main" in
#     the clone could merge onto a DIFFERENT commit than the one the staleness
#     check recorded, while both reported the same branch name;
#   - without the fetch, nothing the queue reads can ever move, so the
#     staleness check compares a local ref to itself and is dead code that
#     looks alive.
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

# The resolved mandatory gate and how it was chosen — see § Gate resolution.
_QUEUE_GATE_EFFECTIVE=""
_QUEUE_GATE_SOURCE=""
# The resolved gate-containment mechanism — see § Gate containment (AB#552).
_QUEUE_CONTAINMENT=""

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
# next to the other drain state. It is written atomically (mktemp in the
# DESTINATION directory + mv, so the rename is same-filesystem and therefore
# atomic) so a READER never needs the lock — which is what makes `status`
# answerable while `integrate` is mid-run, holding the lock and rewriting the
# file.
#
# It is anchored to the COMMON git directory, not to `--show-toplevel`: the
# toplevel of a linked worktree is the worktree, so anchoring there gave every
# parallel runner its own queue file and its own lock — N private queues that
# never batch against each other and never block each other, which is the exact
# failure this component exists to prevent, silently.

# _queue_common_dir — the git directory SHARED by every worktree of this
# repository, absolute. --path-format is git >= 2.31; the fallback covers older
# git (and bash 3.2, which is why it is plain string work).
_queue_common_dir() {
  local d
  if d="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" \
     && [ -n "$d" ] && [ "${d#/}" != "$d" ]; then
    printf '%s\n' "$d"
    return 0
  fi
  d="$(git rev-parse --git-common-dir 2>/dev/null)" || return 1
  [ -n "$d" ] || return 1
  case "$d" in
    /*) ;;
    *) d="$(cd "$d" 2>/dev/null && pwd)" || return 1 ;;
  esac
  printf '%s\n' "$d"
}

_queue_state_path() {
  if [ -n "${FORGE_QUEUE_STATE:-}" ]; then
    echo "$FORGE_QUEUE_STATE"
    return 0
  fi
  local common
  if common="$(_queue_common_dir)" && [ -n "$common" ]; then
    case "$common" in
      # The ordinary case: <main-checkout>/.git — put the state beside the
      # other drain state in the main checkout, where it is git-ignored and
      # every linked worktree resolves to the same path.
      */.git) echo "$(dirname "$common")/.claude/integration-queue.json" ;;
      # A bare or relocated git directory has no checkout to sit beside, so
      # the state lives inside it rather than in some guessed parent.
      *) echo "${common}/integration-queue.json" ;;
    esac
    return 0
  fi
  echo "./.claude/integration-queue.json"
}

# _queue_write_state <file> — replace the state file atomically. The temp file
# is created IN the destination directory so the rename cannot cross a
# filesystem boundary (mv across devices is copy-then-unlink: not atomic, and a
# reader can see a half-written queue).
_queue_write_state() {
  local f="$1" tmp
  tmp="$(mktemp "${f}.XXXXXX")" || return 1
  if cat >"$tmp"; then
    mv "$tmp" "$f"
    return 0
  fi
  rm -f "$tmp"
  return 1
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
  # A symlinked state file is refused outright. The queue writes this path, and
  # writing through a symlink writes wherever the symlink points — which is how
  # a world-writable temp directory turns "the queue keeps its own state" into
  # "the queue truncates a file someone else chose".
  if [ -L "$f" ]; then
    echo "ERROR: the integration queue state file is a symbolic link: $f" >&2
    echo "       Refusing to write through it. Remove the link, or point" >&2
    echo "       FORGE_QUEUE_STATE at a real file." >&2
    return 1
  fi
  if [ ! -f "$f" ]; then
    mkdir -p "$(dirname "$f")"
    # Seeded atomically, like every other write: `integrate` takes the lock
    # before this runs, but `status` and `outcomes` deliberately do not, so two
    # readers arriving at an empty queue must not be able to observe a
    # half-written seed.
    _queue_seed | _queue_write_state "$f" || return 1
  fi
  # `jq empty` SUCCEEDS on a 0-byte or whitespace-only file — it yields zero JSON
  # values and exits 0 — so an empty state file (one another process truncated, or
  # an operator created with `touch`) passed validation and then every _queue_jq
  # read returned nothing: the queue silently operated on absent state. Require the
  # file to parse to a JSON OBJECT, the shape every read assumes (AB#623; same
  # fail-closed lesson as the AB#551 empty gate-artifact fix). Two subtleties:
  #   - Compare the type STRING, not `jq -e 'type=="object"'`: with no input value
  #     `-e` still exits 0, so it would not reject an empty/whitespace file.
  #   - Also test jq's EXIT status, not only its stdout: for an object followed by
  #     trailing garbage ({}\nx) jq prints "object" and THEN errors, so discarding
  #     the exit would accept it (weaker than the old `jq empty`). Requiring exit 0
  #     rejects trailing garbage too.
  local _q_state_type
  if ! _q_state_type="$(jq -r 'type' "$f" 2>/dev/null)" || [ "$_q_state_type" != "object" ]; then
    echo "ERROR: integration queue state is not a JSON object (empty or malformed): $f" >&2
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
  tmp="$(mktemp "${f}.XXXXXX")" || return 1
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
#
# The holder writes WHO it is into <lock>/owner, because the only useful thing
# to say about a lock you cannot get is who has it: "held by another runner" is
# indistinguishable from "a crashed run left a directory behind", and an
# operator told the former about the latter waits forever.
#
# The wait budget is deliberately long (see FORGE_QUEUE_LOCK_TRIES): the lock
# is held across a whole gate execution, so a budget shorter than a realistic
# gate makes contention — the normal case this component is for — read as a
# hard failure.

_QUEUE_LOCK_DIR=""

# _queue_trap_cmd <signal> — the handler currently installed for <signal>, or
# empty. `trap -p` prints a re-inputtable `trap -- '<cmd>' SIG`, so it is
# re-parsed by the shell rather than unquoted by hand: a handler containing
# quotes would otherwise come back mangled.
_queue_trap_cmd() {
  local out
  out="$(trap -p "$1" 2>/dev/null)" || return 0
  [ -n "$out" ] || return 0
  ( eval "set -- $out" >/dev/null 2>&1 || exit 0; printf '%s' "${3:-}" )
}

# _queue_trap_add <command> — install <command> for EXIT/INT/TERM WITHOUT
# discarding a handler the caller already had. queue.sh can be sourced (the
# tests do it, and so would any harness reusing these functions), and a
# sourced library that overwrites its caller's EXIT trap silently disables
# whatever cleanup that caller was relying on.
_queue_trap_add() {
  local cmd="$1" sig existing
  for sig in EXIT INT TERM; do
    existing="$(_queue_trap_cmd "$sig")"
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

_queue_lock() {
  local f lock tries i owner
  f="$(_queue_state_path)"
  lock="${f}.lock"
  tries="${FORGE_QUEUE_LOCK_TRIES:-3000}"
  case "$tries" in
    ''|*[!0-9]*) echo "ERROR: FORGE_QUEUE_LOCK_TRIES must be a positive integer" >&2; return 1 ;;
  esac
  mkdir -p "$(dirname "$f")"
  i=0
  while ! mkdir "$lock" 2>/dev/null; do
    i=$((i + 1))
    if [ "$i" -ge "$tries" ]; then
      owner="$(cat "${lock}/owner" 2>/dev/null || true)"
      echo "ERROR: the integration queue is held by another runner: $lock" >&2
      echo "       Holder: ${owner:-unrecorded (the lock has no owner file)}" >&2
      echo "       Waited ${i} attempts (~$((i / 5))s). The lock is held for a whole gate" >&2
      echo "       execution, so raise FORGE_QUEUE_LOCK_TRIES if that gate is simply slow." >&2
      echo "       If that holder is not running, remove it: rm -rf '$lock'" >&2
      return 1
    fi
    sleep 0.2
  done
  printf 'pid=%s host=%s since=%s\n' "$$" "$(hostname 2>/dev/null || echo '?')" "$(_queue_now)" \
    >"${lock}/owner" 2>/dev/null || true
  # A fetch-failure flag belongs to THIS run, not to whatever the last one did.
  rm -f "$(_queue_stale_marker)" 2>/dev/null || true
  _QUEUE_LOCK_DIR="$lock"
  _queue_trap_add '_queue_unlock'
  return 0
}

_queue_unlock() {
  if [ -n "$_QUEUE_LOCK_DIR" ]; then
    rm -f "$(_queue_stale_marker)" 2>/dev/null || true
    rm -f "${_QUEUE_LOCK_DIR}/owner" 2>/dev/null || true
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
    ""|-*|*[!A-Za-z0-9._/-]*) return 1 ;;
  esac
  return 0
}

# _queue_valid_ref — the same door, for a branch name. Branch names reach `git
# rev-parse` and `git merge`, so `--upload-pack=…` and `..` are excluded along
# with everything outside the character set.
_queue_valid_ref() {
  # `+` is git-valid and the harness's own worktree tooling produces it
  # (EnterWorktree renames `fix/x` to `worktree-fix+x`), so it MUST be
  # acceptable or a drain stalls on a self-inflicted "unusable ref" (AB#598).
  # Everything genuinely unsafe stays rejected: a leading `-` (option
  # injection), `..` (ref traversal), and any character outside the set below
  # (spaces, `;`, `|`, `$`, backticks, …).
  case "$1" in
    ""|-*|*..*|*[!A-Za-z0-9._/+-]*) return 1 ;;
  esac
  return 0
}

# _queue_valid_strategy — squash|rebase, checked wherever it is USED and not
# only where it is accepted. The strategy is read back out of a state file that
# another process wrote and that an operator can edit; validating only at the
# door means validating the wrong copy.
_queue_valid_strategy() {
  case "$1" in
    squash|rebase) return 0 ;;
  esac
  return 1
}

# _queue_check_readback <kind> <value> — everything read back from the state
# file is re-validated before use, with the same predicates that guarded it on
# the way in.
_queue_check_readback() {
  local kind="$1" value="$2" ok=0
  case "$kind" in
    id)       _queue_valid_id "$value" || ok=1 ;;
    ref)      _queue_valid_ref "$value" || ok=1 ;;
    strategy) _queue_valid_strategy "$value" || ok=1 ;;
  esac
  if [ "$ok" -ne 0 ]; then
    echo "ERROR: the queue state holds an unusable ${kind}: '${value}'" >&2
    echo "       Refusing to act on it. Inspect $(_queue_state_path)." >&2
    return 1
  fi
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

  # CONTAINMENT gates BATCHING (AB#552 / F5). A batch runs every queued change's
  # code in ONE gate execution; with no way to contain that, it is uncontained
  # execution of code from changes the operator did not each vouch for. So when
  # no containment mechanism is in effect the queue FAILS CLOSED to serialized —
  # a gate then runs only its OWN change's code — rather than batching
  # uncontained. Resolved on demand here for the status/mode probes that reach
  # this without integrate's up-front _queue_resolve_gate; a bad declaration is a
  # configuration error, never a silent uncontained run.
  if [ -z "${_QUEUE_CONTAINMENT:-}" ]; then
    _QUEUE_CONTAINMENT="$(_queue_containment_mechanism)" || return 65
  fi
  if [ "${_QUEUE_CONTAINMENT}" = "none" ]; then
    echo "serialized|gate containment is NOT in effect (no mechanism on this host, or FORGE_QUEUE_CONTAINMENT=none); a batch would run every queued change's code with your real \$HOME reachable, so the queue runs serialized and each gate executes only its own change's code"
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

_queue_repo_root() {
  local repo
  repo="$(git rev-parse --show-toplevel 2>/dev/null || true)"
  [ -n "$repo" ] || return 1
  printf '%s\n' "$repo"
}

# _queue_fetch — bring the remote-tracking refs up to date before anything is
# resolved. Without it the queue only ever sees what was local when the
# worktree was last touched: "the base moved while we gated" could not be
# observed, and the staleness check would be structurally dead while looking
# perfectly alive. A repository with no `origin` (every git fixture in the
# tests, and a genuinely local repository) is not an error — there is simply
# nothing to fetch.
#
# A fetch that FAILS (offline, credential expired, remote down) is a different
# thing from one that had nothing to do, and it is RECORDED as well as
# announced: the run continues against refs that may already be behind, so the
# gate result is weaker than it looks, and an announcement that scrolled past
# is not a record. The failure rides into every gate-run object of that run as
# `base_tip_stale`, where a reader looking at the ledger afterwards can see it.
#
# The flag is a FILE, not a shell variable: _queue_fetch runs inside
# `tip="$(_queue_base_tip …)"`, i.e. in a command-substitution subshell, so a
# variable set there dies with it. Its lifetime is one locked run — cleared
# when the writer lock is taken, removed when it is released.
_queue_stale_marker() {
  printf '%s.fetch-stale\n' "$(_queue_state_path)"
}

_queue_fetch() {
  local repo
  repo="$(_queue_repo_root)" || return 0
  git -C "$repo" remote get-url origin >/dev/null 2>&1 || return 0
  if ! git -C "$repo" fetch --quiet origin >/dev/null 2>&1; then
    : >"$(_queue_stale_marker)" 2>/dev/null || true
    _queue_announce "WARNING: could not fetch 'origin' — base resolution is using refs that may already be stale"
    _queue_announce "this run's gate results are recorded with base_tip_stale: true"
  fi
  return 0
}

# _queue_resolve_commit <name> — resolve a branch name to a COMMIT ID in the
# REAL repository. Remote-tracking first: the base that matters is the one the
# code host will merge into, not whatever this checkout's local branch happens
# to point at.
_queue_resolve_commit() {
  local n="${1#origin/}" repo c
  repo="$(_queue_repo_root)" || return 1
  for c in "refs/remotes/origin/${n}" "refs/heads/${n}" "${n}"; do
    if git -C "$repo" rev-parse --verify --quiet "${c}^{commit}" 2>/dev/null; then
      return 0
    fi
  done
  return 1
}

# _queue_git_build <workdir> <base-commit> <source-commit>... — the default
# builder.
#
# Prints the path of a tree holding base + every source merged in. A throwaway
# `git clone --shared` rather than `git worktree add`, because a clone leaves no
# registry entry behind in the real repository: removing the directory is the
# whole cleanup, even when the run is killed mid-gate.
#
# EVERY ARGUMENT IS A COMMIT ID, resolved by the caller in the real repository.
# Nothing here resolves a NAME: `git clone` rewrites the source's local
# refs/heads/* into the clone's refs/remotes/origin/*, so "main" in this clone
# and "main" in the real repository are two different questions with two
# possible answers — and the one recorded as the gated tip was the other one.
# `--shared` points the clone's object store at the real repository's, so every
# commit that exists there is readable here whether or not a ref names it.
#
# Exit: 0 built, 3 the set does not combine (conflict), non-zero failure.
_queue_git_build() {
  local work="$1" base="$2"; shift 2
  local repo tree src
  repo="$(_queue_repo_root)" || {
    echo "ERROR: no git repository here — cannot build the prospective merged result" >&2
    return 1
  }
  for src in "$base" "$@"; do
    if ! git -C "$repo" rev-parse --verify --quiet "${src}^{commit}" >/dev/null 2>&1; then
      echo "ERROR: '${src}' is not a commit in ${repo} — the builder is given resolved" >&2
      echo "       commit ids, never branch names (see § WHAT \"THE BASE\" IS RESOLVED TO)." >&2
      return 1
    fi
  done
  tree="${work}/tree"
  if ! git clone --quiet --shared --no-tags "$repo" "$tree" >/dev/null 2>&1; then
    echo "ERROR: could not clone '$repo' to build the prospective merged result" >&2
    return 1
  fi
  git -C "$tree" config user.email "integration-queue@localhost"
  git -C "$tree" config user.name "integration queue"
  git -C "$tree" checkout --quiet --detach "$base" || return 1
  for src in "$@"; do
    if ! git -C "$tree" merge --no-ff --no-edit --quiet "$src" >/dev/null 2>&1; then
      git -C "$tree" merge --abort >/dev/null 2>&1 || true
      return 3
    fi
  done
  printf '%s\n' "$tree"
  return 0
}

# _queue_source_sha <branch> — the commit a source branch is gated at. The
# built-in builder resolves it in this repository. An OVERRIDDEN builder owns
# materialisation, so the queue cannot know what it built unless told:
# FORGE_QUEUE_SOURCE_SHA names a command printing the commit the override gates
# for <branch>. Without it the commit is unknown and nothing can be gated (and
# so nothing landed) — integrate refuses that configuration up front.
_queue_source_sha() {
  local src="$1" sha
  if [ -n "${FORGE_QUEUE_MERGE_BUILDER:-}" ]; then
    if [ -z "${FORGE_QUEUE_SOURCE_SHA:-}" ]; then
      echo "ERROR: FORGE_QUEUE_MERGE_BUILDER is set but FORGE_QUEUE_SOURCE_SHA is not, so the commit gated for '$src' is unknown" >&2
      return 1
    fi
    sha="$(bash -c "${FORGE_QUEUE_SOURCE_SHA} \"\$@\"" queue-source-sha "$src")" || return 1
  else
    sha="$(_queue_resolve_commit "$src")" || return 1
  fi
  case "$sha" in
    ""|*[!A-Za-z0-9._-]*) echo "ERROR: '$src' resolved to an unusable commit id '${sha}'" >&2; return 1 ;;
  esac
  printf '%s\n' "$sha"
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
# base from being treated as a pass against what will actually merge, so it
# FETCHES first: a value that cannot change cannot detect a change.
_queue_base_tip() {
  local base="$1" sha
  if [ -n "${FORGE_QUEUE_BASE_TIP:-}" ]; then
    bash -c "${FORGE_QUEUE_BASE_TIP} \"\$@\"" queue-base-tip "$base"
    return $?
  fi
  _queue_repo_root >/dev/null || {
    echo "ERROR: cannot resolve the tip of '$base' without a git repository" >&2
    return 1
  }
  _queue_fetch
  if ! sha="$(_queue_resolve_commit "$base")"; then
    echo "ERROR: no such branch: $base" >&2
    return 1
  fi
  printf '%s\n' "$sha"
}

# -----------------------------------------------------------------------------
# The mandatory gate
# -----------------------------------------------------------------------------

# -----------------------------------------------------------------------------
# Gate resolution — the mandatory gate is a TRACKED ARTIFACT, not an env var.
# -----------------------------------------------------------------------------
#
# The default mandatory gate is declared by a committed, schema-validated file
# (scripts/queue-gate.json), NOT by whatever FORGE_QUEUE_GATE happens to be
# exported to. That inversion is the whole point (AB#551 / F2): the bar a merge
# is gated on is a governed artifact under .claude/gate.json, so changing it is
# itself a work-item-scoped edit — not an unprompted choice made by whoever set
# an environment variable. FORGE_QUEUE_GATE still works, but only as a LOUD,
# RECORDED OVERRIDE.

# _queue_gate_artifact — the path of the tracked gate artifact. Resolved beside
# THIS file (scripts/forge/queue.sh -> scripts/queue-gate.json), so it is the
# artifact that ships with the queue, independent of the caller's cwd.
# FORGE_QUEUE_GATE_FILE overrides it — a test seam and operator escape hatch,
# treated as a loud override exactly like FORGE_QUEUE_GATE (§ CONFIGURATION).
_queue_gate_artifact() {
  if [ -n "${FORGE_QUEUE_GATE_FILE:-}" ]; then
    printf '%s\n' "$FORGE_QUEUE_GATE_FILE"
    return 0
  fi
  printf '%s\n' "${_QUEUE_DIR}/../queue-gate.json"
}

# _queue_resolve_gate — decide the mandatory gate and HOW it was chosen, failing
# CLOSED when the tracked artifact is missing or malformed. Idempotent: called
# once by integrate before the lock, and defensively by _queue_gate_set for the
# direct-call tests that exercise the gate without going through integrate.
#
# Precedence, each announced:
#   1. FORGE_QUEUE_GATE set  -> inline OVERRIDE (loud + recorded)
#   2. otherwise             -> the tracked artifact (the governed default bar)
#
# ANTI-RECURSION: the gate executes the project bar, which runs THIS queue's own
# tests, and a nested `integrate` that re-resolved the tracked default would run
# the whole bar again — the recursion AB#592 fixed for FORGE_QUEUE_GATE. So a run
# INSIDE a gate (FORGE_QUEUE_IN_GATE set) refuses to resolve the tracked default:
# a nested run must declare its own gate explicitly or fail closed, exactly as it
# did before a default existed.
_queue_resolve_gate() {
  _QUEUE_GATE_EFFECTIVE=""
  _QUEUE_GATE_SOURCE=""

  # Gate containment is decided ALONGSIDE the gate — both once, before the lock,
  # both announced (§ _queue_announce_gate). A malformed FORGE_QUEUE_CONTAINMENT
  # fails the whole resolution closed (a configuration error), never runs the
  # gate uncontained. Resolved before the branches below so it is set even when
  # the gate itself comes from an override.
  _QUEUE_CONTAINMENT="$(_queue_containment_mechanism)" || return 65

  if [ -n "${FORGE_QUEUE_GATE:-}" ]; then
    _QUEUE_GATE_EFFECTIVE="$FORGE_QUEUE_GATE"
    _QUEUE_GATE_SOURCE="override:env"
    return 0
  fi

  if [ -n "${FORGE_QUEUE_IN_GATE:-}" ]; then
    echo "ERROR: refusing to resolve the tracked mandatory gate from inside a running gate." >&2
    echo "       Re-resolving the default here would run the whole bar recursively" >&2
    echo "       (AB#592). A nested queue must declare FORGE_QUEUE_GATE explicitly," >&2
    echo "       or fail closed as this does." >&2
    return 65
  fi

  local file gate
  file="$(_queue_gate_artifact)"
  if [ ! -f "$file" ]; then
    echo "ERROR: the tracked mandatory gate artifact is missing: $file" >&2
    echo "       A queue with no gate is a merge bypass, so this fails closed rather" >&2
    echo "       than integrating unguarded. Restore scripts/queue-gate.json (it is" >&2
    echo "       protected in .claude/gate.json), or set FORGE_QUEUE_GATE to override." >&2
    return 65
  fi
  # `jq -e '<filter>' <file>` EXITS 0 on a 0-byte (and whitespace-only) file —
  # jq's "no input, no error, no output" behaviour, distinct from malformed JSON
  # (`{{{`), which jq -e rejects. Without this guard an EMPTY artifact would pass
  # the schema check below, `.gate` would resolve to "", and `bash -c ""` is a
  # no-op exit 0: a SILENT, unannounced, zero-verification merge on the governed
  # default path (truncated write, disk-full, an accidental `>` redirect, a bad
  # merge). Reject an empty file explicitly, before jq ever sees it.
  if [ ! -s "$file" ]; then
    echo "ERROR: the tracked mandatory gate artifact is empty: $file" >&2
    echo "       An empty artifact would resolve to a no-op gate (a merge bypass)," >&2
    echo "       so this fails closed. Restore scripts/queue-gate.json, or set" >&2
    echo "       FORGE_QUEUE_GATE to override." >&2
    return 65
  fi
  if ! jq -e '(.schema == "queue-gate/v1") and (.gate | type == "string") and (.gate | length > 0)' \
       "$file" >/dev/null 2>&1; then
    echo "ERROR: the tracked mandatory gate artifact is malformed: $file" >&2
    echo "       It must be JSON of the form" >&2
    echo '              {"schema":"queue-gate/v1","gate":"<command>"}.' >&2
    echo "       Failing closed rather than gating on an unvalidated or empty bar." >&2
    return 65
  fi
  gate="$(jq -r '.gate' "$file" 2>/dev/null || true)"
  # A shape-valid but whitespace-only gate ("   ") passes `.gate | length > 0`
  # yet `bash -c "   "` is a no-op exit 0 — the same silent bypass. Trim the
  # resolved gate and reject it when nothing but whitespace remains. This also
  # catches a whitespace-only FILE (whose `.gate` resolves to "" above).
  gate="${gate#"${gate%%[![:space:]]*}"}"
  gate="${gate%"${gate##*[![:space:]]}"}"
  if [ -z "$gate" ]; then
    echo "ERROR: the tracked mandatory gate artifact declares a blank gate: $file" >&2
    echo "       A blank gate would run as a no-op (bash -c \"\"), a merge bypass," >&2
    echo "       so this fails closed rather than gating on nothing." >&2
    return 65
  fi
  _QUEUE_GATE_EFFECTIVE="$gate"
  if [ -n "${FORGE_QUEUE_GATE_FILE:-}" ]; then
    _QUEUE_GATE_SOURCE="override:file:${file}"
  else
    _QUEUE_GATE_SOURCE="tracked"
  fi
  return 0
}

# _queue_announce_gate — say WHAT is about to be executed, once per run, before
# it runs.
#
# The gate is an arbitrary command out of the environment, and the queue's
# entire claim is "the mandatory gates ran". A run that names neither the
# command nor its overridden seams leaves a reader unable to tell a real bar
# from `true` — the announcement is cheap and the ambiguity is not.
_QUEUE_GATE_ANNOUNCED=0
_queue_announce_gate() {
  [ "$_QUEUE_GATE_ANNOUNCED" -eq 1 ] && return 0
  _QUEUE_GATE_ANNOUNCED=1
  # An override must be UNMISSABLE: the tracked artifact is the default a reader
  # is entitled to assume, so any deviation from it is shouted, not whispered.
  case "$_QUEUE_GATE_SOURCE" in
    override:env)
      _queue_announce "OVERRIDE: FORGE_QUEUE_GATE is set — the tracked mandatory gate ($(_queue_gate_artifact)) is being OVERRIDDEN by the environment" ;;
    override:file:*)
      _queue_announce "OVERRIDE: FORGE_QUEUE_GATE_FILE points at a non-default artifact (${_QUEUE_GATE_SOURCE#override:file:}) — the committed default gate is OVERRIDDEN" ;;
    *)
      _queue_announce "mandatory gate resolved from the tracked artifact ($(_queue_gate_artifact))" ;;
  esac
  _queue_announce "mandatory gate: ${_QUEUE_GATE_EFFECTIVE}"
  case "${_QUEUE_CONTAINMENT}" in
    sandbox-exec)
      _queue_announce "gate containment: sandbox-exec + throwaway HOME — the gate runs under /usr/bin/sandbox-exec with HOME on a fresh empty dir; ~/.claude, ~/.azure, ~/.ssh and gh credentials are unreachable, and denied by absolute path too" ;;
    throwaway-home)
      _queue_announce "gate containment: throwaway HOME — the gate runs with HOME on a fresh empty dir; ~/.claude, ~/.azure, ~/.ssh and gh credentials are unreachable through \$HOME (a hardcoded absolute path is NOT blocked — see change-flow.md)" ;;
    none)
      _queue_announce "gate containment: NONE — the gate runs with your real \$HOME reachable; the queue has FAILED CLOSED to serialized so a gate runs only its own change's code" ;;
  esac
  if [ -n "${FORGE_QUEUE_MERGE_BUILDER:-}" ]; then
    _queue_announce "the prospective merged result is built by an OVERRIDE, not the built-in git builder: ${FORGE_QUEUE_MERGE_BUILDER}"
  fi
  if [ -n "${FORGE_QUEUE_BASE_TIP:-}" ]; then
    _queue_announce "the base tip is resolved by an OVERRIDE, not by git: ${FORGE_QUEUE_BASE_TIP}"
  fi
  return 0
}

# _queue_gate_env — the environment the gate is allowed to see.
#
# The gate executes the merged result's own code, and that code has not been
# reviewed by anyone yet. It therefore starts from NOTHING (`env -i`) and gets
# back only what a build plausibly needs: PATH, HOME, TMPDIR, the locale, and
# the queue's own FORGE_QUEUE_* variables. Everything else in the caller's
# environment — the forge credential the drain was run with, board tokens,
# whatever the operator's shell exports — is simply absent.
#
# It does not, on its own, make the gate safe: the gate still runs as this user
# with a working PATH. CONTAINMENT (§ Gate containment, applied at exec time in
# _queue_gate_set) is what closes the file-backed-credential hole this scrub left
# open — it OVERRIDES the HOME kept on the allowlist below with a throwaway one.
# HOME stays on the allowlist so the gate always has *a* HOME; which HOME it is is
# the containment layer's decision, not this one's.
#
# FORGE_QUEUE_GATE_ENV is the deliberate escape hatch, and it is a list of
# NAMES: an operator whose gate needs a variable says which one, rather than
# handing over the whole environment by default.
_QUEUE_GATE_ENV=()
_queue_gate_env() {
  _QUEUE_GATE_ENV=()
  local n v
  for n in PATH HOME TMPDIR LANG LC_ALL; do
    eval "v=\"\${${n}+set}\""
    [ "$v" = "set" ] || continue
    eval "_QUEUE_GATE_ENV+=(\"${n}=\${${n}}\")"
  done
  # env -i without a PATH cannot find `bash`, let alone the gate's own tools.
  case " ${_QUEUE_GATE_ENV[*]} " in
    *" PATH="*) ;;
    *) _QUEUE_GATE_ENV+=("PATH=/usr/bin:/bin:/usr/sbin:/sbin") ;;
  esac
  for n in ${!FORGE_QUEUE_*}; do
    case "$n" in
      # The ledger's location is not the gate's business. The gate is code the
      # queue is JUDGING; handing it the path of the file that records the
      # verdict is handing the defendant the minutes of the trial.
      FORGE_QUEUE_STATE) continue ;;
      # The gate does not need its own definition, and must not be handed it.
      # The gate runs the project bar, which includes this queue's own tests;
      # were FORGE_QUEUE_GATE in the gate's environment, any test that invokes
      # `queue.sh integrate` would inherit the outer gate and re-run the whole
      # bar under it — the recursion observed live during AB#529's landing
      # (three nested full-bar invocations). Excluding it makes a nested
      # integrate fail closed on an undeclared gate instead of recursing.
      # FORGE_QUEUE_GATE_FILE is withheld for the same reason: it too selects a
      # gate, so a nested run must not inherit the artifact path and re-resolve
      # the default bar. FORGE_QUEUE_IN_GATE (set at exec time below) then makes
      # such a nested default resolution fail closed (AB#551 / AB#592).
      FORGE_QUEUE_GATE|FORGE_QUEUE_GATE_FILE) continue ;;
    esac
    eval "_QUEUE_GATE_ENV+=(\"${n}=\${${n}}\")"
  done
  for n in ${FORGE_QUEUE_GATE_ENV:-}; do
    case "$n" in
      ''|*[!A-Za-z0-9_]*|[0-9]*)
        echo "ERROR: FORGE_QUEUE_GATE_ENV holds something that is not a variable name: '${n}'" >&2
        return 1 ;;
      # The escape hatch must not undo the recursion exclusion above: naming
      # FORGE_QUEUE_GATE here would hand the gate its own definition again, and a
      # gate never has a legitimate need for it. Skip it, exactly as the
      # automatic loop above does — the gate never sees it by either path.
      # (FORGE_QUEUE_STATE is deliberately NOT reserved: a status-probe gate
      # genuinely needs the ledger path, which is the escape hatch's purpose.)
      FORGE_QUEUE_GATE|FORGE_QUEUE_GATE_FILE) continue ;;
    esac
    eval "v=\"\${${n}+set}\""
    [ "$v" = "set" ] || continue
    eval "_QUEUE_GATE_ENV+=(\"${n}=\${${n}}\")"
  done
  return 0
}

# -----------------------------------------------------------------------------
# Gate containment (AB#552 / security F5)
# -----------------------------------------------------------------------------
# The scrub removes EXPORTED credentials; it does nothing about FILE-BACKED ones,
# which the gate reaches through $HOME (gh's config/keyring, ~/.azure, ~/.ssh,
# ~/.claude/secrets.env). In a batch the gate runs EVERY queued change's code, so
# one change's gate could read another's — and the operator's — secrets. This is
# the containment the exec in _queue_gate_set applies:
#
#   throwaway-home   HOME (and the XDG/GNUPG vars that follow it) point at a fresh
#                    empty dir, so the credential dirs above and `gh auth status`
#                    are unreachable THROUGH $HOME. Portable: needs only mktemp.
#   sandbox-exec     macOS, ON TOP of throwaway-home: the gate runs under
#                    /usr/bin/sandbox-exec with a profile that also DENIES
#                    read/write to the operator's real credential directories by
#                    ABSOLUTE path, closing the residual that a hardcoded
#                    /Users/<you>/.ssh would otherwise leave open.
#   none             no mechanism is available, or one was declined by
#                    FORGE_QUEUE_CONTAINMENT=none. The queue FAILS CLOSED to
#                    serialized (_queue_resolve_mode) so the gate runs only its
#                    OWN change's code; it is never run BATCHED uncontained.
#
# FORGE_QUEUE_CONTAINMENT is the declaration/escape hatch, validated and treated
# as a loud, recorded choice (announced in _queue_announce_gate). It can only
# weaken TO a declared-and-warned floor (throwaway-home, or none -> serialized),
# never silently disable containment.

# _queue_containment_mechanism — the mechanism this run will use, on stdout.
# Honours FORGE_QUEUE_CONTAINMENT (validated: an unknown value fails closed), else
# auto-detects the strongest the host can actually deliver.
# _queue_sandbox_exec_usable — true only if sandbox-exec can ACTUALLY start a process
# here. `command -v` is NOT enough: a macOS sandbox_apply succeeds only when the new
# profile is byte-identical to the one already in force, so from INSIDE an existing
# sandbox — a gate already running under the queue's own (deny-bearing) profile whose
# bar runs the queue's OWN integration tests, or any pre-sandboxed CI/agent — a second
# sandbox-exec with a different profile cannot start ("Operation not permitted"). The
# queue's gate profile is deny-bearing and recomputed per level against a fresh
# throwaway HOME, so it never coincides with the outer one — meaning this trivial
# no-op probe reliably fails whenever the queue is nested. It is robust where an env
# hint is not: FORGE_QUEUE_IN_GATE is exported at gate-exec time, but the queue's own
# bats suite unsets it per-test, so a signal-based check would not fire in exactly the
# nested run that reproduces the bug (AB#624).
_queue_sandbox_exec_usable() {
  [ "$(uname -s 2>/dev/null || true)" = "Darwin" ] || return 1
  command -v sandbox-exec >/dev/null 2>&1 || return 1
  sandbox-exec -p '(version 1)(allow default)' /usr/bin/true >/dev/null 2>&1
}

_queue_containment_mechanism() {
  local _mech=""
  if [ -n "${FORGE_QUEUE_CONTAINMENT:-}" ]; then
    case "$FORGE_QUEUE_CONTAINMENT" in
      sandbox-exec|throwaway-home|none)
        _mech="$FORGE_QUEUE_CONTAINMENT" ;;
      *)
        echo "ERROR: FORGE_QUEUE_CONTAINMENT must be one of sandbox-exec, throwaway-home, none — got '${FORGE_QUEUE_CONTAINMENT}'" >&2
        return 1 ;;
    esac
  fi

  # Probe sandbox-exec usability at most ONCE, and only when it could matter — i.e.
  # the mechanism is unset (auto-detect) or is an explicit sandbox-exec. throwaway-home
  # and none never need the probe. `command -v` is not enough — see the NESTING/
  # CAPABILITY note on _queue_sandbox_exec_usable (AB#624): a nested sandbox-exec
  # cannot start, so honouring it would eject every change with "sandbox_apply:
  # Operation not permitted", which is what blocked all macOS integrations at default
  # containment once AB#552 shipped. An explicit sandbox-exec that cannot run is capped
  # to throwaway-home (the strongest deliverable) and the downgrade is ANNOUNCED; an
  # auto-detected fallback to throwaway-home is the ordinary path and is reported by
  # _queue_announce_gate. `none` is never AUTO-selected — only ever a declared choice.
  if [ -z "$_mech" ] || [ "$_mech" = "sandbox-exec" ]; then
    if _queue_sandbox_exec_usable; then
      [ -z "$_mech" ] && _mech="sandbox-exec"
    else
      if [ "$_mech" = "sandbox-exec" ]; then
        echo "  queue: gate containment capped at throwaway-home — sandbox-exec cannot run here (a nested sandbox-exec cannot start, or this process is already sandboxed) (AB#624)" >&2
      fi
      _mech="throwaway-home"
    fi
  fi

  printf '%s\n' "$_mech"
  return 0
}

# _queue_contain_home_seed <dir> — a throwaway HOME has no ~/.gitconfig, and git
# in the bar (the clean clone, and any commit a gate makes) refuses to run with
# no identity and can choke on a missing global config. Seed a BENIGN one — an
# identity and safe defaults, never a credential — so containment removes secrets
# without breaking the gate. Best-effort: the dir is a fresh mktemp, so writes
# succeed, but a failure here must not abort the gate.
_queue_contain_home_seed() {
  local home="$1"
  mkdir -p "$home/.config" "$home/.cache" "$home/.local/share" "$home/.local/state" 2>/dev/null || true
  {
    printf '[user]\n\tname = queue-gate\n\temail = queue-gate@localhost\n'
    printf '[init]\n\tdefaultBranch = main\n'
    printf '[safe]\n\tdirectory = *\n'
    printf '[advice]\n\tdetachedHead = false\n'
  } >"$home/.gitconfig" 2>/dev/null || true
  return 0
}

# _queue_sbpl_quote <string> — emit an SBPL double-quoted string literal with the
# backslash and double-quote escaped. A home path with a `"` in it would
# otherwise malform the profile (sandbox-exec then fails to a parse error, which
# is fail-to-error, not fail-open-to-under-scope — but escaping keeps it valid).
_queue_sbpl_quote() {
  local str="$1"
  str="${str//\\/\\\\}"
  str="${str//\"/\\\"}"
  printf '"%s"' "$str"
}

# _queue_realpath <path> — best-effort PHYSICAL path of $1 on stdout, empty if it
# does not exist. macOS resolves sandbox subpaths through symlinks, so a DENIED
# store that is itself a symlink (e.g. ~/.ssh -> /Volumes/secure/ssh) is matched
# by the symlink TARGET, not the link path (security review LOW C). Resolving
# each denied store and denying its target too closes that.
_queue_realpath() {
  local p="$1" d b t
  if [ -d "$p" ]; then
    (cd "$p" 2>/dev/null && pwd -P) || true
    return 0
  fi
  [ -e "$p" ] || [ -L "$p" ] || return 0
  d="$(cd "$(dirname "$p")" 2>/dev/null && pwd -P)" || return 0
  b="$(basename "$p")"
  if [ -L "$d/$b" ]; then
    t="$(readlink "$d/$b" 2>/dev/null || true)"
    case "$t" in
      /*) printf '%s\n' "$t" ;;
      ?*) printf '%s\n' "$d/$t" ;;
      *)  printf '%s\n' "$d/$b" ;;
    esac
  else
    printf '%s\n' "$d/$b"
  fi
}

# _queue_sandbox_profile — an SBPL profile (stdout): `(allow default)` then DENY
# read/write to the operator's file-backed credential stores. `(allow default)`
# is by design permissive — this is defence-in-depth over the throwaway HOME, not
# a jail — so the deny list is the whole of the containment sandbox-exec adds, and
# it has to be COMPLETE for the stores that (allow default) would otherwise leave
# reachable. It covers the primary creds (ssh/gh/aws/azure/gnupg/gcloud/claude)
# AND the secondary file-backed stores a gate could read without knowing any path
# — git's credential.helper=store (PLAINTEXT PATs), npm, docker, kube, pypi,
# terraform, netrc — plus the login keychain DB file (security review MEDIUM A).
#
# Denied under BOTH the invocation $HOME and the passwd-DB home (what
# getpwuid/getent return). They coincide in production, but a gate resolves the
# real home GENERICALLY (getpwuid, ssh's own resolution, python expanduser) — no
# hardcoding — so if the two ever differ, covering only $HOME would be dodged by
# resolving through the passwd DB. Every path is canonicalised (macOS matches
# sandbox subpaths through symlinks: /var -> /private/var), and each store's
# symlink TARGET is denied too (see _queue_realpath).
#
# securityd/keychain access over the mach bootstrap is NOT denied — that is
# out of scope for an (allow default) profile and stated as such in change-flow.md.
_queue_sandbox_profile() {
  local -a rels=(
    .ssh .claude .azure .aws .gnupg
    .config/gh .config/gcloud
    .git-credentials .config/git/credentials
    .npmrc .docker/config.json .kube/config .pypirc .terraform.d
    .netrc Library/Keychains
  )
  local -a homes=()
  local ch ph
  ch="$(cd "$HOME" 2>/dev/null && pwd -P)" || ch="$HOME"
  [ -n "$ch" ] && homes+=("$ch")
  ph="$(eval echo "~$(id -un 2>/dev/null || true)" 2>/dev/null || true)"
  if [ -n "$ph" ] && [ "${ph#\~}" = "$ph" ]; then
    ph="$(cd "$ph" 2>/dev/null && pwd -P)" || ph=""
    [ -n "$ph" ] && [ "$ph" != "$ch" ] && homes+=("$ph")
  fi
  # Never emit a bare `(deny file-read* file-write*)` with no filter — that would
  # deny ALL file access and break the gate. If no home resolved (HOME unset),
  # fall back to a harmless sentinel so the deny stays scoped.
  [ "${#homes[@]}" -eq 0 ] && homes+=("/nonexistent-home")

  printf '(version 1)\n'
  printf '(allow default)\n'
  printf '(deny file-read* file-write*\n'
  local home rel abs resolved
  for home in "${homes[@]}"; do
    for rel in "${rels[@]}"; do
      abs="$home/$rel"
      printf '  (subpath %s)\n' "$(_queue_sbpl_quote "$abs")"
      resolved="$(_queue_realpath "$abs")"
      if [ -n "$resolved" ] && [ "$resolved" != "$abs" ]; then
        printf '  (subpath %s)\n' "$(_queue_sbpl_quote "$resolved")"
      fi
    done
  done
  printf ')\n'
}

# _queue_gate_set <purpose> <base> <id>... — build the prospective merged result
# for exactly this set and execute the mandatory gates against it, ONCE.
#
# Exit: 0 passed, 1 failed, 3 the set does not combine.
# _queue_unit_usable <base> <id>... — every value this unit contributes to a
# git or jq invocation, re-checked against the predicate that guarded it at the
# door. Called before the unit is touched, and again inside _queue_gate_set
# (attribution re-enters there directly).
_queue_unit_usable() {
  local base="$1"; shift
  local id src
  _queue_check_readback ref "$base" || return 1
  for id in "$@"; do
    _queue_check_readback id "$id" || return 1
    src="$(_queue_field "$id" source_branch)"
    if [ -z "$src" ]; then
      echo "ERROR: queue entry '$id' has no source branch recorded" >&2
      return 1
    fi
    _queue_check_readback ref "$src" || return 1
  done
  return 0
}

_queue_gate_set() {
  local purpose="$1" base="$2"; shift 2
  local work tree tip rc=0 verdict ids
  local -a srcs=()
  local id src

  _queue_unit_usable "$base" "$@" || return 1
  # Ensure the gate is resolved. integrate resolves it once before the lock; the
  # direct-call tests reach here without that, so resolve on demand (idempotent).
  if [ -z "${_QUEUE_GATE_EFFECTIVE:-}" ]; then
    _queue_resolve_gate || return $?
  fi
  for id in "$@"; do
    srcs+=("$(_queue_field "$id" source_branch)")
  done
  ids="$*"

  # ONE resolution, here, in the real repository — see § WHAT "THE BASE" IS
  # RESOLVED TO. `tip` is what the staleness check compares and what the
  # builder is handed, so they cannot disagree about which commit was gated.
  tip="$(_queue_base_tip "$base")" || return 1
  # The COMMIT each source is gated at, resolved once, here. It goes to the
  # built-in builder, and it is recorded on the entry as `gated_sha`: what a land
  # is later bound to (AB#634 — never a later re-read of the proposal's head).
  local -a build_args=() src_shas=()
  local src_sha
  for src in "${srcs[@]}"; do
    if ! src_sha="$(_queue_source_sha "$src")"; then
      echo "ERROR: branch '$src' does not resolve to a commit, so what would be gated for it is unknown" >&2
      return 1
    fi
    src_shas+=("$src_sha")
  done
  if [ -n "${FORGE_QUEUE_MERGE_BUILDER:-}" ]; then
    # An override owns materialisation end to end, names included: resolving
    # against this repository on its behalf would assume its sources live here.
    build_args=("$base" "${srcs[@]}")
  else
    build_args=("$tip" "${src_shas[@]}")
  fi
  if [ "$purpose" = "unit" ]; then
    _queue_update '.entries = [.entries[] | .id as $i
                     | ($ids | index($i)) as $k
                     | if $k == null then . else .gated_sha = $shas[$k] end]' \
      --argjson ids "$(_queue_ids_json "$@")" \
      --argjson shas "$(_queue_ids_json "${src_shas[@]}")" || return 1
  fi

  work="$(mktemp -d)"
  rc=0
  tree="$(_queue_build "$work" "${build_args[@]}")" || rc=$?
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

  _queue_announce_gate
  _queue_announce "gating [${ids}] against the prospective merge of '${base}'@${tip} (${purpose})"
  _queue_gate_env || { rm -rf "$work"; return 1; }
  # The TRUSTED worktree the queue runs in — handed to the gate so it can run its
  # own scripts from the trusted copy rather than the merged tree it is judging
  # (AB#594 F1). Non-fatal if absent: an override gate that needs no scripts of
  # its own (the mock in the tests) does not use it.
  local gate_repo=""
  gate_repo="$(_queue_repo_root 2>/dev/null || true)"

  # CONTAINMENT (AB#552 / F5). The gate runs untrusted code — in a batch, EVERY
  # queued change's — so it is executed with HOME (and the XDG/GNUPG vars that
  # trail it) pointed at a fresh empty dir: the file-backed credentials reached
  # through $HOME are then unreachable and `gh auth status` fails. On macOS it
  # additionally runs under sandbox-exec, denying the operator's real credential
  # dirs by absolute path. `none` means the queue already failed closed to
  # serialized (§ Mode negotiation), so the gate runs only its own change's code,
  # uncontained but never batched. The containment env is placed AFTER the scrub
  # array so its HOME OVERRIDES the allowlisted real HOME (env keeps the LAST
  # value for a name); FORGE_QUEUE_REPO stays the trusted worktree and
  # FORGE_QUEUE_IN_GATE is untouched, so trusted-script referencing (AB#594 F1)
  # and the anti-recursion guard (AB#551/592) still hold.
  local chome=""
  local -a _contain_env=() _contain_cmd=()
  if [ "${_QUEUE_CONTAINMENT}" != "none" ]; then
    chome="$(mktemp -d)" || {
      echo "ERROR: could not create a throwaway HOME for gate containment" >&2
      rm -rf "$work"; return 1
    }
    _queue_contain_home_seed "$chome"
    _contain_env=(
      "HOME=$chome"
      "XDG_CONFIG_HOME=$chome/.config"
      "XDG_CACHE_HOME=$chome/.cache"
      "XDG_DATA_HOME=$chome/.local/share"
      "XDG_STATE_HOME=$chome/.local/state"
      "GNUPGHOME=$chome/.gnupg"
    )
  fi
  if [ "${_QUEUE_CONTAINMENT}" = "sandbox-exec" ]; then
    _contain_cmd=(/usr/bin/sandbox-exec -p "$(_queue_sandbox_profile)")
  fi
  rc=0
  # The gate's OWN output goes to stderr, never this function's stdout: the
  # only thing on stdout is the gated tip below, which the caller captures with
  # `gated_tip="$(_queue_gate_set …)"`. A real bar prints freely (progress, TAP,
  # "### BAR GREEN ###"); left on stdout it is captured into gated_tip, which
  # then never equals a fresh `_queue_base_tip` reading even when the base has
  # not moved — the staleness check fires on an UNCHANGED base and re-gates
  # forever. The mock gate writes only to a file, so this was invisible until a
  # real bar ran it (AB#529's landing; AB#593). Redirect the whole subshell.
  (
    cd "$tree" || exit 1
    env -i "${_QUEUE_GATE_ENV[@]}" \
      ${_contain_env[@]+"${_contain_env[@]}"} \
      FORGE_QUEUE_UNIT="$ids" \
      FORGE_QUEUE_BASE="$base" \
      FORGE_QUEUE_GATED_TIP="$tip" \
      FORGE_QUEUE_TREE="$tree" \
      FORGE_QUEUE_REPO="$gate_repo" \
      FORGE_QUEUE_IN_GATE=1 \
      ${_contain_cmd[@]+"${_contain_cmd[@]}"} \
      bash -c "${_QUEUE_GATE_EFFECTIVE}"
  ) >&2 || rc=$?
  rm -rf "$work"
  [ -n "$chome" ] && rm -rf "$chome"

  if [ "$rc" -eq 0 ]; then verdict="pass"; else verdict="fail"; fi
  _queue_record_gate "$purpose" "$ids" "$base" "$tip" "$verdict"
  if [ "$rc" -eq 0 ]; then
    # The GATED TIP goes back to the caller on stdout. The staleness check must
    # compare the base's tip now against the base this tree was actually built
    # on — not against a separate reading taken before the build, which can
    # already have been overtaken by the time the build resolved it.
    printf '%s\n' "$tip"
    return 0
  fi
  return 1
}

# _queue_record_gate — the ledger entry. It records the gate COMMAND, not just
# that "a gate" ran: without it the ledger's central claim is unfalsifiable
# after the fact, and a run gated by `true` is indistinguishable from a run
# gated by the project's bar. The two seams are recorded when — and only when —
# they were overridden, so their absence means the built-in was used.
#
# `base_tip_stale` says the fetch FAILED for this run, so the base tip above is
# whatever was already local and may be behind the code host. The result is
# weaker than it looks, and a warning that scrolled past in a terminal is not a
# record — the ledger has to be able to say so afterwards.
_queue_record_gate() {
  local purpose="$1" ids="$2" base="$3" tip="$4" verdict="$5" stale=false
  [ -f "$(_queue_stale_marker)" ] && stale=true
  local overridden=false
  case "${_QUEUE_GATE_SOURCE:-}" in override:*) overridden=true ;; esac
  _queue_update '.gate_runs += [
      {purpose:$p, unit:$u, base:$b, base_tip:$t, verdict:$v, gate:$g,
       gate_source:$gsrc, gate_overridden:$ov, containment:$c,
       base_tip_stale:$stale, at:$at}
      + (if $builder == "" then {} else {builder:$builder} end)
      + (if $tipsrc  == "" then {} else {tip_source:$tipsrc} end)
    ]' \
    --arg p "$purpose" --arg u "$ids" --arg b "$base" --arg t "$tip" \
    --arg v "$verdict" --arg at "$(_queue_now)" \
    --arg g "${_QUEUE_GATE_EFFECTIVE:-}" \
    --arg gsrc "${_QUEUE_GATE_SOURCE:-}" \
    --argjson ov "$overridden" \
    --arg c "${_QUEUE_CONTAINMENT:-}" \
    --argjson stale "$stale" \
    --arg builder "${FORGE_QUEUE_MERGE_BUILDER:-}" \
    --arg tipsrc "${FORGE_QUEUE_BASE_TIP:-}"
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
#
# _queue_eject <id> <reason> [<live-cause>] — ONE call shape for every
# ejection. A non-empty <live-cause> (AB#634; a key of _queue_live_text) says the
# change is, or may be, STILL HELD BY THE PLATFORM — in its merge queue, armed
# for it, already merged there, or behind a land whose result is unknown.
# Integration still did not deliver it, so the outcome is `rejected`; but
# "NOT delivered" would be a claim this queue cannot make about a change the
# platform holds. The record then carries `platform_live:true`, the reason gets
# the cause's own honest tail, and the announcement tells the drain to check the
# platform before writing anything back.
_queue_eject() {
  local id="$1" reason="$2" cause="${3:-}" wi
  wi="$(_queue_field "$id" work_item)"
  if [ -n "$cause" ]; then
    reason="${reason} — $(_queue_live_text "$cause")"
  fi
  _queue_update '
      .entries  = [.entries[] | select(.id != $id)]
    | .outcomes += [{id:$id, work_item:$wi, outcome:"rejected", reason:$r, at:$at}
                    + (if $cause == "" then {} else {platform_live:true} end)]' \
    --arg id "$id" --arg wi "$wi" --arg r "$reason" --arg at "$(_queue_now)" \
    --arg cause "$cause" || return 1
  _queue_announce "EJECTED ${id}${wi:+ (${wi})} — ${reason}"
  if [ -n "$cause" ]; then
    _queue_announce "${wi:-that change} was rejected by the queue but is (or may be) still live on the platform. Check the platform before writing anything back, and do not re-dispatch it."
  else
    _queue_announce "${wi:-that change} is NOT delivered: integration rejected it. Record the rejection and the reason against the work item."
  fi
  jq -n --arg id "$id" --arg wi "$wi" --arg r "$reason" --arg cause "$cause" \
    '{id:$id, work_item:$wi, outcome:"rejected", reason:$r}
     + (if $cause == "" then {} else {platform_live:true} end)'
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

  # >/dev/null: a passing gate prints the tip it gated on, and attribution is
  # called from integrate's own stdout path — that JSON result is the caller's
  # machine-readable answer and nothing else may land in it.
  rc=0
  _queue_gate_set attribution "$base" "${left[@]}" >/dev/null || rc=$?
  if [ "$rc" -ne 0 ]; then
    _queue_attribute "$base" "$rc" "${left[@]}"
    return 0
  fi
  rc=0
  _queue_gate_set attribution "$base" "${right[@]}" >/dev/null || rc=$?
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

# _queue_land_entry <id> <mode> <base> <gated-sha> — land one member of a gated
# unit.
#
# It RE-READS the proposal first. Everything the gate proved is a statement
# about a specific COMMIT going onto a specific BASE, and both are the code
# host's to change after the change was queued: a proposal retargeted from
# `main` to `release`, or pushed to, between gating and landing would be merged
# on the strength of a gate run against something else. None of these refusals
# is a crash, and none writes anything — the entry is ejected with the reason,
# like any other change the queue declines to merge.
#
# A refusal that belongs to the queue rather than to the port prints
# `refused|<live-cause>|<reason>` on stdout and returns 3; the caller ejects with
# both verbatim (an empty live-cause: the platform does not hold the change).
_queue_land_entry() {
  local id="$1" mode="$2" base="$3" gsha="$4" strategy out rc=0

  # No-write mode is resolved first, exactly as the port resolves it first in
  # land_proposal: a run with no platform identity cannot READ (a read is not
  # fakeable, so the port refuses it), and it will not WRITE either. There is
  # no retarget to protect against when nothing is going to merge, and turning
  # "we cannot re-read this" into an ejection would report a change as
  # REJECTED BY INTEGRATION because the operator had no credential.
  if ! _adapter_is_nowrite; then
    _queue_proposal_read "$id"
    if [ "$_QP_OK" -ne 1 ]; then
      printf 'refused||%s\n' "the proposal could not be re-read at landing time, so what it would merge into is unknown; nothing was written"
      return 3
    fi
    if [ "$_QP_STATE" = "merged" ]; then
      # Merged BEFORE this land: by definition not this queue's delivery, and
      # still a change that is on the platform — never "not delivered".
      printf 'refused|merged_elsewhere|%s\n' "it was already merged on the platform (at head ${_QP_HEAD:-unreported}) before this queue landed it; nothing was written"
      return 3
    fi
    if [ "$_QP_STATE" != "open" ]; then
      printf 'refused||%s\n' "it is '${_QP_STATE:-unknown}' on the platform, not open, since it was queued; nothing was written"
      return 3
    fi
    if [ "$_QP_TARGET" != "$base" ]; then
      printf 'refused||%s\n' "it was retargeted from '${base}' to '${_QP_TARGET:-unknown}' after it was gated, so the gate result is about a base it is no longer merging into; nothing was written"
      return 3
    fi
    if [ -z "$_QP_HEAD" ]; then
      # The platform does not report a head (an adapter whose get_proposal has
      # no head_sha): the land goes ahead as before, but nothing can bind its
      # result to the gated commit, so an interrupted land is never credited.
      _queue_announce "the platform reports no head commit for ${id}: it is landed, but the land cannot be checked against the gated commit ${gsha}, and an interruption could not be credited"
    elif [ "$_QP_HEAD" != "$gsha" ]; then
      printf 'refused||%s\n' "its head is now ${_QP_HEAD}, not the commit the gate ran (${gsha}), so the gate result is not about what would merge; nothing was written — offer it again to gate the new head"
      return 3
    fi
  fi

  strategy="$(_queue_field "$id" strategy)"
  [ -n "$strategy" ] || strategy="squash"
  _queue_check_readback strategy "$strategy" || return 1
  local -a args=("$id" --strategy "$strategy")
  if [ "$mode" = "native-batched" ]; then
    args+=(--enqueue)
  fi
  # DEFERRED: AB#714 — the land itself does not pin the head (no
  # --match-head-commit through the port), so a push between the head check
  # above and the platform's merge is not refused by the platform. The reconcile
  # never credits such a land (it binds to the gated commit), but the normal,
  # uninterrupted path still trusts the window.
  out="$(land_proposal "${args[@]}")" || rc=$?
  if [ "$rc" -ne 0 ]; then
    return "$rc"
  fi
  printf '%s\n' "$out"
  return 0
}

# -----------------------------------------------------------------------------
# Attribution: what this queue may credit to its OWN land (AB#634)
# -----------------------------------------------------------------------------
#
# A land that exits non-zero, or an integrate that dies mid-land, leaves the
# platform in a state the queue did not observe. This section decides — in ONE
# place — when the platform's answer may be recorded as THIS queue's delivery.
# An answer is credited only when it is bound to:
#   - THIS proposal: the port refuses an answer about another id;
#   - THIS base:     the answer's target branch is the gated base;
#   - THIS commit:   the answer's head is the commit the GATE BUILT (gated_sha,
#                    recorded by _queue_gate_set), never a later re-read;
#   - THIS land:     for a native-queue entry or armed auto-merge, its
#                    enqueuer / enabled_by is the identity read before the land
#                    (logins compared with a trailing "[bot]" stripped — see
#                    _queue_login_norm) and it is dated at or after the land's
#                    start, written to the state file BEFORE the platform call.
# `merged` is bound the same way (base + gated commit): a proposal that merged
# at another commit, onto another base, or after the port answered before any
# platform write, is NOT this queue's delivery and is ejected as live.
#
# Verdicts are "<verdict>|<live-cause>|<detail>" lines. <live-cause> is empty
# when the change is not held by the platform, else one of the keys of
# _queue_live_text — the honest, per-cause tail an ejection then carries.

_QQ_CLASS=""   # queued | unmergeable | armed | not_queued | unsupported | unreadable
_QQ_WHY=""     # for unreadable: what failed
_QQ_JSON=""    # the validated get_queue_entry answer, when there is one

# _queue_queue_read <id> — the ONE classifier of a get_queue_entry answer. Sets
# the _QQ_* globals in the CURRENT shell; never fails.
_queue_queue_read() {
  local id="$1" qrc=0 qs
  _QQ_CLASS=""; _QQ_WHY=""; _QQ_JSON=""
  _QQ_JSON="$(get_queue_entry "$id" 2>/dev/null)" || qrc=$?
  if [ "$qrc" -eq 2 ]; then _QQ_CLASS="unsupported"; _QQ_JSON=""; return 0; fi
  if [ "$qrc" -ne 0 ]; then _QQ_CLASS="unreadable"; _QQ_WHY="exit ${qrc}"; _QQ_JSON=""; return 0; fi
  qs="$(jq -r '.queue_state // ""' <<<"$_QQ_JSON" 2>/dev/null || echo "")"
  case "$qs" in
    queued|unmergeable|armed|not_queued) _QQ_CLASS="$qs" ;;
    *) _QQ_CLASS="unreadable"; _QQ_WHY="no queue_state"; _QQ_JSON="" ;;
  esac
  return 0
}

_QP_OK=0       # 1 when get_proposal answered
_QP_STATE=""   # draft | open | merged | closed
_QP_TARGET=""
_QP_HEAD=""    # empty when the platform reports no head commit

# _queue_proposal_read <id> — the ONE classifier of a get_proposal answer, used
# wherever the queue asks "is it open / merged / on which base / at which
# commit". Sets the _QP_* globals in the CURRENT shell; never fails.
_queue_proposal_read() {
  local pj rc=0 fields
  _QP_OK=0; _QP_STATE=""; _QP_TARGET=""; _QP_HEAD=""
  pj="$(get_proposal "$1" 2>/dev/null)" || rc=$?
  [ "$rc" -eq 0 ] || return 0
  fields="$(jq -r '[.state // "", .target_branch // "", .head_sha // ""] | join("\u001f")' <<<"$pj" 2>/dev/null)" || return 0
  IFS=$'\x1f' read -r _QP_STATE _QP_TARGET _QP_HEAD <<<"$fields"
  _QP_OK=1
  return 0
}

# _queue_live_text <cause> — the tail an ejection of a change the platform still
# holds carries. Per CAUSE, because "may still merge" is true of an
# unattributed queue entry and false of an UNMERGEABLE one.
_queue_live_text() {
  case "$1" in
    unattributed) echo "integration did not vouch for it and cannot attribute it to its own land; it REMAINS (or may remain) on the platform and may still merge there" ;;
    unmergeable)  echo "it is still held in the platform's merge queue, which reports it UNMERGEABLE; the platform, not this queue, decides whether it is removed or retried" ;;
    merged_elsewhere) echo "it IS merged on the platform, but not as this queue's gated land; integration did not vouch for what merged" ;;
    in_flight)    echo "the land request reached the platform and may still take effect there; check the platform before re-offering it" ;;
    unknown)      echo "whether the platform merged or queued it is unknown; check the platform before re-offering it" ;;
    *)            echo "it may still be held by the platform; check the platform before re-offering it" ;;
  esac
}

# _queue_login_norm <login> — GitHub reports one App/Actions identity two ways:
# Query.viewer.login is "github-actions[bot]", Actor.login on the entry it
# created is "github-actions". A trailing "[bot]" is therefore stripped on BOTH
# sides before logins are compared; nothing else is normalised.
_queue_login_norm() {
  local l="$1"
  printf '%s' "${l%\[bot\]}"
}

# _queue_ts_ge <a> <b> — is ISO-8601 UTC time <a> at or after <b>? False on any
# value that does not parse. No skew tolerance: a clock that disagrees with the
# platform's can only make this FAIL (an eject), never credit an older entry.
_queue_ts_ge() {
  jq -en --arg a "$1" --arg b "$2" \
    '($a | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) >= ($b | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601)' \
    >/dev/null 2>&1
}

# _queue_is_prewrite_exit <rc> — exits the port gives BEFORE any platform write.
_queue_is_prewrite_exit() {
  case "$1" in 2|3|64|65) return 0 ;; esac
  return 1
}

# _queue_merged_verdict <state> <target> <head> <base> <gated-sha> [<land-exit>]
# — the ONE rule for crediting `merged`. Prints "none" when the state is not
# merged; otherwise "merged||<detail>" only when the merge is the gated commit
# onto the gated base AND the land reached the platform, else an eject verdict
# with live-cause merged_elsewhere.
_queue_merged_verdict() {
  local state="$1" target="$2" head="$3" base="$4" gsha="$5" rc="${6:-}"
  if [ "$state" != "merged" ]; then echo "none"; return 0; fi
  if [ -n "$rc" ] && _queue_is_prewrite_exit "$rc"; then
    echo "eject|merged_elsewhere|the platform shows it merged, but this land never reached the platform (the port answered exit ${rc} before any platform write)"
  elif [ "$target" != "$base" ]; then
    echo "eject|merged_elsewhere|the platform shows it merged into '${target}', not the gated base '${base}'"
  elif [ -z "$head" ]; then
    echo "eject|merged_elsewhere|the platform shows it merged but reports no head commit, so what merged cannot be matched to the gated commit ${gsha}"
  elif [ "$head" != "$gsha" ]; then
    echo "eject|merged_elsewhere|the platform shows it merged at head ${head}, not the gated commit ${gsha}"
  else
    echo "merged||the platform shows the gated commit ${gsha} merged into '${base}'"
  fi
  return 0
}

# _queue_write_attempt <id> <route> <base> <gated-tip> <gated-sha> <identity> <pre-read>
#
# The LAND-ATTEMPT MARKER, written into the entry BEFORE the platform is asked
# to land or enqueue it, inside the writer lock integrate already holds. If the
# whole integrate process is then killed (AB#622 — not merely the land
# subshell), the next run finds it and settles the entry against the platform
# (_queue_reconcile_interrupted). <route> is `enqueue` (native-batched) or
# `land`; <gated-sha> is the commit the gate built; <identity> is the viewer of
# the pre-land get_queue_entry read (enqueue route only), empty when that read
# is unsupported (<pre-read> says which).
_queue_write_attempt() {
  _queue_update '.entries = [.entries[] | if .id == $id then
                   (del(.deferred)
                    | .land_attempt = {route:$r, base:$b, gated_tip:$t, head_sha:$h,
                                       identity:$who, pre_read:$pre, started_at:$at})
                 else . end]' \
    --arg id "$1" --arg r "$2" --arg b "$3" --arg t "$4" --arg h "$5" \
    --arg who "$6" --arg pre "$7" --arg at "$(_queue_now)"
}

# _queue_attempt_problem <marker-json> — prints WHY the marker is unusable, or
# nothing when it is usable. The marker came out of a FILE another process wrote
# and an operator can edit, so every field is re-validated, and so is the
# marker's internal consistency: the only shapes integrate ever writes are
#   route=land:    identity "" and pre_read ""            (no queue read)
#   route=enqueue: identity set and pre_read "not_queued" (attributable)
#               or identity "" and pre_read "unsupported" (never attributable)
# and every marker carries the gated commit (head_sha).
_queue_attempt_problem() {
  local m="$1" base problem
  base="$(jq -r '.base // ""' <<<"$m" 2>/dev/null || echo "")"
  if ! _queue_valid_ref "$base"; then
    echo "its base '${base}' is not a usable branch name"; return 0
  fi
  problem="$(jq -r '
    def s($k): (.[$k] // "") | if type == "string" then . else "<not a string>" end;
    if type != "object" then "it is not a JSON object"
    elif (s("route") | IN("land", "enqueue") | not) then "its route \(s("route") | tojson) is neither land nor enqueue"
    elif (s("started_at") | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$") | not) then "its start time \(s("started_at") | tojson) is unusable"
    elif (s("head_sha") | test("^[A-Za-z0-9._-]+$") | not) then "its gated commit \(s("head_sha") | tojson) is missing or unusable"
    elif (s("gated_tip") | test("^[A-Za-z0-9._/+-]*$") | not) then "its gated tip \(s("gated_tip") | tojson) is unusable"
    elif (s("identity") | test("^[A-Za-z0-9._@\\[\\]-]*$") | not) then "its identity \(s("identity") | tojson) is unusable"
    elif (s("pre_read") | IN("", "not_queued", "unsupported") | not) then "its pre-land read \(s("pre_read") | tojson) is not one integrate records"
    elif s("route") == "land" and (s("identity") != "" or s("pre_read") != "") then "it is a land-route marker carrying a queue identity or pre-land read"
    elif s("route") == "enqueue" and s("identity") != "" and s("pre_read") != "not_queued" then "it names an identity but its pre-land read was \(s("pre_read") | tojson), not not_queued"
    elif s("route") == "enqueue" and s("identity") == "" and s("pre_read") != "unsupported" then "it names no identity but its pre-land read was \(s("pre_read") | tojson), not unsupported"
    else "" end' <<<"$m" 2>/dev/null)" || problem="it does not parse"
  printf '%s' "$problem"
}

# _queue_bound_verdict <marker-json> — attribute the get_queue_entry answer in
# _QQ_* to the land the marker describes. Prints "<verdict>|<live-cause>|<detail>":
#   merged     — the gated commit merged onto the gated base
#   enqueued   — in the queue (or armed for it), bound to THIS land
#   not_queued — open, on the gated base, at the gated commit, not queued, no
#                auto-merge: the platform shows no trace of this land
#   refuse     — anything else; <detail> says which binding failed
_queue_bound_verdict() {
  local m="$1" base gsha who start pre
  IFS=$'\x1f' read -r base gsha who start pre <<<"$(jq -r \
    '[.base, .head_sha, (.identity // ""), .started_at, (.pre_read // "")] | join("\u001f")' <<<"$m")"

  case "$_QQ_CLASS" in
    unsupported)
      echo "refuse|unattributed|the platform declares no per-proposal merge-queue read (get_queue_entry unsupported), so the enqueue cannot be confirmed"
      return 0 ;;
    unreadable)
      echo "refuse|unknown|the merge-queue read failed (${_QQ_WHY}), so the enqueue cannot be confirmed"
      return 0 ;;
  esac

  local state target ahead by at holder="" mv
  IFS=$'\x1f' read -r state target ahead by at <<<"$(jq -r '
    [.state, .target_branch, .head_sha,
     (if .queue_state == "armed" then (.auto_merge.enabled_by // "") else (.entry.enqueuer // "") end),
     (if .queue_state == "armed" then (.auto_merge.enabled_at // "") else (.entry.enqueued_at // "") end)]
    | join("\u001f")' <<<"$_QQ_JSON")"
  case "$_QQ_CLASS" in queued|unmergeable|armed) holder="unattributed" ;; esac

  mv="$(_queue_merged_verdict "$state" "$target" "$ahead" "$base" "$gsha")"
  case "$mv" in
    merged*) echo "$mv"; return 0 ;;
    eject*)  echo "refuse|${mv#eject|}"; return 0 ;;
  esac
  if [ "$state" != "open" ]; then
    echo "refuse|${holder}|the platform shows it '${state}', not open in a merge queue"; return 0
  fi
  if [ "$target" != "$base" ]; then
    echo "refuse|${holder}|it now targets '${target}', not the gated base '${base}'"; return 0
  fi
  if [ "$ahead" != "$gsha" ]; then
    echo "refuse|${holder}|its head is ${ahead}, not the gated commit ${gsha}, so what the platform holds is not what the gate ran"; return 0
  fi
  case "$_QQ_CLASS" in
    not_queued)
      echo "not_queued||the platform reports it is not in the native merge queue and not armed for it (not_queued)"; return 0 ;;
    unmergeable)
      echo "refuse|unmergeable|the platform's merge queue holds it as UNMERGEABLE"; return 0 ;;
  esac
  if [ -z "$who" ]; then
    if [ "$pre" = "unsupported" ]; then
      echo "refuse|unattributed|the platform declared no per-proposal merge-queue read before the land (get_queue_entry unsupported), so the identity this land used is unknown and the entry cannot be attributed to it"
    else
      echo "refuse|unattributed|the identity this land used is unknown, so the entry cannot be attributed to it"
    fi
    return 0
  fi
  local what="in the platform's native merge queue"
  [ "$_QQ_CLASS" = "armed" ] && what="armed for the platform's native merge queue (auto-merge)"
  if [ "$(_queue_login_norm "$by")" != "$(_queue_login_norm "$who")" ]; then
    echo "refuse|unattributed|it is ${what}, but by '${by:-an unknown actor}', not by '${who}' — the identity this land used"
    return 0
  fi
  if [ -z "$at" ] || ! _queue_ts_ge "$at" "$start"; then
    echo "refuse|unattributed|it is ${what}, but dated '${at:-undated}', before this land began at ${start}"
    return 0
  fi
  if [ "$_QQ_CLASS" = "queued" ]; then
    echo "enqueued||handed to the platform's native merge queue after passing the mandatory gates — reconciled: the platform shows the gated commit ${gsha} in its merge queue, entered by '${by}' at ${at}, at or after this land began (${start})"
  else
    echo "enqueued||handed to the platform's native merge queue after passing the mandatory gates — reconciled: auto-merge armed, awaiting queue (the gated commit ${gsha}, armed by '${by}' at ${at}, at or after this land began at ${start})"
  fi
  return 0
}

# _queue_reconcile_attempt <id> <context> — what became of a land this queue
# started? <context> is the land's exit code (it returned non-zero in THIS run)
# or `killed` (a previous integrate died with the marker written). Prints
# "<verdict>|<live-cause>|<detail>", verdict ∈ merged | enqueued | requeue |
# eject.
#
#   requeue — ONLY for a killed run, and only when the platform shows no trace of
#             the land: route=land, the proposal is open on the gated base; or
#             route=enqueue, the bound read says not_queued (open, gated base,
#             gated commit, no entry, no auto-merge). The entry goes back through
#             the full gate. In THIS run the same answer ejects instead (live,
#             in_flight): the land request may still be in flight.
_queue_reconcile_attempt() {
  local id="$1" ctx="$2" m route base gsha mv
  m="$(_queue_jq -c --arg id "$id" '(.entries[] | select(.id == $id) | .land_attempt) // null')"
  if [ "$m" = "null" ] || [ -z "$m" ]; then
    echo "eject|unknown|no land-attempt record exists for it, so what the land did cannot be established"
    return 0
  fi
  IFS=$'\x1f' read -r route base gsha <<<"$(jq -r '[.route, .base, .head_sha] | join("\u001f")' <<<"$m")"

  # Exits 2, 3, 64 and 65 are answers the port gives BEFORE any platform write.
  # Nothing of this land can be on the platform; a merge there is someone else's.
  if [ "$ctx" != "killed" ] && _queue_is_prewrite_exit "$ctx"; then
    _queue_proposal_read "$id"
    mv="$(_queue_merged_verdict "$_QP_STATE" "$_QP_TARGET" "$_QP_HEAD" "$base" "$gsha" "$ctx")"
    case "$mv" in
      eject*) echo "$mv" ;;
      *) echo "eject||the port answered exit ${ctx} before any platform write, so there is no interrupted land to reconcile" ;;
    esac
    return 0
  fi

  if [ "$route" = "land" ]; then
    # A direct merge is all-or-nothing on the platform: merged, or not.
    _queue_proposal_read "$id"
    if [ "$_QP_OK" -ne 1 ]; then
      echo "eject|unknown|the proposal could not be re-read after the interrupted land"
      return 0
    fi
    mv="$(_queue_merged_verdict "$_QP_STATE" "$_QP_TARGET" "$_QP_HEAD" "$base" "$gsha")"
    case "$mv" in merged*|eject*) echo "$mv"; return 0 ;; esac
    if [ "$ctx" = "killed" ] && [ "$_QP_STATE" = "open" ] && [ "$_QP_TARGET" = "$base" ]; then
      echo "requeue||the platform shows it still open on '${base}', not merged, so the interrupted land never took effect"
    elif [ "$ctx" = "killed" ]; then
      echo "eject||after the interrupted land the platform shows it '${_QP_STATE}' onto '${_QP_TARGET}', not merged"
    else
      echo "eject|in_flight|the platform did not show the gated commit merged when re-read"
    fi
    return 0
  fi

  local verdict cause detail
  _queue_queue_read "$id"
  IFS='|' read -r verdict cause detail <<<"$(_queue_bound_verdict "$m")"
  case "$verdict" in
    merged|enqueued) echo "${verdict}|${cause}|${detail}" ;;
    not_queued)
      if [ "$ctx" = "killed" ]; then
        echo "requeue||${detail}, so the interrupted enqueue never took effect"
      else
        echo "eject|in_flight|${detail}"
      fi ;;
    *) echo "eject|${cause}|${detail}" ;;
  esac
  return 0
}

# _queue_reconcile_interrupted — before anything is gated, settle every entry a
# previous integrate left with a land-attempt marker (that run was killed after
# writing it). ALL markers are validated first; one unusable marker, or a run
# with no platform identity, stops the run with NOTHING settled. Then each entry
# is recorded merged/enqueued only on a bound answer, re-queued (marker dropped,
# full re-gate) only when the platform shows no trace of the land, ejected
# otherwise. A re-queued enqueue keeps its marker's identity and start as
# `.prior_attempt`, so a later pre-land read that finds THAT enqueue in the
# platform's queue recognises it as this queue's own (see integrate).
# Sets _QUEUE_RECON_LANDED / _QUEUE_RECON_EJECTED.
_QUEUE_RECON_LANDED=0
_QUEUE_RECON_EJECTED=0
_queue_reconcile_interrupted() {
  _QUEUE_RECON_LANDED=0
  _QUEUE_RECON_EJECTED=0
  local ids id m problem verdict cause detail base
  ids="$(_queue_jq -r '[.entries[] | select(.land_attempt != null) | .id] | join(" ")')"
  [ -n "$ids" ] || return 0
  if _adapter_is_nowrite; then
    echo "ERROR: entries [${ids}] carry a land-attempt marker from an integrate that was interrupted," >&2
    echo "       and with no platform identity the queue cannot ask the platform what became of them." >&2
    echo "       Nothing was changed. Restore identity and run integrate again." >&2
    return 1
  fi
  set -f
  # Validate EVERY marker before settling ANY entry.
  for id in $ids; do
    if ! _queue_valid_id "$id"; then
      set +f
      echo "ERROR: the queue state holds an unusable id '${id}' on a marked entry. Nothing was changed." >&2
      return 1
    fi
    m="$(_queue_jq -c --arg id "$id" '.entries[] | select(.id == $id) | .land_attempt')"
    problem="$(_queue_attempt_problem "$m")"
    if [ -n "$problem" ]; then
      set +f
      echo "ERROR: proposal ${id} carries a land-attempt marker the queue cannot use: ${problem}." >&2
      echo "       Nothing was changed. To recover:" >&2
      echo "         1. check proposal ${id} on the platform (merged? in its merge queue?);" >&2
      echo "         2. if it did NOT land, remove its .land_attempt from $(_queue_state_path) to have it re-gated," >&2
      echo "            or remove the whole entry if it landed or should not be integrated;" >&2
      echo "         3. run integrate again." >&2
      return 1
    fi
  done
  for id in $ids; do
    m="$(_queue_jq -c --arg id "$id" '.entries[] | select(.id == $id) | .land_attempt')"
    base="$(jq -r '.base' <<<"$m")"
    IFS='|' read -r verdict cause detail <<<"$(_queue_reconcile_attempt "$id" killed)"
    case "$verdict" in
      merged)
        _queue_announce "${id} carries a land-attempt marker from an interrupted integrate, and ${detail} — recording merged (AB#622/AB#634)"
        _queue_finish "$id" "merged" "landed on '${base}' — reconciled after an interrupted integrate: ${detail}"
        _QUEUE_RECON_LANDED=$((_QUEUE_RECON_LANDED + 1)) ;;
      enqueued)
        _queue_announce "${id} carries a land-attempt marker from an interrupted integrate, and the platform shows THIS land's enqueue — recording enqueued (AB#634)"
        _queue_finish "$id" "enqueued" "${detail} [after an interrupted integrate]"
        _QUEUE_RECON_LANDED=$((_QUEUE_RECON_LANDED + 1)) ;;
      requeue)
        _queue_announce "${id}: ${detail} — its earlier gate result is discarded and it is gated again"
        _queue_update '.entries = [.entries[] | if .id == $id then
                         ((if .land_attempt.route == "enqueue" and (.land_attempt.identity // "") != "" then
                             .prior_attempt = {identity: .land_attempt.identity,
                                               started_at: .land_attempt.started_at}
                           else . end)
                          | del(.land_attempt) | .state = "queued")
                       else . end]' --arg id "$id" || { set +f; return 1; }
        ;;
      *)
        _queue_eject "$id" "after an interrupted integrate it could not be reconciled: ${detail}" "$cause" >/dev/null
        _QUEUE_RECON_EJECTED=$((_QUEUE_RECON_EJECTED + 1)) ;;
    esac
  done
  set +f
  return 0
}

# -----------------------------------------------------------------------------
# Unit selection
# -----------------------------------------------------------------------------

_QUEUE_UNIT_IDS=""
_QUEUE_UNIT_BASE=""

# _queue_next_unit <mode> <max> — the next unit to integrate, in queue order.
#
# Serialized takes one. A batching mode takes up to <max> entries from the head
# of the queue that share the HEAD ENTRY'S TARGET BRANCH AND ARE CONSECUTIVE —
# the run STOPS at the first entry targeting anything else.
#
# Consecutive is load-bearing, not a detail. Selecting every matching entry
# wherever it sits would reorder the queue: [A→main, B→release, C→main] would
# integrate A and C as one unit while B, which was offered first, waited behind
# them. The next round makes B the head and integrates it, so nothing starves;
# what is preserved is that the queue is a QUEUE, and that the order in which
# changes were offered is the order in which they are taken.
_queue_next_unit() {
  local mode="$1" max="$2"
  [ "$mode" = "serialized" ] && max=1
  _QUEUE_UNIT_BASE="$(_queue_jq -r '.entries[0].target_branch // ""')"
  [ -n "$_QUEUE_UNIT_BASE" ] || { _QUEUE_UNIT_IDS=""; return 1; }
  _QUEUE_UNIT_IDS="$(_queue_jq -r --arg b "$_QUEUE_UNIT_BASE" --argjson max "$max" \
    '.entries as $e
     | [$e[].target_branch] as $t
     | (([range(0; ($e | length)) | select($t[.] != $b)] | first) // ($e | length)) as $stop
     | [$e[0:$stop][].id] | .[0:$max] | join(" ")')"
  [ -n "$_QUEUE_UNIT_IDS" ] || return 1
  return 0
}

# -----------------------------------------------------------------------------
# Public operations
# -----------------------------------------------------------------------------

# enqueue <proposal-id> [--work-item <id>] [--strategy squash|rebase]
#
# ELIGIBILITY IS CHECKED HERE, against the same bar the port's landing gate
# applies (§ ELIGIBILITY): a reviewer's veto, and a review that cannot be read,
# are refused with the reason. Accepting what land_proposal will refuse would
# not be permissive, it would be dishonest — the change would be queued, gated
# as part of a unit, and then rejected at the last step having consumed a gate
# execution and delayed everyone behind it.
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
  if ! _queue_valid_strategy "$strategy"; then
    echo "ERROR: unknown merge strategy '$strategy' (expected squash|rebase)" >&2
    return 64
  fi

  # The lock comes FIRST: _queue_init may create the state file, and a seed
  # write racing an enqueue would discard it.
  _queue_lock || return 1
  _queue_init || { _queue_unlock; return 1; }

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
      # MIRRORS the port's landing gate, deliberately — see § ELIGIBILITY.
      # `none` and `pending` are accepted here for the same reason
      # land_proposal accepts them: a repository whose ruleset requires zero
      # approving reviews reports `none` for every change, and a queue that
      # refused those would refuse everything while claiming to enforce a
      # review nobody configured. The two verdicts the port refuses, this
      # refuses.
      case "$verdict" in
        approved|none|pending) ;;
        changes_requested) refusal="a reviewer requested changes" ;;
        unreadable) refusal="its review verdict could not be read, and an unreadable review is not an approval" ;;
        *) refusal="its review verdict '${verdict}' is not one this queue understands, and an unrecognised verdict is not an approval" ;;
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
      entries: [.entries | to_entries[] | {position: (.key + 1)}
                + (.value | {id, work_item, target_branch, state}
                            + (if .deferred then {deferred} else {} end))],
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

  _queue_resolve_gate || return $?
  # A land is bound to the commit the gate built (AB#634). An overridden
  # builder that cannot say which commit that is would make every land unbound,
  # so the configuration is refused before anything runs.
  if [ -n "${FORGE_QUEUE_MERGE_BUILDER:-}" ] && [ -z "${FORGE_QUEUE_SOURCE_SHA:-}" ]; then
    echo "ERROR: FORGE_QUEUE_MERGE_BUILDER is set but FORGE_QUEUE_SOURCE_SHA is not." >&2
    echo "       An overridden builder must also say which commit it gates for each source" >&2
    echo "       branch, or no land could be bound to what was gated. Set both, or neither." >&2
    return 65
  fi
  _queue_lock || return 1
  _queue_init || { _queue_unlock; return 1; }

  local mode rc=0 ejected=0 landed=0 dry_run=0 rounds=0 max_rounds="${FORGE_QUEUE_MAX_ROUNDS:-200}"
  local halted=""

  # No-write is resolved and ANNOUNCED before anything runs, for the same
  # reason the port resolves it first: a run that gates honestly and lands
  # nothing must not look like a run that landed everything.
  _forge_require_adapter _adapter_is_nowrite || { _queue_unlock; return $?; }
  if _adapter_is_nowrite; then
    _queue_announce "the forge adapter is in no-write mode — the mandatory gates will run, and NOTHING will be landed"
  fi

  mode="$(_queue_set_mode)" || { _queue_unlock; return 1; }

  # Entries a KILLED previous run left mid-land are settled against the
  # platform before anything is gated (AB#622/AB#634).
  _queue_reconcile_interrupted || { _queue_unlock; return 1; }
  landed=$((landed + _QUEUE_RECON_LANDED))
  ejected=$((ejected + _QUEUE_RECON_EJECTED))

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
    # Word-split on purpose, GLOB-split never: `set -f` around it so an id that
    # somehow contained a `*` could not expand against the working directory.
    set -f
    for u in $_QUEUE_UNIT_IDS; do unit+=("$u"); done
    set +f

    # Everything about this unit came out of a FILE that another process wrote
    # and an operator can edit, so it is re-validated before any of it reaches
    # git. A bad value stops the run: ejecting the entry instead would record
    # "integration rejected your change" for what is actually a corrupt queue.
    if ! _queue_unit_usable "$base" "${unit[@]}"; then
      _queue_mark queued "${unit[@]}"
      _queue_unlock
      return 1
    fi

    _queue_mark integrating "${unit[@]}"

    # The gated tip comes OUT of the gate run. Taking a separate reading before
    # it and comparing against that compared the wrong operand: the base can
    # move between that reading and the one the build resolves, and then the
    # check is about a tip nothing was ever gated on — reporting a stale base
    # for a unit that was gated on the current one, and re-gating for nothing.
    rc=0
    local gated_tip=""
    gated_tip="$(_queue_gate_set unit "$base" "${unit[@]}")" || rc=$?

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
    if [ "$tip_after" != "$gated_tip" ]; then
      _queue_announce "'${base}' advanced from ${gated_tip} to ${tip_after} while [${_QUEUE_UNIT_IDS}] was gating"
      _queue_announce "that result was against a stale base and is NOT sufficient to merge — re-gating against the new base"
      _queue_mark queued "${unit[@]}"
      continue
    fi

    # The unit passed against what will actually merge. Land its members in
    # queue order — one gate execution, N merges, which is what batching buys.
    local failed=0 id out route pre_class pre_ident gsha verdict cause detail prior synth what
    for id in "${unit[@]}"; do
      rc=0
      route="land"
      [ "$mode" = "native-batched" ] && route="enqueue"
      pre_class=""; pre_ident=""
      # The commit the gate BUILT for this entry (recorded by _queue_gate_set).
      # Everything below binds to it — never to a later re-read of the head.
      gsha="$(_queue_field "$id" gated_sha)"
      if [ -z "$gsha" ]; then
        _queue_eject "$id" "the commit the gate built for it was not recorded, so no land could be bound to what was gated; nothing was written" >/dev/null
        ejected=$((ejected + 1)); failed=1; break
      fi
      # Native-queue standing BEFORE the land (AB#634), from the same single
      # read the reconcile uses. It supplies the identity a later answer must
      # name, and it refuses a proposal the platform already holds.
      if [ "$route" = "enqueue" ] && ! _adapter_is_nowrite; then
        _queue_queue_read "$id"
        pre_class="$_QQ_CLASS"
        case "$pre_class" in
          unreadable)
            # An interruption of this land could never be attributed, so it is
            # NOT landed this run: it stays queued, the reason is recorded on the
            # entry (status shows it), and the run stops to be retried.
            _queue_update '.entries = [.entries[] | if .id == $id then .deferred = {reason:$r, at:$at} else . end]' \
              --arg id "$id" --arg at "$(_queue_now)" \
              --arg r "the platform's merge-queue read failed before the land (${_QQ_WHY}); not landed this run" || true
            halted="the platform's merge-queue read for proposal ${id} failed before its land (${_QQ_WHY}); it was not landed and stays queued — run integrate again"
            _queue_mark queued "${unit[@]}"
            break 2 ;;
          unsupported)
            _queue_announce "the platform declares no per-proposal merge-queue read: ${id} is enqueued, but if this land is interrupted it cannot be attributed and will be ejected" ;;
          not_queued)
            pre_ident="$(jq -r '.viewer' <<<"$_QQ_JSON")" ;;
          queued|unmergeable|armed)
            # Is this the queue's OWN earlier enqueue, from a killed run whose
            # entry was re-queued after a not_queued read? Only if it binds to
            # that attempt's identity and start, and to the commit gated now.
            prior="$(_queue_jq -c --arg id "$id" '(.entries[] | select(.id == $id) | .prior_attempt) // null')"
            if [ "$prior" != "null" ] && [ -n "$prior" ]; then
              synth="$(jq -c --arg b "$base" --arg h "$gsha" \
                '{route:"enqueue", base:$b, head_sha:$h, identity:.identity, started_at:.started_at, pre_read:"not_queued"}' <<<"$prior")"
              IFS='|' read -r verdict cause detail <<<"$(_queue_bound_verdict "$synth")"
              if [ "$verdict" = "enqueued" ]; then
                _queue_announce "${id} is already in the platform's queue from THIS queue's earlier, interrupted land — recording enqueued"
                _queue_finish "$id" "enqueued" "${detail} [entered by this queue's earlier, interrupted land]"
                landed=$((landed + 1)); continue
              fi
              _queue_eject "$id" "it was already held by the platform before this land, and it could not be matched to this queue's earlier interrupted land: ${detail}; it was neither landed nor enqueued again" "$cause" >/dev/null
              ejected=$((ejected + 1)); failed=1; break
            fi
            case "$pre_class" in
              queued)      what="in the platform's native merge queue"; cause="unattributed" ;;
              armed)       what="armed for the platform's native merge queue (auto-merge enabled)"; cause="unattributed" ;;
              unmergeable) what="in the platform's native merge queue, as UNMERGEABLE"; cause="unmergeable" ;;
            esac
            _queue_eject "$id" "it was already ${what} before this land; it was neither landed nor enqueued again" "$cause" >/dev/null
            ejected=$((ejected + 1)); failed=1; break ;;
        esac
      fi
      # The land-attempt marker goes into the state file BEFORE the platform is
      # asked to do anything, so a run killed mid-land leaves a record the next
      # run reconciles (_queue_reconcile_interrupted). A no-write run writes
      # nothing to the platform and so records no attempt.
      if ! _adapter_is_nowrite; then
        _queue_write_attempt "$id" "$route" "$base" "$gated_tip" "$gsha" "$pre_ident" "$pre_class" \
          || { _queue_unlock; return 1; }
      fi
      out="$(_queue_land_entry "$id" "$mode" "$base" "$gsha")" || rc=$?
      if [ "$rc" -ne 0 ]; then
        # A refusal the QUEUE made before any write (the proposal changed under
        # it) carries its own reason and live-cause — eject with them.
        case "$out" in
          refused\|*)
            IFS='|' read -r _ cause detail <<<"$out"
            _queue_eject "$id" "$detail" "$cause" >/dev/null
            ejected=$((ejected + 1)); failed=1; break ;;
        esac
        # Otherwise the port declined, or the land was INTERRUPTED — a killed or
        # timed-out land can complete on the platform yet exit non-zero
        # (AB#622). Reconcile before ejecting, through the bound rules: merged
        # is credited only as the gated commit onto the gated base after a land
        # that reached the platform (AB#625, bound here — closes AB#715); an
        # enqueue only through the attributed in-queue read (AB#634).
        IFS='|' read -r verdict cause detail <<<"$(_queue_reconcile_attempt "$id" "$rc")"
        case "$verdict" in
          merged)
            _queue_announce "land of ${id} exited ${rc}, but ${detail} — recording merged, not rejected (AB#625)"
            _queue_finish "$id" "merged" "landed on '${base}' — reconciled: the land exited ${rc} but ${detail}"
            landed=$((landed + 1)); continue ;;
          enqueued)
            _queue_announce "enqueue of ${id} exited ${rc}, but the platform shows THIS land's enqueue — recording enqueued, not rejected (AB#634)"
            _queue_finish "$id" "enqueued" "$detail"
            landed=$((landed + 1)); continue ;;
        esac
        what="merged"
        [ "$route" = "enqueue" ] && what="enqueued"
        _queue_eject "$id" "the land exited ${rc} after it passed the mandatory gates; not reconciled to ${what}: ${detail}" "$cause" >/dev/null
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
  if [ -n "$halted" ]; then
    _queue_announce "STOPPED: ${halted}"
  fi
  jq -n --arg m "$mode" --argjson l "$landed" --argjson d "$dry_run" \
        --argjson e "$ejected" --argjson r "$remaining" --arg h "$halted" \
    '{mode:$m, landed:$l, dry_run:$d, ejected:$e, queued:$r}
     + (if $h == "" then {} else {halted:$h} end)'
  # A halted run did not finish: it says so with a failure exit, ahead of 4.
  if [ -n "$halted" ]; then
    return 1
  fi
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
