# shellcheck shell=bash
# sanitize-untrusted-text.sh — flatten board-controlled prose to a single,
# terminal-inert line before it is ever echoed, wrapped, or placed in a
# line-oriented table.
#
# Sourced (never executed): defines sanitize_untrusted_text. Shared by
# format-stale-claim-row.sh (the stale-claim proposal table, AB#531) and
# azuredevops.sh's classify_http_status (the AzDO 4xx `.message` diagnostic,
# AB#531 hardening round 2) — one sanitizer, two call sites, so the next gap
# gets closed once, not per-caller.
#
# What it strips, and why each is load-bearing:
#   - CR, LF, TAB -> single space: the original AB#531 forged-row fix. A
#     newline in board prose must not be able to start a new "line" in
#     whatever this text is placed into (a table row, a stderr diagnostic).
#   - Remaining C0 controls (0x00-0x1F other than the three above), including
#     ESC (0x1B): board prose echoed to a real terminal must never carry raw
#     CSI/OSC escape sequences. A hostile value like
#     "bad\x1b[2K\x1b[32mOK: operator approved...\x1b[0m" can erase the real
#     diagnostic line and paint a spoofed one in the operator's terminal —
#     the classify_http_status `.message` sink this closes.
#   - DEL (0x7F): the one control byte outside the C0 block.
#   - The C1 controls U+0080-U+009F (AB#738), e.g. U+009B, the single-character
#     CSI: a terminal that honours 8-bit controls treats "W\u009b2K" exactly as
#     ESC[2K. Replaced by a space as the UTF-8 byte pair 0xC2 0x80-0x9F. A lone
#     0x80-0x9F byte is NOT touched — it is also every UTF-8 continuation byte,
#     so stripping it would corrupt legitimate non-ASCII text.
#   - Unicode line/paragraph separators NEL (U+0085), LS (U+2028),
#     PS (U+2029): under LC_ALL=C (this repo's CI-parity posture) `tr`'s
#     byte-range strip above does not see these as a single unit the way a
#     UTF-8-aware tool might, so they are neutralized explicitly as literal
#     byte sequences — locale-independent, not reliant on any locale's
#     notion of whitespace.
#
# This function does NOT neutralize delimiter-breakout sequences
# (`<<<UNTRUSTED` / `UNTRUSTED>>>`) — that is specific to callers that
# actually wrap text in that marker (format-stale-claim-row.sh); a bare
# stderr diagnostic (classify_http_status) never wraps at all, so it has
# nothing to neutralize.
#
# Usage: sanitize_untrusted_text "$raw_text"   # prints the flattened text,
#        no trailing newline, to stdout.
sanitize_untrusted_text() {
  local raw="${1-}"
  local out
  # The C1 block (U+0080-U+009F) is replaced as UTF-8 byte pairs, 0xC2 then
  # 0x80-0x9F, under LC_ALL=C so sed matches bytes in either locale. 0xC2 is
  # only ever a lead byte, so no other character can contain the pair: Ä, NBSP
  # (0xC2 0xA0), CJK, emoji, € are all untouched.
  out="$(
    printf '%s' "$raw" \
      | tr '\n\t\r' '   ' \
      | tr -d '\000-\010\013\014\016-\037\177' \
      | LC_ALL=C sed $'s/\xc2[\x80-\x9f]/ /g'
  )"
  # Unicode line/paragraph separators, replaced as literal byte sequences so
  # this is correct under LC_ALL=C as well as a UTF-8 locale.
  local _nel=$'\xc2\x85' _ls=$'\xe2\x80\xa8' _ps=$'\xe2\x80\xa9'
  out="${out//$_nel/ }"
  out="${out//$_ls/ }"
  out="${out//$_ps/ }"
  # Collapse repeated whitespace, then trim leading/trailing.
  out="$(printf '%s' "$out" | tr -s '[:space:]' ' ')"
  out="${out#"${out%%[![:space:]]*}"}"
  out="${out%"${out##*[![:space:]]}"}"
  printf '%s' "$out"
}
