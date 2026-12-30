#!/usr/bin/env bash
#
# token-ledger.sh — what did a drain batch cost? One row per dispatched agent
# and one for the orchestrating session, in tokens (REQ-568, the cost slice).
#
# Every figure is read from the records Claude Code itself writes (transcripts),
# never from what an agent says about its cost:
#
#   <dir>/<session>.jsonl                              the orchestrator's record
#   <dir>/<session>/subagents/agent-<id>.jsonl         one per agent
#   <dir>/<session>/subagents/agent-<id>.meta.json     its type and description
#
# Any other file there (agent-<id>.forked-skill.json, model-calls, ...) is not
# an agent and is not read.
#
# It reads and prints. It writes no file (a temporary one included), makes no
# network call and reads no board. It reports tokens per class, no prices. The
# other measures of REQ-568, its periods and its classes of work are not here
# (AB#954).
#
# ---------------------------------------------------------------------------
# I/O
# ---------------------------------------------------------------------------
#   token-ledger.sh --session FILE.jsonl [--session FILE.jsonl]...
#                   [--from TIME] [--to TIME] [--quiet]
#
#   --session  the orchestrator's record. Repeat it for a batch that ran over
#              several sessions: each gets its own orchestrator row, because
#              each has its own record.
#   --from     the batch window, both ends optional: the times of the batch's
#   --to       first `claimed` and last outcome marker (board-ops.md § Batch
#              outcome markers), which the caller reads from the board. UTC, as
#              YYYY-MM-DDTHH:MM:SS[.fff]Z.
#
# stdout: the ledger, as JSON:
#   { "window": {"from", "to"},      null = that end is open
#     "outside_window": n,           agents left out because of the window
#     "skipped_files": n,            agent-*.jsonl / agent-*.meta.json files with
#                                    a name that holds no agent id: not read
#     "rows": [ {                    orchestrator rows, then agents by launch time
#       "role":           "orchestrator" | "dispatch" (every agent)
#       "session", "agent_id", "agent_type", "description"
#       "item", "round":  from the description, see ATTRIBUTION
#       "started_by":     "orchestrator" | "skill" | <the id of the agent that
#                         started it> | null
#       "spawn_depth", "finished":   as the agent's meta.json states them; an
#                         agent whose `finished` is not true may still be
#                         running, and its figures are those so far
#       "model":          several are joined with ", ", and the figures are
#                         then the sum over them
#       "turns":          model responses
#       "input_tokens", "cache_creation_input_tokens",
#       "cache_read_input_tokens", "output_tokens"
#       "peak_context":   the largest cache read + cache write of one response
#       "compactions":    see WHAT IS NOT IN THE FIGURES
#       "first", "last":  times of the first and last response counted
#       "evidence":       the record the figures came from; null = no record
#       "gaps":           why a figure is null, in words
#   } ] }
# stderr: the operator-facing summary (--quiet drops it).
#
# Exit codes:
#   0   the ledger was read, gaps included
#   64  usage error
#   65  no ledger (fail closed), nothing on stdout: jq is missing, none of the
#       session records can be read, or an agents' folder cannot be listed
#
# ---------------------------------------------------------------------------
# GAPS
# ---------------------------------------------------------------------------
# What cannot be known is null, with its reason in `gaps`. It is never 0 and the
# row is never left out. A 0 is a zero the record states.
#   - no record for a dispatch (removed by Claude Code's cleanup, or the call
#     started no agent): every figure is null. One of several --session records
#     missing: its orchestrator row is null too.
#   - a line that is not a readable record: it may have been a response, so
#     every figure of that record is null.
#   - a response that lacks one figure, or whose lines disagree on it: that
#     figure is null for the row, the others stand.
#
# ---------------------------------------------------------------------------
# WHAT COUNTS AS A RESPONSE
# ---------------------------------------------------------------------------
# One response is written as several lines that repeat its message.id and its
# usage: it counts once. It also counts once over the whole ledger: an agent
# forked from a conversation starts with a copy of its last response, which
# stays with the orchestrator, or else with the agent nearest to it.
# A line with the model `<synthetic>` is a message the client wrote (an API
# error, say), not a response: it is no turn and no model. Should one state a
# token figure above 0, it is counted like any other, so no cost disappears.
#
# WHAT IS NOT IN THE FIGURES: the calls the client makes for itself. When a long
# conversation is compacted, the call that writes the summary is no response in
# the record. `compactions` counts them, so a row with n > 0 cost more than it
# says.
#
# ---------------------------------------------------------------------------
# WHICH AGENTS BELONG TO THE BATCH
# ---------------------------------------------------------------------------
# Without a window: every agent of the sessions given, and all their turns.
# With one, both edges included (a --to in whole seconds includes that second):
#   - the orchestrator row holds the responses that began in the window, also
#     those spent on something other than the batch;
#   - an agent belongs when it was LAUNCHED in the window, and then with its
#     whole record, also what it did after --to or when it was resumed. An agent
#     another agent started goes with the one the session launched;
#   - an agent launched outside is counted in `outside_window`. One whose launch
#     time is unknown is listed, with that reason in `gaps`.
# The window compares the board's clock with this machine's.
#
# ATTRIBUTION: an agent belongs to an item by its description, in the one shape
# dispatch.md § 4 states: `AB#<id> round-<n> <agent>`. Read are the id, the round
# and that a lower-case word follows; the agent's type comes from the record. Any
# other description reads "item": "unattributed", a row like any other. An agent started by a
# skill or by another agent has a description of its own and is judged by that;
# `started_by` says whose it is. Its figures are in its own row only.
#
# ---------------------------------------------------------------------------
# TRUST
# ---------------------------------------------------------------------------
# A record holds text anyone may have written. No name or id from a record is
# made into a path: only files listed in the session's own folder are opened,
# never through a symlink, and an id only selects among them. Record text goes
# through jq as data, and the output is ASCII JSON, so a control or
# text-direction character arrives as a \u escape. stderr holds counts only.
# The script trusts that Claude Code alone writes these files; it cannot tell
# whether another process changed one.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "token-ledger.sh requires bash (run with bash or from a bash shell)" >&2
  exit 64  # EX_USAGE
fi

set -euo pipefail
# Every jq here runs without the user's ~/.jq (AB#1054): see home/hooks/jq-neutral.sh.
# shellcheck source=/dev/null
[ ! -f "$(dirname -- "${BASH_SOURCE[0]}")/../../home/hooks/jq-neutral.sh" ] \
  || . "$(dirname -- "${BASH_SOURCE[0]}")/../../home/hooks/jq-neutral.sh"

_led_quiet=0
_led_usage() {
  echo "usage: token-ledger.sh --session FILE.jsonl [--session FILE.jsonl]... [--from TIME] [--to TIME] [--quiet]" >&2
  echo "       TIME is UTC: YYYY-MM-DDTHH:MM:SS[.fff]Z" >&2
  exit 64
}
_led_stop() {
  echo "  drain[ledger]: CANNOT READ — $1" >&2
  echo "  drain[ledger]: this is NOT 'the batch cost nothing' — there is no ledger" >&2
  exit 65
}

# _led_time <TIME> <fraction for a time in whole seconds> — in the form the
# records are compared in, YYYY-MM-DDTHH:MM:SS.mmmZ (it sorts as text).
_led_time() {
  local re='^([0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])T([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9])(\.([0-9]{1,9}))?Z$'
  local frac
  [[ $1 =~ $re ]] || return 1
  if [ -n "${BASH_REMATCH[6]:-}" ]; then frac="${BASH_REMATCH[6]}00"; else frac="$2"; fi
  printf '%s.%sZ\n' "${BASH_REMATCH[1]}" "${frac:0:3}"
}

_led_sessions=()
_led_from=""
_led_to=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --session)
      [ "$#" -ge 2 ] || _led_usage
      case "$2" in
        ?*.jsonl) ;;
        *) echo "token-ledger.sh: --session is not a .jsonl record" >&2; _led_usage ;;
      esac
      _led_sessions+=("$2"); shift 2 ;;
    --from)
      [ "$#" -ge 2 ] || _led_usage
      _led_from="$(_led_time "$2" 000)" || { echo "token-ledger.sh: --from is not a UTC time" >&2; _led_usage; }
      shift 2 ;;
    --to)
      [ "$#" -ge 2 ] || _led_usage
      _led_to="$(_led_time "$2" 999)" || { echo "token-ledger.sh: --to is not a UTC time" >&2; _led_usage; }
      shift 2 ;;
    --quiet) _led_quiet=1; shift ;;
    -h|--help) _led_usage ;;
    *) echo "token-ledger.sh: unknown argument" >&2; _led_usage ;;
  esac
done
[ "${#_led_sessions[@]}" -gt 0 ] || _led_usage
if [ -n "$_led_from" ] && [ -n "$_led_to" ] && [[ $_led_from > $_led_to ]]; then
  echo "token-ledger.sh: --from is later than --to" >&2
  _led_usage
fi

{ type -P jq >/dev/null 2>&1 && jq -n true >/dev/null 2>&1; } || _led_stop "jq is required"

# Absolute paths: `evidence` must hold wherever it is read.
_led_readable=0
_led_i=0
while [ "$_led_i" -lt "${#_led_sessions[@]}" ]; do
  _led_f="${_led_sessions[$_led_i]}"
  case "$_led_f" in */*) _led_d="${_led_f%/*}/" ;; *) _led_d="./" ;; esac
  if _led_d="$(cd -- "$_led_d" 2>/dev/null && pwd -P)"; then
    _led_f="${_led_d%/}/${_led_f##*/}"
    _led_sessions[_led_i]="$_led_f"
  fi
  _led_j=0
  while [ "$_led_j" -lt "$_led_i" ]; do
    [ "${_led_sessions[$_led_j]}" != "$_led_f" ] \
      || { echo "token-ledger.sh: the same --session is given twice" >&2; _led_usage; }
    _led_j=$((_led_j + 1))
  done
  if [ -f "$_led_f" ] && [ -r "$_led_f" ]; then _led_readable=$((_led_readable + 1)); fi
  _led_subs="${_led_f%.jsonl}/subagents"
  if [ -d "$_led_subs" ]; then
    { [ -r "$_led_subs" ] && [ -x "$_led_subs" ]; } || _led_stop "an agents' folder cannot be listed"
  fi
  _led_i=$((_led_i + 1))
done
[ "$_led_readable" -gt 0 ] || _led_stop "no --session names a readable record"

# Stage 1, one record at a time, line by line (a record can be hundreds of
# megabytes): keep only what stage 2 needs. $s is the session's number, $a the
# agent's id ("" for the orchestrator). Kinds (.k): resp, call, result, compact,
# bad (a line that is not a record). No text but names and descriptions passes.
# shellcheck disable=SC2016  # jq's variables, not the shell's
_led_scan_jq='
  def str: if type == "string" then . else null end;
  def count: if type == "number" and . >= 0 and . == floor and . < 9007199254740992 then . else null end;
  def time: if type == "string"
      and test("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}([.][0-9]+)?Z\\z")
    then .[0:19] + "." + ((.[20:-1] + "000")[0:3]) + "Z" else null end;
  def blocks: if type == "array" then .[] | select(type == "object") else empty end;
  select(test("[^ \t\r]"))
  | (try {v: fromjson} catch {v: null}) | .v
  | if type != "object" then {k: "bad"}
    elif .type == "assistant" then
      (.timestamp | time) as $t
      | if (.message | type) != "object" or (.message.id | type) != "string" then {k: "bad"}
        else .message as $m
        | ($m.usage | if type == "object" then . else {} end) as $u
        | [$u.input_tokens, $u.cache_creation_input_tokens,
           $u.cache_read_input_tokens, $u.output_tokens] as $raw
        | (if $m.model == "<synthetic>" and ($raw | all(. == 0 or . == null)) then empty
           else {k: "resp", id: $m.id, t: $t, m: ($m.model | str), u: ($raw | map(count))} end),
          ($m.content | blocks
           | select(.type == "tool_use" and (.name == "Agent" or .name == "Skill")
                    and (.id | type) == "string")
           | (.input | if type == "object" then . else {} end) as $in
           | {k: "call", id: .id, t: $t, tool: .name,
              type: ($in.subagent_type | str), desc: ($in.description | str)})
        end
    elif .type == "user" and (.message | type) == "object" then
      (.toolUseResult | if type == "object" then .agentId | str else null end) as $agent
      | .message.content | blocks
      | select(.type == "tool_result" and (.tool_use_id | type) == "string" and $agent != null)
      | {k: "result", id: .tool_use_id, agent: $agent}
    elif .type == "system" and .subtype == "compact_boundary" then
      {k: "compact", t: (.timestamp | time)}
    else empty end
  | . + {s: $s, a: $a}'

# shellcheck disable=SC2016
_led_meta_jq='
  def str: if type == "string" then . else null end;
  [inputs] | if length == 1 and (.[0] | type) == "object" then .[0] else error("meta") end
  | {k: "meta", s: $s, a: $a, type: (.agentType | str), desc: (.description | str),
     call: (.toolUseId | str), parent: (.parentAgentId | str),
     depth: (.spawnDepth | if type == "number" then . else null end),
     finished: (.finished | if type == "boolean" then . else null end)}'

_led_fact() { jq -nc --argjson s "$1" --arg a "$2" --arg k "$3" '{k: $k, s: $s, a: $a}'; }

# _led_record <session number> <agent id> <file>: "have", then its facts.
_led_record() {
  if [ ! -L "$3" ] || [ -z "$2" ]; then
    if [ -f "$3" ] && [ -r "$3" ]; then
      _led_fact "$1" "$2" have
      jq -Rc --argjson s "$1" --arg a "$2" "$_led_scan_jq" <"$3" 2>/dev/null \
        || _led_fact "$1" "$2" bad
      return 0
    fi
  fi
  if [ -e "$3" ] || [ -L "$3" ]; then _led_fact "$1" "$2" refused; fi
}

_led_facts() {
  local i=0 f subs file name id
  while [ "$i" -lt "${#_led_sessions[@]}" ]; do
    f="${_led_sessions[$i]}"
    _led_record "$i" "" "$f" || return 1
    subs="${f%.jsonl}/subagents"
    if [ ! -L "${f%.jsonl}" ] && [ ! -L "$subs" ]; then
      for file in "$subs"/agent-*.meta.json "$subs"/agent-*.jsonl; do
        [ -e "$file" ] || [ -L "$file" ] || continue
        name="${file##*/agent-}"
        case "$name" in *.meta.json) id="${name%.meta.json}" ;; *) id="${name%.jsonl}" ;; esac
        if [[ ! $id =~ ^[A-Za-z0-9_-]{1,128}$ ]]; then
          _led_fact "$i" "" skipped || return 1
          continue
        fi
        case "$name" in
          *.meta.json)
            if [ -L "$file" ] || [ ! -f "$file" ] || ! jq -nc --argjson s "$i" --arg a "$id" \
              "$_led_meta_jq" <"$file" 2>/dev/null; then
              _led_fact "$i" "$id" badmeta || return 1
            fi ;;
          *) _led_record "$i" "$id" "$file" || return 1 ;;
        esac
      done
    elif [ -e "$subs" ]; then
      _led_fact "$i" "" skipped || return 1
    fi
    i=$((i + 1))
  done
}

# Stage 2: the facts of every record, joined into rows. $ARGS.positional is the
# list of session files, in the order $s counts them.
# shellcheck disable=SC2016
_led_rows_jq='
  def key: "\(.s)/\(.a)";
  def index_by(f): reduce .[] as $x ({}; .[$x | f] += [$x]);
  def inside($t): ($from == "" or $t >= $from) and ($to == "" or $t <= $to);
  # the one value the lines of a response agree on, else null
  def agreed: unique | if length == 1 then .[0] else null end;

  # the figures of one row; $fatal: reasons that make all of them unknown
  def figures($resp; $compactions; $fatal; $none):
    ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens", "output_tokens"] as $names
    | (if ($fatal | length) > 0 then $fatal elif ($resp | length) == 0 then [$none] else [] end) as $why
    | if ($why | length) > 0 then
        {model: null, turns: null}
        + (reduce $names[] as $n ({}; .[$n] = null))
        + {peak_context: null, compactions: null, first: null, last: null, gaps: $why}
      else
        (reduce range(0; 4) as $i ({}; .[$names[$i]] = [$resp[].u[$i]])) as $col
        | ($col | map_values(map(select(. == null)) | length)) as $lack
        | ([$resp[].m] | map(select(. != null)) | unique) as $models
        | ([$resp[] | select(.m == null)] | length) as $nomodel
        | ([$resp[] | select(.t == null)] | length) as $notime
        | {model: (if ($models | length) == 0 or $nomodel > 0 then null else $models | join(", ") end),
           turns: ($resp | length)}
        + ($col | map_values(if any(. == null) then null else add end))
        + {peak_context: (if $lack.cache_read_input_tokens + $lack.cache_creation_input_tokens > 0 then null
                          else [$resp[] | .u[1] + .u[2]] | max end),
           compactions: $compactions,
           first: (if $notime > 0 then null else [$resp[].t] | min end),
           last: (if $notime > 0 then null else [$resp[].last] | max end),
           gaps: ([$names[] | select($lack[.] > 0) | "\($lack[.]) response(s) state no single \(.)"]
                  + (if $nomodel > 0 then ["\($nomodel) response(s) state no model"] else [] end)
                  + (if $notime > 0 then ["\($notime) response(s) state no readable time"] else [] end))}
      end;

  [inputs] as $all
  | ($all | index_by(.k)) as $k
  | ($k.meta // [] | index_by(key) | map_values(.[0])) as $meta
  | (reduce ($k.have // [])[] as $x ({}; .[$x | key] = true)) as $have
  | (reduce ($k.refused // [])[] as $x ({}; .[$x | key] = true)) as $refused
  | (reduce ($k.badmeta // [])[] as $x ({}; .[$x | key] = true)) as $badmeta
  | ($k.bad // [] | index_by(key) | map_values(length)) as $bad
  | ($k.compact // [] | index_by(key)) as $compact

  # each response once, in the record nearest to the orchestrator
  | ($k.resp // [] | group_by(.id)
     | map(min_by([(if .a == "" then 0 else 1 end), ($meta[key].depth // 99), .s, .a]) as $own
           | map(select(.s == $own.s and .a == $own.a))
           | {s: $own.s, a: $own.a, t: (if any(.t == null) then null else map(.t) | min end),
              last: (map(.t) | max), m: (map(.m) | agreed),
              u: [range(0; 4) as $i | map(.u[$i]) | agreed]})
     | index_by(key)) as $resp

  # each Agent or Skill call once, with the agent its result names
  | (reduce ($k.result // [])[] as $r ({}; .["\($r.s)/\($r.id)"] //= $r.agent)) as $answer
  | (reduce ($k.meta // [])[] as $m ({}; if $m.call then .["\($m.s)/\($m.call)"] //= $m.a else . end)) as $claimed
  | ($k.call // [] | group_by([.s, .id]) | map(.[0])
     | map(. + {agent: ($answer["\(.s)/\(.id)"] // $claimed["\(.s)/\(.id)"])})
     # a skill that ran in the conversation itself started no agent
     | map(select(.tool == "Agent" or .agent != null))) as $calls
  | (reduce ($calls[] | select(.agent != null)) as $c ({}; .["\($c.s)/\($c.agent)"] //= $c)) as $callof

  # every agent known from a file or from a call, and the calls that name none
  | ([($k.have // [])[], ($k.refused // [])[], ($k.meta // [])[], ($k.badmeta // [])[] | select(.a != "") | {s, a}]
     + [$calls[] | select(.agent != null) | {s, a: .agent}] | unique
     | map((key) as $id | $callof[$id] as $c | $meta[$id] as $m
         | . + {c: $c, m: $m,
                by: (if $c != null then
                       (if $c.a != "" then $c.a elif $c.tool == "Agent" then "orchestrator" else "skill" end)
                     elif $m.parent != null then $m.parent
                     elif $m.depth == 1 then (if $m.call != null then "orchestrator" else "skill" end)
                     else null end),
                t: ($c.t // ([($resp[$id] // [])[] | .t] | if length == 0 or any(. == null) then null else min end))})
    ) as $agents
  | (reduce $agents[] as $x ({}; .[$x | key] = $x)) as $byid
  | ($agents
     | map(. as $x
         # the launch that counts is that of the agent the session itself started
         | (reduce range(0; 10) as $_ ($x; $byid["\(.s)/\(.by // "")"] // .)) as $root
         | . + {launch: $root.t})
     + [$calls[] | select(.agent == null)
        | {s, a: null, c: ., m: null, by: (if .a == "" then "orchestrator" else .a end), t, launch: .t}]
    ) as $agents

  | ($from != "" or $to != "") as $windowed
  | ($agents | map(select(($windowed | not) or .launch == null or inside(.launch)))) as $mine

  | ([$ARGS.positional | to_entries[]
      | .key as $s | .value as $file | "\($s)/" as $id
      | ($resp[$id] // []) as $r
      | {role: "orchestrator", session: ($file | split("/") | last | .[0:-6]),
         agent_id: null, agent_type: null, description: null, item: null, round: null,
         started_by: null, spawn_depth: null, finished: null}
        + figures([$r[] | select(($windowed | not) or (.t != null and inside(.t)))];
            [($compact[$id] // [])[] | select(($windowed | not) or .t == null or inside(.t))] | length;
            (if $have[$id] | not then ["the session record is missing or cannot be read"]
             elif $bad[$id] then ["\($bad[$id]) line(s) of the record cannot be read"]
             elif $windowed and any($r[]; .t == null) then
               ["a response states no readable time, so it cannot be placed in the window"]
             else [] end);
            (if $windowed then "the record holds no response in the window" else "the record holds no response" end))
        + {evidence: (if $have[$id] then $file else null end)}]
     + [$mine | sort_by([.launch == null, .launch, .t, .s, .a])[]
        | . as $x | "\(.s)/\(.a // "")" as $id
        | $ARGS.positional[.s] as $file
        | (.a != null and $have[$id] == true) as $has
        | (.c.desc // .m.desc) as $desc
        | ($desc // "" | [match("\\A(AB#[1-9][0-9]*) round-(0|[1-9][0-9]{0,3}) [a-z]").captures[].string]) as $at
        | {role: "dispatch", session: ($file | split("/") | last | .[0:-6]),
           agent_id: .a, agent_type: (.c.type // .m.type), description: $desc,
           item: ($at[0] // "unattributed"), round: (if $at[1] then $at[1] | tonumber else null end),
           started_by: .by, spawn_depth: .m.depth, finished: .m.finished}
          + figures((if $has then $resp[$id] // [] else [] end);
              ($compact[$id] // [] | length);
              (if .a == null then ["the call names no agent: it started none, or its result is not in the record"]
               elif $refused[$id] then ["the agent record is not a readable regular file"]
               elif $has | not then ["the agent has no record: it was removed, or never written"]
               elif $bad[$id] then ["\($bad[$id]) line(s) of the record cannot be read"]
               else [] end);
              "the record holds no response")
          + {evidence: (if $has then ($file | .[0:-6]) + "/subagents/agent-" + .a + ".jsonl" else null end)}
        | .gaps += (if $badmeta[$id] and $x.a != null then ["the agent meta.json cannot be read"] else [] end)
                 + (if $windowed and $x.launch == null then
                      ["the launch time is unknown, so the agent may not belong to the window"] else [] end)]
    ) as $rows
  | {window: {from: (if $from == "" then null else $from end), to: (if $to == "" then null else $to end)},
     outside_window: (($agents | length) - ($mine | length)),
     skipped_files: ($k.skipped // [] | length),
     rows: $rows}'

_led_out="$(_led_facts | jq -na --arg from "$_led_from" --arg to "$_led_to" \
  "$_led_rows_jq" --args "${_led_sessions[@]}")" || _led_stop "the records could not be compiled into a ledger"
[ -n "$_led_out" ] || _led_stop "the records could not be compiled into a ledger"
printf '%s\n' "$_led_out"

if [ "$_led_quiet" -eq 0 ]; then
  jq -r '[.rows[] | select(.role == "dispatch")] as $d
    | "  drain[ledger]: \($d | length) agent(s), \([$d[] | select(.item == "unattributed")] | length) unattributed, "
      + "\([.rows[] | select(.gaps | length > 0)] | length) row(s) with gaps, \(.outside_window) outside the window"' \
    <<<"$_led_out" >&2
fi
