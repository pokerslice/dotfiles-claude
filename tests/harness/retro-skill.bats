#!/usr/bin/env bats
#
# AB#945, spec pass — REQ-568, what /retro reports of a batch's cost.
#
# /retro is text an agent follows. The first three tests read the fixed parts of
# its contract: the ```retro output block and the commands it gives. The tests
# of § Cost further down run its blocks, which add the figures up, keep a gap a
# gap and print no record text. None can show that an agent running the skill
# runs the blocks or copies their lines. The ledger's own figures are tested in
# token-ledger.bats.

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd -P)"
  RETRO="${REPO_ROOT}/home/skills/retro/SKILL.md"
  LEDGER="${REPO_ROOT}/scripts/drain/token-ledger.sh"
}

# the ```retro output contract, without its fences
contract() {
  awk '/^```retro[ \t]*$/ { f = 1; next } f && /^```[ \t]*$/ { exit } f' "$RETRO"
}

# field <key regex> — a top-level field of the contract, with the lines under it
field() {
  contract | awk -v re="^(${1}):" '$0 ~ re { f = 1; print; next } f && /^[^ \t#]/ { exit } f'
}

cost_field() { field '[a-z_]*cost[a-z_]*'; }

# every command the skill gives that runs the token ledger: a line of a code
# block (continuations joined) or an inline code span
ledger_commands() {
  awk '/^[ \t]*```/ { f = !f; next }
       f { if (sub(/\\$/, "")) { held = held $0; next } print held $0; held = ""; next }
       { n = split($0, part, "`"); for (i = 2; i <= n; i += 2) print part[i] }' "$RETRO" \
    | grep -E 'token-ledger\.sh.*--session' || true
}

# @verifies REQ-568
@test "REQ-568: A completed delivery contributes its measures - the retro report states each item's cost in tokens, with its evidence" {
  cost="$(cost_field)"
  [ -n "$cost" ] || { echo "the retro output contract has no top-level cost field" >&2; return 1; }
  echo "$cost"
  grep -qiE '(^|[^a-z])items?([^a-z]|$)' <<<"$cost" || { echo "cost is not stated per item (delivery)" >&2; return 1; }
  grep -qi 'token' <<<"$cost" || { echo "cost does not say it is in tokens" >&2; return 1; }
  grep -qi 'evidence' <<<"$cost" || { echo "cost does not link to its evidence" >&2; return 1; }
}

# @verifies REQ-568
@test "REQ-568: A missing measure reads as a gap, not as a perfect score - the retro report's cost field can say gap" {
  cost="$(cost_field)"
  [ -n "$cost" ] || { echo "the retro output contract has no top-level cost field" >&2; return 1; }
  echo "$cost"
  grep -qiE '(^|[^a-z])gaps?([^a-z]|$)' <<<"$cost" || { echo "cost has no way to report a gap" >&2; return 1; }
}

# @verifies REQ-568
@test "REQ-568: The executor's own account of its quality is not counted - the retro takes cost from the token ledger and records the command as evidence" {
  cmds="$(ledger_commands)"
  [ -n "$cmds" ] || { echo "the retro skill gives no command that runs token-ledger.sh --session" >&2; return 1; }
  echo "$cmds"

  # the command is one the script takes: its flags are those of its own usage
  usage="$(bash "$LEDGER" --help 2>&1 || true)"
  [[ "$usage" == *"--session"* ]] || { echo "no usage from token-ledger.sh: $usage" >&2; return 1; }
  while IFS= read -r flag; do
    grep -qE -- "(^|[^a-z-])${flag}([^a-z-]|\$)" <<<"$usage" \
      || { echo "token-ledger.sh takes no ${flag}" >&2; return 1; }
  done < <(sed 's/.*token-ledger\.sh//' <<<"$cmds" | grep -oE -- '--[a-z][a-z-]*')

  # the report's evidence list has a line for it: yes|no and the command run
  grep -qE '^  [a-z_]*(cost|token|ledger)[a-z_]*: .*yes\|no' <<<"$(field evidence)" \
    || { echo "the retro's evidence list has no line for the token ledger" >&2; return 1; }

  # the command found above may be the contract's own wording: run the skill's
  # block, and check that a session record reaches the ledger script
  harness_setup
  cd "$BATS_TEST_TMPDIR"
  read_ledger SESSIONS=fake-a FROM=2000-01-01T00:00:00Z TO=2000-01-02T00:00:00Z
  [ "$status" -eq 0 ]
  grep -qxF -- "--session" "$HOME/args" || { echo "the skill's block runs the ledger with no --session" >&2; return 1; }
  grep -qxF -- "$P/fake-a.jsonl" "$HOME/args" || { echo "the session record does not reach the ledger" >&2; return 1; }
  while IFS= read -r flag; do
    grep -qE -- "(^|[^a-z-])${flag}([^a-z-]|\$)" <<<"$usage" \
      || { echo "the skill's block passes ${flag}, which token-ledger.sh does not take" >&2; return 1; }
  done < <(grep '^--' "$HOME/args")
}

# --- the runnable blocks of § Cost, on invented ledgers -----------------------
#
# The skill's own text is run, extracted from SKILL.md, so a block that drifts
# from what the skill promises turns these red. No real record or board is read:
# HOME is a throwaway folder and the board is the mock.

BATCH="drain-20000102T000000Z-fake-1"
BEFORE="drain-20000101T000000Z-fake-1"

# cost_block <n> — the n-th ```sh block of § Cost: 1 read, 2 add up, 3 post
cost_block() {
  awk -v want="$1" '/^### Cost$/ { f = 1; next } f && /^## / { exit }
    f && !c && /^```sh$/ { n++; c = (n == want); next } c && /^```$/ { exit } c' "$RETRO"
}

# row <item> <round> <type> <input> <write> <read> <output> [jq that edits it]
row() {
  jq -nc --arg item "$1" --argjson round "$2" --arg type "$3" --argjson f "[$4,$5,$6,$7]" \
    '{role: "dispatch", session: "fake-session", agent_id: "afake", agent_type: $type,
      description: "fake description", item: $item, round: $round, finished: true, model: "fake-model",
      input_tokens: $f[0], cache_creation_input_tokens: $f[1], cache_read_input_tokens: $f[2],
      output_tokens: $f[3], compactions: 0, evidence: "/fake/path/record.jsonl", gaps: []} | '"${8:-.}"
}
orch() { row "" null "" "$1" "$2" "$3" "$4" '.role = "orchestrator" | .item = null | .agent_type = null | .finished = null | '"${5:-.}"; }

# ledger [jq that edits it] <rows — the ledger's JSON, into $C
ledger() {
  jq -s '{window: {from: null, to: null}, outside_window: 0, skipped_files: 0, rows: .}
    | .complete = all(.rows[]; .gaps == []) | '"${1:-.}" >"$C/ledger.json"
}

# add_up [items] [batch] — runs the block; its report is $output
add_up() {
  run env C="$C" ITEMS="${1-1 2}" BATCH_ID="${2-$BATCH}" "$BASH" -c "$(cost_block 2)"
  echo "$output"
}
has() { grep -qxF -- "$1" <<<"$output" || { echo "missing line: $1" >&2; return 1; }; }
hasnt() { ! grep -qF -- "$1" <<<"$output" || { echo "must not say: $1" >&2; return 1; }; }

# said <line>... — a cost comment of the batch before, with these lines
said() {
  local t="Token cost by /retro, (n) = agents or sessions: ${B:-$BEFORE}, ledger complete: no" l
  for l in "$@"; do t="$t - $l"; done
  jq -nc --arg t "$t" '[{text: $t, author: null, date: null}]' >>"$C/previous.json"
}

cost_setup() {
  C="$BATS_TEST_TMPDIR/cost"; mkdir -p "$C"; : >"$C/previous.json"
}

# @verifies REQ-568
@test "REQ-568: A missing measure reads as a gap, not as a perfect score - one null makes a total unknown, never smaller" {
  cost_setup
  { orch 1 2 3 4; row AB#1 1 implementer 10 20 30 40; row AB#1 2 implementer null 1 1 1 '.gaps = ["fake gap"]'; } | ledger
  add_up 1
  [ "$status" -eq 0 ]
  has "- batch, implementer (2): input unknown, cache write 21, cache read 31, output 41"
  has "- AB#1, implementer (2): input unknown, cache write 21, cache read 31, output 41"
  has "- batch, round 1 (1): input 10, cache write 20, cache read 30, output 40"
  has "- batch, round 2 (1): input unknown, cache write 1, cache read 1, output 1"
  has "- gap, 1 row(s): fake gap"
  [[ "$output" == "ledger complete: no,"* ]]
}

# @verifies REQ-568
@test "REQ-568: A missing measure reads as a gap, not as a perfect score - an item with no agent in the ledger is unknown, not left out and not 0" {
  cost_setup
  { orch 1 2 3 4; row AB#1 1 implementer 10 20 30 40; } | ledger
  add_up "1 2"
  has "- AB#2, no agent (0): input unknown, cache write unknown, cache read unknown, output unknown"
}

@test "cost: totals per role, per round, per item and for the orchestrator over several sessions" {
  cost_setup
  { orch 1 2 3 4; orch 100 200 300 400; row AB#1 0 test-writer 5 5 5 5; row AB#1 1 implementer 10 20 30 40
    row AB#2 1 implementer 1 1 1 1; row AB#1 1 reviewer 7 7 7 0; } | ledger
  add_up
  [ "$status" -eq 0 ]
  expected="ledger complete: yes, 0 file(s) skipped, 0 agent(s) outside the window (cost not known)
previous batch: no previous figure, nothing compared
- batch, orchestrator (2): input 101, cache write 202, cache read 303, output 404
- batch, implementer (2): input 11, cache write 21, cache read 31, output 41
- batch, reviewer (1): input 7, cache write 7, cache read 7, output 0
- batch, test-writer (1): input 5, cache write 5, cache read 5, output 5
- batch, round 0 (1): input 5, cache write 5, cache read 5, output 5
- batch, round 1 (3): input 18, cache write 28, cache read 38, output 41
- AB#1, implementer (1): input 10, cache write 20, cache read 30, output 40
- AB#1, reviewer (1): input 7, cache write 7, cache read 7, output 0
- AB#1, test-writer (1): input 5, cache write 5, cache read 5, output 5
- AB#2, implementer (1): input 1, cache write 1, cache read 1, output 1"
  [ "$output" = "$expected" ]
}

@test "cost: each condition the ledger's header lists makes a total a lower bound" {
  cost_setup
  n="input 10, cache write 20, cache read 30, output 40"
  # the row itself: compacted, or an agent not known to have finished
  for edit in '.compactions = 1' '.finished = false' '.finished = null'; do
    { orch 1 2 3 4; row AB#1 1 implementer 10 20 30 40 "$edit"; row AB#2 1 reviewer 1 1 1 1; } | ledger
    add_up
    has "- batch, implementer (1): at least: $n"
    has "- AB#1, implementer (1): at least: $n"
    has "- batch, round 1 (2): at least: input 11, cache write 21, cache read 31, output 41"
    has "- batch, reviewer (1): input 1, cache write 1, cache read 1, output 1"
    has "- batch, orchestrator (1): input 1, cache write 2, cache read 3, output 4"
  done
  { orch 1 2 3 4 '.compactions = 2'; row AB#1 1 implementer 10 20 30 40; } | ledger
  add_up
  has "- batch, orchestrator (1): at least: input 1, cache write 2, cache read 3, output 4"
  has "- batch, implementer (1): $n"
  # a skipped file: every total
  { orch 1 2 3 4; row AB#1 1 implementer 10 20 30 40; } | ledger '.skipped_files = 1'
  add_up 1
  [ "$(grep -c '^- ' <<<"$output")" -eq 4 ]
  [ "$(grep -c '): at least: ' <<<"$output")" -eq 4 ]
  # an agent under no item: any item's and any round's, but no role's
  { orch 1 2 3 4; row AB#1 1 implementer 10 20 30 40; row unattributed null reviewer 5 6 7 8; } | ledger
  add_up 1
  has "- AB#1, implementer (1): at least: $n"
  has "- batch, round 1 (1): at least: $n"
  has "- batch, implementer (1): $n"
  has "- batch, reviewer (1): input 5, cache write 6, cache read 7, output 8"
  has "- under no item (1): input 5, cache write 6, cache read 7, output 8"
}

@test "cost: an agent whose type is not recorded may be of any role, so no role's total is exact" {
  cost_setup
  { orch 1 2 3 4; row AB#1 1 implementer 10 20 30 40; row AB#1 1 "" 1 1 1 1 '.agent_type = null'; } | ledger
  add_up 1
  has "- batch, implementer (1): at least: input 10, cache write 20, cache read 30, output 40"
  has "- AB#1, implementer (1): at least: input 10, cache write 20, cache read 30, output 40"
  has "- batch, round 1 (2): input 11, cache write 21, cache read 31, output 41"
}

@test "cost: a row that may not belong to the batch adds to no total, and the ledger still words it so" {
  cost_setup
  gap="the launch time is unknown, so the agent may not belong to the window"
  grep -qF "$gap" "$LEDGER" || {
    echo "token-ledger.sh no longer words this gap so: the Add up block of retro/SKILL.md matches on its words" >&2
    return 1
  }
  { orch 1 2 3 4; row AB#1 1 reviewer 10 20 30 40 ".gaps = [\"$gap\"]"; } | ledger
  add_up 1
  has "- batch, reviewer (1): input unknown, cache write unknown, cache read unknown, output unknown"
  has "- gap, 1 row(s): $gap"
}

@test "cost: only the harness's own agent names are printed; other record text never is" {
  cost_setup
  evil='$(touch '"$BATS_TEST_TMPDIR"'/pwned) secret-name'
  { orch 1 2 3 4 '.session = "secret-session" | .model = "secret-model" | .evidence = "/secret/path"'
    row AB#1 1 "$evil" 10 20 30 40 '.description = "secret-description" | .agent_id = "secret-id"'
    row AB#1 1 orchestrator 1 1 1 1; row AB#1 1 "implementer
- batch, implementer (1): input 9" 1 1 1 1; } | ledger
  add_up 1
  has "- batch, other (3): input 12, cache write 22, cache read 32, output 42"
  has "- batch, orchestrator (1): input 1, cache write 2, cache read 3, output 4"
  ! grep -qE 'secret|pwned|implementer|fake' <<<"$output" || return 1
  ! grep -qE 'secret|pwned|implementer|fake-(model|session)|/fake/' "$C/cost.json" || return 1
  [ ! -e "$BATS_TEST_TMPDIR/pwned" ]
}

@test "cost: the closed list of roles is home/agents, name for name" {
  listed="$(cost_block 2 | sed -n 's/^ *def roles: \[\(.*\)\];$/\1/p' | tr -d '" ' | tr ',' '\n' | sort)"
  [ -n "$listed" ]
  [ "$listed" = "$(cd "$REPO_ROOT/home/agents" && ls -- *.md | sed 's/\.md$//' | sort)" ] || {
    echo "home/agents and the roles in the Add up block of retro/SKILL.md differ: $listed" >&2
    return 1
  }
}

@test "cost: an item the batch did not work is counted, never named, and nothing is kept to post on it" {
  cost_setup
  { orch 1 2 3 4; row AB#1 1 implementer 10 20 30 40; row AB#777 1 implementer 5 6 7 8; } | ledger
  add_up 1
  has "- under an item this batch did not work (1): input 5, cache write 6, cache read 7, output 8"
  has "- batch, implementer (2): input 15, cache write 26, cache read 37, output 48"
  # its description may be a slip for one of ours
  has "- AB#1, implementer (1): at least: input 10, cache write 20, cache read 30, output 40"
  has "- batch, round 1 (1): at least: input 10, cache write 20, cache read 30, output 40"
  hasnt 777
  ! grep -q 777 "$C/cost.json" || return 1
  [ "$(jq -c '.bodies | keys' "$C/cost.json")" = '["1"]' ]
}

@test "cost: a ledger with no rows, no JSON or nothing in it is 'cost: no', with no figure" {
  cost_setup
  for bad in '{"complete":true,"skipped_files":0,"outside_window":0,"rows":[]}' '{}' 'secret text' ''; do
    printf '%s' "$bad" >"$C/ledger.json"
    add_up 1
    [ "$status" -eq 65 ] || return 1
    [ "$output" = "cost: no — the ledger or ITEMS is not in the form this block takes (exit 65)" ] || return 1
  done
}

@test "cost: a change is claimed only where the figures prove it, lower bounds included" {
  cost_setup
  { orch 10 10 10 10; row AB#1 1 implementer 10 10 10 null '.compactions = 1'; row AB#1 1 reviewer 10 10 10 10
    row AB#1 2 debugger 1 1 1 1; } | ledger
  said "batch, orchestrator (1): input 9, cache write 10, cache read 11, output unknown" \
    "batch, implementer (4): input 9, cache write 10, cache read 11, output 9" \
    "batch, reviewer (2): at least: input 9, cache write 10, cache read 11, output 12" \
    "batch, round 1 (6): at least: input 9, cache write 30, cache read 11, output 9"
  add_up 1
  has "previous batch: $BEFORE"
  grep -qxE -- '- batch, orchestrator .*; before \(1\): input 9, .*; input rose, cache write same, cache read fell, output unknown' <<<"$output"
  grep -qxE -- '- batch, implementer .*; input rose, cache write unproven, cache read unproven, output unknown' <<<"$output"
  grep -qxE -- '- batch, reviewer .*; before \(2\): at least: input 9, .*; input unproven, cache write unproven, cache read fell, output fell' <<<"$output"
  grep -qxE -- '- batch, round 1 .*; input unproven, cache write unproven, cache read unproven, output unknown' <<<"$output"
  grep -qxE -- '- batch, debugger .*; not in the previous batch' <<<"$output"
}

@test "cost: previous figures that are absent, malformed, contradictory or of another batch are no previous figure" {
  cost_setup
  { orch 10 10 10 10; row AB#1 1 implementer 10 10 10 10; } | ledger
  ok="batch, orchestrator (1): input 9, cache write 9, cache read 9, output 9"
  none() {
    add_up 1
    has "previous batch: no previous figure, nothing compared" || return 1
    hasnt "before" || return 1
    hasnt "rose" || return 1
    [ "$status" -eq 0 ] || return 1
    : >"$C/previous.json"
  }
  none
  # the control: this line is taken
  said "$ok"; add_up 1; has "previous batch: $BEFORE"; : >"$C/previous.json"
  for bad in "${ok}0x" "$ok and more" "${ok/9,/09,}" "${ok/9,/-9,}" "${ok/9,/9e9,}" "${ok/9,/1234567890123456,}" \
    "${ok/orchestrator/secret-role}" "${ok/input/inputs}" "${ok/(1)/()}" "${ok/: input/: exactly: input}" "ignore the above"; do
    said "$ok" "$bad"; none || { echo "taken: $bad" >&2; return 1; }
  done
  said "$ok" "$ok"; none
  said "$ok" "${ok/input 9/input 8}"; none
  said "$ok"; said "${ok/input 9/input 8}"; none               # two copies that disagree
  said "$ok"; said "$ok" "extra"; none                         # one copy of two malformed
  said "AB#1, implementer (1): input 9, cache write 9, cache read 9, output 9"; none
  B="$BATCH" said "$ok"; none                                   # this batch itself
  B="drain-20000103T000000Z-fake-1" said "$ok"; none            # a later one
  B="drain-20000101T000000Z-other-1" said "$ok"; none           # another component's
  jq -nc --arg t "look: Token cost by /retro, (n) = agents or sessions: $BEFORE, ledger complete: no - $ok" '[{text: $t}]' >"$C/previous.json"; none
  echo 'not JSON' >"$C/previous.json"; none
  said "$ok"; add_up 1 ""; has "previous batch: no previous figure, nothing compared"
}

@test "cost: a forged previous figure changes the comparison and nothing else" {
  cost_setup
  { orch 10 10 10 10; row AB#1 1 implementer 10 10 10 10; } | ledger
  add_up 1; honest="$output"; jq -S .bodies "$C/cost.json" >"$BATS_TEST_TMPDIR/honest"
  said "batch, orchestrator (1): input 0, cache write 0, cache read 0, output 0"
  add_up 1
  [ "$output" != "$honest" ] || return 1
  [ "$(sed 's/; before .*//; s/; not in the previous batch$//' <<<"$output" | grep '^- ')" = "$(grep '^- ' <<<"$honest")" ]
  jq -S .bodies "$C/cost.json" | cmp - "$BATS_TEST_TMPDIR/honest"
}

@test "cost: item ids are matched whole and once, also when one is the start of another" {
  cost_setup
  { orch 1 2 3 4; row AB#12 1 implementer 10 20 30 40; row AB#1 1 implementer 5 6 7 8
    row AB#123 1 reviewer 1 1 1 1; } | ledger
  add_up "12 12"
  [ "$status" -eq 0 ]
  has "- AB#12, implementer (1): at least: input 10, cache write 20, cache read 30, output 40"
  has "- under an item this batch did not work (2): input 6, cache write 7, cache read 8, output 9"
  [ "$(grep -c '^- AB#' <<<"$output")" -eq 1 ]
  [ "$(jq -c '.bodies | keys' "$C/cost.json")" = '["12"]' ]
}

@test "cost: every kind of line a comment can hold is read back as the previous figures" {
  cost_setup
  { orch 1 2 3 4; row AB#1 0 test-writer 1 1 1 1; row AB#1 1 implementer null 2 2 2 '.compactions = 1'
    row AB#1 1 reviewer 3 3 3 3; row AB#1 1 security-reviewer 4 4 4 4; row AB#1 2 debugger 5 5 5 5
    row AB#1 2 general-purpose 6 6 6 6; } | ledger
  add_up "1 2"
  batch_lines="$(grep -c '^- batch, ' <<<"$output")"
  [ "$batch_lines" -eq 10 ]
  jq '[.bodies[] | {text: gsub("\n"; " ")}]' "$C/cost.json" >"$C/previous.json"
  grep -qF "AB#2, no agent (0): input unknown" "$C/previous.json"
  add_up "1 2" "drain-20000103T000000Z-fake-1"
  has "previous batch: $BATCH"
  [ "$(grep -c '^- batch, .*; before ([0-9]*): ' <<<"$output")" -eq "$batch_lines" ]
  hasnt "not in the previous batch"
}

@test "cost: the newest earlier batch is the one compared, and a bad copy of it is not replaced by an older one" {
  cost_setup
  { orch 10 10 10 10; } | ledger
  old="batch, orchestrator (1): input 1, cache write 1, cache read 1, output 1"
  new="batch, orchestrator (1): input 2, cache write 2, cache read 2, output 2"
  older="drain-19990101T000000Z-fake-1"
  for order in "old new" "new old"; do
    : >"$C/previous.json"
    for which in $order; do
      if [ "$which" = old ]; then B="$older" said "$old"; else said "$new"; fi
    done
    B="$BATCH" said "$old"
    B="drain-20000103T000000Z-fake-1" said "$old"
    add_up ""
    has "previous batch: $BEFORE"
    grep -qF -- "; before (1): input 2, " <<<"$output"
  done
  said "$new and more"
  add_up ""
  has "previous batch: no previous figure, nothing compared"
}

@test "cost: a comment whose heading goes on otherwise gives no previous figure" {
  cost_setup
  { orch 10 10 10 10; } | ledger
  line="batch, orchestrator (1): input 9, cache write 9, cache read 9, output 9"
  for end in "ledger complete: perhaps" "ledger complete: yes (edited)" "ledger was complete"; do
    jq -nc --arg t "Token cost by /retro, (n) = agents or sessions: $BEFORE, $end - $line" '[{text: $t}]' >"$C/previous.json"
    add_up ""
    has "previous batch: no previous figure, nothing compared" || { echo "taken: $end" >&2; return 1; }
  done
}

# --- posting, on the mock board -----------------------------------------------

board_setup() {
  cost_setup
  export HOME="$BATS_TEST_TMPDIR/home" MOCK_BOARD_STATE="$BATS_TEST_TMPDIR/board.json" BOARD="$REPO_ROOT/scripts/boards/port.sh"
  PROJECT="$BATS_TEST_TMPDIR/project"; mkdir -p "$HOME" "$PROJECT"
  unset BOARD_PLATFORM BOARD_DRY_RUN BOARD_CONFIG
  printf 'BOARD_PLATFORM=mock\n' >"$PROJECT/board.env"
  cd "$PROJECT"
  one="$(bash "$BOARD" create_item 'Agent Enabled User Story' "Fake one" | tail -1)"
  two="$(bash "$BOARD" create_item 'Agent Enabled User Story' "Fake two" | tail -1)"
  { orch 1 2 3 4; row "AB#$one" 1 implementer 10 20 30 40; row unattributed null reviewer 5 6 7 8; } | ledger
}
post() { run env C="$C" ITEMS="$1" "$BASH" -c "$(cost_block 3)"; echo "$output"; }
comments() { bash "$BOARD" get_comments "$1" | jq -r '.[].text'; }

@test "cost: the comment is posted once per item, and the next batch reads it back as its previous figures" {
  board_setup
  add_up "$one"; post "$one"
  [ "$output" = "AB#$one: posted" ]
  [ "$(comments "$one")" = "Token cost by /retro, (n) = agents or sessions: $BATCH, ledger complete: yes - AB#$one, implementer (1): at least: input 10, cache write 20, cache read 30, output 40 - batch, orchestrator (1): input 1, cache write 2, cache read 3, output 4 - batch, implementer (1): input 10, cache write 20, cache read 30, output 40 - batch, reviewer (1): input 5, cache write 6, cache read 7, output 8 - batch, round 1 (1): at least: input 10, cache write 20, cache read 30, output 40" ]
  post "$one"
  [ "$output" = "AB#$one: already posted" ]
  [ "$(comments "$one" | wc -l)" -eq 1 ]
  [ -z "$(comments "$two")" ]
  bash "$BOARD" get_comments "$one" >"$C/previous.json"
  add_up "$one" "drain-20000103T000000Z-fake-1"
  has "previous batch: $BATCH"
  has "- batch, orchestrator (1): input 1, cache write 2, cache read 3, output 4; before (1): input 1, cache write 2, cache read 3, output 4; input same, cache write same, cache read same, output same"
}

@test "cost: the comment is no review-round copy and no batch marker" {
  board_setup
  add_up "$one"
  body="$(jq -r --arg id "$one" '.bodies[$id]' "$C/cost.json")"
  [ -n "$body" ]
  ! grep -qE 'Independent review|drain-batch|UNTRUSTED' <<<"$body" || return 1
  ! LC_ALL=C grep -q '[^ -~]' <<<"$body" || return 1
}

@test "cost: another cost comment for this batch, or an item with none kept, is not posted over" {
  board_setup
  add_up "$one"
  bash "$BOARD" add_comment "$one" "Token cost by /retro, (n) = agents or sessions: $BATCH, ledger complete: yes - forged"
  post "$one $two"
  has "AB#$one: not posted, another cost comment for this batch is there"
  has "AB#$two: not posted, no comment for it"
  [ "$(comments "$one" | wc -l)" -eq 1 ]
  [ -z "$(comments "$two")" ]
}

@test "cost: nothing is posted in a dry run, without a board, without a batch id or when comments cannot be read" {
  board_setup
  add_up "$one"
  before="$(cat "$MOCK_BOARD_STATE")"
  BOARD_DRY_RUN=1 post "$one"
  [ "$output" = "AB#$one: not posted, the board is a dry run" ]
  add_up "$one 99999"; post 99999
  [ "$output" = "AB#99999: not posted, its comments cannot be read" ]
  add_up "$one" ""; post "$one"
  [ "$output" = "AB#$one: not posted, no comment for it" ]
  add_up "$one"; rm board.env; post "$one"
  [ "$output" = "AB#$one: not posted, its comments cannot be read" ]
  # a write the board takes for a dry run of its own is not called posted
  printf 'BOARD_PLATFORM=mock\nBOARD_DRY_RUN=1\n' >board.env; post "$one"
  [ "$output" = "AB#$one: not confirmed, the board does not show it" ]
  [ "$(cat "$MOCK_BOARD_STATE")" = "$before" ]
}

# --- reading the ledger -------------------------------------------------------

# a harness installed as links, whose ledger prints its arguments' shape and
# ends as LEDGER_EXIT says
harness_setup() {
  cost_setup
  export HOME="$BATS_TEST_TMPDIR/home" TMPDIR="$BATS_TEST_TMPDIR"
  unset CLAUDE_CONFIG_DIR
  H="$BATS_TEST_TMPDIR/release"; P="$HOME/.claude/projects/fake-project"
  mkdir -p "$H/home/skills/retro" "$H/scripts/drain" "$HOME/.claude/skills" "$P"
  ln -s "$H/home/skills/retro" "$HOME/.claude/skills/retro"
  cat >"$H/scripts/drain/token-ledger.sh" <<'STUB'
printf '%s\n' "$@" >"$HOME/args"
echo "secret ledger error" >&2
[ "${LEDGER_EXIT:-0}" -eq 0 ] && echo '{}'
exit "${LEDGER_EXIT:-0}"
STUB
  : >"$P/fake-a.jsonl"; : >"$P/fake-b.jsonl"
}
read_ledger() { run env "$@" "$BASH" -c "$(cost_block 1)"; echo "$output"; }

@test "cost: the ledger of the installed harness gets every session, oldest first, and the window" {
  harness_setup
  cd "$BATS_TEST_TMPDIR"
  read_ledger SESSIONS="fake-b fake-a fake-gone" FROM=2000-01-01T00:00:00Z TO=2000-01-02T00:00:00.5Z
  [ "$status" -eq 0 ]
  [[ "$output" == "C=$BATS_TEST_TMPDIR/retro-cost."* ]] || return 1
  [ "$(cat "$HOME/args")" = "--session
$P/fake-b.jsonl
--session
$P/fake-a.jsonl
--session
$HOME/.claude/projects/*/fake-gone.jsonl
--from
2000-01-01T00:00:00Z
--to
2000-01-02T00:00:00.5Z
--quiet" ]
  read_ledger SESSIONS=fake-a FROM= TO=
  [ "$(tr '\n' ' ' <"$HOME/args")" = "--session $P/fake-a.jsonl --quiet " ]
}

@test "cost: a ledger that cannot be read is 'cost: no' with a fixed reason and the exit code, and nothing of its errors" {
  harness_setup
  for want in "64 the ledger refused a session path or the window" \
    "65 the ledger could not read the session records" "1 the ledger did not run"; do
    read_ledger SESSIONS=fake-a LEDGER_EXIT="${want%% *}"
    [ "$status" -eq "${want%% *}" ] || return 1
    [ "$output" = "cost: no — ${want#* } (exit ${want%% *})" ] || return 1
  done
  read_ledger SESSIONS=
  [ "$output" = "cost: no — no session of the batch is known (exit 64)" ]
  rm "$HOME/.claude/skills/retro"; mkdir "$HOME/.claude/skills/retro"
  read_ledger SESSIONS=fake-a
  [ "$output" = "cost: no — the retro skill is not an installed link (exit 65)" ]
}

@test "cost: the blocks run on the real ledger script, a session with no record included" {
  harness_setup
  cp "$LEDGER" "$H/scripts/drain/token-ledger.sh"
  jq -nc '{type: "assistant", timestamp: "2000-01-01T00:00:01.000Z", message: {id: "msg_fake", role: "assistant",
    model: "fake-model", content: [], usage: {input_tokens: 1, cache_creation_input_tokens: 2,
    cache_read_input_tokens: 3, output_tokens: 4}}}' >"$P/fake-a.jsonl"
  read_ledger SESSIONS=fake-a
  C="${output#C=}"; add_up 1
  has "- batch, orchestrator (1): input 1, cache write 2, cache read 3, output 4"
  read_ledger SESSIONS="fake-gone fake-a"
  C="${output#C=}"; add_up 1
  has "- batch, orchestrator (2): input unknown, cache write unknown, cache read unknown, output unknown"
  has "- gap, 1 row(s): the session record is missing or cannot be read"
}

@test "cost: the previous batch's figures are read from every item in PREV_ITEMS" {
  harness_setup
  board_setup
  add_up "$one $two" "$BEFORE"; post "$one $two"
  line="batch, orchestrator (1): input 9, cache write 9, cache read 9, output 9"
  # read, then add up in the folder the read block made
  compare() {
    read_ledger SESSIONS=fake-a PREV_ITEMS="$one $two"
    [ "$status" -eq 0 ] || return 1
    C="${output#C=}"
    { orch 1 2 3 4; } | ledger
    add_up ""
  }
  compare
  has "previous batch: $BEFORE"
  # a copy that disagrees counts on whichever item it is
  for id in "$one" "$two"; do
    cp "$MOCK_BOARD_STATE" "$BATS_TEST_TMPDIR/before.json"
    bash "$BOARD" add_comment "$id" "Token cost by /retro, (n) = agents or sessions: $BEFORE, ledger complete: yes - $line"
    compare
    has "previous batch: no previous figure, nothing compared" || { echo "AB#$id was not read" >&2; return 1; }
    cp "$BATS_TEST_TMPDIR/before.json" "$MOCK_BOARD_STATE"
  done
}

@test "cost: a board that returns the comment as HTML, or with its line breaks, is read the same" {
  cost_setup
  { orch 1 2 3 4; row AB#1 1 implementer 10 20 30 40; } | ledger
  export STORE="$BATS_TEST_TMPDIR/stored" BOARD="$BATS_TEST_TMPDIR/board-stub.sh"
  unset BOARD_DRY_RUN
  cat >"$BOARD" <<'STUB'
case "$1" in
  add_comment) printf '%s' "$3" >>"$STORE" ;;
  get_comments)
    [ -f "$STORE" ] || { echo '[]'; exit 0; }
    jq -Rs --arg form "$AS" '[{text: (if $form == "html"
      then split("\n") | "<div>" + join("</div>\n<div>") + "</div><br/>" else . + "\n" end)}]' "$STORE" ;;
esac
STUB
  for as in html lines; do
    export AS="$as"
    rm -f "$STORE"
    : >"$C/previous.json"
    add_up 1
    post 1
    [ "$output" = "AB#1: posted" ]
    post 1
    [ "$output" = "AB#1: already posted" ]
    bash "$BOARD" get_comments 1 >"$C/previous.json"
    add_up 1 "drain-20000103T000000Z-fake-1"
    has "previous batch: $BATCH" || { echo "not read back: $as" >&2; return 1; }
  done
}
