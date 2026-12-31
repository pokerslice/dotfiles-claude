#!/usr/bin/env bats
#
# AB#945, spec pass — REQ-568, what /retro reports of a batch's cost.
#
# /retro is text an agent follows. These tests read the fixed parts of its
# contract: the ```retro output block and the commands it gives. They cannot
# show that an agent running the skill adds the figures up correctly, keeps a
# gap a gap, or ignores what an agent says about its own cost. The figures
# themselves are tested in token-ledger.bats.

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
}
