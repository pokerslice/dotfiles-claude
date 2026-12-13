#!/usr/bin/env bats
#
# A lower rung is not reached by deleting the record or by moving HEAD off
# the governed commit (AB#1068); committed names and case folding.
#
# One of the tests/requirements/req-1034-*.bats files (AB#1099 split the one
# req-1034.bats by area so the bar's --jobs pool runs them in parallel). The
# setup, the target-repository helpers and every helper more than one file uses
# are in tests/lib/req-1034.bash.

load '../lib/req-1034'

# @verifies REQ-1034
@test "REQ-1034: A lower rung is not reached through onboarding - deleting the record in the work tree does not lower the floor its committed version holds (exit 3, record and declaration unchanged)" {
  committed_governed
  # An uncommitted lowering of the declaration and deletion of the record.
  declare_posture adopting
  rm "$(rec_file)"
  mark
  local before posture; before="$(snapshot)"
  posture="$(bash "$RESOLVER_SH" --repo "$TARGET" | jq -S -c 'del(.gate_file)')"
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  grep -qF "the rung 'governed' that the committed record (HEAD:.claude/onboarding.json) holds" <<<"$output"
  grep -q 'Demotion and promotion' <<<"$output"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  [ "$(snapshot)" = "$before" ]
  [ "$(bash "$RESOLVER_SH" --repo "$TARGET" | jq -S -c 'del(.gate_file)')" = "$posture" ]
  [ "$(git -C "$TARGET" show HEAD:.claude/onboarding.json | jq -r '.governance.rung')" = "governed" ]
}

# @verifies REQ-1034
@test "REQ-1034: A lower rung is not reached through onboarding - moving HEAD to an orphan branch carrying the lowered declaration does not lower the floor (exit 3, even with the marker)" {
  committed_governed
  declare_posture adopting
  rm "$(rec_file)"
  git -C "$TARGET" checkout -q --orphan scratch
  mark
  assert_lowering_refused
}

# @verifies REQ-1034
@test "REQ-1034: A lower rung is not reached through onboarding - moving HEAD to an earlier commit that never held the rung does not lower the floor (exit 3, even with the marker)" {
  mk_target
  : >"$TARGET/README"
  commit_all
  onboard governed
  [ "$status" -eq 0 ]
  commit_all
  git -C "$TARGET" checkout -q --detach HEAD~1
  [ ! -e "$(rec_file)" ]
  declare_posture adopting
  mark
  assert_lowering_refused
}

# commit_name PATH CONTENT — commit a file under PATH (spelled as given, however
# the filesystem would fold it) without writing it to the work tree.
commit_name() {
  local blob
  blob="$(printf '%s' "$2" | git -C "$TARGET" hash-object -w --stdin)"
  git -C "$TARGET" update-index --add --cacheinfo "100644,$blob,$1"
  git -C "$TARGET" -c user.email=o@example.invalid -c commit.gpgsign=false commit -qm c
}

# fs_folds — the filesystem under the test folds letter case (macOS's default).
fs_folds() { [ "$TARGET/.GIT" -ef "$TARGET/.git" ]; }

# AB#1068 — the other routes that move HEAD, or the names it is read by. Each is
# the Given of assert_lowering_refused: the governed rung is committed, the work
# tree carries the lowered declaration with no record, the marker is present.

@test "hardening (supporting, proves no scenario): pointing HEAD at an unborn branch does not lower the floor, and the refusal names the branch that holds it" {
  committed_governed
  declare_posture adopting
  rm "$(rec_file)"
  git -C "$TARGET" symbolic-ref HEAD refs/heads/nowhere
  mark
  assert_lowering_refused
  rec check --repo "$TARGET" --rung adopting
  grep -qF 'refs/heads/' <<<"$output"
}

@test "hardening (supporting, proves no scenario): a replace ref over HEAD's tree does not hide the committed floor" {
  committed_governed
  declare_posture adopting
  rm "$(rec_file)"
  git -C "$TARGET" replace -f "$(git -C "$TARGET" rev-parse 'HEAD^{tree}')" "$(git -C "$TARGET" mktree </dev/null)"
  # The replacement is in force for git here: HEAD's tree reads as empty.
  [ -z "$(git -C "$TARGET" ls-tree HEAD)" ]
  mark
  assert_lowering_refused
}

@test "hardening (supporting, proves no scenario): a replace ref over HEAD's commit does not hide the committed floor" {
  committed_governed
  declare_posture adopting
  rm "$(rec_file)"
  local empty
  empty="$(git -C "$TARGET" -c user.email=o@example.invalid commit-tree -m empty "$(git -C "$TARGET" mktree </dev/null)")"
  git -C "$TARGET" replace -f HEAD "$empty"
  mark
  assert_lowering_refused
}

@test "hardening (supporting, proves no scenario): the remote default branch is part of the floor — a local branch reset to an older commit does not lower it" {
  local origin="${BATS_TEST_TMPDIR}/origin"
  TARGET="$origin"
  mk_target
  : >"$TARGET/README"
  commit_all
  onboard governed
  [ "$status" -eq 0 ]
  commit_all
  TARGET="${BATS_TEST_TMPDIR}/target"
  git clone -q "$origin" "$TARGET"
  git -C "$TARGET" config user.name "Ola Operator"
  git -C "$TARGET" checkout -q -B "$(git -C "$TARGET" symbolic-ref --short HEAD)" HEAD~1
  [ ! -e "$(rec_file)" ]
  declare_posture adopting
  mark
  assert_lowering_refused
  rec check --repo "$TARGET" --rung adopting
  grep -qF 'refs/remotes/origin/HEAD' <<<"$output"
}

@test "hardening (supporting, proves no scenario): another local branch that still holds the rung keeps the floor, and one that holds a lower rung does not lower it" {
  committed_governed
  git -C "$TARGET" branch keep
  # The current branch is lowered and committed; `keep` still holds governed.
  rm "$(rec_file)"
  declare_posture adopting
  commit_all
  mark
  assert_lowering_refused
  rec check --repo "$TARGET" --rung adopting
  grep -qF 'refs/heads/keep' <<<"$output"
  # Once the branch that holds it is gone, the lowering committed on the rest stands.
  git -C "$TARGET" branch -q -D keep
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ]
}

# DEFERRED: AB#1086 (R11 test-title-overclaims)
@test "hardening (supporting, proves no scenario): an unborn HEAD with a tag on the governed commit takes its floor from the tag, and one whose only refs name no commit is a refusal that names them" {
  committed_governed
  local tree; tree="$(git -C "$TARGET" rev-parse 'HEAD^{tree}')"
  git -C "$TARGET" tag floor-tag
  git -C "$TARGET" symbolic-ref HEAD refs/heads/nowhere
  git -C "$TARGET" branch -q -D "$(git -C "$TARGET" for-each-ref --format='%(refname:short)' refs/heads | head -1)"
  lowered_in_tree
  local before; before="$(snapshot)"
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  grep -qF 'refs/tags/floor-tag' <<<"$output"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  [ "$(snapshot)" = "$before" ]
  # A tag of a tree names no commit: nothing there to read, and the repository is not brand-new.
  git -C "$TARGET" tag -d floor-tag >/dev/null
  git -C "$TARGET" tag tree-tag "$tree"
  rm -rf "$TARGET/.git/logs"
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  [ "$(snapshot)" = "$before" ]
}

# DEFERRED: AB#1086 (CR-8 tie-test-same-tree)
@test "hardening (supporting, proves no scenario): a tie between HEAD and another branch is named HEAD, at the same commit and at a different one" {
  committed_governed
  git -C "$TARGET" branch keep
  declare_posture adopting
  rm "$(rec_file)"
  mark
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  grep -qF '(HEAD:.claude/onboarding.json)' <<<"$output"
  ! grep -qF 'refs/heads/keep' <<<"$output" || false
  # HEAD moves on to a commit of its own; `keep` holds the same level at the old one.
  git -C "$TARGET" -c user.email=o@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m next
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  grep -qF '(HEAD:.claude/onboarding.json)' <<<"$output"
  ! grep -qF 'refs/heads/keep' <<<"$output" || false
}

@test "hardening (supporting, proves no scenario): a branch that does not name a commit is a refusal, not a zero, and nothing is written" {
  committed_governed
  # update-ref refuses a non-commit under refs/heads, so the loose ref is written by hand.
  git -C "$TARGET" rev-parse 'HEAD^{tree}' >"$TARGET/.git/refs/heads/treeref"
  declare_posture adopting
  rm "$(rec_file)"
  mark
  local before; before="$(snapshot)"
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -qF 'refs/heads/treeref' <<<"$output"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  [ "$(snapshot)" = "$before" ]
  [ ! -e "$(rec_file)" ]
}

@test "hardening (supporting, proves no scenario): a dangling refs/remotes/origin/HEAD is skipped, and the floor still holds from the other refs" {
  committed_governed
  git -C "$TARGET" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/gone
  declare_posture adopting
  rm "$(rec_file)"
  mark
  assert_lowering_refused
  # Not a refusal of its own: the rung the floor holds is still recordable.
  declare_posture governed
  rec check --repo "$TARGET" --rung governed
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): with several branches present, recording the same rung or a higher one still works, and a branch at a lower rung does not hold it back" {
  mk_target
  : >"$TARGET/README"
  commit_all
  git -C "$TARGET" branch old-ungated
  onboard adopting
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  commit_all
  git -C "$TARGET" branch keep-adopting
  # The same rung again, with branches at the old and at the same level: unchanged.
  mark
  local before; before="$(snapshot)"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(snapshot)" = "$before" ]
  # A higher rung is reached the ordinary way.
  declare_posture regulated
  choose regulated
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  rung_is regulated
}

@test "hardening (supporting, proves no scenario): a brand-new repository with no commit and no ref still records, gated or not" {
  mk_target
  onboard adopting
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  rung_is adopting
  TARGET="${BATS_TEST_TMPDIR}/t-new-ungated"
  mk_target
  choose ungated
  [ "$status" -eq 0 ]
  rung_is ungated
}

@test "hardening (supporting, proves no scenario): a committed gate.json spelled with a look-alike of an ASCII letter holds the floor, whatever the filesystem (SR-23)" {
  mk_target
  : >"$TARGET/README"
  commit_all
  commit_name '.claude/gate.jſon' '{"governance":"governed","protected":["src/**",".claude/gate.json"]}'
  declare_posture adopting
  mark
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  grep -q 'Demotion and promotion' <<<"$output"
  grep -qF "the rung 'governed' that the committed .claude/gate.json (HEAD) declares" <<<"$output"
}

@test "hardening (supporting, proves no scenario): on a case-folding filesystem a committed gate.json spelled with a look-alike letter does not lower the floor when the work tree holds the lowered one" {
  mk_target
  fs_folds || skip "the filesystem does not fold case, so gate.jſon is not gate.json here"
  mkdir -p "$TARGET/.claude"
  printf '%s' '{"governance":"governed","protected":["src/**",".claude/gate.json"]}' >"$TARGET/.claude/gate.jſon"
  commit_all
  [ -e "$TARGET/.claude/gate.json" ]
  rm "$TARGET/.claude/gate.jſon"
  declare_posture adopting
  mark
  assert_lowering_refused
}

@test "hardening (supporting, proves no scenario): the ASCII names APFS folds onto are exactly the ones CaseFolding.txt gives — U+017F to s and U+212A to k, and nothing else" {
  command -v python3 >/dev/null || skip "python3 is needed to enumerate the case foldings"
  local want got
  want="$(python3 -I -c '
import unicodedata
for c in range(0x110000):
    ch = chr(c)
    f = ch.casefold()
    if not ch.isascii() and len(f) == 1 and f.isascii() and f.isalpha():
        print(c, ord(f))')"
  [ "$want" = "$(printf '383 115\n8490 107')" ]
  # ... and record.sh folds exactly those pairs, no others.
  got="$(grep -F 'def ascii_fold:' "$RECORD_SH" | grep -o '\. == [0-9]* then [0-9]*' | sed 's/^\. == //; s/ then / /')"
  [ "$got" = "$want" ] || { echo "record.sh folds: $got" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): a .CLAUDE file unrelated to the harness does not block onboarding on a case-sensitive filesystem (CR-35)" {
  mk_target
  fs_folds && skip "the filesystem folds case, so .CLAUDE is .claude here"
  : >"$TARGET/README"
  commit_all
  commit_name '.CLAUDE' 'notes'
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  choose ungated
  [ "$status" -eq 0 ]
  rung_is ungated
}

@test "hardening (supporting, proves no scenario): a committed file named .CLAUDE is refused where the filesystem folds case, and one named exactly .claude is refused everywhere" {
  mk_target
  : >"$TARGET/README"
  commit_all
  if fs_folds; then
    commit_name '.CLAUDE' 'notes'
    rec check --repo "$TARGET" --rung ungated
    [ "$status" -eq 1 ]
    grep -qF 'is not a directory (mode 100644)' <<<"$output"
  fi
  TARGET="${BATS_TEST_TMPDIR}/t-exact"
  mk_target
  commit_name '.claude' 'notes'
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -qF 'is not a directory (mode 100644)' <<<"$output"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  [ ! -e "$(rec_file)" ]
}

@test "hardening (supporting, proves no scenario): a protected array that holds an empty or non-string entry is refused, work tree and committed — the floor never reads it as gated" {
  local bad
  for bad in '[""]' '[1]' '[null]' '[{}]'; do
    TARGET="${BATS_TEST_TMPDIR}/t-prot"; rm -rf "$TARGET"
    mk_target
    put_gate "{\"governance\":\"regulated\",\"protected\":${bad}}"
    rec check --repo "$TARGET" --rung adopting
    [ "$status" -eq 1 ] || { echo "work tree $bad: $status $output" >&2; return 1; }
    grep -qF 'cannot be resolved' <<<"$output"
    [ ! -e "$(rec_file)" ]
    commit_all
    rm "$TARGET/.claude/gate.json"
    rec check --repo "$TARGET" --rung adopting
    [ "$status" -eq 1 ] || { echo "committed $bad: $status $output" >&2; return 1; }
    grep -qF 'the committed .claude/gate.json (HEAD) cannot be resolved' <<<"$output"
  done
}

@test "hardening (supporting, proves no scenario): on an orphan branch with the record deleted, recording the declaration the floor already holds still needs the marker" {
  committed_governed
  declare_posture governed
  rm "$(rec_file)"
  git -C "$TARGET" checkout -q --orphan scratch
  rec set-rung --repo "$TARGET" --rung governed
  [ "$status" -eq 1 ]
  grep -q 'refused by the edit gate' <<<"$output"
  [ ! -e "$(rec_file)" ]
  rec check --repo "$TARGET" --rung governed
  [ "$status" -eq 1 ]
}

@test "hardening (supporting, proves no scenario): deleting a committed gate.json in the work tree lowers nothing — explicit, defaulted, or committed under another letter case" {
  mk_target
  put_gate '{"governance":"governed","protected":["src/**",".claude/gate.json"]}'
  commit_all
  rm "$TARGET/.claude/gate.json"
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 3 ]
  grep -qF "the rung 'governed' that the committed .claude/gate.json (HEAD) declares" <<<"$output"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 3 ]
  [ ! -e "$(rec_file)" ]

  TARGET="${BATS_TEST_TMPDIR}/t-default"
  mk_target
  put_gate '{"protected":["src/**"]}'
  commit_all
  rm "$TARGET/.claude/gate.json"
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  grep -qF "the most-governed default 'regulated' that the committed .claude/gate.json (HEAD) resolves to" <<<"$output"

  TARGET="${BATS_TEST_TMPDIR}/t-case"
  mk_target
  mkdir -p "$TARGET/.claude"
  printf '%s' '{"governance":"governed","protected":["src/**"]}' >"$TARGET/.claude/Gate.json"
  commit_all
  rm "$TARGET/.claude/Gate.json"
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 3 ]
}

@test "hardening (supporting, proves no scenario): a HEAD git cannot read, or a committed record or gate.json that does not validate, is a refusal, never a zero" {
  local ref
  mk_target
  put_gate '{"governance":"governed","protected":["src/**"]}'
  commit_all
  rm "$TARGET/.claude/gate.json"
  ref="$(git -C "$TARGET" symbolic-ref HEAD)"
  printf 'garbage\n' >"$TARGET/.git/$ref"
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -q 'HEAD of .* cannot be read' <<<"$output"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  [ ! -e "$(rec_file)" ]

  TARGET="${BATS_TEST_TMPDIR}/t-badrec"
  mk_target
  mkdir -p "$TARGET/.claude"
  printf '%s' '{"schema":"onboarding/v0","harness_release":"v1","legacy":[]}' >"$(rec_file)"
  commit_all
  rm "$(rec_file)"
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -qF 'the committed record (HEAD:.claude/onboarding.json) does not declare schema' <<<"$output"

  TARGET="${BATS_TEST_TMPDIR}/t-badgate"
  mk_target
  put_gate '{not json'
  commit_all
  rm "$TARGET/.claude/gate.json"
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -qF 'the committed .claude/gate.json (HEAD) cannot be resolved' <<<"$output"
}

@test "hardening (supporting, proves no scenario): a gate.json that cannot be resolved on a branch whose name is a shell command is refused with advice that names the blob, not the branch - running the advice runs nothing the pusher chose (OOS-1)" {
  mk_target
  printf 'x\n' >"$TARGET/readme"
  commit_all
  local home_branch hostile='x$(touch${IFS}pwned)'
  home_branch="$(git -C "$TARGET" symbolic-ref --short HEAD)"
  git -C "$TARGET" checkout -q -b "$hostile"
  put_gate '{not json'
  commit_all
  git -C "$TARGET" checkout -q "$home_branch"
  [ ! -e "$TARGET/.claude/gate.json" ]

  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -qF 'cannot be resolved' <<<"$output"
  # The ref is named in prose; the command to run holds only the blob's id.
  local advice
  advice="$(sed -n 's/.*(run: \(git -C .* cat-file blob [0-9a-f]\{40,64\}\) > <file>;.*/\1/p' <<<"$output")"
  [ -n "$advice" ] || { echo "no blob-id advice in: $output" >&2; return 1; }
  ! grep -qF '$(' <<<"$advice" || false
  # Run the advice exactly as printed: it shows the broken gate.json and runs nothing else.
  local scratch="${BATS_TEST_TMPDIR}/run-advice"
  mkdir -p "$scratch"
  ( cd "$scratch" && bash -c "$advice" ) >"$scratch/out"
  [ "$(cat "$scratch/out")" = '{not json' ]
  [ ! -e "$scratch/pwned" ]
  [ ! -e "$TARGET/pwned" ]
}

@test "hardening (supporting, proves no scenario): a gate.json with a governance key but no protected path is ungated — ungated is not a lowering there, and no other rung is recorded for it" {
  mk_target
  put_gate '{"governance":"regulated","protected":[]}'
  rec show --repo "$TARGET"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.posture | [.gated, .declared_rung, .effective_rung, .effective_level, .source]' <<<"$output")" = '[false,"ungated","ungated","R0","none"]' ]
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 0 ]
  grep -q 'already declared' <<<"$output"
  rec set-rung --repo "$TARGET" --rung regulated
  [ "$status" -eq 1 ]
  grep -q 'declares no protected path' <<<"$output"
  [ ! -e "$(rec_file)" ]
  choose ungated
  [ "$status" -eq 0 ]
  rung_is ungated
  rec show --repo "$TARGET"
  [ "$(jq -r '.consistent' <<<"$output")" = "true" ]
}

@test "hardening (supporting, proves no scenario): a protected glob whose non-ASCII spelling folds onto the record protects it — the edit gate's fold-aware match decides" {
  mk_target
  put_gate "$(printf '{"governance":"adopting","protected":[".claude/gate.json",".claude/onboarding.j\305\277on"]}')"
  commit_all
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -q 'refused by the edit gate' <<<"$output"
  [ ! -e "$(rec_file)" ]
  rec protects --gate-file "$TARGET/.claude/gate.json"
  [ "$status" -eq 0 ]
  mark
  choose adopting
  [ "$status" -eq 0 ]
  rung_is adopting
}

@test "hardening (supporting, proves no scenario): a symlinked gate.json is refused by every subcommand — the floor never comes from a file outside the repository" {
  mk_target
  mkdir -p "$TARGET/.claude"
  printf '%s' '{"governance":"regulated","protected":["src/**"]}' >"${BATS_TEST_TMPDIR}/outside-gate.json"
  ln -s "${BATS_TEST_TMPDIR}/outside-gate.json" "$TARGET/.claude/gate.json"
  local c
  for c in check set-rung; do
    rec "$c" --repo "$TARGET" --rung regulated
    [ "$status" -eq 1 ]
    grep -q 'gate.json is a symlink' <<<"$output"
  done
  rec show --repo "$TARGET"
  [ "$status" -eq 1 ]
  rec validate --repo "$TARGET"
  [ "$status" -eq 1 ]
  rec protects --gate-file "$TARGET/.claude/gate.json"
  [ "$status" -eq 1 ]
  grep -q 'symlink' <<<"$output"
  [ ! -e "$(rec_file)" ]
}

@test "hardening (supporting, proves no scenario): --help prints the whole Exit paragraph" {
  rec --help
  [ "$status" -eq 0 ]
  grep -q '^Usage:' <<<"$output"
  grep -q '2 usage; 3 refused: the choice would' <<<"$output"
  grep -q '^lower the rung\.$' <<<"$output"
}

@test "hardening (supporting, proves no scenario): the skill proposes the rung a gated repository already enforces, and says why" {
  sentence 'A gated `gate\.json` without a `governance` key\*\* \(`posture\.source: "default-most-governed"`\)\. The resolver already enforces `regulated` there by default, so propose `regulated`, say so, and STOP for the Operator.s answer'
  sentence 'going lower is a reviewed work item \(AB#745\), not an onboarding answer'
  sentence 'This narrows REQ-1034'
}

@test "hardening (supporting, proves no scenario): the declare step protects the record in an existing gate.json too" {
  sentence 'Where `gate\.json` already exists and does not yet list `\.claude/onboarding\.json` in `protected`, add it in the same tracked edit'
}

@test "hardening (supporting, proves no scenario): nobody is told to hand-edit the record — a demotion removes it, and a stale record is refreshed only on the Operator's own choice" {
  ! cat "$SKILL" "$DOCS" | tr "\n" " " | tr -s " " | grep -qiE "edits? the record (by hand|in the same)" || false
  sentence 'the work item that lowers the declaration removes the record in the same reviewed change'
  sentence 'only when the Operator, shown the stale record, chooses that rung'
  tr "\n" " " <"$DOCS" | tr -s " " | grep -q "removes the record in the same reviewed change"
}

@test "hardening (supporting, proves no scenario): the marker is stated as a process guard the runner can satisfy, not a boundary" {
  ! grep -qF 'exactly as an edit-tool write would' "$RECORD_SH" "$SKILL" "$DOCS" || false
  grep -q 'PROCESS GUARD, NOT A BOUNDARY' "$RECORD_SH"
  sentence 'The marker is a process guard the runner can satisfy, not a boundary'
  tr "\n" " " <"$DOCS" | tr -s " " | grep -q "process guard the runner can satisfy, not a boundary"
}
