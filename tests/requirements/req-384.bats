#!/usr/bin/env bats
#
# @verifies REQ-384
# REQ-384 — "Zero Trust R8 — config & memory integrity"
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: docs/usage/integrity.md (config integrity: version control + PR/CI + managed settings; memory integrity: background-context-not-instructions + untrusted + rollback)

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
INTEGRITY_DOC="${REPO_ROOT}/docs/usage/integrity.md"
README="${REPO_ROOT}/README.md"

@test "REQ-384: docs/usage/integrity.md exists" {
  [ -f "$INTEGRITY_DOC" ]
}

@test "REQ-384: integrity.md documents config integrity via version control" {
  content=$(cat "$INTEGRITY_DOC")
  grep -qE "(version.control|Version control)" <<<"$content"
  grep -qE "git" <<<"$content"
}

@test "REQ-384: integrity.md documents config integrity via PR review" {
  content=$(cat "$INTEGRITY_DOC")
  grep -qE "(pull request|PR.*review)" <<<"$content"
}

@test "REQ-384: integrity.md documents config integrity via CI quality gate" {
  content=$(cat "$INTEGRITY_DOC")
  grep -qE "(CI.*gate|quality gate)" <<<"$content"
}

@test "REQ-384: integrity.md documents managed settings are non-overridable" {
  content=$(cat "$INTEGRITY_DOC")
  grep -qE "managed settings" <<<"$content"
  grep -qE "non-overridable" <<<"$content"
}

@test "REQ-384: integrity.md documents cryptographic signing as Enterprise upgrade" {
  content=$(cat "$INTEGRITY_DOC")
  grep -qE "(Cryptographic signing|cryptographic.*sign)" <<<"$content"
  grep -qE "(Enterprise|noted as.*Enterprise)" <<<"$content"
}

@test "REQ-384: integrity.md documents memory is background context, not instructions" {
  content=$(cat "$INTEGRITY_DOC")
  grep -qE "background context" <<<"$content"
  grep -qE "not.*instructions" <<<"$content"
}

@test "REQ-384: integrity.md documents memory is untrusted per REQ-379" {
  content=$(cat "$INTEGRITY_DOC")
  grep -qE "untrusted" <<<"$content"
  grep -qE "REQ-379" <<<"$content"
}

@test "REQ-384: integrity.md documents verify recalled facts against current code" {
  content=$(cat "$INTEGRITY_DOC")
  grep -qE "verify.*fact.*current code" <<<"$content"
}

@test "REQ-384: integrity.md documents memory rollback via git" {
  content=$(cat "$INTEGRITY_DOC")
  grep -qE "rollback.*git|git.*rollback" <<<"$content"
  grep -qE "git checkout" <<<"$content"
}

@test "REQ-384: integrity.md documents memory anomaly/tamper detection as aspirational" {
  content=$(cat "$INTEGRITY_DOC")
  grep -qE "(anomaly.*detection|tamper.*detection)" <<<"$content"
  grep -qE "(aspirational|noted as aspirational)" <<<"$content"
}

@test "REQ-384: integrity.md documents guidance-grade vs enforced distinction" {
  content=$(cat "$INTEGRITY_DOC")
  grep -qE "(guidance-grade|Guidance-grade)" <<<"$content"
}

@test "REQ-384: README links to integrity.md or usage/README links to integrity.md" {
  # README may link directly or via docs/usage/README.md
  readme_content=$(cat "$README")
  usage_readme="${REPO_ROOT}/docs/usage/README.md"
  usage_content=$(cat "$usage_readme")

  # Check if either README or usage/README links to integrity.md
  if grep -qE "integrity\.md" <<<"$readme_content"; then
    return 0
  elif grep -qE "integrity\.md" <<<"$usage_content"; then
    return 0
  else
    return 1
  fi
}
