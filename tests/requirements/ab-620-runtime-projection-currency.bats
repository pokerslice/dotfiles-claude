#!/usr/bin/env bats
# AB620 -- runtime projection currency.
#
# 2026-09-24 (v2 saga retro): an uncommitted PROGRESS.md stopped /new-wi's
# fast-forward and nothing reconciled the runtime afterwards. The tree sat 24
# commits behind origin/main, so the retired agent roster still dispatched,
# five landed skills had no link, and two already-landed adapter fixes
# presented to the operator as open defects. The same retro was itself
# judging the WRONG repo state (the stale working tree) when it decided which
# defects were still open.
#
# AB620 closes both ends of that gap across three skills:
#   1. new-wi/SKILL.md   -- after the fast-forward, RECONCILE THE RUNTIME:
#      run install.sh --check; on drift run install.sh then re-check; a
#      non-zero --check is a STOP; report a four-part final state.
#   2. drain/SKILL.md    -- Preflight step 1 must ASSERT runtime currency
#      before claiming anything: rev-list HEAD..origin/main is 0 AND
#      install.sh --check exits 0; either non-zero is a systemic blocker.
#   3. retro/SKILL.md    -- judge evidence from origin/main, not the working
#      tree: git fetch + rev-list, read via git show origin/main:<path> when
#      behind; a defect is not open until shown absent from origin/main.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
NEW_WI="${REPO_ROOT}/home/skills/new-wi/SKILL.md"
DRAIN="${REPO_ROOT}/home/skills/drain/SKILL.md"
RETRO="${REPO_ROOT}/home/skills/retro/SKILL.md"

# -----------------------------------------------------------------------------
# 1. new-wi/SKILL.md -- reconcile the runtime after the fast-forward
# -----------------------------------------------------------------------------

@test "AB620 new-wi: the clean path runs install.sh --check after the fast-forward" {
  grep -qiE 'scripts/install\.sh[[:space:]]+--check' "$NEW_WI"
}

@test "AB620 new-wi: drift re-runs install.sh then re-checks" {
  content=$(tr '\n' ' ' < "$NEW_WI")
  grep -qiE 'on any drift[^.]*scripts/install\.sh' <<<"$content"
  grep -qiE 're-check' <<<"$content"
}

@test "AB620 new-wi: a non-zero install.sh --check is a STOP, not a note" {
  grep -qiE 'non-zero .--check. is a \*\*stop\*\*, not a note' "$NEW_WI"
}

@test "AB620 new-wi: the final-state report is four-part and names install.sh --check clean" {
  content=$(tr '\n' ' ' < "$NEW_WI")
  grep -qiE 'install\.sh --check. clean' <<<"$content"
  grep -qiE 'report all four; three of them is not the state' <<<"$content"
}

# -----------------------------------------------------------------------------
# 2. drain/SKILL.md -- Preflight step 1 asserts runtime currency
# -----------------------------------------------------------------------------

@test "AB620 drain: Preflight step 1 asserts rev-list HEAD..origin/main is 0" {
  content=$(tr '\n' ' ' < "$DRAIN")
  grep -qiE 'git rev-list --count[[:space:]]+HEAD\.\.origin/main' <<<"$content"
}

@test "AB620 drain: Preflight step 1 also asserts install.sh --check exits 0" {
  content=$(tr '\n' ' ' < "$DRAIN")
  grep -qiE 'scripts/install\.sh --check.{0,40}exits.{0,10}0' <<<"$content"
}

@test "AB620 drain: either non-zero is called a systemic blocker" {
  content=$(tr '\n' ' ' < "$DRAIN")
  grep -qiE 'either one non-zero is a \*\*systemic\*\*' <<<"$content"
}

# -----------------------------------------------------------------------------
# 3. retro/SKILL.md -- judge evidence from origin/main, not the working tree
# -----------------------------------------------------------------------------

@test "AB620 retro: has a section requiring evidence be judged from origin/main" {
  grep -qiE 'Judge the repo from .origin/main.' "$RETRO"
}

@test "AB620 retro: fetches origin and states the rev-list count before reading evidence" {
  content=$(tr '\n' ' ' < "$RETRO")
  grep -qiE 'git fetch origin' <<<"$content"
  grep -qiE 'git rev-list --count[[:space:]]+HEAD\.\.origin/main' <<<"$content"
}

@test "AB620 retro: when behind, files are read via git show origin/main, not disk" {
  grep -qiE 'git show origin/main:' "$RETRO"
}

@test "AB620 retro: a defect is not open until shown absent from origin/main" {
  grep -qiE 'a defect is not open until it is shown absent from .origin/main.' "$RETRO"
}

# -----------------------------------------------------------------------------
# Executable fixture: the documented `git rev-list --count HEAD..origin/main`
# actually measures "commits behind", not "commits ahead". Built as a local
# bare repo standing in for origin, entirely under BATS_TEST_TMPDIR, so this
# runs offline and never touches the scanned repo tree. Catches a future
# HEAD..origin/main -> origin/main..HEAD inversion in any of the three skills.
# -----------------------------------------------------------------------------

@test "AB620 fixture: rev-list HEAD..origin/main reports N when HEAD is N commits behind" {
  local origin work behind_count
  origin="$BATS_TEST_TMPDIR/origin.git"
  work="$BATS_TEST_TMPDIR/work"

  git init --bare -q "$origin"

  git -c init.defaultBranch=main init -q "$work"
  git -C "$work" config user.email "test@example.com"
  git -C "$work" config user.name "Test"
  git -C "$work" remote add origin "$origin"

  # First commit: shared ancestor.
  printf 'base\n' > "$work/file.txt"
  git -C "$work" add file.txt
  git -C "$work" commit -q -m "base"
  git -C "$work" push -q origin HEAD:refs/heads/main

  # Capture the shared point as the local clone's HEAD (simulates the
  # working tree not yet having the commits that follow).
  local behind_ref
  behind_ref="$(git -C "$work" rev-parse HEAD)"

  # Advance origin by 3 more commits that the local tree never fetches yet.
  for i in 1 2 3; do
    printf 'change-%s\n' "$i" > "$work/file.txt"
    git -C "$work" add file.txt
    git -C "$work" commit -q -m "advance $i"
    git -C "$work" push -q origin HEAD:refs/heads/main
  done

  # Now roll the local working tree back to the shared ancestor and fetch,
  # so HEAD is 3 commits behind the fetched origin/main ref -- exactly the
  # scenario the skills' documented command must detect.
  git -C "$work" checkout -q "$behind_ref"
  git -C "$work" fetch -q origin

  behind_count="$(git -C "$work" rev-list --count HEAD..origin/main)"
  [ "$behind_count" -eq 3 ]

  # Sanity: the inverted direction would read 0 (HEAD has nothing origin
  # lacks), proving a future accidental inversion would silently pass as
  # "up to date" instead of failing loudly.
  local ahead_count
  ahead_count="$(git -C "$work" rev-list --count origin/main..HEAD)"
  [ "$ahead_count" -eq 0 ]
}
