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
#
# `run` executes in REPO (default: $PWD), which is what lets it serve verbatim as
# the queue gate — the queue invokes it with the working directory set to the
# prospective merged tree. The default gate already resolves to this bar through
# the tracked scripts/queue-gate.json, so nothing needs setting. Overriding the
# gate (FORGE_QUEUE_GATE) is an OPERATOR step in their own terminal, never an
# agent's: an export does not persist across the agent's Bash calls, and the
# runtime-currency hook refuses a gate-steering prefix on the integrate.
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

_vbar_run() {
  local repo="${1:-$PWD}"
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
  bash scripts/lint-shell.sh

  echo "### validate-config.sh ###"
  bash scripts/validate-config.sh

  # Serial-sensitive files run first, uncontended, OUT of the --jobs pool:
  #  - req-286/req-323 write throwaway adapter stubs into the REAL scripts/boards/
  #    (real-tree writers — must not race other tree readers), and
  #  - port-conformance.bats's REQ-509 claim-race test backgrounds two claim_item
  #    calls that must genuinely OVERLAP to catch a TOCTOU double-claim; sharing a
  #    saturated pool could starve that race window and dilute it into a false pass,
  #    so it runs alone with all cores free (AB#616 review).
  echo "### bats: serial-sensitive (real-tree writers + claim-race timing) ###"
  bats tests/requirements/req-286.bats tests/requirements/req-323.bats tests/harness/port-conformance.bats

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
  bats ${bats_par[@]+"${bats_par[@]}"} "${suite[@]}"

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
_vbar_run_clean() {
  local src top clone
  src="${1:-$PWD}"
  top="$(git -C "$src" rev-parse --show-toplevel 2>/dev/null)" || {
    echo "verification-bar.sh: '$src' is not a git worktree" >&2
    exit 65
  }
  clone="$(mktemp -d)" || { echo "verification-bar.sh: could not create a temp dir" >&2; exit 65; }
  # shellcheck disable=SC2064  # expand $clone now: the path must survive into the trap
  trap "rm -rf '$clone'" EXIT
  echo "### clean-clone: cloning $top (committed HEAD only) ###"
  _vbar_clean_clone "$top" "$clone/repo" \
    || { echo "verification-bar.sh: clone of '$top' failed" >&2; exit 65; }
  echo "### clean-clone: ambient core.hooksPath neutralised; running the bar ###"
  _vbar_run "$clone/repo"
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
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  case "${1:-run}" in
    bats-jobs-args)
      _vbar_bats_args
      echo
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
      echo "usage: verification-bar.sh [run [REPO] | run-clean [REPO] | bats-jobs-args]" >&2
      exit 64
      ;;
  esac
fi
