#!/usr/bin/env bats
#
# @verifies REQ-490
# REQ-490 — "Each completed drain produces a retrospective whose every systemic
#   finding proposes an enforceable mechanism rather than additional guidance;
#   it reasons over the drain's actual evidence, offers improvements as one
#   reviewable proposal (never self-applied), and honestly records nothing-to-learn."
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: home/skills/retro/SKILL.md, home/skills/drain/SKILL.md (§ 4 trigger),
#   home/skills/drain/references/change-flow.md (the work-item marker).

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
RETRO="${REPO_ROOT}/home/skills/retro/SKILL.md"
DRAIN="${REPO_ROOT}/home/skills/drain/SKILL.md"
CAPTURE="${REPO_ROOT}/home/skills/capture-learning/SKILL.md"

@test "REQ-490: the /retro skill exists with name and description frontmatter" {
  [ -f "$RETRO" ]
  grep -qE '^name:[[:space:]]*retro' "$RETRO"
  grep -qE '^description:' "$RETRO"
}

# Scenario: a retrospective concludes every drain.
@test "REQ-490: /retro is invoked as the final step of /drain" {
  grep -qiE 'final step of .*/drain|end-of-drain' "$RETRO"
  grep -qiE '/retro' "$DRAIN"
}

# Scenario Outline: the retrospective reasons over the drain's actual evidence.
@test "REQ-490: /retro reasons over the review findings raised on the changes" {
  grep -qiE 'review findings' "$RETRO"
}

@test "REQ-490: /retro reasons over recorded enforcement denials and overrides" {
  content=$(cat "$RETRO")
  grep -qiE 'denials|denial' <<<"$content"
  grep -qiE 'overrides|override' <<<"$content"
  grep -qiE 'gate.log' <<<"$content"
}

# The documented gate-log query must ACTUALLY match deny + override records against
# the real log schema {ts,event,...} (home/hooks/lib.sh hook_log_event). This
# executes the skill's own documented jq filter against a fixture, so a filter that
# keys on a non-existent field (silently matching nothing = false all-clear) fails
# loudly instead of greening on a prose grep. (AB#504 security finding.)
@test "REQ-490: the documented gate-log query matches deny/override, not context/fault" {
  local fixture filter matched
  fixture="$BATS_TEST_TMPDIR/gate-log.jsonl"
  printf '%s\n' \
    '{"ts":"t","event":"deny","hook":"gate-tracked-edit.sh","project":"p","path":"home/x","reason":"no marker"}' \
    '{"ts":"t","event":"override","hook":"guard-default-branch.sh","project":"p","path":"-","reason":"override"}' \
    '{"ts":"t","event":"context","hook":"session-context.sh","project":"p","path":"-","reason":"start"}' \
    '{"ts":"t","event":"fault","hook":"lib.sh","reason":"jq missing"}' > "$fixture"
  # pull the jq filter out of the skill's documented command — drift fails here
  filter=$(grep -oE "select\([^)]*\)" "$RETRO" | head -1)
  [ -n "$filter" ]
  matched=$(jq -c "$filter" "$fixture")
  grep -q '"event":"deny"' <<<"$matched"
  grep -q '"event":"override"' <<<"$matched"
  ! grep -q '"event":"context"' <<<"$matched"
  ! grep -q '"event":"fault"' <<<"$matched"
}

@test "REQ-490: /retro reasons over failed verifications" {
  grep -qiE 'failed verification|red CI' "$RETRO"
}

@test "REQ-490: /retro reasons over work items that did not reach delivery" {
  grep -qiE 'did not reach delivery|undelivered|ejected' "$RETRO"
}

# Scenario: a systemic finding proposes a mechanism, not guidance.
@test "REQ-490: a systemic finding must propose an enforceable mechanism" {
  content=$(cat "$RETRO" | tr '\n' ' ')
  grep -qiE 'mechanism' <<<"$content"
  grep -qiE 'gate.*verification step.*process step|verification step.*process step' <<<"$content"
  grep -qiE 'accepted risk' <<<"$content"
}

@test "REQ-490: additional guidance alone is not an acceptable remedy" {
  content=$(cat "$RETRO" | tr '\n' ' ')
  grep -qiE 'guidance[^.]*not[^.]*accept|only[^.]*guidance[^.]*reject|remedy consisting only of additional guidance is rejected' <<<"$content"
}

# Scenario: improvements arrive as a single reviewable proposal, not self-applied.
@test "REQ-490: improvements arrive as one reviewable proposal" {
  grep -qiE 'single consolidated proposal|one consolidated proposal|single consolidated (follow-up )?PR' "$RETRO"
}

@test "REQ-490: improvements are not applied without review" {
  grep -qiE 'never self-applied|not applied without review|self-applies nothing' "$RETRO"
}

# Scenario: a drain with nothing to learn says so and does not manufacture.
@test "REQ-490: nothing to learn is recorded, no improvement manufactured" {
  content=$(cat "$RETRO" | tr '\n' ' ')
  grep -qiE 'mechanisms_proposed: 0|no mechanism' <<<"$content"
  grep -qiE 'never manufacture|not manufacture' <<<"$content"
}

# Scenario: an accepted risk is recorded explicitly with its reason.
@test "REQ-490: an accepted risk is recorded with its reason" {
  content=$(cat "$RETRO" | tr '\n' ' ')
  grep -qiE 'accepted risk[^.]*reason|accepted risk with its reason' <<<"$content"
}

# The retired agents are gone; the QA rubric ships with the skill.
@test "REQ-490: the retired retrospective and qa-critique agents are gone" {
  [ ! -e "${REPO_ROOT}/docs/phase6-pending-agents/retrospective.md" ]
  [ ! -e "${REPO_ROOT}/docs/phase6-pending-agents/qa-critique.md" ]
  [ ! -e "${REPO_ROOT}/home/agents/orchestration/retrospective.md" ]
  [ ! -e "${REPO_ROOT}/home/agents/quality/qa-critique.md" ]
}

@test "REQ-490: the QA-health rubric ships with the /retro skill" {
  [ -f "${REPO_ROOT}/home/skills/retro/references/qa-health-rubric.md" ]
  grep -qiE 'Screenplay' "${REPO_ROOT}/home/skills/retro/references/qa-health-rubric.md"
}

# /capture-learning (AB#506) also satisfies REQ-490: a captured learning that could
# recur names a mechanism (or an accepted risk), never just more prose.
@test "REQ-490: /capture-learning applies the mechanism-not-prose rule" {
  [ -f "$CAPTURE" ]
  grep -qE '^name:[[:space:]]*capture-learning' "$CAPTURE"
  content=$(cat "$CAPTURE" | tr '\n' ' ')
  grep -qiE 'mechanism' <<<"$content"
  grep -qiE 'could recur' <<<"$content"
  grep -qiE 'accepted risk' <<<"$content"
}

@test "REQ-490: /capture-learning feeds could-recur learnings into /retro, not a growing doc" {
  content=$(cat "$CAPTURE" | tr '\n' ' ')
  grep -qiE '/retro' <<<"$content"
  grep -qiE "never a[^.]*note|growing (guidance )?doc" <<<"$content"
}

@test "REQ-490: the learnings-capture agent is retired" {
  [ ! -e "${REPO_ROOT}/docs/phase6-pending-agents/learnings-capture.md" ]
  [ ! -e "${REPO_ROOT}/home/agents/learnings-capture.md" ]
}

# Mechanisms landed by retros must stay landed: a rule deleted from the skill
# text should turn a test red, not decay silently (AB#730 retro, LF batch 2).
@test "REQ-490: drain §2e audits requirement traces and re-dispatches an unclassified report" {
  content=$(tr '\n' ' ' < "$DRAIN")
  grep -qiE 'annotation audit' <<<"$content"
  grep -qiE 'GENUINE.*WEAK.*FORGED' <<<"$content"
  grep -qiE 're-dispatched, not[[:space:]]+accepted' <<<"$content"
  grep -qiE 'FORGED tag is \*\*BLOCKING\*\*' <<<"$content"
}

@test "REQ-490: drain §0 step 6 builds ready-docs via get_item and STOPs on a dropped id" {
  content=$(tr '\n' ' ' < "$DRAIN")
  grep -qE 'get_item <id>' <<<"$content"
  grep -qiE 'length differs[[:space:]]+from the number of ids is a systemic STOP' <<<"$content"
}

@test "REQ-490: onboarding runs the harness adoption check and never lowers the whole rung" {
  ONBOARD="${REPO_ROOT}/home/skills/onboard-project/SKILL.md"
  content=$(tr '\n' ' ' < "$ONBOARD")
  grep -qE 'verify-requirement-adoption\.sh' <<<"$content"
  grep -qiE 'Never lower the whole rung' <<<"$content"
  grep -qE 'AZDO_COMPONENT_ID' <<<"$content"
}

# AB#783 retro (LF batch 3): review verdicts, the claim-time skill, and fix-round
# reports were each lost once; the mechanisms that keep them are pinned here.
FLOW="${REPO_ROOT}/home/skills/drain/references/change-flow.md"

@test "REQ-490: drain §2e posts one 'Independent review (round N)' comment per round — the heading /retro reads" {
  heading='Independent review (round N)'
  drain=$(tr -s '[:space:]' ' ' < "$DRAIN")
  retro=$(tr -s '[:space:]' ' ' < "$RETRO")
  grep -qF "$heading" <<<"$drain"
  grep -qF "$heading" <<<"$retro"
  # posted through the port, heading first, before any fix-round dispatch
  grep -qF 'add_comment "$id" "Independent review (round $N)' "$DRAIN"
  grep -qF 'before** any fix-round dispatch' <<<"$drain"
  # the retro names no heading the drain never writes
  ! grep -qF 'findings + disposition' "$RETRO"
}

@test "REQ-490: drain §4 STOPs the batch close for a delivered item with no review comment" {
  local filter prefix yes no
  grep -qF 'STOPs the batch close' <<<"$(tr -s '[:space:]' ' ' < "$DRAIN")"
  # Execute the documented filter, as get_comments returns comments (newlines flattened).
  filter=$(sed -n "s/.*jq -e '\(any(\.\[\]; \.text[^']*\)'.*/\1/p" "$DRAIN" | head -1)
  [ -n "$filter" ]
  # The heading §2e actually writes, with N=1, must satisfy it — writer and checker agree.
  prefix=$(sed -n 's/.*add_comment "\$id" "\(Independent review (round \)\$N)$/\1/p' "$DRAIN" | head -1)
  [ -n "$prefix" ]
  yes=$(jq -n --arg t "${prefix}1) reviewer: APPROVE · security-reviewer: not triggered no findings" \
    '[{text:"[drain-batch] x claimed"},{text:$t}]')
  jq -e "$filter" <<<"$yes" >/dev/null
  for no in '[]' \
            '[{"text":"[drain-batch] x delivered"}]' \
            '[{"text":"re: Independent review (round 1) was lost"}]' \
            '[{"text":"Independent review (findings + disposition)"}]'; do
    run jq -e "$filter" <<<"$no"
    [ "$status" -ne 0 ] || { echo "filter accepted: $no"; return 1; }
  done
}

@test "REQ-490: the work-item marker stamps drain_skill_sha and a resume STOPs on a mismatch" {
  local block ws want cmd
  # Run the documented marker-write block itself, against a scratch worktree.
  block=$(awk '/^## The work-item marker/{f=1} f&&/^```sh$/{c=1;next} c&&/^```$/{exit} c{print}' "$FLOW")
  [ -n "$block" ]
  ws="$BATS_TEST_TMPDIR/ws"; git init -q "$ws"; ws=$(cd -P "$ws" && pwd)
  run env WS="$ws" HARNESS="$REPO_ROOT" id=783 title='a "quoted" title' branch=fix/x RUNNER_ID=r1 \
    bash -c "$block"
  [ "$status" -eq 0 ]
  want=$(git hash-object --no-filters "$REPO_ROOT/home/skills/drain/SKILL.md")
  [ "$(jq -r '.drain_skill_sha' "$ws/.claude/wi-context.json")" = "$want" ]
  # The resume recomputes it the same way the marker was written.
  cmd='git hash-object --no-filters "$HARNESS/home/skills/drain/SKILL.md"'
  grep -qF "$cmd" "$FLOW"
  grep -qF "$cmd" "$DRAIN"
  drain=$(tr -s '[:space:]' ' ' < "$DRAIN")
  grep -qF "compare it with the marker's \`drain_skill_sha\`" <<<"$drain"
  grep -qF 'Different or absent ⇒ STOP' <<<"$drain"
}

@test "REQ-490: drain §2c dispatches every fix round to a FRESH writer with the prior round commits" {
  drain=$(tr -s '[:space:]' ' ' < "$DRAIN")
  grep -qF 'Every fix round dispatches a FRESH writer' <<<"$drain"
  grep -qF 'never a resumed or messaged prior writer' <<<"$drain"
  grep -qF 'log --format=%B "$base"..HEAD' <<<"$drain"
  grep -qF '`class_inventory` requirement' <<<"$drain"
}
