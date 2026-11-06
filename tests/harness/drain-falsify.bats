#!/usr/bin/env bats
#
# scripts/drain/falsify.sh (AB#546 falsification-as-evidence, mechanised) and
# scripts/drain/check-batch-belongs.sh (AB#597 wrong-backlog belt). Both replace
# a fragile manual step from the AB#592–598 drain with a checkable mechanism.

setup() {
  REPO="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  FAL="${REPO}/scripts/drain/falsify.sh"
  BEL="${REPO}/scripts/drain/check-batch-belongs.sh"
  TMP="$(mktemp -d "${TMPDIR:-/tmp}/drain-falsify.XXXXXX")"
}
teardown() {
  [ -n "${TMP:-}" ] && rm -rf "$TMP"
  true
}

# Portable octal-mode of a file. `stat -f` means --file-system on GNU (it does
# NOT error, it prints FS info to stdout), so a `stat -f … || stat -c …` idiom
# pollutes the result on Linux — detect GNU stat by --version instead, the same
# way the adapters detect GNU date.
_mode() {
  if stat --version >/dev/null 2>&1; then stat -c '%a' "$1"; else stat -f '%Lp' "$1"; fi
}

# A worktree whose base has NO feature and whose branch adds the feature plus a
# NEW test that depends on it. Sets W and BASE in the CALLER's shell — never via
# command substitution, which would trap BASE in a subshell.
_fixture() {
  W="$TMP/repo"
  mkdir -p "$W"
  git -C "$W" init -q
  git -C "$W" config user.email t@t
  git -C "$W" config user.name t
  printf 'feature() { return 1; }\n' >"$W/impl.sh"
  git -C "$W" add impl.sh
  git -C "$W" commit -qm base
  BASE="$(git -C "$W" rev-parse HEAD)"
  printf 'feature() { return 0; }\n' >"$W/impl.sh"
  printf '. ./impl.sh; feature && echo PASS || { echo FAIL; exit 1; }\n' >"$W/test.sh"
  git -C "$W" add impl.sh test.sh
  git -C "$W" commit -qm feat
}

@test "falsify: a test that depends on the impl fails on base (exit 0, falsified)" {
  _fixture
  run bash "$FAL" --worktree "$W" --base "$BASE" --impl impl.sh --test 'bash test.sh' --quiet
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.falsified')" = "true" ]
}

@test "falsify: restores the working tree byte-for-byte afterwards" {
  _fixture
  before="$(cat "$W/impl.sh")"
  run bash "$FAL" --worktree "$W" --base "$BASE" --impl impl.sh --test 'bash test.sh' --quiet
  [ "$status" -eq 0 ]
  [ "$(cat "$W/impl.sh")" = "$before" ]
}

@test "falsify: a test that does NOT depend on the impl passes on base (exit 3)" {
  _fixture
  run bash "$FAL" --worktree "$W" --base "$BASE" --impl impl.sh --test 'true' --quiet
  echo "status=$status output=$output"
  [ "$status" -eq 3 ]
  [ "$(printf '%s' "$output" | jq -r '.falsified')" = "false" ]
}

@test "falsify: a base that does not resolve fails closed (exit 65), not silently green" {
  _fixture
  run bash "$FAL" --worktree "$W" --base 0000000000000000000000000000000000000000 --impl impl.sh --test 'true' --quiet
  [ "$status" -eq 65 ]
}

@test "falsify AB#621: a test whose runner is not on PATH (exit 127) fails closed, not falsified" {
  _fixture
  # The reported bug: a clean clone missing bats/jq makes the test command exit
  # 127, which the old code counted as 'the test failed on base' -> a green
  # falsification from a missing tool. It must be CANNOT FALSIFY (exit 65).
  run bash "$FAL" --worktree "$W" --base "$BASE" --impl impl.sh --test 'definitely-not-a-real-command-xyzzy' --quiet
  echo "status=$status output=$output"
  [ "$status" -eq 65 ]
  [[ "$output" == *"CANNOT FALSIFY"* ]]
  # crucially: never reported as evidence
  [[ "$output" != *'"falsified":true'* ]]
}

@test "falsify AB#621: a test command present but not executable (exit 126) fails closed, not falsified" {
  _fixture
  printf '#!/bin/sh\necho ran\n' >"$W/runner.sh"   # deliberately NOT chmod +x
  git -C "$W" add runner.sh; git -C "$W" commit -qm runner
  run bash "$FAL" --worktree "$W" --base "$BASE" --impl impl.sh --test './runner.sh' --quiet
  echo "status=$status output=$output"
  [ "$status" -eq 65 ]
  [[ "$output" == *"CANNOT FALSIFY"* ]]
  [[ "$output" != *'"falsified":true'* ]]
}

@test "falsify AB627: a signal-killed test (128+N) is CANNOT-FALSIFY, not falsified" {
  _fixture
  # The test process terminates on SIGTERM -> exit 143 (128+15): a crash, not a
  # clean test failure. Must be CANNOT FALSIFY, never falsified:true.
  run bash "$FAL" --worktree "$W" --base "$BASE" --impl impl.sh --test 'kill -TERM $$' --quiet
  echo "status=$status output=$output"
  [ "$status" -eq 65 ]
  [[ "$output" == *"killed by a signal"* ]]
  [[ "$output" != *'"falsified":true'* ]]
}

@test "falsify AB627: refuses to revert falsify.sh's own running file (self-reference)" {
  # Reverting the running script mid-execution corrupts the interpreter. Run a COPY
  # of falsify.sh pointed at itself: the guard must fire BEFORE any revert, so no
  # file is touched. Uses a copy (never the real repo) so a broken guard cannot
  # damage this checkout.
  W="$TMP/selfref"; mkdir -p "$W/scripts/drain"
  git -C "$W" init -q; git -C "$W" config user.email t@t; git -C "$W" config user.name t
  cp "$FAL" "$W/scripts/drain/falsify.sh"
  git -C "$W" add -A; git -C "$W" commit -qm base
  run bash "$W/scripts/drain/falsify.sh" --worktree "$W" --base HEAD \
      --impl scripts/drain/falsify.sh --test 'true' --quiet
  echo "status=$status output=$output"
  [ "$status" -eq 65 ]
  [[ "$output" == *"own running file"* ]]
}

@test "belongs: every item carrying the component passes (exit 0)" {
  run bash -c "echo '[{\"id\":1,\"fields\":{\"C\":\"252\"}},{\"id\":2,\"fields\":{\"C\":\"252\"}}]' | bash '$BEL' --items - --field '.fields.C' --value 252 --quiet"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.belongs')" = "true" ]
}

@test "belongs: a mismatched OR an unset component both stop the batch (exit 3, fail closed)" {
  run bash -c "echo '{\"items\":[{\"id\":1,\"fields\":{\"C\":\"252\"}},{\"number\":2,\"fields\":{\"C\":\"999\"}},{\"id\":3,\"fields\":{}}]}' | bash '$BEL' --items - --field '.fields.C' --value 252 --quiet"
  echo "status=$status output=$output"
  [ "$status" -eq 3 ]
  [ "$(printf '%s' "$output" | jq -r '.foreign | length')" -eq 2 ]
}

@test "belongs: a malformed field path fails closed (exit 65), not green" {
  run bash -c "echo '[]' | bash '$BEL' --items - --field '.fields[' --value 252 --quiet"
  [ "$status" -eq 65 ]
}

@test "falsify: a NEW file (absent at base) is falsified by deletion and restored with its mode" {
  W="$TMP/nf"; mkdir -p "$W"
  git -C "$W" init -q; git -C "$W" config user.email t@t; git -C "$W" config user.name t
  printf 'x\n' >"$W/keep.txt"; git -C "$W" add keep.txt; git -C "$W" commit -qm base
  BASE="$(git -C "$W" rev-parse HEAD)"
  # A NEW executable file the branch adds, and a test that depends on it.
  printf 'feature() { return 0; }\n' >"$W/new.sh"; chmod 755 "$W/new.sh"
  printf '. ./new.sh; feature && echo PASS || { echo FAIL; exit 1; }\n' >"$W/t.sh"
  git -C "$W" add new.sh t.sh; git -C "$W" commit -qm feat
  before_mode="$(_mode "$W/new.sh")"

  # A restrictive umask so a plain (non -p) cp restore would DROP the mode —
  # this is what lets the mode-preservation assertion fail on a regression.
  umask 077
  run bash "$FAL" --worktree "$W" --base "$BASE" --impl new.sh --test 'bash t.sh' --quiet
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.falsified')" = "true" ]   # deleting the new file fails t.sh on base
  [ -f "$W/new.sh" ]                                              # restored
  after_mode="$(_mode "$W/new.sh")"
  [ "$before_mode" = "$after_mode" ]                             # mode preserved (cp -p)
}

@test "falsify: refuses a symlinked --impl instead of writing through it (exit 65)" {
  _fixture
  outside="$TMP/outside.txt"; printf 'do not touch\n' >"$outside"
  rm "$W/impl.sh"; ln -s "$outside" "$W/impl.sh"
  run bash "$FAL" --worktree "$W" --base "$BASE" --impl impl.sh --test 'true' --quiet
  echo "status=$status output=$output"
  [ "$status" -eq 65 ]
  [[ "$output" == *symlink* ]]
  [ "$(cat "$outside")" = "do not touch" ]
}

@test "falsify: refuses an --impl under a symlinked directory (containment, exit 65)" {
  _fixture
  # A directory INSIDE the worktree that is actually a symlink to outside it.
  outdir="$TMP/outdir"; mkdir -p "$outdir"; printf 'do not touch\n' >"$outdir/impl.sh"
  ln -s "$outdir" "$W/linkdir"
  run bash "$FAL" --worktree "$W" --base "$BASE" --impl linkdir/impl.sh --test 'true' --quiet
  echo "status=$status output=$output"
  [ "$status" -eq 65 ]
  [ "$(cat "$outdir/impl.sh")" = "do not touch" ]
}
