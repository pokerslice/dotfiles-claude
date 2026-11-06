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
# git worktree; 73 run-clean could not create its temp dir or clone; 64 usage.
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

_vbar_run() {
  # FIRST, before any suite: the host must have the pinned bats.
  _vbar_assert_bats_version || exit 65
  _vbar_run_suites "${1:-$PWD}"
}

# _vbar_run_suites <repo> — the bar proper. Callers assert the bats version
# first (_vbar_run, _vbar_run_clean), exactly once.
_vbar_run_suites() {
  local repo="$1"
  cd "$repo"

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
  clone="$(mktemp -d "${TMPDIR:-/tmp}/verification-bar-clone.XXXXXX")" || { echo "verification-bar.sh: could not create a temp dir" >&2; exit 73; }
  # shellcheck disable=SC2064  # expand $clone now: the path must survive into the trap
  trap "rm -rf '$clone'" EXIT
  echo "### clean-clone: cloning $top (committed HEAD only) ###"
  _vbar_clean_clone "$top" "$clone/repo" \
    || { echo "verification-bar.sh: clone of '$top' failed" >&2; exit 73; }  # EX_CANTCREAT
  echo "### clean-clone: ambient core.hooksPath neutralised; running the bar ###"
  _vbar_run_suites "$clone/repo"   # version already asserted above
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
