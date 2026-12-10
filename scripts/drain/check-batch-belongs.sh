#!/usr/bin/env bash
#
# check-batch-belongs.sh — preflight: does every ready item actually belong to
# THIS repo's component/area, before anything is planned or claimed?
#
# query_ready keyed on a readiness TAG alone once returned another team's
# stories (AB#597: a shared `agent-ready` tag with no component scope pulled in
# bank-recordings-frontend work). AB#597 scoped the query itself; this is the
# belt that does not depend on the query getting it right. The drain runs it in
# preflight (SKILL.md § 0) over the item DOCUMENTS query_ready selected, and a
# single off-component item stops the batch before the batch gate — a drain
# planning against the wrong backlog is a systemic error, not a per-item skip.
#
# It FAILS CLOSED on an ABSENT or EMPTY field, not only on a mismatch: AB#597's
# tolerant filter can leave the component field unset, and "unset" must read as
# "does not demonstrably belong here", never as "belongs". An item that cannot
# prove it belongs is treated exactly like one that proves it does not.
#
# ---------------------------------------------------------------------------
# I/O
# ---------------------------------------------------------------------------
#   check-batch-belongs.sh --items FILE --field JQPATH --value EXPECTED
#                          [--id-field JQPATH] [--quiet]
#
#   --items FILE  a JSON array of item documents, or an object with `.items`
#                 (the port returns the platform's own shape — pass it through).
#                 `-` reads stdin.
#   --field       a jq path evaluated per item for the component/area value,
#                 e.g. '.fields["Custom.targetComponentID"]' or
#                 '.fields["System.AreaPath"]'. Board-specific, so it is passed
#                 in rather than assumed here.
#   --value       the value every item must carry (exact string match).
#   --id-field    jq path to the item id for reporting (default '.id // .number').
#
# stdout: the finding, as JSON. stderr: the operator-facing summary.
#
# Exit codes:
#   0   every item belongs (field present and equal to --value)
#   3   at least one item does NOT belong (mismatch, absent or empty) — named
#       on stderr and in `.foreign`
#   64  usage error
#   65  cannot compare (fail closed): jq missing, items not readable JSON

if [ -z "${BASH_VERSION:-}" ]; then
  echo "check-batch-belongs.sh requires bash (run with bash or from a bash shell)" >&2
  exit 64  # EX_USAGE
fi

set -euo pipefail
# Every jq here runs without the user's ~/.jq (AB#1054): see home/hooks/jq-neutral.sh.
# shellcheck source=/dev/null
[ ! -f "$(dirname -- "${BASH_SOURCE[0]}")/../../home/hooks/jq-neutral.sh" ] \
  || . "$(dirname -- "${BASH_SOURCE[0]}")/../../home/hooks/jq-neutral.sh"

_bel_quiet=0
_bel_announce() {
  [ "$_bel_quiet" -eq 1 ] && return 0
  echo "  drain[belongs]: $*" >&2
  return 0
}
_bel_usage() {
  echo "usage: check-batch-belongs.sh --items FILE --field JQPATH --value EXPECTED [--id-field JQPATH] [--quiet]" >&2
  exit 64
}
_bel_stop() {
  echo "  drain[belongs]: CANNOT COMPARE — $1" >&2
  echo "  drain[belongs]: this is NOT 'the batch belongs here' — the batch stops" >&2
  exit 65
}

_bel_items=""
_bel_field=""
_bel_value=""
_bel_id_field='.id // .number'

while [ "$#" -gt 0 ]; do
  case "$1" in
    --items) [ "$#" -ge 2 ] || _bel_usage; _bel_items="$2"; shift 2 ;;
    --field) [ "$#" -ge 2 ] || _bel_usage; _bel_field="$2"; shift 2 ;;
    --value) [ "$#" -ge 2 ] || _bel_usage; _bel_value="$2"; shift 2 ;;
    --id-field) [ "$#" -ge 2 ] || _bel_usage; _bel_id_field="$2"; shift 2 ;;
    --quiet) _bel_quiet=1; shift ;;
    -h|--help) _bel_usage ;;
    *) echo "check-batch-belongs.sh: unknown argument '$1'" >&2; _bel_usage ;;
  esac
done

[ -n "$_bel_items" ] || _bel_usage
[ -n "$_bel_field" ] || _bel_usage
[ -n "$_bel_value" ] || _bel_usage

{ type -P jq >/dev/null 2>&1 && jq -n true >/dev/null 2>&1; } || _bel_stop "jq is required"

if [ "$_bel_items" = "-" ]; then
  _bel_input="$(cat)"
else
  [ -f "$_bel_items" ] || _bel_stop "items file '$_bel_items' not found"
  _bel_input="$(cat "$_bel_items")"
fi

printf '%s' "$_bel_input" | jq -e . >/dev/null 2>&1 || _bel_stop "items is not valid JSON"

# Normalise to an array of item objects.
_bel_arr="$(printf '%s' "$_bel_input" \
  | jq -c 'if type == "array" then . else (.items // []) end' 2>/dev/null)" \
  || _bel_stop "items has no readable list"
printf '%s' "$_bel_arr" | jq -e 'type == "array" and (map(type == "object") | all)' \
  >/dev/null 2>&1 || _bel_stop "items is not a list of objects"

# The field path is operator-supplied config, not item input, but a malformed
# path must fail closed rather than silently evaluate to null for every item
# (which would flag the WHOLE batch as foreign — noisy — or, worse if the logic
# were inverted, pass it). Validate the jq program compiles first.
printf 'null' | jq "$_bel_field" >/dev/null 2>&1 \
  || _bel_stop "the --field jq path '$_bel_field' is not a valid jq program"
printf 'null' | jq "$_bel_id_field" >/dev/null 2>&1 \
  || _bel_stop "the --id-field jq path '$_bel_id_field' is not a valid jq program"

# An item BELONGS iff (field) == value, as a string, with null/empty excluded.
# Everything else — mismatch, null, "" — is foreign. The comparison is done in
# jq so the field path is applied exactly once, to the exact document.
#
# TRUST NOTE: $_bel_id_field / $_bel_field are spliced into the jq PROGRAM, so
# they are operator-supplied jq code by design (static board-schema config wired
# from SKILL.md), validated against `null` above before use. Item DATA never
# enters the program — it arrives only as --arg $value and as the filtered
# document. Do not wire --field/--id-field from item/board content.
_bel_foreign="$(printf '%s' "$_bel_arr" | jq -c \
  --arg value "$_bel_value" \
  '[ .[]
     | { id: ('"$_bel_id_field"' | tostring),
         got: ('"$_bel_field"') }
     | select( (.got == null) or ((.got | tostring) == "") or ((.got | tostring) != $value) )
     | { id, got: (.got | if . == null then null else tostring end) } ]')" \
  || _bel_stop "the field comparison failed"

_bel_total="$(printf '%s' "$_bel_arr" | jq 'length')"
_bel_foreign_n="$(printf '%s' "$_bel_foreign" | jq 'length')"

jq -n --arg field "$_bel_field" --arg value "$_bel_value" \
      --argjson total "$_bel_total" \
      --argjson foreign "$_bel_foreign" \
  '{field:$field, expected:$value, total:$total,
    belongs: ($foreign | length == 0), foreign:$foreign}'

if [ "$_bel_foreign_n" -eq 0 ]; then
  _bel_announce "${_bel_total} item(s), all carry ${_bel_field} == '${_bel_value}'"
  exit 0
fi

_bel_announce "OFF-COMPONENT: ${_bel_foreign_n} of ${_bel_total} item(s) do not belong to '${_bel_value}':"
while IFS= read -r _line; do
  [ -n "$_line" ] || continue
  _bel_announce "  - $_line"
done < <(printf '%s' "$_bel_foreign" | jq -r '.[] | "\(.id): \(.field // "'"$_bel_field"'") = \(.got // "<unset>")"' 2>/dev/null \
         || printf '%s' "$_bel_foreign" | jq -r '.[] | "\(.id): got=\(.got // "<unset>")"')
_bel_announce "the batch STOPS — query_ready selected work that is not this repo's (AB#597 belt)"
exit 3
