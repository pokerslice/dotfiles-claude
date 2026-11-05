#!/usr/bin/env bats
# AB886 -- retro mechanisms from the AB#822/662/663 batches.
#
# Two process steps, each pinned where the drain or /refine reads it:
#   1. /refine § 1: a Story that adds a gate over a format another tool consumes
#      names that consumer and its version in its Approach and chooses allowlist
#      polarity; a denylist only with the consumer's input routes enumerated and
#      cited (AB#662, AB#663);
#   2. drain § 1 and § 2c: references/item-section.jq runs in probe mode
#      (--arg probe labels). When it places no Approach section, or a blank one,
#      it tests its own rendering of the item -- the probe shares the extractor's
#      comment, entity, record and fence handling and has its own tag renderer --
#      for an Approach label, a closed set of rendered-line shapes, and exits 6;
#      the block names the item and STOPs instead of dispatching `none` (AB#663's
#      `<p><b>` sections). Item text never reaches a command line and nothing of
#      it is echoed back.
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
# and the invisible / line-breaking code points as UTF-8 bytes (bash 3.2 has no \u).
setup() {
  B1="$(doc_block "$DRAIN" '^- [*][*]Every defect item shows its root-cause line[*][*]' 1)"
  B2="$(doc_block "$DRAIN" "^The item's Approach is item text too" 1)"
  PORT="$BATS_TEST_TMPDIR/port.sh"
  printf '%s\n' '[ "$1" = get_item ] || exit 64' 'cat "$DOC"' >"$PORT"
  ZWSP="$(printf '\342\200\213')"; RLO="$(printf '\342\200\256')"; SHY="$(printf '\302\255')"
  BOM="$(printf '\357\273\277')"; LS="$(printf '\342\200\250')"; NEL="$(printf '\302\205')"
  NBSP="$(printf '\302\240')"; TAGA="$(printf '\363\240\201\201')"     # U+E0041, the tag block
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
DIAG='item-section.jq: the document holds the label `approach` where this filter cannot place it'
STOP='[drain] 886: the item names an Approach the extractor cannot place — STOP'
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

@test "AB886 approach § 2c: Azure DevOps HTML labels the extractor cannot place STOP -- headings, emphasis, cells, entities, invisibles, comments" {
  [ -n "$B2" ]
  stops azdo '<p><b>Goal</b></p><p>g</p><p><b>Approach</b></p><p>the real plan</p><p><b>Target files</b></p><p>t</p>' \
    '<p><strong>Approach:</strong> the plan</p>' '<div><B style="x"> approach&nbsp;</B></div><div>plan</div>' \
    '<p><b>APPROACH</b>:</p><p>plan</p>' '<h2>Goal</h2><p>g</p><p>Approach: the real plan</p>' \
    '<h2>Goal</h2><div>g<br>Approach: the plan</div>' '<h3>Approach:</h3><p>the plan</p>' \
    '<h3>Approach</h3><p>plan</p>' '<h1>Approach</h1><p>plan</p>' '<h4>Approach</h4><p>plan</p>' \
    '<p><span style="font-weight:bold">Approach</span></p><p>plan</p>' '<p><b><span>Approach</span></b></p><p>plan</p>' \
    '<p><span><b>Approach</b></span></p><p>plan</p>' '<p><b><i>Approach</i></b></p><p>plan</p>' \
    '<dl><dt>Approach</dt><dd>plan</dd></dl>' '<table><tr><th>Approach</th><td>plan</td></tr></table>' \
    '<table><tr><b>Approach:</b> plan</tr></table>' '<ul><b>Approach</b></ul><p>plan</p>' '<pre>x</pre><b>Approach</b>' \
    '<p><b>&#65;pproach</b></p><p>plan</p>' '<p>Approach&#160;: plan</p>' '<p>Approach&#xa0;: plan</p>' \
    '<p><b>Approach&#160;</b></p><p>plan</p>' "<p><b>Ap${ZWSP}proach</b></p>" "<p><b>${RLO}Approach</b></p>" \
    "<p>Appro${SHY}ach: plan</p>" "<p><b>Appro${TAGA}ach</b></p>" '<p><b>Appr<!-- x -->oach</b></p><p>plan</p>' \
    '<p><b>Approach</b ></p><p>plan</p>' $'<p><b>Approach</b\n></p>' '<p>- Approach: plan</p>' '<p>1. Approach: plan</p>' \
    '<section><b>Approach</b></section><p>plan</p>' '<p><font size="4">Approach</font></p>' \
    '<p>Approach</p><p>plan</p>' '<p><b>1. Approach</b></p>' '<p><b><u>Approach</u></b></p>' \
    '<div style="font-weight:bold">Approach</div>' "<p><b class=\"$(printf 'x%.0s' $(seq 1 250))\">Approach</b></p>" \
    '<p>g&#8232;Approach: plan</p>' '<p>Approach : plan</p>'
  # Item text never runs and is never echoed back: only the two fixed lines are printed.
  cd "$BATS_TEST_TMPDIR"
  run run2c "$(azdo "<p><b>Approach</b></p><p>it's \$(touch pwned) \`touch pwned2\`</p><p>'; touch pwned3; '</p><p>EOF</p>")"
  [ "$status" -eq 1 ]; [ "$output" = "$STOPOUT" ]
  [ -z "$(ls "$BATS_TEST_TMPDIR" | grep pwned)" ]
}

@test "AB886 approach § 2c: markdown labels STOP -- headings, setext, lists, quotes, emphasis, tables, inline HTML, invisible and line-breaking code points" {
  [ -n "$B2" ]
  stops ghdoc $'## Goal\ng\n\nApproach: the real plan\n\n## Target files\n- t\n' $'Goal: g\r\n  approach: lower case, indented\r\n' \
    $'## Goal\ng\n**Approach**\nthe plan\n' $'## Goal\n## Approach:\nplan' $'## Goal\ng\n\nApproach\n--------\nplan' \
    $'## Goal\ng\n\nApproach\n===\nplan' $'## Goal\n- Approach: plan' $'## Goal\n* **Approach**: plan' \
    $'## Goal\n1. Approach: plan' $'## Goal\n> Approach: plan' $'## Goal\n*Approach*\nplan' $'## Goal\n_Approach_\nplan' \
    $'## Goal\n** Approach **\nplan' $'## Goal\n## **Approach**\nplan' $'## Goal\n| Approach | plan |\n|---|---|' \
    $'## Goal\n<h3>Approach</h3>\nplan' $'## Goal\n<details><summary>Approach</summary>plan</details>' \
    $'## Goal\n&#65;pproach: plan' $'## Goal\n```\nx\n```\nApproach: plan' \
    "## Goal"$'\n'"${BOM}Approach: plan" "## Goal"$'\n'"${ZWSP}Approach: plan" "## Goal"$'\n'"Approach${NBSP}: plan" \
    "## Goal"$'\n'"g${LS}Approach: plan" "## Goal"$'\n'"g${NEL}Approach: plan" $'## Goal\ng\vApproach: plan' \
    $'## Goal\ng\fApproach: plan' $'<!-- issue template -->\n## Goal\ng\n\n**Approach**\nplan'
  # The mock board's description is read the same way.
  stops mockdoc $'## Goal\ng\n\n**Approach:** plan'
}

@test "AB886 approach § 2c: no label stays none -- sentences, fenced, commented, <pre>/<code> and attribute text, other fields; a placed Approach is framed; the boundary is pinned both ways" {
  local d
  [ -n "$B2" ]
  # Placed by the extractor: framed, unchanged, never probed.
  run run2c "$(azdo '<h2>Goal</h2><p>g</p><h2>Approach</h2><p>the plan</p>')"
  [ "$status" -eq 0 ]; [ "$output" = $'<<<UNTRUSTED\n| the plan\nUNTRUSTED>>>' ]
  run run2c "$(ghdoc $'## Approach\nthe plan\n')"
  [ "$status" -eq 0 ]; [ "$output" = $'<<<UNTRUSTED\n| the plan\nUNTRUSTED>>>' ]
  # A placed but blank Approach is no Approach -- its own heading is never the label
  # (CR14: the rest of the document is probed; the round-3 test pins that half).
  nones azdo '<h2>Approach</h2><p>&nbsp;</p>' '<h2>Approach</h2><p>&nbsp;</p><h2>Verify</h2><p>v</p>'
  nones ghdoc $'## Approach\n\n## Target files\n- t\n'
  # Prose that only uses the word, and text that never renders as a line of its own.
  nones azdo '<h2>Goal</h2><p>g</p><h2>Target files</h2><p>t</p>' \
    '<p>Our approach: careful. We take a <b>different approach</b> here.</p>' \
    '<p>see the <b>approach</b> section of AB#1</p>' '<p>We need a <strong>Approach:</strong> mid-sentence</p>' \
    '<p>Approach and Verify are both missing</p>' $'<p>We take a different\napproach: careful</p>' \
    '<p>x</p><!-- <p><b>Approach</b></p> -->' '<p><a title="<p>Approach: x">link</a></p>' \
    $'<h2>Goal</h2><pre><code>deploy:\n  approach: canary\n</code></pre>' '<p><code>Approach:</code> x</p>' \
    '<p>&lt;b&gt;Approach&lt;/b&gt;</p>' '<p><b>Approaches</b></p>' '<p><b>Implementation approach</b></p>'
  nones ghdoc $'## Goal\nThe approach: keep it small.\nA new approach is needed -> Approach: later.\n' \
    $'## Goal\nApproach and Verify are both missing.' $'## Goal\n```yaml\napproach: canary\n```' \
    $'## Goal\n~~~\n## x\nApproach: fenced\n~~~' $'## Goal\n`approach: x`' $'## Goal\n<!--\nApproach: fill in\n-->' \
    $'## Goal\n## The approach\nx'
  # The boundary, pinned (R8): shapes outside the closed set read as no Approach --
  # a dash separator, a heading with more words, a look-alike letter or colon, and
  # &shy;, which the extractor's named-entity table does not decode.
  nones azdo '<p>Approach - plan</p>' '<p>Approach &mdash; plan</p>' "<p>$(printf '\320\220')pproach: plan</p>" \
    "<p>Approach$(printf '\357\274\232') plan</p>" '<p><b>Appro&shy;ach</b></p>'
  nones ghdoc $'## Goal\n## Approach (draft)\nplan' $'## Goal\nApproach — plan'
  # ...and rendered lines that ARE the closed set STOP even where a reader may not
  # mean a label: a paragraph that opens with `approach:`, and an indented code
  # block (which the extractor does not model either). Fail closed.
  stops azdo '<h2>Goal</h2><p>We need an</p><p>approach: either A or B.</p>'
  stops ghdoc $'## Goal\ng\n\n    ## Approach\nplan'
  # A label in any field but the description is not read: title, Repro Steps, comments.
  d="$BATS_TEST_TMPDIR/fields.json"
  jq -n '{id: 886, fields: {"System.Title": "Approach: x", "System.Description": "<p>g</p>",
          "Microsoft.VSTS.TCM.ReproSteps": "<p><b>Approach</b></p>"}, comments: [{text: "Approach: x"}]}' >"$d"
  run run2c "$d"
  [ "$status" -eq 0 ]; [ "$output" = none ]
  jq -n '{number: 886, title: "Approach: x", body: "## Goal\ng", comments: [{body: "**Approach**"}]}' >"$d"
  run run2c "$d"
  [ "$status" -eq 0 ]; [ "$output" = none ]
}

@test "AB886 § 2c round 3: no stray '<', open tag, open quote, open <code>/<pre>, tag-led body or blank placed section hides a label -- each pinned with its control" {
  [ -n "$B2" ]
  # R10, SR-4, CR12 -- markdown tags are line-bounded: a `<` whose tag has not closed
  # by the end of its line is text, and an open quote ends there too.
  stops ghdoc $'## Goal\nEnsure a<b holds.\n\nApproach: plan' $'## Goal\nEnsure a<b holds.\n\n**Approach**\nplan' \
    $'Latency should be <half of now.\n\n**Approach**\n\nUse a cache -> done.' $'x <y\nApproach:\nplan' \
    $'See <a href="x\n\n**Approach**\n\nplan' $'Intro <span title="x\n**Approach**\nThe plan'
  nones ghdoc $'## Goal\nEnsure a<b holds.\n\nOur approach: plan' $'See <a href="x\n\nOur approach: plan'
  # ...while a real multi-line <pre>/<code> block in markdown still hides its text,
  # up to a blank line (where CommonMark ends an HTML block).
  stops ghdoc $'Wrap output in <pre> tags.\n\n**Approach**\nthe real plan' \
    $'Use the <code> element here.\n\n**Approach**\n\nplan' $'## Goal\n<pre>\nx\n\nApproach: plan\n</pre>'
  nones ghdoc $'## Goal\n<pre>\nx\napproach: canary\n</pre>' $'Use the <code> element here.\n**Approach**\nplan'
  # HTML: any ASCII whitespace before a quoted value; an unterminated quote is read
  # again as no quote, never the rest of the document (SR-4, CR12).
  stops azdo '<p class="x>g</p><p><b>Approach</b></p>' '<p title=  "a>b"><b>Approach</b></p>' \
    $'<p title=\t"a>b"><b>Approach</b></p>' $'<p title=\n"a>b"><b>Approach</b></p>' '<p title=a="b>Approach</p><p>plan</p>'
  nones azdo '<p title="<b>Approach</b>">x</p>' '<p title=  "<b>Approach</b>">x</p>'
  # R11, CR11 -- <pre>/<code> depth: reset by any other block-level tag but <br>,
  # never opened by `<code/>` or `<pre/>`, a stray end tag is nothing; balanced
  # spans still hide.
  stops azdo '<p><code>x</p><p><b>Approach</b></p>' '<p>g</p><p><code>x</p><p><b>Approach</b></p><p>the real plan</p>' \
    '<p><code/></p><p><b>Approach</b></p>' '<p><pre/></p><p><b>Approach</b></p>' '<pre>x<p><b>Approach</b></p>' \
    '<code>x<p><b>Approach</b></p>' '</code></code>Approach'
  nones azdo '<p><code>x<b>Approach</b></code></p>' '<pre>x<br>Approach:</pre>' $'<pre>x\n<b>Approach</b></pre>' \
    '<code></code><code>Approach</code>'
  # R12, SR-5, CR9 -- a GitHub or mock body that opens with a tag is read as
  # markdown too; either reading's label STOPs.
  stops ghdoc $'<div align="center">logo</div>\n\n## Goal\ng\n\n**Approach**\nplan' $'<img src=x>\n## Goal\ng\n\nApproach: plan' \
    $'<h2>Goal</h2><p>g</p>\n\nApproach\n\nThe plan' $'<b>Approach</b>\nplan'
  stops mockdoc $'<p align="center"><img src="x"></p>\n\n**Approach**\n\nThe plan'
  # ...and an Azure DevOps field that holds markdown (opens with no tag) is read
  # both ways, as round 2 read it.
  stops azdo $'## Goal\ng\n\nApproach\n-------\nplan' $'## Goal\ng\n- **Approach**: x' $'## Goal\ng\n\n**Approach** the plan'
  nones azdo $'## Goal\ng\n\nOur approach: plan'
  nones ghdoc $'<div align="center">logo</div>\n\n## Goal\ng\n\n**Approaches**\nplan' $'<img src=x>\n## Goal\ng\n\nOur approach: plan'
  # CR10 -- the name as the line's first emphasis run, text after it on the line.
  # Told by the emphasis boundary alone, so a sentence that opens with the bold
  # word STOPs too: telling the two apart takes a word list. Fail closed.
  stops azdo '<p><b>Approach</b> the plan continues</p>' '<p><strong>Approach</strong>&nbsp;We will do X</p>' \
    '<p><b>Approach</b> &mdash; do X</p>' '<p><em>Approach:</em> do X</p>' '<p><i>Approach</i> do X</p>' \
    '<p><b>Approach</b> and <b>Verify</b> are both missing</p>'
  stops ghdoc $'## Goal\n**Approach** the plan continues' $'## Goal\n__Approach__ do X' $'## Goal\n**Approach** — plan' \
    $'## Goal\n* **Approach** plan' $'## Goal\n**Approach** and **Verify** are both missing.'
  nones azdo '<p>Approach the plan continues</p>' '<p>The <b>Approach</b> continues</p>' '<p><u>Approach</u> x</p>' \
    '<p><b>Approaches</b> vary</p>'
  nones ghdoc $'## Goal\nApproach the plan continues' $'## Goal\nThe **Approach** continues' $'## Goal\n* Approach the plan'
  # CR14 -- a blank placed section is probed, its own heading set aside; a
  # non-blank one never is.
  stops azdo '<h2>Approach</h2><p>&nbsp;</p><h2>Verify</h2><p><b>Approach</b></p>'
  stops ghdoc $'## Approach\n\n## Verify\n**Approach**\nplan' $'<h2>Approach</h2><p>&nbsp;</p><h2>Verify</h2>\n\n**Approach**\nplan'
  nones ghdoc $'## Approach\n\n## Verify\nv' $'<h2>Approach</h2><p>&nbsp;</p><h2>Verify</h2>\n\nv'
  run run2c "$(azdo '<h2>Approach</h2><p>the plan</p><p><b>Approach</b></p>')"
  [ "$status" -eq 0 ]; [ "$output" = $'<<<UNTRUSTED\n| the plan\n| \n| Approach\nUNTRUSTED>>>' ]
  # CR15 -- a table cell splits at a `|` no backslash escapes.
  nones ghdoc $'## Goal\n| a \\| Approach | b |'
  stops ghdoc $'## Goal\n| a | Approach | b |'
  # R16 residuals -- shapes outside the closed set read as no Approach...
  nones ghdoc $'## Goal\n- [ ] Approach: x' $'## Goal\nGoal | Approach\n--- | ---\nx | y' $'## Goal\n**Approach (draft)**\nplan' \
    $'## Goal\n\360\237\216\257 Approach: plan' $'## Goal\na. Approach: plan' $'## Goal\n2.1 Approach: plan' \
    $'## Goal\nApproach. plan'
  nones azdo '<h2>Approach and notes</h2><p>x</p>'
  # ...and over-matches STOP where a reader may see no label: a wrapped markdown
  # line that opens `approach:`, tab-indented code, <style>/<script>/<textarea>
  # text, a table header cell, a code span or a tag that spans lines, markdown
  # after a `<!--` that never closes (the extractor reads it as text), a literal
  # `*` in HTML text. Fail closed.
  stops ghdoc $'## Goal\nWe take a different\napproach: careful' $'## Goal\n\tApproach: x' \
    $'## Goal\n<style>\nApproach:\n</style>' $'## Goal\n<script>\nApproach:\n</script>' \
    $'## Goal\n<textarea>\nApproach:\n</textarea>' $'## Goal\n| Approach | Pros |\n|---|---|\n| a | b |' \
    $'## Goal\n`code\n**Approach**\nend`' $'See <a title="x\n**Approach**">y</a>' \
    $'## Goal\ng\n\n<!-- open\nApproach: x\nstill open'
  stops azdo '<p>**Approach** the plan</p>'
}

@test "AB886 root cause § 1: an Approach the extractor cannot place STOPs before the gate; no label stays 'root cause: not labelled'" {
  local d
  [ -n "$B1" ]
  for d in "$(azdo '<p><b>Approach</b></p><p>Root cause: Hypothesis: not reproduced — x</p>')" \
           "$(azdo '<h3>Approach</h3><p>Root cause: Hypothesis: not reproduced — x</p>')" \
           "$(ghdoc $'Approach: Root cause: Hypothesis: not reproduced — x\n')" \
           "$(azdo '<p><b>Approach</b> Root cause: Hypothesis: not reproduced — x</p>')" \
           "$(azdo '<h2>Approach</h2><p>&nbsp;</p><h2>Verify</h2><p><b>Approach</b></p>')"; do
    run run1 "$d"
    [ "$status" -eq 1 ]; [ "$output" = "$STOPOUT" ]
  done
  for d in "$(azdo '<h2>Goal</h2><p>g</p>')" "$(ghdoc $'## Goal\nThe approach: small.\n')" \
           "$(azdo '<p>Approach and Verify are both missing</p>')" "$(azdo '<h2>Approach</h2><p>&nbsp;</p>')"; do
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
}

@test "AB886 file mode: the probe reads story_block's fence-aware block -- its own label STOPs, a fenced decoy or another Story's label never does" {
  local blk id
  mkdir -p "$BATS_TEST_TMPDIR/fm/docs"; cd "$BATS_TEST_TMPDIR/fm"
  # 885: a label; 886: a placed blank Approach; 887: a bold label; 888: a fenced
  # `##` line before its label (fmA); 889: a decoy 890 heading and label inside
  # its fence (fmC/fmD), while 890 itself has none; 891: `#### Approach:` (fmE);
  # 892: a list label (fmF); 893: a comment in its heading (fmG); 894: a fenced
  # YAML `approach:` only (fmB); 895: a fenced `# comment`, then a label; 896: a
  # blank `#### Approach`, then a bold label further down its block (CR14).
  printf '%s\n' '### [New] STORY-885: other' 'Approach: belongs to 885' '' \
    '### [New] STORY-886: x' '' '#### Approach' '<!-- The implementation plan. -->' '' '#### Verify' '`bats f.bats`' '' \
    '### [New] STORY-887: y' '**Approach**' 'belongs to 887' '' \
    '### [New] STORY-888: a' '' '~~~' '## x' '~~~' '' '**Approach**' 'plan' '' \
    '### [New] STORY-889: c' '~~~' '### [New] STORY-890: fake' 'Approach: x' '~~~' '' \
    '### [New] STORY-890: real' '' '#### Verify' 'bats f.bats' '' \
    '### [New] STORY-891: e' '' '#### Approach:' 'plan' '' \
    '### [New] STORY-892: f' '' '- Approach: plan' '' \
    '### [New] STORY-893<!-- c -->: g' '' '**Approach**' 'plan' '' \
    '### [New] STORY-894: b' '' '#### Verify' '~~~yaml' 'approach: canary' '~~~' '' \
    '### [New] STORY-895: h' '' '#### Verify' '```sh' '# a comment' '```' 'Approach: plan' '' \
    '### [New] STORY-896: i' '' '#### Approach' '' '#### Verify' 'v' '' '**Approach** the plan' >docs/exec-plan.md
  for id in 886 889 890 894; do
    run env HARNESS="$REPO_ROOT" mode=file id="$id" bash -c "$B1"
    [ "$status" -eq 0 ]; [ "$output" = 'root cause: not labelled' ]
    run env HARNESS="$REPO_ROOT" mode=file id="$id" bash -c "$B2"
    [ "$status" -eq 0 ]; [ "$output" = none ]
  done
  for id in 885 887 888 891 892 893 895 896; do
    for blk in "$B1" "$B2"; do
      run env HARNESS="$REPO_ROOT" mode=file id="$id" bash -c "$blk"
      [ "$status" -eq 1 ]
      [ "$output" = "$DIAG"$'\n'"[drain] $id: the item names an Approach the extractor cannot place — STOP" ]
    done
  done
}

@test "AB886 item-section.jq: probe mode is opt-in -- exit 6 only with --arg probe labels, every other answer unchanged; it drops what untrusted-block.jq drops" {
  local d p
  d="$(azdo '<p><b>Approach</b></p><p>plan</p>')"
  # Without the probe: the existing contract, no section and exit 0.
  run jq -nRrs -f "$SECTION_JQ" --arg section Approach --arg story '' "$d"
  [ "$status" -eq 0 ]; [ -z "$output" ]
  run jq -nRrs -f "$SECTION_JQ" --arg section Approach --arg story '' --arg probe labels "$d"
  [ "$status" -eq 6 ]; [ "$output" = "$DIAG" ]
  # The probe follows --arg section; a placed section reads the same either way.
  run jq -nRrs -f "$SECTION_JQ" --arg section Goal --arg story '' --arg probe labels "$(ghdoc $'**Goal:** g\n## Approach\nx')"
  [ "$status" -eq 6 ]; [ "$output" = 'item-section.jq: the document holds the label `goal` where this filter cannot place it' ]
  d="$(azdo '<p><b>Approach</b></p><h2>Approach</h2><p>the plan</p>')"
  [ "$(jq -nRrs -f "$SECTION_JQ" --arg section Approach --arg story '' --arg probe labels "$d")" = 'the plan' ]
  [ "$(jq -nRrs -f "$SECTION_JQ" --arg section Approach --arg story '' "$d")" = 'the plan' ]
  # Exit 5 stays exit 5 in probe mode; an unknown probe is exit 5 too.
  run jq -nRrs -f "$SECTION_JQ" --arg section Approach --arg story '' --arg probe labels "$(ghdoc 'Intro <h2>Approach</h2><p>p</p>')"
  [ "$status" -eq 5 ]
  run jq -nRrs -f "$SECTION_JQ" --arg section Approach --arg story '' --arg probe other "$(ghdoc '**Approach**')"
  [ "$status" -eq 5 ]
  p="$BATS_TEST_TMPDIR/huge.json"
  head -c 270000 /dev/zero | tr '\0' a >"$BATS_TEST_TMPDIR/fill"
  jq -n --rawfile a "$BATS_TEST_TMPDIR/fill" '{body: ("**Approach**\n" + $a)}' >"$p"
  run jq -nRrs -f "$SECTION_JQ" --arg section Approach --arg story '' --arg probe labels "$p"
  [ "$status" -eq 5 ]
  # One set of invisible code points: the probe's `dropped` is untrusted-block.jq's, verbatim.
  d="$(awk '/^def dropped:/,/;$/' "$SECTION_JQ")"
  [ -n "$d" ] && [ "$d" = "$(awk '/^def dropped:/,/;$/' "$UNTRUSTED_JQ")" ]
  # The header documents exit 6 and the closed set; the deferral breadcrumbs stay.
  grep -qF '# Probe mode (--arg probe labels; drain SKILL.md § 1 and § 2c pass it).' "$SECTION_JQ"
  grep -qF "# a label it cannot place. The probe shares the extractor's comment, entity," "$SECTION_JQ"
  grep -qF '# record and fence handling and has its own tag renderer (html_tokens_q and' "$SECTION_JQ"
  grep -qF '# anything after it. The emphasis boundary is all that tells that shape' "$SECTION_JQ"
  grep -qF '# Residuals, read as no label: a task-list `- [ ] Approach:`, a pipe-less GFM' "$SECTION_JQ"
  grep -qF '# A label found is exit 6 — distinct from 5' "$SECTION_JQ"
  ! grep -qiE 'one parser|cannot disagree|agree on what is text' "$SECTION_JQ" "$DRAIN" || false
  grep -qE '^# DEFERRED: AB#834 \(.*SR-9\)$' "$SECTION_JQ"
  grep -qxF '# DEFERRED: AB#827 (SR-24)' "$SECTION_JQ"
  grep -qxF '    # DEFERRED: AB#827 (SR-25)' "$SECTION_JQ"
  grep -qxF '# DEFERRED: AB#827 (SR-6, SR-7, R14, R15, R21, CR13)' "$SECTION_JQ"
}

@test "AB886 § 1 and § 2c run the same read, and the prose says what the probe matches and that it is a failed read" {
  local c1 c2 s1 s2
  c1="$(sed -n '/^set -o pipefail$/,/^esac$/p' <<<"$B1")"
  c2="$(sed -n '/^set -o pipefail$/,/^esac$/p' <<<"$B2")"
  [ -n "$c1" ] && [ "$c1" = "$c2" ]
  grep -qF -- '--arg probe labels "$doc")" || rc=$?' <<<"$c1"
  grep -qxF '  6) echo "[drain] $id: the item names an Approach the extractor cannot place — STOP"; exit 1 ;;' <<<"$c1"
  # The round-1 second parser is gone: one jq read per block.
  [ "$(grep -c 'jq ' <<<"$c1")" -eq 1 ]
  # Empty assignments written out (shellcheck SC1007).
  grep -qxF "approach='' doc='' story=''" <<<"$c1"
  s1="$(section "$DRAIN" '^## 1\. ' '^## ')"
  s2="$(section "$DRAIN" '^### 2c\. ' '^###? ')"
  grep -qF '**So is an Approach the filter cannot place in any other shape**: the block runs the filter in its probe mode (`--arg probe labels`) — one read. When the filter places no Approach section, or a blank one, it tests its own rendering of the item for a label. The probe shares the extractor'"'"'s comment, entity, record and fence handling and has its own tag renderer' <<<"$s1"
  grep -qF 'markdown — every description but an Azure DevOps field that opens with a tag, so a GitHub or mock body that opens with a tag is read both ways —' <<<"$s1"
  grep -qF 'inline tags bounded by their line (a `<` whose tag has not closed by the end of its line is text)' <<<"$s1"
  grep -qF "in file mode only the Story's own block (\`story_block\`, fence-aware from the file's first line, so another Story's label never stops this one)" <<<"$s1"
  grep -qF 'a blank section'"'"'s own heading set aside' <<<"$s1"
  grep -qF 'It matches a **closed set of rendered-line shapes** (allowlist polarity, `refine` § 1)' <<<"$s1"
  grep -qF '(split at each `|` that no backslash escapes)' <<<"$s1"
  grep -qF 'is `Approach` alone (any case, an optional `:`) or begins `Approach:`' <<<"$s1"
  grep -qF 'opens with `Approach` (an optional `:`) as its first emphasis run — `**`, `__`, `*`, `_`, `<b>`, `<strong>`, `<i>`, `<em>` — whatever follows' <<<"$s1"
  grep -qF 'told by the emphasis boundary alone, so `**Approach** the plan continues` and `**Approach** and **Verify** are both missing` both STOP: telling them apart takes a word list, and the closed set fails closed instead' <<<"$s1"
  grep -qF "The format's consumer is the extractor itself" <<<"$s1"
  grep -qF 'text inside a fence, a single-line code span, a `<pre>` or `<code>` up to its end tag (or the next other block-level tag; in markdown, a blank line), an HTML comment or a quoted attribute value cannot trip it' <<<"$s1"
  grep -qF "A label found is the filter's exit **6** — a failed read like exit 5" <<<"$s1"
  grep -qF 'A sentence that only uses the word approach is no label and still reads as no Approach' <<<"$s1"
  grep -qF '`Approach — plan`, look-alike letters, `## Approach (draft)`, `**Approach (draft)**`, `<h2>Approach and notes</h2>`, a task-list `- [ ] Approach:`, a pipe-less GFM table row, an emoji before the name, `a.` or `2.1` markers, `Approach.`' <<<"$s1"
  grep -qF 'Some shapes STOP where a reader may see no label, failing closed: a wrapped markdown line that begins `approach:`, 4-space or tab indented code, text inside `<style>`, `<script>` or `<textarea>`, a table header cell, a code span or a markdown tag that spans lines, markdown after a `<!--` that never closes (the extractor reads it as text too), a literal `*` or `_` in HTML text' <<<"$s1"
  grep -qF 'the write-time lint is AB#867' <<<"$s1"
  grep -qF '"No Approach" means none in any shape the probe matches' <<<"$s2"
  grep -qF "found by \`item-section.jq\`'s probe mode over its own rendering when no Approach section, or only a blank one, is placed" <<<"$s2"
  grep -qF 'so fenced, commented and attribute text cannot trip it — is exit 6, a failed read here as at § 1, named and STOPped, never dispatched as `none`' <<<"$s2"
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
  grep -qF "(Observed: AB#662's heading gate, checked against a CommonMark emulator, took five fix rounds (six commits), the gate-bypass class re-raised in rounds 2–5" <<<"$sec"
  grep -qF "AB#663's two-key denylist was replaced by a top-level allowlist after two bypasses (SR-7, SR-8).)" <<<"$sec"
  ! grep -qF 'two past the cap' "$REFINE" || false
  ! grep -qF 'runtime-confirmed' "$REFINE" || false
  ! grep -qF 'six review rounds' "$REFINE" || false
  # It moved: § 2 is the trust-boundary split only.
  ! grep -qF 'A gate over a format another tool consumes' <<<"$(section "$REFINE" '^## 2\. ' '^## ')" || false
}
