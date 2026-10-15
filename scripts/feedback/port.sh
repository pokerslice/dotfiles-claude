#!/usr/bin/env bash
# port.sh — the harness feedback port: the one route by which a report about the
# harness leaves a consuming project.
#
#   bash scripts/feedback/port.sh preview --class bug --skill drain --phase publish \
#        --text-file notes.txt --out report.json        # build + show; sends nothing
#   bash scripts/feedback/port.sh submit --payload report.json --approve <sha256>
#
# This file defines WHAT CROSSES THE TRUST BOUNDARY OUTWARD, so its rules are
# mechanical rather than conventional:
#
#   - Show-before-send. `submit` refuses unless it is given the approval token
#     `preview` printed for that report: the sha256 of the exact canonical
#     payload bytes. An approval for different bytes is refused, and so is a
#     payload that is not in canonical form, not schema-valid, not already
#     sanitized, or whose flags are not the ones its own text produces.
#   - A report is data. The free text is sanitized, length-capped, and checked
#     against named instruction-like patterns; a match is FLAGGED in the report
#     and never acted on. No value is ever evaluated; every jq program is fixed.
#   - The origin is opt-in. With no --origin the report carries none.
#   - No report is lost. A remote transport that cannot send falls back to the
#     bundle transport, and the reporter is told where the report is and how to
#     deliver it.
#   - A dry run never reports success: it says what it would send, says it did
#     not send it, and exits 1.
#
# Outcome vocabulary (mirrors the board port, docs/board-port.md):
#   0 PERFORMED · 1 DECLINED (not delivered, for a declared reason: dry run, or
#   preserved locally after a fallback) · 2 UNSUPPORTED · 3 FAILED (incl. a
#   refused approval) · 64 USAGE · 65 configuration refused (fail closed)
#
# See docs/feedback-port.md for the full, versioned contract.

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
  docs="$(printf '%s\n' "$payload" | jq -s 'length' 2>/dev/null || true)"
  if [ "$docs" != "1" ]; then
    echo "ERROR: the report is not exactly one JSON document." >&2
    return 1
  fi
  errors="$(printf '%s\n' "$payload" | jq -r -f "${FEEDBACK_PORT_DIR}/report-schema.jq" | jq -r '.[]' 2>/dev/null)" || {
    echo "ERROR: the report could not be checked against the schema." >&2
    return 1
  }
  if [ -n "$errors" ]; then
    echo "ERROR: the report does not conform to ${FEEDBACK_SCHEMA_ID}:" >&2
    while IFS= read -r e; do echo "  - $(_fb_flatten "$e")" >&2; done <<<"$errors"
    return 1
  fi
  text="$(printf '%s\n' "$payload" | jq -r '.text')"
  if [ "$(_fb_sanitize_text "$text")" != "$text" ]; then
    echo "ERROR: the report text is not in sanitized form; build reports with 'port.sh preview'." >&2
    return 1
  fi
  # The flags must be the ones the text actually produces: a hand-made report
  # cannot carry instruction-like text past the flag by setting it false.
  derived_matched="$(_fb_instruction_matches "$text" | jq -R . | jq -cs .)"
  stored_matched="$(printf '%s\n' "$payload" | jq -c '.flags.matched')"
  if [ "$derived_matched" != "$stored_matched" ]; then
    echo "ERROR: the report's flags do not match its text (text matches ${derived_matched}, report says ${stored_matched})." >&2
    return 1
  fi
  _fb_secret_like "$text" && derived_secret="true"
  stored_secret="$(printf '%s\n' "$payload" | jq -r '.flags.secret_like')"
  if [ "$derived_secret" != "$stored_secret" ]; then
    echo "ERROR: the report's secret_like flag does not match its text." >&2
    return 1
  fi
  return 0
}

# _fb_result — the machine-readable outcome of submit, on stdout.
_fb_result() {
  jq -cn --arg outcome "$1" --arg transport "$2" --arg requested "$3" \
    --argjson substituted "$4" --argjson delivered "$5" --arg location "$6" --arg sha "$7" \
    '{outcome: $outcome, transport: $transport, requested: $requested,
      substituted: $substituted, delivered: $delivered,
      location: (if $location == "" then null else $location end),
      payload_sha256: $sha}'
}

# _fb_delivery_instructions <bundle-path> — how the reporter delivers a bundle.
_fb_delivery_instructions() {
  _fb_announce "The report was NOT sent. It is saved, complete and ready to send, at:"
  _fb_announce "  $1"
  if [ -n "${FEEDBACK_GITHUB_OWNER:-}" ] && [ -n "${FEEDBACK_GITHUB_REPO:-}" ]; then
    _fb_announce "To deliver it: open https://github.com/${FEEDBACK_GITHUB_OWNER}/${FEEDBACK_GITHUB_REPO}/issues/new,"
    _fb_announce "use the 'Title:' line as the issue title and everything after it as the body,"
    _fb_announce "or send the file to the harness maintainer by any channel you prefer."
  else
    _fb_announce "To deliver it: send the file to the harness maintainer by any channel you prefer"
    _fb_announce "(the 'Title:' line is the title; everything after it is the report)."
  fi
}

# -----------------------------------------------------------------------------
# preview — build a report, write its canonical payload, and print what would be
# sent plus the approval token. Sends nothing.
#
# preview --class <question|bug|feature|friction> --skill <name> --phase <name>
#         (--text <t> | --text-file <file|->) [--origin none|fingerprint|url]
#         --out <file>
# stdout: {"approval", "payload_file", "title", "body", "flags"}
# -----------------------------------------------------------------------------
preview() {
  local class="" skill="" phase="" text="" text_set=0 text_file="" origin="none" out=""
  local usage="usage: preview --class <c> --skill <s> --phase <p> (--text <t> | --text-file <f>) [--origin none|fingerprint|url] --out <file>"
  while [ $# -gt 0 ]; do
    case "$1" in
      --class) _fb_need_value --class $# || return 64; class="$2"; shift 2 ;;
      --skill) _fb_need_value --skill $# || return 64; skill="$2"; shift 2 ;;
      --phase) _fb_need_value --phase $# || return 64; phase="$2"; shift 2 ;;
      --text) _fb_need_value --text $# || return 64; text="$2"; text_set=1; shift 2 ;;
      --text-file) _fb_need_value --text-file $# || return 64; text_file="$2"; shift 2 ;;
      --origin) _fb_need_value --origin $# || return 64; origin="$2"; shift 2 ;;
      --out) _fb_need_value --out $# || return 64; out="$2"; shift 2 ;;
      *) echo "$usage" >&2; return 64 ;;
    esac
  done
  local ident_re='^[a-z0-9][a-z0-9_-]{0,63}$'
  case " $FEEDBACK_CLASSES " in
    *" $class "*) [ -n "$class" ] || { echo "ERROR: --class is required ($FEEDBACK_CLASSES)" >&2; return 64; } ;;
    *) echo "ERROR: --class must be one of: $FEEDBACK_CLASSES" >&2; return 64 ;;
  esac
  if ! [[ "$skill" =~ $ident_re ]]; then
    echo "ERROR: --skill must be a skill name matching ${ident_re}" >&2; return 64
  fi
  if ! [[ "$phase" =~ $ident_re ]]; then
    echo "ERROR: --phase must be a phase name matching ${ident_re}" >&2; return 64
  fi
  if [ -z "$out" ]; then echo "$usage" >&2; return 64; fi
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
  local origin_json="null" raw_url norm fp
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
        origin_json="$(jq -cn --arg v "$fp" '{mode: "fingerprint", value: $v}')"
      else
        origin_json="$(jq -cn --arg v "$norm" '{mode: "url", value: $v}')"
      fi
      ;;
    *) echo "ERROR: --origin must be none, fingerprint or url" >&2; return 64 ;;
  esac

  # Sanitize, cap, re-sanitize (a cut can leave trailing whitespace), and only
  # then derive the flags — from exactly the text that will be sent.
  local clean capped truncated="false"
  clean="$(_fb_sanitize_text "$text")"
  if [ -z "$clean" ]; then
    echo "ERROR: the report text is empty after sanitization." >&2; return 64
  fi
  capped="$(jq -rn --arg t "$clean" --argjson cap "$FEEDBACK_TEXT_MAX" '$t[0:$cap]')"
  capped="$(_fb_sanitize_text "$capped")"
  [ "$capped" = "$clean" ] || truncated="true"

  local matched instruction_like="false" secret_like="false"
  matched="$(_fb_instruction_matches "$capped" | jq -R . | jq -cs .)"
  [ "$matched" = "[]" ] || instruction_like="true"
  _fb_secret_like "$capped" && secret_like="true"

  local version sha canon
  version="$(_fb_harness_version)"
  sha="$(_fb_harness_sha)"
  canon="$(jq -cnS \
    --arg schema "$FEEDBACK_SCHEMA_ID" --arg version "$version" --arg sha "$sha" \
    --arg class "$class" --arg skill "$skill" --arg phase "$phase" \
    --argjson origin "$origin_json" --arg text "$capped" \
    --argjson matched "$matched" --argjson instruction_like "$instruction_like" \
    --argjson secret_like "$secret_like" --argjson truncated "$truncated" \
    --arg created_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{schema: $schema,
      harness: {version: $version, sha: (if $sha == "" then null else $sha end)},
      class: $class, context: {skill: $skill, phase: $phase},
      origin: $origin, text: $text,
      flags: {instruction_like: $instruction_like, matched: $matched,
              secret_like: $secret_like, truncated: $truncated},
      created_at: $created_at}')"

  # Self-check: preview never hands out an approval for a report submit would refuse.
  if ! _fb_verify_payload "$canon"; then
    echo "ERROR: internal: preview built a report that does not verify." >&2
    return 3
  fi

  local partial="${out}.partial.$$"
  if ! printf '%s\n' "$canon" >"$partial" || ! mv -f "$partial" "$out"; then
    rm -f "$partial" 2>/dev/null || true
    echo "ERROR: cannot write the report to $(_fb_flatten "$out")" >&2
    return 3
  fi

  local approval title body
  approval="$(printf '%s\n' "$canon" | _fb_sha256)"
  title="$(_fb_render title "$canon")"
  body="$(_fb_render body "$canon")"

  [ "$instruction_like" = "true" ] && _fb_announce "WARNING: the text contains instruction-like content ($(printf '%s' "$matched" | jq -r 'join(", ")')). It is flagged in the report and will be treated as data."
  [ "$secret_like" = "true" ] && _fb_announce "WARNING: the text resembles a credential. Remove it and preview again unless you are sure it is not one."
  [ "$truncated" = "true" ] && _fb_announce "NOTE: the text was cut to the ${FEEDBACK_TEXT_MAX}-character cap."
  _fb_announce "Nothing has been sent. Show the reporter the title and body; submit only on their approval of exactly this report:"
  _fb_announce "  port.sh submit --payload $(_fb_flatten "$out") --approve ${approval}"

  jq -cn --arg approval "$approval" --arg file "$out" --arg title "$title" --arg body "$body" \
    --argjson flags "$(printf '%s\n' "$canon" | jq -c '.flags')" \
    '{approval: $approval, payload_file: $file, title: $title, body: $body, flags: $flags}'
}

# -----------------------------------------------------------------------------
# submit — send an APPROVED report through a transport.
#
# submit --payload <file> --approve <sha256> [--transport <name>] [--dry-run]
# stdout: {"outcome","transport","requested","substituted","delivered","location","payload_sha256"}
# -----------------------------------------------------------------------------
submit() {
  local payload_file="" approve="" transport_arg="" dry_run="${FEEDBACK_DRY_RUN:-0}"
  local usage="usage: submit --payload <file> --approve <sha256> [--transport <name>] [--dry-run]"
  while [ $# -gt 0 ]; do
    case "$1" in
      --payload) _fb_need_value --payload $# || return 64; payload_file="$2"; shift 2 ;;
      --approve) _fb_need_value --approve $# || return 64; approve="$2"; shift 2 ;;
      --transport) _fb_need_value --transport $# || return 64; transport_arg="$2"; shift 2 ;;
      --dry-run) dry_run=1; shift ;;
      *) echo "$usage" >&2; return 64 ;;
    esac
  done
  [ "$dry_run" = "1" ] || dry_run=0
  if [ -z "$payload_file" ]; then echo "$usage" >&2; return 64; fi
  if [ -z "$approve" ]; then
    echo "ERROR: submit refuses without an approval token. Run 'port.sh preview', show the reporter" >&2
    echo "       exactly what it prints, and pass the token it printed with --approve on their approval." >&2
    return 64
  fi
  local hex_re='^[0-9a-f]{64}$'
  if ! [[ "$approve" =~ $hex_re ]]; then
    echo "ERROR: --approve must be the 64-hex-character token preview printed." >&2
    return 64
  fi

  local rc=0
  feedback_load_config || rc=$?
  [ "$rc" -eq 0 ] || return 65
  if [ -z "${FEEDBACK_CONFIG_FILE:-}" ]; then
    _fb_announce "no feedback.env found; using the bundle transport (a local file, nothing is sent)"
  fi
  local transport="$FEEDBACK_TRANSPORT"
  if [ -n "$transport_arg" ]; then
    if ! _fb_transport_known "$transport_arg"; then
      echo "ERROR: no feedback transport named '$(_fb_flatten "$transport_arg")'." >&2
      echo "       Available transports: $(feedback_adapter_names | tr '\n' ' ')" >&2
      return 64
    fi
    transport="$transport_arg"
    FEEDBACK_TRANSPORT="$transport"
    feedback_validate_coordinates "--transport ${transport}" || return 65
  fi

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
  local payload actual canon
  payload="$(cat -- "$payload_file")"
  actual="$(printf '%s\n' "$payload" | _fb_sha256)"

  # THE show-before-send gate: the approval names these exact bytes or nothing
  # is sent. The refusal deliberately does NOT print the report's own token: a
  # message carrying the "right answer" would let a caller retry with it and
  # turn the gate into a formality.
  [ "$actual" = "$approve" ] || { echo "ERROR: refused: the approval token does not match this report. Nothing was sent. Preview the report again and obtain the reporter's approval of exactly what it shows." >&2; return 3; }  # falsify:approval-binding

  canon="$(printf '%s\n' "$payload" | jq -cS . 2>/dev/null || true)"
  if [ "$canon" != "$payload" ]; then
    echo "ERROR: refused: the report is not in canonical form (build it with 'port.sh preview'). Nothing was sent." >&2
    return 3
  fi
  if ! _fb_verify_payload "$payload"; then
    echo "       Nothing was sent." >&2
    return 3
  fi

  local title body
  title="$(_fb_render title "$payload")"
  body="$(_fb_render body "$payload")"

  local delivery reason="" location="" src=0
  delivery="$(feedback_adapter_declaration "$transport" delivery)" || return 2

  if [ "$dry_run" -eq 1 ]; then
    _fb_announce "DRY-RUN: would send via '${transport}' to $(_fb_adapter_call "$transport" _feedback_adapter_destination)"
    if ! reason="$(_fb_adapter_call "$transport" _feedback_adapter_preflight)"; then
      _fb_announce "DRY-RUN: '${transport}' is not reachable now ($(_fb_flatten "$reason")); a real submit would preserve the report as a local bundle instead"
    fi
    _fb_announce "DRY-RUN: title: $(_fb_flatten "$title")"
    _fb_announce "DRY-RUN: body: ${#body} characters (shown in full by preview)"
    _fb_announce "DRY-RUN: nothing was sent and nothing was written."
    _fb_result "dry-run" "$transport" "$transport" false false "" "$actual"
    return 1
  fi

  if reason="$(_fb_adapter_call "$transport" _feedback_adapter_preflight)"; then
    location="$(_fb_adapter_call "$transport" _feedback_adapter_send "$title" "$body" "$actual")" || src=$?
    if [ "$src" -eq 0 ] && [ -n "$location" ]; then
      if [ "$delivery" = "remote" ]; then
        _fb_announce "sent: $(_fb_flatten "$location")"
        _fb_result "filed" "$transport" "$transport" false true "$location" "$actual"
      else
        _fb_delivery_instructions "$location"
        _fb_result "bundled" "$transport" "$transport" false false "$location" "$actual"
      fi
      return 0
    fi
    [ "$src" -eq 2 ] && return 2
    reason="the send failed (exit ${src})"
  fi

  # Not delivered. The bundle is the floor: a local transport that failed has
  # nowhere further to fall, so that is FAILED; a remote one is preserved locally.
  if [ "$delivery" != "remote" ]; then
    echo "ERROR: the '${transport}' transport could not write the report: $(_fb_flatten "$reason")" >&2
    echo "       The approved report is still at $(_fb_flatten "$payload_file")." >&2
    return 3
  fi
  _fb_announce "'${transport}' could not send ($(_fb_flatten "$reason")); preserving the report locally instead"
  src=0
  location="$(_fb_adapter_call bundle _feedback_adapter_send "$title" "$body" "$actual")" || src=$?
  if [ "$src" -ne 0 ] || [ -z "$location" ]; then
    echo "ERROR: the report could not be sent AND could not be saved as a bundle." >&2
    echo "       The approved report is still at $(_fb_flatten "$payload_file"); keep that file." >&2
    return 3
  fi
  _fb_delivery_instructions "$location"
  _fb_result "bundled" "bundle" "$transport" true false "$location" "$actual"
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
  printf 'ok: %s - transport=%s' "$(_fb_flatten "$file")" "$FEEDBACK_TRANSPORT"
  if [ -n "${FEEDBACK_GITHUB_OWNER:-}" ]; then
    printf ' github=%s/%s' "$FEEDBACK_GITHUB_OWNER" "${FEEDBACK_GITHUB_REPO:-}"
  fi
  printf '\n'
}

# transports — the discovered adapters: name, delivery, auth capability.
transports() {
  if [ $# -ne 0 ]; then echo "usage: transports" >&2; return 64; fi
  local name delivery cap
  for name in $(feedback_adapter_names); do
    delivery="$(feedback_adapter_declaration "$name" delivery)" || return 3
    cap="$(feedback_adapter_declaration "$name" auth-capability)" || return 3
    printf '%s\t%s\t%s\n' "$name" "$delivery" "$cap"
  done
}

# CLI dispatch — active only when executed. Dispatch or fail loudly.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  _cmd="${1:-}"; shift || true
  if [ -n "$_cmd" ] && case " $_FEEDBACK_PUBLIC_FNS " in *" $_cmd "*) true ;; *) false ;; esac; then
    "$_cmd" "$@"
  else
    echo "usage: port.sh <command> [args...]" >&2
    echo "commands: $_FEEDBACK_PUBLIC_FNS" >&2
    echo "contract: docs/feedback-port.md (v${FEEDBACK_CONTRACT_VERSION})" >&2
    exit 64
  fi
fi
