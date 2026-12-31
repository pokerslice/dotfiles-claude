#!/usr/bin/env bats
#
# AB#945, spec pass — REQ-568, what /retro reports of a batch's cost.
#
# /retro is text an agent follows. The first three tests read the fixed parts of
# its contract: the ```retro output block and the commands it gives. The tests
# of cost.sh further down run the script § Cost calls, which adds the figures up,
# keeps a gap a gap and prints no record text. None can show that an agent running
# the skill calls it or copies its lines. The ledger's own figures are tested in
# token-ledger.bats.

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd -P)"
  RETRO="${REPO_ROOT}/home/skills/retro/SKILL.md"
  LEDGER="${REPO_ROOT}/scripts/drain/token-ledger.sh"
  unset BOARD_PLATFORM BOARD_DRY_RUN BOARD_CONFIG MOCK_BOARD_STATE CLAUDE_CONFIG_DIR RETRO_BOARD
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

  # the command found above may be the contract's own wording: run the script the
  # skill calls, and check that a session record reaches the ledger script
  harness_setup
  report --sessions fake-a
  [ "$status" -eq 0 ]
  grep -qxF -- "--session" "$HOME/args" || { echo "the skill's script runs the ledger with no --session" >&2; return 1; }
  grep -qxF -- "$P/fake-a.jsonl" "$HOME/args" || { echo "the session record does not reach the ledger" >&2; return 1; }
  while IFS= read -r flag; do
    grep -qE -- "(^|[^a-z-])${flag}([^a-z-]|\$)" <<<"$usage" \
      || { echo "the skill's script passes ${flag}, which token-ledger.sh does not take" >&2; return 1; }
  done < <(grep '^--' "$HOME/args")
}

# --- cost.sh, on invented ledgers ---------------------------------------------
#
# The script is run as the skill calls it: through the link of an installed
# harness, in a throwaway HOME, with a stub for the ledger script and the mock
# board. No real record or board is read.

BATCH="drain-20000102T000000Z-fake-1"
BEFORE="drain-20000101T000000Z-fake-1"
HEADING="Token cost by /retro, (n) = agents or sessions, average = per agent, only where all their figures are known:"
UNKNOWN="input unknown, cache write unknown, cache read unknown, output unknown"

# an installed harness whose ledger script prints $HOME/ledger.json, keeps its
# arguments in $HOME/args and ends as LEDGER_EXIT says
harness_setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  H="$BATS_TEST_TMPDIR/release"; P="$HOME/.claude/projects/fake-project"; OUT="$BATS_TEST_TMPDIR/post.json"
  mkdir -p "$H/home/skills" "$H/home/hooks" "$H/scripts/drain" "$HOME/.claude/skills" "$P"
  cp -R "$REPO_ROOT/home/skills/retro" "$H/home/skills/retro"
  cp "$REPO_ROOT/home/hooks/jq-neutral.sh" "$H/home/hooks/"
  ln -s "$H/home/skills/retro" "$HOME/.claude/skills/retro"
  ln -s "$REPO_ROOT/scripts/boards" "$HOME/.claude/boards"
  cat >"$H/scripts/drain/token-ledger.sh" <<'STUB'
printf '%s\n' "$@" >"$HOME/args"
echo "secret ledger error" >&2
cat "$HOME/ledger.json"
exit "${LEDGER_EXIT:-0}"
STUB
  : >"$P/fake-a.jsonl"; : >"$P/fake-b.jsonl"
  { orch 1 2 3 4; row AB#1 1 implementer 10 20 30 40; } | ledger
  export MOCK_BOARD_STATE="$BATS_TEST_TMPDIR/board.json"
  PROJECT="$BATS_TEST_TMPDIR/project"; mkdir -p "$PROJECT"; cd "$PROJECT" || return 1
  echo 'BOARD_PLATFORM=mock' >board.env
}

# row <item> <round> <type> <input> <write> <read> <output> [jq that edits it]:
# each row is an agent of its own
row() {
  jq -nc --arg item "$1" --argjson round "$2" --arg type "$3" --argjson f "[$4,$5,$6,$7]" --arg id "fake-$RANDOM-$RANDOM" \
    '{role: "dispatch", session: "fake-session", agent_id: $id, agent_type: $type,
      description: "fake description", item: $item, round: $round, finished: true, model: "fake-model",
      input_tokens: $f[0], cache_creation_input_tokens: $f[1], cache_read_input_tokens: $f[2],
      output_tokens: $f[3], compactions: 0, evidence: "/fake/path/record.jsonl", gaps: []} | '"${8:-.}"
}
orch() { row "" null "" "$1" "$2" "$3" "$4" '.role = "orchestrator" | .session = .agent_id | .agent_id = null | .item = null | .agent_type = null | .finished = null | '"${5:-.}"; }

# ledger [jq that edits it] <rows: what the ledger script prints
ledger() {
  jq -s '{window: {from: null, to: null}, outside_window: 0, skipped_files: 0, rows: .}
    | .complete = all(.rows[]; .gaps == []) | '"${1:-.}" >"$HOME/ledger.json"
}

cost() { run "$BASH" "$HOME/.claude/skills/retro/cost.sh" "$@"; echo "$output"; }
# report [argument value]...: a valid call, with those arguments changed and a new --out
report() {
  rm -f -- "$OUT"
  local s=(--sessions fake-a) i=(--items "1 2") b=(--batch "$BATCH") p=(--previous-batch none) t=(--to 2000-01-03T00:00:00Z) x=()
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --sessions|--some-sessions) s=("$1" "$2") ;;
      --items) i=("$1" "$2") ;;
      --batch) b=("$1" "$2") ;;
      --previous-batch) p=("$1" "$2") ;;
      --to) t=("$1" "$2") ;;
      --no-batch) b=(--no-batch); p=(); shift; continue ;;
      *) x+=("$1" "$2") ;;
    esac
    shift 2
  done
  cost report "${b[@]}" "${s[@]}" "${i[@]}" "${t[@]}" --out "$OUT" ${p[@]+"${p[@]}"} ${x[@]+"${x[@]}"}
}
compare() { report --items 1 --previous-batch "$BEFORE" --previous-items "${1:-$one}"; }
has() { grep -qxF -- "$1" <<<"$output" || { echo "missing line: $1" >&2; return 1; }; }
hasnt() { ! grep -qF -- "$1" <<<"$output" || { echo "must not say: $1" >&2; return 1; }; }

# two items on the mock board
board_setup() {
  harness_setup
  BOARD="$HOME/.claude/boards/port.sh"
  one="$(bash "$BOARD" create_item 'Agent Enabled User Story' "Fake one" | tail -1)"
  two="$(bash "$BOARD" create_item 'Agent Enabled User Story' "Fake two" | tail -1)"
}
# into the mock's own file: the board port takes over a second for each write
comment() {
  jq --arg id "$1" --arg t "$2" '.items[$id].comments += [$t]' "$MOCK_BOARD_STATE" >"$MOCK_BOARD_STATE.new" \
    && mv "$MOCK_BOARD_STATE.new" "$MOCK_BOARD_STATE"
}
comments() { bash "$BOARD" get_comments "$1" | jq -r '.[].text'; }
clear_board() {
  jq '.items[].comments = []' "$MOCK_BOARD_STATE" >"$MOCK_BOARD_STATE.new" && mv "$MOCK_BOARD_STATE.new" "$MOCK_BOARD_STATE"
}
# said <item> <line>...: a cost comment of the batch before, with these lines
said() {
  local id="$1" t="$HEADING ${B:-$BEFORE}, ledger complete: no" l
  shift
  for l in "$@"; do t="$t - $l"; done
  comment "$id" "$t"
}

@test "cost: totals per role, per round, per item and for the orchestrator, with the window" {
  harness_setup
  { orch 1 2 3 4; orch 100 200 300 400; row AB#1 0 test-writer 5 5 5 5; row AB#1 1 implementer 10 20 30 40
    row AB#2 1 implementer 1 1 1 1; row AB#1 1 reviewer 7 7 7 0; } | ledger '.outside_window = 3'
  report
  [ "$status" -eq 0 ]
  expected="window: 2000-01-02T00:00:00Z to 2000-01-03T00:00:00Z
ledger complete: yes, 0 file(s) skipped, 3 agent(s) launched outside the window
- batch, orchestrator (2): input 101, cache write 202, cache read 303, output 404
- batch, implementer (2): input 11, cache write 21, cache read 31, output 41; average of 2: cache write 11, cache read 16, output 21
- batch, reviewer (1): input 7, cache write 7, cache read 7, output 0; average of 1: cache write 7, cache read 7, output 0
- batch, test-writer (1): input 5, cache write 5, cache read 5, output 5; average of 1: cache write 5, cache read 5, output 5
- batch, round 0 (1): input 5, cache write 5, cache read 5, output 5; average of 1: cache write 5, cache read 5, output 5
- batch, round 1 (3): input 18, cache write 28, cache read 38, output 41; average of 3: cache write 9, cache read 13, output 14
- AB#1, implementer (1): input 10, cache write 20, cache read 30, output 40
- AB#1, reviewer (1): input 7, cache write 7, cache read 7, output 0
- AB#1, test-writer (1): input 5, cache write 5, cache read 5, output 5
- AB#2, implementer (1): input 1, cache write 1, cache read 1, output 1
to post: 2 comment(s), for 2 item(s)
previous batch: none given; nothing compared"
  [ "$output" = "$expected" ]
}

# @verifies REQ-568
@test "REQ-568: A missing measure reads as a gap, not as a perfect score - one null makes a total unknown, never smaller" {
  harness_setup
  { orch 1 2 3 4; row AB#1 1 implementer 10 20 30 40; row AB#1 2 implementer null 1 1 1 '.gaps = ["fake gap"]'; } | ledger
  report --items 1
  [ "$status" -eq 0 ]
  # no average of the one agent whose figures are all there
  has "- batch, implementer (2): input unknown, cache write 21, cache read 31, output 41; no average"
  has "- AB#1, implementer (2): input unknown, cache write 21, cache read 31, output 41"
  has "- batch, round 2 (1): input unknown, cache write 1, cache read 1, output 1; no average"
  has "- gap, 1 row(s): fake gap"
  grep -q '^ledger complete: no,' <<<"$output"
}

# @verifies REQ-568
@test "REQ-568: A missing measure reads as a gap, not as a perfect score - an item with no agent in the ledger is unknown, not left out and not 0" {
  harness_setup
  report --items "1 2"
  has "- AB#2, no agent (0): $UNKNOWN"
}

@test "cost: whatever may be missing from a total makes it 'at least', and what is lost from a line takes its average" {
  harness_setup
  # name | jq on the ledger | arguments | which lines become "at least": o(rchestrator), r(ole), n (round), i(tem)
  #   | which lines keep an average: r(ole), n (round), and s (another role), m (another round)
  rows=0
  while IFS='|' read -r name edit args want averages; do
    { orch 1 2 3 4; orch 1 2 3 4; row AB#1 1 implementer 10 20 30 40; row AB#1 1 implementer 10 20 30 40
      row AB#1 1 implementer 10 20 30 40; row AB#1 2 reviewer 10 20 30 40; } | ledger "$edit"
    # shellcheck disable=SC2086
    report --items 1 $args
    [ "$status" -eq 0 ] || return 1
    got=""
    grep -q '^- batch, orchestrator ([0-9]): at least: ' <<<"$output" && got="${got}o"
    grep -q '^- batch, implementer ([0-9]): at least: ' <<<"$output" && got="${got}r"
    grep -q '^- batch, round 1 ([0-9]): at least: ' <<<"$output" && got="${got}n"
    grep -q '^- AB#1, implementer ([0-9]): at least: ' <<<"$output" && got="${got}i"
    [ "$got" = "$want" ] || { echo "$name: at least on '$got', not on '$want'" >&2; return 1; }
    got=""
    for line in "r implementer" "n round 1" "s reviewer" "m round 2"; do
      grep -qE "^- batch, ${line#* } \\(([0-9])\\): .*; average of \\1: cache write 20, cache read 30, output 40\$" <<<"$output" \
        && got="$got${line%% *}"
    done
    [ "$got" = "$averages" ] || { echo "$name: average on '$got', not on '$averages'" >&2; return 1; }
    rows=$((rows + 1))
  done <<'TABLE'
nothing missing|.|--sessions fake-a||rnsm
an agent is compacted|.rows[2].compactions = 1|--sessions fake-a|rni|sm
an agent has not finished|.rows[2].finished = false|--sessions fake-a|rni|sm
an agent is not known to have finished|.rows[2].finished = null|--sessions fake-a|rni|sm
the orchestrator is compacted|.rows[0].compactions = 2|--sessions fake-a|o|rnsm
a file is skipped|.skipped_files = 1|--sessions fake-a|orni|
the session list may lack one|.|--some-sessions fake-a|orni|
an agent is under no item|.rows[2].item = "unattributed"|--sessions fake-a|rni|rnsm
an agent is under another item|.rows[2].item = "AB#777"|--sessions fake-a|rni|rnsm
an agent has an unknown launch time|.rows[2].gaps = ["the launch time is unknown, so the agent may not belong to the window"]|--sessions fake-a|rni|sm
a call names no agent|.rows[2].agent_id = null|--sessions fake-a|rni|sm
a session has no record|.rows[1].evidence = null|--sessions fake-a|orni|
a call of another item names no agent|.rows[2] += {agent_id: null, item: "AB#777"}|--sessions fake-a|rni|rnsm
an agent has no recorded type|.rows += [.rows[2] + {agent_id: "fake-x", agent_type: null}]|--sessions fake-a|ri|nm
TABLE
  [ "$rows" -eq 14 ]
}

@test "cost: a listed session with no record makes every total 'at least', and the orchestrator's unknown" {
  harness_setup
  { orch 1 2 3 4; orch null null null null '.evidence = null | .gaps = ["the session record is missing or cannot be read"]'
    row AB#1 1 implementer 10 20 30 40; } | ledger
  report --items 1
  has "- batch, orchestrator (2): at least: $UNKNOWN"
  [ "$(grep -c '^- .*implementer (1): at least: \|^- batch, round 1 (1): at least: ' <<<"$output")" -eq 3 ]
}

@test "cost: agents under no item, another item or an unknown launch time are in lines of their own only" {
  harness_setup
  gap="the launch time is unknown, so the agent may not belong to the window"
  { orch 1 2 3 4; row AB#1 1 implementer 10 20 30 40; row AB#777 1 implementer 1 1 1 1; row unattributed null reviewer 5 6 7 8
    row AB#1 1 reviewer 2 2 2 2 ".gaps = [\"$gap\"]"; row AB#1 1 reviewer null null null null '.agent_id = null'; } | ledger
  report --items 1
  has "- batch, implementer (1): at least: input 10, cache write 20, cache read 30, output 40; average of 1: cache write 20, cache read 30, output 40"
  # one agent of round 1 is lost and one may be: its average is not whole, that of the role is
  has "- batch, round 1 (1): at least: input 10, cache write 20, cache read 30, output 40; no average"
  hasnt "batch, reviewer"
  has "- under no item, reviewer (1): input 5, cache write 6, cache read 7, output 8"
  has "- under an item this batch did not work, implementer (1): input 1, cache write 1, cache read 1, output 1"
  has "- of an unknown launch time, reviewer (1): input 2, cache write 2, cache read 2, output 2"
  has "- calls that name no agent: 1, in no total"
  hasnt 777
  ! grep -q 777 "$OUT" || return 1
  [ "$(jq -c 'map(.id)' "$OUT")" = '["1"]' ]
}

@test "cost: (n) counts agents and sessions, not rows, and an idle session changes nothing" {
  harness_setup
  { orch 1 2 3 4 '.session = "fake-s"'; orch 10 10 10 10 '.session = "fake-s"'
    orch null null null null '.gaps = ["the record holds no response in the window"]'
    row AB#1 1 reviewer 10 20 30 40 '.agent_id = "fake-x"'; row AB#1 1 reviewer 1 2 3 4 '.agent_id = "fake-x"'; } | ledger
  report --items 1
  has "- batch, orchestrator (1): input 11, cache write 12, cache read 13, output 14"
  has "- batch, reviewer (1): input 11, cache write 22, cache read 33, output 44; average of 1: cache write 22, cache read 33, output 44"
}

@test "cost: cost.sh and the ledger use the same words for the two gaps that move a row" {
  for words in "may not belong to the window" "the record holds no response in the window"; do
    for file in "$LEDGER" "$REPO_ROOT/home/skills/retro/cost.sh"; do
      grep -qF "$words" "$file" || { echo "$file does not say: $words" >&2; return 1; }
    done
  done
}

@test "cost: without a batch id every figure says what it may hold, and nothing is compared or posted" {
  harness_setup
  report --no-batch --items 1
  [ "$status" -eq 0 ]
  has "window: start not known, to 2000-01-03T00:00:00Z. This run has no batch id, so it cannot tell the batch's work from the rest of the session"
  has "- batch, orchestrator (1): perhaps with other work: input 1, cache write 2, cache read 3, output 4"
  [ "$(grep -c '^- .*): ' <<<"$output")" -eq "$(grep -c '^- .*): perhaps with other work: ' <<<"$output")" ]
  has "nothing to post: no batch id"
  [ ! -e "$OUT" ]
  ! grep -q -- '--from' "$HOME/args" || return 1
}

@test "cost: an id that is no plain number costs only its own per-item figures" {
  harness_setup
  { orch 1 2 3 4; row AB#1 1 implementer 10 20 30 40; row unattributed null reviewer 5 6 7 8; } | ledger
  report --items "STORY-A1 AB#1 007"
  [ "$status" -eq 0 ]
  has "- batch, orchestrator (1): input 1, cache write 2, cache read 3, output 4"
  has "- AB#1, implementer (1): at least: input 10, cache write 20, cache read 30, output 40"
  has "- under no item, reviewer (1): input 5, cache write 6, cache read 7, output 8"
  for id in STORY-A1 007; do
    has "- $id: not known per item, the ledger reads an item only from AB# and a plain number; its agents are under no item" || return 1
  done
  [ "$(jq -c 'map(.id)' "$OUT")" = '["1"]' ]
  has "to post: 1 comment(s), for 3 item(s)"
}

@test "cost: item ids are matched whole and once, also when one is the start of another" {
  harness_setup
  { orch 1 2 3 4; row AB#12 1 implementer 10 20 30 40; row AB#1 1 implementer 5 6 7 8; row AB#123 1 implementer 1 1 1 1; } | ledger
  report --items "12 12"
  has "- AB#12, implementer (1): at least: input 10, cache write 20, cache read 30, output 40"
  has "- under an item this batch did not work, implementer (2): input 6, cache write 7, cache read 8, output 9"
  [ "$(grep -c '^- AB#' <<<"$output")" -eq 1 ]
}

@test "cost: only the harness's own agent names are printed; other record text never is" {
  harness_setup
  evil='$(touch '"$BATS_TEST_TMPDIR"'/pwned) secret-name'
  { orch 1 2 3 4 '.session = "secret-session" | .model = "secret-model" | .evidence = "/secret/path"'
    row AB#1 1 "$evil" 10 20 30 40 '.description = "secret-description" | .agent_id = "secret-id"'
    row AB#1 1 orchestrator 1 1 1 1; row AB#1 1 "implementer
- batch, implementer (1): input 9" 1 1 1 1; } | ledger
  report --items 1
  grep -q '^- batch, other (3): input 12, cache write 22, cache read 32, output 42' <<<"$output"
  ! grep -qE 'secret|pwned|implementer' <<<"$output" || return 1
  ! grep -qE 'secret|pwned|implementer|fake-(model|session)|/fake/' "$OUT" || return 1
  [ ! -e "$BATS_TEST_TMPDIR/pwned" ]
}

@test "cost: a ledger value of the wrong type is 'cost: no', never printed as a figure" {
  harness_setup
  for bad in '.rows[1].output_tokens = "secret"' '.rows[1].output_tokens = -1' '.rows[1].output_tokens = 1.5' \
    '.rows[1].compactions = "secret"' '.rows[1].round = "secret"' '.skipped_files = "secret"' '.outside_window = "secret"' \
    '.rows[0].input_tokens = [1]' '.rows[1].gaps = [{"secret": 1}]' '.complete = "secret"' '.rows = []' '{}'; do
    { orch 1 2 3 4; row AB#1 1 implementer 10 20 30 40; } | ledger "$bad"
    report --items 1
    [ "$status" -eq 65 ] || { echo "taken: $bad" >&2; return 1; }
    [ "$output" = "cost: no — the ledger is not in the form this step takes (exit 65)" ] || return 1
    [ ! -e "$OUT" ] || return 1
  done
  # the one value that is also printed when the session list has decided the rest
  { orch 1 2 3 4; } | ledger '.skipped_files = "secret"'
  report --items 1 --some-sessions fake-a
  [ "$output" = "cost: no — the ledger is not in the form this step takes (exit 65)" ]
}

@test "cost: a ledger script that ends well and prints nothing is 'cost: no'" {
  harness_setup
  : >"$HOME/ledger.json"
  report
  [ "$status" -eq 65 ]
  [ "$output" = "cost: no — the ledger is not in the form this step takes (exit 65)" ]
}

@test "cost: the closed list of roles is home/agents, name for name" {
  listed="$(sed -n 's/^ *def roles: \[\(.*\)\];$/\1/p' "$REPO_ROOT/home/skills/retro/cost.sh" | tr -d '" ' | tr ',' '\n' | sort)"
  [ -n "$listed" ]
  [ "$listed" = "$(cd "$REPO_ROOT/home/agents" && ls -- *.md | sed 's/\.md$//' | sort)" ] || {
    echo "home/agents and the roles in retro/cost.sh differ: $listed" >&2
    return 1
  }
}

@test "cost: a missing or malformed argument is a usage error that names it" {
  harness_setup
  rows=0
  while IFS='|' read -r named args; do
    eval "cost report $args"
    [ "$status" -eq 64 ] || { echo "exit $status: $args" >&2; return 1; }
    [[ "$output" == "cost.sh: $named "* ]] || { echo "$named is not named: $args" >&2; return 1; }
    hasnt "cost: no" || return 1
    rows=$((rows + 1))
  done <<TABLE
--batch|--sessions a --items 1 --previous-batch none
--batch|--sessions a --items 1 --previous-batch none --batch $BATCH.bad/slug
--batch|--sessions a --items 1 --previous-batch none --batch drain-20001302T000000Z-fake-1
--batch|--sessions a --items 1 --previous-batch none --batch $BATCH --to 2000-01-01T00:00:00Z
--batch|--sessions a --items 1 --batch ""
--sessions|--batch $BATCH --items 1 --previous-batch none
--sessions|--batch $BATCH --items 1 --previous-batch none --sessions ../a
--sessions|--batch $BATCH --items 1 --previous-batch none --sessions a --some-sessions b
--some-sessions|--batch $BATCH --items 1 --previous-batch none --some-sessions ""
--items|--batch $BATCH --sessions a --previous-batch none
--items|--batch $BATCH --sessions a --previous-batch none --items "1 *"
--previous-batch|--batch $BATCH --sessions a --items 1
--previous-batch|--batch $BATCH --sessions a --items 1 --previous-batch drain-1 --previous-items 1
--previous-batch|--batch $BATCH --sessions a --items 1 --previous-batch drain-20000101T000000Z-other-1 --previous-items 1
--previous-batch|--batch $BATCH --sessions a --items 1 --previous-batch $BATCH --previous-items 1
--previous-items|--batch $BATCH --sessions a --items 1 --previous-batch $BEFORE
--previous-items|--batch $BATCH --sessions a --items 1 --previous-batch none --previous-items 1
--to|--batch $BATCH --sessions a --items 1 --previous-batch none --to yesterday
--out|--batch $BATCH --sessions a --items 1 --previous-batch none --out /no/such/folder/file
--no-batch|--no-batch --batch $BATCH --sessions a --items 1
TABLE
  [ "$rows" -eq 20 ]
}

@test "cost: a usage error does not repeat a value it was given" {
  harness_setup
  for args in "--sessions secret-a secret-b --items 1" "--items 1 secret-b" "--sessions ../secret-a" "--batch secret-a" "--to secret-a" "secret-a" ""; do
    # shellcheck disable=SC2086
    cost report --batch "$BATCH" --previous-batch none $args
    [ "$status" -eq 64 ] || { echo "exit $status: $args" >&2; return 1; }
    hasnt secret || return 1
  done
}

@test "cost: --out is a new file that only its owner can read; a file or link that is there is left alone" {
  harness_setup
  umask 022
  kept="$BATS_TEST_TMPDIR/kept"; echo keep >"$kept"
  report
  [ "$(ls -l "$OUT" | cut -c1-10)" = "-rw-------" ]
  again=(report --batch "$BATCH" --sessions fake-a --items 1 --previous-batch none --out)
  was="$(cat "$OUT")"
  cost "${again[@]}" "$OUT"
  [ "$status" -eq 64 ]
  [ "$(cat "$OUT")" = "$was" ]
  ln -s "$kept" "$BATS_TEST_TMPDIR/link"; ln -s "$BATS_TEST_TMPDIR/gone" "$BATS_TEST_TMPDIR/dangling"
  for link in link dangling; do
    cost "${again[@]}" "$BATS_TEST_TMPDIR/$link"
    [ "$status" -eq 64 ] || return 1
  done
  # one that appears while the ledger runs
  for target in "$kept" "$BATS_TEST_TMPDIR/gone"; do
    rm -f "$OUT"
    printf 'ln -s "%s" "%s"; cat "$HOME/ledger.json"\n' "$target" "$OUT" >"$H/scripts/drain/token-ledger.sh"
    cost "${again[@]}" "$OUT"
    [ "$status" -eq 0 ] || return 1
    has "nothing to post: --out could not be written" || return 1
    [ -L "$OUT" ] || return 1
  done
  [ "$(cat "$kept")" = keep ]
  [ ! -e "$BATS_TEST_TMPDIR/gone" ]
}

@test "cost: the ledger gets every session of the list, oldest first, and a window with two ends" {
  harness_setup
  report --sessions "fake-b fake-a fake-gone"
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/args")" = "--session
$P/fake-b.jsonl
--session
$P/fake-a.jsonl
--session
$HOME/.claude/projects/fake-gone.jsonl
--from
2000-01-02T00:00:00Z
--to
2000-01-03T00:00:00Z
--quiet" ]
  # no --to: the time the step runs
  cost report --batch "$BATCH" --sessions fake-a --items 1 --previous-batch none
  grep -A1 -x -- '--to' "$HOME/args" | grep -qE '^20[2-9][0-9]-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$'
}

@test "cost: a ledger that cannot be read is 'cost: no' with a fixed reason and the exit code, and nothing of its errors" {
  harness_setup
  for want in "64 the ledger refused a session path or the window" \
    "65 the ledger could not read the session records" "1 the ledger did not run"; do
    export LEDGER_EXIT="${want%% *}"
    report
    [ "$status" -eq 65 ] || return 1
    [ "$output" = "cost: no — ${want#* } (exit ${want%% *})" ] || return 1
  done
}

@test "cost: the ledger's private text is written to no file, on success or failure" {
  harness_setup
  export TMPDIR="$BATS_TEST_TMPDIR/scratch"; mkdir "$TMPDIR"
  { orch 1 2 3 4; row AB#1 1 implementer 10 20 30 40; } | ledger '.skipped_files = "bad"'
  report; [ "$status" -eq 65 ]
  { orch 1 2 3 4; row AB#1 1 implementer 10 20 30 40; } | ledger
  report; [ "$status" -eq 0 ]
  [ -z "$(ls -A "$TMPDIR")" ]
  ! grep -qE 'fake description|fake-model|fake-session|/fake/' "$OUT" || return 1
  # an older file never stands in for a run that failed
  LEDGER_EXIT=65 report
  [ ! -e "$OUT" ]
}

# --- on the real ledger script -------------------------------------------------

# spoke <file> <message id> <time>: a response of 1, 2, 3 and 4 tokens
spoke() {
  mkdir -p "$(dirname "$1")"
  jq -nc --arg id "$2" --arg t "$3" '{type: "assistant", timestamp: $t, message: {id: $id, role: "assistant",
    model: "fake-model", content: [], usage: {input_tokens: 1, cache_creation_input_tokens: 2,
    cache_read_input_tokens: 3, output_tokens: 4}}}' >>"$1"
}

@test "cost: on the real ledger, a missing session, an idle one, one in two folders and other work before the batch" {
  harness_setup
  cp "$LEDGER" "$H/scripts/drain/token-ledger.sh"
  Q="$HOME/.claude/projects/fake-other"
  spoke "$P/fake-a.jsonl" fake-early 2000-01-01T23:59:59.000Z
  spoke "$P/fake-a.jsonl" fake-1 2000-01-02T00:00:01.000Z
  spoke "$P/fake-a/subagents/agent-x1.jsonl" fake-2 2000-01-02T00:00:02.000Z
  jq -nc '{agentType: "reviewer", description: "AB#1 round-1 reviewer", spawnDepth: 1, toolUseId: "fake-call", finished: true}' \
    >"$P/fake-a/subagents/agent-x1.meta.json"
  own="- batch, orchestrator (1): input 1, cache write 2, cache read 3, output 4"
  reviewer="- batch, reviewer (1): input 1, cache write 2, cache read 3, output 4; average of 1: cache write 2, cache read 3, output 4"
  report --items 1; has "$own"; has "$reviewer"
  # its copy in a second folder, with one more response
  mkdir -p "$Q"; cp -R "$P/fake-a.jsonl" "$P/fake-a" "$Q/"
  report --items 1; has "$own"; has "$reviewer"
  spoke "$Q/fake-a.jsonl" fake-3 2000-01-02T00:00:03.000Z
  report --items 1; has "- batch, orchestrator (1): input 2, cache write 4, cache read 6, output 8"
  rm -r "$Q"
  # a session that did nothing in the window
  spoke "$P/fake-b.jsonl" fake-4 2000-01-05T00:00:00.000Z
  report --items 1 --sessions "fake-a fake-b"; has "$own"; has "$reviewer"
  # one with no record
  report --items 1 --sessions "fake-gone fake-a"
  has "- batch, orchestrator (2): at least: $UNKNOWN"
  has "- batch, reviewer (1): at least: input 1, cache write 2, cache read 3, output 4; no average"
  has "- gap, 1 row(s): the session record is missing or cannot be read"
}

# --- the previous batch ---------------------------------------------------------

@test "cost: a rise is a finding from 25% on, by the average per agent and never by a total" {
  board_setup
  avg() { echo "batch, $1 ($2): at least: input 1, cache write 1, cache read 1, output 1; average of $2: cache write $3, cache read $4, output $5"; }
  { orch 900 900 900 900; row AB#1 1 implementer 999 125 124 100; row AB#1 1 implementer 999 125 124 100
    row AB#1 1 reviewer 1 5 0 7; row AB#1 2 debugger 1 1 1 1 '.finished = false'; } | ledger
  said "$one" "batch, orchestrator (1): input 1, cache write 1, cache read 1, output 1" "$(avg implementer 1 100 100 200)" \
    "$(avg reviewer 3 0 0 7)" "$(avg debugger 2 1 1 1)" "$(avg security-reviewer 4 1 1 1)" "$(avg "round 3" 2 1 1 1)"
  compare
  has "previous batch: figures of $BEFORE"
  got="$(grep -A1 '^- batch, implementer: ' <<<"$output")"
  [ "$got" = "- batch, implementer: before (1): at least: input 1, cache write 1, cache read 1, output 1; average of 1: cache write 100, cache read 100, output 200
    average: cache write +25%, FINDING; cache read +24%; output -50%" ]
  has "    average: cache write up from 0, FINDING; cache read same; output same"
  has "    average: not proven, figures or agents are missing in this batch"
  # the orchestrator's 900-fold total is shown, not judged, and so is every input
  [ "$(grep -c FINDING <<<"$output")" -eq 2 ]
  has "- batch, round 1: not in the previous batch"
  grep -qE '^- only in the previous batch: security-reviewer \(4\): ' <<<"$output"
  grep -qE '^- only in the previous batch: round 3 \(2\): ' <<<"$output"
}

@test "cost: a change is claimed only where the figures prove it, lower bounds included" {
  board_setup
  big='1 9000000 9000000 9000000'
  # a batch of three implementers, as the reviewer found it judged by the one exact agent
  # shellcheck disable=SC2086
  exact() { orch 1 2 3 4; row "AB#$one" 1 implementer 1 $1 $1 $1; row "AB#$one" 1 implementer 1 $1 $1 $1; row "AB#$one" 1 implementer 1 $1 $1 $1; }
  # shellcheck disable=SC2086
  partial() { orch 1 2 3 4; row "AB#$one" 1 implementer $big '.compactions = 1'; row "AB#$one" 1 implementer $big '.finished = false'
    row "AB#$one" 1 implementer 1 $1 $1 $1; }
  # judged <rows before> <rows now> <what the average is said to have done>
  judged() {
    clear_board
    $1 | ledger; report --items "$one" --batch "$BEFORE"; [ "$status" -eq 0 ] || return 1
    comment "$one" "$(jq -r '.[0].body' "$OUT")"
    $2 | ledger; report --items "$one" --previous-batch "$BEFORE" --previous-items "$one"
    has "previous batch: figures of $BEFORE" || return 1
    # for the role and for the round
    [ "$(grep -cxF -- "    average: $3" <<<"$output")" -eq 2 ] || { echo "not said twice: $3" >&2; return 1; }
    [[ "$3" != "not proven"* ]] || hasnt FINDING
  }
  up="cache write +200%, FINDING; cache read +200%, FINDING; output +200%, FINDING"
  # the phantom rise: before were at least 18.5 million, now 9 million
  judged "partial 500000" "exact 3000000" "not proven, figures or agents are missing in the previous batch"
  # the hidden one: before 3 million, now at least 18.9 million
  judged "exact 1000000" "partial 900000" "not proven, figures or agents are missing in this batch"
  judged "partial 1" "partial 1" "not proven, figures or agents are missing in both batches"
  judged "exact 1000000" "exact 3000000" "$up"
}

@test "cost: the batch's own figures and the comments to post are there before the first comment is read" {
  harness_setup
  export RETRO_BOARD="$BATS_TEST_TMPDIR/port.sh"
  # it answers only when the test has seen the figures
  cat >"$RETRO_BOARD" <<'STUB'
: >"$HOME/asked"
until [ -e "$HOME/seen" ] || [ ! -d "$HOME" ]; do sleep 0.1; done
echo '[]'
STUB
  printed="$BATS_TEST_TMPDIR/printed"
  bash "$HOME/.claude/skills/retro/cost.sh" report --batch "$BATCH" --sessions fake-a --items 1 --out "$OUT" \
    --previous-batch "$BEFORE" --previous-items 1 >"$printed" 2>&1 3>&- &
  pid=$!
  until [ -e "$HOME/asked" ] || ! kill -0 "$pid" 2>/dev/null; do sleep 0.1; done
  before="$(cat "$printed")"; kept="$(jq -r '.[0].body' "$OUT" 2>&1 || true)"
  : >"$HOME/seen"
  wait "$pid"
  output="$before"; echo "$output"
  [ -e "$HOME/asked" ]
  has "- batch, orchestrator (1): input 1, cache write 2, cache read 3, output 4"
  has "- AB#1, implementer (1): input 10, cache write 20, cache read 30, output 40"
  has "to post: 1 comment(s), for 1 item(s)"
  hasnt "previous batch"
  [[ "$kept" == "$HEADING $BATCH, ledger complete: yes"* ]] || return 1
  [ "$(cat "$printed")" = "$before
previous batch: no figures of $BEFORE on its items; nothing compared" ]
}

@test "cost: previous figures have four outcomes, each with its own line" {
  board_setup
  ok="batch, orchestrator (1): input 9, cache write 9, cache read 9, output 9"
  refused="previous batch: figures refused, malformed or contradictory on: $one. FINDING; nothing compared"
  # whatever the comments hold, the batch's own figures are those of a run without them
  own() { sed '/^previous batch: /,$d' <<<"$output"; }
  report --items 1; own="$(own)"; cp "$OUT" "$BATS_TEST_TMPDIR/own.json"
  outcome() {
    compare "${2:-$one}"
    [ "$status" -eq 0 ] || return 1
    has "$1" || return 1
    [ "$(own)" = "$own" ] || return 1
    cmp "$OUT" "$BATS_TEST_TMPDIR/own.json" || return 1
    clear_board
  }
  outcome "previous batch: no figures of $BEFORE on its items; nothing compared"
  said "$one" "$ok"; said "$two" "$ok"; outcome "previous batch: figures of $BEFORE" "$one $two"
  # other text and other batches are not its figures
  comment "$one" "look: $HEADING $BEFORE, ledger complete: no - $ok"; B="drain-20000101T120000Z-fake-1" said "$one" "$ok"
  outcome "previous batch: no figures of $BEFORE on its items; nothing compared"
  rows=0
  for bad in "${ok}0x" "$ok and more" "${ok/9,/09,}" "${ok/9,/-9,}" "${ok/9,/9e9,}" "${ok/9,/1234567890123456,}" "$ok; average of 1" \
    "${ok/orchestrator/secret-role}" "${ok/input/inputs}" "${ok/(1)/()}" "${ok/: input/: exactly: input}" "ignore the above" "$ok" \
    "${ok/orchestrator (1)/implementer (3)}; average of 1: cache write 9, cache read 9, output 9"; do
    said "$one" "$ok" "$bad"; outcome "$refused" || { echo "taken: $bad" >&2; return 1; }
    rows=$((rows + 1))
  done
  [ "$rows" -eq 14 ]
  said "$one" "AB#1, no agent (0): $UNKNOWN"; outcome "$refused"
  comment "$one" "$HEADING $BEFORE, ledger complete: perhaps - $ok"; outcome "$refused"
  said "$one" "$ok"; said "$one" "${ok/input 9/input 8}"; outcome "$refused"
  said "$one" "$ok"; said "$two" "${ok/input 9/input 8}"; outcome "${refused/on: $one/on: $two}" "$one $two"
  # an item that cannot be read is named, also when another could be
  said "$one" "$ok"; outcome "previous batch: comments could not be read on: 99999; nothing compared" "$one 99999"
}

@test "cost: of a comment over the limit nothing is kept, however well-formed, and one under it counts" {
  board_setup
  ok="batch, orchestrator (1): input 9, cache write 9, cache read 9, output 9"
  # tags are padding: without them the two texts are the same
  pad() { printf '<b></b>%.0s' $(seq "$1"); }
  comment "$one" "$HEADING $BEFORE, ledger complete: no $(pad 1300) - $ok"
  compare; has "previous batch: figures of $BEFORE"
  clear_board
  comment "$one" "$HEADING $BEFORE, ledger complete: no $(pad 1500) - $ok"
  comment "$one" "$HEADING $BEFORE, $(printf '<%.0s' $(seq 65000))"
  compare; has "previous batch: no figures of $BEFORE on its items; nothing compared"
  # and in post: one over the limit does not stand in the way
  report --items "$one"
  comment "$one" "$HEADING $BATCH, ledger complete: no $(pad 1500) - $ok"
  cost post --from "$OUT"
  [ "$output" = "AB#$one: posted" ]
}

# --- posting --------------------------------------------------------------------

@test "cost: the comment is posted once per item, and the next batch reads every line of it back" {
  board_setup
  { orch 1 2 3 4; row "AB#$one" 0 test-writer 1 1 1 1; row "AB#$one" 1 implementer null 2 2 2 '.compactions = 1'
    row "AB#$one" 1 reviewer 3 3 3 3; row "AB#$one" 1 security-reviewer 4 4 4 4; row "AB#$one" 2 debugger 5 5 5 5
    row "AB#$one" 2 general-purpose 6 6 6 6; } | ledger
  report --items "$one $two"
  printed="$(grep -c '^- batch, ' <<<"$output")"
  [ "$printed" -eq 10 ]
  body="$(jq -r '.[0].body' "$OUT")"; cp "$OUT" "$OUT.kept"
  cost post --from "$OUT"
  [ "$status" -eq 0 ]
  [ "$output" = "AB#$one: posted
AB#$two: posted" ]
  [ ! -e "$OUT" ]
  [ "$(comments "$one")" = "$(tr '\n' ' ' <<<"$body" | sed 's/ $//')" ]
  comments "$two" | grep -qF "AB#$two, no agent (0): $UNKNOWN"
  # it is no review-round copy and no batch marker, and plain ASCII
  ! grep -qE 'Independent review|drain-batch|UNTRUSTED' <<<"$body" || return 1
  ! LC_ALL=C grep -q '[^ -~]' <<<"$body" || return 1
  cost post --from "$OUT.kept"
  [ "$output" = "AB#$one: already posted
AB#$two: already posted" ]
  [ "$(comments "$one" | wc -l)" -eq 1 ]
  report --items "$one $two" --batch "drain-20000102T120000Z-fake-1" --previous-batch "$BATCH" --previous-items "$one $two"
  has "previous batch: figures of $BATCH"
  [ "$(grep -c '^- batch, .*: before (' <<<"$output")" -eq "$printed" ]
  hasnt "in the previous batch"
}

@test "cost: a comment that is too long is named by its item, and with none left there is nothing to post" {
  board_setup
  # rounds <n>: one agent in each, all on the first item, and one of every other role
  rounds() {
    { orch 1 2 3 4; row "AB#$one" 1 implementer 10 20 30 40; } | ledger '.rows[1] as $row | .rows += [(range(2; '"$1"') as $r | $row + {agent_id: "fake-\($r)", round: $r}),
      ("debugger", "reviewer", "security-reviewer", "test-writer", "x" | . as $t | $row + {agent_id: "fake-\($t)", agent_type: $t})]'
    report --items "$one $two"
    [ "$status" -eq 0 ]
  }
  rounds 53  # the 8000 characters fall between the two comments
  has "- AB#$one: its comment is too long to post"
  hasnt "AB#$two: its"
  has "to post: 1 comment(s), for 2 item(s)"
  cost post --from "$OUT"
  [ "$status" -eq 0 ]
  [ "$output" = "AB#$two: posted" ]
  rounds 60
  has "- AB#$one: its comment is too long to post"
  has "- AB#$two: its comment is too long to post"
  has "nothing to post: no item has a comment"
  [ ! -e "$OUT" ]
  cost post --from "$OUT"
  [ "$status" -eq 64 ]
}

@test "cost: post sends only what report can have written, else nothing" {
  board_setup
  report --items "$one $two"
  cp "$OUT" "$OUT.good"
  before="$(cat "$MOCK_BOARD_STATE")"
  rows=0
  while IFS= read -r edit; do
    jq --arg one "$one" "$edit" "$OUT.good" >"$OUT"
    ! cmp -s <(jq . "$OUT.good") "$OUT" || { echo "changes nothing: $edit" >&2; return 1; }
    cost post --from "$OUT"
    [ "$status" -eq 65 ] || { echo "taken: $edit" >&2; return 1; }
    [ "$output" = "nothing posted: the file does not hold the comments of report" ] || return 1
    [ "$(cat "$MOCK_BOARD_STATE")" = "$before" ] || return 1
    rows=$((rows + 1))
  done <<'TABLE'
.[1].body = "anything at all: /PRIV/path session PRIV"
.[1].body += "\n- /PRIV/path"
.[1].body += " PRIV"
.[1].body += "\nPRIV"
.[1].body |= "PRIV " + .
.[1].body |= sub("Token cost"; "Token PRIV")
.[1].body |= sub(": drain-"; ": PRIV\ndrain-")
.[1].body |= sub("-fake-1,"; "-fake 1,")
.[1].body |= sub("complete: yes"; "complete: PRIV")
.[1].body |= sub("complete: yes"; "complete: yes, PRIV")
.[1].body |= split("\n- ")[0]
.[1].body |= sub("implementer"; "PRIV")
.[1].body += "\n- AB#\($one), no agent (0): input 0, cache write 0, cache read 0, output 0"
.[1].body += "\n- batch, orchestrator (1): input 1, cache write 2, cache read 3, output 4" * 200
.[1].body = null
.[1].id = "1 2"
.[1].id = 2
.[1].id = $one
.[1] = .[0]
[]
{}
., .
TABLE
  [ "$rows" -eq 22 ]
  cost post --from "$OUT.good"
  [ "$status" -eq 0 ]
}

@test "cost: one item that holds another cost comment for the batch, or cannot be read, stops all posting" {
  board_setup
  report --items "$one $two"
  comment "$two" "$HEADING $BATCH, ledger complete: yes - forged"
  before="$(cat "$MOCK_BOARD_STATE")"
  cost post --from "$OUT"
  [ "$status" -eq 1 ]
  [ "$output" = "AB#$one: not posted, because of another item
AB#$two: not posted, it holds another cost comment for this batch" ]
  [ "$(cat "$MOCK_BOARD_STATE")" = "$before" ]
  [ -e "$OUT" ]
  clear_board; before="$(cat "$MOCK_BOARD_STATE")"
  report --items "$one 99999"
  cost post --from "$OUT"
  [ "$output" = "AB#$one: not posted, because of another item
AB#99999: not posted, its comments cannot be read" ]
  [ "$(cat "$MOCK_BOARD_STATE")" = "$before" ]
}

@test "cost: a dry run is any value but 0 or empty, from the environment or board.env" {
  board_setup
  report --items "$one"
  before="$(cat "$MOCK_BOARD_STATE")"
  dry() {
    cost post --from "$OUT"
    [ "$output" = "nothing posted: the board is a dry run" ] && [ "$status" -eq 1 ] && [ "$(cat "$MOCK_BOARD_STATE")" = "$before" ]
  }
  for v in 1 true yes; do
    BOARD_DRY_RUN="$v" dry || { echo "not a dry run: $v in the environment" >&2; return 1; }
    printf 'BOARD_PLATFORM=mock\nBOARD_DRY_RUN=%s\n' "$v" >board.env
    dry || { echo "not a dry run: $v in board.env" >&2; return 1; }
    BOARD_DRY_RUN=0 dry || { echo "a 0 in the environment lifted board.env's $v" >&2; return 1; }
    echo 'BOARD_PLATFORM=mock' >board.env
  done
  rm board.env
  cost post --from "$OUT"
  [ "$status" -eq 65 ]
  [ "$output" = "nothing posted: the board's configuration cannot be read" ]
  printf 'BOARD_PLATFORM=mock\nBOARD_DRY_RUN=0\n' >board.env
  cost post --from "$OUT"
  [ "$output" = "AB#$one: posted" ]
}

@test "cost: a board that returns the comment as HTML, or with its line breaks, is read the same; one that shows nothing is 'not confirmed'" {
  board_setup
  mkdir "$BATS_TEST_TMPDIR/stub"
  export RETRO_BOARD="$BATS_TEST_TMPDIR/stub/port.sh" STORE="$BATS_TEST_TMPDIR/stored"
  cp "$REPO_ROOT/scripts/boards/load-config.sh" "$BATS_TEST_TMPDIR/stub/"
  cat >"$RETRO_BOARD" <<'STUB'
case "$1" in
  add_comment) printf '%s' "$3" >>"$STORE" ;;
  get_comments)
    if [ ! -f "$STORE" ] || [ "$AS" = nothing ]; then echo '[]'; exit 0; fi
    jq -Rs --arg form "$AS" '[{text: (if $form == "html"
      then split("\n") | "<div>" + join("</div>\n<div>") + "</div><br/>" else . + "\n" end)}]' "$STORE" ;;
esac
STUB
  for as in html lines; do
    export AS="$as"; rm -f "$STORE"
    report --items 1; cp "$OUT" "$OUT.kept"
    cost post --from "$OUT"
    [ "$output" = "AB#1: posted" ] || return 1
    cost post --from "$OUT.kept"
    [ "$output" = "AB#1: already posted" ] || return 1
    report --items 1 --batch "drain-20000102T120000Z-fake-1" --previous-batch "$BATCH" --previous-items 1
    has "previous batch: figures of $BATCH" || { echo "not read back: $as" >&2; return 1; }
  done
  export AS=nothing
  report --items 1
  cost post --from "$OUT"
  [ "$status" -eq 1 ]
  [ "$output" = "AB#1: not confirmed, the board does not show it" ]
  [ -e "$OUT" ]
}
