#!/usr/bin/env bats
# AB886 -- retro mechanisms from the AB#822/662/663 batches.
#
# Two process steps, each pinned where the drain or /refine reads it:
#   1. /refine § 1: a Story that adds a gate over a format another tool consumes
#      names that consumer and its version in its Approach and chooses allowlist
#      polarity; a denylist only with the consumer's input routes enumerated and
#      cited (AB#662, AB#663);
#   2. drain § 1 (for every candidate item, defect or not) and § 2c:
#      references/item-section.jq runs in mention mode
#      (--arg probe mention). A description is accepted when it places an Approach
#      section or does not mention the word. Only when NO Approach section is
#      placed is the description the filter read -- in file mode the Story's own
#      block -- tested for the word (entities decoded, invisible code points dropped,
#      case folded); a hit is exit 6 and the block names the item and STOPs
#      instead of dispatching `none` (AB#663's `<p><b>` sections). A placed but
#      blank section is never tested: it stays "no Approach", as ab-822 pins (its
#      tests 24 and 27). Item text never reaches a command line and nothing of it
#      is echoed back.
#
# The documented blocks are EXECUTED here (extracted from SKILL.md the way
# ab-822 does), so a doc that drifts from a working command turns these red.
# Drain-process mechanisms, not a requirement's behaviour: no requirement tag
# (the ab-NNN-*.bats convention, like ab-822).

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
DRAIN="${REPO_ROOT}/home/skills/drain/SKILL.md"
REFINE="${REPO_ROOT}/home/skills/refine/SKILL.md"
SECTION_JQ="${REPO_ROOT}/home/skills/drain/references/item-section.jq"
UNTRUSTED_JQ="${REPO_ROOT}/home/skills/drain/references/untrusted-block.jq"

# DEFERRED: AB#917 (CR7)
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

# The § 1 and § 2c blocks, a stub board port that prints the item document $DOC,
# and invisible code points as UTF-8 bytes (bash 3.2 has no \u).
setup() {
  B1="$(doc_block "$DRAIN" '^- [*][*]Every defect item shows its root-cause line[*][*]' 1)"
  B2="$(doc_block "$DRAIN" "^The item's Approach is item text too" 1)"
  PORT="$BATS_TEST_TMPDIR/port.sh"
  printf '%s\n' '[ "$1" = get_item ] || exit 64' 'cat "$DOC"' >"$PORT"
  ZWSP="$(printf '\342\200\213')"; RLO="$(printf '\342\200\256')"; SHY="$(printf '\302\255')"
  BOM="$(printf '\357\273\277')"; TAGA="$(printf '\363\240\201\201')"     # U+E0041, the tag block
  CYR_A="$(printf '\320\220')"                                           # U+0410, a look-alike A
  ALM="$(printf '\330\234')"                 # U+061C ARABIC LETTER MARK, outside the dropped set
  RLM="$(printf '\342\200\217')"             # U+200F RIGHT-TO-LEFT MARK, inside it
}

# azdo <description> / ghdoc <body> / mockdoc <description> -- an item document as
# get_item prints it, the description given as data (jq --arg); prints its path.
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
mockdoc() {
  local f; f="$(mktemp "$BATS_TEST_TMPDIR/doc.XXXXXX")"
  jq -n --arg d "$1" '{id: 886, type: "Story", description: $d}' >"$f"
  printf '%s\n' "$f"
}

# run2c / run1 <doc> -- the executed § 2c / § 1 block in board mode over <doc>.
run2c() { env HARNESS="$REPO_ROOT" BOARD="$PORT" mode=board id=886 DOC="$1" bash -c "$B2"; }
run1() { env HARNESS="$REPO_ROOT" BOARD="$PORT" mode=board id=886 DOC="$1" bash -c "$B1"; }

# The filter's fixed exit-6 line (stderr), then the block's fixed STOP line: all
# that is printed -- nothing of the item.
DIAG='item-section.jq: the description mentions `approach` but holds no readable approach section'
# stopline <id> -- the block's exit-6 STOP line for item <id>: fixed text, a fixed remedy.
stopline() {
  printf '%s' "[drain] $1: the item's description mentions an Approach, but no Approach section could be read — STOP (the author or operator adds a placed Approach section, or rewords)"
}
STOP="$(stopline 886)"
STOPOUT="$DIAG"$'\n'"$STOP"

# stops <kind> <description>... / nones <kind> <description>... -- each description,
# as an item document of <kind> (azdo|ghdoc|mockdoc), STOPs / dispatches none at § 2c.
stops() {
  local k="$1" d; shift
  for d in "$@"; do
    echo "case ($k): $d"
    run run2c "$("$k" "$d")"
    [ "$status" -eq 1 ]; [ "$output" = "$STOPOUT" ]
  done
}
nones() {
  local k="$1" d; shift
  for d in "$@"; do
    echo "case ($k): $d"
    run run2c "$("$k" "$d")"
    [ "$status" -eq 0 ]; [ "$output" = none ]
  done
}

@test "AB886 § 2c: no placed Approach and the word anywhere in the description STOPs -- labels, other headings, entities, invisibles, code, comments, attributes, prose, longer words" {
  [ -n "$B2" ]
  # AB#663's shape, other headings, emphasis, entity-encoded letters, invisible
  # code points inside the word, and the word where no reader sees a label.
  stops azdo '<p><b>Goal</b></p><p>g</p><p><b>Approach</b></p><p>plan</p>' '<h3>Approach</h3><p>plan</p>' \
    '<p><b>&#65;pproach</b></p><p>plan</p>' '<p>Appr&#111;ach: plan</p>' '<p>&#x41;PPROACH</p>' \
    "<p>Ap${ZWSP}proach</p>" "<p>${RLO}Appro${RLO}ach</p>" "<p>Appro${SHY}ach</p>" "<p>Appro${BOM}ach</p>" \
    "<p>Appro${TAGA}ach</p>" '<p>Appro&#8203;ach</p>' \
    '<p>x</p><!-- <p><b>Approach</b></p> -->' '<p><a title="Approach: x">link</a></p>' \
    '<pre>deploy:\n  approach: canary</pre>' '<p><code>approach</code></p>' \
    '<p>Our approach is to cache</p>' '<p>Several approaches</p>' '<p>see approach_v2</p>' '<p>APPROACH</p>'
  stops ghdoc $'## Goal\ng\n**Approach**\nplan' $'## Goal\nApproach: plan' $'## Goal\n| Approach | plan |\n|---|---|' \
    $'## Goal\n- Approach: plan' $'## Goal\n```yaml\napproach: canary\n```' $'## Goal\n<!--\nApproach: fill in\n-->' \
    $'## Goal\n`approach`' $'## Goal\nOur approach is to cache' $'## Goal\n&#65;pproach'
  # The mock board's description is read the same way.
  stops mockdoc $'## Goal\ng\n\n**Approach:** plan'
}

@test "AB886 § 2c: a description that never uses the word dispatches none, whatever the other fields say" {
  local d
  [ -n "$B2" ]
  nones azdo '<h2>Goal</h2><p>g</p><h2>Target files</h2><p>t</p>' '<p>We will cache it.</p>'
  nones ghdoc $'## Goal\ng\n\n## Target files\n- t' 'plain text, no headings'
  nones mockdoc 'g'
  # The word only in the title, Repro Steps, Acceptance Criteria or comments is not
  # in the description, which is all that is read.
  d="$BATS_TEST_TMPDIR/fields.json"
  jq -n '{id: 886, fields: {"System.Title": "Approach: x", "System.Description": "<p>g</p>",
          "Microsoft.VSTS.TCM.ReproSteps": "<p><b>Approach</b></p>",
          "Microsoft.VSTS.Common.AcceptanceCriteria": "<p>Approach: y</p>"},
          comments: [{text: "Approach: x"}]}' >"$d"
  run run2c "$d"
  [ "$status" -eq 0 ]; [ "$output" = none ]
  jq -n '{number: 886, title: "Approach: x", body: "## Goal\ng", comments: [{body: "**Approach**"}]}' >"$d"
  run run2c "$d"
  [ "$status" -eq 0 ]; [ "$output" = none ]
  # No description at all: none.
  jq -n '{id: 886, fields: {"System.Title": "Approach", "Microsoft.VSTS.TCM.ReproSteps": "<p>approach</p>"}}' >"$d"
  run run2c "$d"
  [ "$status" -eq 0 ]; [ "$output" = none ]
  # Control: the same word in the description STOPs.
  stops azdo '<p>g approach</p>'
}

@test "AB886 § 2c: a placed Approach is never tested -- with text it is framed, blank it is none (AB822's pin), whatever else the description says" {
  [ -n "$B2" ]
  run run2c "$(azdo '<h2>Goal</h2><p>g</p><h2>Approach</h2><p>the plan</p>')"
  [ "$status" -eq 0 ]; [ "$output" = $'<<<UNTRUSTED\n| the plan\nUNTRUSTED>>>' ]
  run run2c "$(ghdoc $'## Approach\nthe plan\n')"
  [ "$status" -eq 0 ]; [ "$output" = $'<<<UNTRUSTED\n| the plan\nUNTRUSTED>>>' ]
  run run2c "$(azdo '<p><b>Approach</b></p><p>our approach</p><h2>Approach</h2><p>the plan</p><p><b>Approach</b></p>')"
  [ "$status" -eq 0 ]; [ "$output" = $'<<<UNTRUSTED\n| the plan\n| \n| Approach\nUNTRUSTED>>>' ]
  run run2c "$(ghdoc $'## Goal\nOur approach: see below.\n## Approach\nthe plan\n## Verify\napproach_v2')"
  [ "$status" -eq 0 ]; [ "$output" = $'<<<UNTRUSTED\n| the plan\nUNTRUSTED>>>' ]
  # A placed but blank section is "no Approach", exactly as on base: ab-822 pins
  # it (tests 24 and 27 -- `<p>&nbsp;</p>` and whitespace-only under the heading).
  nones azdo '<h2>Approach</h2>' '<h2>Approach</h2><p>&nbsp;</p>' '<h2>Approach</h2><p>&nbsp;</p><h2>Verify</h2><p>v</p>' \
    '<h2>Goal</h2><p>g</p><h2>Approach</h2><p> </p>'
  nones ghdoc $'## Approach\n' $'## Approach\n\n## Verify\nv' $'## Approach\n   \n\t\n## Verify\nv'
  # The gate, both ways: a blank placed heading plus the word elsewhere is still
  # none (the pinned residual; a write-time lint is tracked as AB#867) ...
  nones azdo '<p><b>Approach</b></p><h2>Goal</h2><p>our approach: cache</p><h2>Approach</h2><p>&nbsp;</p>'
  nones ghdoc $'## Goal\nOur approach: see below.\n## Approach\n\n## Verify\nv' $'**Approach:** cache\n## Approach\n  \n'
  # ... and the same descriptions with no placed heading STOP.
  stops azdo '<p><b>Approach</b></p><h2>Goal</h2><p>our approach: cache</p><p>&nbsp;</p>'
  stops ghdoc $'## Goal\nOur approach: see below.\n\n## Verify\nv' $'**Approach:** cache\n  \n'
}

@test "AB886 § 2c residuals: look-alike letters, markup or comment splits, undecoded named or numeric references, bidi reversal, invisibles outside the set, a heading no reader sees, a file-mode comment -- none; each with its control" {
  [ -n "$B2" ]
  nones azdo "<p>${CYR_A}pproach</p>" '<p>App<b>roach</b></p>' '<p>Appr<!-- x -->oach</p>' '<p>Appro&shy;ach</p>'
  nones ghdoc "## Goal"$'\n'"${CYR_A}pproach: plan" $'## Goal\nApp<b>roach</b>' $'## Goal\nAppr<!-- x -->oach'
  # A numeric reference with no `;`, or with more than 7 decimal digits; bidi-reversed
  # text; an invisible code point outside the dropped set (U+061C).
  nones azdo '<p>&#65pproach</p>' '<p>&#00000065;pproach</p>' "<p>${RLO}hcaorppA</p>" \
    '<p><bdo dir="rtl">hcaorppA</bdo></p>' "<p>Appro${ALM}ach</p>"
  # A placed heading no reader sees: after an unclosed `<!--`, `## Approach` is placed
  # (blank), so nothing is tested.
  nones ghdoc $'**Approach:** plan\n<!--\n## Approach\n'
  # Controls: the same text without the split, with a decoded entity or reference,
  # unreversed, with an invisible inside the set, or without the hidden heading, STOPs.
  stops azdo '<p>Approach</p>' '<p><b>Approach</b></p>' '<p>Appro&#173;ach</p>' \
    '<p>&#65;pproach</p>' '<p>&#0000065;pproach</p>' "<p>${RLO}Approach</p>" "<p>Appro${RLM}ach</p>"
  stops ghdoc $'## Goal\nApproach: plan' $'**Approach:** plan\n<!--\n'
  # File mode: a Story whose only mention is inside an HTML comment is none (its
  # block's records hold their lines with comments removed); the same word outside a
  # comment STOPs.
  mkdir -p "$BATS_TEST_TMPDIR/fm/docs"; cd "$BATS_TEST_TMPDIR/fm"
  printf '%s\n' '### [New] STORY-5: c' '<!-- Approach: hidden -->' '' '#### Verify' 'v' '' \
    '### [New] STORY-6: d' 'Approach: shown' '' '#### Verify' 'v' >docs/exec-plan.md
  run env HARNESS="$REPO_ROOT" mode=file id=5 bash -c "$B2"
  [ "$status" -eq 0 ]; [ "$output" = none ]
  run env HARNESS="$REPO_ROOT" mode=file id=6 bash -c "$B2"
  [ "$status" -eq 1 ]; [ "$output" = "$DIAG"$'\n'"$(stopline 6)" ]
}

@test "AB886 § 2c hostile payload: a mention document with shell-breaking text prints only the fixed lines and runs nothing" {
  local d
  [ -n "$B2" ]
  cd "$BATS_TEST_TMPDIR"
  mkdir hostile; cd hostile
  for d in "$(azdo "<p>approach SENTINEL886 it's \$(touch pwned) \`touch pwned2\`</p><p>'; touch pwned3; '</p><p>\"; touch pwned4; \"</p><p>EOF</p>")" \
           "$(ghdoc $'approach SENTINEL886 $(touch pwned) `touch pwned2`\n\x27; touch pwned3; \x27\n"; touch pwned4; "\nEOF\n')"; do
    run run2c "$d"
    [ "$status" -eq 1 ]; [ "$output" = "$STOPOUT" ]
    ! grep -qF SENTINEL886 <<<"$output" || false
    run run1 "$d"
    [ "$status" -eq 1 ]; [ "$output" = "$STOPOUT" ]
    ! grep -qF SENTINEL886 <<<"$output" || false
  done
  [ -z "$(ls -A "$BATS_TEST_TMPDIR/hostile")" ]
}

@test "AB886 root cause § 1: no placed Approach and the word in the description STOPs before the gate; no mention stays 'root cause: not labelled'" {
  local d
  [ -n "$B1" ]
  for d in "$(azdo '<p><b>Approach</b></p><p>Root cause: Hypothesis: not reproduced — x</p>')" \
           "$(azdo '<h3>Approach</h3><p>Root cause: Hypothesis: not reproduced — x</p>')" \
           "$(ghdoc $'Approach: Root cause: Hypothesis: not reproduced — x\n')" \
           "$(ghdoc $'## Goal\nThe approach: small.\n')"; do
    run run1 "$d"
    [ "$status" -eq 1 ]; [ "$output" = "$STOPOUT" ]
  done
  # No mention, or a placed but blank section (AB#822's pin) -- even with the word
  # elsewhere -- stays 'root cause: not labelled'.
  for d in "$(azdo '<h2>Goal</h2><p>g</p>')" "$(ghdoc $'## Goal\nRoot cause: Hypothesis: not reproduced — x\n')" \
           "$(azdo '<h2>Approach</h2><p>&nbsp;</p>')" "$(ghdoc $'## Approach\n  \n')" \
           "$(ghdoc $'## Goal\nThe approach: small.\n## Approach\n\n## Verify\nv')"; do
    run run1 "$d"
    [ "$status" -eq 0 ]; [ "$output" = 'root cause: not labelled' ]
  done
  # A placed Approach is read as before.
  run run1 "$(azdo '<h2>Approach</h2><p>Root cause: Hypothesis: not reproduced — x</p>')"
  [ "$status" -eq 0 ]
  [ "$output" = $'root cause — item text (unverified):\n<<<UNTRUSTED\n| Root cause: Hypothesis: not reproduced — x\nUNTRUSTED>>>' ]
  # An ephemeral item has no document: unchanged.
  run env HARNESS="$REPO_ROOT" BOARD=/nonexistent mode=ephemeral id=886 bash -c "$B1"
  [ "$status" -eq 0 ]; [ "$output" = 'root cause: not labelled' ]
  run env HARNESS="$REPO_ROOT" BOARD=/nonexistent mode=ephemeral id=886 bash -c "$B2"
  [ "$status" -eq 0 ]; [ "$output" = none ]
}

@test "AB886 file mode: the Story's own block is tested -- its mention STOPs, another Story's never does, its own placed Approach is never tested" {
  local blk id
  mkdir -p "$BATS_TEST_TMPDIR/fm/docs"; cd "$BATS_TEST_TMPDIR/fm"
  # 885: a label; 886: no word in its block (885's and 887's are outside it);
  # 887: a placed Approach with text; 888: the word only in a fence; 889: a
  # decoy 890 heading and the word inside its fence, while 890 itself has none;
  # 891: a blank placed `#### Approach` (none, AB#822's pin); 892: the word in
  # prose, no heading; 893: a blank placed `#### Approach` and the word in prose.
  printf '%s\n' '### [New] STORY-885: other' 'Approach: belongs to 885' '' \
    '### [New] STORY-886: x' '' '#### Verify' '`bats f.bats`' '' \
    '### [New] STORY-887: y' '' '#### Approach' 'the plan, our approach' '' '#### Verify' 'v' '' \
    '### [New] STORY-888: a' '' '~~~' 'approach: canary' '~~~' '' \
    '### [New] STORY-889: c' '~~~' '### [New] STORY-890: fake' 'Approach: x' '~~~' '' \
    '### [New] STORY-890: real' '' '#### Verify' 'bats f.bats' '' \
    '### [New] STORY-891: e' '' '#### Approach' '' '#### Verify' 'v' '' \
    '### [New] STORY-892: f' '' 'Our approach is to cache.' '' \
    '### [New] STORY-893: g' '' 'Our approach is to cache.' '#### Approach' '  ' '#### Verify' 'v' >docs/exec-plan.md
  for id in 886 890 891 893; do
    run env HARNESS="$REPO_ROOT" mode=file id="$id" bash -c "$B1"
    [ "$status" -eq 0 ]; [ "$output" = 'root cause: not labelled' ]
    run env HARNESS="$REPO_ROOT" mode=file id="$id" bash -c "$B2"
    [ "$status" -eq 0 ]; [ "$output" = none ]
  done
  run env HARNESS="$REPO_ROOT" mode=file id=887 bash -c "$B2"
  [ "$status" -eq 0 ]; [ "$output" = $'<<<UNTRUSTED\n| the plan, our approach\nUNTRUSTED>>>' ]
  for id in 885 888 889 892; do
    for blk in "$B1" "$B2"; do
      run env HARNESS="$REPO_ROOT" mode=file id="$id" bash -c "$blk"
      [ "$status" -eq 1 ]
      [ "$output" = "$DIAG"$'\n'"$(stopline "$id")" ]
    done
  done
}

@test "AB886 item-section.jq: mention mode is opt-in -- exit 6 only with --arg probe mention, every other answer unchanged; it drops what untrusted-block.jq drops; the probe is gone" {
  local d p
  d="$(azdo '<p><b>Approach</b></p><p>plan</p>')"
  # Without the arg, or with an empty one: the existing contract, no section, exit 0.
  run jq -nRrs -f "$SECTION_JQ" --arg section Approach --arg story '' "$d"
  [ "$status" -eq 0 ]; [ -z "$output" ]
  run jq -nRrs -f "$SECTION_JQ" --arg section Approach --arg story '' --arg probe '' "$d"
  [ "$status" -eq 0 ]; [ -z "$output" ]
  # With it: exit 6, and stderr is exactly the one fixed line.
  run jq -nRrs -f "$SECTION_JQ" --arg section Approach --arg story '' --arg probe mention "$d"
  [ "$status" -eq 6 ]; [ "$output" = "$DIAG" ]
  [ "$(jq -nRrs -f "$SECTION_JQ" --arg section Approach --arg story '' --arg probe mention "$d" 2>&1 >/dev/null)" = "$DIAG" ]
  [ -z "$(jq -nRrs -f "$SECTION_JQ" --arg section Approach --arg story '' --arg probe mention "$d" 2>/dev/null)" ]
  # The rule follows --arg section; a placed section reads the same either way.
  run jq -nRrs -f "$SECTION_JQ" --arg section Goal --arg story '' --arg probe mention "$(ghdoc $'**Goal:** g\n## Approach\nx')"
  [ "$status" -eq 6 ]; [ "$output" = 'item-section.jq: the description mentions `goal` but holds no readable goal section' ]
  d="$(azdo '<p><b>Approach</b></p><h2>Approach</h2><p>the plan</p>')"
  [ "$(jq -nRrs -f "$SECTION_JQ" --arg section Approach --arg story '' --arg probe mention "$d")" = 'the plan' ]
  [ "$(jq -nRrs -f "$SECTION_JQ" --arg section Approach --arg story '' "$d")" = 'the plan' ]
  # A placed but blank section is never tested: exit 0, no output, as without the arg.
  for d in "$(azdo '<p>our approach</p><h2>Approach</h2><p>&nbsp;</p>')" "$(ghdoc $'approach\n## Approach\n \n')"; do
    run jq -nRrs -f "$SECTION_JQ" --arg section Approach --arg story '' --arg probe mention "$d"
    [ "$status" -eq 0 ]; [ -z "$output" ]
  done
  # Exit 5 stays exit 5 with the arg; any other value -- the old `labels` too -- or a
  # section name that is not plain is exit 5 with fixed text.
  run jq -nRrs -f "$SECTION_JQ" --arg section Approach --arg story '' --arg probe mention "$(ghdoc 'Intro <h2>Approach</h2><p>p</p>')"
  [ "$status" -eq 5 ]
  for p in labels MENTION 'mention ' x; do
    run jq -nRrs -f "$SECTION_JQ" --arg section Approach --arg story '' --arg probe "$p" "$(ghdoc 'approach')"
    [ "$status" -eq 5 ]
    [ "$output" = 'jq: error (at <unknown>): item-section.jq: --arg probe takes only mention, with a plain section name' ]
  done
  run jq -nRrs -f "$SECTION_JQ" --arg section 'appr.*' --arg story '' --arg probe mention "$(ghdoc 'approach')"
  [ "$status" -eq 5 ]
  p="$BATS_TEST_TMPDIR/huge.json"
  head -c 270000 /dev/zero | tr '\0' a >"$BATS_TEST_TMPDIR/fill"
  jq -n --rawfile a "$BATS_TEST_TMPDIR/fill" '{body: ("approach\n" + $a)}' >"$p"
  run jq -nRrs -f "$SECTION_JQ" --arg section Approach --arg story '' --arg probe mention "$p"
  [ "$status" -eq 5 ]
  # One set of invisible code points: `dropped` is untrusted-block.jq's, verbatim.
  # Each extraction is asserted on its own line: an empty one fails the test.
  d="$(awk '/^def dropped:/,/;$/' "$SECTION_JQ")"
  [ -n "$d" ]
  p="$(awk '/^def dropped:/,/;$/' "$UNTRUSTED_JQ")"
  [ -n "$p" ]
  [ "$d" = "$p" ]
  # The label probe is gone: its tokenizer, renderer and matcher.
  ! grep -qE 'html_tokens_q|probe_render|probe_break|skip_h2|md_probe_text|labelled\(|probe_hit|tag_start' "$SECTION_JQ" || false
  ! grep -qE 'probe labels|closed set of rendered-line|probe shares' "$SECTION_JQ" "$DRAIN" || false
  # The header states the rule, its polarity, that every mention is a hit, who
  # applies the remedy, the residuals and the cost -- read with its `# ` prefixes
  # removed and whitespace folded.
  d="$(awk '/^# Mention mode/ { f = 1 } f && !/^#/ { exit } f { sub(/^# ?/, ""); print }' "$SECTION_JQ" | tr -s '[:space:]' ' ')"
  [ -n "$d" ]
  grep -qF 'Mention mode (--arg probe mention; drain SKILL.md § 1 and § 2c pass it). A description is accepted when it places a <section> section or does not mention the word' <<<"$d"
  grep -qF 'and never tested; a blank one is "no Approach" as before. Only when NO section heading is placed' <<<"$d"
  grep -qF 'EVERY mention without a placed section is a hit, on purpose: prose (`our approach is`), code, a fence, a code span, an attribute value, <pre>, the word inside a longer word (`approaches`, `approach_v2`), and in board mode an HTML comment.' <<<"$d"
  grep -qF "The remedy for a false stop is the item author's or the operator's, never the drain's — the drain does not edit the item or frame its text by hand; it stops, and releases a claimed item (drain SKILL.md § 3): add a placed section, or reword." <<<"$d"
  grep -qF 'Residuals, NOT hits: a placed but blank section is "no Approach" as before (AB#822), even when the plan is written elsewhere in the description — a write-time lint that would catch it is tracked as AB#867;' <<<"$d"
  grep -qF "named entities named_entity's table (below) does not decode (\`&shy;\`), numeric character references without \`;\` or with more than 7 decimal or 6 hex digits (\`&#65pproach\`, \`&#00000065;pproach\` — HTML descriptions only: CommonMark shows them literally), bidi-reversed text (U+202E then the letters reversed, \`<bdo dir=\"rtl\">\`)" <<<"$d"
  grep -qF '(`App<b>roach</b>`, a comment inside the word), in file mode only text inside an HTML comment' <<<"$d"
  grep -qF 'and a placed heading a reader cannot see — after an unclosed `<!--` (AB#834) or inside an attribute value (SR-24, AB#827) — whose section is placed (blank), so nothing is tested.' <<<"$d"
  grep -qF "Without the arg the cost is about base's: an entity-dense placed section costs up to about 0.3 s more" <<<"$d"
  grep -qF 'it added at most 2.4 s on jq 1.6 and 2.8 s on jq 1.7.1 per run' <<<"$d"
  ! grep -qE 'within 0\.06 s|the table above|is where a blank section is caught' "$SECTION_JQ" "$DRAIN" || false
  ! grep -qiE 'blank placed heading|a placed one with no text' "$SECTION_JQ" || false
  # The deferral breadcrumbs.
  grep -qE '^# DEFERRED: AB#834 \(.*SR-9\)$' "$SECTION_JQ"
  grep -qxF '# DEFERRED: AB#827 (SR-24)' "$SECTION_JQ"
  grep -qxF '    # DEFERRED: AB#827 (SR-25)' "$SECTION_JQ"
  grep -qxF '    # DEFERRED: AB#827 (R21)' "$SECTION_JQ"
  grep -qxF '# DEFERRED: AB#827 (SR-6, SR-7, R15, SR-13, SR-14)' "$SECTION_JQ"
  [ "$(grep -A1 -xF '# DEFERRED: AB#827 (SR-6, SR-7, R15, SR-13, SR-14)' "$SECTION_JQ" | tail -1)" = 'def mentions($name):' ]
}

@test "AB886 § 1 and § 2c run the same read, and the prose states the rule, its false stops and remedy, and its residuals" {
  local c1 c2 s1 s2 s
  c1="$(sed -n '/^set -o pipefail$/,/^esac$/p' <<<"$B1")"
  c2="$(sed -n '/^set -o pipefail$/,/^esac$/p' <<<"$B2")"
  [ -n "$c1" ]
  [ -n "$c2" ]
  [ "$c1" = "$c2" ]
  grep -qF -- '--arg probe mention "$doc")" || rc=$?' <<<"$c1"
  # The exit-6 line: fixed text, a fixed remedy, `$id` the only variable.
  grep -qxF "  6) echo \"[drain] \$id: the item's description mentions an Approach, but no Approach section could be read — STOP (the author or operator adds a placed Approach section, or rewords)\"; exit 1 ;;" <<<"$c1"
  grep -qxF "  *) echo \"[drain] \$id: the item's Approach could not be read — STOP\"; exit 1 ;;" <<<"$c1"
  # One jq read per block.
  [ "$(grep -c 'jq ' <<<"$c1")" -eq 1 ]
  # Empty assignments written out (shellcheck SC1007).
  grep -qxF "approach='' doc='' story=''" <<<"$c1"
  s1="$(section "$DRAIN" '^## 1\. ' '^## ')"
  s2="$(section "$DRAIN" '^### 2c\. ' '^###? ')"
  grep -qF '**So is a description that mentions an Approach but places no Approach section**: the block runs the filter with `--arg probe mention` — one read' <<<"$s1"
  grep -qF 'A description is accepted when it places an Approach section or does not mention the word (allowlist polarity, `refine` § 1): only when the filter places NO Approach section does it test the description it read' <<<"$s1"
  grep -qF "in file mode the Story's own block — for the word \`approach\` in any case" <<<"$s1"
  grep -qF "a hit is the filter's exit **6**, a failed read like exit 5" <<<"$s1"
  # The read runs for every candidate item at the gate; only the display is defect-only.
  grep -qF "**Every candidate item's Approach is read at this gate** — every item, defect or not, whatever its class or \`Routing\`: the block under the next bullet runs once per candidate item" <<<"$s1"
  grep -qF 'So a failed read, exit 6 included, names the item and STOPs here, before the plan is approved and before any claim, never first at § 2c' <<<"$s1"
  grep -qF 'Only the root-cause display after the read is defect-only' <<<"$s1"
  # ... and "the next bullet" is the one that holds the block.
  s="$(grep -E '^- ' "$DRAIN" | grep -A1 -F "Every candidate item's Approach is read at this gate" | sed -n 2p)"
  [[ $s == '- **Every defect item shows its root-cause line** — '* ]]
  grep -qF 'Every mention is a hit on purpose — a sentence (`our approach is`), code, an attribute value, `approaches`, and in board mode an HTML comment — so an item with no plan in it can STOP' <<<"$s1"
  grep -qF "The remedy — the item's author's or the operator's, never the drain's: the drain does not edit the item or frame its text by hand; it STOPs, and releases a claimed item (§ 3) — is to add a placed Approach section (\`<h2>Approach</h2>\` on an HTML description, \`## Approach\` in markdown, the Story's \`#### Approach\` heading in file mode), or to reword" <<<"$s1"
  grep -qF 'A placed section is never tested: a placed but blank section is "no Approach" as before (AB#822), even when the plan is written elsewhere in the description — a write-time lint that would catch it is tracked as AB#867' <<<"$s1"
  grep -qF "That, a look-alike letter, an invisible code point outside that set, a named entity the filter does not decode, a numeric reference without \`;\` or with more than 7 decimal or 6 hex digits (HTML descriptions only — CommonMark shows those literally), bidi-reversed text, the word split by markup (\`App<b>roach</b>\`), in file mode text inside an HTML comment (not tested there), and a placed heading a reader cannot see (after an unclosed \`<!--\`, or inside an attribute value) are the residuals \`item-section.jq\`'s header lists" <<<"$s1"
  # The base sentence stays: no section and a blank one are both no Approach.
  grep -qF 'No section and a blank one are the same answer, no Approach' <<<"$s1"
  ! grep -qiE 'blank placed heading|add or fill' <<<"$s1$s2" || false
  # No claim about fences, code spans, tags or renderers is left.
  ! grep -qiE 'cannot trip it|rendered-line|its own rendering|tag renderer|cut at its first backtick' <<<"$s1$s2" || false
  grep -qF '"No Approach" means a placed but blank Approach section — as before (AB#822), never tested — or no placed Approach section **and** no mention of the word in the description (§ 1)' <<<"$s2"
  grep -qF 'that places no Approach section but mentions the word is exit 6, a failed read here as at § 1, named and STOPped, never dispatched as `none`' <<<"$s2"
  grep -qF '§ 1 read every candidate item, so an exit 6 here — typically a description edited since — is a single blocked item, released under § 3 while the other tracks continue, never a systemic stop' <<<"$s2"
  grep -qF 'a Bug that keeps its content in Repro Steps, an item that places no Approach section and never mentions the word — is no STOP' <<<"$s2"
  ! grep -qF 'an older Story' <<<"$s2" || false
  # The § 2c sentences ab-822 pins stay true and present.
  grep -qF 'is no STOP: it dispatches with the fixed text `none` in the field' <<<"$s2"
  grep -qF 'Only a failed read or a failed build is a STOP, never a dispatch with an unframed or empty field' <<<"$s2"
}

@test "AB886 refine § 1: a gate over a consumed format names the consumer and its version and chooses allowlist polarity" {
  local sec
  sec="$(section "$REFINE" '^## 1\. ' '^## ')"
  [ -n "$sec" ]
  grep -qF '**A gate over a format another tool consumes names that consumer, and accepts a closed set.**' <<<"$sec"
  grep -qF "Authoring the delivery item is part of this pass too, and a gate Story's Approach is where its polarity is decided" <<<"$sec"
  grep -qF 'names that consumer and its version in its Approach, and chooses **allowlist polarity**' <<<"$sec"
  grep -qF 'the gate accepts a closed set of shapes and fails on the rest' <<<"$sec"
  grep -qF 'A denylist (reject the bad shapes, pass everything else) is acceptable only when the Approach enumerates the consumer'"'"'s input routes and cites where each is documented' <<<"$sec"
  grep -qF "(Observed: AB#662's heading gate, checked against a CommonMark emulator, took six commits: fix rounds 2–5 and a test fix, the gate-bypass class re-raised in rounds 2–5" <<<"$sec"
  ! grep -qF 'five fix rounds' "$REFINE" || false
  grep -qF "AB#663's two-key denylist was replaced by a top-level allowlist after two bypasses (SR-7, SR-8).)" <<<"$sec"
  grep -qF "AB#886's own first design was another case: a probe for label shapes in its own rendering of HTML and markdown was replaced by an allowlist, a placed section or no mention of the word." <<<"$sec"
  ! grep -qF 'two past the cap' "$REFINE" || false
  ! grep -qF 'runtime-confirmed' "$REFINE" || false
  ! grep -qF 'six review rounds' "$REFINE" || false
  # It moved: § 2 is the trust-boundary split only.
  ! grep -qF 'A gate over a format another tool consumes' <<<"$(section "$REFINE" '^## 2\. ' '^## ')" || false
}
