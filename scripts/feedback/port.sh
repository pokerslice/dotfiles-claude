#!/usr/bin/env bash
# port.sh — the harness feedback port: the one route by which a report about the
# harness leaves a consuming project.
#
#   bash scripts/feedback/port.sh preview --class bug --skill drain --phase publish \
#        --text-file notes.txt --out report.json        # build + show; sends nothing
#   bash scripts/feedback/port.sh submit --payload report.json --approve <token>
#
# This file defines WHAT CROSSES THE TRUST BOUNDARY OUTWARD, so its rules are
# mechanical rather than conventional:
#
#   - The approval names bytes AND destination. `preview` resolves where the
#     report would go and prints it, with an approval token that is
#     sha256(destination LF payload). `submit` recomputes the token for the
#     destination it will actually use and refuses unless they match. It also
#     refuses a payload that is not canonical, not schema-valid, not already
#     sanitized, or whose flags are not the ones its own text produces.
#   - What the port does NOT enforce: that a human saw the report. The port
#     sends only the exact bytes, to the exact destination, that the token
#     names. Showing the reporter the destination, title and body and obtaining
#     their approval is the calling skill's job (AB#655) — instructed, not
#     enforced. REQ-652 scenario 3 is fully met only with AB#655.
#   - The destination is the harness's. feedback.env selects a transport and
#     nothing else; each remote transport's destination is a constant in its
#     adapter. `--transport` may only downgrade to a local transport.
#   - A report is data. The free text is sanitized by code point, credential-
#     shaped spans are redacted, the text is length-capped and checked against
#     named instruction-like patterns; a match is FLAGGED in the report and never
#     acted on. No value is ever evaluated; every jq program is fixed.
#   - The origin is opt-in. With no --origin the report carries none.
#   - No report is lost. A remote transport that cannot send falls back to the
#     bundle transport, the one change of destination allowed after approval
#     (it sends nothing), and the reporter is told where the report is and how
#     to file it later.
#   - A dry run never reports success: it says what it would send, says it did
#     not send it, and exits 1.
#
# Outcome vocabulary (mirrors the board port, docs/board-port.md):
#   0 PERFORMED · 1 DECLINED (not delivered, for a declared reason: dry run, or
#   preserved locally after a fallback) · 2 UNSUPPORTED · 3 FAILED (incl. a
#   refused approval) · 64 USAGE · 65 configuration refused (fail closed)
#
# See docs/feedback-port.md for the full, versioned contract.

# Every jq program in this file runs through _fb_jq (lib.sh), which shellcheck
# does not recognise as jq: a $name inside one of those single-quoted programs
# is a jq variable, never a shell expansion that was meant to happen.
# shellcheck disable=SC2016

if [ -z "${BASH_VERSION:-}" ]; then
  echo "port.sh requires bash (run with bash or from a bash shell)" >&2
  exit 64
fi

set -euo pipefail

FEEDBACK_PORT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=/dev/null
source "${FEEDBACK_PORT_DIR}/lib.sh"
# shellcheck source=/dev/null
source "${FEEDBACK_PORT_DIR}/load-config.sh"

# The contract version this dispatcher implements; must equal the
# "Contract version:" line of docs/feedback-port.md (the conformance suite
# checks it).
FEEDBACK_CONTRACT_VERSION="1.0.0"

# The operations the contract declares. The conformance suite asserts this list
# equals the operations table in docs/feedback-port.md.
_FEEDBACK_PUBLIC_FNS="preview submit validate_payload validate_config transports"

_fb_need_value() {
  if [ "$2" -lt 2 ]; then
    echo "ERROR: $1 requires a value" >&2
    return 64
  fi
}

# _fb_verify_payload <payload-text> — every check a report must pass before it
# may be rendered or sent, other than the approval binding. 0 valid; 1 invalid
# with the reasons on stderr.
_fb_verify_payload() {
  local payload="$1" docs errors text derived_matched stored_matched stored_secret derived_secret="false"
  docs="$(printf '%s\n' "$payload" | _fb_jq -s 'length' 2>/dev/null || true)"
  if [ "$docs" != "1" ]; then
    echo "ERROR: the report is not exactly one JSON document." >&2
    return 1
  fi
  errors="$(printf '%s\n' "$payload" | _fb_jq -r -f "${FEEDBACK_PORT_DIR}/report-schema.jq" | _fb_jq -r '.[]' 2>/dev/null)" || {
    echo "ERROR: the report could not be checked against the schema." >&2
    return 1
  }
  if [ -n "$errors" ]; then
    echo "ERROR: the report does not conform to ${FEEDBACK_SCHEMA_ID}:" >&2
    while IFS= read -r e; do echo "  - $(_fb_flatten "$e")" >&2; done <<<"$errors"
    return 1
  fi
  text="$(printf '%s\n' "$payload" | _fb_jq -j '.text')"
  if [ "$(_fb_sanitize_text "$text")" != "$text" ]; then
    echo "ERROR: the report text is not in sanitized form; build reports with 'port.sh preview'." >&2
    return 1
  fi
  # The flags must be the ones the text actually produces: a hand-made report
  # cannot carry instruction-like text past the flag by setting it false.
  derived_matched="$(_fb_instruction_matches "$text" | _fb_jq -R . | _fb_jq -cs .)"
  stored_matched="$(printf '%s\n' "$payload" | _fb_jq -c '.flags.matched')"
  if [ "$derived_matched" != "$stored_matched" ]; then
    echo "ERROR: the report's flags do not match its text (text matches ${derived_matched}, report says ${stored_matched})." >&2
    return 1
  fi
  _fb_secret_like "$text" && derived_secret="true"
  stored_secret="$(printf '%s\n' "$payload" | _fb_jq -r '.flags.secret_like')"
  if [ "$derived_secret" != "$stored_secret" ]; then
    echo "ERROR: the report's secret_like flag does not match its text." >&2
    return 1
  fi
  return 0
}

# _fb_approval_token <destination> <canonical-payload> — what an approval names:
#   sha256( destination LF canonical-payload LF )
# i.e. the destination line followed by the exact bytes of the payload file.
_fb_approval_token() {
  printf '%s\n%s\n' "$1" "$2" | _fb_sha256
}

# _fb_route [<transport-arg>] — resolve where a report goes, identically for
# preview and submit. Sets:
#   FB_REQUESTED   the transport asked for (feedback.env, the bundle default, or
#                  a --transport downgrade)
#   FB_TRANSPORT   the transport that will be used
#   FB_DELIVERY    its @delivery (local | remote)
#   FB_DEST        the destination an approval is bound to: "<transport> <id>"
#   FB_ROUTE_NOTE  why FB_TRANSPORT differs from FB_REQUESTED, or empty
# Returns 0; 64 for a --transport that is unknown or would upgrade; 65 for a
# refused feedback.env; 2 for an adapter missing its destination hook; 3 when
# no destination can be resolved at all.
_fb_route() {
  local arg="${1:-}" rc=0 id d
  local dest_re='^[A-Za-z0-9][A-Za-z0-9._/:-]{0,199}$'
  feedback_load_config || rc=$?
  [ "$rc" -eq 0 ] || return 65
  if [ -z "${FEEDBACK_CONFIG_FILE:-}" ]; then
    _fb_announce "no feedback.env found; using the bundle transport (a local file, nothing is sent)"
  fi
  FB_REQUESTED="$FEEDBACK_TRANSPORT"
  if [ -n "$arg" ] && [ "$arg" != "$FB_REQUESTED" ]; then
    if ! _fb_transport_known "$arg"; then
      echo "ERROR: no feedback transport named '$(_fb_flatten "$arg")'." >&2
      echo "       Available transports: $(feedback_adapter_names | tr '\n' ' ')" >&2
      return 64
    fi
    d="$(feedback_adapter_declaration "$arg" delivery)" || return 3
    if [ "$d" != "local" ]; then
      echo "ERROR: --transport may only downgrade to a local transport. '${arg}' sends reports" >&2
      echo "       out; feedback.env selects '$(_fb_flatten "$FB_REQUESTED")'. Where a report may go is decided by" >&2
      echo "       feedback.env and the harness, never by an argument." >&2
      return 64
    fi
    FB_REQUESTED="$arg"
  fi
  FB_TRANSPORT="$FB_REQUESTED"
  FB_ROUTE_NOTE=""
  FB_DELIVERY="$(feedback_adapter_declaration "$FB_TRANSPORT" delivery)" || return 3
  id="$(_fb_adapter_call "$FB_TRANSPORT" _feedback_adapter_destination)" || rc=$?
  [ "$rc" -eq 2 ] && return 2
  if [ "$rc" -ne 0 ] || [ -z "$id" ]; then
    if [ "$FB_DELIVERY" != "remote" ]; then
      echo "ERROR: the local transport '${FB_TRANSPORT}' names no destination: $(_fb_flatten "$id")" >&2
      return 3
    fi
    FB_ROUTE_NOTE="'${FB_TRANSPORT}' is unavailable: $(_fb_flatten "$id")"
    FB_TRANSPORT="bundle"
    FB_DELIVERY="$(feedback_adapter_declaration bundle delivery)" || return 3
    rc=0
    id="$(_fb_adapter_call bundle _feedback_adapter_destination)" || rc=$?
    [ "$rc" -eq 2 ] && return 2
    if [ "$rc" -ne 0 ] || [ -z "$id" ]; then
      echo "ERROR: the bundle transport names no destination." >&2
      return 3
    fi
  fi
  if ! [[ "$id" =~ $dest_re ]]; then
    echo "ERROR: transport '${FB_TRANSPORT}' named a malformed destination: $(_fb_flatten "$id")" >&2
    return 3
  fi
  FB_DEST="${FB_TRANSPORT} ${id}"
}

# _fb_destination_text — the resolved destination, for the reporter. For
# github-issues it says plainly that the report is published, not sent
# privately: anyone can read the issue, it carries the reporter's own gh login,
# and the reporter can close or edit it but not delete it, with its edit history
# public (consent.sh _hf_explain says the same).
_fb_destination_text() {
  if [ "$FB_DELIVERY" = "remote" ] && [ "$FB_TRANSPORT" = "github-issues" ]; then
    printf "%s (PUBLISHED as a public GitHub issue that anyone can read, under your own gh login; you can close or edit it but not delete it, and its edit history stays public)" "$FB_DEST"
  elif [ "$FB_DELIVERY" = "remote" ]; then
    printf '%s (sent over the network, as your own identity)' "$FB_DEST"
  else
    printf '%s (saved as a file on this machine; nothing is sent)' "$FB_DEST"
  fi
}

# _fb_public_intake — "<transport> <id>" of the first remote transport that has
# a destination, or nothing (exit 1) when the harness has no public intake.
_fb_public_intake() {
  local n d id
  for n in $(feedback_adapter_names 2>/dev/null); do
    d="$(feedback_adapter_declaration "$n" delivery 2>/dev/null)" || continue
    [ "$d" = "remote" ] || continue
    id="$(_fb_adapter_call "$n" _feedback_adapter_destination 2>/dev/null)" || continue
    if [ -n "$id" ]; then
      printf '%s %s\n' "$n" "$id"
      return 0
    fi
  done
  return 1
}

# _fb_result — the machine-readable outcome of submit, on stdout.
_fb_result() {
  _fb_jq -cn --arg outcome "$1" --arg transport "$2" --arg requested "$3" \
    --argjson substituted "$4" --argjson delivered "$5" --arg location "$6" --arg sha "$7" \
    '{outcome: $outcome, transport: $transport, requested: $requested,
      substituted: $substituted, delivered: $delivered,
      location: (if $location == "" then null else $location end),
      payload_sha256: $sha}'
}

# _fb_delivery_instructions <bundle-path> — what the reporter does with a
# bundle. Fixed text: it names no address the harness does not actually have.
_fb_delivery_instructions() {
  local intake port
  port="${FEEDBACK_PORT_DIR}/port.sh"
  _fb_announce "The report was NOT sent. It is saved, complete, at:"
  _fb_announce "  $1"
  _fb_announce "Keep this file."
  # consent.sh _hf_relay matches these lines (the intake line, the "no channel"
  # line and both "file it by previewing it again" lines); change them together.
  if intake="$(_fb_public_intake)"; then
    _fb_announce "It can be filed on the harness's public intake (${intake}), as a public issue anyone can read."
    _fb_announce "When the intake is reachable, file it by previewing it again and approving what that shows:"
  else
    _fb_announce "There is no public intake channel for harness feedback yet, so it cannot be filed anywhere today."
    _fb_announce "Once a channel exists, file it by previewing it again and approving what that shows:"
  fi
  _fb_announce "  bash $(printf '%q' "$port") preview --from-bundle $(printf '%q' "$1") --out $(printf '%q' "${1%.md}.json")"
  _fb_announce "  bash $(printf '%q' "$port") submit --payload $(printf '%q' "${1%.md}.json") --approve <the approval that preview prints>"
}

# _fb_bundle_field <json> <path-array> — one string field of a bundle's report,
# or nothing when it is absent, not a string, or holds a control character
# (which the shell would otherwise silently trim from its end). Never the text.
_fb_bundle_field() {
  printf '%s\n' "$1" | _fb_jq -r --argjson p "$2" \
    'getpath($p) | strings | select(explode | all(. >= 32 and . != 127))'
}

# _fb_read_bundle <file> — the report a bundle carries, for preview
# --from-bundle. Sets class, skill, phase, text, origin_json and
# bundle_truncated in the CALLER's scope (preview's locals). Nothing in a bundle
# is trusted: every field is validated again by preview exactly as if it had
# been given as an argument, the text is sanitized, redacted and flagged again,
# and the bundle's own flags count for nothing, except that a report already
# cut to the cap stays marked truncated (its lost text is not coming back).
_fb_read_bundle() {
  local f="$1" size start json mode value hex_re='^[0-9a-f]{64}$'
  local url_re='^[a-z0-9]([a-z0-9.-]*[a-z0-9])?(/[A-Za-z0-9._~-]+)+$'
  if [ ! -f "$f" ]; then
    echo "ERROR: --from-bundle not found: $(_fb_flatten "$f")" >&2; return 64
  fi
  size="$(wc -c <"$f" | tr -d ' ')"
  if [ "${size:-0}" -gt 262144 ] || [ "$(head -n 1 "$f")" != "<!-- harness-feedback-bundle/1 -->" ]; then
    echo "ERROR: $(_fb_flatten "$f") is not a harness feedback bundle." >&2; return 64
  fi
  # The LAST machine-readable heading: the report text, which comes first, may
  # quote one, but cannot follow the real one.
  start="$(awk '/^### Machine-readable report$/ { n = NR } END { print n + 0 }' "$f")"
  json="$(awk -v s="$start" 'NR > s && !b && /^```json$/ { b = 1; next } b && /^```$/ { exit } b { print }' "$f")"
  if [ "$start" -eq 0 ] || [ "$(printf '%s\n' "$json" | _fb_jq -s 'length == 1 and (.[0] | type == "object")' 2>/dev/null)" != "true" ]; then
    echo "ERROR: $(_fb_flatten "$f") carries no readable report." >&2; return 64
  fi
  class="$(_fb_bundle_field "$json" '["class"]')"
  skill="$(_fb_bundle_field "$json" '["context","skill"]')"
  phase="$(_fb_bundle_field "$json" '["context","phase"]')"
  text="$(printf '%s\n' "$json" | _fb_jq -j '.text | strings')"
  bundle_truncated="$(printf '%s\n' "$json" | _fb_jq -r '.flags.truncated? | booleans')"
  # The origin is null, or exactly {mode, value}; anything else is refused, not
  # read as "no origin".
  mode="$(printf '%s\n' "$json" | _fb_jq -r '
    if .origin == null then "none"
    elif (.origin | type) == "object" and (.origin | keys) == ["mode", "value"]
         and (.origin.mode == "fingerprint" or .origin.mode == "url")
    then .origin.mode
    else "malformed" end')"
  value="$(_fb_bundle_field "$json" '["origin","value"]')"
  case "$mode" in
    none) origin_json="null" ;;
    fingerprint)
      [[ "$value" =~ $hex_re ]] || { echo "ERROR: the bundle's origin fingerprint is malformed." >&2; return 64; }
      origin_json="$(_fb_jq -cn --arg v "$value" '{mode: "fingerprint", value: $v}')" ;;
    url)
      if [ "${#value}" -gt "$FEEDBACK_ORIGIN_URL_MAX" ] || ! [[ "$value" =~ $url_re ]] || _fb_board_shaped_value "$value"; then
        echo "ERROR: the bundle's origin is not a normalized, non-board host/path of at most ${FEEDBACK_ORIGIN_URL_MAX} characters." >&2; return 64
      fi
      origin_json="$(_fb_jq -cn --arg v "$value" '{mode: "url", value: $v}')" ;;
    *) echo "ERROR: the bundle's origin is malformed (it must be null or exactly {mode, value})." >&2; return 64 ;;
  esac
}

# _fb_redact_until_clean — redact the CALLER's `clean` until no credential rule
# matches, sanitizing after each pass, and add the matched kinds to the
# caller's `redacted` (preview's locals). Bounded: not settling is an error.
_fb_redact_until_clean() {
  local red kinds pass=0
  while :; do
    red="$(_fb_redact_json "$clean")" || return 1
    kinds="$(printf '%s\n' "$red" | _fb_jq -c '.kinds')"
    [ "$kinds" = "[]" ] && return 0
    redacted="$(_fb_jq -cn --argjson a "$redacted" --argjson b "$kinds" '$a + $b | unique')"
    clean="$(printf '%s\n' "$red" | _fb_jq -j '.text')"
    clean="$(_fb_sanitize_text "$clean")" || return 1
    pass=$((pass + 1))
    if [ "$pass" -ge 5 ]; then
      echo "ERROR: internal: credential redaction did not settle." >&2
      return 1
    fi
  done
}

# -----------------------------------------------------------------------------
# preview — build a report, write its canonical payload, resolve its
# destination, and print what would be sent plus the approval token. Sends
# nothing.
#
# preview (--class <c> --skill <s> --phase <p> (--text <t> | --text-file <f|->)
#          [--origin none|fingerprint|url] | --from-bundle <file>)
#         [--transport <local-transport>] --out <file>
# stdout: {"approval", "destination", "transport", "requested", "payload_file",
#          "title", "body", "flags", "redacted", "non_ascii"}
# -----------------------------------------------------------------------------
preview() {
  local class="" skill="" phase="" text="" text_set=0 text_file="" origin="none" origin_set=0
  local out="" transport_arg="" from_bundle="" origin_json="null" bundle_truncated=""
  local usage="usage: preview (--class <c> --skill <s> --phase <p> (--text <t> | --text-file <f>) [--origin none|fingerprint|url] | --from-bundle <file>) [--transport <t>] --out <file>"
  while [ $# -gt 0 ]; do
    case "$1" in
      --class) _fb_need_value --class $# || return 64; class="$2"; shift 2 ;;
      --skill) _fb_need_value --skill $# || return 64; skill="$2"; shift 2 ;;
      --phase) _fb_need_value --phase $# || return 64; phase="$2"; shift 2 ;;
      --text) _fb_need_value --text $# || return 64; text="$2"; text_set=1; shift 2 ;;
      --text-file) _fb_need_value --text-file $# || return 64; text_file="$2"; shift 2 ;;
      --origin) _fb_need_value --origin $# || return 64; origin="$2"; origin_set=1; shift 2 ;;
      --from-bundle) _fb_need_value --from-bundle $# || return 64; from_bundle="$2"; shift 2 ;;
      --transport) _fb_need_value --transport $# || return 64; transport_arg="$2"; shift 2 ;;
      --out) _fb_need_value --out $# || return 64; out="$2"; shift 2 ;;
      *) echo "$usage" >&2; return 64 ;;
    esac
  done
  if [ -z "$out" ]; then echo "$usage" >&2; return 64; fi

  if [ -n "$from_bundle" ]; then
    if [ -n "${class}${skill}${phase}${text_file}" ] || [ "$text_set" -eq 1 ] || [ "$origin_set" -eq 1 ]; then
      echo "ERROR: --from-bundle takes the class, skill, phase, text and origin from the bundle; give none of them." >&2
      return 64
    fi
    _fb_read_bundle "$from_bundle" || return $?
  fi

  local ident_re='^[a-z0-9][a-z0-9_-]{0,63}$'
  if [ -z "$class" ]; then
    echo "ERROR: --class is required ($FEEDBACK_CLASSES)" >&2; return 64
  fi
  if ! _fb_word_in "$class" "$FEEDBACK_CLASSES"; then
    echo "ERROR: --class must be exactly one of: $FEEDBACK_CLASSES" >&2; return 64
  fi
  if ! [[ "$skill" =~ $ident_re ]]; then
    echo "ERROR: --skill must be a skill name matching ${ident_re}" >&2; return 64
  fi
  if ! [[ "$phase" =~ $ident_re ]]; then
    echo "ERROR: --phase must be a phase name matching ${ident_re}" >&2; return 64
  fi
  if [ -z "$from_bundle" ]; then
    if [ "$text_set" -eq 1 ] && [ -n "$text_file" ]; then
      echo "ERROR: give --text or --text-file, not both" >&2; return 64
    fi
    if [ -n "$text_file" ]; then
      if [ "$text_file" = "-" ]; then
        text="$(cat)"
      elif [ -f "$text_file" ]; then
        text="$(cat -- "$text_file")"
      else
        echo "ERROR: --text-file not found: $(_fb_flatten "$text_file")" >&2; return 64
      fi
    elif [ "$text_set" -ne 1 ]; then
      echo "$usage" >&2; return 64
    fi

    # Origin — opt-in only.
    local raw_url norm fp
    case "$origin" in
      none) ;;
      fingerprint|url)
        raw_url="$(git remote get-url origin 2>/dev/null || true)"
        if [ -z "$raw_url" ]; then
          echo "ERROR: --origin $origin was requested but this directory has no 'origin' git remote; omit --origin." >&2
          return 64
        fi
        if ! norm="$(_fb_normalize_origin_url "$raw_url")"; then
          echo "ERROR: the origin remote does not normalize to host/path; omit --origin." >&2
          return 64
        fi
        if [ "$origin" = "fingerprint" ]; then
          fp="$(_fb_origin_fingerprint "$norm")" || return 3
          origin_json="$(_fb_jq -cn --arg v "$fp" '{mode: "fingerprint", value: $v}')"
        else
          # A work-board origin is a board coordinate: a report never carries
          # one. --origin fingerprint (a salted hash) is still available.
          if _fb_board_shaped_value "$norm"; then
            echo "ERROR: refused: the origin remote is a work-board host, and a report never carries a board" >&2
            echo "       coordinate. Use --origin fingerprint, or omit --origin." >&2
            return 64
          fi
          if [ "${#norm}" -gt "$FEEDBACK_ORIGIN_URL_MAX" ]; then
            echo "ERROR: the normalized origin is longer than ${FEEDBACK_ORIGIN_URL_MAX} characters; use --origin fingerprint, or omit --origin." >&2
            return 64
          fi
          origin_json="$(_fb_jq -cn --arg v "$norm" '{mode: "url", value: $v}')"
        fi
        ;;
      *) echo "ERROR: --origin must be none, fingerprint or url" >&2; return 64 ;;
    esac
  fi

  local rc=0
  _fb_route "$transport_arg" || rc=$?
  [ "$rc" -eq 0 ] || return "$rc"

  # Sanitize; redact credential-shaped spans (to a fixed point); then cap, and
  # only then derive the flags — from exactly the text that will be sent.
  # `truncated` is decided by length, before the cut, never by comparing texts.
  local clean redacted="[]" truncated="false" raw_bytes
  # A bundle whose report was already cut stays marked cut: rebuilding it does
  # not bring the lost text back. (Only ever true -> true; never the reverse.)
  [ "$bundle_truncated" = "true" ] && truncated="true"
  raw_bytes="$(printf '%s' "$text" | wc -c | tr -d ' ')"
  if [ "${raw_bytes:-0}" -gt "$FEEDBACK_RAW_MAX" ]; then
    # Far longer than any report can be: cut the raw bytes, drop the partial
    # character the cut may leave (U+FFFD once jq has read it), and flag it.
    # (|| true: the writer takes SIGPIPE when head stops reading; pipefail.)
    text="$(printf '%s' "$text" | head -c "$FEEDBACK_RAW_MAX" || true)"
    text="$(_fb_jq_text 'explode | fb_rtrim_cps([65533]) | implode' "$text")"
    truncated="true"
  fi
  clean="$(_fb_sanitize_text "$text")" || return 3
  _fb_redact_until_clean || return 3
  if [ -z "$clean" ]; then
    echo "ERROR: the report text is empty after sanitization." >&2; return 64
  fi
  local len capped cuts=0
  len="$(_fb_jq_text 'length' "$clean")"
  # Cut, sanitize and redact until the text fits. The cut can leave a shape a
  # credential rule matches (the end of a long run now ends the text), so it is
  # redacted again, and a redaction can LENGTHEN the text (AKIA plus 16
  # characters, 20, becomes the 25-character [redacted:aws-access-key]) back
  # past the cap. Bounded: not settling is an error.
  while [ "$len" -gt "$FEEDBACK_TEXT_MAX" ]; do
    truncated="true"
    cuts=$((cuts + 1))
    if [ "$cuts" -gt 5 ]; then
      echo "ERROR: internal: the text did not settle under the ${FEEDBACK_TEXT_MAX}-character cap." >&2
      return 3
    fi
    clean="$(_fb_jq_text ".[0:${FEEDBACK_TEXT_MAX}]" "$clean")"
    clean="$(_fb_sanitize_text "$clean")" || return 3
    _fb_redact_until_clean || return 3
    len="$(_fb_jq_text 'length' "$clean")"
  done
  capped="$clean"

  local matched instruction_like="false" secret_like="false" non_ascii
  matched="$(_fb_instruction_matches "$capped" | _fb_jq -R . | _fb_jq -cs .)"
  [ "$matched" = "[]" ] || instruction_like="true"
  _fb_secret_like "$capped" && secret_like="true"
  non_ascii="$(_fb_non_ascii_count "$capped")"

  local version sha canon
  version="$(_fb_harness_version)"
  sha="$(_fb_harness_sha)"
  # The text goes in the environment, never on jq's argv (see _fb_jq_text).
  canon="$(FB_TEXT="$capped" _fb_jq -cnS \
    --arg schema "$FEEDBACK_SCHEMA_ID" --arg version "$version" --arg sha "$sha" \
    --arg class "$class" --arg skill "$skill" --arg phase "$phase" \
    --argjson origin "$origin_json" \
    --argjson matched "$matched" --argjson instruction_like "$instruction_like" \
    --argjson secret_like "$secret_like" --argjson truncated "$truncated" \
    --arg created_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{schema: $schema,
      harness: {version: $version, sha: (if $sha == "" then null else $sha end)},
      class: $class, context: {skill: $skill, phase: $phase},
      origin: $origin, text: $ENV.FB_TEXT,
      flags: {instruction_like: $instruction_like, matched: $matched,
              secret_like: $secret_like, truncated: $truncated},
      created_at: $created_at}')"

  # Self-check: preview never hands out an approval for a report submit would refuse.
  if ! _fb_verify_payload "$canon"; then
    echo "ERROR: internal: preview built a report that does not verify." >&2
    return 3
  fi

  # The partial file beside --out is created AND written in ONE open: its
  # name ends in 64 random bits, so nothing can be planted at it beforehand,
  # and it is opened under noclobber. For a name that does not exist, bash's
  # noclobber open is O_CREAT|O_EXCL, which never follows a symlink and never
  # opens an existing entry (a FIFO, a hard link), so nothing swapped in
  # between choosing the name and writing it is written through. (Creating
  # the file first and reopening it by name to write would be: the reopen
  # follows whatever is at the name by then.) umask 077: the file, and so the
  # payload at --out, is 0600. An open that fails (the name already taken)
  # removes nothing; only a file this run created is removed, and only while
  # it is still a regular file, not a symlink. It must still be one before it
  # is moved into place.
  local suffix partial wrc=0 hex16_re='^[0-9a-f]{16}$'
  suffix="$(od -An -N8 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')" || suffix=""
  if ! [[ "$suffix" =~ $hex16_re ]]; then
    echo "ERROR: cannot write the report to $(_fb_flatten "$out") (no random name for its temporary file)" >&2
    return 3
  fi
  partial="${out}.partial.${suffix}"
  # 10: the open failed (nothing created); 11: the write failed (ours).
  (umask 077 && set -C && { printf '%s\n' "$canon" >&4 || exit 11; } 4>"$partial" || exit 10) 2>/dev/null || wrc=$?
  if [ "$wrc" -eq 10 ]; then
    echo "ERROR: cannot write the report to $(_fb_flatten "$out") (cannot create $(_fb_flatten "$partial"))" >&2
    return 3
  fi
  if [ "$wrc" -ne 0 ] || [ -L "$partial" ] || [ ! -f "$partial" ] || ! mv -f -- "$partial" "$out"; then
    if [ -f "$partial" ] && [ ! -L "$partial" ]; then rm -f -- "$partial" 2>/dev/null || true; fi
    echo "ERROR: cannot write the report to $(_fb_flatten "$out")" >&2
    return 3
  fi

  local approval title body
  approval="$(_fb_approval_token "$FB_DEST" "$canon")"
  title="$(_fb_render title "$canon")"
  body="$(_fb_render body "$canon")"

  _fb_announce "destination: $(_fb_destination_text)"
  [ -z "$FB_ROUTE_NOTE" ] || _fb_announce "NOTE: ${FB_ROUTE_NOTE}; this report will be saved locally instead."
  [ "$redacted" = "[]" ] || _fb_announce "NOTE: text resembling a credential was replaced by [redacted:<kind>] ($(printf '%s' "$redacted" | _fb_jq -r 'join(", ")')). Check the text below still says what you meant."
  [ "$instruction_like" = "true" ] && _fb_announce "WARNING: the text contains instruction-like content ($(printf '%s' "$matched" | _fb_jq -r 'join(", ")')). It is flagged in the report and will be treated as data."
  [ "$non_ascii" = "0" ] || _fb_announce "NOTE: the text contains ${non_ascii} non-ASCII character(s); the machine-readable block shows each one as a \\u escape."
  [ "$truncated" = "true" ] && _fb_announce "NOTE: the text was cut to the ${FEEDBACK_TEXT_MAX}-character cap."
  _fb_announce "Nothing has been sent. The approval token is the 'approval' field of this command's output."
  _fb_announce "It names exactly this report AND this destination. The calling skill shows the reporter the"
  _fb_announce "destination, title and body, and passes the token to submit only on their approval."

  # Title and body carry the text: environment, not argv.
  FB_TITLE="$title" FB_BODY="$body" _fb_jq -cn --arg approval "$approval" --arg destination "$FB_DEST" \
    --arg transport "$FB_TRANSPORT" --arg requested "$FB_REQUESTED" \
    --arg file "$out" \
    --argjson flags "$(printf '%s\n' "$canon" | _fb_jq -c '.flags')" \
    --argjson redacted "$redacted" --argjson non_ascii "$non_ascii" \
    '{approval: $approval, destination: $destination, transport: $transport,
      requested: $requested, payload_file: $file, title: $ENV.FB_TITLE, body: $ENV.FB_BODY,
      flags: $flags, redacted: $redacted, non_ascii: $non_ascii}'
}

# -----------------------------------------------------------------------------
# submit — send an APPROVED report through a transport.
#
# submit --payload <file> --approve <token> [--transport <local-transport>] [--dry-run]
# stdout: {"outcome","transport","requested","substituted","delivered","location","payload_sha256"}
# -----------------------------------------------------------------------------
submit() {
  local payload_file="" approve="" transport_arg="" dry_run=0
  # Any non-empty value other than 0 is a dry run: a typo must never send.
  case "${FEEDBACK_DRY_RUN:-}" in
    ''|0) ;;
    *) dry_run=1 ;;
  esac
  local usage="usage: submit --payload <file> --approve <token> [--transport <local-transport>] [--dry-run]"
  while [ $# -gt 0 ]; do
    case "$1" in
      --payload) _fb_need_value --payload $# || return 64; payload_file="$2"; shift 2 ;;
      --approve) _fb_need_value --approve $# || return 64; approve="$2"; shift 2 ;;
      --transport) _fb_need_value --transport $# || return 64; transport_arg="$2"; shift 2 ;;
      --dry-run) dry_run=1; shift ;;
      *) echo "$usage" >&2; return 64 ;;
    esac
  done
  if [ -z "$payload_file" ]; then echo "$usage" >&2; return 64; fi
  if [ -z "$approve" ]; then
    echo "ERROR: submit refuses without an approval token. Run 'port.sh preview'; the calling skill shows" >&2
    echo "       the reporter what it prints and passes its 'approval' token here only on their approval." >&2
    return 64
  fi
  local hex_re='^[0-9a-f]{64}$'
  if ! [[ "$approve" =~ $hex_re ]]; then
    echo "ERROR: --approve must be the 64-hex-character token preview printed." >&2
    return 64
  fi

  local rc=0
  _fb_route "$transport_arg" || rc=$?
  [ "$rc" -eq 0 ] || return "$rc"

  if [ ! -f "$payload_file" ]; then
    echo "ERROR: --payload not found: $(_fb_flatten "$payload_file")" >&2
    return 64
  fi
  # A valid report is a few KB (the text is capped at 4000 code points); refuse
  # to read anything that cannot be one.
  local size
  size="$(wc -c <"$payload_file" | tr -d ' ')"
  if [ "${size:-0}" -gt 65536 ]; then
    echo "ERROR: refused: the payload is ${size} bytes, larger than any valid report. Nothing was sent." >&2
    return 3
  fi
  # Read ONCE; every check below and the send itself use these same bytes.
  local payload actual expected canon
  payload="$(cat -- "$payload_file")"
  actual="$(printf '%s\n' "$payload" | _fb_sha256)"
  expected="$(_fb_approval_token "$FB_DEST" "$payload")"

  # THE approval gate: the token names these exact bytes AND the destination
  # resolved above, or nothing is sent. The refusal deliberately does NOT print
  # the expected token: a message carrying the "right answer" would let a
  # caller retry with it and turn the gate into a formality.
  [ "$expected" = "$approve" ] || { echo "ERROR: refused: the approval token does not match this report and destination (${FB_DEST}). Nothing was sent. Preview the report again and obtain the reporter's approval of exactly what it shows." >&2; return 3; }  # falsify:approval-binding

  canon="$(printf '%s\n' "$payload" | _fb_jq -cS . 2>/dev/null || true)"
  if [ "$canon" != "$payload" ]; then
    echo "ERROR: refused: the report is not in canonical form (build it with 'port.sh preview'). Nothing was sent." >&2
    return 3
  fi
  if ! _fb_verify_payload "$payload"; then
    echo "       Nothing was sent." >&2
    return 3
  fi

  # A report whose text resembles a credential never leaves the machine.
  # Preview redacts such text, so only a hand-made report reaches this.
  if [ "$(printf '%s\n' "$payload" | _fb_jq -r '.flags.secret_like')" = "true" ]; then
    if [ "$FB_DELIVERY" = "remote" ]; then
      echo "ERROR: refused: the report text resembles a credential, and a remote transport never sends one." >&2
      echo "       Nothing was sent. Preview the text again (preview redacts credential-shaped spans)." >&2
      return 3
    fi
    _fb_announce "WARNING: the report text resembles a credential. It is written to a local file only; do not pass that file on before removing it."
  fi

  local title body substituted="false"
  title="$(_fb_render title "$payload")"
  body="$(_fb_render body "$payload")"
  [ "$FB_TRANSPORT" = "$FB_REQUESTED" ] || substituted="true"
  [ -z "$FB_ROUTE_NOTE" ] || _fb_announce "${FB_ROUTE_NOTE}; preserving the report locally instead"

  local reason="" location="" prc=0 src=0
  if [ "$dry_run" -eq 1 ]; then
    _fb_announce "DRY-RUN: destination: $(_fb_destination_text)"
    reason="$(_fb_adapter_call "$FB_TRANSPORT" _feedback_adapter_preflight)" || prc=$?
    [ "$prc" -eq 2 ] && return 2
    if [ "$prc" -eq 0 ]; then
      if [ "$FB_DELIVERY" = "remote" ]; then
        _fb_announce "DRY-RUN: '${FB_TRANSPORT}' is reachable now; a real submit would send the report to ${FB_DEST}"
      else
        _fb_announce "DRY-RUN: '${FB_TRANSPORT}' can write now; a real submit would save the report as a local bundle"
      fi
    elif [ "$FB_DELIVERY" = "remote" ]; then
      local breason="" bprc=0
      breason="$(_fb_adapter_call bundle _feedback_adapter_preflight)" || bprc=$?
      [ "$bprc" -eq 2 ] && return 2
      if [ "$bprc" -eq 0 ]; then
        _fb_announce "DRY-RUN: '${FB_TRANSPORT}' is not reachable now ($(_fb_flatten "$reason")); a real submit would preserve the report as a local bundle instead"
      else
        _fb_announce "DRY-RUN: '${FB_TRANSPORT}' is not reachable now ($(_fb_flatten "$reason")) and $(_fb_flatten "$breason"); a real submit would FAIL (exit 3)"
      fi
    else
      _fb_announce "DRY-RUN: '${FB_TRANSPORT}' cannot write now ($(_fb_flatten "$reason")); a real submit would FAIL (exit 3)"
    fi
    _fb_announce "DRY-RUN: title: $(_fb_flatten "$title")"
    _fb_announce "DRY-RUN: body: ${#body} characters (shown in full by preview)"
    _fb_announce "DRY-RUN: nothing was sent and nothing was written."
    _fb_result "dry-run" "$FB_TRANSPORT" "$FB_REQUESTED" "$substituted" false "" "$actual"
    return 1
  fi

  reason="$(_fb_adapter_call "$FB_TRANSPORT" _feedback_adapter_preflight)" || prc=$?
  [ "$prc" -eq 2 ] && return 2
  if [ "$prc" -eq 0 ]; then
    location="$(_fb_adapter_call "$FB_TRANSPORT" _feedback_adapter_send "$title" "$body" "$actual")" || src=$?
    [ "$src" -eq 2 ] && return 2
    if [ "$src" -eq 0 ] && [ -n "$location" ]; then
      if [ "$FB_DELIVERY" = "remote" ]; then
        _fb_announce "sent: $(_fb_flatten "$location")"
        _fb_result "filed" "$FB_TRANSPORT" "$FB_REQUESTED" false true "$location" "$actual"
        return 0
      fi
      _fb_delivery_instructions "$location"
      _fb_result "bundled" "$FB_TRANSPORT" "$FB_REQUESTED" "$substituted" false "$location" "$actual"
      [ "$substituted" = "true" ] && return 1
      return 0
    fi
    reason="the send failed (exit ${src})"
  fi

  # Not delivered. The bundle is the floor: a local transport that failed has
  # nowhere further to fall, so that is FAILED; a remote one is preserved locally.
  if [ "$FB_DELIVERY" != "remote" ]; then
    echo "ERROR: the '${FB_TRANSPORT}' transport could not write the report: $(_fb_flatten "$reason")" >&2
    echo "       The approved report is still at $(_fb_flatten "$payload_file")." >&2
    return 3
  fi
  _fb_announce "'${FB_TRANSPORT}' could not send ($(_fb_flatten "$reason")); preserving the report locally instead"
  src=0
  location="$(_fb_adapter_call bundle _feedback_adapter_send "$title" "$body" "$actual")" || src=$?
  if [ "$src" -ne 0 ] || [ -z "$location" ]; then
    echo "ERROR: the report could not be sent AND could not be saved as a bundle." >&2
    echo "       The approved report is still at $(_fb_flatten "$payload_file"); keep that file." >&2
    return 3
  fi
  _fb_delivery_instructions "$location"
  _fb_result "bundled" "bundle" "$FB_REQUESTED" true false "$location" "$actual"
  return 1
}

# validate_payload <file> — schema + sanitization + flag consistency. Does not
# require canonical form (that, and the approval, are submit's).
validate_payload() {
  if [ $# -ne 1 ] || [ -z "${1:-}" ]; then
    echo "usage: validate_payload <file>" >&2; return 64
  fi
  if [ ! -f "$1" ]; then
    echo "ERROR: not found: $(_fb_flatten "$1")" >&2; return 64
  fi
  local payload
  payload="$(cat -- "$1")"
  _fb_verify_payload "$payload" || return 3
  echo "valid: ${FEEDBACK_SCHEMA_ID}"
}

# validate_config [<file>] — validate feedback.env (the resolved one by default).
validate_config() {
  if [ $# -gt 1 ]; then echo "usage: validate_config [<file>]" >&2; return 64; fi
  local file="${1:-}" rc=0
  if [ -z "$file" ]; then
    file="$(feedback_resolve_config)" || return 65
    if [ -z "$file" ]; then
      echo "ERROR: no feedback.env found (set FEEDBACK_CONFIG, or create feedback.env at the project root" >&2
      echo "       from templates/feedback.env.example)." >&2
      return 65
    fi
  fi
  feedback_parse_config "$file" || rc=$?
  [ "$rc" -eq 0 ] || return 65
  printf 'ok: %s - transport=%s\n' "$(_fb_flatten "$file")" "$FEEDBACK_TRANSPORT"
}

# transports — the discovered adapters: name, delivery, auth capability. No
# adapter at all is FAILED, never an empty success.
transports() {
  if [ $# -ne 0 ]; then echo "usage: transports" >&2; return 64; fi
  local names name delivery cap
  names="$(feedback_adapter_names)" || return 3
  for name in $names; do
    delivery="$(feedback_adapter_declaration "$name" delivery)" || return 3
    cap="$(feedback_adapter_declaration "$name" auth-capability)" || return 3
    printf '%s\t%s\t%s\n' "$name" "$delivery" "$cap"
  done
}

# CLI dispatch — active only when executed. Dispatch or fail loudly.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  _cmd="${1:-}"; shift || true
  # Exactly one word of the list, never a substring of it ("preview submit").
  # Self-contained, not _fb_word_in: dispatch must not depend on the library.
  _known=0
  for _f in $_FEEDBACK_PUBLIC_FNS; do
    [ "$_f" = "$_cmd" ] && _known=1
  done
  if [ -n "$_cmd" ] && [ "$_known" -eq 1 ]; then
    "$_cmd" "$@"
  else
    echo "usage: port.sh <command> [args...]" >&2
    echo "commands: $_FEEDBACK_PUBLIC_FNS" >&2
    echo "contract: docs/feedback-port.md (v${FEEDBACK_CONTRACT_VERSION})" >&2
    exit 64
  fi
fi
