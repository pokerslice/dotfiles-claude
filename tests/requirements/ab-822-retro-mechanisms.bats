#!/usr/bin/env bats
# AB822 -- retro mechanisms from the AB#795/798/800 batches (2026-10).
#
# Three process steps, each pinned where the drain or /refine reads it:
#   1. skill currency in a live batch: the check § 0 runs on resume also runs
#      before every § 2f (before the scope check and the push) and before the
#      § 4 batch close -- one block, change-flow.md § Skill currency check;
#   2. a fix-round writer that has NOT handed back may be resumed to finish the
#      same round; one that has handed back never is, and the resume is recorded;
#   3. a defect Story's root cause says `Reproduced: <command>` or `Hypothesis:
#      not reproduced`, and the drain's § 1 batch gate shows that line.
#
# Like ab-783, these are drain-process mechanisms, not REQ-490's retrospective
# behaviour itself, so the file carries no requirement tag.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
DRAIN="${REPO_ROOT}/home/skills/drain/SKILL.md"
FLOW="${REPO_ROOT}/home/skills/drain/references/change-flow.md"
REFINE="${REPO_ROOT}/home/skills/refine/SKILL.md"
WI_TPL="${REPO_ROOT}/templates/work-item.md"

# section <file> <heading-regex> <stop-regex> -- the lines from the first heading
# matching <heading-regex> up to (not including) the next line matching
# <stop-regex>, whitespace runs folded to one space.
section() {
  awk -v h="$2" -v s="$3" '
    !f && $0 ~ h { f = 1; print; next }
    f && $0 ~ s { exit }
    f { print }' "$1" | tr -s '[:space:]' ' '
}

# doc_block <file> <heading-regex> [n] -- the n-th ```sh block after the heading
# (the ab-783 helper).
doc_block() {
  awk -v want="${3:-1}" -v h="$2" '
    !f && $0 ~ h { f = 1; next }
    f && !c && /^ *```sh$/ { n++; if (n == want) { c = 1; ind = index($0, "`") - 1 }; next }
    c && /^ *```$/ { exit }
    c { print substr($0, ind + 1) }' "$1"
}

# offset <haystack> <needle> -- byte offset of the first <needle>, or -1.
offset() {
  awk -v n="$2" '{ i = index($0, n); print (i ? i : -1) }' <<<"$1"
}

@test "AB822 currency: change-flow.md names the one check and its three call sites" {
  local sec
  sec="$(section "$FLOW" '^### Skill currency check$' '^###? ')"
  [ -n "$sec" ]
  grep -qF '**on resume**, per inherited marker (SKILL.md § 0 step 1)' <<<"$sec"
  grep -qF '**before every § 2f**, before the scope check and the push, per in-flight marker' <<<"$sec"
  grep -qF '**before the § 4 batch close**, per marker still in flight (SKILL.md § 4)' <<<"$sec"
  grep -qF '(AB#822: PR 171 changed the drain skill while AB#798 was in review; only a resume checked.)' <<<"$sec"
  # One block, not a copy per call site: the section still holds exactly the
  # check and the key-only update.
  [ "$(awk '/^### Skill currency check$/{f=1;next} f && /^###? /{exit} f && /^```sh$/{n++} END{print n+0}' "$FLOW")" -eq 2 ]
  # The retired title is gone everywhere it was linked from.
  ! grep -rnF 'Skill currency on resume' "$REPO_ROOT/home" "$REPO_ROOT/docs" "$REPO_ROOT/templates" || false
}

@test "AB822 currency: § 2f runs the check for every in-flight marker before the scope check and the push" {
  local sec at_check at_scope at_push
  sec="$(section "$DRAIN" '^### 2f\. ' '^###? ')"
  [ -n "$sec" ]
  grep -qF 'run `change-flow.md` § Skill currency check for every in-flight marker, before the scope check and before the push' <<<"$sec"
  grep -qF 'Different, absent or malformed ⇒ **STOP before pushing**, handled exactly as on resume (§ 0 step 1)' <<<"$sec"
  grep -qF 'the changed pages (the block'"'"'s `--stat`) stated to the operator' <<<"$sec"
  at_check="$(offset "$sec" '§ Skill currency check')"
  at_scope="$(offset "$sec" 'scripts/drain/check-scope.sh')"
  at_push="$(offset "$sec" 'Push first, propose second')"
  [ "$at_check" -gt 0 ] && [ "$at_scope" -gt 0 ] && [ "$at_push" -gt 0 ]
  [ "$at_check" -lt "$at_scope" ] && [ "$at_scope" -lt "$at_push" ]
}

@test "AB822 currency: § 4 runs the check before the evidence check; § 0 says a live batch re-runs it" {
  local sec at_check at_gate s0
  sec="$(section "$DRAIN" '^## 4\. ' '^## ')"
  grep -qF '§ Skill currency check for every marker still in flight. Different, absent or malformed ⇒ **STOP the close**' <<<"$sec"
  at_check="$(offset "$sec" '§ Skill currency check')"
  at_gate="$(offset "$sec" "First, prove each delivered item's review evidence")"
  [ "$at_check" -gt 0 ] && [ "$at_gate" -gt 0 ] && [ "$at_check" -lt "$at_gate" ]
  s0="$(section "$DRAIN" '^## 0\. ' '^## ')"
  grep -qF '`change-flow.md` § Skill currency check per marker' <<<"$s0"
  grep -qF 'A live batch runs the same check again before every § 2f and before the § 4 batch close' <<<"$s0"
}

@test "AB822 currency: a skill change mid-batch makes the 2f check exit 3 and name the changed page" {
  local h ws mk fn chk
  h="$BATS_TEST_TMPDIR/harness"
  mkdir -p "$h/home/skills"
  cp -R "$REPO_ROOT/home/skills/drain" "$h/home/skills/"
  git init -q "$h"
  git -C "$h" add -A
  git -C "$h" -c user.email=t@example.com -c user.name=T -c commit.gpgsign=false -c core.hooksPath=/dev/null \
    commit -q -m harness
  h=$(cd -P "$h" && pwd)
  ws="$BATS_TEST_TMPDIR/ws"; git init -q "$ws"; ws=$(cd -P "$ws" && pwd)
  mk="$(doc_block "$FLOW" '^## The work-item marker' 1)"
  fn="$(sed -n '/^drain_skill_tree() {$/,/^}$/p' <<<"$mk")"
  chk="$fn"$'\n'"$(doc_block "$FLOW" '^### Skill currency check$' 1)"
  [ -n "$fn" ]
  # Claimed under one skill tree: current.
  env WS="$ws" HARNESS="$h" id=822 title=t branch=fix/x RUNNER_ID=r1 bash -c "$mk"
  run env WS="$ws" HARNESS="$h" bash -c "$chk"
  [ "$status" -eq 0 ]
  # Another item lands a drain-skill change and the operator re-projects: the
  # next 2f check stops and names the page.
  printf '\nchanged mid-batch\n' >>"$h/home/skills/drain/references/parallel.md"
  git -C "$h" -c user.email=t@example.com -c user.name=T -c commit.gpgsign=false -c core.hooksPath=/dev/null \
    commit -qam 'land another item'
  run env WS="$ws" HARNESS="$h" bash -c "$chk"
  [ "$status" -eq 3 ]
  grep -qF 'the drain skill changed since this item was claimed — STOP' <<<"$output"
  grep -qF 'references/parallel.md' <<<"$output"
}

@test "AB822 fix rounds: a writer that has not handed back may finish the same round; one that has is never resumed" {
  local sec
  sec="$(section "$DRAIN" '^### 2c\. ' '^###? ')"
  [ -n "$sec" ]
  # The FRESH-writer rule and its reason stay.
  grep -qF '**Every fix round dispatches a FRESH writer** — a new specialist agent, never a resumed or messaged prior writer' <<<"$sec"
  grep -qF 'a writer'"'"'s `SubagentHandback` is one-shot' <<<"$sec"
  # The exception, exactly.
  grep -qF '**The one exception: a writer that has not handed back yet.**' <<<"$sec"
  grep -qF 'stopped mid-round by a rate limit, a crash or a tool error' <<<"$sec"
  grep -qF 'may be resumed to finish the **same** round' <<<"$sec"
  grep -qF 'Once a writer has handed back, it is never resumed' <<<"$sec"
  grep -qF 'records the interruption and the resume in the resume note' <<<"$sec"
  grep -qF "accepts the round's single report" <<<"$sec"
  grep -qF '(AB#800 round 3:' <<<"$sec"
  # The exception follows the rule and its executed block, so the block the
  # ab-783 test extracts is still the first one after the rule.
  [ "$(offset "$sec" 'Every fix round dispatches a FRESH writer')" -lt "$(offset "$sec" 'The one exception')" ]
}

@test "AB822 root cause: /refine writes Reproduced or Hypothesis on a defect Story, and the template carries both" {
  local sec tpl
  sec="$(section "$REFINE" '^## 6\. ' '^## ')"
  [ -n "$sec" ]
  grep -qF '`Root cause: Reproduced: <command> — <cause>`' <<<"$sec"
  grep -qF '`Root cause: Hypothesis: not reproduced — <suspected cause>`' <<<"$sec"
  grep -qF 'Write `Reproduced` only for a failure you saw' <<<"$sec"
  grep -qF '(AB#774, AB#799:' <<<"$sec"
  # The template's Approach section carries both forms.
  tpl="$(section "$WI_TPL" '^## Approach$' '^## ')"
  grep -qF 'Root cause: Reproduced: <command> — <cause>' <<<"$tpl"
  grep -qF 'Root cause: Hypothesis: not reproduced — <suspected cause>' <<<"$tpl"
  # AB#656's intake triage section is still there.
  grep -qE '^## 5\. Intake triage' "$REFINE"
}

@test "AB822 root cause: the § 1 batch gate shows the root-cause line for every defect item" {
  local sec
  sec="$(section "$DRAIN" '^## 1\. ' '^## ')"
  [ -n "$sec" ]
  grep -qF '**Every defect item shows its root-cause line**' <<<"$sec"
  grep -qF '`Reproduced: <command>` or `Hypothesis: not reproduced`' <<<"$sec"
  grep -qF 'shown as `root cause: not labelled`' <<<"$sec"
  grep -qF 'shown and never run' <<<"$sec"
}
