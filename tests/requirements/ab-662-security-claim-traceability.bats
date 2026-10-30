#!/usr/bin/env bats
# AB662 -- docs/security.md claims trace to evidence.
#
# docs/security.md promises to describe every control at the strength the
# shipped default enforces. scripts/validate-config.sh's
# "security.md claims trace to evidence (AB#662)" section holds it to that at
# HEADING level: the document must stay inside a strict Markdown subset, every
# in-scope heading carries a claim anchor, every anchor has one row in
# docs/security-claims.manifest, every enforced/partial row names evidence that
# holds up, a heading's status words never disagree with its row, and every
# row's status matches the reviewed per-id @baseline.
#
# COST. The whole linter takes tens of seconds, so almost every test here runs
# the section CUT OUT of validate-config.sh (with the REQ-543 manifest reader
# it calls) against a sandboxed copy of the tree — the AB#800 forge-walk seam
# (tests/harness/validate-config-forge-walk.bats). Each failure arm has a
# table-driven test (a few cover two related arms) that loops over the arm's
# shapes and asserts, per shape, the arm's own FAIL line (not just a non-zero
# exit). Only three tests use the whole linter, in two runs: the shipped tree
# passes and the REQ-543 meta-check accepts a falsification row for every
# tagged test here (one shared run), and the git-toplevel guard.
#
# This is a docs-integrity gate, not a demonstration of any Requirement's
# behaviour, so this file carries no requirement tag (the ab-NNN-*.bats
# convention, like ab-620 and ab-783).

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
load '../lib/fixture-repo'

SCT_HEADER='== security.md claims trace to evidence (AB#662) =='
SCT_GID='section:security.md claims trace to evidence (AB#662)'
SCT_END='[ "$sct_fail" -eq 0 ] || fail=1'

# Every working-tree file this change touches, laid over a full clone for the
# full linter runs, so an uncommitted fix-in-progress reads as itself.
SCT_OVERLAY=(scripts/validate-config.sh docs/security.md docs/security-claims.manifest
             tests/gate-falsification.manifest tests/requirements/ab-662-security-claim-traceability.bats)

# sct_template_paths — what the cut-out section reads: the overlay files, every
# path the claims manifest cites, the evidence of every falsification row for
# a section it cites (the REQ-543 reader opens it), and the extra files the
# tests below cite or copy.
sct_template_paths() {
  printf '%s\n' "${SCT_OVERLAY[@]}" tests/gate-falsification.baseline scripts/git-hooks/pre-commit \
    tests/harness/gitleaks-precommit.bats tests/requirements/req-383.bats
  awk -F'|' '!/^(#|@)/ && NF == 3 { n = split($3, w, " "); for (i = 1; i <= n && w[i] !~ /^section:/; i++) print w[i] }' \
    "$REPO_ROOT/docs/security-claims.manifest"
  awk -F'|' 'NR == FNR { if (!/^(#|@)/ && NF == 3) { s = $3; while ((p = index(s, "section:")) > 0) { s = substr(s, p + 8); q = index(s, " section:"); c[q ? substr(s, 1, q - 1) : s] = 1 } } next }
             index($1, "section:") == 1 && (substr($1, 9) in c) { print $3 }' \
    "$REPO_ROOT/docs/security-claims.manifest" "$REPO_ROOT/tests/gate-falsification.manifest"
}

# The seam's template is a SMALL git repository holding only what the section
# reads (the gate checks that evidence is tracked), copied from the working
# tree; copying it per test is cheap where a full clone is not. The seam is
# cut once, from the template's copy of the linter.
setup_file() {
  local tpl="${BATS_FILE_TMPDIR}/template" p
  while IFS= read -r p; do
    [ -f "$REPO_ROOT/$p" ] || { echo "template: $p is not a file in the working tree" >&2; return 1; }
    mkdir -p "$tpl/$(dirname "$p")"
    cp -p "$REPO_ROOT/$p" "$tpl/$p"
  done < <(sct_template_paths | LC_ALL=C sort -u)
  git -C "$tpl" init -q && git -C "$tpl" add -A
  write_seam "$tpl/scripts/validate-config.sh" "${BATS_FILE_TMPDIR}/seam.sh"
}

setup() {
  # bats owns (and removes) the per-test directory; -P because the gate
  # compares git's top level with `pwd -P`.
  SCT_PARENT="$(cd -P "$BATS_TEST_TMPDIR" && pwd)/fx"
  mkdir -p "$SCT_PARENT"
  FX="$SCT_PARENT/repo"
  fixture_repo_copy "${BATS_FILE_TMPDIR}/template" "$FX"
  SEAM="${BATS_FILE_TMPDIR}/seam.sh"
  DOC="$FX/docs/security.md"
  MAN="$FX/docs/security-claims.manifest"
  GFM="$FX/tests/gate-falsification.manifest"
  ORIG="$SCT_PARENT/orig"
  mkdir -p "$ORIG"
  cp "$DOC" "$ORIG/doc"; cp "$MAN" "$ORIG/man"; cp "$GFM" "$ORIG/gfm"
  SHIM=""
}

# write_seam <validate-config.sh> <out> — the REQ-543 manifest reader
# (gfc_rows, gfc_check_row and what they call) and the AB#662 section, cut out
# of <validate-config.sh> by fixed markers, as a script that reports the
# section's verdict on its last line. VC_SECTIONS is read the way the linter
# reads it, from the tree's own copy of the script.
write_seam() {
  {
    printf '%s\n' 'set -uo pipefail' 'fail=0' 'ROOT="$(pwd -P)"'
    # shellcheck disable=SC2016  # the literal text of the linter's line
    sed -n '/^VC_SECTIONS=/{s|"\${BASH_SOURCE\[0\]}"|scripts/validate-config.sh|;p;}' "$1"
    awk '/^FALSIFICATION_MANIFEST=/ { on = 1 } /^# Discover today.s real gates/ { on = 0 } on' "$1"
    SCT_H="echo \"$SCT_HEADER\"" SCT_E="$SCT_END" \
      awk '$0 == ENVIRON["SCT_H"] { on = 1 } on { print } on && $0 == ENVIRON["SCT_E"] { on = 0 }' "$1"
    # shellcheck disable=SC2016  # expanded by the seam, not here
    printf '%s\n' 'echo "verdict: fail=$fail"'
  } >"$2"
  grep -q '^VC_SECTIONS=.*scripts/validate-config.sh' "$2" && grep -q '^gfc_rows() {$' "$2" \
    && grep -q '^gfc_check_row() {$' "$2" && grep -qxF "echo \"$SCT_HEADER\"" "$2" \
    && grep -qxF "$SCT_END" "$2" \
    || { echo "could not cut the AB#662 section and the REQ-543 reader out of $1" >&2; return 1; }
}

# run_seam — run the cut-out section from the copied tree's root (with any
# PATH shims in $SHIM first).
run_seam() {
  cd "$FX" || return 1
  if [ -n "$SHIM" ]; then run env PATH="$SHIM:$PATH" bash "$SEAM"; else run bash "$SEAM"; fi
  cd "$BATS_TEST_DIRNAME" || return 1
}

# reset — the copied tree's document and manifests back to as shipped.
reset() { cp "$ORIG/doc" "$DOC"; cp "$ORIG/man" "$MAN"; cp "$ORIG/gfm" "$GFM"; }

# seam_fails_with SHAPE WANT — the section fails, prints a FAIL line containing
# WANT, and never its ok line. SHAPE only names the case in the error.
seam_fails_with() {
  run_seam
  if [ "$(tail -n 1 <<<"$output")" != "verdict: fail=1" ] \
    || ! grep -E '^FAIL: ' <<<"$output" | grep -qF -- "$2" \
    || grep -q '^ok:' <<<"$output"; then
    printf 'shape %q: want a FAIL line containing\n  %s\ngot (status %s):\n%s\n' "$1" "$2" "$status" "$output" >&2
    return 1
  fi
}

# seam_passes SHAPE — the section passes with its ok line and no FAIL.
seam_passes() {
  run_seam
  if [ "$(tail -n 1 <<<"$output")" != "verdict: fail=0" ] || ! grep -q '^ok:' <<<"$output" \
    || grep -q '^FAIL' <<<"$output"; then
    printf 'shape %q: want the section to pass, got (status %s):\n%s\n' "$1" "$status" "$output" >&2
    return 1
  fi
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

# Insert a block of lines just before the first line that starts with $1.
# Fails if the marker is not found (no vacuous fixture).
doc_insert_before() {
  SCT_M="$1" SCT_BLK="$2" awk 'index($0, ENVIRON["SCT_M"]) == 1 && !d { print ENVIRON["SCT_BLK"]; d = 1 } { print } END { exit !d }' \
    "$DOC" >"$DOC.tmp" && mv "$DOC.tmp" "$DOC"
}
# doc_shape BLOCK — reset, then put BLOCK just before "## Incident response",
# the end of the control sections.
doc_shape() { reset; doc_insert_before '## Incident response' "$1"; }

# Replace the line that starts with $2 by $3 in file $1. Fails if no line
# matched.
replace_row() {
  SCT_OLD="$2" SCT_NEW="$3" awk 'index($0, ENVIRON["SCT_OLD"]) == 1 { print ENVIRON["SCT_NEW"]; d = 1; next } { print } END { exit !d }' \
    "$1" >"$1.tmp" && mv "$1.tmp" "$1"
}
# row_shape ID NEW-ROW — reset, then replace the manifest row for ID.
row_shape() { reset; replace_row "$MAN" "$1|" "$2"; }

# status_count STATUS — manifest rows with that status; row_count — all rows.
status_count() { awk -F'|' -v s="$1" '!/^(#|@)/ && NF == 3 && $2 == s { n++ } END { print n + 0 }' "${2:-$MAN}"; }
row_count() { awk -F'|' '!/^(#|@)/ && NF == 3 { n++ } END { print n + 0 }' "$MAN"; }

# add_claim HEADING ID STATUS [EVIDENCE] — an in-scope heading with its
# anchor, its row and its @baseline entry: an honest addition.
add_claim() {
  doc_insert_before '## Incident response' "$1"$'\n'"<!-- claim: $2 -->"$'\n'
  printf '%s|%s|%s\n@baseline %s=%s\n' "$2" "$3" "${4:-}" "$3" "$2" >>"$MAN"
}
# claim_shape HEADING STATUS — reset, then add one claim whose row is STATUS
# (with evidence that holds up for partial and enforced).
claim_shape() {
  reset
  case "$2" in
    enforced) add_claim "### $1" probe-claim enforced 'tests/harness/lint-shell.bats' ;;
    partial)  add_claim "### $1" probe-claim partial 'scripts/lint-shell.sh' ;;
    *)        add_claim "### $1" probe-claim "$2" ;;
  esac
}

# shim NAME BODY — a PATH shim for NAME that runs BODY (with $real set to the
# real binary) before handing over to the real one.
shim() {
  SHIM="$SCT_PARENT/shim"; mkdir -p "$SHIM"
  local real; real="$(command -v "$1")"
  printf '#!/usr/bin/env bash\nreal=%q\n%s\nexec "$real" "$@"\n' "$real" "$2" >"$SHIM/$1"
  chmod +x "$SHIM/$1"
}

# The section's own output in a FULL linter run: header to next header.
section_out() {
  SCT_H="$SCT_HEADER" awk '$0 == ENVIRON["SCT_H"] { p = 1; next } p && /^== / { exit } p' <<<"$output"
}
# full_tree — FX becomes a copy of a full clone of the repository with the
# overlay on top (the clone is built once per file, and only if a full run
# needs it).
full_tree() {
  local tpl="${BATS_FILE_TMPDIR}/full-template"
  [ -d "$tpl" ] || fixture_repo_build_template "$REPO_ROOT" "$tpl" "${SCT_OVERLAY[@]}"
  FX="$SCT_PARENT/full"
  fixture_repo_copy "$tpl" "$FX"
}
# full_run — the whole linter on an unmodified full tree, at most once per
# file (the two shipped-tree tests share it).
full_run() {
  if [ -f "${BATS_FILE_TMPDIR}/full.out" ]; then
    output="$(cat "${BATS_FILE_TMPDIR}/full.out")"; status="$(cat "${BATS_FILE_TMPDIR}/full.status")"
    return 0
  fi
  full_tree
  run bash "$FX/scripts/validate-config.sh"
  printf '%s\n' "$output" >"${BATS_FILE_TMPDIR}/full.out"
  printf '%s\n' "$status" >"${BATS_FILE_TMPDIR}/full.status"
}

# --- controls ---------------------------------------------------------------

@test "AB662 seam control: the shipped tree passes the cut-out section with its derived counts" {
  run_seam
  [ "$(tail -n 1 <<<"$output")" = "verdict: fail=0" ]
  grep -qE "^ok: +$(row_count) in-scope security.md headings each trace to a manifest row with resolving evidence \\($(status_count enforced) enforced, $(status_count partial) partial, $(status_count aspirational) aspirational, $(status_count deferred) deferred; [0-9]+ exempt headings besides the title; every status matches the reviewed @baseline\\)$" <<<"$output"
  refute_line_matching '^FAIL' "$output"
}

@test "AB662 seam control: honest headings, fences and comments inside the subset pass" {
  local h
  # Status words that agree with the row, wherever they sit; a range is not a
  # label; "partially" absorbs its verb.
  for h in 'Signed releases (partially implemented)|partial' 'Signed releases: partly shipped|partial' \
           'Release provenance (Enforced)|enforced' 'Signed releases R1–R9 scope|deferred' \
           'Signed releases — target state (aspirational)|aspirational' \
           'Signed releases (deferred, AB#1)|deferred' 'Signed releases|aspirational'; do
    claim_shape "${h%|*}" "${h##*|}"
    seam_passes "$h"
  done
  # A fenced shell comment, a fence inside a list item, a thematic break after
  # a blank line, a one-line comment and an escaped heading are all inside.
  local s
  for s in $'```sh\n# a comment, not a heading\n```\n' $'- step\n\n  ```bash\n  # comment\n  ```\n' \
           $'Text.\n\n---\n' $'<!-- a reviewer note -->\n' $'\\## not a heading\n' \
           $'~~~\n```\n# still code\n~~~\n' $'```x``` is inline code.\n'; do
    doc_shape "$s"
    seam_passes "$s"
  done
  # One enforced claim with a real test and a falsified section.
  reset
  add_claim '### Pre-commit secret scan (implemented)' pre-commit-scan enforced \
    'scripts/git-hooks/pre-commit tests/harness/gitleaks-precommit.bats section:git pre-commit hook is executable'
  seam_passes 'enforced claim'
}

# --- the subset: bytes -------------------------------------------------------

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 subset: a TAB anywhere in the document fails once, without a cascade" {
  local s
  for s in $'-\t## X' $'1.\t## X' $'>\t## X' $'- item\n\n\t### X' $'- item\n\n  \t### X' \
           $'> a\n>\t### X' $'Prose with a\ttab.'; do
    doc_shape "$s"
    seam_fails_with "$s" 'TAB character (on 1 line(s), the first here) — outside the traced subset'
    [ "$(grep -c '^FAIL' <<<"$output")" -eq 2 ] || { echo "cascade for $(printf %q "$s"):" >&2; echo "$output" >&2; return 1; }
  done
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 subset: a carriage return or CRLF line ending fails with an accurate message" {
  local s
  for s in $'text\r## X' $'X\r\n---\r' $'```\r\ncode\n```\r'; do
    doc_shape "$s"
    seam_fails_with "$s" 'carriage return (on '
  done
  reset
  awk '{ printf "%s\r\n", $0 }' "$ORIG/doc" >"$DOC"
  seam_fails_with 'CRLF document' 'CR or CRLF line endings are outside the traced subset; save the file with LF line endings'
  refute_line_matching 'has no claim anchor' "$output"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 subset: another ASCII control character fails" {
  local s
  for s in $'\f## X' $'Text\vmore' $'Bell\a'; do
    doc_shape "$s"
    seam_fails_with "$s" 'ASCII control character (on 1 line(s), the first here)'
  done
}

# --- the subset: headings ----------------------------------------------------

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 subset: a heading-like line not at column 0 fails in every container nesting" {
  local s
  for s in '- > ## X' '1. > ### X' '> - > ## X' '> ## X' '- ## X' '+ # X' '2) ## X' \
           '[^1]: ## X' '> [^n]: - ## X' '>>## X' '   ## X' '    ## X' $'- item\n\n    ### X' \
           '- #' '* > 1. > ###### X'; do
    doc_shape "$s"
    seam_fails_with "$s" 'heading-like line that is not a column-0 # heading'
  done
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 subset: a setext underline of equals signs fails" {
  local s
  for s in $'Signed releases\n===' $'> Signed releases\n> =' $'- Signed releases\n  ==  ' '==='; do
    doc_shape "$s"
    seam_fails_with "$s" 'a line of = signs is a setext heading underline'
  done
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 subset: a line of dashes directly under text fails as a setext underline" {
  local s
  for s in $'Signed releases\n---' $'Signed releases\n-' $'- Signed releases\n  ---' $'> Signed\n> -' \
           $'Signed\n- - -' $'[^1]: Signed\n    ---' $'## Heading\n<!-- claim: x -->\n---'; do
    doc_shape "$s"
    seam_fails_with "$s" 'a line of dashes directly under text is a setext heading underline'
  done
  # A line holding only an empty list item or a footnote prefix is paragraph
  # text, not a blank line, so the dashes under it are still an underline.
  for s in $'Signed\n*\n---' $'Signed\n+\n---' $'Signed\n1.\n---' $'Signed\n2)\n---' \
           $'> Signed\n> *\n> ---' $'- Signed\n  *\n  ---' $'Signed\n*\n-' $'Signed\n[^1]:\n---'; do
    doc_shape "$s"
    seam_fails_with "$s" 'a line of dashes directly under text is a setext heading underline'
  done
  # Only a line of spaces is blank. A line of only spaces and `>` can be
  # paragraph continuation text (an indented `>` is lazy text, not a quote
  # marker), so the dashes under it are still an underline.
  for s in $'Sandbox\n    >\n---' $'> Sandbox\n>     >\n> ---' $'- Sandbox\n      >\n  ---' $'Sandbox\n     > \n---'; do
    doc_shape "$s"
    seam_fails_with "$s" 'a line of dashes directly under text is a setext heading underline'
  done
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 subset: a line holding only an empty list item or a bare footnote prefix fails" {
  local s
  for s in '*' '+' '1.' '2)' '* ' '> *' '  *' '- *' '> 1.' '[^1]:' '[^1]: ' \
           $'Signed\n*\n---' $'> Signed\n> *\n> ---' $'- Signed\n  *\n  ---' $'Signed\n[^1]:\n---'; do
    doc_shape "$s"
    seam_fails_with "$s" 'a line holding only an empty list item or a bare footnote prefix'
  done
}

# --- the subset: raw HTML ----------------------------------------------------

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 subset: a line that starts with raw HTML fails unless it is a one-line comment" {
  local s
  for s in '<div>' '<!-- a comment that runs on' $'- <!--\n## X\n-->' $'<pre>\n</style>\n## X\n</pre>' \
           $'<?>\n\n## X' '  <details>' '> <span>x</span>' '<!-->' '<!-- a --> trailing' \
           $'1. step\n   <merge-sha>'; do
    doc_shape "$s"
    seam_fails_with "$s" 'line starts with raw HTML — outside the traced subset'
  done
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 subset: a raw HTML heading tag fails anywhere outside a fence" {
  local s
  for s in '<h2>OpenSSF Scorecard (implemented)</h2>' '<H2 id=x>X</H2>' '> <h3>X</h3>' \
           'Inline <h1>X</h1> text' '- <h6 class="a">' 'Code `<h4>` span'; do
    doc_shape "$s"
    seam_fails_with "$s" 'raw HTML heading tag (<h1>..<h6>) — outside the traced subset'
  done
}

# --- the subset: fences ------------------------------------------------------

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 fences: a fence marker after a blockquote, list or footnote marker fails" {
  local s
  for s in $'> ```\n> code\n> ```' $'- ```\n  code' '[^1]: ~~~' $'1. > ~~~sh\n   > x'; do
    doc_shape "$s"
    seam_fails_with "$s" 'fence marker after a blockquote, list or footnote marker'
  done
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 fences: a line indented less than its fence fails as ambiguous" {
  local s
  for s in $'- item\n\n  ```\n  code\ndedented\n  ```' $'   ~~~\n  less\n   ~~~'; do
    doc_shape "$s"
    seam_fails_with "$s" 'line is indented less than the fence opened at line'
  done
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 fences: a fence closer indented four or more spaces fails as ambiguous" {
  local s
  for s in $'   ```\n   code\n     ```\n   ```' $'```\nfoo\n    ```\n```' $'- a\n\n  ~~~\n  x\n      ~~~\n  ~~~'; do
    doc_shape "$s"
    seam_fails_with "$s" 'is indented 4+ spaces — ambiguous'
  done
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 fences: a fence marker indented four or more spaces outside a fence fails as ambiguous" {
  local s
  # The two list-item shapes: CommonMark opens a fence at the 4+ marker, so a
  # gate that read it as text would open a phantom fence on the next marker
  # and hide the real heading inside it.
  for s in $'1. a\n     ~~~\n   ```\n   ~~~\n     ## New control (implemented)\n   ```' \
           $'- a\n\n    ```\n  ```\n  ## OpenSSF Scorecard (implemented)\n  ```\n    ```' \
           $'    ```\n    code\n    ```' '     ~~~sh' $'- a\n\n    ~~~\n    x\n    ~~~'; do
    doc_shape "$s"
    seam_fails_with "$s" 'fence marker indented 4+ spaces — ambiguous'
  done
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 fences: a fence never closed fails instead of hiding the rest of the document" {
  local s
  for s in $'```text\nnever closed' $'````\nx\n```' $'~~~\nx\n```' $'```\nx\n``` trailing'; do
    doc_shape "$s"
    seam_fails_with "$s" 'fence opened here is never closed'
  done
  reset; printf '\n```\n' >>"$DOC"
  seam_fails_with 'fence at EOF' 'fence opened here is never closed'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 fences: only a real fence hides lines, so headings after fence-like lines stay visible" {
  local s
  for s in $'```\nexample:\n```bash\n```\n\n### Signed releases (implemented)\n' \
           $'```x``` is inline code, not a fence.\n\n### Signed releases (implemented)\n\n```x``` again.\n' \
           $'    ```\n### Signed releases (implemented)\n    ```\n' \
           $'~~~\n```\n~~~\n### Signed releases (implemented)\n'; do
    doc_shape "$s"
    seam_fails_with "$s" 'heading "Signed releases (implemented)" has no claim anchor'
  done
}

# --- scope -------------------------------------------------------------------

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 scope: every heading after the title is in scope, wherever it sits" {
  local want='heading "Signed releases" has no claim anchor'
  doc_shape $'### Signed releases\n\nEvery release is signed.\n'
  seam_fails_with 'h3 in the control sections' "$want"
  doc_shape $'# Signed releases\n'
  seam_fails_with 'h1 inside the document' "$want"
  reset; doc_insert_before 'The consolidated security reference' $'## Signed releases\n'
  seam_fails_with 'between the title and the first section' "$want"
  reset; printf '\n## Signed releases\n' >>"$DOC"
  seam_fails_with 'after Related' "$want"
  reset; doc_insert_before '## Related' $'## Signed releases\n'
  seam_fails_with 'after the incident-response section' "$want"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 scope: the title or an exempt heading that carries a status word fails" {
  reset; replace_row "$DOC" '### Detection signals' '### Detection signals (implemented)'
  seam_fails_with 'labelled runbook heading' 'exempt heading "Detection signals (implemented)" carries a status word'
  reset; replace_row "$DOC" '### Detection signals' '### Network egress is blocked by the shipped sandbox'
  seam_fails_with 'status word in runbook prose heading' 'exempt heading "Network egress is blocked by the shipped sandbox" carries a status word'
  reset; replace_row "$DOC" '## Incident response' '## Incident response (deferred)'
  seam_fails_with 'labelled incident response' 'exempt heading "Incident response (deferred)" carries a status word'
  reset; replace_row "$DOC" '# Security model' '# Security model (implemented)'
  seam_fails_with 'labelled title' 'the title "Security model (implemented)" carries a status word'
  local hg; hg="Detection signals (sh$(printf '\321\226')pped)"
  reset; replace_row "$DOC" '### Detection signals' "### $hg"
  seam_fails_with 'homoglyph in an exempt heading' "exempt heading \"$hg\" contains a non-ASCII character"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 scope: a claim anchor under the title or an exempt heading fails" {
  reset; replace_row "$DOC" '### Detection signals' $'### Detection signals\n<!-- claim: detection-signals -->'
  printf 'detection-signals|aspirational|\n@baseline aspirational=detection-signals\n' >>"$MAN"
  seam_fails_with 'anchor under a runbook heading' 'claim anchor under an exempt heading ("Detection signals")'
  reset; replace_row "$DOC" '# Security model' $'# Security model (Zero Trust R1–R9)\n<!-- claim: title -->'
  seam_fails_with 'anchor under the title' 'claim anchor under the title ("Security model (Zero Trust R1–R9)")'
}

# --- the trace ---------------------------------------------------------------

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 trace: a claim anchor that is not directly under an in-scope heading fails" {
  local s
  for s in $'Some closing prose.\n<!-- claim: stray-claim -->' '> <!-- claim: stray-claim -->' \
           '- <!-- claim: stray-claim -->' '<!--claim: stray-claim-->' $'### Signed releases\n\n<!-- claim: stray-claim -->'; do
    doc_shape "$s"
    seam_fails_with "$s" 'claim anchor is not on the line directly after an in-scope heading'
  done
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 trace: a claim anchor id that is not lower-kebab fails" {
  doc_shape $'### Odd control\n<!-- claim: Odd_Control -->'
  seam_fails_with 'Odd_Control' "heading \"Odd control\" has claim id 'Odd_Control', which is not lower-kebab"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 trace: two headings carrying the same claim id fail as a duplicate" {
  doc_shape $'### Second scorecard\n<!-- claim: openssf-scorecard -->'
  seam_fails_with 'second scorecard' "duplicate claim id 'openssf-scorecard' (heading \"Second scorecard\")"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 trace: a claim anchor with no manifest row fails and names the id" {
  doc_shape $'### Orphan control\n<!-- claim: orphan-control -->'
  seam_fails_with 'orphan' "claim anchor 'orphan-control' has no row in docs/security-claims.manifest"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 trace: a manifest row with no claim anchor in the document fails" {
  reset; printf 'ghost-claim|aspirational|\n@baseline aspirational=ghost-claim\n' >>"$MAN"
  seam_fails_with 'ghost row' "row 'ghost-claim' has no claim anchor in docs/security.md"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 trace: a duplicate manifest row id fails" {
  reset; printf 'ai-bom|aspirational|\n' >>"$MAN"
  seam_fails_with 'duplicate row' "duplicate claim id 'ai-bom'"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 trace: a manifest row id that is not lower-kebab fails" {
  reset; printf 'Bad_Id|aspirational|\n' >>"$MAN"
  seam_fails_with 'Bad_Id' "claim id 'Bad_Id' is not lower-kebab"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 trace: a manifest row without exactly three fields fails as malformed" {
  local r
  for r in 'broken-row|enforced' 'broken-row|aspirational||'; do
    reset; printf '%s\n' "$r" >>"$MAN"
    seam_fails_with "$r" "malformed row (want claim-id|status|evidence): $r"
  done
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 trace: a manifest row with a status outside the four fails" {
  row_shape config-integrity 'config-integrity|implemented|home/hooks/guard-default-branch.sh'
  seam_fails_with 'implemented status' "row 'config-integrity' has unknown status 'implemented'"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 fail-closed: a document with no in-scope heading fails instead of passing vacuously" {
  reset; printf '# Security model\n\nNothing here.\n' >"$DOC"
  seam_fails_with 'empty document' 'docs/security.md: no in-scope heading found'
  reset; : >"$DOC"
  seam_fails_with 'zero-byte document' 'docs/security.md: no in-scope heading found'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 fail-closed: a missing claims manifest fails rather than skipping the trace" {
  reset; rm "$MAN"
  seam_fails_with 'no manifest' 'docs/security-claims.manifest and tests/gate-falsification.manifest must all exist for the claim trace'
}

# --- the ratchet -------------------------------------------------------------

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 ratchet: a status swap that leaves every count unchanged fails until the @baseline lines move" {
  reset
  replace_row "$MAN" 'openssf-scorecard|' 'openssf-scorecard|partial|scripts/lint-shell.sh'
  replace_row "$DOC" '### OpenSSF Scorecard' '### OpenSSF Scorecard (partially implemented)'
  replace_row "$MAN" 'observability|' 'observability|deferred|'
  [ "$(status_count partial)" -eq "$(status_count partial "$ORIG/man")" ]
  seam_fails_with 'swap' "row 'openssf-scorecard' is partial but the reviewed @baseline has it deferred — a status moved"
  grep -qF "row 'observability' is deferred but the reviewed @baseline has it partial" <<<"$output"
  # Moving both ids in the @baseline lines is the reviewed edit that passes.
  sed -i.bak -e 's/^\(@baseline deferred=\)observability-deferred,openssf-scorecard$/\1observability,observability-deferred/' \
    -e 's/^\(@baseline partial=.*\),observability,/\1,openssf-scorecard,/' "$MAN"
  seam_passes 'swap with the @baseline moved'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 ratchet: a row missing from the @baseline, or an @baseline id with no row, fails" {
  reset; awk '!/^@baseline/ || !/sandboxing/ { print } /^@baseline/ && /sandboxing/ { sub(/,sandboxing/, ""); print }' "$ORIG/man" >"$MAN"
  seam_fails_with 'row not in @baseline' "row 'sandboxing' (partial) is not in the reviewed @baseline"
  reset; printf '@baseline deferred=ghost-id\n' >>"$MAN"
  seam_fails_with 'ghost @baseline id' "@baseline lists 'ghost-id', which has no manifest row"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 ratchet: missing @baseline lines, or a status with none, fail" {
  reset; awk '!/^@baseline /' "$ORIG/man" >"$MAN"
  seam_fails_with 'no @baseline' 'no @baseline lines — the reviewed per-id statuses are missing'
  reset; awk '!/^@baseline enforced=/' "$ORIG/man" >"$MAN"
  seam_fails_with 'no enforced line' 'no @baseline enforced= line — every status needs one'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 ratchet: a malformed @baseline line or entry, or an id listed twice, fails" {
  local b
  for b in '@baseline enforced=0 partial=13' '@baseline foo=x' '@baseline partial=Bad_Id'; do
    reset; printf '%s\n' "$b" >>"$MAN"
    seam_fails_with "$b" "malformed @baseline (want @baseline <enforced|partial|aspirational|deferred>=<id>,<id>…): $b"
  done
  reset; printf '@baseline deferred=a--b\n' >>"$MAN"
  seam_fails_with 'non-kebab entry' "@baseline entry 'a--b' is not a lower-kebab claim id"
  reset; printf '@baseline aspirational=ai-bom\n' >>"$MAN"
  seam_fails_with 'twice' "claim id 'ai-bom' is listed twice in the @baseline lines"
}

# --- evidence ----------------------------------------------------------------

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: an enforced or partial row that names no evidence fails" {
  local s
  for s in enforced partial; do
    row_shape config-integrity "config-integrity|$s|"
    seam_fails_with "$s" "row 'config-integrity' is $s but names no evidence"
  done
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: an enforced row with no bats test and no section fails" {
  row_shape config-integrity 'config-integrity|enforced|home/hooks/guard-default-branch.sh .github/workflows/ci.yml'
  seam_fails_with 'no test' "row 'config-integrity' is enforced but cites no .bats test and no section:"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: an evidence path that does not exist fails and names the row" {
  row_shape config-integrity 'config-integrity|partial|.github/workflows/no-such-workflow.yml tests/harness/gate-hooks.bats'
  seam_fails_with 'missing path' "row 'config-integrity' evidence '.github/workflows/no-such-workflow.yml' does not exist"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: an absolute or parent-relative evidence path is refused even when it exists" {
  local p
  for p in /etc/hosts ../repo/README.md scripts/../scripts/lint-shell.sh scripts/.. ./scripts/lint-shell.sh scripts//lint-shell.sh scripts/; do
    row_shape config-integrity "config-integrity|partial|$p"
    seam_fails_with "$p" "row 'config-integrity' evidence '$p' is not a repo-relative path"
  done
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: a tracked symlink, or a path through a symlinked directory, is refused" {
  ln -s ../scripts/lint-shell.sh "$FX/docs/evidence-link.sh"
  ln -s scripts "$FX/linked-scripts"
  git -C "$FX" add docs/evidence-link.sh linked-scripts
  row_shape config-integrity 'config-integrity|partial|docs/evidence-link.sh'
  seam_fails_with 'file link' "row 'config-integrity' evidence 'docs/evidence-link.sh' is or passes through a symlink ('docs/evidence-link.sh')"
  row_shape config-integrity 'config-integrity|partial|linked-scripts/lint-shell.sh'
  seam_fails_with 'dir link' "row 'config-integrity' evidence 'linked-scripts/lint-shell.sh' is or passes through a symlink ('linked-scripts')"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: an untracked file cited as evidence is refused" {
  cp "$FX/scripts/lint-shell.sh" "$FX/scripts/untracked-evidence.sh"
  row_shape config-integrity 'config-integrity|partial|scripts/untracked-evidence.sh'
  seam_fails_with 'untracked' "row 'config-integrity' evidence 'scripts/untracked-evidence.sh' is not tracked by git"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: the traced document, the manifest and Markdown are refused as evidence" {
  local p
  for p in docs/security.md docs/security-claims.manifest README.md docs/X.MARKDOWN; do
    row_shape config-integrity "config-integrity|partial|$p"
    seam_fails_with "$p" "row 'config-integrity' evidence '$p' is the traced document, the manifest or Markdown"
  done
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: a bats file that greps docs/security.md is refused as a doc-grep test" {
  row_shape config-integrity 'config-integrity|partial|tests/requirements/req-383.bats'
  seam_fails_with 'doc grep' "row 'config-integrity' evidence 'tests/requirements/req-383.bats' reads docs/security.md or the claims manifest — a doc-grep test is not evidence"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: a section item that is not a validate-config section fails" {
  local e
  for e in 'section:Scorecard runs weekly' 'home/hooks/guard-default-branch.sh section:'; do
    row_shape config-integrity "config-integrity|partial|$e"
    seam_fails_with "$e" "row 'config-integrity' evidence 'section:${e#*section:}' is not a validate-config.sh section"
  done
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: a section that reads the document, this trace included, is not evidence" {
  local sec='security.md claims trace to evidence (AB#662)'
  row_shape openssf-scorecard "openssf-scorecard|deferred|tests/harness/lint-shell.bats section:$sec"
  seam_fails_with 'the trace itself' "row 'openssf-scorecard' evidence 'section:$sec' reads docs/security.md or the claims manifest"
  # Any other section whose code names the document is refused the same way.
  reset
  SCT_P='echo "== git pre-commit hook is executable =="' awk '{ print } $0 == ENVIRON["SCT_P"] { print "grep -q x docs/security.md || true"; d = 1 } END { exit !d }' \
    "$FX/scripts/validate-config.sh" >"$FX/vc.tmp" && mv "$FX/vc.tmp" "$FX/scripts/validate-config.sh"
  seam_fails_with 'a doc-reading section' "row 'config-integrity' evidence 'section:git pre-commit hook is executable' reads docs/security.md or the claims manifest"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 evidence: a section whose covered row the falsification-manifest reader rejects, or that has none, is not evidence" {
  local p='section:git pre-commit hook is executable|'
  local r
  # No row at all, then rows REQ-543 itself rejects: an anchor too short to
  # prove anything, an anchor that is the gate's own title, a stray 5th field.
  for r in '' "${p}covered|scripts/validate-config.sh|ok:" \
           "${p}covered|scripts/validate-config.sh|git pre-commit hook is executable" \
           "${p}covered|scripts/validate-config.sh|a long enough anchor that is real|extra"; do
    reset
    SCT_P="$p" awk 'index($0, ENVIRON["SCT_P"]) != 1' "$ORIG/gfm" >"$GFM"
    [ -n "$r" ] && printf '%s\n' "$r" >>"$GFM"
    seam_fails_with "${r:-no row}" "row 'config-integrity' evidence 'section:git pre-commit hook is executable' has no covered falsification row in tests/gate-falsification.manifest that the REQ-543 check accepts"
  done
}

# --- status words in headings --------------------------------------------------

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 labels: a status word anywhere in a heading that disagrees with its row fails" {
  local h
  while IFS='|' read -r h want row; do
    claim_shape "$h" "$row"
    seam_fails_with "$h over $row" "heading \"$h\" is labelled $want but its row 'probe-claim' is $row"
  done <<'EOF'
Signed releases (implemented)|enforced|partial
OpenSSF Scorecard: implemented|enforced|deferred
Signed releases -- implemented|enforced|deferred
Signed releases R1–R9 implemented scope|enforced|deferred
Enforced approval for releases|enforced|partial
Signed releases (active)|enforced|aspirational
Signed releases (live)|enforced|aspirational
Signed releases (complete)|enforced|aspirational
Signed releases (completed)|enforced|aspirational
Signed releases (in place)|enforced|aspirational
Signed releases (enabled by default)|enforced|deferred
Signed releases (deployed)|enforced|deferred
Signed releases (operational)|enforced|deferred
What ships today|enforced|partial
Signed releases (partially implemented)|partial|aspirational
Signed releases (partly shipped)|partial|aspirational
Signed releases (target state, Aspirational)|aspirational|partial
Signed releases — deferred|deferred|aspirational
EOF
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 labels: a negated status word fails as ambiguous" {
  local h
  for h in 'Signed releases (not yet implemented)' 'Signed releases (not shipped)' 'Signed releases - not implemented' \
           'Signed releases (deferred - not shipped)' 'Signed releases (never enforced)' 'Signed releases: no longer active' \
           "Signed releases isn't enforced" 'Signed releases (unimplemented)' 'Signed releases (non-enforced)' \
           'Signed releases (inactive)' 'Signed releases (incomplete)' 'Signed releases (disabled)'; do
    claim_shape "$h" aspirational
    seam_fails_with "$h" "heading \"$h\" negates a status word"
  done
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 labels: a heading that names two statuses fails as ambiguous" {
  local h
  while IFS='|' read -r h pair; do
    claim_shape "$h" deferred
    seam_fails_with "$h" "heading \"$h\" names two statuses ($pair) — ambiguous"
  done <<'EOF'
Signed releases (implemented, deferred)|enforced deferred
Signed releases: deferred, partially shipped|deferred partial
Signed releases (aspirational) live|aspirational enforced
EOF
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 labels: a non-ASCII character that could hide a status word fails" {
  local h
  while IFS='|' read -r h what; do
    claim_shape "$h" deferred
    seam_fails_with "$h" "heading \"$h\" contains $what"
  done <<EOF
Signed releases (impl$(printf '\342\200\213')emented)|a non-ASCII character
Signed releases (impl$(printf '\302\255')emented)|a non-ASCII character
Signed releases (impl$(printf '\320\265')mented)|a non-ASCII character
EOF
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 labels: a heading holding an inline-markup character fails, whatever it hides" {
  local h want="contains the inline-markup character '"
  # Tags, comments, link titles, reference links, a badge image, entities,
  # escapes, emphasis and code spans: each can hide a status word from a
  # plain-text reading or render one, so the character alone fails.
  while IFS= read -r h; do
    claim_shape "$h" deferred
    seam_fails_with "$h" "heading \"$h\" $want"
  done <<'EOF'
Signed releases (impl<b></b>emented)
Size limits (< 1 MB, enforced >)
Signed releases (impl<span title=">">emented)
Signed releases (impl<!-- > -->emented)
Signed releases ([impl](x "a)b")emented)
Signed releases ([impl](x(y))emented)
Signed releases ([impl][r]emented)
Signed releases ([impl]emented)
Signed releases [partial][enforced]
Signed releases [shipped]
OpenSSF Scorecard ![](https://img.shields.io/badge/status-implemented-green)
Signed releases (impl&#101;mented)
Signed releases (impl&#x65;mented)
Signed releases (impl&#8203;emented)
Signed releases (impl&shy;emented)
Signed releases (impl&eacute;mented)
Signed releases &amp; provenance
Signed releases (i\*\*mple\*\*mented)
Sandbox en\&#102;orced
Signed releases (*implemented*)
Signed releases (__implemented__)
Signed releases (~~deferred~~ implemented)
Signed releases (`implemented`)
Signed releases, done!
Signed releases ($implemented$)
EOF
  claim_shape 'Size limits (< 1 MB)' partial
  seam_fails_with 'leftmost character' "heading \"Size limits (< 1 MB)\" ${want}<'"
  # The title and an exempt heading are held to the same rule.
  reset; replace_row "$DOC" '### Detection signals' '### Detection signals <b>live</b>'
  seam_fails_with 'exempt heading' "exempt heading \"Detection signals <b>live</b>\" ${want}<'"
  reset; replace_row "$DOC" '# Security model' '# Security model *shipped*'
  seam_fails_with 'title' "the title \"Security model *shipped*\" ${want}*'"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 subset: a NUL byte fails before the parser runs, and a NUL count that cannot run fails" {
  reset; printf '\n## Sandbox\000 enforced\n' >>"$DOC"
  seam_fails_with 'NUL in a heading' 'docs/security.md: NUL byte (1 in the document) — outside the traced subset'
  reset; printf 'Prose\000 and \000 more.\n' >>"$DOC"
  seam_fails_with 'NUL in prose' 'docs/security.md: NUL byte (2 in the document) — outside the traced subset'
  refute_line_matching '^ok:' "$output"
  local t
  for t in tr wc; do
    reset; SHIM=""
    # shellcheck disable=SC2016  # shim body, expanded by the shim
    shim "$t" 'case " $* " in *" -dc "*|" -c ") exit 1 ;; esac'
    seam_fails_with "$t fails" 'could not count NUL bytes in docs/security.md (tr or wc failed)'
  done
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 subset: a UTF-8 byte-order mark at the start of the document fails" {
  reset; { printf '\357\273\277'; cat "$ORIG/doc"; } >"$DOC"
  seam_fails_with 'BOM before the title' 'docs/security.md:1: UTF-8 byte-order mark at the start of the file — outside the traced subset'
  refute_line_matching 'has no claim anchor' "$output"
  reset; { printf '\357\273\277## Signed releases (implemented)\n\n'; cat "$ORIG/doc"; } >"$DOC"
  seam_fails_with 'BOM before a heading' 'UTF-8 byte-order mark at the start of the file'
}

# --- a helper that fails is a FAIL ---------------------------------------------

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 fail-closed: a parser that exits without its summary, or non-zero, fails" {
  local body
  # shellcheck disable=SC2016  # shim bodies, expanded by the shim
  for body in '[ -n "${SCT_MAN:-}" ] && exit 0' '[ -n "${SCT_MAN:-}" ] && { "$real" "$@"; exit 3; }'; do
    reset; shim awk "$body"
    seam_fails_with "$body" 'the claim-trace parser exited '
  done
  grep -qF 'the claim-trace parser exited 3 or printed no summary' <<<"$output"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 fail-closed: git ls-files failing fails rather than skipping the tracked check" {
  # shellcheck disable=SC2016  # shim body, expanded by the shim
  shim git 'case " $* " in *" ls-files "*) exit 128 ;; esac'
  seam_fails_with 'ls-files' 'git ls-files failed — evidence cannot be checked as tracked'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 fail-closed: an unreadable cited bats file fails rather than passing the doc-grep check" {
  # Running as root defeats the permission bit; skip rather than assert
  # something the environment cannot produce (governance-profile.bats).
  if [ "$(id -u)" -eq 0 ]; then skip 'running as root defeats chmod 000'; fi
  chmod 000 "$FX/tests/harness/lint-shell.bats"
  seam_fails_with 'unreadable bats' 'could not read the cited .bats evidence (grep exit 2)'
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 fail-closed: a section scan or falsification-manifest read that fails is a FAIL" {
  # shellcheck disable=SC2016  # shim body, expanded by the shim
  shim awk '[ -n "${SCT_SCAN:-}" ] && exit 2'
  seam_fails_with 'scan' 'could not scan scripts/validate-config.sh for sections that read the document (awk exit 2)'
  SHIM=""
  if [ "$(id -u)" -eq 0 ]; then skip 'running as root defeats chmod 000'; fi
  chmod 000 "$GFM"
  seam_fails_with 'unreadable falsification manifest' 'could not read tests/gate-falsification.manifest for covered falsification rows'
}

# --- full linter runs (the only three) -------------------------------------------

@test "AB662 full run: the shipped tree passes validate-config with 0 FAIL" {
  full_run
  [ "$status" -eq 0 ]
  grep -qE "^ok: +$(row_count) in-scope security.md headings each trace to a manifest row with resolving evidence " <<<"$(section_out)"
  refute_line_matching '^FAIL' "$output"
}

@test "AB662 full run: the falsification meta-check accepts a manifest row for every tagged test here" {
  full_run
  local rows tags accepted
  rows="$(grep -cF "$SCT_GID|covered|tests/requirements/ab-662-security-claim-traceability.bats|" "$GFM")"
  tags="$(grep -cxF "# @falsifies $SCT_GID" "$BATS_TEST_FILENAME")"
  accepted="$(grep -cF "ok:   $SCT_GID — covered (tests/requirements/ab-662-security-claim-traceability.bats:" <<<"$output")"
  echo "rows=$rows tags=$tags accepted=$accepted"
  [ "$tags" -gt 30 ]
  [ "$rows" -eq "$tags" ]
  [ "$accepted" -eq "$tags" ]
  refute_line_matching "^FAIL: $SCT_GID" "$output"
}

# @falsifies section:security.md claims trace to evidence (AB#662)
@test "AB662 full run: a tree that is not the top of a git work tree fails rather than skipping the tracked check" {
  full_tree
  rm -rf "$FX/.git"
  run bash "$FX/scripts/validate-config.sh"
  [ "$status" -ne 0 ]
  grep -qF "is not the top of a git work tree — evidence cannot be checked as tracked" <<<"$(section_out)"
  refute_line_matching '^ok:' "$(section_out)"
}
