#!/usr/bin/env bats
#
# @verifies REQ-378
# REQ-378 — "Zero Trust deny-by-default (Story 404, Epic 376)"
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
#
# Under test: home/settings.base.json — since AB#498's source/runtime split
# this is the file install.sh actually renders into every machine's
# ~/.claude/settings.json (merged with the machine overlay). It is the
# INSTALLED source of truth for REQ-378's deny-by-default acceptance, and is
# used for every structural assertion below.
#
# settings.example.json is a separate, no-longer-installed reference
# template (install.sh has not consumed it since the AB#498 split; see
# the former install guide's now-stale "creates settings.json from
# settings.example.json" claim). It is used below ONLY for the
# skipDangerousModePermissionPrompt assertion, as the spec-compliant
# reference.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
SETTINGS="${REPO_ROOT}/home/settings.base.json"
TEMPLATE="${REPO_ROOT}/settings.example.json"

@test "REQ-378: home/settings.base.json is valid JSON" {
  jq empty "$SETTINGS"
}

@test "REQ-378: settings.example.json (reference template, NOT the installed source) does NOT contain skipDangerousModePermissionPrompt" {
  jq -e 'has("skipDangerousModePermissionPrompt") | not' "$TEMPLATE"
}

# AB#520 security re-review found home/settings.base.json — the file actually
# installed to every machine since AB#498's source/runtime split — set
# skipDangerousModePermissionPrompt=true, skipping the dangerous-mode
# permission prompt on every machine that runs install.sh. This contradicted
# the install guidance ("No bypass allowed — skipDangerousModePermissionPrompt
# is removed; every dangerous operation prompts") and REQ-378's deny-by-default
# acceptance criteria. This assertion is written COMPLIANT (no skip/waiver):
# AB#532 (devops-engineer, in flight) removes the key from
# home/settings.base.json and lands before this PR merges. Until that lands
# and this branch is rebased onto main, this specific test is expected to be
# RED locally — see the completion report for the rebase-timing note. Do not
# weaken this back to an inverted "documents the gap" assertion; the fix is a
# one-line diff already in progress, not a standing waiver.
@test "REQ-378: home/settings.base.json does NOT contain skipDangerousModePermissionPrompt (AB-520; landed by AB-532)" {
  jq -e 'has("skipDangerousModePermissionPrompt") | not' "$SETTINGS"
}

@test "REQ-378: permissions.deny is a non-empty array" {
  jq -e '.permissions.deny | length > 0' "$SETTINGS"
}

@test "REQ-378: deny list includes Bash(sudo:*)" {
  deny_list=$(jq -r '.permissions.deny[]' "$SETTINGS")
  grep -qE '^Bash\(sudo:\*\)$' <<<"$deny_list"
}

@test "REQ-378: deny list includes secrets.env credential-file denies" {
  deny_list=$(jq -r '.permissions.deny[]' "$SETTINGS")
  grep -qE 'secrets\.env' <<<"$deny_list"
}

@test "REQ-378: deny list includes home credential-store denies (.ssh)" {
  deny_list=$(jq -r '.permissions.deny[]' "$SETTINGS")
  grep -qE '\.ssh' <<<"$deny_list"
}

@test "REQ-378: deny list includes home credential-store denies (.aws)" {
  deny_list=$(jq -r '.permissions.deny[]' "$SETTINGS")
  grep -qE '\.aws' <<<"$deny_list"
}

@test "REQ-378: deny list includes home credential-store denies (.claude.json)" {
  deny_list=$(jq -r '.permissions.deny[]' "$SETTINGS")
  grep -qE '\.claude\.json' <<<"$deny_list"
}

# AB#1110: the file-tool wildcards (Read(*)/Write(*)/Edit(*)/MultiEdit(*)) are
# gone. Bash(*) stays, so Bash autonomy is pinned here. File edits are
# pre-approved by one cwd-anchored rule, Edit(./**): Claude Code matches Write,
# NotebookEdit and legacy MultiEdit against Edit(path) rules, and a `./path`
# pattern is relative to the current directory (docs: permissions § How path
# patterns match). Reads need no rule inside the working directories.
@test "REQ-378: allow list keeps Bash(*) and pre-approves file edits only under the working directory (autonomy preserved)" {
  allow_list=$(jq -r '.permissions.allow[]' "$SETTINGS")
  grep -qxF 'Bash(*)' <<<"$allow_list"
  grep -qxF 'Edit(./**)' <<<"$allow_list"
  for rule in 'Read(*)' 'Write(*)' 'Edit(*)' 'MultiEdit(*)'; do
    # `! grep` would not fail the test (errexit ignores a negated command).
    if grep -qxF "$rule" <<<"$allow_list"; then
      echo "wildcard file-tool allow still present: $rule" >&2
      return 1
    fi
  done
  # Exactly these two allow rules: a new allow entry is a widening, not a refactor.
  [ "$(jq '.permissions.allow | length' "$SETTINGS")" -eq 2 ]
}

# --- Spec pass (AB#1110): the allow list must not blanket-grant file tools ---

# @verifies REQ-378
@test "REQ-378: Default-deny permissions - allow list has no blanket Read/Write/Edit/MultiEdit grant" {
  # An action not explicitly permitted is denied by default, so the file tools
  # must not be allowed wholesale with a bare wildcard.
  run jq -r '.permissions.allow[]' "$SETTINGS"
  [ "$status" -eq 0 ]
  for tool in Read Write Edit MultiEdit; do
    if grep -qxF "${tool}(*)" <<<"$output"; then
      echo "blanket allow still present: ${tool}(*)" >&2
      return 1
    fi
  done
}

# @verifies REQ-378
@test "REQ-378: Least agency per agent - no file-tool allow entry is unscoped" {
  # Any remaining Read/Write/Edit/MultiEdit allow must be scoped, not a bare
  # tool name or a match-everything pattern.
  run jq -r '.permissions.allow[]' "$SETTINGS"
  [ "$status" -eq 0 ]
  bad=$(grep -E '^(Read|Write|Edit|MultiEdit)(\((\*|\*\*|//\*\*|/\*\*)?\))?$' <<<"$output" || true)
  if [ -n "$bad" ]; then
    echo "unscoped file-tool allow entries: $bad" >&2
    return 1
  fi
}
