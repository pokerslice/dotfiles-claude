#!/usr/bin/env bats
# @verifies REQ-636
# AB#985 spec pass — REQ-636 "Requirement-mapped verification is a precondition
# of governed work". One test per Requirement scenario, named
# `REQ-636: <scenario> - <detail>`.
#
# Actor: the Operator. Task: Start governed work on a change. Questions: the
# scope verdict (scripts/drain/check-scope.sh: exit 0 in scope, 3 excess) and
# the adoption verdict (scripts/verify-requirement-adoption.sh: exit 0 adopted,
# 3 refused). This item's slice: a change that adds ids to
# .claude/requirements.json which its own new tests name keeps the manifest
# current and must not trip a scope stop; any other manifest change still does.
#
# The annotation token is assembled at runtime: tests/ is a scanned adoption
# root, so a literal token plus a fixture id would enrol the fixture in this
# repository's own adoption scan.
bats_require_minimum_version 1.5.0
ann() { printf '# @%s REQ-%s\n' 'verifies' "$1"; }

setup() {
  REPO="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd -P)"
  SCOPE="${REPO}/scripts/drain/check-scope.sh"
  ADOPT="${REPO}/scripts/verify-requirement-adoption.sh"
  export DRAIN_HOOK_LIB="${REPO}/home/hooks/lib.sh"
  WS="$BATS_TEST_TMPDIR/proj"
}

# --- Givens -----------------------------------------------------------------

a_project_with_requirement_mapped_verification() {
  mkdir -p "$WS/.claude" "$WS/tests"
  git init -q -b main "$WS"
  git -C "$WS" config user.email tester@example.com
  git -C "$WS" config user.name Tester
  git -C "$WS" config commit.gpgsign false
  printf '{"component":"fixture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"}]}' \
    >"$WS/.claude/requirements.json"
  ann 9001 >"$WS/tests/sample-9001.bats"
  git -C "$WS" add -f -A
  git -C "$WS" commit -q -m base
  git -C "$WS" checkout -q -b change
}

a_change_commits() {  # <message>
  git -C "$WS" add -f -A
  git -C "$WS" commit -q -m "$1"
}

# --- Tasks / Questions -------------------------------------------------------

operator_checks_scope_of_change() {
  bash "$SCOPE" --worktree "$WS" --base main --item "AB#985" --glob 'tests/**'
}

operator_checks_adoption() {
  bash "$ADOPT" --repo "$WS"
}

# --- Scenarios --------------------------------------------------------------

@test "REQ-636: A project with requirement-mapped verification is operated on - its own new test and manifest id raise no scope stop" {
  a_project_with_requirement_mapped_verification
  ann 9002 >"$WS/tests/sample-9002.bats"
  printf '{"component":"fixture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"}]}' \
    >"$WS/.claude/requirements.json"
  a_change_commits "add a requirement and the test that verifies it"

  run --separate-stderr operator_checks_scope_of_change
  [ "$status" -eq 0 ]
  [ "$(jq -r '.excess | length' <<<"$output")" -eq 0 ]

  run --separate-stderr operator_checks_adoption
  [ "$status" -eq 0 ]
  [ "$(jq -r '.adopted' <<<"$output")" = "true" ]
}

@test "REQ-636: A project without requirement-mapped verification is refused - a manifest id no test names is a scope stop and an adoption refusal" {
  a_project_with_requirement_mapped_verification
  printf '{"component":"fixture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9003"}]}' \
    >"$WS/.claude/requirements.json"
  a_change_commits "declare a requirement nothing verifies"

  run --separate-stderr operator_checks_scope_of_change
  [ "$status" -eq 3 ]
  [ "$(jq -r '.excess | index(".claude/requirements.json") != null' <<<"$output")" = "true" ]

  run --separate-stderr operator_checks_adoption
  [ "$status" -eq 3 ]
  [ "$(jq -r '.adopted' <<<"$output")" = "false" ]
  # the missing adoption artifact is named
  [[ "$output" == *"REQ-9003"* ]]
}

@test "REQ-636: Adoption is enforced by a gate, not by prose - a manifest edit that is not purely adding ids its own tests name is a scope stop" {
  a_project_with_requirement_mapped_verification
  # a new test AND a manifest edit that also drops an existing id and
  # redirects the scanned roots: not "ids its own new tests name"
  ann 9002 >"$WS/tests/sample-9002.bats"
  printf '{"component":"fixture","test_roots":["."],"requirements":[{"id":"REQ-9002"}]}' \
    >"$WS/.claude/requirements.json"
  a_change_commits "rewrite the manifest"

  run --separate-stderr operator_checks_scope_of_change
  [ "$status" -eq 3 ]                                  # the exit status is the gate
  [ "$(jq -r '.excess | index(".claude/requirements.json") != null' <<<"$output")" = "true" ]
}

# --- AB#985 writer cases: the closed shape, rule by rule ----------------------
#
# Every refusal below asserts the RULE that refused (`.not_admitted[0].code`),
# not only the exit status: before AB#985 every manifest edit outside the
# surface was excess, so an exit-3 assertion alone would pass without the
# admission existing and prove nothing about which rule holds the line.

manifest_with() {  # <id>... — the fixture manifest, declaring exactly these ids
  local ids="" i
  mkdir -p "$WS/.claude"
  for i in "$@"; do ids="${ids:+$ids,}{\"id\":\"REQ-$i\"}"; done
  printf '{"component":"fixture","test_roots":["tests"],"requirements":[%s]}' "$ids" \
    >"$WS/.claude/requirements.json"
}

# Test declarations naming an id, assembled at runtime for the same reason as
# ann(): a literal one here would enrol the fixture id in this repo's scan.
bats_test_naming() { printf '@%s "REQ-%s: fixture" { true; }\n' 'test' "$1"; }
it_naming() { printf '%s("REQ-%s: fixture", () => {});\n' 'it' "$1"; }

on_the_base() {  # <message> — commit what the caller wrote to the base branch
  git -C "$WS" add -f -A
  git -C "$WS" stash -q
  git -C "$WS" checkout -q main
  git -C "$WS" stash pop -q
  git -C "$WS" add -f -A
  git -C "$WS" commit -q -m "$1"
  git -C "$WS" checkout -q change
  git -C "$WS" merge -q --ff-only main
}

scope_verdict() { run --separate-stderr operator_checks_scope_of_change; }
refused_by() { [ "$(jq -r '.not_admitted[0].code' <<<"$output")" = "$1" ]; }
manifest_is_excess() {
  [ "$(jq -r '.excess | index(".claude/requirements.json") != null' <<<"$output")" = "true" ]
}

@test "AB985: an added id named by a new verifies tag is admitted, and the finding records it" {
  a_project_with_requirement_mapped_verification
  ann 9002 >"$WS/tests/sample-9002.bats"
  manifest_with 9001 9002
  a_change_commits "add REQ-9002 with its test"

  scope_verdict
  [ "$status" -eq 0 ]
  [ "$(jq -c '.excess' <<<"$output")" = '[]' ]
  [ "$(jq -r '.admitted[0].path' <<<"$output")" = ".claude/requirements.json" ]
  [ "$(jq -c '.admitted[0].added_ids' <<<"$output")" = '["REQ-9002"]' ]
  [ "$(jq -c '.not_admitted' <<<"$output")" = '[]' ]
  [[ "$stderr" == *"admitted outside the surface"* ]]
}

@test "AB985: an added id named by a new REQ-NNN test name is admitted, in bats and in a quoted-name framework, wherever it is inserted" {
  a_project_with_requirement_mapped_verification
  bats_test_naming 9000 >"$WS/tests/front.bats"
  it_naming 9002 >"$WS/tests/back.test.js"
  manifest_with 9000 9001 9002
  a_change_commits "add ids before and after the existing one"

  scope_verdict
  [ "$status" -eq 0 ]
  [ "$(jq -c '.admitted[0].added_ids' <<<"$output")" = '["REQ-9000","REQ-9002"]' ]
}

@test "AB985: the comparison is of parsed JSON - a reformatted manifest that adds a named id is admitted" {
  a_project_with_requirement_mapped_verification
  ann 9002 >"$WS/tests/sample-9002.bats"
  jq --indent 4 '{requirements: (.requirements + [{id: "REQ-9002"}]), test_roots, component}' \
    "$WS/.claude/requirements.json" >"$WS/new.json"
  mv "$WS/new.json" "$WS/.claude/requirements.json"
  a_change_commits "reformat and add"

  scope_verdict
  [ "$status" -eq 0 ]
  [ "$(jq -c '.admitted[0].added_ids' <<<"$output")" = '["REQ-9002"]' ]
}

@test "AB985: an added id without a tag stops, even beside one that is named" {
  a_project_with_requirement_mapped_verification
  ann 9002 >"$WS/tests/sample-9002.bats"
  manifest_with 9001 9002 9004
  a_change_commits "add one named and one unnamed id"

  scope_verdict
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by unnamed-id
  [[ "$(jq -r '.not_admitted[0].reason' <<<"$output")" == *"REQ-9004"* ]]
  [[ "$(jq -r '.not_admitted[0].reason' <<<"$output")" != *"REQ-9002"* ]]
}

@test "AB985: an id only a pre-existing test names stops, even when the change touches that test" {
  a_project_with_requirement_mapped_verification
  ann 9006 >"$WS/tests/old-9006.bats"
  on_the_base "a test naming an id the manifest does not declare"
  printf '# a later edit\n' >>"$WS/tests/old-9006.bats"
  manifest_with 9001 9006
  a_change_commits "declare the id an existing test already names"

  scope_verdict
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by unnamed-id
}

@test "AB985: a removed id stops" {
  a_project_with_requirement_mapped_verification
  ann 9002 >"$WS/tests/sample-9002.bats"
  manifest_with 9002
  a_change_commits "add one id, drop another"

  scope_verdict
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by existing-entries-changed
}

@test "AB985: a changed component field stops" {
  a_project_with_requirement_mapped_verification
  ann 9002 >"$WS/tests/sample-9002.bats"
  printf '{"component":"another","test_roots":["tests"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"}]}' \
    >"$WS/.claude/requirements.json"
  a_change_commits "add an id and rename the component"

  scope_verdict
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by other-field-changed
}

@test "AB985: a reordered array stops, whether or not it also adds a named id" {
  a_project_with_requirement_mapped_verification
  ann 9005 >"$WS/tests/sample-9005.bats"
  manifest_with 9001 9005
  on_the_base "two declared ids"

  manifest_with 9005 9001
  a_change_commits "reorder"
  scope_verdict
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by existing-entries-changed

  ann 9002 >"$WS/tests/sample-9002.bats"
  manifest_with 9005 9001 9002
  a_change_commits "reorder and add"
  scope_verdict
  [ "$status" -eq 3 ]
  refused_by existing-entries-changed
}

@test "AB985: a manifest edit that adds no id is not admitted" {
  a_project_with_requirement_mapped_verification
  jq . "$WS/.claude/requirements.json" >"$WS/new.json"
  mv "$WS/new.json" "$WS/.claude/requirements.json"
  a_change_commits "reformat only"

  scope_verdict
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by adds-nothing
}

@test "AB985: a duplicate key stops, at the top level and inside an entry" {
  a_project_with_requirement_mapped_verification
  ann 9002 >"$WS/tests/sample-9002.bats"
  # the text a reviewer reads first is the base array; jq keeps the last
  printf '{"component":"fixture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"}],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"}]}' \
    >"$WS/.claude/requirements.json"
  a_change_commits "a repeated top-level key"
  scope_verdict
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by duplicate-key

  printf '{"component":"fixture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9003","id":"REQ-9002"}]}' \
    >"$WS/.claude/requirements.json"
  a_change_commits "a repeated key inside an added entry"
  scope_verdict
  [ "$status" -eq 3 ]
  refused_by duplicate-key
}

@test "AB985: an added entry that is not exactly an id, or an id added twice, stops" {
  a_project_with_requirement_mapped_verification
  ann 9002 >"$WS/tests/sample-9002.bats"
  printf '{"component":"fixture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002","note":"x"}]}' \
    >"$WS/.claude/requirements.json"
  a_change_commits "an entry with an extra field"
  scope_verdict
  [ "$status" -eq 3 ]
  refused_by entry-shape

  printf '{"component":"fixture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"},"REQ-9002"]}' \
    >"$WS/.claude/requirements.json"
  a_change_commits "a bare string entry"
  scope_verdict
  [ "$status" -eq 3 ]
  refused_by entry-shape

  manifest_with 9001 9002 9002
  a_change_commits "the same id twice"
  scope_verdict
  [ "$status" -eq 3 ]
  refused_by duplicate-id
}

@test "AB985: a naming outside a test file, not at line start, under .claude or over-long is not this change's test" {
  a_project_with_requirement_mapped_verification
  ann 9002 >"$WS/tests/notes-9002.md"                     # a doc, not a test
  ann 9002 >"$WS/tests/helper-9002.sh"                    # not a test-file name
  mkdir -p "$WS/tests/.claude"
  ann 9002 >"$WS/tests/.claude/hidden.bats"               # under .claude
  printf 'run echo "%s"\n' "$(ann 9002)" >"$WS/tests/quoted.bats"  # not at line start
  ann 1234567890123456789 >"$WS/tests/long.bats"          # 19 digits names nothing
  printf '{"component":"fixture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"},{"id":"REQ-123456789012345678"}]}' \
    >"$WS/.claude/requirements.json"
  a_change_commits "namings that are not tests"

  scope_verdict
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by unnamed-id
  [[ "$(jq -r '.not_admitted[0].reason' <<<"$output")" == *"REQ-9002"* ]]
  [[ "$(jq -r '.not_admitted[0].reason' <<<"$output")" == *"REQ-123456789012345678"* ]]
}

@test "AB985: a naming in a test outside the declared surface names nothing" {
  a_project_with_requirement_mapped_verification
  mkdir -p "$WS/spec"
  ann 9002 >"$WS/spec/sample-9002.bats"
  manifest_with 9001 9002
  a_change_commits "the test is outside the surface"

  scope_verdict
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by unnamed-id
}

@test "AB985: a manifest the change creates is not admitted" {
  a_project_with_requirement_mapped_verification
  git -C "$WS" rm -q .claude/requirements.json
  on_the_base "no manifest yet"
  ann 9002 >"$WS/tests/sample-9002.bats"
  manifest_with 9001 9002
  a_change_commits "create the manifest"

  scope_verdict
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by not-modified
}

@test "AB985: a manifest the change turns into a link is not admitted" {
  a_project_with_requirement_mapped_verification
  ann 9002 >"$WS/tests/sample-9002.bats"
  printf '{"component":"fixture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"}]}' \
    >"$WS/tests/target.json"
  rm "$WS/.claude/requirements.json"
  ln -s ../tests/target.json "$WS/.claude/requirements.json"
  a_change_commits "the manifest becomes a link to an additive manifest"

  scope_verdict
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by not-modified
}

@test "AB985: a manifest that is not one JSON object stops as excess, never as clean" {
  a_project_with_requirement_mapped_verification
  ann 9002 >"$WS/tests/sample-9002.bats"
  printf 'not json' >"$WS/.claude/requirements.json"
  a_change_commits "garbage"
  scope_verdict
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by not-one-object

  printf '{"component":"fixture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"}]}{"requirements":[{"id":"REQ-9002"}]}' \
    >"$WS/.claude/requirements.json"
  a_change_commits "two values"
  scope_verdict
  [ "$status" -eq 3 ]
  refused_by not-one-object
}

@test "AB985: admitting the manifest hides no other excess" {
  a_project_with_requirement_mapped_verification
  ann 9002 >"$WS/tests/sample-9002.bats"
  manifest_with 9001 9002
  printf 'sneaky\n' >"$WS/README.md"
  a_change_commits "an admitted manifest beside an out-of-scope file"

  scope_verdict
  [ "$status" -eq 3 ]
  [ "$(jq -c '.excess' <<<"$output")" = '["README.md"]' ]
  [ "$(jq -c '.admitted[0].added_ids' <<<"$output")" = '["REQ-9002"]' ]
}

@test "AB985: the annotation grammar and excluded extensions are the adoption check's, byte for byte" {
  local a s
  a="$(sed -n 's/^_ADOPT_ANNOTATION=//p' "$ADOPT")"
  s="$(sed -n 's/^_SCOPE_ANNOTATION=//p' "$SCOPE")"
  [ -n "$a" ]
  [ "$a" = "$s" ]
  a="$(sed -n 's/^_ADOPT_EXCLUDED_EXTS=//p' "$ADOPT")"
  s="$(sed -n 's/^_SCOPE_EXCLUDED_EXTS=//p' "$SCOPE")"
  [ -n "$a" ]
  [ "$a" = "$s" ]
}

# --- AB#985 binding pass: drift, id forms, odd manifests, failure paths --------

@test "AB985: the test-file name list is the adoption check's, pattern for pattern" {
  local a s
  a="$(sed -n "/^[[:space:]]*\\\\( -name '\\*.bats'/,/-name '\\*Spec\\.\\*' \\\\)/p" "$ADOPT" \
        | grep -oE "\-name '[^']+'" | sed "s/^-name '//; s/'\$//" | sort)"
  s="$(sed -n '/^_scope_is_test_file()/,/^}/p' "$SCOPE" \
        | grep -E '^[[:space:]]*\*\.bats\|' | tr '|' '\n' | sed 's/^[[:space:]]*//; s/)[[:space:]]*;;.*$//; s/)[[:space:]]*$//' \
        | grep -v '^$' | sort)"
  [ -n "$a" ]
  [ "$(wc -l <<<"$a")" -eq 9 ]
  [ "$a" = "$s" ]
}

@test "AB985: ids of unusual but valid shape are admitted - a zero id, leading zeros, 18 digits" {
  a_project_with_requirement_mapped_verification
  ann 0 >"$WS/tests/zero.bats"
  ann 0007 >"$WS/tests/zeros.bats"
  ann 123456789012345678 >"$WS/tests/max.bats"
  manifest_with 9001 0 0007 123456789012345678
  a_change_commits "odd id shapes"

  scope_verdict
  [ "$status" -eq 0 ]
  [ "$(jq -c '.admitted[0].added_ids' <<<"$output")" = '["REQ-0","REQ-0007","REQ-123456789012345678"]' ]
}

@test "AB985: an added id that is over-long or not ASCII digits is an entry-shape stop" {
  a_project_with_requirement_mapped_verification
  ann 9002 >"$WS/tests/sample-9002.bats"
  manifest_with 9001 1234567890123456789
  a_change_commits "19 digits"
  scope_verdict
  [ "$status" -eq 3 ]
  refused_by entry-shape

  printf '{"component":"fixture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-\xd9\xa9\xd9\xa0\xd9\xa0\xd9\xa2"}]}' \
    >"$WS/.claude/requirements.json"
  a_change_commits "arabic-indic digits"
  scope_verdict
  [ "$status" -eq 3 ]
  refused_by entry-shape

  printf '{"component":"fixture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"},{"id":"req-9002"}]}' \
    >"$WS/.claude/requirements.json"
  a_change_commits "lowercase prefix"
  scope_verdict
  [ "$status" -eq 3 ]
  refused_by entry-shape
}

@test "AB985: a byte-order mark is read as jq reads it, as the adoption check does; trailing data is never admitted" {
  a_project_with_requirement_mapped_verification
  ann 9002 >"$WS/tests/sample-9002.bats"
  printf '\xef\xbb\xbf{"component":"fixture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"}]}' \
    >"$WS/.claude/requirements.json"
  a_change_commits "bom"
  scope_verdict
  [ "$status" -eq 0 ]
  [ "$(jq -c '.admitted[0].added_ids' <<<"$output")" = '["REQ-9002"]' ]
  run --separate-stderr operator_checks_adoption
  [ "$status" -eq 0 ]

  printf '{"component":"fixture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"}]} trailing' \
    >"$WS/.claude/requirements.json"
  a_change_commits "trailing data"
  scope_verdict
  [ "$status" -eq 3 ]
  refused_by not-one-object
}

@test "AB985: a requirements field that is not an array is not admitted" {
  a_project_with_requirement_mapped_verification
  printf '{"component":"fixture","test_roots":["tests"],"requirements":{"id":"REQ-9002"}}' \
    >"$WS/.claude/requirements.json"
  a_change_commits "requirements becomes an object"
  scope_verdict
  [ "$status" -eq 3 ]
  refused_by no-requirements-array
}

@test "AB985: a file-mode change to the manifest is not admitted, even with a named added id" {
  a_project_with_requirement_mapped_verification
  ann 9002 >"$WS/tests/sample-9002.bats"
  manifest_with 9001 9002
  chmod +x "$WS/.claude/requirements.json"
  a_change_commits "add and make executable"

  scope_verdict
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by not-modified
}

@test "AB985: a manifest that is deleted, or renamed away, is not admitted" {
  a_project_with_requirement_mapped_verification
  ann 9002 >"$WS/tests/sample-9002.bats"
  manifest_with 9001 9002
  git -C "$WS" mv -f .claude/requirements.json tests/requirements-moved.json
  a_change_commits "rename the manifest into the surface"

  scope_verdict
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by not-modified
}

@test "AB985: a test the change deletes names nothing" {
  a_project_with_requirement_mapped_verification
  ann 9006 >"$WS/tests/old-9006.bats"
  on_the_base "a test naming an undeclared id"
  git -C "$WS" rm -q tests/old-9006.bats
  manifest_with 9001 9006
  a_change_commits "delete the only test naming the id"

  scope_verdict
  [ "$status" -eq 3 ]
  refused_by unnamed-id
}

@test "AB985: a binary file carrying the annotation names nothing" {
  a_project_with_requirement_mapped_verification
  { printf 'x\0\n'; ann 9002; } >"$WS/tests/blob-9002.bats"
  manifest_with 9001 9002
  a_change_commits "annotation inside a binary file"

  scope_verdict
  [ "$status" -eq 3 ]
  refused_by unnamed-id
}

@test "AB985: only some of many added ids named lists the unnamed ones and truncates after ten" {
  a_project_with_requirement_mapped_verification
  local i ids=(9001)
  ann 9100 >"$WS/tests/named.bats"
  ids+=(9100)
  for i in $(seq 9200 9211); do ids+=("$i"); done
  manifest_with "${ids[@]}"
  a_change_commits "one named, twelve not"

  scope_verdict
  [ "$status" -eq 3 ]
  refused_by unnamed-id
  [[ "$(jq -r '.not_admitted[0].reason' <<<"$output")" == *"(and 2 more)"* ]]
  [[ "$(jq -r '.not_admitted[0].reason' <<<"$output")" != *"REQ-9100"* ]]
}

@test "AB985: a large manifest is compared and admitted" {
  a_project_with_requirement_mapped_verification
  local i ids=()
  for i in $(seq 100000 102999); do ids+=("$i"); done
  manifest_with "${ids[@]}"
  for i in 100000 102999; do ann "$i" >"$WS/tests/old-$i.bats"; done
  on_the_base "a large manifest"
  ann 7777 >"$WS/tests/sample-7777.bats"
  manifest_with "${ids[@]}" 7777
  a_change_commits "add one to three thousand"

  scope_verdict
  [ "$status" -eq 0 ]
  [ "$(jq -c '.admitted[0].added_ids' <<<"$output")" = '["REQ-7777"]' ]
}

@test "AB985: a manifest inside the declared surface needs no admission and records none" {
  a_project_with_requirement_mapped_verification
  manifest_with 9002
  a_change_commits "rewrite a manifest the surface declares"

  run --separate-stderr bash "$SCOPE" --worktree "$WS" --base main --item "AB#985" \
    --glob 'tests/**' --glob '.claude/requirements.json'
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.admitted, .not_admitted]' <<<"$output")" = '[[],[]]' ]
}

@test "AB985: a manifest the change cannot be read back for stops as cannot-compare (65), not admitted" {
  a_project_with_requirement_mapped_verification
  ann 9002 >"$WS/tests/sample-9002.bats"
  manifest_with 9001 9002
  a_change_commits "add a named id"
  local oid obj
  oid="$(git -C "$WS" rev-parse HEAD:.claude/requirements.json)"
  obj="$WS/.git/objects/${oid:0:2}/${oid:2}"
  [ -f "$obj" ]
  rm -f "$obj"

  scope_verdict
  [ "$status" -eq 65 ]
}

@test "AB985: a manifest another in-flight track declares is not admitted, and that track is told to stop" {
  a_project_with_requirement_mapped_verification
  ann 9002 >"$WS/tests/sample-9002.bats"
  manifest_with 9001 9002
  a_change_commits "add a named id"
  cat >"$BATS_TEST_TMPDIR/map.json" <<'JSON'
{"items":[
 {"id":"AB#985","track":"A","origin":"declared","surface":["tests/**"]},
 {"id":"AB#999","track":"B","origin":"declared","surface":[".claude/**"]}]}
JSON
  run --separate-stderr bash "$SCOPE" --worktree "$WS" --base main --item "AB#985" \
    --conflict-map "$BATS_TEST_TMPDIR/map.json"
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by another-track-declares-it
  [ "$(jq -c '.intersects' <<<"$output")" = '[{"item":"AB#999","track":"B","paths":[".claude/requirements.json"]}]' ]
  [ "$(jq -c '.admitted' <<<"$output")" = '[]' ]
  [[ "$stderr" == *"STOP THAT TRACK TOO: B (AB#999)"* ]]
}

@test "AB985: with a conflict map, a manifest no other track declares is admitted and reaches no track" {
  a_project_with_requirement_mapped_verification
  ann 9002 >"$WS/tests/sample-9002.bats"
  manifest_with 9001 9002
  a_change_commits "add a named id"
  cat >"$BATS_TEST_TMPDIR/map.json" <<'JSON'
{"items":[
 {"id":"AB#985","track":"A","origin":"declared","surface":["tests/**"]},
 {"id":"AB#999","track":"B","origin":"declared","surface":["docs/**"]}]}
JSON
  run --separate-stderr bash "$SCOPE" --worktree "$WS" --base main --item "AB#985" \
    --conflict-map "$BATS_TEST_TMPDIR/map.json"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.intersects' <<<"$output")" = '[]' ]
  [ "$(jq -c '.admitted[0].added_ids' <<<"$output")" = '["REQ-9002"]' ]
}

# --- AB#985 fix round 2: one reading, exact literals, test roots, bounds -------

# A manifest of the given text on the base branch, then the change's test for
# 9002 beside a head manifest of the second text. printf formats, so a \0 or
# \x.. in either arrives as that byte.
base_and_head_manifests() {  # <base-printf-format> <head-printf-format>
  a_project_with_requirement_mapped_verification
  # shellcheck disable=SC2059
  printf "$1" >"$WS/.claude/requirements.json"
  if [ -n "$(git -C "$WS" status --porcelain)" ]; then on_the_base "the base manifest"; fi
  ann 9002 >"$WS/tests/sample-9002.bats"
  # shellcheck disable=SC2059
  printf "$2" >"$WS/.claude/requirements.json"
  a_change_commits "add a named id"
}

@test "AB985: a NUL byte in the manifest is refused before any parser reads it" {
  base_and_head_manifests \
    '{"component":"fixture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"}]}' \
    '{"component":"fixture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"}]}\0{"test_roots":["."]}'

  scope_verdict
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by unsafe-bytes
}

@test "AB985: a NUL that hides a later key from one jq reader is refused, not compared" {
  # jq 1.6 reads its main input in 4095-byte pieces and drops the rest of a
  # newline-free piece after a NUL, while --slurpfile reads every byte. Laid
  # out so the piece ends just before the requirements key, the main-input
  # reading has no test_roots and the whole-file reading has them unchanged.
  local pre='{"component":"fixture","n":1' mid=',"test_roots":["tests"],"pad":"' pad
  pad="$(head -c $((4094 - ${#pre} - 1 - ${#mid})) /dev/zero | tr '\0' x)"
  base_and_head_manifests \
    "${pre}${mid}${pad}\",\"requirements\":[{\"id\":\"REQ-9001\"}]}" \
    "${pre}\\0${mid}${pad}\",\"requirements\":[{\"id\":\"REQ-9001\"},{\"id\":\"REQ-9002\"}]}"

  # Where the jq on PATH reads its main input that way (jq 1.6, Apple's jq
  # 1.7.1; not upstream 1.7.1), the two readers really do disagree: the
  # adoption check sees no test_roots. The probe is the adoption check's own
  # main-input reading of this manifest; on any other jq the precondition does
  # not hold and is not asserted, but the refusal below always is.
  if [ "$(jq -c 'has("test_roots")' "$WS/.claude/requirements.json" 2>/dev/null)" = "false" ]; then
    run --separate-stderr operator_checks_adoption
    [ "$(jq -r '.test_roots_declared' <<<"$output")" = "false" ]
  fi

  scope_verdict
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by unsafe-bytes
}

@test "AB985: a control byte or invalid UTF-8 in the manifest is refused before any parser reads it" {
  base_and_head_manifests \
    '{"component":"fixture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"}]}' \
    '{"component":"fixture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"}]}\x1b'
  scope_verdict
  [ "$status" -eq 3 ]
  refused_by unsafe-bytes

  printf '{"component":"fix\xfeture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"}]}' \
    >"$WS/.claude/requirements.json"
  a_change_commits "invalid UTF-8"
  scope_verdict
  [ "$status" -eq 3 ]
  refused_by unsafe-bytes
}

@test "AB985: a changed digit jq cannot tell apart is not admitted - numbers must be spelt exactly as jq reads them" {
  base_and_head_manifests \
    '{"component":"fixture","schema":100000000000000000001,"test_roots":["tests"],"requirements":[{"id":"REQ-9001"}]}' \
    '{"component":"fixture","schema":100000000000000000002,"test_roots":["tests"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"}]}'
  scope_verdict
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by inexact-literal

  printf '{"component":"fixture","schema":1.0,"test_roots":["tests"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"}]}' \
    >"$WS/.claude/requirements.json"
  a_change_commits "1 becomes 1.0"
  scope_verdict
  [ "$status" -eq 3 ]
  refused_by inexact-literal
}

@test "AB985: a number spelt as jq reads it is admitted when unchanged" {
  base_and_head_manifests \
    '{"component":"fixture","schema":3,"weight":0.5,"on":true,"x":null,"test_roots":["tests"],"requirements":[{"id":"REQ-9001"}]}' \
    '{"component":"fixture","schema":3,"weight":0.5,"on":true,"x":null,"test_roots":["tests"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"}]}'
  scope_verdict
  [ "$status" -eq 0 ]
  [ "$(jq -c '.admitted[0].added_ids' <<<"$output")" = '["REQ-9002"]' ]
}

@test "AB985: a surrogate escape jq reads as U+FFFD is not admitted" {
  base_and_head_manifests \
    '{"component":"\\udc00","test_roots":["tests"],"requirements":[{"id":"REQ-9001"}]}' \
    '{"component":"\\udc01","test_roots":["tests"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"}]}'
  scope_verdict
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by inexact-literal
}

@test "AB985: a naming test inside the surface but outside the test roots names nothing" {
  a_project_with_requirement_mapped_verification
  mkdir -p "$WS/scripts"
  ann 9002 >"$WS/scripts/helper_test.sh"
  manifest_with 9001 9002
  a_change_commits "the only naming test is outside test_roots"

  run --separate-stderr bash "$SCOPE" --worktree "$WS" --base main --item "AB#985" \
    --glob 'tests/**' --glob 'scripts/**'
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by unnamed-id
}

@test "AB985: without test_roots the adoption check's default roots apply" {
  a_project_with_requirement_mapped_verification
  printf '{"component":"fixture","requirements":[{"id":"REQ-9001"}]}' >"$WS/.claude/requirements.json"
  on_the_base "no test_roots"
  mkdir -p "$WS/checks" "$WS/spec"
  ann 9002 >"$WS/checks/sample-9002.bats"
  printf '{"component":"fixture","requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"}]}' >"$WS/.claude/requirements.json"
  a_change_commits "named only outside every default root"
  run --separate-stderr bash "$SCOPE" --worktree "$WS" --base main --item "AB#985" \
    --glob 'tests/**' --glob 'checks/**' --glob 'spec/**'
  [ "$status" -eq 3 ]
  refused_by unnamed-id

  ann 9002 >"$WS/spec/sample-9002.bats"
  a_change_commits "named under a default root too"
  run --separate-stderr bash "$SCOPE" --worktree "$WS" --base main --item "AB#985" \
    --glob 'tests/**' --glob 'checks/**' --glob 'spec/**'
  [ "$status" -eq 0 ]
  [ "$(jq -c '.admitted[0].added_ids' <<<"$output")" = '["REQ-9002"]' ]
}

@test "AB985: a test root is normalised as the adoption check resolves it" {
  base_and_head_manifests \
    '{"component":"fixture","test_roots":["./tests/"],"requirements":[{"id":"REQ-9001"}]}' \
    '{"component":"fixture","test_roots":["./tests/"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"}]}'
  scope_verdict
  [ "$status" -eq 0 ]
  [ "$(jq -c '.admitted[0].added_ids' <<<"$output")" = '["REQ-9002"]' ]
}

@test "AB985: test roots the adoption check refuses are not guessed at" {
  base_and_head_manifests \
    '{"component":"fixture","test_roots":["tests","tests/unit"],"requirements":[{"id":"REQ-9001"}]}' \
    '{"component":"fixture","test_roots":["tests","tests/unit"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"}]}'
  scope_verdict
  [ "$status" -eq 3 ]
  refused_by test-roots-unusable
}

@test "AB985: the default test roots and the root limit are the adoption check's" {
  local a s
  a="$(sed -n "/^_ADOPT_DEFAULT_ROOTS='/,/'\$/p" "$ADOPT" | sed '1s/^_ADOPT_DEFAULT_ROOTS=//')"
  s="$(sed -n "/^_SCOPE_DEFAULT_ROOTS='/,/'\$/p" "$SCOPE" | sed '1s/^_SCOPE_DEFAULT_ROOTS=//')"
  [ -n "$a" ]
  [ "$a" = "$s" ]
  a="$(sed -n 's/^_ADOPT_MAX_ROOTS=//p' "$ADOPT")"
  s="$(sed -n 's/^_SCOPE_MAX_ROOTS=//p' "$SCOPE")"
  [ -n "$a" ]
  [ "$a" = "$s" ]
}

@test "AB985: a manifest over the size cap is not admitted, and is never parsed" {
  local pad
  pad="$(head -c 1100000 /dev/zero | tr '\0' x)"
  base_and_head_manifests \
    "{\"component\":\"${pad}\",\"test_roots\":[\"tests\"],\"requirements\":[{\"id\":\"REQ-9001\"}]}" \
    "{\"component\":\"${pad}\",\"test_roots\":[\"tests\"],\"requirements\":[{\"id\":\"REQ-9001\"},{\"id\":\"REQ-9002\"}]}"
  scope_verdict
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by too-large
}

@test "AB985: up to the cap of added ids is admitted; one more is not" {
  a_project_with_requirement_mapped_verification
  local i ids=(9001)
  for i in $(seq 10001 10100); do ids+=("$i"); done
  for i in "${ids[@]:1}"; do ann "$i"; done >"$WS/tests/many.bats"
  manifest_with "${ids[@]}"
  a_change_commits "one hundred named ids"
  scope_verdict
  [ "$status" -eq 0 ]
  [ "$(jq '.admitted[0].added_ids | length' <<<"$output")" -eq 100 ]

  ann 10101 >>"$WS/tests/many.bats"
  manifest_with "${ids[@]}" 10101
  a_change_commits "one hundred and one"
  scope_verdict
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by too-many-ids
}

@test "AB985: a file named like the revision range does not stop the diff" {
  a_project_with_requirement_mapped_verification
  ann 9002 >"$WS/tests/sample-9002.bats"
  manifest_with 9001 9002
  a_change_commits "add a named id"
  : >"$WS/main...HEAD"

  scope_verdict
  [ "$status" -eq 0 ]
  [ "$(jq -c '.admitted[0].added_ids' <<<"$output")" = '["REQ-9002"]' ]
}

# --- AB#985 fix round 3: the strict parse first, then depth and path weight ----

@test "AB985: text only jq's stream reader accepts is not admitted - a chained key, a container where a key belongs" {
  # `"x":"component":...` - the stream reader drops "x" and reads exactly the
  # base document; jq's normal parser, and so the adoption check, refuse it.
  base_and_head_manifests \
    '{"component":"fixture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"}]}' \
    '{"x":"component":"fixture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"}]}'
  run --separate-stderr operator_checks_adoption
  [ "$status" -eq 3 ]

  scope_verdict
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by not-one-object

  local head
  for head in \
    '{"component":"fixture","test_roots":["tests"],"requirements":[{"id":"x":"REQ-9001"},{"id":"REQ-9002"}]}' \
    '{"component":"fixture",{},"test_roots":["tests"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"}]}' \
    '{"component":"fixture","test_roots":["tests"],{"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"}]}}' \
    '{"component":"fixture",[],"test_roots":["tests"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"}]}'; do
    printf '%s' "$head" >"$WS/.claude/requirements.json"
    a_change_commits "a stream-only form"
    scope_verdict
    [ "$status" -eq 3 ]
    manifest_is_excess
    refused_by not-one-object
  done
}

nested() {  # <levels> <innermost> — that many arrays around the innermost text
  local open close
  open="$(head -c "$1" /dev/zero | tr '\0' '[')"
  close="$(head -c "$1" /dev/zero | tr '\0' ']')"
  printf '%s%s%s' "$open" "$2" "$close"
}

@test "AB985: a value nested deeper than the depth bound is not admitted; one at the bound is" {
  # "meta" is one step and each array one more: 15 arrays put the 0 sixteen
  # keys or indices deep, the bound; 16 arrays put it one past.
  local at past
  at="$(nested 15 0)"
  past="$(nested 16 0)"
  base_and_head_manifests \
    "{\"component\":\"fixture\",\"meta\":${at},\"test_roots\":[\"tests\"],\"requirements\":[{\"id\":\"REQ-9001\"}]}" \
    "{\"component\":\"fixture\",\"meta\":${at},\"test_roots\":[\"tests\"],\"requirements\":[{\"id\":\"REQ-9001\"},{\"id\":\"REQ-9002\"}]}"
  scope_verdict
  [ "$status" -eq 0 ]
  [ "$(jq -c '.admitted[0].added_ids' <<<"$output")" = '["REQ-9002"]' ]

  rm -rf "$WS"
  base_and_head_manifests \
    "{\"component\":\"fixture\",\"meta\":${past},\"test_roots\":[\"tests\"],\"requirements\":[{\"id\":\"REQ-9001\"}]}" \
    "{\"component\":\"fixture\",\"meta\":${past},\"test_roots\":[\"tests\"],\"requirements\":[{\"id\":\"REQ-9001\"},{\"id\":\"REQ-9002\"}]}"
  scope_verdict
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by too-deep
}

@test "AB985: a deeply nested head is refused at once, before the stream reader runs" {
  # Twenty thousand levels is 40 KB, far inside the size cap. Read event by
  # event, every event carries its whole path, so the cost grows with the
  # square of the depth: about 15 s here, hours near the size cap. Refused on
  # the strict parse, the whole check takes about a second.
  local deep start
  deep="$(nested 20000 '')"
  base_and_head_manifests \
    '{"component":"fixture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"}]}' \
    "{\"component\":\"fixture\",\"meta\":${deep},\"test_roots\":[\"tests\"],\"requirements\":[{\"id\":\"REQ-9001\"},{\"id\":\"REQ-9002\"}]}"
  start=$SECONDS
  scope_verdict
  [ "$((SECONDS - start))" -lt 10 ]
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by too-deep
}

@test "AB985: one long key over many values is refused by its path weight, before the stream reader runs" {
  # Each value's path repeats the key: 2100 values under a 2000-byte key are
  # about 4.2 MB of paths from 6 KB of text, past the 4 MiB weight bound.
  local key vals start
  key="$(head -c 2000 /dev/zero | tr '\0' k)"
  vals="$(printf '0,%.0s' $(seq 2099))0"
  base_and_head_manifests \
    "{\"component\":\"fixture\",\"meta\":{\"${key}\":[${vals}]},\"test_roots\":[\"tests\"],\"requirements\":[{\"id\":\"REQ-9001\"}]}" \
    "{\"component\":\"fixture\",\"meta\":{\"${key}\":[${vals}]},\"test_roots\":[\"tests\"],\"requirements\":[{\"id\":\"REQ-9001\"},{\"id\":\"REQ-9002\"}]}"
  scope_verdict
  [ "$status" -eq 3 ]
  manifest_is_excess
  refused_by too-large

  # The same shape at scale: a 300 KB key over 100 000 values is 30 GB of
  # paths from 500 KB of text, refused before any of them is built.
  key="$(head -c 300000 /dev/zero | tr '\0' k)"
  vals="$(head -c 100000 /dev/zero | tr '\0' 0 | sed 's/0/0,/g')0"
  printf '{"component":"fixture","meta":{"%s":[%s]},"test_roots":["tests"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"}]}' \
    "$key" "$vals" >"$WS/.claude/requirements.json"
  a_change_commits "a long key over many values, head only"
  start=$SECONDS
  scope_verdict
  [ "$((SECONDS - start))" -lt 10 ]
  [ "$status" -eq 3 ]
  refused_by too-large
}
