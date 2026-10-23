#!/usr/bin/env bash
# PreToolUse guard (Bash): make the forge port's `land_proposal` operation — the
# merge-to-a-default-branch action — prompt, NO MATTER HOW THE PATH IS SPELLED.
#
# Why this exists (AB#639 security review): `permissions.ask` is the mechanism
# that guards this action, and permission matching is LITERAL-PREFIX on the
# command string. home/settings.base.json therefore has to enumerate every
# spelling, and it could only ever enumerate the REPO-RELATIVE four
# (`[bash ][./]scripts/forge/port.sh` + the operation). AB#639 projects the forge
# port to ~/.claude/forge/, which is the whole point — an onboarded project has
# no repo-local port and calls the runtime one. That call is spelled with the
# operator's real home directory (/Users/<name>/.claude/forge/port.sh …), which
# no portable settings entry can match: it fell through to `allow: Bash(*)` and
# merged onto a default branch with NO PROMPT AT ALL.
#
# A settings entry cannot fix that (the absolute path differs per machine), so
# the guard has to be a hook. This one is PATH-INDEPENDENT: it matches on the
# command token's BASENAME, so the repo-relative, runtime-absolute, `~`-relative,
# `$HOME`-relative and `../..`-relative spellings are all the same call to it.
# The ask entries in settings.base.json stay as defence in depth for the
# spellings they CAN express; this hook is what makes the guarantee complete.
#
# DECISION: `ask`, not `deny` — deliberately the same verdict the settings
# entries give, because this is parity work, not a new prohibition. An
# out-of-band landing is a legitimate operator action that must be CONFIRMED,
# and a hard denial here would break the sanctioned path rather than guard it.
# The decision is returned as a PreToolUse permissionDecision on stdout; the
# evidence-logging mechanics are gate-runtime-currency.sh's, verbatim.
#
# Scope: the `land_proposal` operation only. `create_branch`, `propose_change`,
# `get_proposal`, `get_checks`, `get_reviews`, `list_proposals`, `get_capability`
# and the two authority queries merge nothing and are not gated — gating reads would make
# the prompt routine, and a routine prompt is one that gets clicked through.
# (`land_proposal --enqueue` IS gated: the flag selects a landing route, it does
# not stand the operation down.)
#
# PARSING: the whole command goes through hook_tokenize (lib.sh) exactly once —
# quote-aware, so `bash "~/.claude/forge/port.sh" land_proposal` and the bare
# spelling are recognised identically, and a mere mention of the word
# "land_proposal" in some other command's string argument is not. Tokens that
# are themselves a command string (`sh -c '…'`, `bash -c "…"`) are re-tokenized
# one level down, because an interpreter's argument is the cheapest way to hide
# this call from a token scan.
#
# Contract (Claude Code PreToolUse):
#   stdin  — {"tool_name":"Bash","tool_input":{"command":"…"},"cwd":"…"}
#   exit 0 — allow, unless a permissionDecision on stdout says otherwise.
#
# Escape hatch: CLAUDE_GATE_OVERRIDE=1 allows — and records — the operation
# without prompting, for a headless run that has already been authorised.

set -uo pipefail

HOOK_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091  # sibling helper, resolved at runtime
. "$HOOK_DIR/lib.sh"

input="$(cat)"

hook_require_jq gate-forge-landing || exit 0

cmd="$(hook_json_str "$input" '.tool_input.command')"
[ -n "$cmd" ] || exit 0

# NO PRE-FILTER ON THE RAW COMMAND STRING. There was one here — a `case "$cmd"
# in *<operation>*)` fast path that skipped tokenization for the overwhelming
# majority of commands — and it was a silent bypass, because it tested the RAW
# string while the scan it guarded compares QUOTE-REMOVED tokens. The shell
# treats `land'_'proposal`, `land_pro"posal"` and `land\_proposal` as the same
# word; none of them CONTAINS the literal substring, so all three exited 0
# before the tokenizer ever ran, and the landing proceeded unprompted.
#
# The tokenizer is therefore the only decider — which is also exactly what
# gate-runtime-currency.sh does with the same class of command. The cost is nil:
# that hook already tokenizes every Bash command in this same hook chain, so the
# work happens either way. Do NOT reintroduce a substring test here; any filter
# that reads the command before quote removal is unsound by construction.
cwd="$(hook_json_str "$input" '.cwd')"
[ -n "$cwd" ] && [ -d "$cwd" ] || cwd="$PWD"

# _gfl_scan <token>... — sets GFL_TOK to the matched port.sh token, returns 0.
#
# A token is a port.sh invocation when its BASENAME is port.sh: that is what
# makes the gate path-independent, and it is the whole fix. The first POSITIONAL
# argument (flags skipped) must be `land_proposal`, and the scan stops at a
# command separator so a later sub-command's first word cannot be read as this
# one's operation.
GFL_TOK=""
_gfl_scan() {
  local n=$# i=1 j
  local -a t=( "$@" )
  while [ "$i" -le "$n" ]; do
    case "${t[$((i - 1))]}" in
      */port.sh|port.sh)
        j=$((i + 1))
        while [ "$j" -le "$n" ]; do
          case "${t[$((j - 1))]}" in
            '&&'|'||'|';'|'|'|'&') break ;;   # end of this sub-command
            -*) j=$((j + 1)); continue ;;      # skip flags/options
            land_proposal) GFL_TOK="${t[$((i - 1))]}"; return 0 ;;
            *) break ;;                        # first positional is not the one
          esac
        done
        ;;
    esac
    i=$((i + 1))
  done
  return 1
}

hook_tokenize "$cmd"
_gfl_tokens=( ${HOOK_TOKENS[@]+"${HOOK_TOKENS[@]}"} )

_gfl_hit=0
if _gfl_scan ${_gfl_tokens[@]+"${_gfl_tokens[@]}"}; then
  _gfl_hit=1
else
  # One level down: `sh -c '<command>'` hands the whole call in as a single
  # quoted token, whose own basename is not port.sh. Re-tokenizing any token
  # that could itself be a command closes that. Deliberately ONE level — a
  # deeper nest is a shell-in-a-shell the tokenizer does not claim to model,
  # and claiming otherwise would be the fail-open this gate exists to remove.
  #
  # Every token is re-tokenized, with no substring pre-filter — for the reason
  # given at the top of this file. This was the second copy of that unsound
  # test, and it had the identical hole one level down:
  # `sh -c "bash port.sh land'_'proposal 1"`.
  for _gfl_t in ${_gfl_tokens[@]+"${_gfl_tokens[@]}"}; do
    case "$_gfl_t" in
      */port.sh|port.sh) continue ;;   # already judged by the scan above
    esac
    hook_tokenize "$_gfl_t"
    if _gfl_scan ${HOOK_TOKENS[@]+"${HOOK_TOKENS[@]}"}; then
      _gfl_hit=1
      break
    fi
  done
fi

[ "$_gfl_hit" -eq 1 ] || exit 0   # not a landing call — nothing to gate

project="$(hook_git_toplevel "$cwd/x" 2>/dev/null)" || project=""
[ -n "$project" ] || project="$cwd"

reason="the forge port's 'land_proposal' operation merges onto a default branch. The settings ask-list can only match the repo-relative spellings, and this call is spelled '$GFL_TOK' — confirm it explicitly (AB#639)"

if [ "${CLAUDE_GATE_OVERRIDE:-}" = "1" ]; then
  hook_log_event override gate-forge-landing "$project" "$GFL_TOK" "$reason" "$cmd"
  exit 0
fi

hook_log_event ask gate-forge-landing "$project" "$GFL_TOK" "$reason" "$cmd"

# PreToolUse permission decision. `ask` prompts the operator, exactly as the
# settings ask-list does for the spellings it can express — so a landing is
# never silent, whichever path the port was invoked by.
jq -nc --arg r "$reason" \
  '{hookSpecificOutput:{hookEventName:"PreToolUse",
                        permissionDecision:"ask",
                        permissionDecisionReason:$r}}'
exit 0
