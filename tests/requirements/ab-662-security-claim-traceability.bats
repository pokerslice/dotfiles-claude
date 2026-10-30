#!/usr/bin/env bats
# AB662 -- docs/security.md claims trace to evidence.
#
# docs/security.md promises to describe every control at the strength the
# shipped default enforces. scripts/validate-config.sh's
# "security.md claims trace to evidence (AB#662)" section holds it to that at
# HEADING level: every in-scope heading carries a claim anchor, every anchor
# has one row in docs/security-claims.manifest, every enforced/partial row
# names evidence that holds up, a heading label never claims more than its
# row, and the per-status counts match the reviewed @baseline. Each failure
# arm below has its own fixture on a sandboxed copy of the tree, and asserts
# the arm's own FAIL line (not just a non-zero exit, which the REQ-543
# meta-check would also produce for unrelated reasons); two controls show
# honest claims, and the shipped tree, pass.
#
# This is a docs-integrity gate, not a demonstration of any Requirement's
# behaviour, so this file carries no requirement tag (the ab-NNN-*.bats
# convention, like ab-620 and ab-783).

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
load '../lib/fixture-repo'

SCT_HEADER='== security.md claims trace to evidence (AB#662) =='

# validate-config.sh derives ROOT from its own location, so a mutation means
# running a COPY of the tree (the req-481 pattern). The overlay is every file
# this change touches, so an uncommitted fix-in-progress reads as itself; the
# files the REQ-543 meta-check cross-reads (the falsification manifest and
# this file) are among them. The copy is a git clone: the gate checks that
# evidence is tracked.
setup_file() {
  fixture_repo_build_template "$REPO_ROOT" "${BATS_FILE_TMPDIR}/template" \
    "scripts/validate-config.sh" "docs/security.md" \
    "docs/security-claims.manifest" "tests/gate-falsification.manifest" \
    "tests/requirements/ab-662-security-claim-traceability.bats"
}

setup() {
  SCT_PARENT="$(mktemp -d)"; SCT_PARENT="$(cd -P "$SCT_PARENT" && pwd)"
  FX="$SCT_PARENT/repo"
  fixture_repo_copy "${BATS_FILE_TMPDIR}/template" "$FX"
  DOC="$FX/docs/security.md"
  MAN="$FX/docs/security-claims.manifest"
  GFM="$FX/tests/gate-falsification.manifest"
}

teardown() {
  [ -n "${SCT_PARENT:-}" ] && rm -rf "$SCT_PARENT"
  true
}

# The section's own output: from its header to the next section header.
section_out() {
  SCT_H="$SCT_HEADER" awk '$0 == ENVIRON["SCT_H"] { p = 1; next } p && /^== / { exit } p' <<<"$output"
}

# A failure arm must fail the run, print its FAIL line inside THIS section, and
# never print the section's ok line.
assert_section_fails_with() {
  [ "$status" -ne 0 ]
  local sec; sec="$(section_out)"
  grep -qF -- "$1" <<<"$sec" || { echo "missing FAIL line: $1" >&2; echo "$sec" >&2; return 1; }
  refute_line_matching '^ok:' "$sec"
}

# refute_line_matching ERE TEXT -- fail when any line of TEXT matches. A bare
# `! grep` mid-test is vacuous under bats (errexit ignores a negated command;
# AB#727), so the negative assertion returns non-zero explicitly.
refute_line_matching() {
  if grep -qE -- "$1" <<<"$2"; then
    echo "unexpected line matching '$1':" >&2
    grep -E -- "$1" <<<"$2" >&2
    return 1
  fi
}

# Insert a block of lines just before the line that starts with $1. Fails if
# the marker is not found (no vacuous fixture).
doc_insert_before() {
  SCT_M="$1" SCT_BLK="$2" awk 'index($0, ENVIRON["SCT_M"]) == 1 && !d { print ENVIRON["SCT_BLK"]; d = 1 } { print } END { exit !d }' \
    "$DOC" >"$DOC.tmp" && mv "$DOC.tmp" "$DOC"
}
# Just before "## Incident response": the end of the control sections.
doc_insert_in_scope() { doc_insert_before '## Incident response' "$1"; }
doc_append() { printf '%s' "$1" >>"$DOC"; }

# Replace the line that starts with $2 by $3 in file $1. Fails if no line
# matched.
replace_row() {
  SCT_OLD="$2" SCT_NEW="$3" awk 'index($0, ENVIRON["SCT_OLD"]) == 1 { print ENVIRON["SCT_NEW"]; d = 1; next } { print } END { exit !d }' \
    "$1" >"$1.tmp" && mv "$1.tmp" "$1"
}

# baseline_count STATUS -- the fixture manifest's reviewed @baseline count.
baseline_count() {
  sed -nE "s/^@baseline .*$1=([0-9]+).*/\\1/p" "$MAN"
}
# baseline_bump STATUS DELTA -- move the @baseline count, as an honest change
# that adds a row would.
baseline_bump() {
  local n; n="$(baseline_count "$1")"
  [ -n "$n" ]
  replace_row "$MAN" '@baseline ' "$(sed -nE '/^@baseline /p' "$MAN" | sed -E "s/$1=[0-9]+/$1=$((n + $2))/")"
}
# row_count -- manifest rows (not comments, blanks or @baseline): on a passing
# tree, exactly the number of in-scope headings.
row_count() { grep -cvE '^(#|@baseline|[[:space:]]*$)' "$MAN"; }

# Add an in-scope heading with its anchor, and its row.
add_claim() { # HEADING ID ROW-REST
  doc_insert_in_scope "$1"$'\n'"<!-- claim: $2 -->"$'\n'
  printf '%s|%s\n' "$2" "$3" >>"$MAN"
}

run_vc() { run bash "$FX/scripts/validate-config.sh"; }

# --- scope and heading recognition -----------------------------------------

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 trace: a new heading labelled (implemented) with no claim anchor fails and is named" {
  doc_insert_in_scope $'### Signed releases (implemented)\n\nEvery release is signed.\n'
  run_vc
  assert_section_fails_with 'heading "Signed releases (implemented)" has no claim anchor'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 scope: a setext heading (text over a dash underline) is a heading and needs an anchor" {
  doc_insert_in_scope $'Signed releases (implemented)\n-----------------------------\n'
  run_vc
  assert_section_fails_with 'heading "Signed releases (implemented)" has no claim anchor'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 scope: a paragraph over a lone dash is a setext heading, not an empty list item" {
  doc_insert_in_scope $'Signed releases (implemented)\n-\n'
  run_vc
  assert_section_fails_with 'heading "Signed releases (implemented)" has no claim anchor'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 scope: an ATX heading indented one to three spaces is a heading and needs an anchor" {
  doc_insert_in_scope $'   ### Signed releases (implemented)\n'
  run_vc
  assert_section_fails_with 'heading "Signed releases (implemented)" has no claim anchor'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 scope: a level-1 heading inside the document is in scope, not only the deeper ones" {
  doc_insert_in_scope $'# Signed releases (implemented)\n'
  run_vc
  assert_section_fails_with 'heading "Signed releases (implemented)" has no claim anchor'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 scope: a heading inside a blockquote or a list item is a heading and needs an anchor" {
  doc_insert_in_scope $'> ### Quoted control (implemented)\n\n- ### Listed control (implemented)\n'
  run_vc
  assert_section_fails_with 'heading "Quoted control (implemented)" has no claim anchor'
  grep -qF 'heading "Listed control (implemented)" has no claim anchor' <<<"$(section_out)"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 scope: a heading between the title and the first section is in scope" {
  doc_insert_before 'The consolidated security reference' $'## Overview (implemented)\n'
  run_vc
  assert_section_fails_with 'heading "Overview (implemented)" has no claim anchor'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 scope: a section appended after Related at the end of the document is in scope" {
  doc_append $'\n## Signed releases (implemented)\n\nEvery release is signed.\n'
  run_vc
  assert_section_fails_with 'heading "Signed releases (implemented)" has no claim anchor'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 scope: the incident-response exemption ends at the next level-2 heading" {
  doc_insert_before '## Related' $'## Signed releases\n\nEvery release is signed.\n'
  run_vc
  assert_section_fails_with 'heading "Signed releases" has no claim anchor'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 scope: an exempt runbook heading that carries a strength label fails" {
  replace_row "$DOC" '### Detection signals' '### Detection signals (implemented)'
  run_vc
  assert_section_fails_with 'exempt heading "Detection signals (implemented)" carries a strength label (enforced)'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 scope: a claim anchor under an exempt heading fails" {
  doc_insert_before 'A runbook for a suspected agent compromise' $'<!-- claim: incident-response -->\n'
  # The anchor must sit directly under the heading: drop the blank line between.
  awk 'prev ~ /^## Incident response/ && $0 == "" { prev = $0; next } { print; prev = $0 }' "$DOC" >"$DOC.tmp" && mv "$DOC.tmp" "$DOC"
  printf 'incident-response|aspirational|\n' >>"$MAN"
  run_vc
  assert_section_fails_with 'claim anchor under an exempt heading ("Incident response: agent compromise or security event (REQ-385)")'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 parse: a heading-like line indented four spaces fails as ambiguous" {
  doc_insert_in_scope $'- A list item\n\n    ### Signed releases (implemented)\n'
  run_vc
  assert_section_fails_with 'heading-like line indented 4+ spaces — ambiguous'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 parse: an underline indented four spaces under text fails as ambiguous" {
  doc_insert_in_scope $'1.  A list item\n\n    Signed releases (implemented)\n    ---\n'
  run_vc
  assert_section_fails_with 'setext-underline-like line indented 4+ spaces under text — ambiguous'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 parse: a fence with an info string inside a fence does not close it, so later headings stay visible" {
  doc_insert_in_scope $'```\nexample:\n```bash\n```\n\n### Signed releases (implemented)\n'
  run_vc
  assert_section_fails_with 'heading "Signed releases (implemented)" has no claim anchor'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 parse: a line opening with inline code is not a fence, so later headings stay visible" {
  doc_insert_in_scope $'```x``` is inline code, not a fence.\n\n### Signed releases (implemented)\n\n```x``` again.\n'
  run_vc
  assert_section_fails_with 'heading "Signed releases (implemented)" has no claim anchor'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 parse: a fence never closed fails instead of hiding the rest of the document" {
  doc_insert_in_scope $'```text\nnever closed\n'
  run_vc
  assert_section_fails_with 'fence opened here is never closed'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 parse: a fence opened in a blockquote and not continued there fails as ambiguous" {
  doc_insert_in_scope $'> ```\n> quoted code\nnot quoted\n```\n'
  run_vc
  assert_section_fails_with 'inside a blockquote is not continued here — ambiguous'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 parse: a line indented less than its fence fails as ambiguous" {
  doc_insert_in_scope $'- item\n\n  ```\n  code\ndedented\n  ```\n'
  run_vc
  assert_section_fails_with 'line is indented less than the fence opened at line'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 parse: a fence closer indented four spaces fails as ambiguous" {
  doc_insert_in_scope $'   ```\n   code\n     ```\n   ```\n'
  run_vc
  assert_section_fails_with 'is indented 4+ — ambiguous'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 parse: a fence marker inside an HTML comment does not desync the fence state" {
  doc_insert_in_scope $'<!--\n```\n-->\n\n### Signed releases (implemented)\n\n<!--\n```\n-->\n'
  run_vc
  assert_section_fails_with 'heading "Signed releases (implemented)" has no claim anchor'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 parse: a fence marker inside a raw HTML block fails as ambiguous" {
  doc_insert_in_scope $'<div>\n```\n</div>\n'
  run_vc
  assert_section_fails_with 'fence marker inside a raw HTML block — ambiguous'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 trace: a claim anchor that is not directly under an in-scope heading fails" {
  doc_insert_in_scope $'Some closing prose.\n<!-- claim: stray-claim -->\n'
  printf 'stray-claim|aspirational|\n' >>"$MAN"
  run_vc
  [ "$status" -ne 0 ]
  grep -qE '^FAIL: docs/security.md:[0-9]+: claim anchor is not on the line directly after an in-scope heading$' <<<"$(section_out)"
  grep -qF "row 'stray-claim' has no claim anchor" <<<"$(section_out)"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 trace: a claim anchor id that is not lower-kebab fails" {
  doc_insert_in_scope $'### Odd control\n<!-- claim: Odd_Control -->\n'
  run_vc
  assert_section_fails_with "heading \"Odd control\" has claim id 'Odd_Control', which is not lower-kebab"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 trace: two headings carrying the same claim id fail as a duplicate" {
  doc_insert_in_scope $'### Second scorecard\n<!-- claim: openssf-scorecard -->\n'
  run_vc
  assert_section_fails_with "duplicate claim id 'openssf-scorecard' (heading \"Second scorecard\")"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 trace: a claim anchor with no manifest row fails and names the id" {
  doc_insert_in_scope $'### Orphan control\n<!-- claim: orphan-control -->\n'
  run_vc
  assert_section_fails_with "claim anchor 'orphan-control' has no row in docs/security-claims.manifest"
}

# --- the manifest ----------------------------------------------------------

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 trace: a manifest row with no claim anchor in the document fails" {
  printf 'ghost-claim|aspirational|\n' >>"$MAN"
  run_vc
  assert_section_fails_with "row 'ghost-claim' has no claim anchor in docs/security.md"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 trace: a duplicate manifest row id fails" {
  printf 'ai-bom|aspirational|\n' >>"$MAN"
  run_vc
  assert_section_fails_with "duplicate claim id 'ai-bom'"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 trace: a manifest row id that is not lower-kebab fails" {
  printf 'Bad_Id|aspirational|\n' >>"$MAN"
  run_vc
  assert_section_fails_with "claim id 'Bad_Id' is not lower-kebab"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 trace: a manifest row without exactly three fields fails as malformed" {
  printf 'broken-row|enforced\n' >>"$MAN"
  run_vc
  assert_section_fails_with "malformed row (want claim-id|status|evidence): broken-row|enforced"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 trace: a manifest row with a status outside the four fails" {
  replace_row "$MAN" 'config-integrity|' 'config-integrity|implemented|home/hooks/guard-default-branch.sh'
  run_vc
  assert_section_fails_with "row 'config-integrity' has unknown status 'implemented'"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 ratchet: a status move without editing the @baseline line fails" {
  replace_row "$MAN" 'memory-integrity|' 'memory-integrity|partial|home/hooks/guard-default-branch.sh'
  run_vc
  assert_section_fails_with "differ from the reviewed @baseline"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 ratchet: a missing @baseline line fails" {
  awk '!/^@baseline /' "$MAN" >"$MAN.tmp" && mv "$MAN.tmp" "$MAN"
  run_vc
  assert_section_fails_with "no @baseline line — the reviewed per-status counts are missing"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 ratchet: a malformed or second @baseline line fails" {
  printf '@baseline enforced=9\n' >>"$MAN"
  sed -nE '/^@baseline enforced=[0-9]+ partial=/p' "$MAN" >>"$MAN"
  run_vc
  assert_section_fails_with "malformed @baseline (want @baseline enforced=N partial=N aspirational=N deferred=N)"
  grep -qF "a second @baseline line — exactly one is allowed" <<<"$(section_out)"
}

# --- evidence --------------------------------------------------------------

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: an enforced row that names no evidence fails" {
  replace_row "$MAN" 'config-integrity|' 'config-integrity|enforced|'
  run_vc
  assert_section_fails_with "row 'config-integrity' is enforced but names no evidence"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: an enforced row with no bats test and no section fails" {
  replace_row "$MAN" 'config-integrity|' 'config-integrity|enforced|home/hooks/guard-default-branch.sh .github/workflows/ci.yml'
  run_vc
  assert_section_fails_with "row 'config-integrity' is enforced but cites no .bats test and no section:"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: an enforced row whose evidence path does not exist fails and names the row" {
  replace_row "$MAN" 'config-integrity|' 'config-integrity|enforced|.github/workflows/no-such-workflow.yml tests/harness/gate-hooks.bats'
  run_vc
  assert_section_fails_with "row 'config-integrity' evidence '.github/workflows/no-such-workflow.yml' does not exist"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: an absolute or parent-relative evidence path is refused even when it exists" {
  replace_row "$MAN" 'config-integrity|' 'config-integrity|partial|/etc/hosts ../repo/README.md scripts/../scripts/lint-shell.sh scripts/.. ./scripts/lint-shell.sh scripts//lint-shell.sh'
  run_vc
  assert_section_fails_with "row 'config-integrity' evidence '/etc/hosts' is not a repo-relative path"
  local p sec; sec="$(section_out)"
  for p in ../repo/README.md scripts/../scripts/lint-shell.sh scripts/.. ./scripts/lint-shell.sh scripts//lint-shell.sh; do
    grep -qF "row 'config-integrity' evidence '$p' is not a repo-relative path" <<<"$sec" \
      || { echo "not refused: $p" >&2; return 1; }
  done
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: a tracked symlink cited as evidence is refused" {
  ln -s ../scripts/lint-shell.sh "$FX/docs/evidence-link.sh"
  git -C "$FX" add docs/evidence-link.sh
  replace_row "$MAN" 'config-integrity|' 'config-integrity|partial|docs/evidence-link.sh'
  run_vc
  assert_section_fails_with "row 'config-integrity' evidence 'docs/evidence-link.sh' is or passes through a symlink ('docs/evidence-link.sh')"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: a path through a symlinked directory is refused" {
  ln -s scripts "$FX/linked-scripts"
  git -C "$FX" add linked-scripts
  replace_row "$MAN" 'config-integrity|' 'config-integrity|partial|linked-scripts/lint-shell.sh'
  run_vc
  assert_section_fails_with "row 'config-integrity' evidence 'linked-scripts/lint-shell.sh' is or passes through a symlink ('linked-scripts')"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: an untracked file cited as evidence is refused" {
  cp "$FX/scripts/lint-shell.sh" "$FX/scripts/untracked-evidence.sh"
  replace_row "$MAN" 'config-integrity|' 'config-integrity|partial|scripts/untracked-evidence.sh'
  run_vc
  assert_section_fails_with "row 'config-integrity' evidence 'scripts/untracked-evidence.sh' is not tracked by git"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: the traced document, the manifest and Markdown are refused as evidence" {
  replace_row "$MAN" 'config-integrity|' 'config-integrity|partial|docs/security.md docs/security-claims.manifest README.md'
  run_vc
  assert_section_fails_with "row 'config-integrity' evidence 'docs/security.md' is the traced document, the manifest or Markdown"
  local p sec; sec="$(section_out)"
  for p in docs/security-claims.manifest README.md; do
    grep -qF "row 'config-integrity' evidence '$p' is the traced document, the manifest or Markdown" <<<"$sec" \
      || { echo "not refused: $p" >&2; return 1; }
  done
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: a bats file that greps docs/security.md is refused as a doc-grep test" {
  replace_row "$MAN" 'config-integrity|' 'config-integrity|partial|tests/requirements/req-383.bats'
  run_vc
  assert_section_fails_with "row 'config-integrity' evidence 'tests/requirements/req-383.bats' reads docs/security.md or the claims manifest — a doc-grep test is not evidence"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: a section evidence item that is not a validate-config section fails" {
  replace_row "$MAN" 'config-integrity|' 'config-integrity|partial|section:Scorecard runs weekly'
  run_vc
  assert_section_fails_with "row 'config-integrity' evidence 'section:Scorecard runs weekly' is not a validate-config.sh section"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: an empty section item is not a validate-config section" {
  replace_row "$MAN" 'config-integrity|' 'config-integrity|partial|home/hooks/guard-default-branch.sh section:'
  run_vc
  assert_section_fails_with "row 'config-integrity' evidence 'section:' is not a validate-config.sh section"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: a real section with no covered falsification row is not evidence" {
  # config-integrity cites this section; strip its falsification row.
  SCT_P='section:git pre-commit hook is executable|' awk 'index($0, ENVIRON["SCT_P"]) != 1' "$GFM" >"$GFM.tmp"
  [ "$(wc -l <"$GFM")" -gt "$(wc -l <"$GFM.tmp")" ]
  mv "$GFM.tmp" "$GFM"
  run_vc
  assert_section_fails_with "row 'config-integrity' evidence 'section:git pre-commit hook is executable' has no covered falsification row in tests/gate-falsification.manifest"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: a tree that is not the top of a git work tree fails rather than skipping the tracked check" {
  rm -rf "$FX/.git"
  run_vc
  assert_section_fails_with "is not the top of a git work tree — evidence cannot be checked as tracked"
}

# --- labels ----------------------------------------------------------------

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 labels: a heading labelled (implemented) whose row is partial fails" {
  add_claim '### Signed releases (implemented)' signed-releases 'partial|scripts/lint-shell.sh'
  run_vc
  assert_section_fails_with "heading \"Signed releases (implemented)\" is labelled enforced but its row 'signed-releases' is partial"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 labels: a heading labelled (partially implemented) whose row is aspirational fails" {
  add_claim '### Signed releases (partially implemented)' signed-releases 'aspirational|'
  run_vc
  assert_section_fails_with "heading \"Signed releases (partially implemented)\" is labelled partial but its row 'signed-releases' is aspirational"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 labels: a heading labelled aspirational whose row is partial fails" {
  add_claim '### Signed releases (target state, Aspirational)' signed-releases 'partial|scripts/lint-shell.sh'
  run_vc
  assert_section_fails_with "heading \"Signed releases (target state, Aspirational)\" is labelled aspirational but its row 'signed-releases' is partial"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 labels: a dash-suffix deferred label whose row is aspirational fails" {
  add_claim '### Signed releases — deferred' signed-releases 'aspirational|'
  run_vc
  assert_section_fails_with "heading \"Signed releases — deferred\" is labelled deferred but its row 'signed-releases' is aspirational"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 labels: enforced and shipped in brackets read as enforced, not as unlabelled" {
  add_claim '### Signed releases [shipped]' signed-releases 'aspirational|'
  add_claim '### Release provenance (Enforced)' release-provenance 'aspirational|'
  run_vc
  assert_section_fails_with "heading \"Signed releases [shipped]\" is labelled enforced but its row 'signed-releases' is aspirational"
  grep -qF "heading \"Release provenance (Enforced)\" is labelled enforced but its row 'release-provenance' is aspirational" <<<"$(section_out)"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 labels: a heading whose label names two statuses fails as ambiguous" {
  add_claim '### Signed releases (implemented, deferred)' signed-releases 'deferred|'
  run_vc
  assert_section_fails_with "heading \"Signed releases (implemented, deferred)\" carries two status labels (enforced deferred) — ambiguous"
}

# --- fail-closed -----------------------------------------------------------

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 fail-closed: a missing claims manifest fails rather than skipping the trace" {
  rm "$MAN"
  run_vc
  assert_section_fails_with "docs/security-claims.manifest and tests/gate-falsification.manifest must all exist for the claim trace"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 fail-closed: a document with no in-scope heading fails instead of passing vacuously" {
  printf '# Security model\n\nNothing here.\n' >"$DOC"
  run_vc
  assert_section_fails_with "docs/security.md: no in-scope heading found"
}

# --- controls ---------------------------------------------------------------

@test "AB662 control: honest claims pass, and status words outside the label do not force a status" {
  local rows enf par
  rows="$(row_count)"; enf="$(baseline_count enforced)"; par="$(baseline_count partial)"
  [ -n "$rows" ] && [ -n "$enf" ] && [ -n "$par" ]
  add_claim '### Pre-commit secret scan (implemented)' pre-commit-scan \
    'enforced|scripts/git-hooks/pre-commit tests/harness/gitleaks-precommit.bats section:git pre-commit hook is executable'
  add_claim '### Previously deferred work, now shipped (partially implemented)' previously-deferred \
    'partial|scripts/lint-shell.sh'
  baseline_bump enforced 1
  baseline_bump partial 1
  run_vc
  [ "$status" -eq 0 ]
  grep -qE "^ok: +$((rows + 2)) in-scope security.md headings each trace to a manifest row with resolving evidence \\($((enf + 1)) enforced, $((par + 1)) partial, " <<<"$(section_out)"
  refute_line_matching '^FAIL' "$output"
}

@test "AB662 control: the shipped tree passes validate-config with 0 FAIL, at its reviewed baseline" {
  local rows; rows="$(row_count)"
  run_vc
  [ "$status" -eq 0 ]
  grep -qE "^ok: +$rows in-scope security.md headings each trace to a manifest row with resolving evidence \\($(baseline_count enforced) enforced, $(baseline_count partial) partial, $(baseline_count aspirational) aspirational, $(baseline_count deferred) deferred; " <<<"$(section_out)"
  refute_line_matching '^FAIL' "$output"
}
