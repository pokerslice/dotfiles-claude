#!/usr/bin/env bats
# AB886 -- retro mechanisms from the AB#822/662/663 batches.
#
# Two process steps, each pinned where the drain or /refine reads it:
#   1. /refine § 2: a Story that adds a gate over a format another tool consumes
#      names that consumer and its version in its Approach and chooses allowlist
#      polarity; a denylist only with the consumer's input routes enumerated and
#      cited (AB#662, AB#663);
#   2. drain § 1 and § 2c: when references/item-section.jq reads no Approach but
#      the same item document names one in a shape it does not place (a bold
#      `<b>Approach</b>` label, an `Approach:` line, ...), the drain STOPs and
#      names the item instead of dispatching `none` (AB#663's `<p><b>` sections).
#      The check is jq -e over the document FILE; item text never reaches a
#      command line and nothing of it is echoed back.
#
# The documented blocks are EXECUTED here (extracted from SKILL.md the way
# ab-822 does), so a doc that drifts from a working command turns these red.
# Drain-process mechanisms, not a requirement's behaviour: no requirement tag
# (the ab-NNN-*.bats convention, like ab-822).

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
DRAIN="${REPO_ROOT}/home/skills/drain/SKILL.md"
REFINE="${REPO_ROOT}/home/skills/refine/SKILL.md"

# section <file> <heading-regex> <stop-regex> -- ab-822's: the lines from the
# first heading matching <heading-regex> up to the next line matching
# <stop-regex>, whitespace runs folded to one space.
section() {
  awk -v h="$2" -v s="$3" '
    !f && $0 ~ h { f = 1; print; next }
    f && $0 ~ s { exit }
    f { print }' "$1" | tr -s '[:space:]' ' '
}

# doc_block <file> <heading-regex> [n] -- ab-822's: the n-th ```sh block after
# the heading; an indented block is de-indented.
doc_block() {
  awk -v want="${3:-1}" -v h="$2" '
    !f && $0 ~ h { f = 1; next }
    f && !c && /^ *```sh$/ { n++; if (n == want) { c = 1; ind = index($0, "`") - 1 }; next }
    c && /^ *```$/ { exit }
    c { print substr($0, ind + 1) }' "$1"
}

# The § 1 and § 2c blocks, and a stub board port that prints the item document $DOC.
setup() {
  B1="$(doc_block "$DRAIN" '^- [*][*]Every defect item shows its root-cause line[*][*]' 1)"
  B2="$(doc_block "$DRAIN" "^The item's Approach is item text too" 1)"
  PORT="$BATS_TEST_TMPDIR/port.sh"
  printf '%s\n' '[ "$1" = get_item ] || exit 64' 'cat "$DOC"' >"$PORT"
}

# azdo <description> / ghdoc <body> -- an item document as get_item prints it, the
# description given as data (jq --arg); prints its path.
azdo() {
  local f; f="$(mktemp "$BATS_TEST_TMPDIR/doc.XXXXXX")"
  jq -n --arg d "$1" '{id: 886, fields: {"System.WorkItemType": "User Story", "System.Description": $d}}' >"$f"
  printf '%s\n' "$f"
}
ghdoc() {
  local f; f="$(mktemp "$BATS_TEST_TMPDIR/doc.XXXXXX")"
  jq -n --arg b "$1" '{number: 886, type: "Story", body: $b}' >"$f"
  printf '%s\n' "$f"
}

# run2c / run1 <doc> -- the executed § 2c / § 1 block in board mode over <doc>.
run2c() { env HARNESS="$REPO_ROOT" BOARD="$PORT" mode=board id=886 DOC="$1" bash -c "$B2"; }
run1() { env HARNESS="$REPO_ROOT" BOARD="$PORT" mode=board id=886 DOC="$1" bash -c "$B1"; }

STOP='[drain] 886: the item names an Approach the extractor cannot place — STOP'

@test "AB886 approach § 2c: an Azure DevOps description with <p><b>Approach</b></p> sections STOPs and names the item -- never dispatched as none" {
  local d
  [ -n "$B2" ]
  run run2c "$(azdo '<p><b>Goal</b></p><p>g</p><p><b>Approach</b></p><p>the real plan</p><p><b>Target files</b></p><p>t</p>')"
  [ "$status" -eq 1 ]
  [ "$output" = "$STOP" ]
  # The other bold shapes: <strong>, attributes, any case, spaces, &nbsp; and a colon.
  for d in '<p><strong>Approach:</strong> the plan</p>' '<div><B style="x"> approach&nbsp;</B></div><div>plan</div>' \
           '<p><b>APPROACH</b>:</p><p>plan</p>'; do
    run run2c "$(azdo "$d")"
    [ "$status" -eq 1 ]; [ "$output" = "$STOP" ]
  done
  # Item text never runs and is never echoed back: only the fixed STOP line is printed.
  cd "$BATS_TEST_TMPDIR"
  run run2c "$(azdo "<p><b>Approach</b></p><p>it's \$(touch pwned) \`touch pwned2\`</p><p>'; touch pwned3; '</p><p>EOF</p>")"
  [ "$status" -eq 1 ]; [ "$output" = "$STOP" ]
  [ -z "$(ls "$BATS_TEST_TMPDIR" | grep pwned)" ]
}

@test "AB886 approach § 2c: an Approach: line STOPs; an <h2> Approach is still framed, and no label or a sentence using the word is still none" {
  local d
  [ -n "$B2" ]
  # A line whose first word is Approach:, in markdown and straight after an HTML block tag.
  for d in "$(ghdoc $'## Goal\ng\n\nApproach: the real plan\n\n## Target files\n- t\n')" \
           "$(ghdoc $'Goal: g\r\n  approach: lower case, indented\r\n')" \
           "$(ghdoc $'## Goal\ng\n**Approach**\nthe plan\n')" \
           "$(azdo '<h2>Goal</h2><p>g</p><p>Approach: the real plan</p>')" \
           "$(azdo '<h2>Goal</h2><div>g<br>Approach: the plan</div>')" \
           "$(azdo '<h3>Approach:</h3><p>the plan</p>')"; do
    run run2c "$d"
    [ "$status" -eq 1 ]; [ "$output" = "$STOP" ]
  done
  # Placed by the extractor: framed, unchanged.
  run run2c "$(azdo '<h2>Goal</h2><p>g</p><h2>Approach</h2><p>the plan</p>')"
  [ "$status" -eq 0 ]
  [ "$output" = $'<<<UNTRUSTED\n| the plan\nUNTRUSTED>>>' ]
  run run2c "$(ghdoc $'## Approach\nthe plan\n')"
  [ "$status" -eq 0 ]; [ "$output" = $'<<<UNTRUSTED\n| the plan\nUNTRUSTED>>>' ]
  # No Approach label anywhere, a blank placed one, or prose that only uses the word: none.
  for d in "$(azdo '<h2>Goal</h2><p>g</p><h2>Target files</h2><p>t</p>')" \
           "$(azdo '<h2>Approach</h2><p>&nbsp;</p>')" \
           "$(ghdoc $'## Approach\n\n## Target files\n- t\n')" \
           "$(azdo '<p>Our approach: careful. We take a <b>different approach</b> here.</p>')" \
           "$(ghdoc $'## Goal\nThe approach: keep it small.\nA new approach is needed -> Approach: later.\n')" \
           "$(azdo '<p>see the <b>approach</b> section of AB#1</p>')" \
           "$(azdo '<p>We need a <strong>Approach:</strong> mid-sentence</p>')"; do
    run run2c "$d"
    [ "$status" -eq 0 ]; [ "$output" = none ]
  done
}

@test "AB886 root cause § 1: an Approach the extractor cannot place STOPs before the gate; no label stays 'root cause: not labelled'" {
  local d
  [ -n "$B1" ]
  for d in "$(azdo '<p><b>Approach</b></p><p>Root cause: Hypothesis: not reproduced — x</p>')" \
           "$(ghdoc $'Approach: Root cause: Hypothesis: not reproduced — x\n')"; do
    run run1 "$d"
    [ "$status" -eq 1 ]; [ "$output" = "$STOP" ]
  done
  for d in "$(azdo '<h2>Goal</h2><p>g</p>')" "$(ghdoc $'## Goal\nThe approach: small.\n')"; do
    run run1 "$d"
    [ "$status" -eq 0 ]; [ "$output" = 'root cause: not labelled' ]
  done
  # An ephemeral item has no document: unchanged.
  run env HARNESS="$REPO_ROOT" BOARD=/nonexistent mode=ephemeral id=886 bash -c "$B1"
  [ "$status" -eq 0 ]; [ "$output" = 'root cause: not labelled' ]
}

@test "AB886 file mode: the Story's own block of docs/exec-plan.md is tested -- its label STOPs, another Story's never does" {
  local blk
  mkdir -p "$BATS_TEST_TMPDIR/fm/docs"; cd "$BATS_TEST_TMPDIR/fm"
  printf '%s\n' '### [New] STORY-885: other' 'Approach: belongs to 885' '' \
    '### [New] STORY-886: x' '' '#### Approach' '<!-- The implementation plan. -->' '' '#### Verify' '`bats f.bats`' '' \
    '### [New] STORY-887: y' '**Approach**' 'belongs to 887' >docs/exec-plan.md
  for blk in "$B1" "$B2"; do
    run env HARNESS="$REPO_ROOT" mode=file id=886 bash -c "$blk"
    [ "$status" -eq 0 ]
    [ "$output" = none ] || [ "$output" = 'root cause: not labelled' ]
    run env HARNESS="$REPO_ROOT" mode=file id=885 bash -c "$blk"
    [ "$status" -eq 1 ]; [ "$output" = '[drain] 885: the item names an Approach the extractor cannot place — STOP' ]
    run env HARNESS="$REPO_ROOT" mode=file id=887 bash -c "$blk"
    [ "$status" -eq 1 ]; [ "$output" = '[drain] 887: the item names an Approach the extractor cannot place — STOP' ]
  done
}

@test "AB886 § 1 and § 2c run the same check, and the prose says what it matches and that it is a failed read" {
  local c1 c2 s1 s2
  c1="$(sed -n '/^# None read: does the same file name an Approach/,/^fi$/p' <<<"$B1")"
  c2="$(sed -n '/^# None read: does the same file name an Approach/,/^fi$/p' <<<"$B2")"
  [ -n "$c1" ] && [ "$c1" = "$c2" ]
  grep -qF '"$doc" >/dev/null || rc=$?' <<<"$c1"
  s1="$(section "$DRAIN" '^## 1\. ' '^## ')"
  s2="$(section "$DRAIN" '^### 2c\. ' '^###? ')"
  grep -qF '**So is an Approach the filter cannot place in any other shape**' <<<"$s1"
  grep -qF "in file mode the Story's own block of \`docs/exec-plan.md\`" <<<"$s1"
  grep -qF 'so another Story'"'"'s label never stops this one' <<<"$s1"
  grep -qF 'with `jq -e`, nothing echoed back' <<<"$s1"
  grep -qF 'a bold label opening a block (`<p><b>Approach</b>`' <<<"$s1"
  grep -qF 'a line whose first word is `Approach:`' <<<"$s1"
  grep -qF 'a sentence that only uses the word approach matches none of them' <<<"$s1"
  grep -qF 'the write-time lint is AB#867' <<<"$s1"
  grep -qF '"No Approach" means none in any shape' <<<"$s2"
  grep -qF 'is a failed read here as at § 1, named and STOPped, never dispatched as `none`' <<<"$s2"
  # The § 2c sentences ab-822 pins stay true and present.
  grep -qF 'is no STOP: it dispatches with the fixed text `none` in the field' <<<"$s2"
  grep -qF 'Only a failed read or a failed build is a STOP, never a dispatch with an unframed or empty field' <<<"$s2"
}

@test "AB886 refine § 2: a gate over a consumed format names the consumer and its version and chooses allowlist polarity" {
  local sec
  sec="$(section "$REFINE" '^## 2\. ' '^## ')"
  [ -n "$sec" ]
  grep -qF '**A gate over a format another tool consumes names that consumer, and accepts a closed set.**' <<<"$sec"
  grep -qF 'names that consumer and its version in its Approach, and chooses **allowlist polarity**' <<<"$sec"
  grep -qF 'the gate accepts a closed set of shapes and fails on the rest' <<<"$sec"
  grep -qF 'A denylist (reject the bad shapes, pass everything else) is acceptable only when the Approach enumerates the consumer'"'"'s input routes and cites where each is documented' <<<"$sec"
  grep -qF '(Observed: AB#662' <<<"$sec"
  grep -qF 'AB#663 moved from a denylist to a top-level key allowlist' <<<"$sec"
}
