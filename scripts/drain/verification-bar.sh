#!/usr/bin/env bash
#
# verification-bar.sh — the drain's HOST-VALID mandatory bar.
#
# The integration queue runs FORGE_QUEUE_GATE on the machine performing the
# integration and takes its exit status at face value: a gate that cannot run
# on this host reads as a change that FAILED the bar and is ejected as a false
# negative (change-flow.md § The integration queue). `bats --jobs N` is exactly
# such a trap — it needs GNU `parallel`, and on a host without it bats-core
# fails closed (0 tests, exit 1). The AB#516/AB#529 dogfood ejected a good
# change for precisely this reason (AB#594).
#
# So the parallelism spelling is not hard-coded: this script asks the host
# whether `parallel` exists and selects `bats --jobs N` or serial `bats`
# accordingly. Everything else mirrors the CI bar (.github/workflows/ci.yml):
# lint, config validation, then the requirement and harness suites, with the
# real-tree board-adapter writers (req-286/req-323) kept in their own serial
# step (their fixtures write into the real scripts/boards/). The gitleaks
# secret-scan CI steps are deliberately NOT duplicated here: they run in the
# required `quality` check independently of FORGE_QUEUE_GATE, and (like the
# drain's own 2d/2f bar) secret scanning was never part of this gate.
#
# Usage:
#   bash scripts/drain/verification-bar.sh [run [REPO]]   # run the bar (default)
#   bash scripts/drain/verification-bar.sh run-clean [REPO] # run the bar in a
#                                                         # throwaway clone with
#                                                         # ambient core.hooksPath
#                                                         # neutralised (AB#594)
#   bash scripts/drain/verification-bar.sh bats-jobs-args # print the bats
#                                                         # parallelism args it
#                                                         # would use on THIS host
#   bash scripts/drain/verification-bar.sh bats-version-check # assert this host's
#                                                         # bats is the pinned one
#                                                         # (exit 65 if not)
#
# Version-hermetic for BATS (AB#661): before anything runs (`run`, `run-clean`),
# the bar asserts that `bats --version` is exactly BATS_PINNED from
# scripts/lint-shell.sh -- the line CI and the release job install from -- so
# the bar, the queue gate and CI run the same bats. A missing or different bats
# is a CONFIGURATION error, exit 65; the integration queue re-runs this check
# from its trusted copy to corroborate a gate's 65 and then leaves the change
# queued instead of ejecting it. The scope is bats only: a shellcheck version
# skew is still just a local WARNING from lint-shell.sh (fatal only in CI), so
# lint results can still diverge from CI's (the AB#627 class) and such a
# divergence is a normal failure, not a 65.
#
# Exit codes: 0 green; 65 ONLY from _vbar_assert_bats_version (pin unreadable,
# bats missing or not the pin); 1 for any failing bar step -- the steps run code
# from the tree under test, and a tree must not be able to dress its own red up
# as a host fault (see _vbar_step); 66 run-clean was given a path that is not a
# git worktree; 73 run-clean could not create its temp dir or clone; 75 gave up
# waiting for the host-wide bar lock (only with VBAR_LOCK_MAX_POLLS set, AB#883);
# 130/143 interrupted; 64 usage.
#
# One bar per host (AB#883): `run` and `run-clean` take a host-wide lock before
# any suite and wait for a bar already running anywhere on this machine -- see
# § Host-wide serialization below.
#
# `run` executes in REPO (default: $PWD), which is what lets it be the queue
# gate — the queue invokes it with the working directory set to the prospective
# merged tree. The tracked default (scripts/queue-gate.json) already does that
# from the TRUSTED worktree, so nothing needs setting. Overriding the gate
# (FORGE_QUEUE_GATE) is an OPERATOR step in their own terminal, never an agent's:
# an export does not persist across the agent's Bash calls, and the
# runtime-currency hook refuses a gate-steering prefix on the integrate. An
# override must point at the bar by ABSOLUTE path from your own worktree, never a
# relative one (which would run the merged tree's own copy of this bar — AB#594
# F1, change-flow.md § The integration queue):
#
#   export FORGE_QUEUE_GATE="bash \"$(git rev-parse --show-toplevel)/scripts/drain/verification-bar.sh\""
#   bash scripts/forge/queue.sh integrate
#
set -euo pipefail

# _vbar_bats_args — echo the bats parallelism arguments that are VALID on this
# host, and nothing (serial) when they are not. Kept tiny and side-effect-free
# so it is unit-testable on its own (the `bats-jobs-args` subcommand).
_vbar_bats_args() {
  if command -v parallel >/dev/null 2>&1; then
    local n
    n="$(getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)"
    printf -- '--jobs %s --no-parallelize-within-files' "$n"
  fi
  # No `parallel`: print nothing, so the caller runs bats serially.
}

# This script's own directory. The pin is read relative to IT, not to the repo
# being gated: as the queue gate the bar runs from the TRUSTED worktree
# (FORGE_QUEUE_REPO) with cwd in the untrusted merged tree, and the tree must not
# get to choose which bats judges it. Resolved at load time (before any cd) and
# with parameter expansion, not `dirname`, so a minimal-PATH caller still works.
# A BASH_SOURCE without a slash is a file bash opened from $PWD (one it found on
# PATH is reported with its full path). `CDPATH=` keeps an exported CDPATH from
# redirecting the cd (and from making cd print the directory into the captured
# value -- a spurious 65).
case "${BASH_SOURCE[0]}" in
  */*) _VBAR_DIR="$(CDPATH='' cd -- "${BASH_SOURCE[0]%/*}" && pwd)" ;;
  *)   _VBAR_DIR="$(CDPATH='' cd -- . && pwd)" ;;
esac

# _vbar_pin_file — the CANONICAL (symlink-free, `pwd -P`) absolute path of the
# file the pin is read from, so the path an operator is shown is the same however
# the bar was reached (e.g. /var vs /private/var on macOS).
_vbar_pin_file() {
  local d
  d="$(CDPATH='' cd -- "${_VBAR_DIR}/.." 2>/dev/null && pwd -P)" || d="${_VBAR_DIR}/.."
  printf '%s/lint-shell.sh' "$d"
}

# _vbar_pinned_bats — BATS_PINNED from scripts/lint-shell.sh, read with the SAME
# sed expression the workflows' "Install pinned bats" step uses.
_vbar_pinned_bats() {
  sed -n 's/^BATS_PINNED="\(.*\)"/\1/p' "$(_vbar_pin_file)" 2>/dev/null
}

# _vbar_assert_bats_version — return 0 when `bats --version` is exactly the pin;
# otherwise print a CONFIGURATION ERROR naming both versions, the pin's source
# file and the fix, and return 65. Never treated as a failed change (AB#661).
# The pin VALUE and the absolute FILE it came from are always printed, so an
# operator can see a wrong pin (e.g. "6.6.6") in the trusted copy for what it is.
_vbar_assert_bats_version() {
  local pin have="" pinfile
  pinfile="$(_vbar_pin_file)"
  pin="$(_vbar_pinned_bats)"
  if [ -z "$pin" ]; then
    echo "CONFIGURATION ERROR: could not read BATS_PINNED from ${pinfile}" >&2
    return 65
  fi
  if command -v bats >/dev/null 2>&1; then
    have="$(bats --version 2>/dev/null | head -n 1)" || have=""
  fi
  [ "$have" = "Bats ${pin}" ] && return 0
  {
    echo "CONFIGURATION ERROR: this host's bats is '${have:-not installed}', the bar requires 'Bats ${pin}'"
    echo "  (pin: BATS_PINNED=\"${pin}\" in ${pinfile} -- the same pin CI installs)."
    echo "  This is NOT a failed change: the host cannot run the bar, so nothing was tested."
    echo "  Fix the host: install bats-core ${pin} first on PATH, e.g."
    echo "    git clone --depth 1 --branch v${pin} https://github.com/bats-core/bats-core.git <dir>"
    echo "    export PATH=\"<dir>/bin:\$PATH\""
    echo "  Moving the pin itself is a change to scripts/lint-shell.sh (CI follows it)."
  } >&2
  return 65
}

# _vbar_step <cmd>... — run one bar step; ANY failure of it is the change failing
# the bar, exit 1. Exit 65 belongs to _vbar_assert_bats_version alone: these
# steps execute the tree's own scripts and tests, so passing their status
# through would let a tree exit 65 and be left queued instead of ejected.
_vbar_step() {
  local rc=0
  "$@" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "verification-bar.sh: step failed (exit ${rc}): $*" >&2
    exit 1
  fi
}

# -----------------------------------------------------------------------------
# Host-wide serialization (AB#883)
# -----------------------------------------------------------------------------
#
# Two drains on one machine each running a full bar saturate the host, and the
# bar has timing-bound tests: they then fail on a HOST condition and a good change
# is ejected or a green branch reads red -- the false-negative class AB#594 opened.
# So only one bar runs per host at a time. A second one WAITS (no budget by
# default) and says who holds the lock and why that holder is not reclaimed, once
# and then about every minute.
#
# WHERE. The lock is a directory, default /tmp/claude/verification-bar.lock:
# writable from a Claude Code Bash sandbox (so an agent-run bar serializes too,
# not only the queue), shared by every clone on the machine, and cleared at boot
# (so a lock left by a crash before a reboot cannot wedge the next boot). /tmp is
# shared by every local user, so the bar trusts /tmp/claude only as a real
# directory (never a symlink) owned by this uid, creating it 0700 when absent; any
# other /tmp/claude makes the bar warn and run UNSERIALIZED, without following or
# touching it. VBAR_LOCK_DIR overrides the location; a relative value is resolved
# against the directory the bar was STARTED in (before any cd into a tree).
#
# HOW. `mkdir` like scripts/forge/queue.sh's writer lock (no flock on macOS; same
# caveat: mkdir is not exclusive under uutils coreutils, AB#777). The holder
# writes one line to <lock>/owner -- pid, host, the pid's start time (pstart), the
# time it took the lock, the tree it gates -- via a rename, so a reader never sees
# a half-written record. A lock directory or owner record that is a symlink, not a
# directory/regular file, or owned by another uid is not ours: the bar never
# judges, waits on or deletes it, it warns and runs UNSERIALIZED.
#
# RECLAIM. A holder is reclaimed when it is provably gone: kill -0 says ESRCH
# (not EPERM -- another user's process, or a sandboxed waiter's view of a live
# one), or its pid is alive but `ps -o lstart=` shows a different start time
# than the one recorded (the pid was reused). A lock with no owner record for
# over a minute (its acquirer died between mkdir and the record) is reclaimed
# too. The host name is recorded for the operator but NOT compared: a /tmp lock
# is single-host by construction, a renamed host must not make a dead holder
# unjudgeable, and an override shared between hosts at worst lets another
# host's bar run alongside -- which is no load on THIS host. When ps is
# unavailable (a sandbox denies it) the start time is unknown and only kill -0
# judges; that fails toward waiting, never toward deleting a live holder's lock.
#
# Reclaim is serialized by a second mkdir mutex, <lock>.reclaim, and the holder
# is re-judged under it, so a waiter cannot delete a lock a live process took
# after the waiter last looked. A mutex over a minute old was left by a reclaimer
# that died (reclaim takes milliseconds) and is removed; a process removes the
# mutex it holds on every exit path. Removal never uses rm -rf: only the lock's
# own names (owner, owner.tmp) are removed and then the directory with rmdir, so
# a directory that is not a lock (VBAR_LOCK_DIR pointed somewhere wrong)
# survives, and the bar warns and runs UNSERIALIZED instead.
#
# NOT A SECURITY CONTROL. The lock is load-shedding: it protects the bar's own
# timing from contention, nothing else. Anything that can run the bar can skip it
# (VBAR_LOCK_HELD=1, or VBAR_LOCK_DIR pointed elsewhere), and gains nothing by
# doing so but a slower, flakier run of its own. That is why the integration
# queue's gate can be TOLD the lock is held (the queue takes it outside the
# sandbox, see scripts/forge/queue.sh) instead of the gate's sandbox profile being
# shaped around it. For the same reason every lock-plumbing failure fails OPEN
# (warn, run unserialized): failing the bar on the lock would be the very
# host-condition false negative this exists to prevent.
#
#   VBAR_LOCK_DIR        the lock directory (tests point it under their tmp dir).
#   VBAR_LOCK_HELD=1     an ancestor already holds the lock: do not take or wait
#                        on it. Exported by a bar once it holds the lock, so a
#                        bar or queue run INSIDE the bar's own suites never waits
#                        on its own ancestor; set by the queue for its gate.
#   VBAR_LOCK_MAX_POLLS  give up after this many 0.5s polls with exit 75
#                        (EX_TEMPFAIL -- the change was not tested, it did not
#                        fail). Default 0: wait for as long as the holder lives.

_VBAR_LOCK_ROOT="/tmp/claude"           # the default lock's parent directory
_VBAR_LOCK_NAME="verification-bar.lock"
_VBAR_LOCK_OWNED=""     # the lock directory THIS process holds, if any
_VBAR_LOCK_TOKEN=""     # the owner line it wrote, so release removes only its own
_VBAR_RECLAIM_OWNED=""  # the reclaim mutex THIS process holds, if any
_VBAR_LOCK_WHY=""       # why the last judged lock is (not) reclaimable / usable
_VBAR_LOCK_POLL=0.5
_VBAR_CLONE=""          # run-clean's temp dir, removed by _vbar_cleanup
# Where the bar was started, captured at load -- before `run` cds into the tree
# under test and before the queue cds into the merged tree -- so a relative
# VBAR_LOCK_DIR means the same lock for every bar started in one place.
_VBAR_START_PWD="$(pwd 2>/dev/null || printf '/')"

# _vbar_lock_path — the absolute lock directory (no trailing slash).
_vbar_lock_path() {
  local p="${VBAR_LOCK_DIR:-}"
  if [ -z "$p" ]; then
    printf '%s/%s' "$_VBAR_LOCK_ROOT" "$_VBAR_LOCK_NAME"
    return 0
  fi
  case "$p" in /*) ;; *) p="${_VBAR_START_PWD%/}/${p}" ;; esac
  while :; do case "$p" in ?*/) p="${p%/}" ;; *) break ;; esac; done
  printf '%s' "$p"
}

_vbar_hostname() {
  printf '%s' "${HOSTNAME:-$(uname -n 2>/dev/null || echo unknown)}"
}

# _vbar_proc_start <pid> — the pid's start time as one token (lstart's words
# joined by "_"), or nothing when it cannot be read (no such pid, or ps denied).
_vbar_proc_start() {
  local out IFS=$' \t\n'
  local -a w=()
  case "${1:-}" in ''|*[!0-9]*) return 0 ;; esac
  out="$(LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null)" || return 0
  read -r -a w <<<"$out" || true
  [ "${#w[@]}" -gt 0 ] || return 0
  IFS=_
  printf '%s' "${w[*]}"
}

# _vbar_older_than_a_minute <path> — true when <path>'s mtime is over a minute old.
_vbar_older_than_a_minute() {
  [ -n "$(find "$1" -maxdepth 0 -mmin +1 2>/dev/null)" ]
}

# _vbar_lock_root_ok <dir> — the DEFAULT lock's parent must be a real directory
# owned by this uid: created 0700 when absent, never followed when a symlink.
_vbar_lock_root_ok() {
  local d="$1"
  if [ ! -e "$d" ] && [ ! -L "$d" ]; then
    mkdir -m 700 "$d" 2>/dev/null || true
  fi
  if [ -L "$d" ]; then
    _VBAR_LOCK_WHY="$d is a symlink"; return 1
  elif [ ! -d "$d" ]; then
    _VBAR_LOCK_WHY="$d is not a directory and cannot be created"; return 1
  elif [ ! -O "$d" ]; then
    _VBAR_LOCK_WHY="$d is owned by another user"; return 1
  fi
  return 0
}

# _vbar_lock_foreign <lock> — true (and _VBAR_LOCK_WHY set) when what sits at the
# lock path is not a lock this uid made: a symlink, a non-directory, or an object
# owned by another uid. Such a lock is never judged, waited on or deleted.
_vbar_lock_foreign() {
  local p
  for p in "$1" "$1/owner"; do
    if [ -L "$p" ]; then
      _VBAR_LOCK_WHY="$p is a symlink, not a lock this user created"; return 0
    fi
    if [ -e "$p" ] && [ ! -O "$p" ]; then
      _VBAR_LOCK_WHY="$p is owned by another user"; return 0
    fi
  done
  if [ -e "$1" ] && [ ! -d "$1" ]; then
    _VBAR_LOCK_WHY="$1 is not a directory"; return 0
  fi
  if [ -e "$1/owner" ] && [ ! -f "$1/owner" ]; then
    _VBAR_LOCK_WHY="$1/owner is not a regular file"; return 0
  fi
  return 1
}

# _vbar_lock_owner <lock> — print the owner line; return 1 when there is none.
_vbar_lock_owner() {
  local line=""
  [ ! -L "$1/owner" ] || return 1
  { IFS= read -r line <"$1/owner"; } 2>/dev/null || return 1
  [ -n "$line" ] || return 1
  printf '%s' "$line"
}

# _vbar_lock_remove <lock> — remove a lock by its OWN names only, never rm -rf:
# a directory holding anything else fails the rmdir and survives.
_vbar_lock_remove() {
  rm -f "$1/owner" "$1/owner.tmp" 2>/dev/null || true
  rmdir "$1" 2>/dev/null || true
}

# _vbar_lock_judge <lock> — may this lock be reclaimed? 0 yes (its holder is
# gone), 1 no (wait), 2 it is not a lock this uid can judge (fail open).
# _VBAR_LOCK_WHY says why, for the wait message.
_vbar_lock_judge() {
  local lock="$1" line pid rec="" now="" out
  _VBAR_LOCK_WHY=""
  _vbar_lock_foreign "$lock" && return 2
  if ! line="$(_vbar_lock_owner "$lock")"; then
    if [ ! -d "$lock" ]; then
      _VBAR_LOCK_WHY="released"; return 1
    fi
    if _vbar_older_than_a_minute "$lock"; then
      _VBAR_LOCK_WHY="no owner record for over a minute (its acquirer died before writing one)"
      return 0
    fi
    _VBAR_LOCK_WHY="no owner record yet (it is being acquired)"; return 1
  fi
  pid="${line#pid=}"; pid="${pid%% *}"
  case "$line" in
    "pid="*) ;;
    *) _VBAR_LOCK_WHY="the owner record is not understood"; return 1 ;;
  esac
  case "$pid" in
    ''|*[!0-9]*) _VBAR_LOCK_WHY="the owner record is not understood"; return 1 ;;
  esac
  case "$line" in *" pstart="*) rec="${line#* pstart=}"; rec="${rec%% *}" ;; esac
  [ "$rec" != "?" ] || rec=""
  # LC_ALL=C pins kill's message (ESRCH vs EPERM).
  if ! out="$(LC_ALL=C; export LC_ALL; kill -0 "$pid" 2>&1)"; then
    case "$out" in
      *"No such process"*|*"no such process"*)
        _VBAR_LOCK_WHY="holder pid ${pid} has exited"; return 0 ;;
    esac
  else
    out=""
  fi
  # The pid exists (or cannot be signalled). A different start time than the
  # recorded one means the holder died and the pid now belongs to another process.
  if [ -n "$rec" ]; then
    now="$(_vbar_proc_start "$pid")"
    if [ -n "$now" ] && [ "$now" != "$rec" ]; then
      _VBAR_LOCK_WHY="pid ${pid} is now a different process (started ${now}; the holder started ${rec})"
      return 0
    fi
  fi
  if [ -n "$out" ]; then
    _VBAR_LOCK_WHY="holder pid ${pid} exists but cannot be signalled from here (EPERM: another user's process, or a sandbox), and its start time does not prove it gone, so it is not judged"
  else
    _VBAR_LOCK_WHY="holder pid ${pid} is running"
  fi
  return 1
}

# _vbar_lock_reclaim <lock> — remove a stale lock under the reclaim mutex.
# 0 the stale lock is gone; 1 not reclaimed (another waiter holds a fresh mutex,
# or the holder turned out alive); 2 the path is not a lock (fail open).
_vbar_lock_reclaim() {
  local lock="$1" mutex="${1}.reclaim" line rc=1 j=0
  # DEFERRED: AB#777 — bare mkdir is not exclusive under uutils coreutils (AB#774); see _mock_acquire_dir in scripts/boards/mock.sh
  if ! mkdir "$mutex" 2>/dev/null; then
    # A mutex over a minute old belongs to a reclaimer that died mid-reclaim.
    if [ -d "$mutex" ] && [ ! -L "$mutex" ] && [ -O "$mutex" ] \
       && _vbar_older_than_a_minute "$mutex" && rmdir "$mutex" 2>/dev/null; then
      echo "verification-bar: removed a stale reclaim mutex ${mutex} (over a minute old: its reclaimer died)" >&2
    fi
    # DEFERRED: AB#777 — bare mkdir is not exclusive under uutils coreutils (AB#774); see _mock_acquire_dir in scripts/boards/mock.sh
    if ! mkdir "$mutex" 2>/dev/null; then
      _VBAR_LOCK_WHY="another waiter is reclaiming it (reclaim mutex ${mutex} present)"
      return 1
    fi
  fi
  _VBAR_RECLAIM_OWNED="$mutex"
  # Re-judge under the mutex: only a reclaimer or the owner removes the lock, and
  # reclaimers are serialized here, so the holder judged gone is still the holder.
  _vbar_lock_judge "$lock" || j=$?
  if [ "$j" -eq 0 ]; then
    line="$(_vbar_lock_owner "$lock" || echo 'no owner record')"
    _vbar_lock_remove "$lock"
    if [ ! -e "$lock" ] && [ ! -L "$lock" ]; then
      echo "verification-bar: reclaimed the host bar lock from a holder that is gone: ${_VBAR_LOCK_WHY} (${line})" >&2
      rc=0
    else
      _VBAR_LOCK_WHY="${lock} holds files that are not a lock's own, so it is not a lock and was left alone"
      rc=2
    fi
  elif [ "$j" -eq 2 ]; then
    rc=2
  fi
  rmdir "$mutex" 2>/dev/null || true
  _VBAR_RECLAIM_OWNED=""
  return "$rc"
}

# _vbar_lock_unserialized <reason> — the fail-open exit of _vbar_lock_acquire.
_vbar_lock_unserialized() {
  echo "verification-bar: WARNING: $1; running UNSERIALIZED (the host bar lock is load-shedding: lock trouble never fails the bar)" >&2
  export VBAR_LOCK_HELD=1
}

# _vbar_lock_acquire <what-is-being-gated> [<max-polls>] — take the host-wide bar
# lock, waiting for a live holder. 0 when held (or deliberately not taken: an
# ancestor holds it, or it cannot be used -- fail open); 75 after <max-polls>
# polls (0 = no limit). Exports VBAR_LOCK_HELD=1 so descendants never wait on it.
_vbar_lock_acquire() {
  local where="$1" max="${2:-0}" lock parent polls=0 absent=0 pid pstart line
  local holder why shown="" j r mutex
  case "$max" in ''|*[!0-9]*) max=0 ;; esac
  if [ "${VBAR_LOCK_HELD:-}" = "1" ]; then
    echo "verification-bar: host bar lock already held by the caller (VBAR_LOCK_HELD=1); not waiting on it" >&2
    return 0
  fi
  lock="$(_vbar_lock_path)"
  mutex="${lock}.reclaim"
  if [ -z "${VBAR_LOCK_DIR:-}" ]; then
    if ! _vbar_lock_root_ok "$_VBAR_LOCK_ROOT"; then
      _vbar_lock_unserialized "cannot use the host bar lock directory: ${_VBAR_LOCK_WHY}"
      return 0
    fi
  else
    parent="${lock%/*}"
    [ -n "$parent" ] || parent="/"
    mkdir -p "$parent" 2>/dev/null || true
  fi
  # $$ is the top-level shell even inside a subshell (the queue takes this lock
  # in one); BASHPID is the process that actually holds it. bash 3.2 has no
  # BASHPID, so ask a child for its parent.
  pid="${BASHPID:-}"
  [ -n "$pid" ] || pid="$(exec sh -c 'echo "$PPID"' 2>/dev/null)" || pid="$$"
  pstart="$(_vbar_proc_start "$pid")"
  [ -n "$pstart" ] || pstart="?"
  while :; do
    # DEFERRED: AB#777 — bare mkdir is not exclusive under uutils coreutils (AB#774); see _mock_acquire_dir in scripts/boards/mock.sh
    if mkdir "$lock" 2>/dev/null; then
      _VBAR_LOCK_OWNED="$lock"
      line="pid=${pid} host=$(_vbar_hostname) pstart=${pstart} since=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo unknown) path=${where//$'\n'/ }"
      if { printf '%s\n' "$line" >"$lock/owner.tmp" && mv -f "$lock/owner.tmp" "$lock/owner"; } 2>/dev/null; then
        _VBAR_LOCK_TOKEN="$line"
        export VBAR_LOCK_HELD=1
        [ "$polls" -eq 0 ] || echo "verification-bar: host bar lock acquired after waiting" >&2
        return 0
      fi
      _vbar_lock_remove "$lock"
      _VBAR_LOCK_OWNED=""
      _vbar_lock_unserialized "could not record an owner in ${lock}"
      return 0
    fi
    if [ ! -e "$lock" ] && [ ! -L "$lock" ]; then
      # Not there, yet not creatable. Three misses in a row (not a holder's
      # release racing this mkdir) means this process cannot create it.
      absent=$((absent + 1))
      if [ "$absent" -ge 3 ]; then
        _vbar_lock_unserialized "cannot create the host bar lock ${lock} (read-only or sandboxed?)"
        return 0
      fi
    else
      absent=0
      j=0; _vbar_lock_judge "$lock" || j=$?
      if [ "$j" -eq 0 ]; then
        r=0; _vbar_lock_reclaim "$lock" || r=$?
        [ "$r" -eq 0 ] && continue
        j="$r"
      fi
      if [ "$j" -eq 2 ]; then
        _vbar_lock_unserialized "the host bar lock path is unusable: ${_VBAR_LOCK_WHY}"
        return 0
      fi
      why="$_VBAR_LOCK_WHY"
      holder="$(_vbar_lock_owner "$lock" || echo 'unrecorded (no owner record)')"
      if [ "${holder}|${why}" != "$shown" ] || [ $((polls % 120)) -eq 0 ]; then
        echo "verification-bar: waiting for the host-wide bar lock ${lock} -- one bar per host (AB#883)" >&2
        echo "  held by: ${holder}" >&2
        echo "  not reclaimed: ${why}" >&2
        if [ -e "$mutex" ] || [ -L "$mutex" ]; then
          echo "  reclaim mutex present: ${mutex} (removed automatically once over a minute old)" >&2
        fi
        echo "  A holder that is gone is reclaimed automatically. If it is hung, stop it; if it is not running at all, clear the lock: rm -rf '${lock}' '${mutex}'" >&2
        shown="${holder}|${why}"
      fi
    fi
    polls=$((polls + 1))
    if [ "$max" -gt 0 ] && [ "$polls" -ge "$max" ]; then
      echo "verification-bar: gave up waiting for the host bar lock ${lock} after ${polls} polls (VBAR_LOCK_MAX_POLLS) -- nothing was tested" >&2
      return 75
    fi
    sleep "$_VBAR_LOCK_POLL"
  done
}

# _vbar_lock_release — drop the lock if THIS process holds it, and only if the
# owner record is still the one it wrote (never someone else's lock).
_vbar_lock_release() {
  local lock="${_VBAR_LOCK_OWNED:-}" line=""
  [ -n "$lock" ] || return 0
  _VBAR_LOCK_OWNED=""
  if ! _vbar_lock_foreign "$lock" && line="$(_vbar_lock_owner "$lock")" \
     && [ "$line" = "$_VBAR_LOCK_TOKEN" ]; then
    _vbar_lock_remove "$lock"
  else
    echo "verification-bar: the host bar lock ${lock} is no longer this bar's (its owner record changed: ${line:-none}); left alone" >&2
  fi
  _VBAR_LOCK_TOKEN=""
  return 0
}

# _vbar_lock_cleanup — release the lock and any reclaim mutex this process holds.
# What the queue's gate subshell runs on exit.
_vbar_lock_cleanup() {
  _vbar_lock_release
  if [ -n "${_VBAR_RECLAIM_OWNED:-}" ]; then
    rmdir "$_VBAR_RECLAIM_OWNED" 2>/dev/null || true
    _VBAR_RECLAIM_OWNED=""
  fi
  return 0
}

# _vbar_cleanup — every exit path of `run`/`run-clean`: the lock, then the clone.
_vbar_cleanup() {
  _vbar_lock_cleanup
  if [ -n "${_VBAR_CLONE:-}" ]; then rm -rf "$_VBAR_CLONE"; _VBAR_CLONE=""; fi
  return 0
}

# _vbar_trap_add <command> — add <command> to the EXIT trap WITHOUT discarding a
# handler the caller already had (the pattern of _queue_trap_add in
# scripts/forge/queue.sh): this file is a sourceable library, and a library that
# overwrites its caller's EXIT trap silently disables that caller's cleanup.
# DEFERRED: AB#956 — one shared lock/trap helper across queue.sh, mock.sh and this bar.
#
# EXIT alone is enough: bash runs the EXIT trap when INT or TERM terminates it
# (checked on bash 3.2 and 5), so no INT/TERM handler is installed -- one fewer
# trap to compose with a caller's, and an interrupt still exits 130/143.
# In a SUBSHELL, `trap -p` reports the PARENT's handlers, which do not run there;
# composing one would run the parent's cleanup (say, a queue's writer-lock
# release) when the subshell exits. So a subshell installs <command> alone.
_vbar_trap_add() {
  local cmd="$1" out="" existing=""
  if [ "${BASH_SUBSHELL:-0}" -eq 0 ]; then
    out="$(trap -p EXIT 2>/dev/null)" || out=""
    if [ -n "$out" ]; then
      existing="$( eval "set -- $out" >/dev/null 2>&1 || exit 0; printf '%s' "${3:-}" )"
    fi
  fi
  # shellcheck disable=SC2064
  # (the handler is COMPOSED from the caller's and ours at install time.)
  case "$existing" in
    ''|"$cmd") trap "$cmd" EXIT ;;
    *"$cmd"*) ;;
    *) trap "${cmd}; ${existing}" EXIT ;;
  esac
}

_vbar_install_traps() {
  _vbar_trap_add '_vbar_cleanup'
}

_vbar_run() {
  # FIRST, before any suite: the host must have the pinned bats.
  _vbar_assert_bats_version || exit 65
  _vbar_run_suites "${1:-$PWD}"
}

# _vbar_run_suites <repo> [<label>] — the bar proper. Callers assert the bats
# version first (_vbar_run, _vbar_run_clean), exactly once. <label> names what is
# being gated in the host lock's owner record (default: the repo path).
_vbar_run_suites() {
  local repo="$1" rc=0
  cd "$repo"

  # Host-wide serialization (AB#883), before any suite and after the version
  # check, so a host that cannot run the bar never queues behind one that can.
  _vbar_install_traps
  _vbar_lock_acquire "${2:-$(pwd -P)}" "${VBAR_LOCK_MAX_POLLS:-0}" || rc=$?
  [ "$rc" -eq 0 ] || exit "$rc"

  local par
  par="$(_vbar_bats_args)"
  # Word-split `par` into an argv array. Empty when serial; the `[@]+` guard
  # keeps the empty expansion safe under `set -u` on older bash.
  local -a bats_par=()
  # shellcheck disable=SC2206
  [ -n "$par" ] && bats_par=($par)

  # Lint through the shared runner CI also invokes (scripts/lint-shell.sh), so
  # the bar and CI can never disagree on shellcheck version or file set -- the
  # exact skew that ejected AB#627 (local green, CI red on SC2015). Locally a
  # version mismatch is a visible warning here; in CI it is fatal.
  echo "### shellcheck ###"
  _vbar_step bash scripts/lint-shell.sh

  echo "### validate-config.sh ###"
  _vbar_step bash scripts/validate-config.sh

  # Serial-sensitive files run first, uncontended, OUT of the --jobs pool:
  #  - req-286/req-323 write throwaway adapter stubs into the REAL scripts/boards/
  #    (real-tree writers — must not race other tree readers), and
  #  - port-conformance.bats's REQ-509 claim-race test backgrounds two claim_item
  #    calls that must genuinely OVERLAP to catch a TOCTOU double-claim; sharing a
  #    saturated pool could starve that race window and dilute it into a false pass,
  #    so it runs alone with all cores free (AB#616 review).
  echo "### bats: serial-sensitive (real-tree writers + claim-race timing) ###"
  _vbar_step bats tests/requirements/req-286.bats tests/requirements/req-323.bats tests/harness/port-conformance.bats

  # One --jobs pool over the requirements (minus the serial pair) AND the harness
  # suite (minus port-conformance): a single bats invocation lets a freed job slot
  # pick up the next file regardless of "stage", so the harness long-pole overlaps
  # the requirements phase (better bin-packing, no barrier). `--no-parallelize-
  # within-files` still applies — the parallelism is ACROSS files only. This mirrors
  # ci.yml's merged step; keep the two in lock-step (this file's header contract).
  echo "### bats requirements (rest) + harness (single --jobs pool) ###"
  local -a suite=()
  local f
  while IFS= read -r -d '' f; do suite+=("$f"); done < <(
    find tests/requirements -name '*.bats' \
      ! -name 'req-286.bats' ! -name 'req-323.bats' -print0
  )
  while IFS= read -r -d '' f; do suite+=("$f"); done < <(
    find tests/harness -name '*.bats' ! -name 'port-conformance.bats' -print0
  )
  _vbar_step bats ${bats_par[@]+"${bats_par[@]}"} "${suite[@]}"

  echo "### BAR GREEN ###"
}

# _vbar_run_clean — run the bar in a THROWAWAY CLONE of the repo, with the
# ambient `core.hooksPath` neutralised.
#
# This is the LOCAL 2d/2f bar (SKILL.md), not the queue gate. It exists because
# the operator's own checkout can carry ambient git config — most bitingly a
# GLOBAL `core.hooksPath` — that makes the hook/install suites fail for reasons
# that have nothing to do with the change under review. That happened in the
# AB#594 drain: the local bar could not go green until the operator hand-ran it
# in a clean clone. This makes "run it in a clean clone" a one-word mechanism
# instead of a remembered ritual.
#
# A `--local` clone shares objects (cheap) and checks out the source's current
# HEAD, so the bar runs on exactly the committed tree that would be pushed.
# Uncommitted work is deliberately NOT carried: publishing already requires a
# clean tree, and a bar run against uncommitted bytes proves nothing about what
# lands. Setting `core.hooksPath` in the clone's LOCAL config overrides any
# global value for every git command the suites run inside it.
#
# The bats version is asserted FIRST, before any clone, so a host that cannot run
# the bar spends nothing. Its own setup failures use codes other than 65 (66 not a
# worktree, 73 temp dir / clone failed): 65 is reserved for the version check
# (header § Exit codes).
_vbar_run_clean() {
  local src top clone
  _vbar_assert_bats_version || exit 65
  src="${1:-$PWD}"
  top="$(git -C "$src" rev-parse --show-toplevel 2>/dev/null)" || {
    echo "verification-bar.sh: '$src' is not a git worktree" >&2
    exit 66  # EX_NOINPUT
  }
  clone="$(mktemp -d)" || { echo "verification-bar.sh: could not create a temp dir" >&2; exit 73; }
  # Removed by _vbar_cleanup on every exit path, together with the host lock.
  _VBAR_CLONE="$clone"
  _vbar_install_traps
  echo "### clean-clone: cloning $top (committed HEAD only) ###"
  _vbar_clean_clone "$top" "$clone/repo" \
    || { echo "verification-bar.sh: clone of '$top' failed" >&2; exit 73; }  # EX_CANTCREAT
  echo "### clean-clone: ambient core.hooksPath neutralised; running the bar ###"
  _vbar_run_suites "$clone/repo" "${top} (clean clone)"   # version already asserted above
}

# _vbar_clean_clone <src-toplevel> <dest> — clone with ambient hook config
# neutralised. Factored out so it is unit-testable without running the whole bar.
_vbar_clean_clone() {
  local top="$1" dest="$2"
  # `-c core.hooksPath=/dev/null` on the CLONE itself, not only afterwards: the
  # clone's own checkout can fire an ambient post-checkout hook BEFORE any local
  # config exists in the fresh clone, which would fail the clone — the exact
  # false-negative run-clean exists to prevent (AB#594/AB#601). Then also set it
  # locally for everything the bar runs inside the clone.
  git -c core.hooksPath=/dev/null clone --quiet --local "$top" "$dest" || return 1
  git -C "$dest" config core.hooksPath /dev/null
}

# CLI dispatch — active ONLY when executed, not when sourced, so a test can
# source this file and exercise _vbar_clean_clone / _vbar_bats_args directly.
# "Sourced" is detected by whether a top-level `return` is legal, NOT by
# comparing BASH_SOURCE with $0: when bash finds a slash-less script name on
# PATH, BASH_SOURCE is the full path while $0 is the bare name, and that
# comparison made an EXECUTED bar silently do nothing and exit 0 (AB#661).
if ! (return 0 2>/dev/null); then
  case "${1:-run}" in
    bats-jobs-args)
      _vbar_bats_args
      echo
      ;;
    bats-version-check)
      _vbar_assert_bats_version || exit 65
      echo "bats OK: Bats $(_vbar_pinned_bats) (pinned)"
      ;;
    run)
      shift || true
      _vbar_run "${1:-$PWD}"
      ;;
    run-clean)
      shift || true
      _vbar_run_clean "${1:-$PWD}"
      ;;
    *)
      echo "usage: verification-bar.sh [run [REPO] | run-clean [REPO] | bats-jobs-args | bats-version-check]" >&2
      exit 64
      ;;
  esac
fi
