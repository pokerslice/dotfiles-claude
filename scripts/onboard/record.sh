#!/usr/bin/env bash
# record.sh — the onboarding record of a target repository (REQ-1034, AB#1042).
#
# THE PROBLEM. Onboarding used to copy `"governance": "adopting"` out of the
# gate.json template unless somebody asked for more. The rung a repository runs
# on was therefore whatever the template said, nobody could later tell whether
# an Operator had ever chosen it, and onboarding the same repository again could
# quietly hand it a different rung. REQ-1034 makes the rung a CHOICE the
# Operator makes with every rung's consequences in front of them, and makes
# that choice a record: which rung, who chose it, and when.
#
# THE RECORD. `.claude/onboarding.json` in the TARGET repository:
#   {
#     "schema":          "onboarding/v1",
#     "harness_release": "<git describe --tags --always of this harness>",
#     "governance":      { "rung": "<ungated|profile>",
#                          "chosen_by": "<the target repo's git user.name>",
#                          "chosen_at": "<UTC, YYYY-MM-DDThh:mm:ssZ>" },
#     "legacy":          [ ... ]
#   }
# `governance` is ABSENT until the Operator has chosen: an absent key is how the
# record says "undecided", and `show` reports exactly that. `legacy` is kept as
# it is found; filling it is a later Story's. No other key is accepted.
#
# `chosen_by` and `chosen_at` are SELF-ASSERTED LABELS, not proof. `chosen_by`
# is whatever git reports as user.name in the target repository — any scope,
# including the environment — and nothing here can tell an Operator who answered
# from an agent that ran this script unprompted. The record is a protected path
# reviewed with the declaration; that review, not the label, is the assurance.
#
# ORDER: CHECK -> DECLARE -> RECORD. The onboarding step (home/skills/
# onboard-project/SKILL.md § 2) runs `check`, then writes the declaration
# (gate.json, or none for `ungated`), then runs `set-rung`. `set-rung` refuses a
# rung the declaration does not already hold, so a declaration that is refused,
# blocked or abandoned never leaves a record running ahead of the posture.
#
# The rules live here and not in skill prose:
#   * The rung must be in the resolver's vocabulary — `ungated` (R0, a repo
#     that declares no protected paths) or a profile scripts/governance-profile.sh
#     lists. The vocabulary is read from the resolver (`--with-vocabulary`),
#     never retyped here: a second copy stays green after the original changes
#     (AB#535).
#   * THE FLOOR is the HIGHER of the recorded rung and what the repository's
#     gate.json declares (the profile when `governance` is explicit, R1 for any
#     protected path). A rung below it is refused (exit 3) BEFORE anything else
#     is decided — including "already recorded, unchanged" — so a record that
#     fell behind a later promotion cannot be used to re-declare the lower rung.
#     Lowering a rung is a tracked work item editing the self-protected
#     gate.json under review (docs/governance-profile.md § Demotion and
#     promotion), never an answer to an onboarding question.
#   * A DEFAULT IS NOT A CHOICE, BUT IT IS WHAT IS ENFORCED. A gated gate.json
#     without a `governance` key resolves to the most-governed profile, and
#     that is the posture its edits run under today. A rung below it is refused
#     (exit 3), naming the effective default: going below what is enforced is a
#     lowering, so it follows the rule for lowering a rung — a tracked work item
#     declares the lower profile in gate.json under review — and is never an
#     onboarding answer. Once that declaration has landed it is the floor, and
#     the rung it declares is recorded like any other.
#   * Choosing the rung already recorded changes nothing: no rewrite, no new
#     timestamp. Onboarding again never changes a rung silently.
#   * Once the repository's gate.json protects the record, rewriting it needs
#     the work-item marker (.claude/wi-context.json), exactly as an edit-tool
#     write would. The one exception is the FIRST record of a declaration not
#     yet committed (no record exists, no .claude/gate.json at HEAD): that is
#     the onboarding's own first declaration, the bootstrap the edit gate grants
#     gate.json's first write, and a first record can lower nothing.
#   * `chosen_by` is the target repository's git user.name. With none
#     configured the choice is refused.
#
# WHAT THIS SCRIPT TRUSTS. The record, the target's gate.json and the marker are
# UNTRUSTED input: they are tracked in a repository someone else can write to,
# and the recorded rung decides what a later onboarding may lower. So:
#   * --repo must be the repository's git toplevel, and its `.claude` must be a
#     real directory inside it — never a symlink, never a path that leaves the
#     repository — so the record and the declaration are read and written where
#     the edit gate looks;
#   * the record must read the way it parses (one JSON object, no duplicate key
#     — jq keeps the last occurrence while a reviewer sees the first), and it is
#     never followed through a symlink;
#   * the record is written to a temporary file in the same `.claude` directory
#     and renamed over the old one (atomic), under a lock, so an interrupted or
#     concurrent onboarding cannot leave a torn record or lose a higher choice;
#   * every untrusted value echoed into a diagnostic is stripped of control,
#     C1 and bidirectional/format characters and bounded in length by
#     character.
#
# NOT DONE HERE. This script never edits gate.json: declaring the posture there
# is the onboarding step's, between `check` and `set-rung`.
#
# Usage:
#   record.sh check --repo <dir> --rung <ungated|profile>
#       Judge a choice BEFORE it is declared. Writes nothing. Prints one line.
#   record.sh set-rung --repo <dir> --rung <ungated|profile>
#       Record the Operator's choice, once the declaration holds it.
#   record.sh show --repo <dir>
#       Print the record and the declared posture as JSON: "status"
#       ("recorded"|"undecided"), "file", "present", when recorded "rung",
#       "chosen_by", "chosen_at", "harness_release" whenever a record exists,
#       "posture" (what gate.json
#       declares and what it resolves to) and "consistent" (true when the
#       recorded rung is the declared one, false when not, null when undecided).
#   record.sh validate (--repo <dir> | --file <path> [--file <path> ...])
#       Validate records' shape, several in one run. Silent + exit 0 when all are
#       valid; one `onboard-record: <path> <reason>` line on stderr per refused
#       file + exit 1 otherwise (scripts/validate-config.sh calls this).
#   record.sh protects --gate-file <path>
#       Exit 0 when that gate.json's `protected` globs cover
#       .claude/onboarding.json (judged with the edit gate's own matcher);
#       exit 1, with the reason, when they do not or cannot be judged.
#   record.sh rungs
#       Print the rung vocabulary, lowest first, one `<rung>\t<R-level>` line each.
#
# Exit: 0 ok; 1 refused (invalid record, unknown rung, no chooser, an unreadable
# declaration, a declaration that does not hold the rung yet, no work-item
# marker, a held lock); 2 usage; 3 refused: the choice would lower the rung.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
HARNESS_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
RESOLVER="$HARNESS_ROOT/scripts/governance-profile.sh"
HOOK_LIB="$HARNESS_ROOT/home/hooks/lib.sh"
RECORD_SCHEMA="onboarding/v1"
RECORD_REL=".claude/onboarding.json"
UNGATED="ungated"
TAB="$(printf '\t')"

# Characters never let through into a diagnostic or a recorded name: C0 and
# DEL, C1 (U+0080-U+009F, which includes the 8-bit CSI), and the invisible
# format and bidirectional controls (soft hyphen, Arabic letter mark, Mongolian
# vowel separator, zero-width and directional marks, embeddings and overrides,
# word joiner and invisible operators, isolates, BOM). One jq definition, used
# by the sanitizers and by the record's validator alike.
JQ_DEFS='def unsafe_re: "[\u0000-\u001f\u007f-\u009f­؜᠎​-‏‪-‮⁠-⁤⁦-⁯﻿]";'

say() { printf 'onboard-record: %s\n' "$(printf '%s' "$1" | tr -d '\000-\037\177')" >&2; }
refuse() { say "$1"; exit 1; }
usage_error() { say "$1"; exit 2; }

command -v jq >/dev/null 2>&1 || refuse "jq is not on PATH — the record cannot be read or written"

# clean <string> [max] — the string with every unsafe character removed; when
# max > 0, bounded to max CHARACTERS (never a cut through a multi-byte one),
# a cut marked so it cannot pass for the whole. Paths this script was given
# are cleaned unbounded, so a command it suggests stays runnable.
clean() {
  printf '%s' "$1" | jq -Rrs --argjson max "${2:-0}" "$JQ_DEFS"'
    gsub(unsafe_re; "") | if $max > 0 and length > $max then .[:$max] + "..." else . end'
}
# san <string> — an UNTRUSTED value made safe for a diagnostic.
san() { clean "$1" 80; }

# _git_clean — git against exactly one repository: the variables that would
# point git at another repository, work tree, index or object store are removed
# first, so an inherited GIT_DIR cannot make the record name another repo's
# release or another repo's user. (Configuration injected through the
# environment is NOT removed — a sandbox may depend on it — which is one more
# reason chosen_by is a label.)
_git_clean() {
  env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
      -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_NAMESPACE \
      git "$@"
}

# harness_release — the release of the harness this script ships in; `unknown`
# when it cannot be read or is not well-formed (the same rule the feedback
# port applies to the version it reports).
harness_release() {
  local v re='^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$'
  v="$(_git_clean -C "$HARNESS_ROOT" describe --tags --always 2>/dev/null || true)"
  [[ "$v" =~ $re ]] || v="unknown"
  printf '%s' "$v"
}

# load_vocabulary — set VOCAB to `<rung>\t<level>` lines, LOWEST first:
# `ungated` (0), then every profile the resolver knows, by its R-level, and
# LEVELS_JSON to the same as {"<rung>": level}. Read from the resolver; a
# resolver that answers nothing, or answers something malformed, is a refusal,
# never an empty vocabulary that would let any rung — or none — through. Called
# ONCE, in the main shell (never inside a $(...), where both the refusal and the
# cached value would be lost), before anything reads the vocabulary.
VOCAB=""
LEVELS_JSON=""
load_vocabulary() {
  local out rows
  [ -f "$RESOLVER" ] || refuse "the governance resolver is missing ($(clean "$RESOLVER")) — the rung vocabulary cannot be read"
  # Only the vocabulary is wanted, so resolve a gate file that cannot exist:
  # nothing can be created below /dev/null, so no repository is read and no
  # temporary file is needed.
  if ! out="$(bash "$RESOLVER" --with-vocabulary --gate-file /dev/null/absent-gate.json 2>/dev/null)"; then
    refuse "the governance resolver failed — the rung vocabulary cannot be read"
  fi
  # Every profile must be well-formed; one that is not makes the whole answer
  # unusable rather than silently shrinking the vocabulary.
  if ! rows="$(printf '%s' "$out" | jq -r '
        .vocabulary.profiles
        | if type == "array" and length > 0
             and all(.[]; (.name | type == "string") and (.name | test("\\A[a-z][a-z0-9-]{0,31}\\z"))
                          and (.rung | type == "string") and (.rung | test("\\AR[1-9]\\z")))
          then .[] | "\(.name)\t\(.rung | ltrimstr("R"))"
          else error("malformed vocabulary") end' 2>/dev/null)" || [ -z "$rows" ]; then
    refuse "the governance resolver returned no usable profile vocabulary"
  fi
  if printf '%s\n' "$rows" | cut -f1 | grep -qx "$UNGATED"; then
    refuse "the governance resolver names a profile '$UNGATED', which collides with rung R0"
  fi
  VOCAB="$(printf '%s\t0\n%s\n' "$UNGATED" "$rows" | sort -t "$TAB" -k2,2n)"
  LEVELS_JSON="$(printf '%s\n' "$VOCAB" | jq -R -s -c '
    split("\n") | map(select(length > 0) | split("\t") | {(.[0]): (.[1] | tonumber)}) | add')"
}

rung_vocabulary() { printf '%s\n' "$VOCAB"; }

# rung_level <rung> — the rung's level; returns 1 when it is not in the vocabulary.
rung_level() {
  # A plain loop over the lines rather than a here-document or here-string:
  # bash 3.2 backs both with a temp file, which a sandboxed run may not create.
  # The lines hold only names and digits the loader validated, so the unquoted
  # split cannot glob.
  local line IFS='
'
  for line in $VOCAB; do
    if [ "${line%%"$TAB"*}" = "$1" ]; then printf '%s' "${line#*"$TAB"}"; return 0; fi
  done
  return 1
}

rung_list_text() {
  rung_vocabulary | cut -f1 | tr '\n' ' ' | sed 's/ $//; s/ /, /g'
}

# record_problems <file> — the SINGLE predicate for "is this a well-formed
# onboarding/v1 record". Prints one reason and returns 1 when it is not;
# silent, return 0 when it is. Every jq pattern is anchored with \A...\z: jq's
# `$` also matches before a final newline, so "…Z\n" would otherwise pass.
record_problems() {
  local f="$1" n dup why
  if [ -L "$f" ]; then printf '%s' "is a symlink — a record is never read through one"; return 1; fi
  if [ ! -f "$f" ]; then printf '%s' "is not a regular file"; return 1; fi
  if [ ! -r "$f" ]; then printf '%s' "is not readable"; return 1; fi
  if ! n="$(jq -s 'length' "$f" 2>/dev/null)"; then printf '%s' "is not valid JSON"; return 1; fi
  if [ "$n" -ne 1 ]; then printf '%s' "holds $n top-level JSON values, not exactly one"; return 1; fi
  if ! jq -e 'type == "object"' "$f" >/dev/null 2>&1; then printf '%s' "is not a JSON object"; return 1; fi
  # Duplicate keys at the top level and inside `governance`, counted per key
  # occurrence over jq's event stream (which, unlike the parsed object, still
  # holds both) — the same technique, and the same reason, as the resolver's.
  if ! dup="$(jq -rn --stream '
        def occ($depth): select((length == 2 and (.[0]|length) == $depth)
                             or (length == 1 and (.[0]|length) == $depth + 1));
        reduce (inputs | (occ(1) | ["top", .[0][0]]),
                         (occ(2) | select(.[0][0] == "governance") | ["gov", .[0][1]])) as $k
          ({}; .[$k[0]][$k[1] | tostring] += 1)
        | [ (.top // {} | to_entries | map(select(.value > 1) | .key)),
            (.gov // {} | to_entries | map(select(.value > 1) | "governance." + .key)) ]
        | add | join(", ")' "$f" 2>/dev/null)"; then
    printf '%s' "could not be scanned for duplicate keys"; return 1
  fi
  if [ -n "$dup" ]; then printf '%s' "repeats key(s) [$(san "$dup")] — the last occurrence would silently win"; return 1; fi
  why="$(jq -r --arg schema "$RECORD_SCHEMA" --argjson levels "$LEVELS_JSON" "$JQ_DEFS"'
      # A real UTC calendar time: the shape, then every field in its range
      # (a 9999-99-99T99:99:99Z or a February 30th is not a time anybody chose).
      def iso:
        if type == "string" and test("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z") then
          [.[0:4], .[5:7], .[8:10], .[11:13], .[14:16], .[17:19]] | map(tonumber) as [$y, $mo, $d, $h, $mi, $s]
          | $y >= 1970 and $mo >= 1 and $mo <= 12 and $d >= 1
            and $d <= ([31, (if ($y % 4 == 0 and $y % 100 != 0) or $y % 400 == 0 then 29 else 28 end),
                        31, 30, 31, 30, 31, 31, 30, 31, 30, 31][$mo - 1])
            and $h <= 23 and $mi <= 59 and $s <= 59
        else false end;
      def plain: type == "string" and length > 0 and length <= 128 and (test(unsafe_re) | not);
      def rung_ok: type == "string" and (. as $r | $levels | has($r));
      if (keys - ["schema", "harness_release", "governance", "legacy"]) | length > 0 then
        "carries a key other than schema, harness_release, governance and legacy"
      elif .schema != $schema then "does not declare schema \($schema)"
      elif (.harness_release | type == "string" and test("\\A[A-Za-z0-9][A-Za-z0-9._+-]{0,63}\\z")) | not then
        "has no well-formed harness_release"
      elif (.legacy | type) != "array" then "has no legacy array"
      elif has("governance") | not then ""
      elif (.governance | type) != "object" then "has a governance value that is not an object"
      elif (.governance | keys) != ["chosen_at", "chosen_by", "rung"] then
        "has a governance object without exactly rung, chosen_by and chosen_at"
      elif (.governance.rung | rung_ok) | not then
        "names a governance.rung that is not in the vocabulary (\($levels | to_entries | sort_by(.value) | map(.key) | join(", ")))"
      elif (.governance.chosen_by | plain) | not then
        "has a governance.chosen_by that is not a plain, non-empty name of at most 128 characters"
      elif (.governance.chosen_at | iso) | not then
        "has a governance.chosen_at that is not a real UTC YYYY-MM-DDThh:mm:ssZ time"
      else "" end' "$f" 2>/dev/null)" || { printf '%s' "could not be judged"; return 1; }
  if [ -n "$why" ]; then printf '%s' "$why"; return 1; fi
  return 0
}

# gate_protects_record <gate-file> — 0 when the gate file's `protected` globs
# cover .claude/onboarding.json, judged as the edit gate judges a path: its own
# matcher (home/hooks/lib.sh hook_path_matches), path and globs lower-cased.
# 1 when they do not; 2 when it cannot be judged (prints why).
gate_protects_record() {
  local g globs=()
  if ! declare -F hook_path_matches >/dev/null 2>&1; then
    if [ -f "$HOOK_LIB" ]; then
      # shellcheck source=/dev/null
      . "$HOOK_LIB"
    fi
    if ! declare -F hook_path_matches >/dev/null 2>&1 || ! declare -F hook_lc >/dev/null 2>&1; then
      printf '%s' "the edit gate's matcher ($(clean "$HOOK_LIB")) is unavailable"; return 2
    fi
  fi
  if ! jq -e 'type == "object" and ((.protected // []) | type == "array")' "$1" >/dev/null 2>&1; then
    printf '%s' "$(clean "$1") cannot be read as a gate.json"; return 2
  fi
  # Process substitution, not a here-document: bash 3.2 backs a here-document
  # with a temp file, which a sandboxed run may not create.
  while IFS= read -r g; do
    [ -n "$g" ] && globs+=("$(hook_lc "$g")")
  done < <(jq -r '(.protected // [])[] | select(type == "string")' "$1" 2>/dev/null)
  [ "${#globs[@]}" -gt 0 ] || return 1
  hook_path_matches "$(hook_lc "$RECORD_REL")" "${globs[@]}"
}

# resolve_repo — --repo must be the git toplevel, reached physically, and its
# `.claude` (when it exists) a real directory inside it. Sets repo (physical),
# claude, record.
resolve_repo() {
  local phys top tphys cphys
  [ -d "$repo" ] || refuse "$(clean "$repo") is not a directory"
  phys="$(cd "$repo" && pwd -P)" || refuse "$(clean "$repo") cannot be entered"
  top="$(_git_clean -C "$phys" rev-parse --show-toplevel 2>/dev/null)" || top=""
  [ -n "$top" ] || refuse "$(clean "$repo") is not inside a git work tree — the record belongs at a repository's toplevel"
  tphys="$(cd "$top" && pwd -P)" || refuse "the toplevel of $(clean "$repo") cannot be entered"
  if [ "$phys" != "$tphys" ]; then
    refuse "$(clean "$repo") is not the repository's toplevel ($(clean "$tphys")) — pass --repo $(clean "$tphys"); a record anywhere else is one the edit gate and every later onboarding ignore"
  fi
  repo="$phys"
  claude="$repo/.claude"
  record="$repo/$RECORD_REL"
  if [ -L "$claude" ]; then
    refuse "$(clean "$claude") is a symlink — the record and the declaration are never read or written through one"
  fi
  if [ -e "$claude" ]; then
    [ -d "$claude" ] || refuse "$(clean "$claude") is not a directory"
    cphys="$(cd "$claude" && pwd -P)" || refuse "$(clean "$claude") cannot be entered"
    [ "$cphys" = "$repo/.claude" ] || refuse "$(clean "$claude") resolves to $(clean "$cphys"), outside the repository — refused"
  fi
}

# read_record — validate an existing record and read its choice. A record that
# exists must be valid before anything reads a rung out of it: an unreadable
# record is repaired, never overwritten, because the rung it holds is what
# decides whether a new choice lowers it.
read_record() {
  local why
  existing=0; recorded=""; rec_level=0; recorded_by=""; recorded_at=""; harness_rel=""
  if [ -e "$record" ] || [ -L "$record" ]; then
    existing=1
    if ! why="$(record_problems "$record")"; then
      refuse "$(clean "$record") $why — it is never overwritten. Restore it from version control, or repair it under a tracked work item; deleting it is no remedy, because that erases the recorded rung, and the record is a protected path"
    fi
    harness_rel="$(jq -r '.harness_release' "$record")"
    if jq -e 'has("governance")' "$record" >/dev/null 2>&1; then
      recorded="$(jq -r '.governance.rung' "$record")"
      recorded_by="$(jq -r '.governance.chosen_by' "$record")"
      recorded_at="$(jq -r '.governance.chosen_at' "$record")"
      rec_level="$(rung_level "$recorded")"
    fi
  fi
}

# read_posture — what the repository's gate.json declares, through the resolver.
#   declared_rung: the rung the declaration puts the repo on — `ungated` with no
#                  gate.json or no protected path, the profile when `governance`
#                  is explicit, EMPTY for a gated file that omits it;
#   eff_rung / eff_level: what is enforced today (for a gated file without the
#                  key, the resolver's most-governed default);
#   decl_floor:    the level the declaration holds the repo at — the declared
#                  profile's, or 1 for any protected path (a gated repo is not R0).
read_posture() {
  local g="$claude/gate.json" posture gated_raw profile
  gate_present=0; gated=false; declared_rung="$UNGATED"; eff_rung="$UNGATED"; eff_level=0
  decl_floor=0; posture_source="none"
  if [ -e "$g" ] || [ -L "$g" ]; then
    gate_present=1
    if ! posture="$(bash "$RESOLVER" --repo "$repo" 2>/dev/null)"; then
      refuse "$(clean "$g") cannot be resolved — fix the declaration before choosing a rung (run: bash $(clean "$RESOLVER") --repo $(clean "$repo") — it names the problem)"
    fi
    gated_raw="$(printf '%s' "$posture" | jq -r '.gated // false')"
    profile="$(printf '%s' "$posture" | jq -r '.profile // ""')"
    posture_source="$(printf '%s' "$posture" | jq -r '.profile_source // "none"')"
    [ "$gated_raw" = true ] && gated=true
    if [ "$posture_source" = declared ]; then
      declared_rung="$profile"
      eff_rung="$profile"
      eff_level="$(rung_level "$profile")" || refuse "$(clean "$g") declares '$(san "$profile")', which the vocabulary does not hold"
      decl_floor="$eff_level"
    elif [ "$gated" = true ]; then
      declared_rung=""
      eff_rung="$profile"
      eff_level="$(rung_level "$profile")" || refuse "the resolver's default profile '$(san "$profile")' is not in the vocabulary"
      decl_floor=1
    else
      posture_source="none"
    fi
  fi
}

# judge — the floor, from the record and the declaration together.
judge() {
  read_record
  read_posture
  floor_level="$rec_level"; floor_why=""; stale_note=""
  if [ -n "$recorded" ]; then
    floor_why="the recorded rung '$recorded' (chosen by $(san "$recorded_by") at $recorded_at)"
  fi
  if [ "$decl_floor" -gt "$floor_level" ]; then
    floor_level="$decl_floor"
    if [ -n "$declared_rung" ]; then
      floor_why="the rung '$declared_rung' that .claude/gate.json declares"
    else
      floor_why="the protected paths .claude/gate.json declares (a gated repository is not R0)"
    fi
    if [ -n "$recorded" ]; then
      stale_note="The record is stale: it says '$recorded' (R$rec_level), but .claude/gate.json holds the repository at R$decl_floor — a change that did not update the record."
    fi
  fi
}

LOWERING_RULE="Lowering a rung is not reached through onboarding: it is a tracked work item that edits the self-protected .claude/gate.json (and this record) under review — see docs/governance-profile.md § Demotion and promotion. The declared posture and this record stay unchanged until it lands."

# decide — the refusals `check` and `set-rung` share, before any "unchanged"
# exit: a rung below the floor, then a rung below an enforced default (exit 3).
decide() {
  if [ "$want_level" -lt "$floor_level" ]; then
    say "refused: '$rung' (R$want_level) is lower than $floor_why (R$floor_level)."
    [ -z "$stale_note" ] || say "$stale_note"
    say "$LOWERING_RULE"
    exit 3
  fi
  if [ -z "$declared_rung" ] && [ "$want_level" -lt "$eff_level" ]; then
    say "refused: effective '$eff_rung' (R$eff_level, by default) -> chosen '$rung' (R$want_level). .claude/gate.json declares protected paths but no governance profile, so the resolver enforces its most-governed default, '$eff_rung', today; choosing '$rung' lowers what is enforced, and a default is not a choice anybody can be shown to have made."
    say "$LOWERING_RULE"
    exit 3
  fi
}

# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------
[ "$#" -ge 1 ] || usage_error "usage: record.sh check|set-rung|show|validate|protects|rungs [options] (see --help)"
cmd="$1"; shift
case "$cmd" in
  -h|--help)
    sed -n '/^# Usage:/,/^# Exit:/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 0 ;;
  check|set-rung|show|validate|protects|rungs) ;;
  *) usage_error "unknown command: $(san "$cmd")" ;;
esac

repo=""; rung=""; gate_file=""
files=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo) [ "$#" -ge 2 ] || usage_error "--repo needs a directory"; repo="$2"; shift 2 ;;
    --rung) [ "$#" -ge 2 ] || usage_error "--rung needs a rung"; rung="$2"; shift 2 ;;
    --file) [ "$#" -ge 2 ] || usage_error "--file needs a path"; files+=("$2"); shift 2 ;;
    --gate-file) [ "$#" -ge 2 ] || usage_error "--gate-file needs a path"; gate_file="$2"; shift 2 ;;
    *) usage_error "unknown option: $(san "$1")" ;;
  esac
done
nfiles="${#files[@]}"

case "$cmd" in
  protects)
    { [ -z "$repo" ] && [ -z "$rung" ] && [ "$nfiles" -eq 0 ]; } \
      || usage_error "protects takes only --gate-file"
    [ -n "$gate_file" ] || usage_error "protects needs --gate-file <path>"
    [ -f "$gate_file" ] || refuse "$(clean "$gate_file") is not a file"
    prc=0; why="$(gate_protects_record "$gate_file")" || prc=$?
    case "$prc" in
      0) exit 0 ;;
      1) refuse "$(clean "$gate_file") declares no protected pattern covering '$RECORD_REL'" ;;
      *) refuse "$why — cannot judge whether $(clean "$gate_file") protects '$RECORD_REL'" ;;
    esac ;;
esac
[ -z "$gate_file" ] || usage_error "--gate-file belongs to protects"

load_vocabulary

case "$cmd" in
  rungs)
    { [ -z "$repo" ] && [ -z "$rung" ] && [ "$nfiles" -eq 0 ]; } || usage_error "rungs takes no options"
    rung_vocabulary | sed "s/$TAB/${TAB}R/"
    exit 0 ;;
  validate)
    [ -z "$rung" ] || usage_error "validate takes no --rung"
    if [ -n "$repo" ] && [ "$nfiles" -gt 0 ]; then usage_error "--repo and --file are mutually exclusive"; fi
    if [ "$nfiles" -eq 0 ]; then
      [ -n "$repo" ] || usage_error "validate needs --repo <dir> or --file <path>"
      resolve_repo
      files=("$record")
    fi
    vrc=0
    for f in "${files[@]}"; do
      if ! why="$(record_problems "$f")"; then
        say "$(clean "$f") $why"
        vrc=1
      fi
    done
    exit "$vrc" ;;
esac

# check, show and set-rung all act on a repository.
[ "$nfiles" -eq 0 ] || usage_error "$cmd takes --repo, not --file"
[ -n "$repo" ] || usage_error "$cmd needs --repo <dir>"

if [ "$cmd" = show ]; then
  [ -z "$rung" ] || usage_error "show takes no --rung"
  resolve_repo
  read_record
  read_posture
  jq -n -c --arg file "$record" --argjson present "$([ "$existing" -eq 1 ] && echo true || echo false)" \
        --arg rung "$recorded" --arg by "$recorded_by" --arg at "$recorded_at" \
        --arg rel "$harness_rel" --argjson gate "$([ "$gate_present" -eq 1 ] && echo true || echo false)" \
        --argjson gated "$gated" --arg declared "$declared_rung" --arg eff "$eff_rung" \
        --arg efflevel "R$eff_level" --arg source "$posture_source" '
    (if $rung == "" then {status: "undecided"} else {status: "recorded"} end)
    + {file: $file, present: $present}
    + (if $rung == "" then {} else {rung: $rung, chosen_by: $by, chosen_at: $at} end)
    + (if $present then {harness_release: $rel} else {} end)
    + {posture: {gate_json: $gate, gated: $gated,
                 declared_rung: (if $declared == "" then null else $declared end),
                 effective_rung: $eff, effective_level: $efflevel, source: $source},
       consistent: (if $rung == "" then null else ($rung == $declared) end)}'
  exit 0
fi

# ---- check / set-rung -----------------------------------------------------
[ -n "$rung" ] || usage_error "$cmd needs --rung <$(rung_list_text | sed 's/, /|/g')>"
if ! want_level="$(rung_level "$rung")"; then
  refuse "'$(san "$rung")' is not a rung — choose one of: $(rung_list_text)"
fi

resolve_repo

if [ "$cmd" = check ]; then
  judge
  decide
  if [ "$rung" = "$recorded" ] && [ "$declared_rung" = "$rung" ]; then
    printf "onboarding: rung '%s' is already recorded (chosen by %s at %s) and declared — unchanged; nothing to declare or record\n" \
      "$rung" "$(san "$recorded_by")" "$recorded_at"
  else
    [ -z "$stale_note" ] || say "$stale_note"
    if [ "$rung" = "$UNGATED" ]; then
      printf "onboarding: '%s' may be chosen — write no .claude/gate.json, then record it: record.sh set-rung --repo %s --rung %s\n" \
        "$rung" "$(clean "$repo")" "$rung"
    else
      printf "onboarding: '%s' may be chosen — declare it in .claude/gate.json, then record it: record.sh set-rung --repo %s --rung %s\n" \
        "$rung" "$(clean "$repo")" "$rung"
    fi
  fi
  exit 0
fi

# ---- set-rung: under the lock, from here to the rename ---------------------
# The lock is a directory (mkdir is atomic everywhere), held from before the
# record is read until after it is renamed into place, so two onboardings
# cannot both pass the floor on the same old record and the last rename win.
created_claude=0; locked=0; tmp=""; lock=""
cleanup() {
  [ -z "$tmp" ] || rm -f "$tmp"
  [ "$locked" -eq 0 ] || rmdir "$lock" 2>/dev/null || true
  [ "$created_claude" -eq 0 ] || rmdir "$claude" 2>/dev/null || true
}
trap cleanup EXIT
if [ ! -d "$claude" ]; then
  mkdir "$claude" || refuse "cannot create $(clean "$claude")"
  created_claude=1
fi
lock="$claude/.onboarding.json.lock"
tries="${ONBOARD_RECORD_LOCK_TRIES:-50}"
[[ "$tries" =~ ^[1-9][0-9]{0,2}$ ]] || tries=50
n=0
until mkdir "$lock" 2>/dev/null; do
  n=$((n + 1))
  if [ "$n" -ge "$tries" ]; then
    refuse "another onboarding holds $(clean "$lock") — nothing was recorded. If none is running, remove that directory (not the record) and choose again"
  fi
  sleep 0.1
done
locked=1

judge
decide

# The record never runs ahead of the declaration.
if [ "$declared_rung" != "$rung" ]; then
  if [ "$gate_present" -eq 0 ]; then
    refuse "refused: no .claude/gate.json declares '$rung' yet — declare the posture first (check, declare, then record); a record is never written ahead of the declaration"
  fi
  refuse "refused: .claude/gate.json declares '${declared_rung:-no governance profile}', not '$rung' — declare the posture first (check, declare, then record); a record is never written ahead of the declaration"
fi

if [ "$rung" = "$recorded" ]; then
  printf "onboarding: rung '%s' is already recorded (chosen by %s at %s) — unchanged\n" \
    "$rung" "$(san "$recorded_by")" "$recorded_at"
  exit 0
fi

# A protected record is rewritten only with the work-item marker, as an
# edit-tool write would be; the first record of a declaration not yet committed
# is the bootstrap (see the header).
if [ "$gate_present" -eq 1 ] && [ "$gated" = true ]; then
  prc=0; why="$(gate_protects_record "$claude/gate.json")" || prc=$?
  if [ "$prc" -ne 1 ]; then
    bootstrap=0
    if [ "$existing" -eq 0 ] && ! _git_clean -C "$repo" cat-file -e "HEAD:.claude/gate.json" 2>/dev/null; then
      bootstrap=1
    fi
    if [ "$bootstrap" -eq 0 ]; then
      marker="$claude/wi-context.json"
      if [ -L "$marker" ] || [ ! -f "$marker" ] \
         || ! jq -e 'type == "object" and (.id | type == "string" and length > 0)' "$marker" >/dev/null 2>&1; then
        if [ "$prc" -eq 0 ]; then
          refuse "refused: .claude/gate.json protects $RECORD_REL, and no work-item marker (.claude/wi-context.json with an id) is present — record the rung as part of the tracked edit that declares it; nothing was recorded"
        fi
        refuse "refused: $why, so whether .claude/gate.json protects $RECORD_REL is unknown and it is treated as protected — no work-item marker is present; nothing was recorded"
      fi
    fi
  fi
fi

chosen_by="$(_git_clean -C "$repo" config user.name 2>/dev/null || true)"
chosen_by="$(printf '%s' "$chosen_by" | jq -Rrs "$JQ_DEFS"' gsub(unsafe_re; "") | .[:128]')"
if [ -z "$chosen_by" ]; then
  refuse "$(clean "$repo") has no git user.name — the record must name who chose the rung; set it (git config user.name) and choose again"
fi
chosen_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
release="$(harness_release)"
legacy='[]'
if [ "$existing" -eq 1 ]; then legacy="$(jq -c '.legacy' "$record")"; fi

# Written beside the record and renamed over it: one rename(2) in one directory,
# so an interrupted write leaves the old record or the new one, never a torn one.
tmp="$(mktemp "$claude/.onboarding.json.XXXXXX")" || refuse "mktemp in $(clean "$claude") failed — nothing was recorded"
jq -n --arg schema "$RECORD_SCHEMA" --arg release "$release" --arg rung "$rung" \
      --arg by "$chosen_by" --arg at "$chosen_at" --argjson legacy "$legacy" \
  '{schema: $schema, harness_release: $release,
    governance: {rung: $rung, chosen_by: $by, chosen_at: $at},
    legacy: $legacy}' >"$tmp"
# The record this script writes passes the predicate it holds others to.
if ! why="$(record_problems "$tmp")"; then
  refuse "internal: the record about to be written $why — nothing was recorded"
fi
chmod 644 "$tmp"
mv -f "$tmp" "$record" || refuse "cannot write $(clean "$record") — nothing was recorded"
tmp=""

if [ -n "$recorded" ]; then
  printf "onboarding: rung '%s' recorded (was '%s'), chosen by %s at %s, in %s\n" \
    "$rung" "$recorded" "$chosen_by" "$chosen_at" "$record"
else
  printf "onboarding: rung '%s' recorded, chosen by %s at %s, in %s\n" \
    "$rung" "$chosen_by" "$chosen_at" "$record"
fi
