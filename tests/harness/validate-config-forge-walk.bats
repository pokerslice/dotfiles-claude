#!/usr/bin/env bats
# @verifies REQ-511
#
# AB#800 — the walk behind validate-config.sh's "Forge port: no code-host access
# outside scripts/forge/" section scans the whole tree it claims to.
#
# The allowlist is empty, so no stale-entry check fires and a walk that scanned
# nothing would print the same contented "ok" as one that scanned everything.
# What is pinned here:
#   1. the ROOT SET: a direct call site planted under each of scripts/, home/ and
#      .github/workflows/ is reported. The three roots are written out longhand
#      below on purpose: dropping one from the section's roots or from its find
#      turns this file red, which a test deriving the roots from the section
#      could never do;
#   2. the per-root FAIL branch: a root the walk does not reach, and a known
#      file that does not lie under its root, are each a FAIL naming the file;
#   3. find's own failure: a subdirectory the walk cannot enter is a FAIL even
#      though every root's known file is still found;
#   4. a path that merely contains a known file's name does not stand in for it.
#
# The section runs against a COPY of the three roots under BATS_TEST_TMPDIR —
# never the real tree, so a concurrent validate-config.sh run can never observe
# a planted call site (the AB#544 lesson). It is cut out of validate-config.sh
# by its header and the comment that follows it, and run on its own: the whole
# linter takes tens of seconds and checks far more than this file is about.

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
VC="${REPO_ROOT}/scripts/validate-config.sh"
SECTION_START='^echo "== Forge port: no code-host access outside scripts/forge/ =="$'
SECTION_END='^# Negative control: prove the code-host-access pattern actually fires,'

setup_file() {
  local tpl="${BATS_FILE_TMPDIR}/template"
  mkdir -p "$tpl/.github"
  cp -R "${REPO_ROOT}/scripts" "${REPO_ROOT}/home" "$tpl/"
  cp -R "${REPO_ROOT}/.github/workflows" "$tpl/.github/"
}

setup() {
  TREE="${BATS_TEST_TMPDIR}/tree"
  cp -R "${BATS_FILE_TMPDIR}/template" "$TREE"
  WALK="${BATS_TEST_TMPDIR}/walk.sh"
  write_walk "$VC"
}

teardown() {
  # A test that made a directory unreadable gives it back, or bats cannot
  # remove its own temp directory.
  [ -n "${UNREADABLE:-}" ] && chmod 755 "$UNREADABLE"
  true
}

# write_walk <validate-config.sh> — the section, cut out of <file>, as a script
# at $WALK that reports the section's verdict on its last line.
write_walk() {
  grep -qE "$SECTION_START" "$1" || { echo "section header not found in $1"; return 1; }
  grep -qE "$SECTION_END" "$1" || { echo "section end marker not found in $1"; return 1; }
  {
    printf 'set -uo pipefail\nfail=0\n'
    awk -v s="$SECTION_START" -v e="$SECTION_END" '$0 ~ s {on=1} $0 ~ e {on=0} on' "$1"
    printf '\necho "verdict: forge_access=$forge_access"\n'
  } >"$WALK"
  grep -q '^forge_walk_roots=($' "$WALK" || { echo "the cut-out section has no forge_walk_roots"; return 1; }
}

# run_walk — run the section from the copied tree's root.
run_walk() {
  cd "$TREE" || return 1
  run bash "$WALK"
  cd "$REPO_ROOT" || return 1
  echo "--- status=$status"
  echo "$output"
}

@test "REQ-511: the code-host-access walk is clean over an unmodified copy of the tree" {
  run_walk
  [ "$status" -eq 0 ]
  grep -qE '^ok: +the code-host-access walk visited [0-9]+ files without a find error' <<<"$output"
  grep -qE '^ok: +no unallowlisted code-host access outside scripts/forge/$' <<<"$output"
  ! grep -q '^FAIL' <<<"$output" || return 1
  [ "$(tail -n 1 <<<"$output")" = "verdict: forge_access=0" ]
}

# @falsifies section:Forge port: no code-host access outside scripts/forge/
@test "REQ-511: a direct call site planted under each of scripts, home and .github/workflows is reported" {
  local p
  # Longhand: the oracle for the root set (see the header).
  local planted=(
    "scripts/zz-planted-800.sh"
    "home/skills/zz-planted-800.md"
    ".github/workflows/zz-planted-800.yml"
  )
  for p in "${planted[@]}"; do
    printf '%s\n' 'gh pr merge 1 --squash' >"$TREE/$p"
  done

  run_walk
  for p in "${planted[@]}"; do
    grep -qF "FAIL: $p reaches a code host directly (1 call site(s))" <<<"$output" \
      || { echo "the walk did not report the call site planted at $p"; return 1; }
  done
  [ "$(tail -n 1 <<<"$output")" = "verdict: forge_access=1" ]
}

# @falsifies section:Forge port: no code-host access outside scripts/forge/
@test "REQ-511: a root the walk does not reach is a FAIL naming that root's known file" {
  # The tree loses home/'s known file: the walk cannot reach it.
  rm "$TREE/home/hooks/gate-forge-landing.sh"
  run_walk
  grep -qF "did not reach: home/hooks/gate-forge-landing.sh — a clean scan above did not scan every root" <<<"$output"
  ! grep -qE '^ok: +the code-host-access walk visited' <<<"$output" || return 1
  [ "$(tail -n 1 <<<"$output")" = "verdict: forge_access=1" ]
}

# @falsifies section:Forge port: no code-host access outside scripts/forge/
@test "REQ-511: a find edited to skip roots, or a known file outside its root, is a FAIL" {
  local mutated="${BATS_TEST_TMPDIR}/vc-find-scripts-only.sh"
  # shellcheck disable=SC2016  # the literal text of the section's find
  sed 's|find "${forge_walk_dirs\[@\]}" -type f|find scripts -type f|' "$VC" >"$mutated"
  ! cmp -s "$VC" "$mutated" || { echo "the find mutation did not apply"; return 1; }
  write_walk "$mutated"
  run_walk
  grep -qF "did not reach: home/hooks/gate-forge-landing.sh .github/workflows/ci.yml — a clean scan above did not scan every root" <<<"$output"
  [ "$(tail -n 1 <<<"$output")" = "verdict: forge_access=1" ]

  mutated="${BATS_TEST_TMPDIR}/vc-sentinel-outside.sh"
  sed 's#^  "home|home/hooks/gate-forge-landing.sh"$#  "home|scripts/validate-config.sh"#' "$VC" >"$mutated"
  ! cmp -s "$VC" "$mutated" || { echo "the sentinel mutation did not apply"; return 1; }
  write_walk "$mutated"
  run_walk
  grep -qF "did not reach: scripts/validate-config.sh (not under its root home)" <<<"$output"
  [ "$(tail -n 1 <<<"$output")" = "verdict: forge_access=1" ]
}

# @falsifies section:Forge port: no code-host access outside scripts/forge/
@test "REQ-511: a subdirectory the walk cannot enter is a FAIL although every root's known file is found" {
  UNREADABLE="$TREE/home/skills"
  chmod 000 "$UNREADABLE"
  # Precondition: the directory really is unreadable (it is not for root, and
  # then this test would prove nothing).
  if ls "$UNREADABLE" >/dev/null 2>&1; then
    echo "home/skills is still readable after chmod 000 (running as root?)"
    return 1
  fi
  run_walk
  grep -qE "^FAIL: the code-host-access walk's find exited [1-9][0-9]*, reporting any errors below" <<<"$output"
  grep -qF "home/skills" <<<"$output"
  ! grep -qF "did not reach:" <<<"$output" || return 1
  ! grep -qE '^ok: +the code-host-access walk visited' <<<"$output" || return 1
  [ "$(tail -n 1 <<<"$output")" = "verdict: forge_access=1" ]
}

# @falsifies section:Forge port: no code-host access outside scripts/forge/
@test "REQ-511: a path that contains a known file's name does not stand in for it" {
  # home/'s known file is gone, and a file under scripts/ whose path contains
  # "scripts/validate-config.sh home/hooks/gate-forge-landing.sh" is present.
  rm "$TREE/home/hooks/gate-forge-landing.sh"
  mkdir -p "$TREE/scripts/validate-config.sh home/hooks"
  printf '%s\n' '# decoy' >"$TREE/scripts/validate-config.sh home/hooks/gate-forge-landing.sh"
  run_walk
  grep -qF "did not reach: home/hooks/gate-forge-landing.sh — a clean scan above did not scan every root" <<<"$output"
  [ "$(tail -n 1 <<<"$output")" = "verdict: forge_access=1" ]
}
