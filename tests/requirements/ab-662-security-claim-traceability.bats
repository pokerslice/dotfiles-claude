#!/usr/bin/env bats
# AB662 -- docs/security.md claims trace to evidence.
#
# docs/security.md promises to describe every control at the strength the
# shipped default enforces. scripts/validate-config.sh's
# "security.md claims trace to evidence (AB#662)" section holds it to that at
# HEADING level: every in-scope heading carries a claim anchor, every anchor
# has one row in docs/security-claims.manifest, every enforced/partial row
# names evidence that resolves, and a heading label never claims more than its
# row. Each failure arm below has its own fixture on a sandboxed copy of the
# tree, and asserts the arm's own FAIL line (not just a non-zero exit, which
# the REQ-543 meta-check would also produce for unrelated reasons); two
# controls show honest claims, and the shipped tree, pass.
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
# this file) are among them.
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
  grep -qF -- "$1" <<<"$sec"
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

# Insert a block of lines just before "## Incident response", i.e. at the end
# of the in-scope range. Fails if the marker is not found (no vacuous fixture).
doc_insert_in_scope() {
  SCT_BLK="$1" awk '/^## Incident response/ && !d { print ENVIRON["SCT_BLK"]; d = 1 } { print } END { exit !d }' \
    "$DOC" >"$DOC.tmp" && mv "$DOC.tmp" "$DOC"
}

# Replace the manifest row that starts with $2 by $3 in file $1. Fails if no
# row matched.
replace_row() {
  SCT_OLD="$2" SCT_NEW="$3" awk 'index($0, ENVIRON["SCT_OLD"]) == 1 { print ENVIRON["SCT_NEW"]; d = 1; next } { print } END { exit !d }' \
    "$1" >"$1.tmp" && mv "$1.tmp" "$1"
}

run_vc() { run bash "$FX/scripts/validate-config.sh"; }

# --- failure arms -----------------------------------------------------------

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 trace: a new heading labelled (implemented) with no claim anchor fails and is named" {
  doc_insert_in_scope $'### Signed releases (implemented)\n\nEvery release is signed.\n'
  run_vc
  assert_section_fails_with 'heading "Signed releases (implemented)" has no claim anchor'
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
@test "AB662 trace: a manifest row without exactly three fields fails as malformed" {
  printf 'broken-row|enforced\n' >>"$MAN"
  run_vc
  assert_section_fails_with "malformed row (want claim-id|status|evidence): broken-row|enforced"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 trace: a manifest row with a status outside the four fails" {
  replace_row "$MAN" 'openssf-scorecard|' 'openssf-scorecard|implemented|.github/workflows/scorecard.yml'
  run_vc
  assert_section_fails_with "row 'openssf-scorecard' has unknown status 'implemented'"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: an enforced row that names no evidence fails" {
  replace_row "$MAN" 'openssf-scorecard|' 'openssf-scorecard|enforced|'
  run_vc
  assert_section_fails_with "row 'openssf-scorecard' is enforced but names no evidence"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: an enforced row whose evidence path does not exist fails and names the row" {
  replace_row "$MAN" 'openssf-scorecard|' 'openssf-scorecard|enforced|.github/workflows/no-such-scorecard.yml'
  run_vc
  assert_section_fails_with "row 'openssf-scorecard' evidence '.github/workflows/no-such-scorecard.yml' does not exist"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: an absolute or parent-relative evidence path is refused even when it exists" {
  replace_row "$MAN" 'openssf-scorecard|' 'openssf-scorecard|enforced|/etc/hosts ../repo/README.md'
  run_vc
  assert_section_fails_with "row 'openssf-scorecard' evidence '/etc/hosts' is not a repo-relative path"
  grep -qF "row 'openssf-scorecard' evidence '../repo/README.md' is not a repo-relative path" <<<"$(section_out)"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: a section evidence item that is not a validate-config section fails" {
  replace_row "$MAN" 'openssf-scorecard|' 'openssf-scorecard|enforced|section:Scorecard runs weekly'
  run_vc
  assert_section_fails_with "row 'openssf-scorecard' evidence 'section:Scorecard runs weekly' is not a validate-config.sh section"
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
@test "AB662 labels: a heading labelled (implemented) whose row is partial fails" {
  replace_row "$MAN" 'openssf-scorecard|' 'openssf-scorecard|partial|.github/workflows/scorecard.yml'
  run_vc
  assert_section_fails_with "heading \"OpenSSF Scorecard (implemented)\" is labelled enforced but its row 'openssf-scorecard' is partial"
}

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

@test "AB662 control: an anchored heading whose row resolves and whose label agrees passes" {
  doc_insert_in_scope $'### Pre-commit secret scan (implemented)\n<!-- claim: pre-commit-scan -->\n\nThe pre-commit hook runs gitleaks.\n'
  printf '%s\n' 'pre-commit-scan|enforced|scripts/git-hooks/pre-commit tests/harness/gitleaks-precommit.bats section:git pre-commit hook is executable' >>"$MAN"
  run_vc
  [ "$status" -eq 0 ]
  grep -qE '^ok: +23 in-scope security.md headings each trace to a manifest row with resolving evidence \(4 enforced, ' <<<"$(section_out)"
  refute_line_matching '^FAIL' "$output"
}

@test "AB662 control: the shipped tree passes validate-config with 0 FAIL" {
  run_vc
  [ "$status" -eq 0 ]
  grep -qE '^ok: +[0-9]+ in-scope security.md headings each trace' <<<"$(section_out)"
  refute_line_matching '^FAIL' "$output"
}
