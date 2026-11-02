# feedback-intake-pin.bash — the one helper that rewrites the harness's pinned
# intake constant (scripts/feedback/github-issues.sh FEEDBACK_INTAKE_GITHUB_REPO)
# in a SCRATCH copy, for the three suites that need another value there:
# feedback-port.bats (pin_intake, unpin_intake), feedback-bridge.bash
# (pin_bridge, unpin_bridge, so every feedback-bridge*.bats) and
# harness-feedback.bats (scratch_harness).
#
# The harness ships the constant pinned (AB#761). Tests that send point a copy
# at the gh stub's intake, the no-intake path empties it, and the bridge's
# discriminator test makes it malformed. The real file is only ever read (by the
# callers' cp); this helper refuses any path outside $BATS_TEST_TMPDIR.

# set_intake_constant <caller> <file> <owner/repo|""|any value> — rewrite the one
# FEEDBACK_INTAKE_GITHUB_REPO assignment of <file>, whatever its value, to the
# given value. Fails loudly, naming <caller>, unless <file>'s directory,
# resolved physically (so a ".." segment or a symlink cannot climb out), is under
# the physically resolved $BATS_TEST_TMPDIR, the value holds no character the
# rewrite cannot carry (| & \ " or a newline) or the sourced copy would expand
# ($ or a backtick), there is exactly one such assignment line, and it now holds
# the value.
set_intake_constant() {
  local who="$1" f="$2" repo="$3" n nl root dir
  nl='
'
  root="$(cd "${BATS_TEST_TMPDIR:?set_intake_constant runs only under bats}" && pwd -P)" || return 1
  dir="$(cd "$(dirname "$f")" 2>/dev/null && pwd -P)" || dir=""
  # DEFERRED: AB#877 (guard refuses a file directly in BATS_TEST_TMPDIR; consider mktemp for the .new write)
  case "$dir" in
    "$root"/*) ;;
    *) echo "${who}: refusing to rewrite ${f}: not a scratch copy under \$BATS_TEST_TMPDIR" >&2; return 1 ;;
  esac
  case "$repo" in
    *'|'*|*'&'*|*'\'*|*'"'*|*'$'*|*'`'*|*"$nl"*)
      echo "${who}: the intake value '${repo}' holds a character the rewrite cannot carry" >&2; return 1 ;;
  esac
  n="$(grep -c '^FEEDBACK_INTAKE_GITHUB_REPO="[^"]*"$' "$f" || true)"
  [ "$n" -eq 1 ] || { echo "${who}: ${n} FEEDBACK_INTAKE_GITHUB_REPO assignments in ${f}, expected 1" >&2; return 1; }
  sed "s|^FEEDBACK_INTAKE_GITHUB_REPO=\"[^\"]*\"\$|FEEDBACK_INTAKE_GITHUB_REPO=\"${repo}\"|" "$f" >"${f}.new"
  mv "${f}.new" "$f"
  grep -qxF "FEEDBACK_INTAKE_GITHUB_REPO=\"${repo}\"" "$f" || { echo "${who}: the intake constant was not rewritten in ${f}" >&2; return 1; }
}
