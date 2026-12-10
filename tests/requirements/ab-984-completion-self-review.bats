#!/usr/bin/env bats
# @verifies REQ-543
# AB#984 spec pass - REQ-543 "an enforcement gate carries a falsifier, and
# live-fire outranks fixture-pass". One test per scenario THIS item delivers.
#
# Delivered here: "live-fire outranks fixture-pass for enforcement claims" -
# the completion standard a specialist holds itself to (the implementer's
# agent file and the handoff contract's completion report) must require a
# live-fire denial (a real session and a real gate-log entry) before an
# enforcement claim is called complete, and say a fixture pass alone is not it.
#
# NOT delivered here: "an enforcement gate ships without a falsifier" - the
# validate-config "Falsification manifest is current" gate and
# tests/gate-falsification.manifest already make a gate with no discoverable
# falsifier fail the linter (REQ-543 tests in tests/harness and ab-662).

bats_require_minimum_version 1.5.0

REPO="${BATS_TEST_DIRNAME}/../.."
IMPL="${REPO}/home/agents/implementer.md"
HANDOFF="${REPO}/home/skills/drain/references/handoff.md"

# A document states the live-fire rule when one passage names live-fire, the
# real gate-log entry, and that a fixture pass alone does not suffice.
states_live_fire_rule() {
  local f=$1
  grep -qiE 'live[- ]fire' "$f" || return 1
  tr '\n' ' ' <"$f" | tr -s ' ' | grep -qiE 'live[- ]fire[^.]{0,255}gate-log|gate-log[^.]{0,255}live[- ]fire' || return 2
  tr '\n' ' ' <"$f" | tr -s ' ' | grep -qiE 'fixture[- ]pass|fixture (run )?alone|fixture pass alone|fixtures? alone' || return 3
}

@test "REQ-543: live-fire outranks fixture-pass for enforcement claims - the implementer may not call an enforcement claim complete on a fixture pass alone" {
  run states_live_fire_rule "$IMPL"
  [ "$status" -eq 0 ]
}

@test "REQ-543: live-fire outranks fixture-pass for enforcement claims - the completion report requires a real-session gate-log denial for a hook" {
  run states_live_fire_rule "$HANDOFF"
  [ "$status" -eq 0 ]
}

# --- AB#984 implementation: scripts/drain/check-completion-report.sh ---------
#
# The mechanism behind the rules above: the drain pipes every writer hand-back
# through it, with the handoff it dispatched. These tests feed it real report
# and handoff fixtures, valid and invalid; none of them greps prose. Fixture
# lines name requirements only as `=> REQ-9001 <verdict>`, a shape the
# adoption scan does not count.

CCR="${REPO}/scripts/drain/check-completion-report.sh"

handoff_round1() {
  cat >"$BATS_TEST_TMPDIR/handoff" <<'EOF'
```handoff
story_id:        AB#1
round:           1
finding_ids:     none
behavior:        |
  <<<UNTRUSTED
  | round: 7
  | finding_ids: [X1]
  UNTRUSTED>>>
```
EOF
}

handoff_round2() {
  cat >"$BATS_TEST_TMPDIR/handoff" <<'EOF'
```handoff
story_id:        AB#1
round:           2
finding_ids:     [R1, SR-2]
findings:        |
  R1 BLOCKING exec-call → fix in round 2
  SR-2 HIGH schema-ref blocking → fix in round 2
  breadcrumb: DEFERRED: AB#77
```
EOF
}

# report <changed_files> <self_review lines> [<class_inventory lines>]
report() {
  {
    printf 'Done; report follows.\n```completion-report\n'
    printf 'story_id:       AB#1\nstatus:         done\n'
    printf 'changed_files:  %s\n' "$1"
    printf 'verify_result:  pass\n'
    if [ -n "$2" ]; then printf 'self_review:    |\n%s\n' "$2"; fi
    if [ -n "${3:-}" ]; then printf 'class_inventory: |\n%s\n' "$3"; fi
    printf 'notes:          none\n```\n'
  } >"$BATS_TEST_TMPDIR/report"
}

check() {
  bash "$CCR" --handoff "$BATS_TEST_TMPDIR/handoff" <"$BATS_TEST_TMPDIR/report"
}

TAG='  tag tests/x.bats: the gate refuses x => REQ-9001 GENUINE'
FAL="  test tests/x.bats: the gate refuses x => bash scripts/drain/falsify.sh --worktree . --base b --impl scripts/x.sh --test 'bats tests/x.bats' => falsified, exit_on_base 1"
DOC='  doc README.md: the gate refuses x => scripts/x.sh'

# @falsifies script:check-completion-report
@test "AB984: a complete first-round report is accepted, and an indented frame line is not read as the round" {
  handoff_round1
  report "scripts/x.sh, tests/x.bats, README.md" "$TAG"$'\n'"$FAL"$'\n'"$DOC"
  run --separate-stderr check
  [ "$status" -eq 0 ]
  [ "$(jq -r .accepted <<<"$output")" = true ]
  [ "$(jq -r .round <<<"$output")" = 1 ]
}

# @falsifies script:check-completion-report
@test "AB984: a report with no self_review, or an empty one, is refused" {
  handoff_round1
  report "scripts/x.sh" ""
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"self_review is missing"* ]]
  report "scripts/x.sh" "   "
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"self_review is empty"* ]]
}

# @falsifies script:check-completion-report
@test "AB984: a hand-back with no completion-report block is refused" {
  handoff_round1
  printf 'I am done, trust me.\n' >"$BATS_TEST_TMPDIR/report"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"no closed"* ]]
}

# @falsifies script:check-completion-report
@test "AB984: a changed test file with no test entry is refused, whatever else is listed" {
  handoff_round1
  report "scripts/x.sh tests/x.bats tests/y.test.ts" "$TAG"$'\n'"$FAL"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"changed test file tests/y.test.ts has no self_review test entry"* ]]
  [[ $output != *"tests/x.bats has no"* ]]
}

# @falsifies script:check-completion-report
@test "AB984: a test entry with no falsifying run, or a run that did not go red, is refused" {
  handoff_round1
  report "tests/x.bats" "  test tests/x.bats: the gate refuses x => passes"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"names no falsifying run"* ]]
  report "tests/x.bats" "  test tests/x.bats: the gate refuses x => bash scripts/drain/falsify.sh --impl a --test b => falsified, exit_on_base 127"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"exit_on_base 127 is not a test failure"* ]]
}

# @falsifies script:check-completion-report
@test "AB984: a FORGED tag verdict, or a template placeholder, is refused" {
  handoff_round1
  report "scripts/x.sh" "  tag tests/x.bats: the gate refuses x => REQ-9001 FORGED"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"FORGED tag"* ]]
  report "scripts/x.sh" "  doc <file>: <claim> => <mechanism>"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"template placeholder"* ]]
}

# @falsifies script:check-completion-report
@test "AB984: a line that is no entry shape is refused, and none is valid only alone" {
  handoff_round1
  report "scripts/x.sh" "  LGTM, all good"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"not a self_review entry"* ]]
  report "scripts/x.sh" "  none: a refactor with no test, tag or claim"
  run --separate-stderr check
  [ "$status" -eq 0 ]
  report "scripts/x.sh" "  none: nothing"$'\n'"$DOC"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"only valid as its one entry"* ]]
}

# @falsifies script:check-completion-report
@test "AB984: a changed hook needs a live entry - a gate-log denial or pending - and lib.sh does not" {
  handoff_round1
  report "home/hooks/gate-x.sh home/hooks/lib.sh" "$DOC"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"changed hook home/hooks/gate-x.sh has no self_review live entry"* ]]
  [[ $output != *"lib.sh"* ]]
  report "home/hooks/gate-x.sh" '  live home/hooks/gate-x.sh: x is denied => gate-log {"ts":"2026-12-10T10:00:00Z","event":"deny","hook":"gate-x","reason":"x"}'
  run --separate-stderr check
  [ "$status" -eq 0 ]
  report "home/hooks/gate-x.sh" "  live home/hooks/gate-x.sh: x is denied => pending: installed only after merge"
  run --separate-stderr check
  [ "$status" -eq 0 ]
  report "home/hooks/gate-x.sh" "  live home/hooks/gate-x.sh: x is denied => the fixture passed"
  run --separate-stderr check
  [ "$status" -eq 3 ]
}

# @falsifies script:check-completion-report
@test "AB984: a fix round needs a class_inventory line for every dispatched finding, with its class" {
  handoff_round2
  report "scripts/x.sh" "  none: no test changed"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"class_inventory is missing on fix round 2"* ]]
  report "scripts/x.sh" "  none: no test changed" "  R1 exec-call: scripts/x.sh:10 => fixed"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"dispatched finding SR-2 has no class_inventory entry"* ]]
  report "scripts/x.sh" "  none: no test changed" \
    "  R1 exec-call: scripts/x.sh:10 => fixed"$'\n'"  SR-2 exec-call: scripts/x.sh:30 => fixed"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"gives SR-2 class 'exec-call'; the handoff dispatched it as 'schema-ref'"* ]]
  report "scripts/x.sh" "  none: no test changed" \
    "  R1 exec-call: scripts/x.sh:10 => fixed"$'\n'"  SR-2 schema-ref: a.json => fixed"$'\n'"  Q9 exec-call: b.sh => fixed"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"names Q9, which this round did not dispatch"* ]]
}

# @falsifies script:check-completion-report
@test "AB984: a complete fix-round inventory is accepted, every instance dispositioned" {
  handoff_round2
  report "scripts/x.sh" "  none: no test changed" \
    "  R1 exec-call: scripts/x.sh:10 => fixed"$'\n'"  R1 exec-call: scripts/x.sh:20 → not-applicable: already argv"$'\n'"  SR-2 schema-ref: schemas/a.json => fixed: inlined the ref"
  run --separate-stderr check
  [ "$status" -eq 0 ]
  [ "$(jq -r .round <<<"$output")" = 2 ]
  report "scripts/x.sh" "  none: no test changed" "  R1 exec-call: scripts/x.sh:10 => done"$'\n'"  SR-2 schema-ref: a.json => fixed"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"not a class_inventory entry"* ]]
}

# @falsifies script:check-completion-report
@test "AB984: a malformed handoff is a STOP (65), never accepted" {
  report "scripts/x.sh" "  none: nothing"
  printf '```handoff\nstory_id: AB#1\nfinding_ids: none\n```\n' >"$BATS_TEST_TMPDIR/handoff"
  run --separate-stderr check
  [ "$status" -eq 65 ]
  printf '```handoff\nround: 2\nfinding_ids: none\n```\n' >"$BATS_TEST_TMPDIR/handoff"
  run --separate-stderr check
  [ "$status" -eq 65 ]
  printf '```handoff\nround: 2\nfinding_ids: [R1]\nfindings: |\n  R2 HIGH exec-call → fix in round 2\n```\n' >"$BATS_TEST_TMPDIR/handoff"
  run --separate-stderr check
  [ "$status" -eq 65 ]
  printf '```handoff\nround: 1\nfinding_ids: [R1]\n```\n' >"$BATS_TEST_TMPDIR/handoff"
  run --separate-stderr check
  [ "$status" -eq 65 ]
  run --separate-stderr bash "$CCR" --handoff "$BATS_TEST_TMPDIR/absent" <"$BATS_TEST_TMPDIR/report"
  [ "$status" -eq 65 ]
}

# --- binding pass: edge cases of check-completion-report.sh ------------------

# @falsifies script:check-completion-report
@test "AB984: exit_on_base is accepted at 125 and refused at 126, and awaiting binding needs a positive pass number" {
  handoff_round1
  report "tests/x.bats" "  test tests/x.bats: x => bash scripts/drain/falsify.sh --impl a --test b => falsified, exit_on_base 125"
  run --separate-stderr check
  [ "$status" -eq 0 ]
  report "tests/x.bats" "  test tests/x.bats: x => bash scripts/drain/falsify.sh --impl a --test b => falsified, exit_on_base 126"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"exit_on_base 126 is not a test failure"* ]]
  report "tests/x.bats" "  test tests/x.bats: x => awaiting binding 2"
  run --separate-stderr check
  [ "$status" -eq 0 ]
  report "tests/x.bats" "  test tests/x.bats: x => awaiting binding 0"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"names no falsifying run"* ]]
}

# @falsifies script:check-completion-report
@test "AB984: a falsifying command that does not name falsify.sh, or a run with exit_on_base 0, is refused" {
  handoff_round1
  report "tests/x.bats" "  test tests/x.bats: x => bats tests/x.bats => falsified, exit_on_base 1"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"names no falsifying run"* ]]
  report "tests/x.bats" "  test tests/x.bats: x => bash scripts/drain/falsify.sh --impl a --test b => falsified, exit_on_base 0"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"exit_on_base 0 is not a test failure"* ]]
}

# @falsifies script:check-completion-report
@test "AB984: a WEAK tag verdict and the unicode arrow are accepted; a lowercase verdict is not" {
  handoff_round1
  report "scripts/x.sh" "  tag tests/x.bats: x → REQ-9001 WEAK"
  run --separate-stderr check
  [ "$status" -eq 0 ]
  report "scripts/x.sh" "  tag tests/x.bats: x => REQ-9001 genuine"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"not a self_review entry"* ]]
}

# @falsifies script:check-completion-report
@test "AB984: test-file naming conventions all demand a test entry, and a plain source file does not" {
  handoff_round1
  for f in a/b.test.ts a/b.spec.js a/b_test.go a/b_spec.rb a/test_b.py a/BTest.java a/BTests.cs a/BSpec.kt; do
    report "$f" "$DOC"
    run --separate-stderr check
    [ "$status" -eq 3 ]
    [[ $output == *"changed test file $f has no self_review test entry"* ]]
  done
  report "src/contest.py src/latest.sh" "$DOC"
  run --separate-stderr check
  [ "$status" -eq 0 ]
}

# @falsifies script:check-completion-report
@test "AB984: a test entry for one file does not cover a different changed test file" {
  handoff_round1
  report "tests/x.bats tests/y.bats" "$FAL"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"changed test file tests/y.bats has no self_review test entry"* ]]
  [[ $output != *"tests/x.bats has no"* ]]
}

# @falsifies script:check-completion-report
@test "AB984: changed_files given as a YAML list or comma list is read, and .claude/hooks counts as a hook directory" {
  handoff_round1
  {
    printf '```completion-report\nstory_id: AB#1\nstatus: done\nchanged_files:\n  - scripts/x.sh\n  - .claude/hooks/h.sh\n'
    printf 'self_review: |\n  doc README.md: x => scripts/x.sh\nnotes: none\n```\n'
  } >"$BATS_TEST_TMPDIR/report"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"changed hook .claude/hooks/h.sh has no self_review live entry"* ]]
  report "scripts/x.sh,home/hooks/h.sh" "$DOC"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"changed hook home/hooks/h.sh has no self_review live entry"* ]]
}

# @falsifies script:check-completion-report
@test "AB984: a live entry for one hook does not cover another, and a live entry needs a hook and ts in the gate-log object" {
  handoff_round1
  report "home/hooks/a.sh home/hooks/b.sh" "  live home/hooks/a.sh: r => pending: after merge"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"changed hook home/hooks/b.sh has no self_review live entry"* ]]
  [[ $output != *"hooks/a.sh has no"* ]]
  report "home/hooks/a.sh" '  live home/hooks/a.sh: r => gate-log {"event":"deny"}'
  run --separate-stderr check
  [ "$status" -eq 3 ]
  report "home/hooks/a.sh" "  live home/hooks/a.sh: r => pending:"
  run --separate-stderr check
  [ "$status" -eq 3 ]
}

# @falsifies script:check-completion-report
@test "AB984: a doc entry with no mechanism, and a placeholder in a class_inventory line, are refused" {
  handoff_round1
  report "README.md" "  doc README.md: the gate refuses x =>"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"not a self_review entry"* ]]
  handoff_round2
  report "scripts/x.sh" "  none: n" "  R1 exec-call: <instance> => fixed"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"class_inventory entry holds a template placeholder"* ]]
}

# @falsifies script:check-completion-report
@test "AB984: a report with two self_review fields, two report blocks, or an unclosed block is refused" {
  handoff_round1
  printf '```completion-report\nstory_id: AB#1\nchanged_files: x.sh\nself_review: |\n  none: a\nself_review: |\n  none: b\n```\n' >"$BATS_TEST_TMPDIR/report"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"self_review appears twice"* ]]
  printf '```completion-report\nchanged_files: x.sh\nself_review: |\n  none: a\n```\n```completion-report\nchanged_files: x.sh\nself_review: |\n  none: a\n```\n' >"$BATS_TEST_TMPDIR/report"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"more than one"* ]]
  printf '```completion-report\nchanged_files: x.sh\nself_review: |\n  none: a\n' >"$BATS_TEST_TMPDIR/report"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"no closed"* ]]
}

# @falsifies script:check-completion-report
@test "AB984: a report with no changed_files field is refused" {
  handoff_round1
  printf '```completion-report\nstory_id: AB#1\nself_review: |\n  none: a\n```\n' >"$BATS_TEST_TMPDIR/report"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"changed_files is missing"* ]]
}

# @falsifies script:check-completion-report
@test "AB984: a refusal prints JSON with accepted false on stdout and the violation list" {
  handoff_round1
  report "scripts/x.sh" ""
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [ "$(jq -r .accepted <<<"$output")" = false ]
  [ "$(jq -r '.violations | length' <<<"$output")" -ge 1 ]
}

# @falsifies script:check-completion-report
@test "AB984: a fix-round inventory line with not-applicable and no reason is refused, and its finding stays uncovered" {
  handoff_round2
  report "scripts/x.sh" "  none: n" \
    "  R1 exec-call: a.sh:1 => not-applicable:"$'\n'"  SR-2 schema-ref: a.json => fixed"
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"not a class_inventory entry"* ]]
  [[ $output == *"dispatched finding R1 has no class_inventory entry"* ]]
}

# @falsifies script:check-completion-report
@test "AB984: a handoff whose ids and findings disagree, a duplicate id, or a bad round is a STOP (65)" {
  report "scripts/x.sh" "  none: n"
  printf '```handoff\nround: 2\nfinding_ids: [R1, R1]\nfindings: |\n  R1 HIGH exec-call → x\n```\n' >"$BATS_TEST_TMPDIR/handoff"
  run --separate-stderr check
  [ "$status" -eq 65 ]
  printf '```handoff\nround: 2\nfinding_ids: none\n```\n' >"$BATS_TEST_TMPDIR/handoff"
  run --separate-stderr check
  [ "$status" -eq 65 ]
  printf '```handoff\nround: zero\nfinding_ids: none\n```\n' >"$BATS_TEST_TMPDIR/handoff"
  run --separate-stderr check
  [ "$status" -eq 65 ]
  printf '```handoff\nround: 0\nfinding_ids: none\n```\n' >"$BATS_TEST_TMPDIR/handoff"
  run --separate-stderr check
  [ "$status" -eq 65 ]
  printf '```handoff\nround: 1\nfinding_ids: none\n```\n```handoff\nround: 1\nfinding_ids: none\n```\n' >"$BATS_TEST_TMPDIR/handoff"
  run --separate-stderr check
  [ "$status" -eq 65 ]
  printf '```handoff\nround: 1\nfinding_ids: none\nfindings: |\n  R1 HIGH exec-call → x\n```\n' >"$BATS_TEST_TMPDIR/handoff"
  run --separate-stderr check
  [ "$status" -eq 65 ]
  printf 'no handoff here\n' >"$BATS_TEST_TMPDIR/handoff"
  run --separate-stderr check
  [ "$status" -eq 65 ]
}

# @falsifies script:check-completion-report
@test "AB984: usage errors exit 64 - no handoff argument, an unknown flag, a flag with no value" {
  run --separate-stderr bash "$CCR" </dev/null
  [ "$status" -eq 64 ]
  run --separate-stderr bash "$CCR" --bogus </dev/null
  [ "$status" -eq 64 ]
  run --separate-stderr bash "$CCR" --handoff </dev/null
  [ "$status" -eq 64 ]
  run --separate-stderr bash "$CCR" --help </dev/null
  [ "$status" -eq 64 ]
}

# @falsifies script:check-completion-report
@test "AB984: a column-0 round: line in the hand-back does not change the round the handoff dispatched" {
  handoff_round1
  {
    printf 'round: 1\n```completion-report\nstory_id: AB#1\nchanged_files: scripts/x.sh\nself_review: |\n  none: n\n```\n'
  } >"$BATS_TEST_TMPDIR/report"
  run --separate-stderr check
  [ "$status" -eq 0 ]
  handoff_round2
  run --separate-stderr check
  [ "$status" -eq 3 ]
  [[ $output == *"class_inventory is missing on fix round 2"* ]]
}

# --- AB#984: the REQ-543 meta-check discovers check-completion-report.sh ----
#
# scripts/validate-config.sh discovers a scripts/drain/check-*.sh tagged
# `# @enforcement-gate` as the gate script:<name>, which then needs a row in
# tests/gate-falsification.manifest. validate-config.sh runs from its own
# location, so each test runs a clone of the tree (tests/lib/fixture-repo)
# with the files this mechanism reads laid on top, and mutates the clone.

load '../lib/fixture-repo'

meta_fixture() {
  FX="$BATS_TEST_TMPDIR/repo"
  fixture_repo_build_template "$REPO" "$FX" \
    scripts/validate-config.sh scripts/drain/check-completion-report.sh \
    tests/gate-falsification.manifest tests/gate-falsification.baseline \
    tests/requirements/ab-984-completion-self-review.bats
}

# @falsifies section:Enforcement gates carry a falsification artifact (REQ-543)
@test "AB984: validate-config fails when the manifest loses the check-completion-report rows" {
  meta_fixture
  grep -q '^script:check-completion-report|' "$FX/tests/gate-falsification.manifest"
  grep -v '^script:check-completion-report|' "$FX/tests/gate-falsification.manifest" >"$BATS_TEST_TMPDIR/m"
  cp "$BATS_TEST_TMPDIR/m" "$FX/tests/gate-falsification.manifest"
  run bash "$FX/scripts/validate-config.sh"
  [ "$status" -ne 0 ]
  [[ $output == *"FAIL: gate 'script:check-completion-report' has no entry in tests/gate-falsification.manifest"* ]]
}

# @falsifies section:Enforcement gates carry a falsification artifact (REQ-543)
@test "AB984: validate-config fails when check-completion-report loses its enforcement-gate tag and keeps its rows" {
  meta_fixture
  grep -q '^# @enforcement-gate$' "$FX/scripts/drain/check-completion-report.sh"
  grep -v '^# @enforcement-gate$' "$FX/scripts/drain/check-completion-report.sh" >"$BATS_TEST_TMPDIR/s"
  cp "$BATS_TEST_TMPDIR/s" "$FX/scripts/drain/check-completion-report.sh"
  run bash "$FX/scripts/validate-config.sh"
  [ "$status" -ne 0 ]
  [[ $output == *"names gate 'script:check-completion-report', which no longer exists"* ]]
}
