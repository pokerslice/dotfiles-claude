#!/usr/bin/env bats
# The SessionStart advisories (home/hooks/session-context.sh).
#
# Fixture-level coverage of the Phase 3 governance hooks. session-context is a
# SessionStart ADVISORY, not a gate: it allows and denies nothing, prints
# advisory notes, and always exits 0 -- on malformed input too. Each case runs
# it against a fixture (a repository, or a directory outside one) and checks
# the notes it prints and that it exits 0; some also check it changed nothing.
#
# No @verifies tag: no requirement text in this tree describes these
# advisories (REQ-490, the one the hook's name appears beside, is the /retro
# requirement), and the REQ-478..711 tags the unsplit gate-hooks.bats carried at
# file level were never about them.
#
# One of the files tests/harness/gate-hooks.bats was split into by requirement
# (AB#793), so the bar's --jobs pool can run them in parallel. The shared
# setup/teardown, fixtures and hook drivers live in gate-hooks-helpers.bash.
#
# The requirement-tagged suites under tests/requirements/ are authored
# separately; these are the mechanism's own fixtures.

load gate-hooks-helpers

# --- SessionStart advisories ------------------------------------------------

@test "session-context exits 0 and stays silent outside a git repository" {
  run session "$WORK"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "session-context nudges about the default branch and a dirty tree, and changes nothing" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk
  printf 'scratch\n' >"$R/untracked.txt"

  before_head="$(git -C "$R" rev-parse HEAD)"
  before_status="$(git -C "$R" status --porcelain)"

  run session "$R"
  [ "$status" -eq 0 ]
  grep -qF "default branch" <<<"$output"
  grep -qF "dirty" <<<"$output"

  [ "$(git -C "$R" rev-parse HEAD)" = "$before_head" ]
  [ "$(git -C "$R" status --porcelain)" = "$before_status" ]
}

# @falsifies hook:session-context
@test "session-context nudges when a gated project has no work-item marker, and when the marker is stale" {
  R="$WORK/gated"
  mkproject "$R"
  git -C "$R" switch -q -c feat/current

  run session "$R"
  [ "$status" -eq 0 ]
  grep -qF "wi-context.json" <<<"$output"

  mkmarker "$R" feat/somewhere-else
  run session "$R"
  [ "$status" -eq 0 ]
  grep -qF "stale marker" <<<"$output"

  mkmarker "$R" feat/current
  run session "$R"
  [ "$status" -eq 0 ]
  grep -qF "work-item context: AB#500" <<<"$output"
}

@test "session-context reports being behind the upstream it already knows about, without fetching" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk
  git -C "$R" branch --set-upstream-to=origin/trunk trunk >/dev/null 2>&1

  # advance origin from a second clone, then fetch ONCE here, in the fixture
  C="$WORK/second"
  git clone -q "$R.origin.git" "$C"
  git -C "$C" config user.email tester@example.com
  git -C "$C" config user.name Tester
  git -C "$C" config commit.gpgsign false
  git -C "$C" commit -q --allow-empty -m "later work"
  git -C "$C" push -q origin trunk
  git -C "$R" fetch -q origin

  run session "$R"
  [ "$status" -eq 0 ]
  grep -qF "behind" <<<"$output"

  # and the hook itself must not have moved the checkout forward
  [ "$(git -C "$R" rev-list --count 'HEAD..origin/trunk')" -eq 1 ]
}

@test "session-context survives malformed stdin and a marker that is not JSON" {
  R="$WORK/gated"
  mkproject "$R"
  printf 'definitely not json\n' >"$R/.claude/wi-context.json"

  run bash -c "printf 'not json at all' | (cd '$R' && '$HOOKS/session-context.sh')"
  [ "$status" -eq 0 ]
  grep -qF "wi-context.json" <<<"$output"
}

@test "session-context announces an active override FIRST and stops asserting enforcement" {
  R="$WORK/gated"
  mkproject "$R"
  git -C "$R" switch -q -c feat/current

  run bash -c "printf '{\"cwd\":\"$R\"}' | CLAUDE_GATE_OVERRIDE=1 '$HOOKS/session-context.sh'"
  [ "$status" -eq 0 ]
  grep -qF "CLAUDE_GATE_OVERRIDE=1 is set" <<<"$output"
  grep -qF "BYPASSED" <<<"$output"
  grep -qF "gate-log.jsonl" <<<"$output"
  # the override banner is the first note, not a footnote
  first="$(grep -m1 '^- ' <<<"$output")"
  grep -qF "CLAUDE_GATE_OVERRIDE=1" <<<"$first"
  # and nothing claims the gate is still enforcing
  run grep -cF "will be denied" <<<"$output"
  [ "$status" -ne 0 ]
}

@test "session-context on the default branch does not claim commits are refused while overridden" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk

  run session "$R"
  grep -qF "refused by guard-default-branch.sh" <<<"$output"

  run bash -c "printf '{\"cwd\":\"$R\"}' | CLAUDE_GATE_OVERRIDE=1 '$HOOKS/session-context.sh'"
  [ "$status" -eq 0 ]
  run grep -cF "refused by guard-default-branch.sh" <<<"$output"
  [ "$status" -ne 0 ]
}
