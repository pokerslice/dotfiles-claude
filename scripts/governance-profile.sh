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
# to proceed on one are AB#647's job; promotion/demotion mechanics are AB#648's.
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
# Usage:
#   governance-profile.sh [--repo <dir>] [--gate-file <path>]
#       Resolve and print the posture as JSON on stdout.
#   governance-profile.sh --validate [--require-governance] [--repo <dir>|--gate-file <path>]
#       Validate the declaration only. Silent + exit 0 when valid; a named
#       message on stderr + exit 1 when not.
#   governance-profile.sh --print-table
#       Render the authoritative dial/profile tables as markdown (the generated
#       block in docs/governance-profile.md).
#
# Exit: 0 ok, 1 invalid declaration (or an internal table defect), 2 usage.
set -euo pipefail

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
runtime_currency|gate,advisory|what happens when the installed runtime is stale'

# <profile>|<rung>|<dial=value,...>|<what the rung means>
# Listed most-governed first: the FIRST line is the default for a repo that
# declares no profile, so this order is load-bearing too.
GOVERNANCE_PROFILES='regulated|R3|tracking=board,adoption=enforce,coverage=gate,landing=queue,containment=sandbox-exec,batch_approval=interactive,runtime_currency=gate|every dial at its most-governed value; nothing is waived
governed|R2|tracking=board,adoption=enforce,coverage=gate,landing=queue,containment=throwaway-home,batch_approval=auto-allowed,runtime_currency=gate|most-governed except that a trusted operator may run batches unattended and accept a throwaway-home containment floor
adopting|R1|tracking=file,adoption=warn,coverage=record,landing=pr-ci,containment=throwaway-home,batch_approval=auto-allowed,runtime_currency=advisory|the fresh-onboarding rung: gates announce rather than deny, evidence is recorded rather than required, and landing is a PR plus required checks'

fatal() { printf 'governance-profile: %s\n' "$1" >&2; exit 1; }
usage_error() { printf 'governance-profile: %s\n' "$1" >&2; exit 2; }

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
# CLI
# -----------------------------------------------------------------------------
repo_dir=""
gate_file=""
mode="resolve"
require_governance=0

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

table_integrity || exit 1

if [ "$mode" = "print-table" ]; then
  print_table
  exit 0
fi

if [ -z "$gate_file" ]; then
  gate_file="${repo_dir:-.}/.claude/gate.json"
fi

command -v jq >/dev/null 2>&1 || fatal "jq is not on PATH — the posture cannot be read"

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
  jq empty "$gate_file" >/dev/null 2>&1 \
    || fatal "$gate_file is not valid JSON — a posture cannot be resolved from a file the gate itself cannot parse"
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
    || fatal "$gate_file: 'governance' must be a string naming a profile ($(profile_names | tr '\n' ' '))"
  profile="$(jq -r '.governance' "$gate_file")"
  if ! profile_field "$profile" 2 >/dev/null; then
    fatal "$gate_file: unknown governance profile '$profile' — declared profiles are: $(profile_names | tr '\n' ' ')"
  fi
else
  profile="$(most_governed_profile)"
  profile_source="default-most-governed"
  if [ "$present" != true ]; then
    add_warning "no $gate_file: this repo is ungated (rung R0) and declares no governance profile; dials resolve as '$profile' so nothing defaults to a lower posture"
  elif [ "$gated" = true ]; then
    add_warning "$gate_file declares protected paths but no 'governance' profile: resolving as the most-governed profile '$profile'. Declare one explicitly."
  else
    add_warning "$gate_file declares no protected paths and no 'governance' profile: this repo is ungated (rung R0); dials resolve as '$profile' so nothing defaults to a lower posture"
  fi
  if [ "$require_governance" -eq 1 ]; then
    fatal "$gate_file: no 'governance' key — this file must declare a profile explicitly ($(profile_names | tr '\n' ' '))"
  fi
fi

# The per-dial overrides. An unknown dial NAME is a hard error for the same
# reason an unknown value is: silently ignoring it leaves the operator believing
# a dial was set when it never was.
if [ "$present" = true ] && jq -e 'has("dials")' "$gate_file" >/dev/null 2>&1; then
  jq -e '.dials | type == "object"' "$gate_file" >/dev/null 2>&1 \
    || fatal "$gate_file: 'dials' must be an object of <dial>: <value> overrides"
  while IFS= read -r key; do
    case "$key" in '') continue ;; esac
    if ! dial_values "$key" >/dev/null; then
      fatal "$gate_file: unknown dial '$key' — declared dials are: $(dial_names | tr '\n' ' ')"
    fi
    jq -e --arg k "$key" '.dials[$k] | type == "string"' "$gate_file" >/dev/null 2>&1 \
      || fatal "$gate_file: dial '$key' must be a string"
    value="$(jq -r --arg k "$key" '.dials[$k]' "$gate_file")"
    if ! dial_rank "$key" "$value" >/dev/null; then
      fatal "$gate_file: dial '$key' has unknown value '$value' — declared values are: $(dial_values "$key")"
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
    prescribed_rank="$(dial_rank "$dial" "$prescribed")"
    resolved_rank="$(dial_rank "$dial" "$resolved")"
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

jq -n \
  --arg gate_file "$gate_file" \
  --argjson gate_file_present "$present" \
  --argjson gated "$gated" \
  --arg profile "$profile" \
  --arg rung "$(profile_field "$profile" 2)" \
  --arg profile_source "$profile_source" \
  --argjson dials "$dials_json" \
  --argjson deviations "$deviations_json" \
  --argjson warnings "$warnings_json" \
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
   }'
