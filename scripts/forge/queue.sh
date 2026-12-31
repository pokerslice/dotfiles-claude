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
#                             locale, FORGE_QUEUE_* and VBAR_LOCK_HELD=1 (when
#                             the host bar lock is held for it).
#   VBAR_LOCK_FILE            the host-wide verification-bar lock (a flock(2)
#                             file) the queue holds around each execution of the
#                             TRACKED gate (default /tmp/claude/verification-bar.lock;
#                             AB#883, see _queue_host_lock). Load-shedding, not a
#                             control.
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
#                             It is NOT held while integrate waits for the
#                             host-wide bar lock (AB#957, see _queue_host_lock);
#                             re-taking it afterwards has the same budget.
#   FORGE_QUEUE_BATCHING      auto (default) | off
#   FORGE_QUEUE_MAX_BATCH     max entries per harness batch (default 8)
#   FORGE_QUEUE_STRATEGY      squash (default) | rebase
#   FORGE_QUEUE_MERGE_BUILDER command building the prospective merged tree;
#                             default is the built-in git builder below.
#                             Announced when set.
#   FORGE_QUEUE_BASE_TIP      command printing the base branch's current tip;
#                             default is `git rev-parse` on the base ref, after
#                             a fetch. Announced when set.
#
# The gate is invoked with FORGE_QUEUE_UNIT (space-separated proposal ids),
# FORGE_QUEUE_BASE (target branch), FORGE_QUEUE_GATED_TIP (the base tip the
# result was built on), FORGE_QUEUE_TREE (the prospective merged tree, which is
# also the gate's cwd) and FORGE_QUEUE_REPO exported, plus VBAR_LOCK_HELD=1 when
# the host-wide bar lock is held for the gate (AB#883). FORGE_QUEUE_REPO is the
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
#   65  configuration error (fail closed) — including the GATE exiting 65 when
#       the trusted bar's bats-version-check corroborates it: the host cannot
#       run the bar (e.g. the pinned bats is missing, AB#661). That is not a
#       verdict on any change: nothing is ejected, the unit stays queued, and a
#       JSON summary flagged config_error:true is printed. An uncorroborated
#       gate 65 is an ordinary gate failure.
#   128 or above: NOT TESTED — integrate was interrupted (128+n), or no longer
#       holds, or could not re-take, the writer lock (130). This run recorded no
#       outcome for the unit it was on; re-run integrate.
#   other non-zero: failure

if [ -z "${BASH_VERSION:-}" ]; then
  echo "queue.sh requires bash (run with bash or from a bash shell)" >&2
  exit 64  # EX_USAGE
fi

set -euo pipefail

_QUEUE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Every jq here runs without the user's ~/.jq (AB#1054): see home/hooks/jq-neutral.sh.
# shellcheck source=/dev/null
[ ! -f "${_QUEUE_DIR}/jq-neutral.sh" ] || . "${_QUEUE_DIR}/jq-neutral.sh"

# The port is SOURCED, so the queue calls the same gated functions a CLI caller
# would — the landing gate, the capability gate and the no-write resolution all
# still run. The queue adds a gate, it never routes around one.
# shellcheck source=/dev/null
source "${_QUEUE_DIR}/port.sh"

# The verification bar is SOURCED (its CLI dispatch is inert when sourced) for
# ONE thing: the host-wide bar lock (_vbar_lock_acquire / _vbar_lock_release and
# the flock helper they run, AB#883), so the queue and the bar share a single
# implementation of it. It is the copy beside this file -- the same trusted tree
# -- never the merged tree's. Only when it is THERE: a queue.sh shipped or copied
# without the bar still loads and runs custom gates; a tracked gate then runs
# unserialized, with a warning (_queue_host_lock).
if [ -f "${_QUEUE_DIR}/../drain/verification-bar.sh" ]; then
  # shellcheck source=/dev/null
  source "${_QUEUE_DIR}/../drain/verification-bar.sh"
fi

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

# What another process wrote -- a lock's owner record, a value in the state file,
# an answer of the code host -- may hold terminal escapes, or text posing as a
# message of the queue's own. What is replaced with "?" goes by Unicode class, as the
# jq at hand knows it, not by a list of characters:
#   - control (Cc), format (Cf: text direction, zero width, tags), private use (Co);
#   - every separator (Zs, Zl, Zp) except the plain space;
#   - Default_Ignorable_Code_Point: what is drawn as nothing, such as the variation
#     selectors and the Hangul fillers, and what Unicode reserves for more of the kind;
#   - U+2800, the blank Braille cell, which none of these classes holds.
# NOT replaced: combining marks, look-alike letters and unassigned characters.
# `shown` is for text. `quiet` is for a string that is printed as JSON: it leaves
# U+0000 to U+001F to jq, which escapes them. `quiet_all` applies `quiet` to every
# string of a document, the names of object fields included.
_QUEUE_JQ_SHOWN='
  def unseen: [.] | implode
    | test("[\\p{Cc}\\p{Cf}\\p{Co}\\p{Zs}\\p{Zl}\\p{Zp}\\p{Default_Ignorable_Code_Point}\\x{2800}]");
  def quiet: explode | map(if . >= 127 and unseen then 63 else . end) | implode;
  def shown: explode | map(if . < 32 then 63 else . end) | implode | quiet;
  def quiet_all: walk(
    if type == "string" then quiet
    elif type == "object" then
      reduce to_entries[] as $e ({}; .[$e.key | quiet] = $e.value)
    else . end);'

# _queue_shown <value> — such a value as it may be printed: filtered, at most 400
# characters (as the bar prints its holder). For messages only: what is compared,
# or handed to git or jq, is validated instead (_queue_check_readback).
_queue_shown() {
  case "$1" in
    *[!A-Za-z0-9._/@:#+=\ -]*) ;;
    *) printf '%s' "${1:0:400}"; return 0 ;;
  esac
  printf '%s' "$1" | jq -Rrs "${_QUEUE_JQ_SHOWN} shown | .[0:400]" 2>/dev/null \
    || printf '(unprintable)'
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
# at the same time. `mkdir` is the lock primitive because there is no flock on
# macOS. It is atomic with BSD (macOS) and GNU coreutils but NOT with uutils
# coreutils (the default on Ubuntu 25.10 and 26.04): there the loser of its
# check-then-create race gets EEXIST and still exits 0, so two runners can both
# hold this lock. `integrate` is therefore supported only on macOS or GNU
# coreutils hosts until AB#777 (AB#774; docs/security.md). WRITERS take it;
# readers never do.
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
# The exit code (128+n) of a signal the queue's own handler caught, 0 when none.
# The handler returns to whatever it interrupted, so the code that re-takes a
# lock must be able to SEE that this run is over (AB#957).
_QUEUE_SIGNALED=0
# The background helper waiting for the host-wide bar lock, while there is one.
_QUEUE_WAITER=""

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

# _queue_trap_add <command> <signal>... — install <command> for each <signal>
# WITHOUT discarding a handler the caller already had. queue.sh can be sourced
# (the tests do it, and so would any harness reusing these functions), and a
# sourced library that overwrites its caller's EXIT trap silently disables
# whatever cleanup that caller was relying on. Adding a command the handler
# already holds changes nothing, so a run can take the writer lock any number of
# times (AB#957) without its handlers growing.
_queue_trap_add() {
  local cmd="$1" sig existing
  shift
  for sig in "$@"; do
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

# _queue_on_signal <code> — the INT/TERM handler (and HUP, only while waiting for
# the host-wide bar lock): note the signal, stop the waiting helper, drop the
# locks. The helper is killed HERE, not after the `wait` the signal interrupts,
# because a signal can also land just before that `wait` starts. With KILL: a TERM that
# reaches the helper before it has left this shell's handlers behind is lost (seen with
# bash 3.2), and the run would wait on. The helper has nothing to clean up.
_queue_on_signal() {
  _QUEUE_SIGNALED="$1"
  [ -z "$_QUEUE_WAITER" ] || kill -KILL "$_QUEUE_WAITER" 2>/dev/null || true
  _queue_unlock
}

# _queue_unless_signaled <cmd> [<arg>...] — run <cmd>, which writes beside or into the
# state file, only if this run has not been told to stop: the handler has let go of the
# writer lock by then, and the write would go over the next runner's. Returns 128+n,
# with nothing written, if it has.
# In a subshell, because bash runs a handler between two commands but not while it waits
# for one: a signal is either noted before the fork, and seen here, or handled after the
# write, and the lock is held throughout. So <cmd> cannot set a variable of the run's.
# fd 9 is closed for it: whatever it starts must not keep the host lock.
# Used at the writes AB#957 added, or put a wait or another step in front of.
# DEFERRED: AB#1144 — the other writes of a run that was told to stop.
_queue_unless_signaled() {
  (
    [ "$_QUEUE_SIGNALED" -eq 0 ] || exit "$_QUEUE_SIGNALED"
    exec 9<&-
    "$@"
  )
}

# _queue_lock [once] — take the writer lock, waiting for it (FORGE_QUEUE_LOCK_TRIES).
# With "once": try a single time, and return 75 without a word when it is taken.
#
# A signal must never make this run touch the NEXT runner's lock (AB#957). The
# handler lets go of a lock only when _QUEUE_LOCK_DIR names it, so that is set
# LAST, when everything there is to write under the lock has been written: a signal
# before that is only noted, and the check right after it lets go.
_queue_lock() {
  local f lock tries i host since once="${1:-}"
  [ "$_QUEUE_SIGNALED" -eq 0 ] || return 1
  f="$(_queue_state_path)"
  lock="${f}.lock"
  tries="${FORGE_QUEUE_LOCK_TRIES:-3000}"
  case "$tries" in
    ''|*[!0-9]*) echo "ERROR: FORGE_QUEUE_LOCK_TRIES must be a positive integer" >&2; return 1 ;;
  esac
  mkdir -p "$(dirname "$f")"
  host="$(hostname 2>/dev/null || echo '?')"
  since="$(_queue_now)"
  i=0
  # DEFERRED: AB#777 — bare mkdir is not exclusive under uutils coreutils (AB#774); see _mock_acquire_dir in scripts/boards/mock.sh
  until mkdir "$lock" 2>/dev/null; do
    # Interrupted while re-taking it: the run is over, stop asking (AB#957).
    [ "$_QUEUE_SIGNALED" -eq 0 ] || return 1
    [ "$once" != "once" ] || return 75
    i=$((i + 1))
    if [ "$i" -ge "$tries" ]; then
      host="$(_queue_lock_holder "$lock")"
      echo "ERROR: the integration queue is held by another runner: $lock" >&2
      echo "       Holder: ${host:-unrecorded (the lock has no owner file)}" >&2
      echo "       Waited ${i} attempts (~$((i / 5))s). The lock is held for a whole gate" >&2
      echo "       execution, so raise FORGE_QUEUE_LOCK_TRIES if that gate is simply slow." >&2
      echo "       If that holder is not running, remove it: rm -rf '$lock'" >&2
      return 1
    fi
    sleep 0.2
    since="$(_queue_now)"
  done
  printf 'pid=%s host=%s since=%s\n' "$$" "$host" "$since" >"${lock}/owner" 2>/dev/null || true
  # A fetch-failure flag belongs to THIS run, not to whatever the last one did.
  rm -f "$(_queue_stale_marker)" 2>/dev/null || true
  _QUEUE_LOCK_DIR="$lock"
  if [ "$_QUEUE_SIGNALED" -ne 0 ]; then _queue_unlock; return 1; fi
  _queue_trap_add '_queue_unlock' EXIT
  _queue_trap_add '_queue_on_signal 130' INT
  _queue_trap_add '_queue_on_signal 143' TERM
  return 0
}

# _queue_lock_holder <lock> — the lock's owner record, to be printed. Another
# process wrote it: only a regular file is read, only its first 1024 bytes, and
# filtered (_queue_shown). `tr` goes by bytes: in a UTF-8 locale the BSD one stops at a
# byte that is not UTF-8, and the rest of the record would be lost.
_queue_lock_holder() {
  if [ -L "$1/owner" ] || [ ! -f "$1/owner" ]; then return 0; fi
  _queue_shown "$(head -c 1024 "$1/owner" 2>/dev/null | LC_ALL=C tr -d '\000')"
}

# _queue_lock_taken_over <lock> — true when the lock's owner record names another
# run. No record, or an empty one, is a record this run could not write.
_queue_lock_taken_over() {
  local line=""
  [ -f "$1/owner" ] || return 1
  { IFS= read -r line <"$1/owner"; } 2>/dev/null || true
  case "$line" in ''|"pid=$$ "*) return 1 ;; esac
  return 0
}

# _queue_unlock — the end of a locked section, on every path out of it: the
# host-wide bar lock if this run holds it, then the writer lock.
#
# A signal handler can call this while this very function is running, and once the
# directory is gone the next runner may have it. So (AB#957):
#   - the path is copied and forgotten in ONE command, before anything is removed.
#     bash runs handlers between commands, so whoever forgets it, and nobody else,
#     removes it;
#   - the removal ignores the signals, because Ctrl-C reaches the whole process
#     group: an `rmdir` killed by it would leave a lock nobody removes any more. A
#     subshell killed before it got to ignore them has removed nothing: again;
#   - a lock that another run took over (the owner record says so) is left alone.
# Left over: a HUP outside the wait for the host lock ends this shell at once. If it
# falls between forgetting the path and the subshell, the lock stays behind with this
# run's owner record in it, and the next runner is told whom to look for.
_queue_unlock() {
  local lock rc
  _queue_host_unlock
  lock="$_QUEUE_LOCK_DIR" _QUEUE_LOCK_DIR=""
  [ -n "$lock" ] || return 0
  if _queue_lock_taken_over "$lock"; then return 0; fi
  while :; do
    rc=0
    (
      trap '' HUP INT TERM
      rm -f "$(_queue_stale_marker)" "${lock}/owner" 2>/dev/null || true
      rmdir "$lock" 2>/dev/null || true
    ) || rc=$?
    case "$rc" in 129|130|143) ;; *) break ;; esac
  done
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
    echo "ERROR: the queue state holds an unusable ${kind}: '$(_queue_shown "$value")'" >&2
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
    echo "serialized|batching is unsafe here: $(_queue_shown "$(_queue_jq -r '.batching_reason')")"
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

# _queue_settings_batch — true when this run's own settings let it batch, whatever the
# queue's state and the platform say. Those are the two answers above that come from
# settings, so it holds for as long as the process lives.
_queue_settings_batch() {
  [ "${FORGE_QUEUE_BATCHING:-auto}" != "off" ] && [ "${_QUEUE_CONTAINMENT:-}" != "none" ]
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
# variable set there dies with it. Its lifetime is one hold of the writer lock —
# cleared when that lock is taken, removed when it is released. A run that let go
# of it to wait (_queue_host_lock) fetches again before its next gate, and that
# fetch is the one the next record is about.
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
# CLOSED when the tracked artifact is missing or malformed. Idempotent: called by
# integrate before the lock and again after every wait for one (what was read before
# it may be outdated, AB#957), and defensively by _queue_gate_set for the direct-call
# tests that exercise the gate without going through integrate.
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

  # Gate containment is decided ALONGSIDE the gate, and both are announced
  # (§ _queue_announce_gate). A malformed FORGE_QUEUE_CONTAINMENT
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

  # HOST BAR LOCK (AB#883) -- a NARROWING-ONLY addition, operator-approved: the
  # gate may not write the host-wide bar lock file, its holder info, or the info's
  # temporary names. The queue holds that lock OUTSIDE the sandbox while the gate
  # runs and tells the gate so (VBAR_LOCK_HELD=1), so a gate never needs to write
  # it; one that could would delete or swap the file (two bars at once) or plant
  # a misleading holder. A PREFIX on the path, because one prefix covers
  # <lock>, <lock>.info and <lock>.info.<pid>; both as configured and RESOLVED,
  # because macOS matches resolved paths (/tmp -> /private/tmp). Reading is not
  # denied, and nothing else in this profile changes.
  local lock="/tmp/claude/verification-bar.lock" ldir lres=""
  if declare -F _vbar_lock_path >/dev/null 2>&1; then lock="$(_vbar_lock_path)"; fi
  ldir="${lock%/*}"
  lres="$(cd "${ldir:-/}" 2>/dev/null && pwd -P)" \
    || lres="$(cd "${ldir%/*}" 2>/dev/null && pwd -P)/${ldir##*/}" || lres=""
  [ -z "$lres" ] || lres="${lres%/}/${lock##*/}"
  # DEFERRED: AB#959 — a raw prefix built from VBAR_LOCK_FILE; validate the override or emit anchored rules.
  printf '(deny file-write*\n'
  printf '  (prefix %s)\n' "$(_queue_sbpl_quote "$lock")"
  if [ -n "$lres" ] && [ "$lres" != "$lock" ]; then
    printf '  (prefix %s)\n' "$(_queue_sbpl_quote "$lres")"
  fi
  printf ')\n'
}

# -----------------------------------------------------------------------------
# The host-wide bar lock, and the order the two locks are taken in
# -----------------------------------------------------------------------------
#
# WHY (AB#883). One verification bar per host, so concurrent drains cannot
# overload the machine and fail the bar's timing-bound tests on a host condition.
# The gate runs contained and cannot be trusted to take the lock for itself, so
# the QUEUE takes it here, outside the gate, and tells the gate VBAR_LOCK_HELD=1
# (gate_env in _queue_gate_run) so the bar inside does not wait on its own queue.
# The gate's sandbox profile denies it WRITE access to the lock file
# (_queue_sandbox_profile), so it can neither delete nor swap it.
#
# ONLY for the governed bar, i.e. the gate resolved from the tracked artifact
# (scripts/queue-gate.json). A custom FORGE_QUEUE_GATE / FORGE_QUEUE_GATE_FILE
# command is not known to be the bar, and holding a host-wide lock around it would
# couple an unrelated gate to every bar on the machine; a custom gate that does run
# the bar takes the lock itself, inside the gate.
#
# LOCK ORDER (AB#957). Two locks: W, this repository's writer lock (_queue_lock),
# and H, the host-wide bar lock. For a tracked gate, integrate NEVER WAITS FOR ONE
# WHILE IT HOLDS THE OTHER:
#
#   1. holding W, it TRIES H once, without waiting. Free: it now holds both, and W
#      was never let go, so everything it read under W still stands.
#   2. Busy: it releases W and waits for H holding NOTHING, on its own descriptor,
#      so that the H it gets stays its own.
#   3. Holding H, it TRIES W once, without waiting. Free: it holds both.
#   4. Busy: it lets go of H, waits for W holding NOTHING, and goes back to 1.
#
# So a bar elsewhere on the host, which can hold H for a long time, does not make
# this repository's `enqueue` fail as "held by another runner".
#
# Why not wait for W with H in hand (3): a custom gate's own bar waits for H INSIDE
# a gate, i.e. while its integrate holds W. That would close the cycle.
#
# NO CYCLE. A deadlock needs a holder of H that waits for W:
#   - integrate holds H only together with W, or for the one try at W in 3, and
#     waits for neither then;
#   - a bar takes H alone, and what runs inside it inherits VBAR_LOCK_HELD=1, so
#     it never waits for H;
#   - a gate run while H is held for it is told VBAR_LOCK_HELD=1, so its bar does
#     not wait for H either;
#   - a custom gate's bar waits for H under W, and whoever has H gets done without
#     needing W.
# A queue started with VBAR_LOCK_HELD=1 (inside a bar) does wait for W under its
# ancestor's H. That is the W of its own state file; and since every wait for W is
# bounded (FORGE_QUEUE_LOCK_TRIES), even one pointed at a shared state file gives
# up rather than hangs.
#
# Residual: under a CUSTOM gate that runs the bar, W IS held while that bar waits
# for H. The queue cannot see into a gate, so it cannot let go of W for it.
#
# WHAT RELEASING W MAKES STALE: everything read under it. Other runners may have
# offered, merged, ejected or degraded meanwhile, and the base may have moved.
#   - _QUEUE_RELOCKED=1 tells the caller, which re-reads: integrate selects its unit
#     again from the queue as it is now, and _queue_regate stops a narrowing whose
#     entries, or whose gate, changed.
#   - The mandatory gate is resolved again here (_queue_gate_reread).
#   - The mode is negotiated again here: `.mode` may by now be another runner's
#     answer, given under ITS containment and settings.
#   - The base tip and the source commits are resolved later still, in
#     _queue_gate_run, with both locks held. Review and retargeting are re-checked
#     when a change lands.
# From that re-read until the outcome is recorded, W is held without a break.
#
# INTERRUPTS. The wait is unbounded (VBAR_LOCK_MAX_POLLS is not honoured here) and
# prints the holder about every minute. INT, TERM and HUP end it at once. Neither
# lock is held then, the unit is still queued, and the result is "not tested",
# never a failed gate (AB#883 R12). If this process is killed outright the kernel
# drops H with it, and the waiting helper, which sees its parent gone, stops within
# a poll. Meanwhile `status` shows who waits, and in which mode (_queue_wait_mark).
#
# FAIRNESS. Promised: a turn at H that this run wins is used, not raced for again,
# unless this repository's queue is busy at that very moment (4); then the turn is
# given up, and the next one has to be won anew. NOT promised: any order. Like the
# bar's own wait this polls every 0.5s, so whoever asks first after a release gets H,
# however long the others have waited, and nothing bounds how many turns a run loses.
# DEFERRED: AB#1140
_QUEUE_HOST_HELD=0   # 1 once the host lock is settled for the next gate
_QUEUE_RELOCKED=0    # 1 when the last _queue_host_lock had to release W
_QUEUE_RELEASES=0    # how many times W was released to wait
_QUEUE_GATE_CHANGED=0  # 1 when the last _queue_host_lock found another gate after its wait

# _queue_host_lock <id>... — settle the host-wide bar lock for one gate of these
# ids (they only label the lock's holder info). Call it in the run's own process,
# never in $(...): it releases and re-takes that process's locks.
#
# 0: settled, with W held -- H is held, or not needed (a custom gate), or not to be
# had (fail open: the lock is load-shedding). Check _QUEUE_RELOCKED. 128 or above:
# NOT TESTED -- interrupted (128+n), or this run lost W or could not re-take it
# (130). H is not held then.
_queue_host_lock() {
  local where rc
  _QUEUE_RELOCKED=0
  _QUEUE_GATE_CHANGED=0
  [ "${_QUEUE_GATE_SOURCE:-}" = "tracked" ] || return 0
  [ "$_QUEUE_HOST_HELD" -eq 0 ] || return 0
  if ! declare -F _vbar_lock_acquire >/dev/null 2>&1; then
    _queue_announce "WARNING: no scripts/drain/verification-bar.sh beside this queue, so the host-wide bar lock is unavailable: the tracked gate runs UNSERIALIZED (the lock is load-shedding, AB#883)"
    _QUEUE_HOST_HELD=1
    return 0
  fi
  where="$(_queue_repo_root 2>/dev/null || true)"
  where="${where:-?} (integration queue gate for [$*])"
  while :; do
    # The signal first: its handler emptied _QUEUE_LOCK_DIR, which the check after
    # this one reads as "no writer lock was ever taken".
    [ "$_QUEUE_SIGNALED" -eq 0 ] || return "$_QUEUE_SIGNALED"
    # A run whose writer lock was taken over may not gate or record -- nor release
    # that lock, which is somebody else's now (AB#883 C15).
    if ! _queue_writer_lock_ours; then
      _queue_announce "this run no longer holds the queue's writer lock — [$*] was NOT tested"
      return 130
    fi
    rc=0
    _queue_host_try "$where" || rc=$?
    # Noted before the signal is looked at: a handler that ran earlier did not know of
    # it and left it held, one that runs later lets go of it.
    [ "$rc" -ne 0 ] || _QUEUE_HOST_HELD=1
    if [ "$_QUEUE_SIGNALED" -ne 0 ]; then
      _queue_host_unlock
      return "$_QUEUE_SIGNALED"
    fi
    case "$rc" in
      0) return 0 ;;
      75) ;;
      *)
        _vbar_lock_release
        [ "$rc" -ge 128 ] || rc=130
        _queue_announce "taking the host-wide bar lock was interrupted (exit ${rc}) — [$*] was NOT tested"
        return "$rc" ;;
    esac
    _QUEUE_RELOCKED=1
    _QUEUE_RELEASES=$((_QUEUE_RELEASES + 1))
    _queue_announce "another bar holds the host-wide bar lock — this repository's queue is released while waiting for it"
    rc=0
    _queue_host_wait "$where" "$@" || rc=$?
    if [ "$rc" -ne 0 ]; then
      _queue_host_unlock
      _queue_announce "gave up on the host-wide bar lock (exit ${rc}) — [$*] was NOT tested"
      return "$rc"
    fi
    # It came back with the host lock as well, unless this queue was busy when it won
    # that, or a signal has just let go of everything: the top of the loop decides.
    if [ "$_QUEUE_HOST_HELD" -eq 1 ] && [ "$_QUEUE_SIGNALED" -eq 0 ]; then return 0; fi
  done
}

# _queue_host_unlock — let go of the host-wide bar lock, if this run settled it.
_queue_host_unlock() {
  [ "$_QUEUE_HOST_HELD" -eq 1 ] || return 0
  _QUEUE_HOST_HELD=0
  if declare -F _vbar_lock_release >/dev/null 2>&1; then _vbar_lock_release; fi
  return 0
}

# _queue_host_try <what-is-being-gated> — take the host lock if it is free NOW:
# 0 settled, 75 busy, 128 or above interrupted. The bar's messages are held back
# and dropped when it is busy: "gave up waiting, nothing was tested" would be wrong
# here, and the wait that follows names the holder.
_queue_host_try() {
  local err rc=0
  if ! err="$(mktemp "${TMPDIR:-/tmp}/forge-queue-lock.XXXXXX")"; then
    _vbar_lock_acquire "$1" 1
    return
  fi
  _vbar_lock_acquire "$1" 1 2>"$err" || rc=$?
  [ "$rc" -eq 75 ] || cat "$err" >&2
  rm -f "$err"
  return "$rc"
}

# _queue_host_wait <what-is-being-gated> <id>... — release W and wait for the host
# lock. 0 with W held again, and the host lock too (_QUEUE_HOST_HELD) unless W was
# taken at that moment; 128 or above when this run may not go on. HUP gets a handler
# only in here. Elsewhere it ends the shell, whose EXIT handler releases W; in here
# that could fall between creating W and noting that it is ours.
_queue_host_wait() {
  local hup rc=0 where="${1:-?}"
  [ "$#" -eq 0 ] || shift
  hup="$(trap -p HUP 2>/dev/null)" || hup=""
  case "$hup" in
    "trap -- '' "*) ;;   # ignored: leave it so
    *) _queue_trap_add '_queue_on_signal 129' HUP ;;
  esac
  _queue_wait_mark "$@"
  _queue_host_wait_unlocked "$where" || rc=$?
  _queue_wait_unmark
  if [ -n "$hup" ]; then eval "$hup"; else trap - HUP; fi
  return "$rc"
}

_queue_host_wait_unlocked() {
  local where="$1" lock py rc=0
  lock="$(_vbar_lock_path)"
  py="$(_vbar_python)" || return 130
  _queue_unlock
  # THIS shell opens the file, on the bar's fd 9, and the bar's own flock helper locks
  # the descriptor it inherits. A flock belongs to the open file, not to the process
  # that asked for it, so the lock stays this run's when the helper exits. In the
  # background, under `wait`, because bash runs a trap during `wait` but not during a
  # foreground child: a signal sent to this process alone would go unheard for as long
  # as the other bar runs.
  if { exec 9<"$lock"; } 2>/dev/null; then
    "$py" -I -c "$_VBAR_LOCK_PY" 9 "$lock" "${lock}.info" 0 "$_VBAR_LOCK_POLL" \
      8<&- >/dev/null &
    _QUEUE_WAITER=$!
    # A signal between those two lines found no helper to stop.
    [ "$_QUEUE_SIGNALED" -eq 0 ] || kill -KILL "$_QUEUE_WAITER" 2>/dev/null || true
    # Any trapped signal ends a `wait`, one of a sourcing caller's own too: only a
    # signal of ours, or the helper being gone, ends the waiting.
    # 2>/dev/null: the shell's own "Killed" notice, not the helper's messages.
    while :; do
      rc=0
      wait "$_QUEUE_WAITER" 2>/dev/null || rc=$?
      if [ "$rc" -lt 128 ] || [ "$_QUEUE_SIGNALED" -ne 0 ] \
         || ! kill -0 "$_QUEUE_WAITER" 2>/dev/null; then break; fi
    done
    if [ "$_QUEUE_SIGNALED" -ne 0 ]; then
      wait "$_QUEUE_WAITER" 2>/dev/null || true
      _QUEUE_WAITER=""
      exec 9<&-
      return "$_QUEUE_SIGNALED"
    fi
    _QUEUE_WAITER=""
    if [ "$rc" -ne 0 ]; then exec 9<&-; fi
    [ "$rc" -lt 128 ] || return "$rc"
  else
    rc=1
  fi

  if [ "$rc" -eq 0 ]; then
    # Both, if this queue is free right now. If not, the host lock goes first: this
    # run never waits for the one while it holds the other.
    _queue_host_adopt "$lock" "$where"
    _queue_lock once || rc=$?
    if [ "$rc" -ne 0 ]; then
      _queue_host_unlock
      [ "$_QUEUE_SIGNALED" -eq 0 ] || return "$_QUEUE_SIGNALED"
      _queue_announce "the host-wide bar lock came free, but another runner is using this repository's queue — the host lock is let go again while waiting for the queue"
    fi
  else
    # It could not wait (it said why): the next try decides what that means. Not at
    # once, so that a helper that keeps failing does not spin.
    sleep 1
  fi
  if [ "$rc" -ne 0 ] && ! _queue_lock; then
    [ "$_QUEUE_SIGNALED" -eq 0 ] || return "$_QUEUE_SIGNALED"
    _queue_announce "this repository's queue could not be re-taken after the wait for the host-wide bar lock"
    return 130
  fi

  # The gate first: whether it is contained decides the mode.
  if ! _queue_gate_reread; then
    _queue_announce "the mandatory gate could not be resolved again after the wait for the host-wide bar lock"
    return 130
  fi
  rc=0
  _queue_unless_signaled _queue_set_mode >/dev/null || rc=$?
  [ "$_QUEUE_SIGNALED" -eq 0 ] || return "$_QUEUE_SIGNALED"
  if [ "$rc" -ne 0 ]; then
    _queue_announce "the queue mode could not be negotiated again after the wait for the host-wide bar lock"
    return 130
  fi
  return 0
}

# _queue_host_adopt <lock> <what-is-being-gated> — fd 9 of this shell now holds the
# host lock: record that as _vbar_lock_acquire does, so that _vbar_lock_release lets
# go of it and the gate is told. (The bar has no function for a lock that was won in
# the background.) _QUEUE_HOST_HELD last: from then on a signal's handler releases it.
_queue_host_adopt() {
  _VBAR_LOCK_HOLDING="$1"
  _VBAR_LOCK_SET_HELD=1
  export VBAR_LOCK_HELD=1
  _vbar_lock_info_write "$1" "$2"
  _QUEUE_HOST_HELD=1
}

# _queue_gate_reread — resolve the mandatory gate AGAIN after a wait that anybody may
# have used to change it (another runner lands a stricter gate, the checkout this
# queue runs from is updated). What is there now is used, and announced when it
# differs. Not the gate read before the wait: it may be weaker than the one the change
# has to pass now. Nor a stop: a fresh `integrate` would use exactly this gate, and no
# verdict of this run mixes the two, since the unit is selected anew and a narrowing
# stops (_queue_regate). A gate that is missing or malformed by now fails closed.
_queue_gate_reread() {
  local was="${_QUEUE_GATE_SOURCE}|${_QUEUE_CONTAINMENT}|${_QUEUE_GATE_EFFECTIVE}"
  _queue_resolve_gate || return 1
  if [ "$was" != "${_QUEUE_GATE_SOURCE}|${_QUEUE_CONTAINMENT}|${_QUEUE_GATE_EFFECTIVE}" ]; then
    _QUEUE_GATE_CHANGED=1
    _QUEUE_GATE_ANNOUNCED=0
    _queue_announce "the mandatory gate CHANGED while this run waited for the host-wide bar lock — from here on it is the one below"
    _queue_announce_gate
  fi
  return 0
}

# -----------------------------------------------------------------------------
# Who is waiting (AB#957)
# -----------------------------------------------------------------------------
#
# A run that waits for the host lock holds no lock of this queue and has marked no
# entry, so the state file cannot show it; and what a run wrote there before it was
# killed would stay. So each waiting run has a file of its OWN beside the state file,
# <state>.waiting.<random>, with its mode as recorded when the wait began, whether its
# own settings let it batch, its unit and its pid, and holds a kernel lock (flock) on
# it, on fd 8, for as long as it waits.
# `status` believes only a file whose lock is held. The kernel drops that lock with the
# process, however it ends, so a killed run is not shown as waiting (a poll later at
# most: its helper goes then). Two waiting runs are two files.
#
# Each file is judged on its own: one that is locked but holds no such record is left
# out, with a warning, and hides nobody else. Whether a well-formed record is TRUE
# cannot be told: any process of this user can make such a file, and is then shown as a
# waiting run.
#
# Display only: nothing decides anything from it, and a mark that cannot be made is a
# warning. A queue.sh from before this neither makes nor reads such files.
_QUEUE_WAIT_FILE=""   # this run's own, while it waits
# argv: hold | live | sweep, then the files. hold: lock fd 8 (a reader may have it for
# an instant). live: print the records in the files that are locked, and how many files
# hold none, or cannot be opened. sweep: remove the files that are not locked.
_QUEUE_WAIT_PY='
import errno, fcntl, json, os, re, stat, sys, time

BUSY = (errno.EWOULDBLOCK, errno.EAGAIN)

def hold():
    for _ in range(40):
        try:
            fcntl.flock(8, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return 0
        except OSError as e:
            if e.errno not in BUSY:
                return 1
        time.sleep(0.05)
    return 1

def text(v):
    if not isinstance(v, str):
        raise ValueError
    return v.encode("utf-8", "replace").decode("utf-8")  # no lone surrogates

def record(data):
    # Only the known fields, each of its own kind: whatever reads the list can then
    # read all of it.
    m = json.loads(data.decode("utf-8", "replace"))
    pid, since, mode, batches = m["pid"], text(m["since"]), m["mode"], m["batches"]
    if type(pid) is not int or not 0 < pid < 2 ** 31:
        raise ValueError
    if not re.match(r"[0-9]{4}(-[0-9]{2}){2}T[0-9]{2}(:[0-9]{2}){2}Z\Z", since):
        raise ValueError
    if type(batches) is not bool or type(m["unit"]) is not list:
        raise ValueError
    if mode != "serialized" and not (batches and mode in ("native-batched", "harness-batched")):
        raise ValueError
    return {"pid": pid, "since": since, "mode": mode, "batches": batches,
            "mode_reason": text(m["mode_reason"]), "unit": [text(i) for i in m["unit"]]}

def main(op, paths):
    if op == "hold":
        return hold()
    live, unreadable = [], 0
    for path in paths:
        try:
            fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        except OSError as e:
            # Gone by now, or a link, which no run makes: not a waiting run.
            if e.errno not in (errno.ENOENT, errno.ELOOP):
                unreadable += 1
            continue
        try:
            if not stat.S_ISREG(os.fstat(fd).st_mode):
                continue
            try:
                fcntl.flock(fd, fcntl.LOCK_SH | fcntl.LOCK_NB)
                if op == "sweep":
                    os.unlink(path)
                continue
            except OSError as e:
                if e.errno not in BUSY:
                    raise
            live.append(record(os.read(fd, 65536)))
        except (OSError, ValueError, TypeError, KeyError, RecursionError):
            unreadable += 1
        finally:
            os.close(fd)
    print(json.dumps({"live": live, "unreadable": unreadable}))
    return 0

sys.exit(main(sys.argv[1], sys.argv[2:]))
'

# _queue_wait_files — the files there are, in _QUEUE_WAIT_FILES; 1 when none.
_QUEUE_WAIT_FILES=()
_queue_wait_files() {
  local f
  _QUEUE_WAIT_FILES=()
  for f in "$(_queue_state_path).waiting."*; do
    if [ -f "$f" ]; then _QUEUE_WAIT_FILES+=("$f"); fi
  done
  [ "${#_QUEUE_WAIT_FILES[@]}" -gt 0 ]
}

# _queue_wait_mark <id>... — make this run's file. Call it with W held: the mode in the
# state file is this run's own then, and nobody else sweeps or makes one meanwhile.
_queue_wait_mark() {
  local py f batches=false
  py="$(_vbar_python)" || return 0
  if _queue_wait_files; then
    _queue_unless_signaled "$py" -I -c "$_QUEUE_WAIT_PY" sweep "${_QUEUE_WAIT_FILES[@]}" \
      >/dev/null 2>&1 || true
  fi
  if _queue_settings_batch; then batches=true; fi
  if { : >&8; } 2>/dev/null; then
    _queue_announce "WARNING: fd 8 is in use in this process — \`status\` will not show that this run is waiting"
    return 0
  fi
  if f="$(mktemp "$(_queue_state_path).waiting.XXXXXX")"; then
    _QUEUE_WAIT_FILE="$f"
    if _queue_jq -c --argjson pid "$$" --arg since "$(_queue_now)" --arg unit "$*" \
         --argjson batches "$batches" \
         '{pid:$pid, since:$since, mode:.mode, mode_reason:.mode_reason,
           batches:$batches, unit:($unit | split(" "))}' >"$f" \
       && { exec 8<"$f"; } 2>/dev/null \
       && "$py" -I -c "$_QUEUE_WAIT_PY" hold; then
      return 0
    fi
  fi
  _queue_wait_unmark
  _queue_announce "WARNING: could not record that this run is waiting — \`status\` will not show it"
  return 0
}

_queue_wait_unmark() {
  [ -n "$_QUEUE_WAIT_FILE" ] || return 0
  rm -f "$_QUEUE_WAIT_FILE" 2>/dev/null || true
  _QUEUE_WAIT_FILE=""
  exec 8<&-
}

# _queue_waiting — the runs waiting now, as a JSON list, the longest waiting first, each
# as it recorded itself. Files that may be a waiting run's and cannot be read are
# reported on stderr.
_queue_waiting() {
  local py found unreadable
  if ! _queue_wait_files; then echo '[]'; return 0; fi
  if ! py="$(command -v python3)"; then
    _queue_announce "WARNING: there may be a run waiting for the host-wide bar lock, and without python3 that cannot be checked"
    echo '[]'
    return 0
  fi
  if ! found="$("$py" -I -c "$_QUEUE_WAIT_PY" live "${_QUEUE_WAIT_FILES[@]}" 2>/dev/null)" \
     || ! unreadable="$(jq -r '.unreadable' <<<"$found" 2>/dev/null)" \
     || ! found="$(jq -c "${_QUEUE_JQ_SHOWN}"'
            def text: shown | .[0:400];
            [.live[] | .mode_reason |= text | .unit |= map(text)]
            | sort_by(.since)' <<<"$found" 2>/dev/null)"; then
    _queue_announce "WARNING: there may be a run waiting for the host-wide bar lock, and checking for it failed"
    echo '[]'
    return 0
  fi
  if [ "$unreadable" != "0" ]; then
    _queue_announce "WARNING: ${unreadable} waiting file(s) could not be read ($(_queue_state_path).waiting.*): locked but without a valid record, or not to be opened. A run may be waiting that is not shown"
  fi
  printf '%s\n' "$found"
}

# _queue_waiting_now <list> — that list, with each run's mode as it is in effect NOW.
# The mode a run recorded is out of date once what it follows from has changed:
#   - its own settings cannot change. Told not to batch, it stays serialized;
#   - the queue's `batching` can: another runner degrades the queue, or somebody resets
#     it by hand. A run that would batch is then in the mode negotiated afresh -- for
#     settings that let it batch, not for the reader's own;
#   - the platform's capabilities can too, and that is NOT looked for. A run asks the
#     platform again at the end of its wait; until then its earlier answer is the one
#     it goes by.
_queue_waiting_now() {
  local batching answer="" outdated='
    def outdated: .batches and ($batching == "unsafe" or .mode == "serialized");'
  batching="$(_queue_jq -r '.batching')"
  if jq -e --arg batching "$batching" "${outdated} any(.[]; outdated)" <<<"$1" >/dev/null; then
    local FORGE_QUEUE_BATCHING=auto _QUEUE_CONTAINMENT=throwaway-home
    if ! answer="$(_queue_resolve_mode)"; then
      answer=""
      _queue_announce "WARNING: the mode a waiting run is in could not be negotiated afresh, so the one it recorded when it began to wait is shown"
    fi
  fi
  jq -c --arg batching "$batching" --arg m "${answer%%|*}" --arg r "${answer#*|}" \
    "${outdated}"' map((if $m != "" and outdated then .mode = $m | .mode_reason = $r else . end)
                       | del(.batches))' <<<"$1"
}

# _queue_gate_set <purpose> <base> <id>... — build the prospective merged result
# for exactly this set and execute the mandatory gates against it, ONCE.
#
# Exit: 0 passed, 1 failed, 3 the set does not combine, 65 the gate exited 65
# AND the trusted bats-version-check, run under the same containment,
# corroborated it (a host configuration error — AB#661), 128 or above NOT TESTED:
# the run was interrupted (a signal, 128+n) or no longer owns the queue's
# writer lock (130), so there is no verdict and nothing may be ejected (AB#883).
# The gate's own exit status never reaches this range: _queue_gate_run maps it
# to 0, 1 or 65.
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
  local rc=0

  _queue_unit_usable "$base" "$@" || return 1
  # Ensure the gate is resolved. integrate has done so, after its last wait; the
  # direct-call tests reach here without that, so resolve on demand (idempotent).
  if [ -z "${_QUEUE_GATE_EFFECTIVE:-}" ]; then
    _queue_resolve_gate || return $?
  fi

  # Say WHAT will run before it runs. integrate already announced it in its own
  # process (the unit gate runs inside $(...), where the flag would be lost); this
  # covers the direct callers, once each run.
  _queue_announce_gate

  # The tracked gate is the host's bar: it runs only under the host-wide bar lock,
  # which the CALLER settles first (_queue_host_lock), because waiting for it can
  # release the writer lock and make this call's own arguments stale. A call path
  # that forgot is refused as "not tested", not run unserialized.
  if [ "${_QUEUE_GATE_SOURCE:-}" = "tracked" ]; then
    if [ "$_QUEUE_HOST_HELD" -ne 1 ]; then
      echo "ERROR: the tracked gate was started without settling the host-wide bar lock first (_queue_host_lock)" >&2
      return 130
    fi
    # The build, the gate and the record run with fd 9 closed, so nothing they
    # start -- the gate, anything it leaves running -- inherits the host lock and
    # keeps it held after this run lets go of it.
    ( exec 9<&-; _queue_gate_run "$purpose" "$base" "$@" ) || rc=$?
    return "$rc"
  fi
  _queue_gate_run "$purpose" "$base" "$@"
}

# _queue_writer_lock_ours — true while the integrate run this process belongs to
# still holds the queue's writer lock: the lock's owner record names this run's
# pid ($$, the same in its subshells) and that process is alive. True as well
# when no writer lock was taken at all (a direct call). A gate subshell whose
# integrate died, or whose lock was released or taken over, must not write the
# ledger: that write would race the runner that holds the lock now (AB#883 C15).
# DEFERRED: AB#1144 — passes vacuously once an INT/TERM trap has emptied _QUEUE_LOCK_DIR, and depends on the best-effort owner write.
_queue_writer_lock_ours() {
  local line=""
  [ -n "${_QUEUE_LOCK_DIR:-}" ] || return 0
  { IFS= read -r line <"${_QUEUE_LOCK_DIR}/owner"; } 2>/dev/null || return 1
  case "$line" in "pid=$$ "*) ;; *) return 1 ;; esac
  kill -0 "$$" 2>/dev/null
}

# _queue_gate_run <purpose> <base> <id>... — the body of _queue_gate_set, with the
# host bar lock already decided: build, gate, record. Same exit contract.
_queue_gate_run() {
  local purpose="$1" base="$2"; shift 2
  local work tree tip rc=0 verdict ids
  local -a srcs=()
  local id src

  for id in "$@"; do
    srcs+=("$(_queue_field "$id" source_branch)")
  done
  ids="$*"

  # ONE resolution, here, in the real repository — see § WHAT "THE BASE" IS
  # RESOLVED TO. `tip` is what the staleness check compares and what the
  # builder is handed, so they cannot disagree about which commit was gated.
  tip="$(_queue_base_tip "$base")" || return 1
  local -a build_args=()
  if [ -n "${FORGE_QUEUE_MERGE_BUILDER:-}" ]; then
    # An override owns materialisation end to end, names included: resolving
    # against this repository on its behalf would assume its sources live here.
    build_args=("$base" "${srcs[@]}")
  else
    build_args=("$tip")
    for src in "${srcs[@]}"; do
      local src_sha
      if ! src_sha="$(_queue_resolve_commit "$src")"; then
        echo "ERROR: branch '$src' does not resolve to a commit in this repository" >&2
        return 1
      fi
      build_args+=("$src_sha")
    done
  fi

  work="$(mktemp -d "${TMPDIR:-/tmp}/forge-queue-work.XXXXXX")"
  rc=0
  tree="$(_queue_build "$work" "${build_args[@]}")" || rc=$?
  if [ "$rc" -eq 3 ]; then
    rm -rf "$work"
    _queue_record_gate_if_ours "$purpose" "$ids" "$base" "$tip" "unmergeable" || return 130
    _queue_announce "unit [${ids}] does not combine onto '${base}'"
    return 3
  fi
  if [ "$rc" -ne 0 ] || [ -z "$tree" ] || [ ! -d "$tree" ]; then
    rm -rf "$work"
    echo "ERROR: could not build the prospective merged result for [${ids}] onto '${base}'" >&2
    return 1
  fi

  _queue_announce_gate
  _queue_announce "gating [${ids}] against the prospective merge of '${base}'@$(_queue_shown "$tip") (${purpose})"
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
    chome="$(mktemp -d "${TMPDIR:-/tmp}/forge-queue-chome.XXXXXX")" || {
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
  # The gate's complete environment, built once so the corroboration below runs
  # with EXACTLY the same one (AB#661): scrubbed allowlist, then containment (its
  # HOME overrides), then the queue's own FORGE_QUEUE_* values.
  local -a gate_env=("${_QUEUE_GATE_ENV[@]}")
  if [ "${#_contain_env[@]}" -gt 0 ]; then gate_env+=("${_contain_env[@]}"); fi
  gate_env+=(
    "FORGE_QUEUE_UNIT=$ids"
    "FORGE_QUEUE_BASE=$base"
    "FORGE_QUEUE_GATED_TIP=$tip"
    "FORGE_QUEUE_TREE=$tree"
    "FORGE_QUEUE_REPO=$gate_repo"
    "FORGE_QUEUE_IN_GATE=1"
  )
  # The host bar lock is held for this gate -- by _queue_host_lock (tracked gate:
  # acquiring exports VBAR_LOCK_HELD=1), or by an ancestor bar this queue runs
  # inside -- so a bar inside the gate must not wait on it: it would be waiting
  # on itself. Appended LAST, so FORGE_QUEUE_GATE_ENV cannot override it. Not
  # held (a custom gate, no ancestor): the gate is not told so, and a bar it runs
  # takes the lock itself.
  if [ "${VBAR_LOCK_HELD:-}" = "1" ]; then gate_env+=("VBAR_LOCK_HELD=1"); fi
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
    # DEFERRED: AB#732 — gate resolves env/bash/bats via the operator PATH from the tree cwd; pass absolute-only PATH entries and /usr/bin/env by path.
    cd "$tree" || exit 1
    env -i "${gate_env[@]}" \
      ${_contain_cmd[@]+"${_contain_cmd[@]}"} \
      bash -c "${_QUEUE_GATE_EFFECTIVE}"
  ) >&2 || rc=$?

  # Exit 65 from the gate is the gate saying the HOST cannot run it (a missing or
  # mismatched pinned tool — AB#661), not that the change is red. Recording it as
  # `fail` would let attribution eject a good change for a host fault — the
  # false-negative class AB#594 already hit once. But the gate ran the merged
  # tree's code, so its 65 is a CLAIM: it is honoured only when the trusted copy
  # of the bar, run outside the tree under the SAME environment and containment
  # (same throwaway HOME, same sandbox), corroborates it. Uncorroborated, it is an
  # ordinary failure (exit 1), exactly as before AB#661. The throwaway HOME and
  # the tree are removed only after that, so both runs see the same state.
  if [ "$rc" -eq 65 ] && ! _queue_corroborate_config_error "$gate_repo" \
       "${gate_env[@]}" -- ${_contain_cmd[@]+"${_contain_cmd[@]}"}; then
    rc=1
  fi
  rm -rf "$work"
  [ -n "$chome" ] && rm -rf "$chome"
  case "$rc" in
    0)  verdict="pass" ;;
    65) verdict="config-error" ;;
    *)  verdict="fail" ;;
  esac
  _queue_record_gate_if_ours "$purpose" "$ids" "$base" "$tip" "$verdict" || return 130
  if [ "$rc" -eq 0 ]; then
    # The GATED TIP goes back to the caller on stdout. The staleness check must
    # compare the base's tip now against the base this tree was actually built
    # on — not against a separate reading taken before the build, which can
    # already have been overtaken by the time the build resolved it.
    printf '%s\n' "$tip"
    return 0
  fi
  [ "$rc" -eq 65 ] && return 65
  return 1
}

# _queue_corroborate_config_error <trusted-repo> <NAME=VALUE>... -- [<contain-cmd>...]
# — return 0 when the TRUSTED bar's own version check, run from the trusted
# worktree (never the merged tree) with the gate's exact environment and under
# the gate's containment command (sandbox-exec when the gate used it), also exits
# 65; 1 otherwise. The two runs differ only in cwd and in the command. A gate
# exit 65 that this does not corroborate — the check passes, the trusted bar is
# absent, or the check exits anything else — is not a host fault the queue can
# verify, so it is treated as a failed gate. The check's output (it names the pin
# VALUE and the absolute file it came from) is echoed, so an operator sees
# exactly which pin the host was held to.
# DEFERRED: AB#725 — the trusted copy and the host state it runs against are the
# reference here, so state written by an earlier gate run — a pin or bar edited
# in the trusted worktree, a binary planted on a PATH directory — still
# corroborates (the operator sees the pin value and file below; AB#725 owns it).
# DEFERRED: AB#732 — corroboration reuses the gate's throwaway HOME (state from the SAME run); use a fresh seeded HOME.
_queue_corroborate_config_error() {
  local repo="$1" bar out="" crc=0
  shift
  local -a cenv=() ccmd=()
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do cenv+=("$1"); shift; done
  if [ "$#" -gt 0 ]; then shift; fi
  if [ "$#" -gt 0 ]; then ccmd=("$@"); fi
  bar="${repo}/scripts/drain/verification-bar.sh"
  if [ -z "$repo" ] || [ ! -f "$bar" ]; then
    _queue_announce "the gate exited 65, but there is no trusted bar to corroborate a host fault with (${bar}) — treated as a FAILED gate"
    return 1
  fi
  out="$(cd "$repo" && env -i "${cenv[@]}" ${ccmd[@]+"${ccmd[@]}"} \
           bash "$bar" bats-version-check 2>&1)" || crc=$?
  if [ "$crc" -eq 65 ]; then
    _queue_announce "the gate's exit 65 is CORROBORATED by the trusted ${bar} bats-version-check:"
    printf '%s\n' "$out" | sed 's/^/      /' >&2
    return 0
  fi
  _queue_announce "the gate exited 65, but the trusted ${bar} bats-version-check exits ${crc} on this host — not a host fault the queue can verify; treated as a FAILED gate"
  return 1
}

# _queue_gate_config_error <id>... — the loud stop for a gate that exited 65.
_queue_gate_config_error() {
  _queue_announce "gate configuration error — nothing ejected, fix the host and re-run"
  _queue_announce "the mandatory gate exited 65 for [$*] and the trusted bats-version-check agrees: the HOST cannot run the bar (see above); [$*] stays queued and no outcome was recorded against it"
}

# _queue_stop_config_error <mode> <landed> <dry_run> <ejected> <id>... — end an
# integrate run on a corroborated gate configuration error: announce it, release
# the lock, and print the same machine-readable summary a finished run prints,
# flagged `config_error: true`. The caller returns 65.
_queue_stop_config_error() {
  local mode="$1" landed="$2" dry="$3" ej="$4"; shift 4
  _queue_gate_config_error "$@"
  _queue_unlock
  local remaining
  remaining="$(_queue_jq -r '.entries | length')"
  jq -n --arg m "$mode" --argjson l "$landed" --argjson d "$dry" \
        --argjson e "$ej" --argjson r "$remaining" \
    '{mode:$m, landed:$l, dry_run:$d, ejected:$e, queued:$r, config_error:true}'
}

# _queue_stop_interrupted <code> <mode> <landed> <dry_run> <ejected> <id>... — end
# an integrate run whose gate set came back NOT TESTED (128 or above, AB#883): an
# interrupt (often during the unbounded wait for the host bar lock), or the run
# no longer owning its writer lock, or unable to re-take it after that wait
# (AB#957). Like the 65 path, nothing is ejected: the unit goes back to queued --
# written only while this run still owns the writer lock, since an INT/TERM trap
# may already have released it -- and no outcome or verdict is recorded against
# it. (A unit is marked integrating only AFTER the wait for the host lock, so one
# interrupted there is still queued with nothing written.) The summary is flagged
# `interrupted: true`; the caller returns <code>.
# DEFERRED: AB#1144 — decide "not tested" from the queue's own observation, not a gate-reachable exit status (a red gate can re-queue itself).
_queue_stop_interrupted() {
  local code="$1" mode="$2" landed="$3" dry="$4" ej="$5"; shift 5
  if [ -n "${_QUEUE_LOCK_DIR:-}" ] && _queue_writer_lock_ours; then
    _queue_unless_signaled _queue_mark queued "$@" || true
  else
    # Not ours (any more): never remove another runner's lock on the way out.
    _QUEUE_LOCK_DIR=""
  fi
  _queue_announce "interrupted (exit ${code}) before a verdict — [$*] was NOT tested and NOTHING was ejected; this run left it queued with no outcome recorded. Re-run integrate."
  _queue_unlock
  local remaining
  remaining="$(_queue_jq -r '.entries | length')"
  jq -n --arg m "$mode" --argjson l "$landed" --argjson d "$dry" \
        --argjson e "$ej" --argjson r "$remaining" \
    '{mode:$m, landed:$l, dry_run:$d, ejected:$e, queued:$r, interrupted:true}'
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

# _queue_record_gate_if_ours <args of _queue_record_gate> — record the verdict
# only while this run still holds the writer lock (_queue_writer_lock_ours);
# otherwise say so and return 1, and the caller returns "not tested" (130). The
# run that started the gate is gone or has lost its lock, so nobody may act on
# this verdict, and writing the ledger would race the lock's current holder.
_queue_record_gate_if_ours() {
  if ! _queue_writer_lock_ours; then
    _queue_announce "the gate for [$2] finished '$5', but this run no longer holds the queue's writer lock (its integrate died, or the lock was released or taken over) — the verdict is NOT recorded and NOT acted on"
    return 1
  fi
  _queue_record_gate "$@"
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
# _QUEUE_EJECTED counts what THIS run ejected, where it happens. The queue's depth
# before and after cannot say it: other runners offer and integrate changes while
# this one waits for the host-wide bar lock (AB#957).
_QUEUE_EJECTED=0
_queue_eject() {
  local id="$1" reason="$2" wi shown
  wi="$(_queue_field "$id" work_item)"
  _queue_update '
      .entries  = [.entries[] | select(.id != $id)]
    | .outcomes += [{id:$id, work_item:$wi, outcome:"rejected", reason:$r, at:$at}]' \
    --arg id "$id" --arg wi "$wi" --arg r "$reason" --arg at "$(_queue_now)" || return 1
  _QUEUE_EJECTED=$((_QUEUE_EJECTED + 1))
  shown="$(_queue_shown "$wi")"
  _queue_announce "EJECTED ${id}${shown:+ (${shown})} — ${reason}"
  _queue_announce "${shown:-that change} is NOT delivered: integration rejected it. Record the rejection and the reason against the work item."
  jq -n --arg id "$id" --arg wi "$wi" --arg r "$reason" \
    '{id:$id, work_item:$wi, outcome:"rejected", reason:$r}'
  return 0
}

_queue_finish() {
  local id="$1" outcome="$2" detail="$3" wi shown
  wi="$(_queue_field "$id" work_item)"
  _queue_update '
      .entries  = [.entries[] | select(.id != $id)]
    | .outcomes += [{id:$id, work_item:$wi, outcome:$o, reason:$r, at:$at}]' \
    --arg id "$id" --arg wi "$wi" --arg o "$outcome" --arg r "$detail" \
    --arg at "$(_queue_now)" || return 1
  shown="$(_queue_shown "$wi")"
  _queue_announce "${outcome} ${id}${shown:+ (${shown})} — ${detail}"
  return 0
}

# -----------------------------------------------------------------------------
# Attribution
# -----------------------------------------------------------------------------

# _queue_snapshot <id>... — these entries as they are queued, in queue order, as
# JSON. Without `state`, which only says whether somebody is working on them.
_queue_snapshot() {
  _queue_jq -c --argjson ids "$(_queue_ids_json "$@")" \
    '[.entries[] | .id as $i | select($ids | index($i)) | del(.state)]'
}

# _queue_unchanged <snapshot> — true while those entries are all still queued, as
# they were and in the same order. Entries offered since do not matter.
_queue_unchanged() {
  _queue_jq -e --argjson was "$1" \
    '($was | map(.id)) as $ids
     | [.entries[] | .id as $i | select($ids | index($i)) | del(.state)] == $was' >/dev/null
}

# _queue_last_gated_tip — the base tip of the newest ledger record. Read while the
# writer lock is still held from that gate, so the record is this run's own.
_queue_last_gated_tip() {
  _queue_jq -r '.gate_runs[-1].base_tip // ""'
}

# _queue_regate <snapshot> <base> <id>... — one narrowing re-gate, under the
# host-wide bar lock. The exit contract of _queue_gate_set, plus 75: the entries
# under suspicion (<snapshot>), or the gate, changed while this waited, and nothing
# was gated.
_queue_regate() {
  local snap="$1" base="$2" rc=0
  shift 2
  _queue_host_lock "$@" || return $?
  if [ "$_QUEUE_GATE_CHANGED" -eq 1 ]; then
    _queue_host_unlock
    _queue_announce "the batch failed the previous gate, which says nothing about its halves under this one — the narrowing stops, and the next unit is selected from the queue as it is now"
    return 75
  fi
  if [ "$_QUEUE_RELOCKED" -eq 1 ] && ! _queue_unchanged "$snap"; then
    _queue_host_unlock
    _queue_announce "the failing batch changed in the queue while this run waited for the host-wide bar lock — the narrowing stops, and the next unit is selected from the queue as it is now"
    return 75
  fi
  # >/dev/null: a passing gate prints the tip it gated on, and attribution is
  # called from integrate's own stdout path — that JSON result is the caller's
  # machine-readable answer and nothing else may land in it.
  _queue_gate_set attribution "$base" "$@" >/dev/null || rc=$?
  _queue_host_unlock
  # Told to stop during that gate: the writer lock is gone, so nothing is concluded
  # from the verdict, neither an ejection nor a degradation.
  [ "$_QUEUE_SIGNALED" -eq 0 ] || return "$_QUEUE_SIGNALED"
  return "$rc"
}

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
#
# A re-gate that exits 65 (gate configuration error, AB#661) STOPS the narrowing:
# a host that cannot run the bar says nothing about either half, so blaming the
# half it happened on would eject an innocent. It sets _QUEUE_GATE_CONFIG_ERROR
# rather than returning non-zero, so integrate's `set -e` semantics around this
# call are unchanged; integrate reads the flag and exits 65.
#
# A re-gate that comes back NOT TESTED (128 or above: interrupted, or the run
# lost its writer lock -- AB#883) stops it the same way, through
# _QUEUE_GATE_INTERRUPTED: no verdict says nothing about either half.
#
# Each re-gate may have to wait for the host-wide bar lock, and the writer lock is
# released while it does (AB#957), so another integrate can work on the very
# entries being narrowed. What is concluded stays sound because:
#   - an EJECTION follows the gate of exactly that one change, with the writer lock
#     held from before that gate until the ejection is recorded;
#   - the entries under suspicion are compared after every such wait. If any was
#     merged, ejected or offered anew, the narrowing stops there and integrate
#     selects again (_queue_regate, 75). So it does when the gate is another one;
#   - "every subset passed, so it is an interaction" is only concluded when they
#     passed on the base the batch failed on.
# Two integrates may still narrow the same failed batch side by side. That costs
# gate runs, never a wrong or a second outcome: the first to eject or merge changes
# the entries, and the other stops.
_QUEUE_GATE_CONFIG_ERROR=0
_QUEUE_GATE_INTERRUPTED=0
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

  local snap failed_tip left_tip releases="$_QUEUE_RELEASES"
  snap="$(_queue_snapshot "$@")"
  failed_tip="$(_queue_last_gated_tip)"

  local half=$(( n / 2 ))
  local -a left=() right=()
  local i=1
  for id in "$@"; do
    if [ "$i" -le "$half" ]; then left+=("$id"); else right+=("$id"); fi
    i=$((i + 1))
  done

  _queue_announce "batch of ${n} failed — narrowing to attribute it (${#left[@]} then ${#right[@]})"

  rc=0
  _queue_regate "$snap" "$base" "${left[@]}" || rc=$?
  if [ "$rc" -eq 75 ]; then return 0; fi
  if [ "$rc" -eq 65 ]; then _QUEUE_GATE_CONFIG_ERROR=1; return 0; fi
  if [ "$rc" -ge 128 ]; then _QUEUE_GATE_INTERRUPTED="$rc"; return 0; fi
  if [ "$rc" -ne 0 ]; then
    _queue_attribute "$base" "$rc" "${left[@]}"
    return 0
  fi
  left_tip="$(_queue_last_gated_tip)"
  rc=0
  _queue_regate "$snap" "$base" "${right[@]}" || rc=$?
  if [ "$rc" -eq 75 ]; then return 0; fi
  if [ "$rc" -eq 65 ]; then _QUEUE_GATE_CONFIG_ERROR=1; return 0; fi
  if [ "$rc" -ge 128 ]; then _QUEUE_GATE_INTERRUPTED="$rc"; return 0; fi
  if [ "$rc" -ne 0 ]; then
    _queue_attribute "$base" "$rc" "${right[@]}"
    return 0
  fi

  # Another runner may have moved the base while this one waited. Then the subsets
  # passed on something other than what the batch failed on, which shows no
  # interaction — and a degradation stays until someone resets it by hand.
  if [ "$_QUEUE_RELEASES" -ne "$releases" ]; then
    if [ "$left_tip" != "$failed_tip" ] || [ "$(_queue_last_gated_tip)" != "$failed_tip" ]; then
      _queue_announce "'${base}' advanced while this run waited for the host-wide bar lock — the narrowed subsets passed on another base than the batch failed on, so nothing is concluded from them and the unit is gated again"
      return 0
    fi
  fi

  rc=0
  _queue_unless_signaled _queue_degrade "the failing batch could not be attributed to one change — every narrowed subset passed on its own, so the failure is an interaction between changes" || rc=$?
  if [ "$rc" -ge 128 ]; then _QUEUE_GATE_INTERRUPTED="$rc"; return 0; fi
  return "$rc"
}

# -----------------------------------------------------------------------------
# Landing
# -----------------------------------------------------------------------------

# _queue_land_entry <id> <mode> <base> — land one member of a gated unit.
#
# It RE-READS the proposal first. Everything the gate proved is a statement
# about a specific change going onto a specific base, and both of those are the
# code host's to change after the change was queued: a proposal retargeted from
# `main` to `release` between enqueue and landing would be merged, on the
# strength of a gate run against a base it is no longer going anywhere near.
# Neither refusal is a crash — the entry is ejected with the reason, like any
# other change the queue declines to merge.
#
# A refusal that belongs to the queue rather than to the port prints
# `refused:<reason>` on stdout and returns 3; the caller ejects with that
# reason verbatim.
_queue_land_entry() {
  local id="$1" mode="$2" base="$3" strategy out rc=0
  local prop state target

  # No-write mode is resolved first, exactly as the port resolves it first in
  # land_proposal: a run with no platform identity cannot READ (a read is not
  # fakeable, so the port refuses it), and it will not WRITE either. There is
  # no retarget to protect against when nothing is going to merge, and turning
  # "we cannot re-read this" into an ejection would report a change as
  # REJECTED BY INTEGRATION because the operator had no credential.
  if _adapter_is_nowrite; then
    prop=""
  else
    prop="$(get_proposal "$id")" || rc=$?
    if [ "$rc" -ne 0 ]; then
      printf 'refused:%s\n' "the proposal could not be re-read at landing time, so what it would merge into is unknown"
      return 3
    fi
    state="$(jq -r '.state // ""' <<<"$prop" 2>/dev/null || echo "")"
    target="$(jq -r '.target_branch // ""' <<<"$prop" 2>/dev/null || echo "")"
    if [ "$state" != "open" ]; then
      printf 'refused:%s\n' "it is '$(_queue_shown "${state:-unknown}")' on the platform, not open, since it was queued"
      return 3
    fi
    if [ "$target" != "$base" ]; then
      printf 'refused:%s\n' "it was retargeted from '${base}' to '$(_queue_shown "${target:-unknown}")' after it was gated, so the gate result is about a base it is no longer merging into"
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

  _QUEUE_SIGNALED=0   # not an earlier run's, in the same (sourced) shell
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
        refusal="the proposal is '$(_queue_shown "${state:-unknown}")', not open"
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
        *) refusal="its review verdict '$(_queue_shown "$verdict")' is not one this queue understands, and an unrecognised verdict is not an approval" ;;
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
  target="$(_queue_shown "$target")"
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
  local mode="" reason="" rc=0 in_flight waiting
  # The RECORDED mode is authoritative only while an integration is in flight —
  # that is the mode actually in effect, degradations included. Once the run is
  # over, reporting the recorded value would answer a question about the past
  # with the confidence of the present, so the mode is resolved fresh.
  # A run WAITING for the host-wide bar lock is in flight too, in the mode it recorded
  # when it began to wait, unless that is out of date by now (_queue_waiting_now). With
  # several of them each has its own, in `waiting`, and `mode` is that of the one
  # waiting longest.
  waiting="$(_queue_waiting)"
  if [ "$waiting" != "[]" ]; then
    waiting="$(_queue_waiting_now "$waiting")" || return 1
  fi
  in_flight="$(_queue_jq -r '[.entries[] | select(.state == "integrating")] | length')"
  if [ "$in_flight" != "0" ]; then
    mode="$(_queue_jq -r '.mode')"
    reason="$(_queue_jq -r '.mode_reason')"
  elif [ "$waiting" != "[]" ]; then
    mode="$(jq -r '.[0].mode' <<<"$waiting")"
    reason="$(jq -r '.[0].mode_reason' <<<"$waiting")"
  fi
  if [ -z "$mode" ]; then
    local answer
    answer="$(_queue_resolve_mode)" || rc=$?
    [ "$rc" -ne 0 ] && return "$rc"
    mode="${answer%%|*}"
    reason="${answer#*|}"
  fi
  # The list as a file: a crafted one can be longer than an argument may be.
  _queue_jq --arg m "$mode" --arg r "$reason" --slurpfile waiting <(printf '%s' "$waiting") \
    "${_QUEUE_JQ_SHOWN}"'
     {mode: $m,
      mode_reason: $r,
      batching: .batching,
      batching_reason: .batching_reason,
      depth: (.entries | length),
      entries: [.entries | to_entries[] | {position: (.key + 1)} + (.value | {id, work_item, target_branch, state})],
      waiting: $waiting[0],
      gate_executions: (.gate_runs | length)}
     | quiet_all'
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
  _queue_jq "${_QUEUE_JQ_SHOWN}"' .outcomes | quiet_all'
}

# integrate — drain the queue.
integrate() {
  local max_batch="${FORGE_QUEUE_MAX_BATCH:-8}" rc=0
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
  # Per-run state, before the first lock: its handlers are what sets this one.
  _QUEUE_SIGNALED=0
  _queue_lock || return 1
  _queue_init || { _queue_unlock; return 1; }
  # Again: the first time was to fail before waiting, and the wait for the lock can
  # outlast a whole gate of another runner, which may have landed a new one (AB#957).
  _queue_resolve_gate || { rc=$?; _queue_unlock; return "$rc"; }

  # Per-run state: a flag left set by an earlier integrate in the same (sourced)
  # shell must not turn this run's ordinary failure into a config error, and the
  # gate is announced once per RUN.
  _QUEUE_GATE_CONFIG_ERROR=0
  _QUEUE_GATE_INTERRUPTED=0
  _QUEUE_GATE_ANNOUNCED=0
  _QUEUE_EJECTED=0

  local mode landed=0 dry_run=0 rounds=0 max_rounds="${FORGE_QUEUE_MAX_ROUNDS:-200}"

  # No-write is resolved and ANNOUNCED before anything runs, for the same
  # reason the port resolves it first: a run that gates honestly and lands
  # nothing must not look like a run that landed everything.
  _forge_require_adapter _adapter_is_nowrite || { _queue_unlock; return $?; }
  if _adapter_is_nowrite; then
    _queue_announce "the forge adapter is in no-write mode — the mandatory gates will run, and NOTHING will be landed"
  fi

  mode="$(_queue_unless_signaled _queue_set_mode)" || {
    rc=$?
    _queue_unlock
    if [ "$rc" -lt 128 ]; then return 1; fi
    _queue_announce "interrupted (exit ${rc}) before a change was selected — nothing was tested. Re-run integrate."
    return "$rc"
  }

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
    mode="$(_queue_shown "$(_queue_jq -r '.mode')")"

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

    # Announced HERE, in this process: the unit's gate set runs inside $(...),
    # where the "already announced" flag would be lost and every unit would
    # repeat it (AB#883 R15/C14). Before the wait below, so that a reader knows
    # what is waiting.
    _queue_announce_gate

    # The host-wide bar lock, BEFORE the unit is claimed or its tree is built. If
    # it was busy, the writer lock was released during the wait and this selection
    # is stale: other runners may have offered, merged or ejected changes. Select
    # again, now with both locks held (the call here then returns at once). That
    # is not another round: nothing was gated in this one.
    rc=0
    _queue_host_lock "${unit[@]}" || rc=$?
    if [ "$rc" -ne 0 ]; then
      _queue_stop_interrupted "$rc" "$mode" "$landed" "$dry_run" "$_QUEUE_EJECTED" "${unit[@]}"
      return "$rc"
    fi
    if [ "$_QUEUE_RELOCKED" -eq 1 ]; then
      rounds=$((rounds - 1))
      continue
    fi

    rc=0
    _queue_unless_signaled _queue_mark integrating "${unit[@]}" || rc=$?
    if [ "$rc" -ge 128 ]; then
      _queue_stop_interrupted "$rc" "$mode" "$landed" "$dry_run" "$_QUEUE_EJECTED" "${unit[@]}"
      return "$rc"
    elif [ "$rc" -ne 0 ]; then
      _queue_unlock
      return "$rc"
    fi

    # The gated tip comes OUT of the gate run. Taking a separate reading before
    # it and comparing against that compared the wrong operand: the base can
    # move between that reading and the one the build resolves, and then the
    # check is about a tip nothing was ever gated on — reporting a stale base
    # for a unit that was gated on the current one, and re-gating for nothing.
    rc=0
    local gated_tip=""
    gated_tip="$(_queue_gate_set unit "$base" "${unit[@]}")" || rc=$?
    # At once: a detached child of what follows (git's background maintenance after
    # a fetch) must not inherit the host lock, and no other bar should wait for the
    # landing. The writer lock stays held, so the verdict can still be acted on.
    _queue_host_unlock

    # 128 or above = NOT TESTED (AB#883): interrupted, or this run lost its writer
    # lock. No verdict exists, so nothing is ejected: re-queue and stop, like 65.
    if [ "$rc" -ge 128 ]; then
      _queue_stop_interrupted "$rc" "$mode" "$landed" "$dry_run" "$_QUEUE_EJECTED" "${unit[@]}"
      return "$rc"
    fi

    # Gate exit 65 = the host cannot run the bar (AB#661): a configuration
    # error, never an ejection. _queue_gate_set returns 65 only when the trusted
    # bats-version-check corroborated it. The unit goes back to queued untouched
    # and the run stops — re-gating on the same host would only fail the same way.
    if [ "$rc" -eq 65 ]; then
      _queue_mark queued "${unit[@]}"
      _queue_stop_config_error "$mode" "$landed" "$dry_run" "$_QUEUE_EJECTED" "${unit[@]}"
      return 65
    fi

    if [ "$rc" -ne 0 ]; then
      _queue_mark queued "${unit[@]}"
      _queue_attribute "$base" "$rc" "${unit[@]}"
      if [ "$_QUEUE_GATE_CONFIG_ERROR" -eq 1 ]; then
        _queue_stop_config_error "$mode" "$landed" "$dry_run" "$_QUEUE_EJECTED" "${unit[@]}"
        return 65
      fi
      if [ "$_QUEUE_GATE_INTERRUPTED" -ne 0 ]; then
        rc="$_QUEUE_GATE_INTERRUPTED"
        _queue_stop_interrupted "$rc" "$mode" "$landed" "$dry_run" "$_QUEUE_EJECTED" "${unit[@]}"
        return "$rc"
      fi
      continue
    fi

    # A pass against a base that has since moved is a pass against something
    # that is not what will merge. It is discarded, not reused.
    local tip_after
    tip_after="$(_queue_base_tip "$base")" || { _queue_unlock; return 1; }
    if [ "$tip_after" != "$gated_tip" ]; then
      _queue_announce "'${base}' advanced from $(_queue_shown "$gated_tip") to $(_queue_shown "$tip_after") while [${_QUEUE_UNIT_IDS}] was gating"
      _queue_announce "that result was against a stale base and is NOT sufficient to merge — re-gating against the new base"
      _queue_mark queued "${unit[@]}"
      continue
    fi

    # The unit passed against what will actually merge. Land its members in
    # queue order — one gate execution, N merges, which is what batching buys.
    local failed=0 id out
    for id in "${unit[@]}"; do
      rc=0
      out="$(_queue_land_entry "$id" "$mode" "$base")" || rc=$?
      if [ "$rc" -ne 0 ]; then
        # A refusal the QUEUE made (the proposal changed under it) carries its own
        # reason and is authoritative — eject it.
        case "$out" in
          refused:*)
            _queue_eject "$id" "${out#refused:}" >/dev/null
            failed=1; break ;;
        esac
        # Otherwise the port declined OR the land was INTERRUPTED after the platform
        # already merged: a killed integrate (signal/timeout) can complete the merge
        # on the forge yet exit non-zero, and recording that as "rejected"
        # contradicts the platform — which is the truth (docs/forge-port.md § the
        # landing gate). RECONCILE before ejecting: re-read the proposal; if it is
        # actually merged, record merged, not rejected (AB#625). get_proposal
        # failing leaves the state empty, which falls through to the honest eject.
        # Only the contract's terminal success state is reconciled: get_proposal's
        # vocabulary is draft|open|merged|closed (docs/forge-port.md § get_proposal),
        # so `merged` is the sole platform truth that proves the land completed. The
        # native-queue "interrupted after enqueue" case cannot be reconciled through
        # this signal — a PR handed to a native merge queue still reads `open`, not a
        # distinct state — and is filed as its own follow-up (needs a real in-queue
        # read + a contract change), not faked here against a mock-only value (AB#625).
        local _recon_state=""
        _recon_state="$(get_proposal "$id" 2>/dev/null | jq -r '.state // ""' 2>/dev/null)" || _recon_state=""
        if [ "$_recon_state" = "merged" ]; then
          _queue_announce "land of ${id} exited ${rc}, but the platform shows it MERGED — recording merged, not rejected (an interrupted land after the merge completed; AB#625)"
          _queue_finish "$id" "merged" "landed on '${base}' — reconciled: the land exited ${rc} but the platform shows the proposal merged"
          landed=$((landed + 1)); continue
        fi
        _queue_eject "$id" "the forge port refused to land it (exit ${rc}) after it passed the mandatory gates" >/dev/null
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
  _queue_announce "integration finished in mode '${mode}': ${landed} landed, ${dry_run} announced-only (no-write), ${_QUEUE_EJECTED} ejected, ${remaining} still queued"
  jq -n --arg m "$mode" --argjson l "$landed" --argjson d "$dry_run" \
        --argjson e "$_QUEUE_EJECTED" --argjson r "$remaining" \
    '{mode:$m, landed:$l, dry_run:$d, ejected:$e, queued:$r}'
  # An ejection is not a crash, but it is NOT success either: the caller has a
  # work item to write back as rejected, and a 0 here would let it skip that.
  if [ "$_QUEUE_EJECTED" -gt 0 ]; then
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
