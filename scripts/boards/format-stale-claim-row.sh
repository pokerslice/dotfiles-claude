#!/usr/bin/env bash
# format-stale-claim-row.sh — render one line of the stale-claim proposal
# table without letting board-controlled System.History forge an extra row
# (AB#531, from the AB#525 security review).
#
# board-ops.md's "Stale-claim detection and reclamation" builds a
# line-oriented proposal table for the operator's §1 approval gate: one
# proposed reset per line, "<id><TAB><history>". System.History is free text
# ANY board user (or an item whose claim the drain is investigating) can set,
# and it used to be emitted verbatim with `printf '%s\t%s\n' "$id" "$hist"`.
# A History value containing an embedded newline therefore started a SECOND
# line that reads exactly like a second proposal row — forging an id an
# operator could approve resetting without any of them actually meaning to
# (a claim-stealing vector THROUGH the human approval gate, not around it).
#
# Fix: flatten every run of CR/LF/TAB/other-C0-control in the history text to
# a single space before it is ever placed after the id. That bounds the
# rendered text to exactly one line, so it can occupy at most one row no
# matter what the board stored — the newline is the injection primitive this
# closes, not merely "make it look nicer". The flattened text is also
# wrapped in the skill's standard `<<<UNTRUSTED … UNTRUSTED>>>` markers
# (handoff.md § Untrusted content) so an operator reading the table is told,
# in-band, that the second column is board prose, not drain-authored text.
#
# Usage: format-stale-claim-row.sh <id> [history]
# stdout: "<id>\t<<<UNTRUSTED flattened-history UNTRUSTED>>>\n"
# Exit: 0 always (formatting has no failure mode of its own); the id is not
#       re-validated here — the caller already validated it against
#       ^[0-9]+$ per board-ops.md § Selection before it reached this point.
set -euo pipefail

id="${1:?usage: format-stale-claim-row.sh <id> [history]}"
history="${2-}"

# Translate CR, LF and TAB to spaces (this is what makes a newline unable to
# start a new line), then strip any remaining C0 control bytes outright
# (belt-and-suspenders — a raw 0x00-0x1F byte other than the three above has
# no legitimate place in a proposal row either), then collapse repeated
# whitespace so a run of flattened characters doesn't read as padding.
flattened="$(
  printf '%s' "$history" \
    | tr '\n\t\r' '   ' \
    | tr -d '\000-\010\013\014\016-\037' \
    | tr -s '[:space:]' ' '
)"
# Trim leading/trailing space left by the flatten/collapse above.
flattened="${flattened#"${flattened%%[![:space:]]*}"}"
flattened="${flattened%"${flattened##*[![:space:]]}"}"

printf '%s\t<<<UNTRUSTED %s UNTRUSTED>>>\n' "$id" "$flattened"
