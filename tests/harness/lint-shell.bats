#!/usr/bin/env bats
# scripts/lint-shell.sh is the single source of truth for shell linting, shared
# by CI (.github/workflows/ci.yml) and the local verification bar
# (scripts/drain/verification-bar.sh). These tests prove the version pin has
# teeth (a mismatch is fatal in CI/strict mode) AND that both callers actually
# route through the shared script -- re-inlining a bare `shellcheck ...` in
# either caller reopens the AB#627 local-green/CI-red drift, so it is caught.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
LINT="${REPO_ROOT}/scripts/lint-shell.sh"

setup() {
  STUB_DIR="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "$STUB_DIR"
}

# _stub_shellcheck <version> — put a fake `shellcheck` on PATH that reports
# <version> and passes every lint (exit 0), so a test exercises lint-shell.sh's
# own version gate without depending on the operator's real shellcheck.
_stub_shellcheck() {
  cat >"$STUB_DIR/shellcheck" <<EOF
#!/usr/bin/env bash
case "\$1" in
  --version) printf 'ShellCheck - shell script analysis tool\nversion: %s\n' "$1"; exit 0 ;;
  *) exit 0 ;;
esac
EOF
  chmod +x "$STUB_DIR/shellcheck"
}

@test "lint-shell: a version mismatch is FATAL under CI" {
  _stub_shellcheck "0.0.1-wrong"
  run env PATH="$STUB_DIR:$PATH" CI=true LINT_SHELL_STRICT= bash "$LINT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"!= pinned"* ]]
}

@test "lint-shell: a version mismatch is FATAL under LINT_SHELL_STRICT" {
  _stub_shellcheck "0.0.1-wrong"
  run env -u CI PATH="$STUB_DIR:$PATH" LINT_SHELL_STRICT=1 bash "$LINT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"!= pinned"* ]]
}

@test "lint-shell: a version mismatch is only a WARNING locally (not strict)" {
  _stub_shellcheck "0.0.1-wrong"
  run env -u CI -u LINT_SHELL_STRICT PATH="$STUB_DIR:$PATH" bash "$LINT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"warning:"* ]]
  [[ "$output" == *"!= pinned"* ]]
}

@test "lint-shell: the matching pinned version lints clean and passes" {
  pin="$(sed -n 's/^SHELLCHECK_PINNED="\(.*\)"/\1/p' "$LINT")"
  [ -n "$pin" ]
  _stub_shellcheck "$pin"
  run env PATH="$STUB_DIR:$PATH" CI=true bash "$LINT"
  [ "$status" -eq 0 ]
}

@test "lint-shell: CI reads the pin from lint-shell.sh and routes lint through it" {
  # The install step must derive the version from lint-shell.sh (single source),
  # and the lint step must invoke the shared script -- not a bare shellcheck.
  grep -q 'SHELLCHECK_PINNED=' "${REPO_ROOT}/.github/workflows/ci.yml"
  grep -q 'bash scripts/lint-shell.sh' "${REPO_ROOT}/.github/workflows/ci.yml"
  # A re-inlined bare shellcheck invocation in the ShellCheck step is the drift
  # this mechanism removes; assert CI no longer runs one directly on the tree.
  ! grep -qE '^\s*run:\s*shellcheck ' "${REPO_ROOT}/.github/workflows/ci.yml"
}

@test "lint-shell: the verification bar routes shellcheck through the shared script" {
  grep -q 'bash scripts/lint-shell.sh' "${REPO_ROOT}/scripts/drain/verification-bar.sh"
  # The bar must not re-inline its own shellcheck invocation.
  ! grep -qE '^\s*shellcheck ' "${REPO_ROOT}/scripts/drain/verification-bar.sh"
  ! grep -qE 'exec shellcheck' "${REPO_ROOT}/scripts/drain/verification-bar.sh"
}
