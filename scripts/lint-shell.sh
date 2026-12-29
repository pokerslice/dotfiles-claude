#!/usr/bin/env bash
# lint-shell.sh -- the SINGLE source of truth for shell linting.
#
# Both the CI `quality` job (.github/workflows/ci.yml) and the drain's local
# verification bar (scripts/drain/verification-bar.sh) invoke THIS script, so
# the shellcheck version and the linted file set cannot drift between "local
# bar green" and "CI green". That drift is not hypothetical: AB#627 passed the
# local bar (shellcheck 0.11.0 emits no SC2015 on `A && B || C`) and was
# EJECTED by CI, whose unpinned runner shellcheck did emit it. "local bar green
# => safe to integrate" is the drain's core assumption; an unpinned, separately
# invoked linter silently breaks it. One script means the version and the file
# set have a single definition -- CI and the bar cannot drift apart on either,
# because there is only one copy.
#
# The pinned version lives HERE and only here. CI reads it back out of this file
# to install the matching binary (see ci.yml), so bumping the pin is a one-line
# edit in one place.
set -euo pipefail

# The single source of the pinned version. CI greps this exact assignment --
# keep it a plain `NAME="value"` on one line.
SHELLCHECK_PINNED="0.11.0"

# The pinned bats version (AB#661) lives here too, for the same reason: the
# "Install pinned bats" step of BOTH ci.yml and release.yml, and
# scripts/drain/verification-bar.sh, read these lines back with the same sed, so
# the local bar, the queue gate, CI and the release job run the SAME bats.
# BATS_PINNED_SHA is the commit the upstream tag v${BATS_PINNED} resolves to
# (`git ls-remote https://github.com/bats-core/bats-core 'refs/tags/vX.Y.Z^{}'`);
# both workflows refuse a clone whose HEAD is anything else, so a force-moved tag
# cannot slip a different bats in. Bump the two lines together. The bar refuses a
# host bats of any other version as a configuration error (exit 65). This script
# does not use either value itself. Keep each a plain `NAME="value"` on one line.
# shellcheck disable=SC2034
BATS_PINNED="1.13.0"
# shellcheck disable=SC2034
BATS_PINNED_SHA="3bca150ec86275d6d9d5a4fd7d48ab8b6c6f3d87"

cd "$(dirname "${BASH_SOURCE[0]}")/.."

if ! command -v shellcheck >/dev/null 2>&1; then
  # CI must have shellcheck; a local operator without it gets the same skip the
  # bar already tolerates (validate-config.sh notes hook lint is skipped).
  if [ -n "${CI:-}" ] || [ -n "${LINT_SHELL_STRICT:-}" ]; then
    echo "FAIL: shellcheck is not installed, but strict lint was requested" >&2
    exit 1
  fi
  echo "note: shellcheck not installed; shell lint skipped locally (CI runs it)" >&2
  exit 0
fi

have="$(shellcheck --version 2>/dev/null | awk '/^version:/{print $2}')"
if [ "$have" != "$SHELLCHECK_PINNED" ]; then
  msg="shellcheck version '${have:-unknown}' != pinned '$SHELLCHECK_PINNED' -- lint results may diverge from CI (this is how AB#627 shipped local-green/CI-red)"
  # In CI (GitHub sets CI=true) or when a caller opts into strict mode, a
  # mismatch is a hard failure: the pin exists to be enforced, not admired.
  # Locally it is a visible warning, so the operator sees the divergence at bar
  # time instead of discovering it as a red-CI eject after an integrate attempt.
  if [ -n "${CI:-}" ] || [ -n "${LINT_SHELL_STRICT:-}" ]; then
    echo "FAIL: $msg" >&2
    exit 1
  fi
  echo "warning: $msg" >&2
fi

# The file set CI and the bar share on main: the git hooks plus every
# shipped *.sh under scripts/ and home/hooks/. Filenames from the tree being
# gated are never word-split into argv -- -exec passes each as a single
# argument, so a crafted name like `x --count y.sh` cannot smuggle a flag onto
# the linter's command line.
shellcheck scripts/git-hooks/pre-commit scripts/git-hooks/pre-push scripts/git-hooks/reference-transaction
find scripts home/hooks -name '*.sh' -exec shellcheck {} +
