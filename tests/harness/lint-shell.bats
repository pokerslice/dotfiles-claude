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
# shell-source lint that keeps every call templated under TMPDIR. This test
# pins the section's OWN verdict, not validate-config.sh's overall exit (a
# copy of only scripts/, home/ and tests/ fails other sections anyway, which
# would make an exit-status assertion vacuous): it cuts the section out of
# validate-config.sh — from its scan function to the end of its negative
# control — and runs it alone, with `fail=0` before it and `exit "$fail"`
# after, over a COPY of scripts/, home/ and tests/.
#   1. Unplanted, the section must exit 0 and print its ok: line — so the real
#      trees, this file and the gate itself raise nothing.
#   2. Planted, it must exit 1 and name exactly the planted calls: one per call
#      shape the gate claims to see (a bats file, an extensionless sh script
#      found by its shebang, a bash fence in a skill), beside decoys it must
#      pass (templated calls in the same shapes, a comment, prose outside a
#      fence). Exit 1 there comes from this section alone, so dropping its
#      `fail=1` turns this test red.
# The word is assembled at run time so this file holds no literal
# template-less call.
# @falsifies section:No template-less mktemp in scripts/, home/ or tests/ (AB#869)
@test "lint: validate-config.sh fails on a template-less mktemp and names exactly the planted calls" {
  local w="mk"; w="${w}temp"
  local t='"${TMPDIR:-/tmp}/ok.XXXXXX"'
  local T="${BATS_TEST_TMPDIR}/tree" seam="${BATS_TEST_TMPDIR}/section.sh"
  {
    echo 'set -uo pipefail'
    echo 'fail=0'
    sed -n '/^mktemp_untemplated_scan() {$/,/^rm -rf "\$mt_neg_dir"$/p' "${REPO_ROOT}/scripts/validate-config.sh"
    echo 'exit "$fail"'
  } >"$seam"
  grep -q '^echo "== No template-less mktemp in scripts/, home/ or tests/ (AB#869) =="$' "$seam" \
    || { echo "the section could not be cut out of validate-config.sh"; false; }
  mkdir -p "$T"
  cp -R "${REPO_ROOT}/scripts" "${REPO_ROOT}/home" "${REPO_ROOT}/tests" "$T/"

  run bash -c 'cd "$1" && bash "$2"' _ "$T" "$seam"
  echo "unplanted: status $status"; echo "$output"
  [ "$status" -eq 0 ]
  grep -q '^ok:   no template-less mktemp in scripts/, home/ or tests/' <<<"$output"
  ! grep -q '^FAIL' <<<"$output"

  mkdir -p "$T/tests/planted" "$T/home/skills/planted"
  {
    echo '#!/usr/bin/env bats'
    echo '@test "planted" {'
    echo "  d=\"\$($w -d)\""
    echo "  ok=\"\$($w $t)\""
    echo "  # $w is prose in a comment"
    echo "  run $w -d"
    echo "  run $w -d $t"
    echo "  TMPDIR=/x $w -d"
    echo "  LC_ALL=C $w -d $t"
    echo "  i=\$(/usr/bin/$w)"
    echo "  case \$x in a) $w -d ;; esac"
    echo "  case \$x in a) $w -d $t ;; esac"
    echo "  bash -c \"$w\""
    echo "  sh -c '$w'"
    echo "  bash -lc '$w -d'"
    echo "  bash -c '$w -d $t'"
    echo "  a=\$($w) b=\$($w -d $t)"
    echo "  g=\$($w 2>\"\$LOG_XXX\")"
    echo "  h=\$($w -t h.XXXXXX)"
    echo "  p=\$($w -d 2>/dev/null $t)"
    echo "  env -i PATH=/x $w -d"
    echo "  timeout 10 $w -d"
    echo "  find . | xargs -0 $w"
    echo "  y=\$(\"$w\" -d)"
    echo "  \\$w -d"
    echo "  eval \"$w -d\""
    echo "  m=\$($w -d -p \"\$LOG_XXX\")"
    echo "  n=\$($w \"\$TMPL_XXX\")"
    echo "  command -v $w >/dev/null"
    echo "  env -i PATH=/x $w -d $t"
    echo "  y=\$(\"$w\" -d $t)"
    echo "  m=\$($w -d -p \"\$TMPDIR\" $t)"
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

  run bash -c 'cd "$1" && bash "$2"' _ "$T" "$seam"
  echo "planted: status $status"; echo "$output"
  [ "$status" -eq 1 ]
  local section hits
  section="$(awk '/^== No template-less mktemp/{p=1; next} /^== /{p=0} p' <<<"$output")"
  [ -n "$section" ] || { echo "the section did not run"; false; }
  ! grep -q '^ok:   no template-less mktemp' <<<"$section"
  hits="$(sed -n 's/^FAIL: \(\.\/[^:]*:[0-9]*\):.*/\1/p' <<<"$section" | LC_ALL=C sort -t: -k1,1 -k2,2n | tr '\n' ' ')"
  echo "hits: [$hits]"
  [ "$hits" = "./home/skills/planted/SKILL.md:3 ./scripts/planted-tool:2 ./tests/planted/planted.bats:3 ./tests/planted/planted.bats:6 ./tests/planted/planted.bats:8 ./tests/planted/planted.bats:10 ./tests/planted/planted.bats:11 ./tests/planted/planted.bats:13 ./tests/planted/planted.bats:14 ./tests/planted/planted.bats:15 ./tests/planted/planted.bats:17 ./tests/planted/planted.bats:18 ./tests/planted/planted.bats:19 ./tests/planted/planted.bats:21 ./tests/planted/planted.bats:22 ./tests/planted/planted.bats:23 ./tests/planted/planted.bats:24 ./tests/planted/planted.bats:25 ./tests/planted/planted.bats:26 ./tests/planted/planted.bats:27 ./tests/planted/planted.bats:28 " ]
}
