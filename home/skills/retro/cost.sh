#!/usr/bin/env bash
# cost.sh — what did a drain batch cost? The /retro skill's arithmetic (SKILL.md
# § Cost): it adds up the token ledger (scripts/drain/token-ledger.sh), compares
# it with the previous batch, and posts the totals on the batch's items.
# DEFERRED: AB#770 — CI's lint-shell.sh does not cover home/skills/**; shellcheck this file by hand until it does.
#
#   cost.sh report (--batch ID | --no-batch) (--sessions IDS | --some-sessions IDS)
#                  --items IDS|none [--previous-batch ID|none [--previous-items IDS]]
#                  [--to TIME] [--out FILE]
#     --batch           the drain's BATCH_ID. The time it was minted, inside the
#                       id, starts the window. Takes --previous-batch with it
#     --no-batch        a run with no batch: the window has no start, so every
#                       figure is marked "perhaps with other work"
#     --sessions        the ids of ALL the batch's sessions, from its resume note
#     --some-sessions   the ids known, when the list may lack one
#     --items           the ids of the items the batch worked
#     --previous-batch  the id of the batch to compare with, and --previous-items
#                       the items it worked: its figures are read from their comments
#     --to              the end of the window, YYYY-MM-DDTHH:MM:SSZ in UTC. Default
#                       now; an earlier time only when the batch ended before now
#     --out             where the comments to post are kept, for `post`
#   cost.sh post --from FILE
#
# IN: the session records of Claude Code, through the ledger; the comments on
# --previous-items (for `post`: on the items posted on), through the board port.
# OUT: `report` prints lines, `post` one line per item. No file but --out is
# written: the ledger holds private text and is only ever held in memory.
# LEAVES THE MACHINE: the comments, by `post` alone. They hold figures, counts,
# rounds, item numbers, the batch id, the ledger's `complete`, the names of the
# harness's own agents, and fixed words. No other text of a record gets further
# than the ledger, and session ids stay local.
#
# Comments are untrusted: anyone who can comment can forge one. A forged one can
# change the comparison or stop `post`; the batch's own figures it cannot touch.
#
# Exit codes:
#   0   report: printed. post: every comment is on its item, and FILE is removed
#   1   post: at least one is not, each named with its reason; FILE is kept
#   64  usage: an argument is missing or malformed, named on stderr
#   65  report: no figures, stdout is the one line `cost: no — <why> (exit <n>)`.
#       post: the board's configuration or FILE cannot be read, nothing posted
#
# RETRO_BOARD (tests): another board port than ~/.claude/boards/port.sh.
set -uo pipefail

usage() { echo "cost.sh: $1" >&2; echo "usage: see the header of cost.sh, or /retro § Cost" >&2; exit 64; }
no() { echo "cost: no — $1 (exit $2)"; exit 65; }

here="$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || no "the skill's folder cannot be entered" 65
# Every jq here runs without the user's ~/.jq (AB#1054): see home/hooks/jq-neutral.sh.
# shellcheck source=/dev/null
[ ! -f "$(dirname -- "${BASH_SOURCE[0]}")/../../hooks/jq-neutral.sh" ] \
  || . "$(dirname -- "${BASH_SOURCE[0]}")/../../hooks/jq-neutral.sh"
board="${RETRO_BOARD:-$HOME/.claude/boards/port.sh}"

# --- the comment: its form, and how one is read back ---------------------------

# shellcheck disable=SC2016  # jq's variables, not the shell's
comment_jq='
  # the harness agents, home/agents/*.md; any other type is "other", its name is free text
  def roles: ["debugger", "implementer", "reviewer", "security-reviewer", "test-writer"];
  def heading: "Token cost by /retro, (n) = agents or sessions, average = per agent with exact figures: ";

  # a comment without its tags and with single spaces. split and add, never gsub:
  # that is quadratic in jq 1.6 (drain references/untrusted-block.jq)
  def plain: split("<")
    | (.[0] // "") + (.[1:] | map((split(">")[0] | length) as $n
        | if $n < length then " " + .[$n + 1:] else "<" + . end) | add // "")
    | [split("\n")[] | split(" ")[] | select(. != "")] | map(" " + .) | add // "" | .[1:];
  # an answer of get_comments (slurped) -> the cost comments in it. Length and
  # heading come first: anyone can post any amount of text. `report` keeps no
  # comment above 8000 characters, and a board may add tags
  def cost_comments:
    if length != 1 or (.[0] | type) != "array" then error("no answer") else .[0] end
    | map(.text? | strings | select(length <= 10000 and contains("Token cost by /retro"))
          | plain | select(startswith(heading)) | .[(heading | length):]);

  # a line of a comment -> its parts, or nothing if it has another form
  def line: "(0|[1-9][0-9]{0,14})" as $n | "(unknown|0|[1-9][0-9]{0,14})" as $f
    | capture("\\A(?<who>batch|AB#[1-9][0-9]{0,14}), (?<name>orchestrator|other|no agent|round (0|[1-9][0-9]{0,3})|"
        + (roles | join("|")) + ") (?<says>[(]" + $n + "[)]: (at least: )?input " + $f + ", cache write " + $f
        + ", cache read " + $f + ", output " + $f + "(?<average>(; no average|; average of " + $n
        + ": cache write " + $n + ", cache read " + $n + ", output " + $n + ")?))\\z")
    | .average |= if startswith("; average") then [match("[0-9]+"; "g").string | tonumber] | .[1:] else null end;'

# --- report --------------------------------------------------------------------

# get_comments of an item (slurped) -> the batch lines of its cost comment for
# $batch, or "none", or "refused"
# shellcheck disable=SC2016
previous_jq="$comment_jq"'
  [cost_comments[] | select(startswith($batch + ", ")) | .[($batch | length) + 2:]] | unique
  | if . == [] then "none" elif length > 1 then "refused"
    else .[0] | split(" - ") | .[0] as $first | .[1:]
      | if ($first == "ledger complete: yes" or $first == "ledger complete: no") and length <= 200 then
          [.[] | . as $text | [line][0] | if . then . + {$text} else null end]
        else [null] end
      | if any(. == null) or (map([.who, .name]) | length != (unique | length)) then "refused"
        else map(select(.who == "batch") | .text) | if . == [] then "refused" else join("\n") end end
    end'

# the ledger -> {report, comments}
# shellcheck disable=SC2016
report_jq="$comment_jq"'
  def among($list): . as $x | any($list[]; . == $x);
  # every figure printed passes one of these, so no text can pass as a figure
  def count: if type == "number" and . >= 0 and . == floor and . < 9007199254740992 then . else error("no count") end;
  def figure: if . == null then . else count end;

  # rows -> one entry per agent (or session): what it cost, and whether that may lack something
  def sum: [range(4) as $i | map(.f[$i]) | if . == [] or any(. == null) then null else add end];
  def entries: group_by(del(.f, .low)) | map(.[0] + {low: any(.low), f: sum});
  def cost($unfinished): {low: ((.compactions | figure // 0) > 0 or $unfinished),
    f: ([.input_tokens, .cache_creation_input_tokens, .cache_read_input_tokens, .output_tokens] | map(figure))};

  # entries -> text. $low: an entry that belongs here may be missing
  def total($low): "(\(length)): "
    + (if $mixed then "perhaps with other work: " elif $low or any(.low) then "at least: " else "" end)
    + ([["input", "cache write", "cache read", "output"], sum] | transpose
       | map("\(.[0]) \(.[1] // "unknown")") | join(", "));
  # over the agents whose own figures are exact, so it is exact whatever is missing
  def average: map(select((.low | not) and all(.f[]; . != null)) | .f[1:])
    | if . == [] then "; no average" else . as $all
      | "; average of \(length): " + ([["cache write", "cache read", "output"],
          [range(3) as $i | $all | map(.[$i]) | add / length | round]] | transpose | map("\(.[0]) \(.[1])") | join(", ")) end;
  def by_role: [(roles + ["other"])[] as $r | {name: $r, of: map(select(.role == $r))} | select(.of != [])];

  # what the average of a role or round did. A rise of 25% or more is a finding
  def change($before): if . == null or $before == null then "not compared, a batch has no agent with exact figures"
    else [["cache write", "cache read", "output"], $before, .] | transpose
      | map(.[1] as $x | .[2] as $y | .[0] + (if $y == $x then " same" elif $x == 0 then " up from 0, FINDING"
          elif $y < $x then " -\(($x - $y) * 100 / $x | floor)%"
          else " +\(($y - $x) * 100 / $x | floor)%" + (if $y * 4 >= $x * 5 then ", FINDING" else "" end) end))
      | join("; ") end;

  if (.rows | type) != "array" or .rows == [] or (.complete | type) != "boolean" then error("no ledger") else . end
  | . as $ledger
  | ($items | split(" ") | map(select(. != ""))) as $ids
  | ($ids | map(select(test("\\A[1-9][0-9]{0,14}\\z")))) as $numbers
  | ($numbers | map("AB#" + .)) as $mine
  | [.rows[] | select(.role == "orchestrator")] as $sessions
  | [.rows[] | select(.role != "orchestrator")] as $calls
  # a session with nothing in the window adds nothing; a copy in a second folder has
  # the same id, and the ledger counts a response once however many records hold it
  | ([$sessions[] | select(.gaps != ["the record holds no response in the window"])
      | {id: .session} + cost(false)] | entries) as $orchestrator
  | ([$calls[] | select(.agent_id != null) | {id: .agent_id, round: (.round | figure), item,
        role: (if .agent_type | among(roles) then .agent_type else "other" end), untyped: (.agent_type == null),
        place: (if any(.gaps[]; test("may not belong to the window")) then "of an unknown launch time"
          elif .item | among($mine) then "ours"
          elif .item | among([null, "unattributed"]) then "under no item"
          else "under an item this batch did not work" end)}
      + cost(.finished != true)] | entries) as $agents
  | ($agents | map(select(.place == "ours"))) as $ours
  | ($calls | map(select(.agent_id == null)) | length) as $no_agent
  # A total is "at least" when something that belongs to it may be missing: a row
  # that is compacted or unfinished (`cost`), or one of these
  # DEFERRED: AB#1173 — the READING IT section of token-ledger.sh does not list all of these conditions
  | ($some_sessions or ($ledger.skipped_files | count) > 0 or any($sessions[]; .evidence == null)) as $lost
  | ($lost or $no_agent > 0 or ($agents | length) > ($ours | length)) as $stray
  | ($stray or any($ours[]; .untyped)) as $any_role

  | ([{name: "orchestrator", text: ($orchestrator | total($lost))}]
     + [$ours | by_role[] | {name, text: (.of | total($any_role) + average)}]
     + [$ours | group_by(.round)[] | {name: "round \(.[0].round)", text: (total($stray) + average)}]) as $lines
  | [$mine[] | . as $i | {item: ., lines: ($ours | map(select(.item == $i))
      | if . == [] then ["\($i), no agent " + total(false)]
        else [by_role[] | "\($i), \(.name) " + (.of | total($any_role))] end)}] as $per_item
  | ($previous | split("\n") | map(line | {key: .name, value: .}) | from_entries) as $before
  | "ledger complete: \(if .complete then "yes" else "no" end)" as $complete
  | {comments: [$per_item[] | {id: .item[3:],
       body: ([heading + $batch + ", " + $complete] + .lines + ($lines | map("batch, \(.name) \(.text)")) | join("\n- "))}],
     report: ([$complete + ", \(.skipped_files) file(s) skipped, \(.outside_window | count) agent(s) launched outside the window"]
       + [$lines[] | .name as $name | $before[$name] as $old | "- batch, \($name) \(.text)"
           + (if $before == {} then "" elif $old == null then "; not in the previous batch"
              else "\n    before \($old.says)" + (if $name == "orchestrator" then "" else
                "\n    average: " + ("batch, \($name) \(.text)" | line.average | change($old.average)) end) end)]
       + [$before | to_entries[] | select(.key | among($lines | map(.name)) | not)
           | "- only in the previous batch: \(.key) \(.value.says)"]
       + [$per_item[].lines[] | "- " + .]
       + [$ids[] | select(among($numbers) | not) | "- \(.): not known per item, the ledger reads an item only from"
           + " AB# and a plain number; its agents are under no item"]
       + [$agents | map(select(.place != "ours")) | group_by(.place)[] | .[0].place as $p | by_role[]
           | "- \($p), \(.name) " + (.of | total($lost))]
       + (if $no_agent > 0 then ["- calls that name no agent: \($no_agent), in no total"] else [] end)
       + ([.rows[].gaps[] | if type == "string" then . else error("gap") end] | group_by(.)
           | map("- gap, \(length) row(s): \(.[0])")) | join("\n"))}'

time_re='^[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])T([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9]Z$'
batch_re='^drain-([0-9]{4})([0-9]{2})([0-9]{2})T([0-9]{2})([0-9]{2})([0-9]{2})Z-([A-Za-z0-9._-]{1,64})$'
# minted <batch id>: sets minted_at and slug, or fails
minted() {
  [[ $1 =~ $batch_re ]] || return 1
  slug="${BASH_REMATCH[7]}"
  minted_at="${BASH_REMATCH[1]}-${BASH_REMATCH[2]}-${BASH_REMATCH[3]}T${BASH_REMATCH[4]}:${BASH_REMATCH[5]}:${BASH_REMATCH[6]}Z"
  [[ $minted_at =~ $time_re ]]
}
# ids <argument's name> <list>: sets ids, each once and in order, without a leading AB#
ids() {
  local id
  ids=""
  set -f
  for id in $2; do
    id="${id#AB#}"
    [[ $id =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$ ]] || usage "$1 holds something that is no id"
    case " $ids " in *" $id "*) ;; *) ids="${ids:+$ids }$id" ;; esac
  done
  set +f
  [ -n "$ids" ] || usage "$1 is missing or empty"
}

report() {
  local batch="" no_batch=0 sessions="" some="" items="" prev="" prev_items="" to="" out="" from="" slug="" minted_at="" ids=""
  while [ "$#" -gt 0 ]; do
    if [ "$1" = --no-batch ]; then no_batch=1; shift; continue; fi
    [ "$#" -ge 2 ] && [ -n "$2" ] || usage "$1 has no value, or is no argument of report"
    case "$1" in
      --batch) batch="$2" ;;
      --sessions) sessions="$2" ;;
      --some-sessions) some="$2" ;;
      --items) items="$2" ;;
      --previous-batch) prev="$2" ;;
      --previous-items) prev_items="$2" ;;
      --to) to="$2" ;;
      --out) out="$2" ;;
      *) usage "report takes no argument $1" ;;
    esac
    shift 2
  done
  local now window mixed=false some_sessions=false
  now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  [ -z "$to" ] || [[ $to =~ $time_re ]] || usage "--to is no UTC time (YYYY-MM-DDTHH:MM:SSZ)"
  to="${to:-$now}"
  if [ "$no_batch" -eq 1 ]; then
    [ -z "$batch$prev$prev_items" ] || usage "--no-batch goes with no batch id and no previous batch"
    mixed=true
    window="window: start not known, to $to. This run has no batch id, so it cannot tell the batch's work from the rest of the session"
  else
    [ -n "$prev" ] || [ -z "$batch" ] || usage "--previous-batch is missing (none, if there is none)"
    if [ "${prev:-none}" != none ]; then
      minted "$prev" || usage "--previous-batch is no batch id"
      local prev_at="$minted_at" prev_slug="$slug"
      ids --previous-items "$prev_items"; prev_items="$ids"
    else
      [ -z "$prev_items" ] || usage "--previous-items goes with a --previous-batch"
    fi
    [ -n "$batch" ] || usage "--batch is missing (or --no-batch, for a run with none)"
    minted "$batch" || usage "--batch is no batch id"
    from="$minted_at"
    [[ ! $from > $to ]] || usage "--batch was minted after the end of the window"
    if [ "$prev" != none ]; then
      [ "$prev_slug" = "$slug" ] || usage "--previous-batch is of another component than --batch"
      [[ $prev_at < $from ]] || usage "--previous-batch is not older than --batch"
    fi
    window="window: $from to $to"
  fi
  [ -z "$sessions" ] || [ -z "$some" ] || usage "--sessions and --some-sessions exclude each other"
  if [ -n "$some" ]; then some_sessions=true; ids --some-sessions "$some"; else ids --sessions "$sessions"; fi
  sessions="$ids"
  if [ "$items" = none ]; then items=""; else ids --items "$items"; items="$ids"; fi
  if [ -n "$out" ]; then
    [ ! -d "$out" ] && [ -d "$(dirname -- "$out")" ] || usage "--out is no file in an existing folder"
    rm -f -- "$out" || usage "--out holds an older file that cannot be removed"
  fi
  { type -P jq && jq -n true; } >/dev/null 2>&1 || no "jq is required" 65

  # A session in two folders is read from both. One with no record is passed on too:
  # the ledger then says that it is missing.
  local id f found args=() projects="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects"
  for id in $sessions; do
    found=0
    for f in "$projects"/*/"$id.jsonl"; do
      if [ -f "$f" ]; then args+=(--session "$f"); found=1; fi
    done
    [ "$found" -eq 1 ] || args+=(--session "$projects/$id.jsonl")
  done
  [ -z "$from" ] || args+=(--from "$from")
  local ledger rc=0
  ledger="$(bash "$here/../../../scripts/drain/token-ledger.sh" "${args[@]}" --to "$to" --quiet 2>/dev/null)" || rc=$?
  case "$rc" in
    0) ;;
    64) no "the ledger refused a session path or the window" 64 ;;
    65) no "the ledger could not read the session records" 65 ;;
    *) no "the ledger did not run" "$rc" ;;
  esac

  # The previous batch: every item is read, and every copy must be well-formed and
  # the same. What is wrong with a comment is said here and stops nothing.
  local previous="" seen="" unread="" refused="" compared
  for id in $prev_items; do
    if ! f="$(bash "$board" get_comments "$id" 2>/dev/null)" \
      || ! f="$(printf '%s' "$f" | jq -ers --arg batch "$prev" "$previous_jq" 2>/dev/null)"; then
      unread="$unread $id"
    elif [ "$f" = refused ]; then refused="$refused $id"
    elif [ "$f" != none ]; then
      if [ -n "$seen" ] && [ "$f" != "$seen" ]; then refused="$refused $id"; fi
      seen="${seen:-$f}"
    fi
  done
  if [ -n "$refused" ]; then compared="figures refused, malformed or contradictory on:$refused. FINDING; nothing compared"
  elif [ -n "$unread" ]; then compared="comments could not be read on:$unread; nothing compared"
  elif [ -n "$seen" ]; then compared="figures of $prev"; previous="$seen"
  elif [ -n "$prev_items" ]; then compared="no figures of $prev on its items; nothing compared"
  else compared="none given; nothing compared"; fi

  local result
  result="$(printf '%s' "$ledger" | jq -c --arg batch "$batch" --arg items "$items" --arg previous "$previous" \
    --argjson mixed "$mixed" --argjson some_sessions "$some_sessions" "$report_jq" 2>/dev/null)" && [ -n "$result" ] \
    || no "the ledger is not in the form this step takes" 65
  echo "$window"
  [ "$some_sessions" = false ] || echo "sessions: the list may lack one"
  echo "previous batch: $compared"
  printf '%s' "$result" | jq -r .report
  [ -n "$out" ] || return 0
  [ -n "$batch" ] || { echo "nothing to post: no batch id"; return 0; }
  # shellcheck disable=SC2016
  printf '%s' "$result" | jq -e '.comments | map(select(.body | length <= 8000))' >"$out" 2>/dev/null \
    || { rm -f -- "$out"; echo "nothing to post: --out could not be written"; return 0; }
  echo "to post: $(jq length "$out") comment(s), for $(printf '%s\n' "$items" | wc -w | tr -d ' ') item(s)"
}

# --- post ----------------------------------------------------------------------

# held <id> <body>: same = this very comment is on the item, other = it holds a
# different one for this batch. The board may be read one page deep only (AB#826).
held() {
  local answer
  answer="$(bash "$board" get_comments "$1" 2>/dev/null)" || { echo unread; return; }
  # shellcheck disable=SC2016
  printf '%s' "$answer" | jq -ers --arg body "$2" "$comment_jq"'
    ($body | plain | .[(heading | length):]) as $mine | ($mine | split(" ledger complete")[0] + " ") as $batch
    | cost_comments | if any(startswith($batch) and . != $mine) then "other"
      elif any(. == $mine) then "same" else "none" end' 2>/dev/null || echo unread
}

post() {
  [ "$#" -eq 2 ] && [ "$1" = --from ] && [ -n "$2" ] || usage "post takes one argument, --from FILE"
  local file="$2" ids id body state dry stop=0 missing=0
  [ -f "$file" ] || usage "--from names no file: run report with --out first"
  ids="$(jq -er 'if type == "array" and all(.[]; (.id | test("\\A[1-9][0-9]*\\z")) and (.body | type == "string"))
    then map(.id) | join(" ") else error("form") end' "$file" 2>/dev/null)" \
    || { echo "nothing posted: the file does not hold the comments of report"; exit 65; }
  # A dry run is any value but 0 or empty, as in scripts/feedback/bridge.sh; a 0 in
  # the environment must not lift one that board.env asks for.
  [ "${BOARD_DRY_RUN:-}" != 0 ] || unset BOARD_DRY_RUN
  # shellcheck source=/dev/null
  dry="$(. "$(dirname -- "$board")/load-config.sh" >/dev/null 2>&1 && printf '%s.' "${BOARD_DRY_RUN:-}")" \
    || { echo "nothing posted: the board's configuration cannot be read"; exit 65; }
  case "$dry" in .|0.) ;; *) echo "nothing posted: the board is a dry run"; exit 1 ;; esac

  # Look at every item first: figures that differ between the items of a batch would
  # make the next retro refuse them all.
  local states=()
  for id in $ids; do
    state="$(held "$id" "$(jq -r --arg id "$id" '.[] | select(.id == $id) | .body' "$file")")"
    states+=("$state")
    case "$state" in same|none) ;; *) stop=1 ;; esac
  done
  local i=0
  for id in $ids; do
    state="${states[$i]}"; i=$((i + 1))
    case "$state" in
      same) echo "AB#$id: already posted"; continue ;;
      other) echo "AB#$id: not posted, it holds another cost comment for this batch" ;;
      none)
        if [ "$stop" -eq 1 ]; then echo "AB#$id: not posted, because of another item"
        else
          body="$(jq -r --arg id "$id" '.[] | select(.id == $id) | .body' "$file")"
          bash "$board" add_comment "$id" "$body" >/dev/null 2>&1
          if [ "$(held "$id" "$body")" = same ]; then echo "AB#$id: posted"; continue; fi
          echo "AB#$id: not confirmed, the board does not show it"
        fi ;;
      *) echo "AB#$id: not posted, its comments cannot be read" ;;
    esac
    missing=1
  done
  [ "$missing" -eq 0 ] || exit 1
  rm -f -- "$file"
}

case "${1:-}" in
  report) shift; report "$@" ;;
  post) shift; post "$@" ;;
  *) usage "the first argument is report or post" ;;
esac
