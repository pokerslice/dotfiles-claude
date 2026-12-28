#!/usr/bin/env bash
# governance-profile.sh — resolve a repository's governance posture from its
# .claude/gate.json, and validate the declaration that posture is read from.
#
# THE PROBLEM. Every governance dial in this harness (how work is tracked,
# whether a gate denies or warns, how a change lands, how a headless runner is
# contained, whether a batch is approved interactively) is today either
# hard-coded, decided per drain, or implied by whichever files a repo happens
# to have. "Implied" is the failure mode: a dial nobody declared resolves to
# whatever the code path defaults to, which is almost always the LEAST governed
# value, and nothing announces that it happened. REQ-644 replaces the implication
# with a declared profile and a resolver that can be asked.
#
# WHAT THIS SCRIPT IS. The single authoritative table of dials, their values in
# most-governed-first order, and the three profiles on the ladder — plus the
# resolution rules that turn `{"governance": "...", "dials": {...}}` in a
# gate.json into a fully resolved posture. It is a READ-ONLY resolver: it
# reports, it never blocks. Announcing a deviation to an operator and refusing
# to proceed on one are AB#647's job; the promotion check is AB#648's
# (scripts/governance-promotion.sh) and demotion detection is AB#745's.
# Keeping the blocking out of here is deliberate — a resolver that can refuse is
# a resolver nobody dares call from a diagnostic.
#
# RESOLUTION RULES (each one exists because its absence has a silent failure):
#   * a declared dial override wins                    -> source "override"
#   * an UNDECLARED dial takes its profile's value     -> source "profile"
#     (never a code default: that is the implication this replaces)
#   * NO `governance` key at all -> the MOST-GOVERNED profile applies, and a
#     named warning says so                            -> source "default-most-governed"
#     A gated repo (non-empty `protected`) that never declared a profile is the
#     case REQ-644 names explicitly; an ungated repo gets the same secure
#     default so that "forgot to declare" can never resolve LOWER than
#     "declared the strictest rung".
#   * an override BELOW its profile's value is marked `deviation: true` and
#     listed in `.deviations` — visible, never silent, never blocked here.
#   * an unknown profile, an unknown dial name, or an unknown dial value is a
#     HARD ERROR (exit 1, named message). A typo must not resolve to anything;
#     "unrecognized, so ignored" is how a posture quietly stops being enforced.
#
# The tables below are the ONLY place the dial/profile vocabulary is written
# down. scripts/validate-config.sh checks gate.json declarations by invoking
# `--validate` HERE rather than re-listing the values, because a second
# hand-maintained copy of an enumeration is the vacuous-pass pattern this repo
# has already been burned by (AB#535): the copy stays green after the original
# changes. docs/governance-profile.md carries a GENERATED block rendered by
# `--print-table` for the same reason.
#
# WHAT THIS SCRIPT TRUSTS. A gate.json is UNTRUSTED INPUT: it is tracked in a
# repository this resolver may be pointed at, and the whole point of reading it
# is to decide how much governance applies. Three consequences are wired in
# below rather than left to a caller:
#   * The file must READ THE WAY IT RESOLVES. JSON permits duplicate object
#     keys; jq (like most parsers) keeps the LAST one, while a human, a diff
#     and a grep all see the FIRST. `{"governance":"regulated","governance":
#     "adopting"}` therefore resolved to the LEAST governed rung with zero
#     warnings and zero deviations — a silent downgrade that reviews clean.
#     Duplicate keys are refused outright (AB#646 security round, HIGH).
#   * Structure is checked before it is indexed. A top-level array is valid
#     JSON; indexing it crashed jq mid-resolve with a raw parser error and an
#     undocumented exit status, and `--validate` ACCEPTED it, because the shape
#     probes were `>/dev/null 2>&1`-silenced and a jq error is not a `false`.
#   * STDERR IS A CONTRACT, not a debug channel: exactly one line per message,
#     printable characters only, every interpolated value bounded in length.
#     Values echoed back out of a hostile gate.json would otherwise carry
#     newlines, CR or ANSI escapes into whatever reads this resolver's stderr,
#     which is a message-forgery primitive for every future consumer.
#
# Usage:
#   governance-profile.sh [--repo <dir>] [--gate-file <path>]
#       Resolve and print the posture as JSON on stdout.
#   governance-profile.sh --validate [--require-governance] [--repo <dir>|--gate-file <path>]
#       Validate the declaration only. Silent + exit 0 when valid; a named
#       message on stderr + exit 1 when not. --require-governance additionally
#       refuses a file with no `governance` key, and is accepted ONLY with
#       --validate (it is a lint policy, not a resolution rule: resolution's
#       answer to a missing key is the most-governed profile plus a warning).
#   governance-profile.sh --print-table
#       Render the authoritative dial/profile tables as markdown (the generated
#       block in docs/governance-profile.md).
#   governance-profile.sh --with-vocabulary [--repo <dir>|--gate-file <path>]
#       Resolve as above, and add `.vocabulary` — the same tables as JSON,
#       {dials:[{name,values}], profiles:[{name,rung,dials}]}, every list most
#       governed first — for a consumer that must RANK values or rungs
#       (scripts/governance-promotion.sh) without keeping a second copy of the
#       order, and without paying for a second resolver run to get it.
#
# Exit: 0 ok, 1 invalid declaration (or an internal table defect), 2 usage.
set -euo pipefail
# Every jq here runs without the user's ~/.jq (AB#1054): see home/hooks/jq-neutral.sh.
# shellcheck source=/dev/null
[ ! -f "$(dirname -- "${BASH_SOURCE[0]}")/../home/hooks/jq-neutral.sh" ] \
  || . "$(dirname -- "${BASH_SOURCE[0]}")/../home/hooks/jq-neutral.sh"

# -----------------------------------------------------------------------------
# The authoritative tables. Values are listed MOST-GOVERNED FIRST — that order
# is the comparison used for `deviation`, so reordering a line changes meaning.
# -----------------------------------------------------------------------------
# <dial>|<value,value,...>|<what it controls>
GOVERNANCE_DIALS='tracking|board,file,ephemeral|where the durable work-item record lives
adoption|enforce,warn|whether a gate denies the action or only announces it
coverage|gate,record|whether falsification evidence is required or merely recorded
landing|queue,pr-ci,none|how a change reaches the default branch
containment|sandbox-exec,throwaway-home,none|how much of the machine a headless runner can reach
batch_approval|interactive,auto-allowed|whether an operator approves a batch before it runs
runtime_currency|gate,advisory|what happens when the installed runtime is not the release declared for the machine'

# <profile>|<rung>|<dial=value,...>|<what the rung means>
# Listed most-governed first: the FIRST line is the default for a repo that
# declares no profile, so this order is load-bearing too.
GOVERNANCE_PROFILES='regulated|R3|tracking=board,adoption=enforce,coverage=gate,landing=queue,containment=sandbox-exec,batch_approval=interactive,runtime_currency=gate|every dial at its most-governed value; nothing is waived
governed|R2|tracking=board,adoption=enforce,coverage=gate,landing=queue,containment=throwaway-home,batch_approval=auto-allowed,runtime_currency=gate|most-governed except that a trusted operator may run batches unattended and accept a throwaway-home containment floor
adopting|R1|tracking=file,adoption=warn,coverage=record,landing=pr-ci,containment=throwaway-home,batch_approval=auto-allowed,runtime_currency=advisory|the fresh-onboarding rung: gates announce rather than deny, evidence is recorded rather than required, and landing is a PR plus required checks'

# san <string> — render an UNTRUSTED value safe to put in a diagnostic: every
# control character removed (so nothing can inject a second line, return the
# cursor, or start an ANSI escape) and the result bounded to 80 characters.
#
# The deleted set is ALL of \000-\037 plus \177, deliberately including TAB, LF
# and CR. An earlier draft of this guard kept those three; LF and CR are
# precisely the bytes that let a crafted profile name forge an extra
# "governance-profile: ..." line on stderr, so keeping them would have left the
# hole the guard exists to close. A value that was cut is marked, so a truncated
# string can never be mistaken for the real one.
san() {
  local s cut
  s="$(printf '%s' "$1" | tr -d '\000-\037\177')"
  cut="$(printf '%s' "$s" | cut -c1-80)"
  if [ "${#s}" -gt "${#cut}" ]; then
    printf '%s...' "$cut"
  else
    printf '%s' "$cut"
  fi
}

# san_path <path> — same control-character guarantee, but bounded from the LEFT.
# A path's informative end is its TAIL: head-truncating one at 80 characters
# turned ".../some/deep/worktree/.claude/gate.json" into ".../some/deep/wor..."
# and told the operator nothing about which file was rejected (caught by this
# file's own gated-no-profile test, which stopped being able to find
# "gate.json" in the message). The security property — not one control byte
# reaches stderr — is identical; only the direction of the bound differs.
san_path() {
  local s n
  s="$(printf '%s' "$1" | tr -d '\000-\037\177')"
  n=120
  if [ "${#s}" -gt "$n" ]; then
    printf '...%s' "$(printf '%s' "$s" | cut -c"$(( ${#s} - n + 1 ))-")"
  else
    printf '%s' "$s"
  fi
}

# fatal/usage_error strip control characters from the ASSEMBLED message too —
# belt and braces, so a future caller that forgets san() on a new interpolation
# still cannot emit a second line — but they do NOT truncate: the static parts
# of these messages are trusted and are the part that tells an operator what to
# do. Bounding is san()'s job, applied per UNTRUSTED value at each call site.
fatal() { printf 'governance-profile: %s\n' "$(printf '%s' "$1" | tr -d '\000-\037\177')" >&2; exit 1; }
usage_error() { printf 'governance-profile: %s\n' "$(printf '%s' "$1" | tr -d '\000-\037\177')" >&2; exit 2; }

# -----------------------------------------------------------------------------
# Table accessors — every consumer (resolution, validation, rendering and the
# integrity self-check) goes through these, so there is exactly one reader of
# the tables above.
# -----------------------------------------------------------------------------

# dial_names — every declared dial, in table order, one per line.
dial_names() {
  local name rest
  while IFS='|' read -r name rest; do
    case "$name" in '') continue ;; esac
    printf '%s\n' "$name"
  done <<<"$GOVERNANCE_DIALS"
}

# dial_field <dial> <n> — field n (2=values, 3=description) of a dial's line.
# Returns 1 for an unknown dial.
dial_field() {
  local want="$1" idx="$2" name values desc
  while IFS='|' read -r name values desc; do
    if [ "$name" = "$want" ]; then
      case "$idx" in
        2) printf '%s' "$values" ;;
        3) printf '%s' "$desc" ;;
      esac
      return 0
    fi
  done <<<"$GOVERNANCE_DIALS"
  return 1
}

# dial_values <dial> — the comma-separated value list, most governed first.
dial_values() { dial_field "$1" 2; }

# dial_rank <dial> <value> — 0-based position in the value list; 0 is the most
# governed. Returns 1 when the value is not declared for that dial, 2 when the
# dial itself is unknown. Rank is what makes "below its profile" mechanical
# rather than a judgement call.
dial_rank() {
  local dial="$1" want="$2" values item i
  values="$(dial_values "$dial")" || return 2
  i=0
  while IFS= read -r item; do
    case "$item" in '') continue ;; esac
    if [ "$item" = "$want" ]; then
      printf '%s' "$i"
      return 0
    fi
    i=$((i + 1))
  done < <(tr ',' '\n' <<<"$values")
  return 1
}

# profile_field <profile> <n> — field n (2=rung, 3=spec, 4=description).
profile_field() {
  local want="$1" idx="$2" name rung spec desc
  while IFS='|' read -r name rung spec desc; do
    if [ "$name" = "$want" ]; then
      case "$idx" in
        2) printf '%s' "$rung" ;;
        3) printf '%s' "$spec" ;;
        4) printf '%s' "$desc" ;;
      esac
      return 0
    fi
  done <<<"$GOVERNANCE_PROFILES"
  return 1
}

# profile_names — every declared profile, most governed first.
profile_names() {
  local name rest
  while IFS='|' read -r name rest; do
    case "$name" in '') continue ;; esac
    printf '%s\n' "$name"
  done <<<"$GOVERNANCE_PROFILES"
}

# most_governed_profile — derived from the table's order, never spelled out a
# second time; a reordering of the table moves the default with it.
most_governed_profile() {
  local first
  first="$(profile_names | head -n1)"
  printf '%s' "$first"
}

# profile_dial_value <profile> <dial> — what this profile prescribes for a dial.
profile_dial_value() {
  local profile="$1" dial="$2" spec pair
  spec="$(profile_field "$profile" 3)" || return 2
  while IFS= read -r pair; do
    case "$pair" in
      '') continue ;;
      "$dial="*) printf '%s' "${pair#*=}"; return 0 ;;
    esac
  done < <(tr ',' '\n' <<<"$spec")
  return 1
}

# table_integrity — the tables check THEMSELVES on every run: every profile
# must prescribe every declared dial, exactly once, with a declared value, and
# must not name a dial that does not exist. Without this, a typo in a profile
# spec would surface as "that dial resolves to the most-governed default" — a
# silently WRONG posture that still looks principled. Cheap enough to run
# always; a defect here is a broken harness, not a user error.
table_integrity() {
  local rc=0 profile dial value spec pair key
  while IFS= read -r profile; do
    case "$profile" in '') continue ;; esac
    while IFS= read -r dial; do
      case "$dial" in '') continue ;; esac
      if ! value="$(profile_dial_value "$profile" "$dial")"; then
        printf 'governance-profile: internal table defect: profile %s prescribes no value for dial %s\n' \
          "$profile" "$dial" >&2
        rc=1
      elif ! dial_rank "$dial" "$value" >/dev/null; then
        printf 'governance-profile: internal table defect: profile %s sets dial %s to %s, which is not a declared value\n' \
          "$profile" "$dial" "$value" >&2
        rc=1
      fi
    done < <(dial_names)
    spec="$(profile_field "$profile" 3)"
    while IFS= read -r pair; do
      case "$pair" in '') continue ;; esac
      key="${pair%%=*}"
      if ! dial_values "$key" >/dev/null; then
        printf 'governance-profile: internal table defect: profile %s names unknown dial %s\n' \
          "$profile" "$key" >&2
        rc=1
      fi
    done < <(tr ',' '\n' <<<"$spec")
  done < <(profile_names)
  return "$rc"
}

# -----------------------------------------------------------------------------
# --print-table — the generated block docs/governance-profile.md carries.
# -----------------------------------------------------------------------------
print_table() {
  # The backtick is held in a variable rather than written into the format
  # strings: a markdown code fence inside a single-quoted printf format is read
  # by the linter as command substitution it cannot verify (SC2016), and
  # silencing that warning file-wide would also silence it where it matters.
  local bt='`'
  local dial values desc profile rung item cells
  printf '### Dials\n\n'
  printf '| Dial | Values (most governed first) | What it controls |\n'
  printf '| --- | --- | --- |\n'
  while IFS= read -r dial; do
    case "$dial" in '') continue ;; esac
    values="$(dial_values "$dial")"
    desc="$(dial_field "$dial" 3)"
    cells=""
    while IFS= read -r item; do
      case "$item" in '') continue ;; esac
      if [ -n "$cells" ]; then cells="$cells > "; fi
      cells="${cells}${bt}${item}${bt}"
    done < <(tr ',' '\n' <<<"$values")
    printf '| %s%s%s | %s | %s |\n' "$bt" "$dial" "$bt" "$cells" "$desc"
  done < <(dial_names)

  printf '\n### Profiles\n\n'
  printf '| Rung | Profile |'
  while IFS= read -r dial; do
    case "$dial" in '') continue ;; esac
    printf ' %s |' "$dial"
  done < <(dial_names)
  printf '\n| --- | --- |'
  while IFS= read -r dial; do
    case "$dial" in '') continue ;; esac
    printf ' --- |'
  done < <(dial_names)
  printf '\n'
  while IFS= read -r profile; do
    case "$profile" in '') continue ;; esac
    rung="$(profile_field "$profile" 2)"
    printf '| %s | %s%s%s |' "$rung" "$bt" "$profile" "$bt"
    while IFS= read -r dial; do
      case "$dial" in '') continue ;; esac
      printf ' %s%s%s |' "$bt" "$(profile_dial_value "$profile" "$dial")" "$bt"
    done < <(dial_names)
    printf '\n'
  done < <(profile_names)

  printf '\n'
  while IFS= read -r profile; do
    case "$profile" in '') continue ;; esac
    printf -- '- **%s %s%s%s** — %s\n' \
      "$(profile_field "$profile" 2)" "$bt" "$profile" "$bt" "$(profile_field "$profile" 4)"
  done < <(profile_names)
}

# -----------------------------------------------------------------------------
# --with-vocabulary — the tables as JSON, for consumers that rank values.
# Built through the same accessors as everything else, so the ORDER a consumer
# ranks by is the order resolution ranks by; a consumer that kept its own list
# would keep agreeing with itself after this table changed (AB#535). The
# accessors emit tab-separated rows and ONE jq assembles them: spending a jq
# process per dial and per profile/dial pair (~30 of them) made every
# consumer's run seconds slower for no extra information.
# -----------------------------------------------------------------------------
vocabulary_json() {
  local dial profile
  {
    while IFS= read -r dial; do
      case "$dial" in '') continue ;; esac
      printf 'D\t%s\t%s\n' "$dial" "$(dial_values "$dial")"
    done < <(dial_names)
    while IFS= read -r profile; do
      case "$profile" in '') continue ;; esac
      printf 'P\t%s\t%s\n' "$profile" "$(profile_field "$profile" 2)"
      while IFS= read -r dial; do
        case "$dial" in '') continue ;; esac
        printf 'V\t%s\t%s\t%s\n' "$profile" "$dial" "$(profile_dial_value "$profile" "$dial")"
      done < <(dial_names)
    done < <(profile_names)
  } | jq -R -s -c '
    [ split("\n")[] | select(length > 0) | split("\t") ] as $rows
    | { dials: [ $rows[] | select(.[0] == "D") | {name: .[1], values: (.[2] | split(","))} ],
        profiles: [ $rows[] | select(.[0] == "P") | .[1] as $p
                    | { name: $p, rung: .[2],
                        dials: ([ $rows[] | select(.[0] == "V" and .[1] == $p)
                                  | {key: .[2], value: .[3]} ] | from_entries) } ] }'
}

# -----------------------------------------------------------------------------
# CLI
# -----------------------------------------------------------------------------
repo_dir=""
gate_file=""
mode="resolve"
require_governance=0
with_vocabulary=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo)
      [ "$#" -ge 2 ] || usage_error "--repo needs a directory"
      repo_dir="$2"; shift 2 ;;
    --gate-file)
      [ "$#" -ge 2 ] || usage_error "--gate-file needs a path"
      gate_file="$2"; shift 2 ;;
    --validate) mode="validate"; shift ;;
    --print-table) mode="print-table"; shift ;;
    --with-vocabulary) with_vocabulary=1; shift ;;
    --require-governance) require_governance=1; shift ;;
    # The usage block is the comment between the '# Usage:' line and the
    # '# Exit:' line; addressed by its own markers rather than by hard-coded
    # line numbers, which go stale the first time the header grows.
    -h|--help)
      sed -n '/^# Usage:/,/^# Exit:/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    *) usage_error "unknown option: $1" ;;
  esac
done

if [ -n "$repo_dir" ] && [ -n "$gate_file" ]; then
  usage_error "--repo and --gate-file are mutually exclusive"
fi

# --require-governance is a LINT policy ("this particular file must declare"),
# not a resolution rule. Resolution's answer to a missing key is fixed and
# documented — the most-governed profile plus a named warning — so a flag that
# turned that into a hard error in the default mode would give the same input
# two different documented outcomes depending on an argument. Accept it only
# where the usage block says it applies, rather than quietly honouring it
# somewhere the contract does not mention.
if [ "$require_governance" -eq 1 ] && [ "$mode" != "validate" ]; then
  usage_error "--require-governance applies only with --validate (resolution answers a missing 'governance' key with the most-governed profile and a warning, by design)"
fi

# --with-vocabulary decorates a RESOLVED posture. With --validate (silent on
# success) or --print-table it would be accepted and do nothing — the same
# "honoured somewhere the contract does not mention" shape refused just above.
if [ "$with_vocabulary" -eq 1 ] && [ "$mode" != "resolve" ]; then
  usage_error "--with-vocabulary applies only when resolving a posture"
fi

table_integrity || exit 1

if [ "$mode" = "print-table" ]; then
  print_table
  exit 0
fi

if [ -z "$gate_file" ]; then
  gate_file="${repo_dir:-.}/.claude/gate.json"
fi

{ type -P jq >/dev/null 2>&1 && jq -n true >/dev/null 2>&1; } || fatal "jq is not on PATH — the posture cannot be read"

# -----------------------------------------------------------------------------
# Read the declaration.
# -----------------------------------------------------------------------------
warnings_json='[]'
add_warning() {
  warnings_json="$(jq -c --arg w "$1" '. + [$w]' <<<"$warnings_json")"
}

present=false
gated=false
if [ -e "$gate_file" ]; then
  present=true

  # Distinguish the ways a path can exist but not be readable as a declaration.
  # Folding these into "is not valid JSON" sent an operator to look for a syntax
  # error in a file that was actually a directory, or that the process simply
  # could not open.
  if [ ! -f "$gate_file" ]; then
    fatal "$(san_path "$gate_file") exists but is not a regular file — a posture cannot be resolved from it"
  fi
  if [ ! -r "$gate_file" ]; then
    fatal "$(san_path "$gate_file") is not readable by this process — a posture cannot be resolved from a file that cannot be opened"
  fi

  jq empty "$gate_file" >/dev/null 2>&1 \
    || fatal "$(san_path "$gate_file") is not valid JSON — a posture cannot be resolved from a file the gate itself cannot parse"

  # EXACTLY ONE top-level JSON value, checked before any shape probe.
  #
  # `jq -e` fed NO input at all exits 0 — there is no last output value for it
  # to judge — and `jq empty` likewise accepts a 0-byte or whitespace-only file
  # (it contains no JSON value, so nothing fails to parse). Every probe below
  # (type == "object", has(...), the dial reads) therefore passes VACUOUSLY on
  # such a file. It still failed closed today, but only by luck: the empty
  # profile string happens to match no entry in the table. Luck is not a
  # control — the next probe added here would inherit the hole.
  #
  # The same count also refuses a file holding SEVERAL concatenated values
  # ({...} {...}), which jq accepts as a stream: `jq -r '.governance'` then
  # prints one line per value, which is a second way for a file to not read the
  # way it resolves. It was previously reported as a "duplicate key", which is
  # true of the stream but not a useful thing to tell an operator.
  gate_values=0
  if ! gate_values="$(jq -s 'length' "$gate_file" 2>/dev/null)"; then
    fatal "$(san_path "$gate_file") could not be counted as JSON values — refusing to resolve a posture from it"
  fi
  if [ "$gate_values" -eq 0 ]; then
    fatal "$(san_path "$gate_file") is empty or holds no JSON value — a posture cannot be resolved from a file that declares nothing (remove the file to be treated as ungated, or write a declaration)"
  fi
  if [ "$gate_values" -gt 1 ]; then
    fatal "$(san_path "$gate_file") holds $gate_values top-level JSON values, not one — only the last would be read, so the file does not resolve the way it reads"
  fi

  # Structure BEFORE indexing. `[1,2,3]` is valid JSON: every `has(...)` probe
  # below would raise a jq error rather than return false, which the probes'
  # `2>&1` silencing then turned into "key absent" for --validate (exit 0 on a
  # file that cannot be a declaration) and into an uncontrolled mid-resolve
  # crash with a raw jq message for the default mode.
  jq -e 'type == "object"' "$gate_file" >/dev/null 2>&1 \
    || fatal "$(san_path "$gate_file") is valid JSON but not a JSON object — a posture cannot be resolved from it"

  # DUPLICATE KEYS — the silent-downgrade hole (AB#646 security round, HIGH).
  # JSON permits them and jq keeps the LAST occurrence, while a reviewer reading
  # the file, a diff and a grep all see the FIRST. So
  # {"governance":"regulated","governance":"adopting"} resolved as 'adopting' —
  # the least governed rung — with no warning and no deviation, and the file
  # looked strict to every human who checked it. Refuse the file instead of
  # picking a winner: there is no reading of a duplicated key that is safe to
  # guess at.
  #
  # Detected over jq's --stream event sequence, which (unlike a parsed object)
  # still contains BOTH occurrences. `-r` is load-bearing — without it the empty
  # result comes back as a quoted "" and every file looks duplicated.
  #
  # Counting must be per KEY OCCURRENCE, not per leaf path. The first version of
  # this guard counted leaf events, which made duplicate CONTAINER keys with
  # DISJOINT children invisible — each child leaf appears exactly once, so
  #   {"dials":{"adoption":"enforce","coverage":"gate"},"dials":{"landing":"queue"}}
  # counted nothing twice while jq kept only the last container and dropped both
  # tightenings. The same gap hid a duplicated `protected` (the last, empty one
  # wins, so the repo silently reads as ungated and even the gated-R1 warning
  # goes quiet) and a duplicated `governance` where one occurrence is an object.
  # An occurrence is therefore counted off the CLOSE event a container emits —
  # `[path]`, whose path is that of its last child — together with the scalar
  # leaf events, so a key is counted once whatever its value's shape.
  #
  # TWO ACCUMULATORS, not one keyed by a joined path. Joining with "." made a
  # literal top-level key named "dials.landing" collide with the real
  # dials→landing, hard-erroring a perfectly clean file. No separator can fix
  # that in general — a JSON key may contain any character, including whichever
  # separator is chosen — so the namespaces are kept structurally apart instead.
  #
  # SCOPE, stated honestly: top-level keys, and `dials.*`. That is exactly what
  # this resolver reads. Scoping depth 2 to `dials` is deliberate: counting every
  # depth-2 key would refuse files over duplicates in parts of gate.json this
  # resolver has no opinion about. Cost is O(distinct keys), not O(array
  # elements) — the per-index accumulator the first version built made a 1.3 MB
  # gate.json take 28s and a 5 MB one effectively hang, which is a denial of
  # service reachable from any target repo this is pointed at.
  if ! dup_keys="$(jq -rn --stream '
        def occ($depth): select((length == 2 and (.[0]|length) == $depth)
                             or (length == 1 and (.[0]|length) == $depth + 1));
        reduce (inputs | (occ(1) | ["top", .[0][0]]),
                         (occ(2) | select(.[0][0] == "dials") | ["dials", .[0][1]])) as $k
          ({}; .[$k[0]][$k[1]] += 1)
        | [ (.top   // {} | to_entries | map(select(.value > 1) | .key)),
            (.dials // {} | to_entries | map(select(.value > 1) | "dials." + .key)) ]
        | add | join(", ")' \
        "$gate_file" 2>/dev/null)"; then
    fatal "$(san_path "$gate_file") could not be scanned for duplicate keys — refusing to resolve a posture from it"
  fi
  if [ -n "$dup_keys" ]; then
    fatal "$(san_path "$gate_file"): duplicate key(s) [$(san "$dup_keys")] — the last occurrence silently wins, so the file does not read the way it resolves; remove the duplicate rather than relying on parser order"
  fi

  # ONE MEANING OF "GATED" (SR-19). The edit gate protects a path only through a
  # non-empty STRING glob — it drops every other element of `protected`
  # (gate-tracked-edit.sh) — and treats a file with no such glob as
  # not-protected. A `protected` that counted as gated here while holding no
  # glob ([""], [1], [null], [{}]) would then be a repository this resolver
  # (and the onboarding floor built on it) calls governed while the edit gate
  # lets every write through. Refuse that declaration rather than let the two
  # readings differ: after this, "gated" is "at least one glob", which is how
  # the edit gate reads it. A `protected` that is not an array at all is not
  # gated here, and the edit gate fails open on it too, so the two agree.
  # The edit gate also reads the globs one LINE at a time (`jq -r`, then `read`)
  # and drops the empty ones, so a string made only of newlines, or holding a
  # NUL, is no glob to it while it is a non-empty string here (SR-4): a glob
  # holding any control character (U+0000 to U+001F) is refused too, rather than
  # parsed the way one reader happens to.
  # DEFERRED: AB#1086 (CR-9 mixed-array-now-fatal)
  if ! jq -e '(.protected? // null) | if type == "array" then all(.[]; type == "string" and length > 0 and all(explode[]; . >= 32)) else true end' \
        "$gate_file" >/dev/null 2>&1; then
    fatal "$(san_path "$gate_file"): 'protected' must hold only non-empty strings (path globs) without control characters — an empty, non-string, null or control-character entry is read differently by this resolver and by the edit gate, so the file is refused rather than guessed at"
  fi
  if jq -e '(.protected? // []) | (type == "array") and (length > 0)' "$gate_file" >/dev/null 2>&1; then
    gated=true
  fi
fi

# The profile. A missing key is NOT an error (an ungated scratch repo is a
# legitimate state) but it is never silent either: the most-governed profile
# applies and the warning names the omission.
profile=""
profile_source="declared"
if [ "$present" = true ] && jq -e 'has("governance")' "$gate_file" >/dev/null 2>&1; then
  jq -e '.governance | type == "string"' "$gate_file" >/dev/null 2>&1 \
    || fatal "$(san_path "$gate_file"): 'governance' must be a string naming a profile ($(profile_names | tr '\n' ' '))"
  profile="$(jq -r '.governance' "$gate_file")"
  if ! profile_field "$profile" 2 >/dev/null; then
    fatal "$(san_path "$gate_file"): unknown governance profile '$(san "$profile")' — declared profiles are: $(profile_names | tr '\n' ' ')"
  fi
else
  profile="$(most_governed_profile)"
  profile_source="default-most-governed"
  if [ "$present" != true ]; then
    add_warning "no $(san_path "$gate_file"): this repo is ungated (rung R0) and declares no governance profile; dials resolve as '$profile' so nothing defaults to a lower posture"
  elif [ "$gated" = true ]; then
    add_warning "$(san_path "$gate_file") declares protected paths but no 'governance' profile: resolving as the most-governed profile '$profile'. Declare one explicitly."
  else
    add_warning "$(san_path "$gate_file") declares no protected paths and no 'governance' profile: this repo is ungated (rung R0); dials resolve as '$profile' so nothing defaults to a lower posture"
  fi
  if [ "$require_governance" -eq 1 ]; then
    fatal "$(san_path "$gate_file"): no 'governance' key — this file must declare a profile explicitly ($(profile_names | tr '\n' ' '))"
  fi
fi

# The per-dial overrides. An unknown dial NAME is a hard error for the same
# reason an unknown value is: silently ignoring it leaves the operator believing
# a dial was set when it never was.
if [ "$present" = true ] && jq -e 'has("dials")' "$gate_file" >/dev/null 2>&1; then
  jq -e '.dials | type == "object"' "$gate_file" >/dev/null 2>&1 \
    || fatal "$(san_path "$gate_file"): 'dials' must be an object of <dial>: <value> overrides"
  while IFS= read -r key; do
    case "$key" in '') continue ;; esac
    if ! dial_values "$key" >/dev/null; then
      fatal "$(san_path "$gate_file"): unknown dial '$(san "$key")' — declared dials are: $(dial_names | tr '\n' ' ')"
    fi
    jq -e --arg k "$key" '.dials[$k] | type == "string"' "$gate_file" >/dev/null 2>&1 \
      || fatal "$(san_path "$gate_file"): dial '$(san "$key")' must be a string"
    value="$(jq -r --arg k "$key" '.dials[$k]' "$gate_file")"
    if ! dial_rank "$key" "$value" >/dev/null; then
      fatal "$(san_path "$gate_file"): dial '$(san "$key")' has unknown value '$(san "$value")' — declared values are: $(dial_values "$key")"
    fi
  done < <(jq -r '.dials | keys_unsorted[]' "$gate_file")
fi

if [ "$mode" = "validate" ]; then
  exit 0
fi

# -----------------------------------------------------------------------------
# Resolve every dial and report.
# -----------------------------------------------------------------------------
dials_json='{}'
deviations_json='[]'

while IFS= read -r dial; do
  case "$dial" in '') continue ;; esac
  prescribed="$(profile_dial_value "$profile" "$dial")"
  override=""
  if [ "$present" = true ]; then
    override="$(jq -r --arg k "$dial" '.dials[$k]? // empty' "$gate_file")"
  fi

  deviation=false
  if [ -n "$override" ]; then
    resolved="$override"
    source="override"
    # Both ranks are GUARDED rather than assumed. They cannot fail here — the
    # override was validated against the dial's value list above, and
    # table_integrity proved the profile's own value is declared — but an
    # unguarded `x="$(f)"` under `set -e` is the exact shape that turned a
    # top-level array into an uncontrolled crash with an undocumented exit
    # status. An invariant worth relying on is worth failing loudly on.
    if ! prescribed_rank="$(dial_rank "$dial" "$prescribed")"; then
      fatal "internal: profile '$profile' prescribes '$prescribed' for dial '$dial', which is not a declared value"
    fi
    if ! resolved_rank="$(dial_rank "$dial" "$resolved")"; then
      fatal "internal: resolved value '$(san "$resolved")' for dial '$dial' is not a declared value"
    fi
    # A HIGHER rank means further down the value list, i.e. LESS governed than
    # the profile prescribes. Only that direction is a deviation; an override
    # that tightens a dial is simply a stricter repo.
    if [ "$resolved_rank" -gt "$prescribed_rank" ]; then
      deviation=true
      deviations_json="$(jq -c --arg d "$dial" '. + [$d]' <<<"$deviations_json")"
    fi
  else
    resolved="$prescribed"
    source="$profile_source"
    if [ "$source" = "declared" ]; then
      source="profile"
    fi
  fi

  dials_json="$(jq -c \
    --arg dial "$dial" \
    --arg value "$resolved" \
    --arg source "$source" \
    --arg prescribed "$prescribed" \
    --argjson deviation "$deviation" \
    '. + {($dial): {value: $value, source: $source, profile_value: $prescribed, deviation: $deviation}}' \
    <<<"$dials_json")"
done < <(dial_names)

rung="$(profile_field "$profile" 2)"

# A GATED repo sitting on R1 is the quietest posture this resolver can report,
# and quiet is the problem: at 'adopting' every alarm channel is empty BY
# DESIGN — adoption only warns, coverage only records, and a declared R1 with
# no overrides produces no deviations at all. A consumer that keys off
# `.deviations` alone therefore reads "gated repo, nothing to report" and
# "ungoverned repo, nothing to report" identically. Say it out loud instead, so
# AB#647's approval step has something to announce and R1 has to be a choice
# somebody renews rather than a rung a repo quietly stays on for a year.
if [ "$gated" = true ] && [ "$rung" = "R1" ]; then
  add_warning "$(san_path "$gate_file") is gated but resolves to rung R1 ('$profile'): gates announce rather than deny and evidence is recorded rather than required, so this posture reports no deviations even when it is the weakest one available to a gated repo. Promotion is a tracked work item, not a silent edit."
fi

vocabulary='null'
if [ "$with_vocabulary" -eq 1 ]; then
  vocabulary="$(vocabulary_json)" || fatal "internal: the vocabulary could not be rendered"
fi

jq -n \
  --arg gate_file "$gate_file" \
  --argjson gate_file_present "$present" \
  --argjson gated "$gated" \
  --arg profile "$profile" \
  --arg rung "$rung" \
  --arg profile_source "$profile_source" \
  --argjson dials "$dials_json" \
  --argjson deviations "$deviations_json" \
  --argjson warnings "$warnings_json" \
  --argjson vocabulary "$vocabulary" \
  '{
     gate_file: $gate_file,
     gate_file_present: $gate_file_present,
     gated: $gated,
     profile: $profile,
     rung: $rung,
     profile_source: $profile_source,
     dials: $dials,
     deviations: $deviations,
     warnings: $warnings
   } + (if $vocabulary == null then {} else {vocabulary: $vocabulary} end)'
