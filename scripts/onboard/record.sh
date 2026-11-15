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
# This script is the ONLY writer of the record, so the rules live here and not
# in skill prose:
#   * The rung must be in the resolver's vocabulary — `ungated` (R0, a repo
#     that declares no protected paths) or a profile scripts/governance-profile.sh
#     lists. The vocabulary is read from the resolver (`--with-vocabulary`),
#     never retyped here: a second copy stays green after the original changes
#     (AB#535).
#   * Choosing the rung already recorded changes nothing: no rewrite, no new
#     timestamp. Onboarding again never changes a rung silently.
#   * A rung LOWER than the recorded one — or than what the repository's
#     gate.json already declares: R1 for any protected path, the profile when
#     `governance` is explicit — is refused (exit 3). Lowering a rung is a
#     tracked work item editing the self-protected gate.json under review (see
#     docs/governance-profile.md § Demotion and promotion), never an answer to
#     an onboarding question; the record stays as it is.
#   * `chosen_by` is the target repository's own git user.name. With none
#     configured the choice is refused: a record that cannot say who chose is
#     not a record.
#
# WHAT THIS SCRIPT TRUSTS. The record and the target's gate.json are UNTRUSTED
# input: they are tracked in a repository someone else can write to, and the
# recorded rung decides what a later onboarding may lower. So the record must
# read the way it parses (one JSON object, no duplicate key — jq keeps the last
# occurrence while a reviewer sees the first), it is never followed through a
# symlink, and every value echoed into a diagnostic is stripped of control
# characters and bounded in length.
#
# NOT DONE HERE. This script never edits gate.json: declaring the posture there
# is the onboarding step's (home/skills/onboard-project/SKILL.md § 2), after
# this script has accepted the choice.
#
# Usage:
#   record.sh set-rung --repo <dir> --rung <ungated|profile>
#       Record the Operator's choice. Prints one line saying what happened.
#   record.sh show --repo <dir>
#       Print the recorded posture as JSON: {"status":"recorded"|"undecided",
#       "file","present", and when recorded "rung","chosen_by","chosen_at"}
#       plus "harness_release" whenever a record exists.
#   record.sh validate (--repo <dir> | --file <path>)
#       Validate a record's shape. Silent + exit 0 when valid; one named line on
#       stderr + exit 1 when not (scripts/validate-config.sh calls this).
#   record.sh rungs
#       Print the rung vocabulary, lowest first, one `<rung>\t<R-level>` line each.
#
# Exit: 0 ok; 1 refused (invalid record, unknown rung, no chooser, an unreadable
# declaration); 2 usage; 3 refused: the choice would lower the rung.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
HARNESS_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
RESOLVER="$HARNESS_ROOT/scripts/governance-profile.sh"
RECORD_SCHEMA="onboarding/v1"
RECORD_REL=".claude/onboarding.json"
UNGATED="ungated"

# san <string> — an UNTRUSTED value made safe for a diagnostic: every control
# character removed (no second line, no cursor return, no ANSI escape) and the
# result bounded to 80 characters, a cut marked so it cannot pass for the whole.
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

say() { printf 'onboard-record: %s\n' "$(printf '%s' "$1" | tr -d '\000-\037\177')" >&2; }
refuse() { say "$1"; exit 1; }
usage_error() { say "$1"; exit 2; }

command -v jq >/dev/null 2>&1 || refuse "jq is not on PATH — the record cannot be read or written"

# hgit / tgit — git against exactly one repository: the variables that would
# point git at another repository, work tree, index or object store are removed
# first, so an inherited GIT_DIR cannot make the record name another repo's
# release or another repo's user.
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
# `ungated` (0), then every profile the resolver knows, by its R-level. Read
# from the resolver; a resolver that answers nothing, or answers something
# malformed, is a refusal, never an empty vocabulary that would let any rung —
# or none — through. Called ONCE, in the main shell (never inside a $(...),
# where both the refusal and the cached value would be lost), before anything
# reads the vocabulary.
VOCAB=""
TAB="$(printf '\t')"
load_vocabulary() {
  local tmp out rows
  [ -f "$RESOLVER" ] || refuse "the governance resolver is missing ($(san "$RESOLVER")) — the rung vocabulary cannot be read"
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/onboard-vocab.XXXXXX")" || refuse "mktemp failed — the rung vocabulary cannot be read"
  # A gate file that does not exist resolves without reading any repository;
  # only the vocabulary is wanted here.
  if ! out="$(bash "$RESOLVER" --with-vocabulary --gate-file "$tmp/absent.json" 2>/dev/null)"; then
    rm -rf "$tmp"
    refuse "the governance resolver failed — the rung vocabulary cannot be read"
  fi
  rm -rf "$tmp"
  # Every profile must be well-formed; one that is not makes the whole answer
  # unusable rather than silently shrinking the vocabulary.
  if ! rows="$(printf '%s' "$out" | jq -r '
        .vocabulary.profiles
        | if type == "array" and length > 0
             and all(.[]; (.name | type == "string") and (.name | test("^[a-z][a-z0-9-]{0,31}$"))
                          and (.rung | type == "string") and (.rung | test("^R[1-9]$")))
          then .[] | "\(.name)\t\(.rung | ltrimstr("R"))"
          else error("malformed vocabulary") end' 2>/dev/null)" || [ -z "$rows" ]; then
    refuse "the governance resolver returned no usable profile vocabulary"
  fi
  if printf '%s\n' "$rows" | cut -f1 | grep -qx "$UNGATED"; then
    refuse "the governance resolver names a profile '$UNGATED', which collides with rung R0"
  fi
  VOCAB="$(printf '%s\t0\n%s\n' "$UNGATED" "$rows" | sort -t "$TAB" -k2,2n)"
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

rung_names_json() {
  rung_vocabulary | cut -f1 | jq -R -s -c 'split("\n") | map(select(length > 0))'
}

rung_list_text() {
  rung_vocabulary | cut -f1 | tr '\n' ' ' | sed 's/ $//; s/ /, /g'
}

# record_problems <file> — the SINGLE predicate for "is this a well-formed
# onboarding/v1 record". Prints one reason and returns 1 when it is not;
# silent, return 0 when it is.
record_problems() {
  local f="$1" n dup why names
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
  names="$(rung_names_json)"
  why="$(jq -r --arg schema "$RECORD_SCHEMA" --argjson rungs "$names" '
      def iso: type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$");
      def plain: type == "string" and length > 0 and length <= 128 and (test("[\u0000-\u001f\u007f]") | not);
      if (keys - ["schema", "harness_release", "governance", "legacy"]) | length > 0 then
        "carries a key other than schema, harness_release, governance and legacy"
      elif .schema != $schema then "does not declare schema \($schema)"
      elif (.harness_release | type == "string" and test("^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$")) | not then
        "has no well-formed harness_release"
      elif (.legacy | type) != "array" then "has no legacy array"
      elif has("governance") | not then ""
      elif (.governance | type) != "object" then "has a governance value that is not an object"
      elif (.governance | keys) != ["chosen_at", "chosen_by", "rung"] then
        "has a governance object without exactly rung, chosen_by and chosen_at"
      elif (.governance.rung | type == "string") and (.governance.rung as $r | $rungs | index($r)) then
        if (.governance.chosen_by | plain) | not then "has a governance.chosen_by that is not a plain, non-empty name"
        elif (.governance.chosen_at | iso) | not then "has a governance.chosen_at that is not a UTC YYYY-MM-DDThh:mm:ssZ time"
        else "" end
      else "names a governance.rung that is not in the vocabulary (\($rungs | join(", ")))"
      end' "$f" 2>/dev/null)" || { printf '%s' "could not be judged"; return 1; }
  if [ -n "$why" ]; then printf '%s' "$why"; return 1; fi
  return 0
}

# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------
[ "$#" -ge 1 ] || usage_error "usage: record.sh set-rung|show|validate|rungs [options] (see --help)"
cmd="$1"; shift
case "$cmd" in
  -h|--help)
    sed -n '/^# Usage:/,/^# Exit:/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 0 ;;
  set-rung|show|validate|rungs) ;;
  *) usage_error "unknown command: $(san "$cmd")" ;;
esac

repo=""; rung=""; file=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo) [ "$#" -ge 2 ] || usage_error "--repo needs a directory"; repo="$2"; shift 2 ;;
    --rung) [ "$#" -ge 2 ] || usage_error "--rung needs a rung"; rung="$2"; shift 2 ;;
    --file) [ "$#" -ge 2 ] || usage_error "--file needs a path"; file="$2"; shift 2 ;;
    *) usage_error "unknown option: $(san "$1")" ;;
  esac
done

load_vocabulary

case "$cmd" in
  rungs)
    { [ -z "$repo" ] && [ -z "$rung" ] && [ -z "$file" ]; } || usage_error "rungs takes no options"
    rung_vocabulary | sed "s/$TAB/${TAB}R/"
    exit 0 ;;
  validate)
    [ -z "$rung" ] || usage_error "validate takes no --rung"
    if [ -n "$repo" ] && [ -n "$file" ]; then usage_error "--repo and --file are mutually exclusive"; fi
    if [ -z "$file" ]; then
      [ -n "$repo" ] || usage_error "validate needs --repo <dir> or --file <path>"
      file="$repo/$RECORD_REL"
    fi
    if ! why="$(record_problems "$file")"; then
      refuse "$(san "$file") $why"
    fi
    exit 0 ;;
esac

# show and set-rung both act on a repository.
[ -z "$file" ] || usage_error "$cmd takes --repo, not --file"
[ -n "$repo" ] || usage_error "$cmd needs --repo <dir>"
[ -d "$repo" ] || refuse "$(san "$repo") is not a directory"
record="$repo/$RECORD_REL"

# A record that exists must be valid before anything reads a rung out of it:
# an unreadable record is fixed, never overwritten, because the rung it holds is
# what decides whether a new choice lowers it.
existing=0
if [ -e "$record" ] || [ -L "$record" ]; then
  existing=1
  if ! why="$(record_problems "$record")"; then
    refuse "$(san "$record") $why — fix or remove it; it is never overwritten"
  fi
fi

if [ "$cmd" = show ]; then
  [ -z "$rung" ] || usage_error "show takes no --rung"
  if [ "$existing" -eq 0 ]; then
    jq -n -c --arg file "$record" '{status: "undecided", file: $file, present: false}'
  else
    jq -c --arg file "$record" '
      if has("governance") then
        {status: "recorded", file: $file, present: true, rung: .governance.rung,
         chosen_by: .governance.chosen_by, chosen_at: .governance.chosen_at,
         harness_release: .harness_release}
      else
        {status: "undecided", file: $file, present: true, harness_release: .harness_release}
      end' "$record"
  fi
  exit 0
fi

# ---- set-rung -------------------------------------------------------------
[ -n "$rung" ] || usage_error "set-rung needs --rung <$(rung_list_text | sed 's/, /|/g')>"
if ! want_level="$(rung_level "$rung")"; then
  refuse "'$(san "$rung")' is not a rung — choose one of: $(rung_list_text)"
fi

recorded=""; recorded_by=""; recorded_at=""; floor_level=0; floor_why=""
if [ "$existing" -eq 1 ] && jq -e 'has("governance")' "$record" >/dev/null 2>&1; then
  recorded="$(jq -r '.governance.rung' "$record")"
  recorded_by="$(jq -r '.governance.chosen_by' "$record")"
  recorded_at="$(jq -r '.governance.chosen_at' "$record")"
  floor_level="$(rung_level "$recorded")"
  floor_why="the recorded rung '$recorded' (chosen by $(san "$recorded_by") at $recorded_at)"
fi

# The repository's gate.json is a floor too: a repository onboarded before this
# record existed already says how governed it is, and an onboarding answer must
# not lower that silently either.
#   * a gate.json with protected paths is a GATED repository, so it is not R0:
#     `ungated` is a lowering there (it means emptying the protected list);
#   * an explicit `governance` key raises the floor to the profile it declares.
#     The resolver's most-governed default for a gated file that OMITS the key
#     is a warning, not a choice anybody made, and onboarding is exactly where
#     that missing declaration gets made — so it sets no floor above R1.
if [ -e "$repo/.claude/gate.json" ] || [ -L "$repo/.claude/gate.json" ]; then
  if ! posture="$(bash "$RESOLVER" --repo "$repo" 2>/dev/null)"; then
    refuse "$(san "$repo/.claude/gate.json") cannot be resolved — fix the declaration before choosing a rung (bash $(san "$RESOLVER") --repo $(san "$repo") names the problem)"
  fi
  if [ "$(printf '%s' "$posture" | jq -r '.gated // false')" = "true" ] && [ "$floor_level" -lt 1 ]; then
    floor_level=1
    floor_why="the protected paths .claude/gate.json declares (a gated repository is not R0)"
  fi
  if [ "$(printf '%s' "$posture" | jq -r '.profile_source // empty')" = "declared" ]; then
    declared="$(printf '%s' "$posture" | jq -r '.profile // empty')"
    if declared_level="$(rung_level "$declared")" && [ "$declared_level" -gt "$floor_level" ]; then
      floor_level="$declared_level"
      floor_why="the rung '$declared' that .claude/gate.json declares"
    fi
  fi
fi

if [ "$rung" = "$recorded" ]; then
  printf "onboarding: rung '%s' is already recorded (chosen by %s at %s) — unchanged\n" \
    "$rung" "$(san "$recorded_by")" "$recorded_at"
  exit 0
fi

if [ "$want_level" -lt "$floor_level" ]; then
  say "refused: '$rung' (R$want_level) is lower than $floor_why (R$floor_level)."
  say "Lowering a rung is not reached through onboarding: it is a tracked work item that edits the self-protected .claude/gate.json under review — see docs/governance-profile.md § Demotion and promotion. The declared posture and this record stay unchanged until it lands."
  exit 3
fi

chosen_by="$(_git_clean -C "$repo" config user.name 2>/dev/null || true)"
chosen_by="$(printf '%s' "$chosen_by" | tr -d '\000-\037\177' | cut -c1-128)"
if [ -z "$chosen_by" ]; then
  refuse "$(san "$repo") has no git user.name — the record must name who chose the rung; set it (git config user.name) and choose again"
fi
chosen_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
release="$(harness_release)"
legacy='[]'
if [ "$existing" -eq 1 ]; then legacy="$(jq -c '.legacy' "$record")"; fi

mkdir -p "$repo/.claude" || refuse "cannot create $(san "$repo/.claude")"
tmp="$(mktemp "${TMPDIR:-/tmp}/onboard-record.XXXXXX")" || refuse "mktemp failed — nothing was recorded"
trap 'rm -f "$tmp"' EXIT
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
mv -f "$tmp" "$record" || refuse "cannot write $(san "$record") — nothing was recorded"
trap - EXIT

if [ -n "$recorded" ]; then
  printf "onboarding: rung '%s' recorded (was '%s'), chosen by %s at %s, in %s\n" \
    "$rung" "$recorded" "$chosen_by" "$chosen_at" "$record"
else
  printf "onboarding: rung '%s' recorded, chosen by %s at %s, in %s\n" \
    "$rung" "$chosen_by" "$chosen_at" "$record"
fi
