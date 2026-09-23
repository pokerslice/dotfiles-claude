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
#   bash scripts/drain/verification-bar.sh bats-jobs-args # print the bats
#                                                         # parallelism args it
#                                                         # would use on THIS host
#
# `run` executes in REPO (default: $PWD), which is what lets it be exported
# verbatim as the queue gate — the queue invokes it with the working directory
# set to the prospective merged tree:
#
#   export FORGE_QUEUE_GATE="bash scripts/drain/verification-bar.sh"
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

  # Filenames come from the (untrusted) tree being gated, so they never reach a
  # command via word-splitting: passed by -exec/NUL-array, never as an unquoted
  # $(find). A crafted name like `x --count y.sh` must not smuggle a flag onto
  # bats/shellcheck argv.
  echo "### shellcheck ###"
  shellcheck setup.sh shell-sync.sh scripts/git-hooks/pre-commit
  find scripts home/hooks -name '*.sh' -exec shellcheck {} +

  echo "### validate-config.sh ###"
  bash scripts/validate-config.sh

  echo "### bats requirements (real-tree board-adapter writers, serial) ###"
  bats tests/requirements/req-286.bats tests/requirements/req-323.bats

  echo "### bats requirements (rest) ###"
  local -a req=()
  local f
  while IFS= read -r -d '' f; do req+=("$f"); done < <(
    find tests/requirements -name '*.bats' \
      ! -name 'req-286.bats' ! -name 'req-323.bats' -print0
  )
  bats ${bats_par[@]+"${bats_par[@]}"} "${req[@]}"

  echo "### bats harness ###"
  bats ${bats_par[@]+"${bats_par[@]}"} tests/harness/

  echo "### BAR GREEN ###"
}

case "${1:-run}" in
  bats-jobs-args)
    _vbar_bats_args
    echo
    ;;
  run)
    shift || true
    _vbar_run "${1:-$PWD}"
    ;;
  *)
    echo "usage: verification-bar.sh [run [REPO] | bats-jobs-args]" >&2
    exit 64
    ;;
esac
