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

# AB#869: macOS mktemp without a template ignores TMPDIR, so the agent sandbox
# cannot run a script or test that calls it. validate-config.sh carries the
# shell-source lint that keeps every call templated under TMPDIR. This runs it
# over a COPY of scripts/, home/ and tests/ with three planted calls (a bats
# file, an extensionless sh script found by its shebang, and a bash fence in a
# skill) beside decoys it must pass (a templated call, a comment, prose outside
# a fence), and asserts the section names exactly the planted calls. Exact
# equality also proves the real trees, this file and the gate itself raise
# nothing. The word is assembled at run time so this file holds no literal
# template-less call.
# @falsifies section:No template-less mktemp in scripts/, home/ or tests/ (AB#869)
@test "lint: validate-config.sh fails on a template-less mktemp and names exactly the planted calls" {
  local w="mk"; w="${w}temp"
  local T="${BATS_TEST_TMPDIR}/tree"
  mkdir -p "$T"
  cp -R "${REPO_ROOT}/scripts" "${REPO_ROOT}/home" "${REPO_ROOT}/tests" "$T/"
  mkdir -p "$T/tests/planted" "$T/home/skills/planted"
  {
    echo '#!/usr/bin/env bats'
    echo '@test "planted" {'
    echo "  d=\"\$($w -d)\""
    echo "  ok=\"\$($w \"\${TMPDIR:-/tmp}/ok.XXXXXX\")\""
    echo "  # $w is prose in a comment"
    echo '}'
  } >"$T/tests/planted/planted.bats"
  {
    echo '#!/bin/sh'
    echo "f=\`$w\`"
  } >"$T/scripts/planted-tool"
  {
    echo "$w -d at the start of a prose line"
    echo '```bash'
    echo "x=\$($w -d)"
    echo '```'
  } >"$T/home/skills/planted/SKILL.md"

  run bash "$T/scripts/validate-config.sh"
  [ "$status" -ne 0 ]
  local section hits
  section="$(awk '/^== No template-less mktemp/{p=1; next} /^== /{p=0} p' <<<"$output")"
  [ -n "$section" ] || { echo "the section did not run"; false; }
  hits="$(sed -n 's/^FAIL: \(\.\/[^:]*:[0-9]*\):.*/\1/p' <<<"$section" | LC_ALL=C sort | tr '\n' ' ')"
  echo "hits: [$hits]"
  [ "$hits" = "./home/skills/planted/SKILL.md:3 ./scripts/planted-tool:2 ./tests/planted/planted.bats:3 " ]
}
