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
# serial-sensitive files (_VBAR_SERIAL_FILES) kept in their own serial step.
# That list is the ONE copy: ci.yml reads it through `bats-serial-files` (AB#962).
# The gitleaks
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
#   bash scripts/drain/verification-bar.sh bats-serial-files # print the
#                                                         # serial-sensitive .bats
#                                                         # files, one per line
#                                                         # (ci.yml reads it)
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
# Per-file timing (AB#793) is OPT-IN and for `run-clean` ONLY:
#   VBAR_TIMING=1 bash scripts/drain/verification-bar.sh run-clean
# ends the bar log with one table of per-file bats test time over every bats
# step, slowest first -- see § Per-file bats timing below. Off (the default,
# any other value, and always under `run`, the queue gate's mode) the bar runs
# exactly as it did without it. A timing setup failure only warns and marks the
# table PARTIAL; a bats report-writer failure the setup probe did not foresee
# can still make an opt-in run red (a false red, never a false green).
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

# The serial-sensitive bats files: the ONE list (AB#962). The bar's serial step
# runs exactly these, uncontended and OUT of the --jobs pool, and its pool is
# every other .bats file; ci.yml's two bats steps read the same list through the
# `bats-serial-files` subcommand. Why each is here:
#  - req-286/req-323 write throwaway adapter stubs into the REAL scripts/boards/
#    (real-tree writers -- must not race other tree readers), and
#  - port-conformance.bats's REQ-509 claim-race test backgrounds two claim_item
#    calls that must genuinely OVERLAP to catch a TOCTOU double-claim; sharing a
#    saturated pool could starve that race window and dilute it into a false
#    pass, so it runs alone with all cores free (AB#616 review).
# gate-hooks-req-710-timing.bats is NOT here: its REQ-710 bounds are on the
# hook's CPU time, which the pool's load does not change, so it runs in the pool
# (AB#881; its old wall-clock bounds flaked there, AB#785). Repo-relative paths,
# spelled as `find tests/...` prints them. tests/harness/verification-bar.bats
# runs both sides against the full `find` and fails on any file either one
# drops or runs twice.
_VBAR_SERIAL_FILES=(
  tests/requirements/req-286.bats
  tests/requirements/req-323.bats
  tests/harness/port-conformance.bats
)

# _vbar_is_serial <path> — 0 iff <path> is one of _VBAR_SERIAL_FILES.
_vbar_is_serial() {
  local s
  for s in "${_VBAR_SERIAL_FILES[@]}"; do
    [ "$s" = "$1" ] && return 0
  done
  return 1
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
# `9<&-`: a step never inherits the host bar lock's descriptor (AB#883, see
# _VBAR_LOCK_FD), so nothing a suite leaves running can keep the lock held.
_vbar_step() {
  local rc=0
  "$@" 9<&- || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "verification-bar.sh: step failed (exit ${rc}): $*" >&2
    # Opt-in timing only (AB#793): a red run's profile is still a profile.
    if [ -n "${_VBAR_TIMING_WANTED:-}" ]; then _vbar_timing_table red; fi
    exit 1
  fi
}

# -----------------------------------------------------------------------------
# Per-file bats timing (AB#793) -- OPT-IN, run-clean ONLY
# -----------------------------------------------------------------------------
#
# A profiling aid for an operator choosing what to speed up, never part of the
# gate. It is OFF unless `run-clean` is started with VBAR_TIMING=1 exactly;
# `run` -- the queue gate's mode (scripts/queue-gate.json) -- never reads the
# variable, so nothing the queue passes through can turn it on. While it is
# off (the default) the bar does exactly what it did before AB#793: the same
# bats command lines, no probe, no temp dir, no table. Every other mode unsets
# the variable before anything else runs; run-clean reads and unsets it right
# after _vbar_assert_bats_version (so `bats --version` still sees it). Either
# way no suite the bar runs, and no bar a suite starts, inherits it.
#
# ON: each bats step (_vbar_step_bats) runs bats-core with its own JUnit report
# (`--timing --report-formatter junit --output <dir>`, which also turns on
# bats' -x and -T) and its .bats arguments made absolute; the bar log then ends
# -- green, or red on a failed step -- with ONE table over every step, slowest
# file first (_vbar_timing_table).
#
# WHAT IS MEASURED: per file, the sum of its tests' durations as `bats --timing`
# measures them (each test's setup and teardown included; setup_file,
# teardown_file and loading the file are not). A file's tests run one after
# another (--no-parallelize-within-files), so this is the file's wall time minus
# that fixed per-file overhead.
#
# FILE NAMES: bats names each file by its absolute path minus the directory of
# the FIRST file argument (the --base-path bats hands its junit formatter).
# With absolute arguments a name is therefore either absolute or relative to
# that directory, which the bar records itself as it builds the arguments; the
# table shows every name repo-relative by stripping only the tree's root.
#
# A SETUP FAILURE NEVER FAILS THE BAR: no temp dir, a host where bats' report
# writer cannot work (it tees the stream through a process substitution,
# `tee >(...)`, and a sandbox that denies writes to /dev/fd/N makes bats exit 1
# -- so that exact construct is probed first), or a step whose report dir
# cannot be made each print a WARNING, and the affected steps run untimed with
# the very arguments the bar uses when timing is off. The table then says it is
# PARTIAL, names those steps, and ends in a PARTIAL SUM, never a TOTAL. A step
# that ran timed but left no readable report is named the same way, and so is a
# step that never ran because the bar stopped at a failed step before it.
# What the probe cannot foresee CAN make an opt-in run red: bats' report writer
# failing after the probe passed fails that bats step (bats runs its pipeline
# under pipefail). That is accepted for a profiling mode no gate runs: it is a
# false red, never a false green -- re-run without VBAR_TIMING.
#
# The reports are written by the tree's own bats run, so the parser treats them
# as untrusted text: regular non-symlink files only, fixed attribute
# extraction, non-printable bytes replaced, nothing executed or used to decide.
_VBAR_TIMING_WANTED=""    # 1 only when run-clean was started with VBAR_TIMING=1
_VBAR_TIMING_DIR=""       # the per-run report dir, removed by _vbar_cleanup
_VBAR_TIMING_ROOT=""      # the tree's root, as the absolute bats arguments spell it
_VBAR_TIMING_STEPS=0      # bats steps run so far with timing wanted
_VBAR_TIMING_UNTIMED=""   # "<n> (<label>)" of each step that ran untimed
_VBAR_TIMING_LABEL=""     # the label of the bats step about to run
_VBAR_TIMING_PLAN=""      # the labels of every bats step the bar runs, in order
_VBAR_TIMING_BASES=()     # per timed step: the absolute dir of its first .bats file
_VBAR_TIMING_LABELS=()    # per step: its label

# _vbar_step_bats <bats-args>... — one bats step of the bar. With timing off
# (the default, and always in `run`) this is exactly `_vbar_step bats <args>`.
_vbar_step_bats() {
  if [ -n "$_VBAR_TIMING_WANTED" ]; then
    _vbar_step _vbar_bats_timed "$@"
  else
    _vbar_step bats "$@"
  fi
}

# _vbar_timing_init — with timing wanted, create the report dir and probe the
# report writer; on either failure warn, and every bats step runs untimed.
# Idempotent within one bar; does nothing at all when timing is off.
_vbar_timing_init() {
  [ -n "$_VBAR_TIMING_WANTED" ] || return 0
  [ -z "$_VBAR_TIMING_DIR" ] || return 0
  _VBAR_TIMING_ROOT="$PWD"
  local d
  d="$(mktemp -d "${TMPDIR:-/tmp}/vbar-timing.XXXXXX" 2>/dev/null)" || d=""
  if [ -z "$d" ] || [ ! -d "$d" ]; then
    echo "verification-bar: WARNING: VBAR_TIMING=1: could not create a temp dir for the bats timing reports; every bats step runs untimed and the timing table says so (timing setup never fails the bar)" >&2
    return 0
  fi
  _VBAR_TIMING_DIR="$d"
  # The group closes fd 9 for the >(...) child as well; a redirection on `tee`
  # alone would not, because bash starts that child first (AB#883).
  if ! { tee >(cat >/dev/null) </dev/null >/dev/null 2>&1; } 9<&-; then
    echo "verification-bar: WARNING: VBAR_TIMING=1: this host cannot write through a process substitution (tee >(...)), which bats' timing report needs; every bats step runs untimed and the timing table says so (timing setup never fails the bar)" >&2
    rm -rf "$_VBAR_TIMING_DIR"
    _VBAR_TIMING_DIR=""
  fi
  return 0
}

# _vbar_bats_timed <bats-args>... — one bats step with timing wanted: bats with
# a JUnit report and absolute .bats arguments; or, when there is no report dir
# for it, plain `bats <bats-args>...`, recorded as an untimed step.
_vbar_bats_timed() {
  local n out="" a first=""
  local -a args=()
  _VBAR_TIMING_STEPS=$((_VBAR_TIMING_STEPS + 1))
  n="$_VBAR_TIMING_STEPS"
  _VBAR_TIMING_LABELS[n]="${_VBAR_TIMING_LABEL:-bats}"
  if [ -n "$_VBAR_TIMING_DIR" ]; then
    out="${_VBAR_TIMING_DIR}/step-${n}"
    # No -p: a name already there, planted or not, means untimed -- never reuse.
    if ! mkdir "$out" 2>/dev/null; then
      echo "verification-bar: WARNING: VBAR_TIMING=1: could not create the timing report dir for bats step ${n} (${_VBAR_TIMING_LABELS[n]}); it runs untimed" >&2
      out=""
    fi
  fi
  if [ -z "$out" ]; then
    _VBAR_TIMING_UNTIMED="${_VBAR_TIMING_UNTIMED:+${_VBAR_TIMING_UNTIMED}, }${n} (${_VBAR_TIMING_LABELS[n]})"
    bats "$@"
    return
  fi
  for a in "$@"; do
    case "$a" in
      -*) ;;
      *.bats)
        case "$a" in /*) ;; *) a="${_VBAR_TIMING_ROOT}/${a}" ;; esac
        [ -n "$first" ] || first="$a"
        ;;
    esac
    args+=("$a")
  done
  _VBAR_TIMING_BASES[n]="${first%/*}"
  # bats names its report ${BATS_REPORT_FILENAME:-report.xml} and has no flag to
  # set it, so an inherited value would hide the report from
  # _vbar_timing_report: unset it for this one bats call (a subshell, so the
  # bar's own environment is untouched).
  (unset BATS_REPORT_FILENAME; exec bats --timing --report-formatter junit --output "$out" "${args[@]}")
}

# _vbar_timing_report <n> — print step <n>'s report path when it is a timed
# step whose report is a regular, non-symlinked file in a non-symlinked dir.
_vbar_timing_report() {
  local d="${_VBAR_TIMING_DIR}/step-${1}"
  if [ -z "$_VBAR_TIMING_DIR" ] || [ -z "${_VBAR_TIMING_BASES[$1]+set}" ]; then return 1; fi
  if [ ! -d "$d" ] || [ -L "$d" ]; then return 1; fi
  if [ ! -f "${d}/report.xml" ] || [ -L "${d}/report.xml" ]; then return 1; fi
  printf '%s' "${d}/report.xml"
}

# _vbar_timing_rows — one "<ms>\t<tests>\t<file>" line per <testsuite> in every
# timed step's report, the file repo-relative.
_vbar_timing_rows() {
  local i=1 r
  while [ "$i" -le "$_VBAR_TIMING_STEPS" ]; do
    if r="$(_vbar_timing_report "$i")"; then
      # ENVIRON, not -v: awk -v would interpret backslashes in the paths.
      VBAR_T_BASE="${_VBAR_TIMING_BASES[i]}" VBAR_T_ROOT="$_VBAR_TIMING_ROOT" LC_ALL=C awk '
        function attr(s, k,   i, r) {
          i = index(s, " " k "=\"")
          if (!i) return ""
          r = substr(s, i + length(k) + 3)
          i = index(r, "\"")
          return i ? substr(r, 1, i - 1) : ""
        }
        /^<testsuite / {
          name = attr($0, "name"); tests = attr($0, "tests"); t = attr($0, "time")
          if (name == "" || tests !~ /^[0-9]+$/ || t !~ /^[0-9]+(\.[0-9]+)?$/) next
          split(t, p, ".")
          ms = p[1] * 1000 + substr(p[2] "000", 1, 3)
          gsub(/&lt;/, "<", name); gsub(/&gt;/, ">", name); gsub(/&quot;/, "\"", name)
          gsub(/&#39;/, "\047", name); gsub(/&amp;/, "\\&", name)
          b = ENVIRON["VBAR_T_BASE"]; root = ENVIRON["VBAR_T_ROOT"]
          if (substr(name, 1, 1) != "/" && b != "") name = b "/" name
          if (root != "" && index(name, root "/") == 1) name = substr(name, length(root) + 2)
          gsub(/[^[:print:]]/, "?", name)
          printf "%d\t%d\t%s\n", ms, tests, name
        }' "$r" 2>/dev/null || true
    fi
    i=$((i + 1))
  done
}

# _vbar_timing_table [red] — with timing wanted, the bar log's final section:
# per-file bats time, slowest first (ties by name), then a TOTAL; or, when any
# step ran untimed, left no readable report or never ran, a PARTIAL note naming
# it and a PARTIAL SUM instead. Display only: never fails, never exits. Prints
# nothing when timing is off.
_vbar_timing_table() {
  [ -n "$_VBAR_TIMING_WANTED" ] || return 0
  [ "$_VBAR_TIMING_STEPS" -gt 0 ] || return 0
  local i rows tab partial="$_VBAR_TIMING_UNTIMED" label
  i=1
  while [ "$i" -le "$_VBAR_TIMING_STEPS" ]; do
    if [ -n "$_VBAR_TIMING_DIR" ] && [ -n "${_VBAR_TIMING_BASES[i]+set}" ] \
       && ! _vbar_timing_report "$i" >/dev/null; then
      partial="${partial:+${partial}, }${i} (${_VBAR_TIMING_LABELS[i]:-bats}; no readable report)"
    fi
    i=$((i + 1))
  done
  # A planned bats step past the last one that ran never ran (the bar stopped
  # at a failed step): its files are missing too, so no TOTAL either.
  i=0
  for label in $_VBAR_TIMING_PLAN; do
    i=$((i + 1))
    if [ "$i" -gt "$_VBAR_TIMING_STEPS" ]; then
      partial="${partial:+${partial}, }${i} (${label}; never ran)"
    fi
  done
  tab="$(printf '\t')"
  rows="$(_vbar_timing_rows | LC_ALL=C sort -t "$tab" -k1,1nr -k3,3)" || rows=""
  echo "### bats timing: per-file test time, slowest first (AB#793) ###"
  echo "# sum of each file's test durations (bats --timing); setup_file/teardown_file not included"
  if [ -n "$partial" ]; then
    echo "# PARTIAL: no timing from bats step(s) ${partial}; their files are NOT below, and there is no TOTAL"
  fi
  if [ "${1:-}" = "red" ]; then
    echo "# the bar stopped at a failed step; any bats step after it did not run"
  fi
  printf '%s\n' "$rows" | VBAR_T_PARTIAL="$partial" LC_ALL=C awk -F '\t' '
    BEGIN { printf "%10s %6s  %s\n", "seconds", "tests", "file" }
    NF >= 3 { printf "%10.3f %6d  %s\n", $1 / 1000, $2, $3; ms += $1; n += $2; f++ }
    END {
      if (ENVIRON["VBAR_T_PARTIAL"] != "")
        printf "%10.3f %6d  %s\n", ms / 1000, n, "PARTIAL SUM (" f + 0 " timed files; NOT the bar total)"
      else
        printf "%10.3f %6d  %s\n", ms / 1000, n, "TOTAL (" f + 0 " files)"
    }' || true
  return 0
}

# -----------------------------------------------------------------------------
# Host-wide serialization (AB#883)
# -----------------------------------------------------------------------------
#
# Two drains on one machine each running a full bar saturate the host, and the
# bar has timing-bound tests: they then fail on a HOST condition and a good change
# is ejected or a green branch reads red -- the false-negative class AB#594 opened.
# So only one bar runs per host at a time. A second one WAITS (no budget by
# default) and says who holds the lock, once and then about every minute.
#
# WHERE. The lock is a regular FILE, default /tmp/claude/verification-bar.lock:
# writable from a Claude Code Bash sandbox (so an agent-run bar serializes too,
# not only the queue) and shared by every clone on the machine. Its directory
# must be a real directory (never a symlink) owned by this uid and NOT writable
# by group or other -- /tmp is shared by every local user, and a directory they
# can write is one where they can swap names under us. The default directory is
# created 0700 when absent. Anything else makes the bar warn and run
# UNSERIALIZED, without following or touching it. VBAR_LOCK_FILE overrides the
# location; a relative value is resolved against the directory the bar was
# STARTED in (before any cd into a tree).
#
# HOW. A kernel flock(2) lock on that file. bash cannot call flock(2) and macOS
# ships no flock(1), so bash opens the file READ-ONLY on fd 9 (_VBAR_LOCK_FD) and
# one `python3 -I` call (standard library only) runs fcntl.flock() on the
# INHERITED descriptor. A flock belongs to the open file description, which bash
# shares with the child, so it stays held after python exits -- and the kernel
# drops it when the last descriptor on that description closes: when this bar
# closes fd 9, or EXITS HOWEVER IT EXITS (SIGKILL, a crash, an INT that bash 3.2
# runs no EXIT trap for). No liveness judging, no stale reclaim, no owner record
# to trust: a holder that is gone has released by construction. Because every
# process holding a copy of fd 9 keeps the lock, the bar's suites are started
# with fd 9 closed (_vbar_step), and so are the queue's builder and gate.
#
# The file is opened read-only (flock needs no write access), so opening it
# through a symlink swapped in at the last moment writes nothing; python then
# checks that the descriptor is the regular, non-symlinked file at the path,
# owned by this uid, before it locks. The file is created with noclobber
# (O_EXCL: never through a symlink, never truncating) and is NEVER deleted by
# the bar: deleting a flock file lets two holders lock two different inodes.
#
# WAITING is that same single python process: it polls LOCK_NB every 0.5s with no
# fork per poll, and prints the holder from the info file (below) when it first
# finds the lock taken and again about every minute or when the holder changes.
# A lock that is free is simply taken; nothing is printed.
#
# HOLDER INFO (display only). Once it holds the lock the bar writes one line --
# pid, host, start time, the tree it gates -- to <lock>.info, created exclusively
# (noclobber) under a per-pid name and renamed into place, so it is never written
# through a symlink. NOTHING reads it to decide anything: a stale file (its
# holder SIGKILLed) only makes the next waiter's message stale, and the waiter
# says "(info may be stale)" when the pid in it is not running.
#
# NOT A SECURITY CONTROL. The lock is load-shedding: it protects the bar's own
# timing from contention, nothing else. Anything that can run the bar can skip it
# (VBAR_LOCK_HELD=1, or VBAR_LOCK_FILE pointed elsewhere), and gains nothing by
# doing so but a slower, flakier run of its own. That is why the integration
# queue's gate can be TOLD the lock is held (the queue takes it outside the
# sandbox, see scripts/forge/queue.sh). For the same reason every lock-plumbing
# failure -- no python3, an unsafe directory, a helper error -- fails OPEN (warn,
# run unserialized): failing the bar on the lock would be the very host-condition
# false negative this exists to prevent.
#
#   VBAR_LOCK_FILE       the lock file (tests point it under their tmp dir).
#   VBAR_LOCK_HELD=1     an ancestor already holds the lock: do not take or wait
#                        on it. Exported by a bar once it holds the lock, so a
#                        bar or queue run INSIDE the bar's own suites never waits
#                        on its own ancestor; set by the queue for its gate.
#   VBAR_LOCK_MAX_POLLS  give up after this many 0.5s polls with exit 75
#                        (EX_TEMPFAIL -- the change was not tested, it did not
#                        fail). Default 0: wait for as long as the holder lives.

# Every internal is ASSIGNED here, at load: bash imports any environment variable
# as a shell variable, so an unassigned "internal" could be preset by a caller.
_VBAR_LOCK_ROOT="/tmp/claude"           # the default lock's directory
_VBAR_LOCK_NAME="verification-bar.lock"
_VBAR_LOCK_FD=9         # documentation: redirections spell the 9 literally (bash 3.2)
_VBAR_LOCK_HOLDING=""   # the lock file THIS process holds on fd 9, if any
_VBAR_LOCK_INFO=""      # the info file THIS process wrote, if any
_VBAR_LOCK_SET_HELD=""  # 1 when THIS process exported VBAR_LOCK_HELD=1
_VBAR_LOCK_WHY=""       # why the lock cannot be used, for the fail-open warning
_VBAR_LOCK_POLL=0.5
_VBAR_PYTHON=""         # the python3 the lock runs, resolved once (_vbar_python)
_VBAR_CLONE=""          # run-clean's temp dir, removed by _vbar_cleanup
# Where the bar was started, captured at load -- before `run` cds into the tree
# under test and before the queue cds into the merged tree -- so a relative
# VBAR_LOCK_FILE means the same lock for every bar started in one place.
_VBAR_START_PWD="$(pwd 2>/dev/null || printf '/')"

# The flock helper, run as `python3 -I -c "$_VBAR_LOCK_PY" <fd> <lock> <info>
# <max-polls> <poll-seconds>`. -I (isolated): no PYTHON* environment, no user
# site, and neither the cwd nor a script dir on sys.path -- the queue's cwd can
# be the untrusted merged tree, and a planted fcntl.py there must not load.
# Standard library only. Exit: 0 locked; 75 gave up after <max-polls>; 3 the
# lock file is not safe to use; 5 the waiting shell is gone; any other code (or
# a traceback) is a helper failure. Killed by a signal, bash sees 128+n. Messages go to stderr ONLY: the
# queue captures its gate set's stdout.
# DEFERRED: AB#959 — holder() must never fail the wait (display-only), and re-check the lock identity after the flock succeeds.
_VBAR_LOCK_PY='
import errno, fcntl, os, signal, stat, sys, time

def say(msg):
    sys.stderr.write("verification-bar: " + msg + "\n")
    sys.stderr.flush()

def holder(info):
    try:
        fd = os.open(info, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError:
        return "unknown (no holder info yet)"
    try:
        raw = os.read(fd, 1024)
    finally:
        os.close(fd)
    line = raw.decode("utf-8", "replace").split("\n")[0]
    line = "".join(c if c.isprintable() else "?" for c in line)[:400]
    if not line:
        return "unknown (empty holder info)"
    word = line.split(" ")[0]
    if word.startswith("pid=") and word[4:].isdigit():
        try:
            os.kill(int(word[4:]), 0)
        except ProcessLookupError:
            line += " (info may be stale: pid %s is not running)" % word[4:]
        except OSError:
            pass
    return line

def main(argv):
    fd, path, info = int(argv[1]), argv[2], argv[3]
    max_polls, poll = int(argv[4]), float(argv[5])
    try:
        st, ln = os.fstat(fd), os.lstat(path)
    except OSError as e:
        say("cannot inspect the host bar lock %s: %s" % (path, e.strerror))
        return 3
    if (stat.S_ISLNK(ln.st_mode) or not stat.S_ISREG(st.st_mode)
            or (st.st_dev, st.st_ino) != (ln.st_dev, ln.st_ino)
            or st.st_uid != os.geteuid()):
        say("%s is not a regular file owned by this user (or was replaced while it was opened)" % path)
        return 3
    polls, shown, last, parent = 0, None, 0.0, os.getppid()
    while True:
        # The shell this waits for is gone (killed while waiting): stop, rather
        # than take a lock nobody will use.
        if os.getppid() != parent:
            return 5
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            if polls:
                say("host bar lock acquired after waiting")
            return 0
        except OSError as e:
            if e.errno not in (errno.EWOULDBLOCK, errno.EAGAIN):
                raise
        who = holder(info)
        now = time.monotonic()
        if who != shown or now - last >= 60:
            say("waiting for the host-wide bar lock %s -- one bar per host (AB#883)" % path)
            sys.stderr.write("  held by: %s\n" % who)
            sys.stderr.write("  The kernel releases it when its holder exits, however it exits. If the holder is hung, stop it; never delete the lock file.\n")
            sys.stderr.flush()
            shown, last = who, now
        polls += 1
        if max_polls > 0 and polls >= max_polls:
            say("gave up waiting for the host bar lock %s after %d polls (VBAR_LOCK_MAX_POLLS) -- nothing was tested" % (path, polls))
            return 75
        time.sleep(poll)

# A Ctrl-C kills the helper by SIGINT (bash sees 130), not a traceback; an
# inherited ignored SIGINT stays ignored.
if signal.getsignal(signal.SIGINT) is signal.default_int_handler:
    signal.signal(signal.SIGINT, signal.SIG_DFL)
try:
    sys.exit(main(sys.argv))
except SystemExit:
    raise
except BaseException as e:
    say("the host bar lock helper failed: %r" % (e,))
    sys.exit(4)
'

# _vbar_lock_path — the absolute lock file path.
_vbar_lock_path() {
  local p="${VBAR_LOCK_FILE:-}"
  if [ -z "$p" ]; then
    printf '%s/%s' "$_VBAR_LOCK_ROOT" "$_VBAR_LOCK_NAME"
    return 0
  fi
  case "$p" in /*) ;; *) p="${_VBAR_START_PWD%/}/${p}" ;; esac
  printf '%s' "$p"
}

_vbar_hostname() {
  printf '%s' "${HOSTNAME:-$(uname -n 2>/dev/null || echo unknown)}"
}

# _vbar_python — the absolute path of python3, resolved ONCE per process; return
# 1 when there is none (the lock then fails open).
_vbar_python() {
  if [ -z "$_VBAR_PYTHON" ]; then
    _VBAR_PYTHON="$(command -v python3 2>/dev/null || true)"
    case "$_VBAR_PYTHON" in /*) ;; *) _VBAR_PYTHON="none" ;; esac
  fi
  [ "$_VBAR_PYTHON" != "none" ] || return 1
  printf '%s' "$_VBAR_PYTHON"
}

# _vbar_lock_dir_ok <dir> — the lock's directory must be a real directory (not a
# symlink) owned by this uid and not writable by group or other. The `find
# -perm -020/-002` test is the portable spelling (BSD and GNU) of "group- or
# other-writable"; no stat(1), whose flags differ between the two.
_vbar_lock_dir_ok() {
  local d="$1"
  if [ -L "$d" ]; then
    _VBAR_LOCK_WHY="$d is a symlink"; return 1
  elif [ ! -d "$d" ]; then
    _VBAR_LOCK_WHY="$d is not a directory and cannot be created"; return 1
  elif [ ! -O "$d" ]; then
    _VBAR_LOCK_WHY="$d is owned by another user"; return 1
  elif [ -n "$(find "$d" -maxdepth 0 \( -perm -020 -o -perm -002 \) -print 2>/dev/null)" ]; then
    _VBAR_LOCK_WHY="$d is writable by group or other"; return 1
  fi
  return 0
}

# _vbar_lock_unserialized <reason> — the fail-open exit of _vbar_lock_acquire.
_vbar_lock_unserialized() {
  echo "verification-bar: WARNING: $1; running UNSERIALIZED (the host bar lock is load-shedding: lock trouble never fails the bar)" >&2
  export VBAR_LOCK_HELD=1
  _VBAR_LOCK_SET_HELD=1
}

# _vbar_lock_info_write <lock> <what-is-being-gated> — the display-only holder
# line, written while the lock is held: created with noclobber (O_EXCL, never
# through a symlink) under a per-pid name, then renamed over <lock>.info (a
# rename replaces a symlink there rather than following it). Best effort.
_vbar_lock_info_write() {
  local lock="$1" info="${1}.info" pid tmp line
  # The pid of the process holding fd 9. $$ is the top-level shell even in a
  # subshell (the queue may hold the lock in one); BASHPID is right, and bash
  # 3.2, which lacks it, asks a child for its parent -- inline, NOT inside a
  # function called through $(...), whose own subshell would be the answer.
  pid="${BASHPID:-}"
  [ -n "$pid" ] || pid="$(exec sh -c 'echo "$PPID"' 2>/dev/null)" || pid="$$"
  tmp="${info}.${pid}"
  line="pid=${pid} host=$(_vbar_hostname) since=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo unknown) path=${2//$'\n'/ }"
  rm -f "$tmp" 2>/dev/null || true
  if ! ( set -C; printf '%s\n' "$line" >"$tmp" ) 2>/dev/null; then
    return 0
  fi
  if [ -L "$info" ]; then rm -f "$info" 2>/dev/null || true; fi
  if [ ! -d "$info" ] && mv -f "$tmp" "$info" 2>/dev/null; then
    _VBAR_LOCK_INFO="$info"
  else
    rm -f "$tmp" 2>/dev/null || true
  fi
  return 0
}

# _vbar_lock_acquire <what-is-being-gated> [<max-polls>] — take the host-wide bar
# lock on fd 9, waiting for a holder. 0 when held (or deliberately not taken: an
# ancestor holds it, or it cannot be used -- fail open); 75 after <max-polls>
# polls (0 = no limit); 128+n when the wait was killed by signal n (nothing was
# tested). Exports VBAR_LOCK_HELD=1 so descendants never wait on it.
_vbar_lock_acquire() {
  local where="$1" max="${2:-0}" lock dir py rc=0
  case "$max" in ''|*[!0-9]*) max=0 ;; esac
  if [ "${VBAR_LOCK_HELD:-}" = "1" ]; then
    echo "verification-bar: host bar lock already held by the caller (VBAR_LOCK_HELD=1); not waiting on it" >&2
    return 0
  fi
  [ -z "$_VBAR_LOCK_HOLDING" ] || return 0
  lock="$(_vbar_lock_path)"
  dir="${lock%/*}"
  [ -n "$dir" ] || dir="/"
  if [ -z "${VBAR_LOCK_FILE:-}" ]; then
    if [ ! -e "$dir" ] && [ ! -L "$dir" ]; then mkdir -m 700 "$dir" 2>/dev/null || true; fi
  elif [ ! -e "$dir" ] && [ ! -L "$dir" ]; then
    mkdir -p "$dir" 2>/dev/null || true
  fi
  if ! _vbar_lock_dir_ok "$dir"; then
    _vbar_lock_unserialized "cannot use the host bar lock directory: ${_VBAR_LOCK_WHY}"
    return 0
  fi
  if ! py="$(_vbar_python)"; then
    _vbar_lock_unserialized "python3 is not on PATH, and the host bar lock needs it for flock(2)"
    return 0
  fi
  if { : >&9; } 2>/dev/null; then
    _vbar_lock_unserialized "fd 9, which the host bar lock uses, is already open in this process"
    return 0
  fi
  if [ ! -e "$lock" ] && [ ! -L "$lock" ]; then
    ( set -C; : >"$lock" ) 2>/dev/null || true
  fi
  if [ -L "$lock" ]; then
    _vbar_lock_unserialized "the host bar lock ${lock} is a symlink, not a lock this user created (not followed)"
    return 0
  fi
  if [ ! -f "$lock" ] || [ ! -O "$lock" ] || [ ! -r "$lock" ]; then
    _vbar_lock_unserialized "cannot create or use the host bar lock ${lock} (not a readable regular file owned by this user)"
    return 0
  fi
  # Read-only: opening it can create or change nothing, whatever is at the path.
  if ! { exec 9<"$lock"; } 2>/dev/null; then
    _vbar_lock_unserialized "cannot open the host bar lock ${lock}"
    return 0
  fi
  "$py" -I -c "$_VBAR_LOCK_PY" 9 "$lock" "${lock}.info" "$max" "$_VBAR_LOCK_POLL" || rc=$?
  case "$rc" in
    0)
      _VBAR_LOCK_HOLDING="$lock"
      export VBAR_LOCK_HELD=1
      _VBAR_LOCK_SET_HELD=1
      _vbar_lock_info_write "$lock" "$where"
      return 0
      ;;
    75)
      exec 9<&-
      return 75
      ;;
  esac
  exec 9<&-
  if [ "$rc" -ge 128 ]; then
    echo "verification-bar: interrupted while waiting for the host bar lock (exit ${rc}) -- nothing was tested" >&2
    return "$rc"
  fi
  if [ "$rc" -eq 3 ]; then
    _vbar_lock_unserialized "the host bar lock ${lock} is unusable (see above)"
  else
    _vbar_lock_unserialized "the python3 flock helper failed (exit ${rc})"
  fi
  return 0
}

# _vbar_lock_release — drop the lock if THIS process holds it: remove the info
# file it wrote (while still holding, so no later holder's can be removed), then
# close fd 9, which is what releases the flock. Also withdraws a VBAR_LOCK_HELD=1
# this process exported, so a caller that takes the lock again (the queue, once
# per gate set) does not mistake its own old export for an ancestor's lock.
_vbar_lock_release() {
  if [ -n "$_VBAR_LOCK_HOLDING" ]; then
    if [ -n "$_VBAR_LOCK_INFO" ]; then rm -f "$_VBAR_LOCK_INFO" 2>/dev/null || true; fi
    exec 9<&-
    _VBAR_LOCK_HOLDING=""
    _VBAR_LOCK_INFO=""
  fi
  if [ -n "$_VBAR_LOCK_SET_HELD" ]; then
    unset VBAR_LOCK_HELD
    _VBAR_LOCK_SET_HELD=""
  fi
  return 0
}

# _vbar_cleanup — every exit path of `run`/`run-clean`: the lock, then the clone.
# The kernel releases the flock when the bar exits however it exits; this trap
# only tidies the info file early and removes the clone.
#
# FIRST step out of the tree: run-clean's cwd is inside the clone it removes
# here, and a command forked after that (the timing dir's rm, only in a timed
# run) would start from a removed directory -- bash 5.3 then warns "shell-init:
# error retrieving current directory" on stderr (AB#1114). `/` always exists.
# DEFERRED: AB#1118 (S1, S2, CR1, R2, R4)
_vbar_cleanup() {
  cd / 2>/dev/null || true
  _vbar_lock_release
  if [ -n "${_VBAR_CLONE:-}" ]; then rm -rf "$_VBAR_CLONE"; _VBAR_CLONE=""; fi
  if [ -n "${_VBAR_TIMING_DIR:-}" ]; then rm -rf "$_VBAR_TIMING_DIR"; _VBAR_TIMING_DIR=""; fi
  return 0
}

# _vbar_trap_add <command> — add <command> to the EXIT trap WITHOUT discarding a
# handler the caller already had (the pattern of _queue_trap_add in
# scripts/forge/queue.sh): this file is a sourceable library, and a library that
# overwrites its caller's EXIT trap silently disables that caller's cleanup.
# DEFERRED: AB#956 — one shared lock/trap helper across queue.sh, mock.sh and this bar.
#
# EXIT alone is installed. The trap only TIDIES (the holder info file, the
# clone); it is not what releases the host bar lock -- the kernel drops the flock
# when the process exits, however it exits, including where bash runs no EXIT
# trap at all (SIGKILL, or SIGINT in a bash 3.2 subshell). A top-level bash 3.2
# or 5 shell does run it on INT and TERM (exit 130/143).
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
  # Never read here (timing is run-clean's alone, AB#793) and not passed on:
  # no suite, and no bar a suite starts, inherits it. (The CLI dispatch drops
  # it too; this covers a caller that sources the bar and calls _vbar_run.)
  unset VBAR_TIMING
  # FIRST, before any suite: the host must have the pinned bats.
  _vbar_assert_bats_version || exit 65
  _vbar_run_suites "${1:-$PWD}"
}

# _vbar_run_suites <repo> [<label>] — the bar proper. Callers assert the bats
# version first (_vbar_run, _vbar_run_clean), exactly once. <label> names what is
# being gated in the host lock's holder info (default: the repo path).
_vbar_run_suites() {
  local repo="$1" rc=0
  cd "$repo"

  # Host-wide serialization (AB#883), before any suite and after the version
  # check, so a host that cannot run the bar never queues behind one that can.
  _vbar_install_traps
  _vbar_lock_acquire "${2:-$(pwd -P)}" "${VBAR_LOCK_MAX_POLLS:-0}" || rc=$?
  [ "$rc" -eq 0 ] || exit "$rc"

  # Opt-in per-file bats timing (AB#793; run-clean with VBAR_TIMING=1 only):
  # after the lock, so a waiting bar makes nothing. A no-op when timing is off.
  _vbar_timing_init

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

  # Serial-sensitive files (_VBAR_SERIAL_FILES, the one list -- see there for
  # why each is serial) run first, uncontended, OUT of the --jobs pool. ci.yml
  # reads the same list (`bats-serial-files`, AB#962).
  echo "### bats: serial-sensitive (real-tree writers + claim-race timing) ###"
  # The two bats steps' labels, in order: a step the table never saw run is
  # named as such (timing only; nothing else reads this).
  # DEFERRED: AB#961 — the plan is hand-kept apart from the _vbar_step_bats calls; a red lint/validate step prints no table.
  _VBAR_TIMING_PLAN="serial-sensitive pool"
  _VBAR_TIMING_LABEL="serial-sensitive"
  _vbar_step_bats "${_VBAR_SERIAL_FILES[@]}"

  # One --jobs pool over the requirements AND the harness suite, minus the
  # serial files: a single bats invocation lets a freed job slot pick up the next
  # file regardless of "stage", so the harness long-pole overlaps the
  # requirements phase (better bin-packing, no barrier). `--no-parallelize-
  # within-files` still applies — the parallelism is ACROSS files only. ci.yml's
  # pool step runs the same `find` minus the same list; verification-bar.bats
  # runs both sides against every .bats file under tests/ (AB#962).
  echo "### bats requirements (rest) + harness (single --jobs pool) ###"
  local -a suite=()
  local f
  while IFS= read -r -d '' f; do
    _vbar_is_serial "$f" || suite+=("$f")
  done < <(find tests/requirements tests/harness -name '*.bats' -print0)
  _VBAR_TIMING_LABEL="pool"
  _vbar_step_bats ${bats_par[@]+"${bats_par[@]}"} "${suite[@]}"

  echo "### BAR GREEN ###"
  # Opt-in timing only: the bar log's last section (also on a failed step).
  _vbar_timing_table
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
  # Opt-in per-file timing (AB#793): only VBAR_TIMING=1, and only here --
  # `run` (the queue gate) never reads it. Consumed, so the suites do not
  # inherit it (a nested bar a test starts runs untimed).
  if [ "${VBAR_TIMING:-}" = "1" ]; then _VBAR_TIMING_WANTED=1; fi
  unset VBAR_TIMING
  src="${1:-$PWD}"
  top="$(git -C "$src" rev-parse --show-toplevel 2>/dev/null)" || {
    echo "verification-bar.sh: '$src' is not a git worktree" >&2
    exit 66  # EX_NOINPUT
  }
  clone="$(mktemp -d "${TMPDIR:-/tmp}/verification-bar-clone.XXXXXX")" || { echo "verification-bar.sh: could not create a temp dir" >&2; exit 73; }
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
  # Opt-in timing (AB#793) is run-clean's alone, which reads VBAR_TIMING and
  # then unsets it; every other mode drops it unread before doing anything.
  [ "${1:-run}" = "run-clean" ] || unset VBAR_TIMING
  case "${1:-run}" in
    bats-jobs-args)
      _vbar_bats_args
      echo
      ;;
    bats-serial-files)
      printf '%s\n' "${_VBAR_SERIAL_FILES[@]}"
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
      echo "usage: verification-bar.sh [run [REPO] | run-clean [REPO] | bats-jobs-args | bats-serial-files | bats-version-check]" >&2
      exit 64
      ;;
  esac
fi
