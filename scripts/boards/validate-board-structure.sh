#!/usr/bin/env bash
# validate-board-structure.sh — validate a board-structure mapping (a process
# profile) against the platform-neutral declaration in
# scripts/boards/board-structure.schema.json.
#
# REQ-510: a mapping that omits a required element, or names an unknown one, is
# rejected before it is used, and the verdict identifies the element at fault.
#
# The checks are DRIVEN BY THE SCHEMA FILE — required keys, permitted keys and
# value constraints are read out of it with jq rather than restated here, so the
# schema stays the single declaration and this script stays its executor. A
# second hand-written copy of the rules would be free to agree with itself while
# both drifted from the workflow.
#
# When a real JSON Schema engine is importable (python3 + jsonschema) the
# profile is ALSO validated against the full schema; that pass is a bonus, not a
# dependency — the jq pass alone is sufficient and runs everywhere.
#
# Usage: validate-board-structure.sh <profile.json> [<profile.json> ...]
#        validate-board-structure.sh --schema <path> <profile.json>
# Exit: 0 all profiles valid · 1 at least one invalid · 2 usage/environment error
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Every jq here runs without the user's ~/.jq (AB#1054): see home/hooks/jq-neutral.sh.
# shellcheck source=/dev/null
[ ! -f "$(dirname -- "${BASH_SOURCE[0]}")/../../home/hooks/jq-neutral.sh" ] \
  || . "$(dirname -- "${BASH_SOURCE[0]}")/../../home/hooks/jq-neutral.sh"
SCHEMA="${BOARD_STRUCTURE_SCHEMA:-${SCRIPT_DIR}/board-structure.schema.json}"

usage() {
  echo "usage: validate-board-structure.sh [--schema <path>] <profile.json> [...]" >&2
  exit 2
}

profiles=()
while [ $# -gt 0 ]; do
  case "$1" in
    --schema) SCHEMA="${2:-}"; shift 2 ;;
    -h|--help) usage ;;
    -*) echo "unknown option: $1" >&2; usage ;;
    *) profiles+=("$1"); shift ;;
  esac
done
[ "${#profiles[@]}" -gt 0 ] || usage

if ! { type -P jq >/dev/null 2>&1 && jq -n true >/dev/null 2>&1; }; then
  echo "ERROR: jq is required to validate board structure" >&2
  exit 2
fi
if [ ! -f "$SCHEMA" ]; then
  echo "ERROR: board-structure schema not found: $SCHEMA" >&2
  exit 2
fi
if ! jq empty "$SCHEMA" >/dev/null 2>&1; then
  echo "ERROR: board-structure schema is not valid JSON: $SCHEMA" >&2
  exit 2
fi

# The object-valued sections of the declaration, read from the schema so adding
# one there needs no edit here.
sections="$(jq -r '.properties | to_entries[]
  | select(.value.type == "object") | select(.value.required != null) | .key' "$SCHEMA")"
if [ -z "$sections" ]; then
  echo "ERROR: $SCHEMA declares no required sections — it would validate anything" >&2
  exit 2
fi

# A name from the profile is shown as JSON with DEL, the C1 controls, the line
# separators and the bidirectional controls escaped too (tojson escapes only the
# C0 ones), so no verdict carries them to the terminal. The same rule as
# load-process.sh.
# shellcheck disable=SC2016  # jq source, not shell
JQ_SHOWN='
  def hex4: [(. / 4096 | floor) % 16, (. / 256 | floor) % 16, (. / 16 | floor) % 16, . % 16]
            | map("0123456789abcdef"[.:(. + 1)]) | add;
  def shown: tojson | explode
    | map(if (. >= 127 and . <= 159) or . == 1564 or . == 8206 or . == 8207
             or (. >= 8232 and . <= 8238) or (. >= 8294 and . <= 8297)
          then "\\u" + hex4 else [.] | implode end) | add;'
# shown <name> — the name as above, without the JSON quotes.
shown() { jq -rn --arg n "$1" "$JQ_SHOWN"' $n | shown | .[1:-1]'; }

fail=0

for profile in "${profiles[@]}"; do
  perr=0
  if [ ! -f "$profile" ]; then
    echo "FAIL: $profile not found"
    fail=1
    continue
  fi
  if ! jq empty "$profile" >/dev/null 2>&1; then
    echo "FAIL: $profile is not valid JSON"
    fail=1
    continue
  fi

  # 1. Required top-level keys.
  while IFS= read -r key; do
    [ -n "$key" ] || continue
    if ! jq -e --arg k "$key" 'has($k)' "$profile" >/dev/null 2>&1; then
      echo "FAIL: $profile is missing the required element '$key'"
      perr=1
    fi
  done < <(jq -r '.required[]?' "$SCHEMA")

  # 2. Unknown top-level keys (the declaration is closed: additionalProperties false).
  if [ "$(jq -r '.additionalProperties' "$SCHEMA")" = "false" ]; then
    while IFS= read -r key; do
      [ -n "$key" ] || continue
      if ! jq -e --arg k "$key" '.properties | has($k)' "$SCHEMA" >/dev/null 2>&1; then
        echo "FAIL: $profile names '$(shown "$key")', which the board-structure declaration does not define"
        perr=1
      fi
    done < <(jq -r 'keys[]' "$profile")
  fi

  # 3. Per-section required roles, unknown roles, and non-empty string values.
  while IFS= read -r section; do
    [ -n "$section" ] || continue
    jq -e --arg s "$section" 'has($s)' "$profile" >/dev/null 2>&1 || continue

    while IFS= read -r role; do
      [ -n "$role" ] || continue
      if ! jq -e --arg s "$section" --arg r "$role" '.[$s] | has($r)' "$profile" >/dev/null 2>&1; then
        echo "FAIL: $profile is missing the required $section role '$role'"
        perr=1
      elif ! jq -e --arg s "$section" --arg r "$role" \
             '.[$s][$r] | type == "string" and length > 0' "$profile" >/dev/null 2>&1; then
        echo "FAIL: $profile maps $section.$role to something other than a non-empty platform name"
        perr=1
      fi
    done < <(jq -r --arg s "$section" '.properties[$s].required[]?' "$SCHEMA")

    if [ "$(jq -r --arg s "$section" '.properties[$s].additionalProperties' "$SCHEMA")" = "false" ]; then
      while IFS= read -r role; do
        [ -n "$role" ] || continue
        if ! jq -e --arg s "$section" --arg r "$role" \
             '.properties[$s].properties | has($r)' "$SCHEMA" >/dev/null 2>&1; then
          echo "FAIL: $profile names the unknown $section role '$(shown "$role")'"
          perr=1
        fi
      done < <(jq -r --arg s "$section" '.[$s] | keys[]?' "$profile")
    fi
  done <<<"$sections"

  # 3b. The roles the declaration types as a list of names, and the states its
  #     x-storyKind annotations make exclude each other (AB#860): a state a list
  #     names may not carry another kind through another role. The JSON Schema
  #     engine of check 6 cannot express the second rule.
  while IFS= read -r fault; do
    [ -n "$fault" ] || continue
    echo "FAIL: $profile $fault"
    perr=1
  done < <(jq -r --slurpfile schema "$SCHEMA" "$JQ_SHOWN"'
    (.states | objects) as $s
    | ($schema[0].properties.states.properties // {} | to_entries) as $roles
    | [$roles[] | select(.value["$ref"] == "#/$defs/platformNameList") | .key | select(. as $k | $s | has($k))] as $lists
    | [$lists[] | select($s[.] | type != "array" or any(.[]; type != "string" or (test("\\S") | not)))] as $bad
    | if $bad != [] then $bad[] | "maps states.\(.) to something other than a list of non-blank platform names"
      else
        [ $roles[] | select(.value["x-storyKind"]) | . as $r | $s[$r.key] | (arrays | .[]), strings
          | {name: ., role: $r.key, kind: $r.value["x-storyKind"]} ]
        | group_by(.name)[]
        | select((map(.kind) | unique | length) > 1 and any(.[]; .role | IN($lists[])))
        | "names the Story state \(.[0].name | shown) as more than one kind: "
          + (map("states.\(.role) (\(.kind))") | unique | join(", "))
      end' "$profile" || echo "has Story state lists that could not be read")

  # 4. readyTag — the readiness marker is a scalar, not a section.
  if jq -e 'has("readyTag")' "$profile" >/dev/null 2>&1 &&
     ! jq -e '.readyTag | type == "string" and length > 0' "$profile" >/dev/null 2>&1; then
    echo "FAIL: $profile has an empty or non-string readyTag (the readiness marker)"
    perr=1
  fi

  # 5. A collapse must be declared, and a declaration must match the mapping.
  #    This is the check that keeps "one platform field hosts several roles"
  #    a stated compromise instead of an apparent copy-paste error.
  actual="$(jq -c '[.fields // {} | to_entries[] | {target: .value, role: .key}]
    | group_by(.target) | map(select(length > 1))
    | map({key: .[0].target, value: (map(.role) | sort)}) | from_entries' "$profile")"
  declared="$(jq -c '(.fieldCollapse // {}) | with_entries(.value |= sort)' "$profile")"

  while IFS= read -r target; do
    [ -n "$target" ] || continue
    if ! printf '%s' "$declared" | jq -e --arg t "$target" 'has($t)' >/dev/null 2>&1; then
      echo "FAIL: $profile maps several field roles onto '$(shown "$target")' without declaring the collapse"
      echo "      roles: $(printf '%s' "$actual" | jq -r --arg t "$target" "$JQ_SHOWN"' .[$t] | join(", ") | shown | .[1:-1]')"
      echo "      add them to fieldCollapse so the compromise is stated, not inferred"
      perr=1
    elif [ "$(printf '%s' "$declared" | jq -c --arg t "$target" '.[$t]')" \
         != "$(printf '%s' "$actual" | jq -c --arg t "$target" '.[$t]')" ]; then
      echo "FAIL: $profile declares fieldCollapse['$(shown "$target")'] as"
      echo "        $(printf '%s' "$declared" | jq -r --arg t "$target" "$JQ_SHOWN"' .[$t] | shown')"
      echo "      but the mapping actually collapses"
      echo "        $(printf '%s' "$actual" | jq -r --arg t "$target" "$JQ_SHOWN"' .[$t] | shown')"
      perr=1
    fi
  done < <(printf '%s' "$actual" | jq -r 'keys[]?')

  while IFS= read -r target; do
    [ -n "$target" ] || continue
    if ! printf '%s' "$actual" | jq -e --arg t "$target" 'has($t)' >/dev/null 2>&1; then
      echo "FAIL: $profile declares a collapse onto '$(shown "$target")' that its field mapping does not make"
      perr=1
    fi
  done < <(printf '%s' "$declared" | jq -r 'keys[]?')

  # 6. Full JSON Schema pass, when an engine is available.
  if python3 -c 'import jsonschema' >/dev/null 2>&1; then
    if ! strict_out="$(python3 - "$SCHEMA" "$profile" <<'PY'
import json, sys
import jsonschema
schema = json.load(open(sys.argv[1]))
instance = json.load(open(sys.argv[2]))
validator = jsonschema.Draft202012Validator(schema)
errors = sorted(validator.iter_errors(instance), key=lambda e: list(e.absolute_path))
for e in errors:
    # repr() escapes every control and format character, as it does in e.message.
    where = "/".join(repr(str(p))[1:-1] for p in e.absolute_path) or "(root)"
    print(f"{where}: {e.message}")
sys.exit(1 if errors else 0)
PY
      )"; then
      printf '%s\n' "$strict_out" | sed "s|^|FAIL: $profile |"
      perr=1
    fi
  fi

  if [ "$perr" -eq 0 ]; then
    echo "ok:   $profile validates against $(basename "$SCHEMA")"
  else
    fail=1
  fi
done

exit "$fail"
