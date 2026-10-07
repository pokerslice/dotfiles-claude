#!/usr/bin/env bash
# PreToolUse guard (Bash): refuse the merge-to-main action — `queue.sh integrate` —
# while the INSTALLED runtime is stale, judged at the checkout it is projected FROM
# against the integrating repository's default branch (AB#629, AB#698).
#
# Why this exists: AB#620 established that the harness in effect is whatever the
# runtime projection (~/.claude symlinks) points at, and that a stale projection
# silently drains with retired agents, superseded hooks and already-fixed bugs.
# This gate makes currency ENFORCEABLE at the one irreversible governed action:
# nothing merges onto the default branch while the hooks/agents/skills actually in
# effect differ from it.
#
# WHAT IS JUDGED (AB#698 / REQ-710). AB#629's first version ran the INTEGRATING
# repo's `install.sh --check`, which asks the wrong question twice over: it judges
# the links against the integrating checkout rather than against the default
# branch, and when the runtime is projected from a different clone (observed:
# ~/git/dotfiles-mui while the drain ran in dotfiles-claude) it judges a checkout
# the runtime is not even projected from. Now:
#   * the PROJECTION SOURCE is resolved from this hook's OWN path — the realpath of
#     BASH_SOURCE, whose git toplevel is the checkout ~/.claude/hooks links into.
#     The hook IS the projected runtime, so nothing in the change being merged can
#     redirect the judgment, and no code from that change is ever executed;
#   * the INTEGRATING repo is still resolved from the invoked queue.sh token, never
#     from cwd (AB#629 security review, Case B — regression-tested);
#   * the judgment itself is hook_runtime_currency in lib.sh, shared with the
#     drain's resume preflight: the projected paths' object ids at the source's
#     HEAD must equal those at the integrating repo's LOCAL origin/<default>, the
#     source must be clean on those paths, and the source's own
#     `install.sh --check` must pass. No network. Undeterminable is a refusal.
#
# Scope: the integrate (merge-to-main) call only — the irreversible step, and a rare
# one. It is NOT wired to claim_item: a claim is reversible.
#
# THE BYPASS (AB#698 / REQ-711) is a single-use authorization FILE the Operator
# creates in their own terminal — never an environment variable. The old
# `CLAUDE_GATE_OVERRIDE=1` advice was unreachable (a session's hooks inherit the
# environment Claude Code was launched with, not an inline `VAR=1 cmd` prefix) and,
# where it did work, invisible; it is NOT honoured by this gate any more. The file
# ($HOME/.claude/gate-override.json):
#   {"gate":"runtime-currency","reason":"<non-empty>","expires":"YYYY-MM-DDTHH:MM:SSZ"}
# is honoured only when the gate matches, the reason is non-empty, it has not
# expired, and its expiry is at most 30 minutes ahead. A file naming this gate is
# CONSUMED on first sight (renamed away, then deleted) whether or not it is
# honoured, so it covers exactly one merge. Every use and every refusal is logged.
# Consuming is a rename in the hook process itself; a rename that fails (e.g. a
# hook environment that cannot write ~/.claude) refuses the bypass — an
# authorization that cannot be used up is never honoured.
#
# WHO CAN CREATE IT. The agent is kept from writing it by three layers:
#   1. permissions.deny Write/Edit(//**/.claude/gate-override.json) in
#      home/settings.base.json — the file tools;
#   2. the OS sandbox: sandbox.filesystem.allowWrite does not cover ~/.claude
#      (except the evidence log), so a sandboxed Bash command cannot write it;
#   3. the guard below: any Bash command that names the file is refused.
# RESIDUAL (stated, not hidden): layer 3 is a token scan. A nested interpreter that
# BUILDS the path at run time (`python -c` joining string pieces, a glob, base64)
# is not seen by it — the AB#649 class — and a Bash call the Operator lets run
# outside the sandbox then has only layer 3 in its way. Approving an unsandboxed
# command is the Operator's call; this gate cannot make it for them.
#
# Contract (Claude Code PreToolUse):
#   stdin  — {"tool_name":"Bash","tool_input":{"command":"…"},"cwd":"…"}
#   exit 0 — allow (stdout stays EMPTY: no permissionDecision, so any
#            permissions.ask approval for the merge still applies);
#   exit 2 — deny, with the reason on stderr.

set -uo pipefail

HOOK_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091  # sibling helper, resolved at runtime
. "$HOOK_DIR/lib.sh"

HOOK_NAME='gate-runtime-currency'
OVERRIDE_GATE='runtime-currency'
OVERRIDE_MAX_SECS=1800
OVERRIDE_FILE="${HOME:-}/.claude/gate-override.json"

input="$(cat)"

hook_require_jq "$HOOK_NAME" || exit 0

cmd="$(hook_json_str "$input" '.tool_input.command')"
[ -n "$cmd" ] || exit 0

# The command runs in the Bash tool's live cwd (which a prior `cd` may have moved),
# carried as .cwd — not the hook process's own $PWD. Same reasoning as
# guard-default-branch.sh.
cwd="$(hook_json_str "$input" '.cwd')"
[ -n "$cwd" ] && [ -d "$cwd" ] || cwd="$PWD"

# PARSING: the whole command goes through hook_tokenize (lib.sh) exactly once —
# quote-aware, so `bash "scripts/forge/queue.sh" integrate` and
# `bash scripts/forge/queue.sh integrate` are recognised identically, and a mere
# mention of the word "integrate" in some other command's string argument is not.
hook_tokenize "$cmd"
tokens=( ${HOOK_TOKENS[@]+"${HOOK_TOKENS[@]}"} )

# --- 1. the agent may not touch the override file -----------------------------
# Refuse any command that NAMES it: a token (quote-removed, so `gate-over"ride".json`
# is the same word) or the raw text containing `.claude/gate-override.json`, or a
# whitespace-free token ENDING in `gate-override.json` (a bare relative path, a
# `>gate-override.json` redirection, `of=…`). The whitespace rule keeps prose that
# merely mentions the file name (a commit message) out of it; a path under .claude
# is refused wherever it appears, prose included — use `git commit -F` for such a
# message. Reads are refused too: nothing in a session needs to touch this file,
# and a read-only allowance would be one more parser to get right.
_names_override_file() {
  local t
  case "$cmd" in *.claude/gate-override.json*) return 0 ;; esac
  for t in ${tokens[@]+"${tokens[@]}"}; do
    case "$t" in
      *.claude/gate-override.json*) return 0 ;;
      *[[:space:]]*) continue ;;
      *gate-override.json) return 0 ;;
    esac
  done
  return 1
}
if _names_override_file; then
  reason="a Bash command naming the runtime-currency override file — only the Operator creates that authorization, in their own terminal, never the agent (AB#698)"
  hook_log_event deny "$HOOK_NAME" "$cwd" "$OVERRIDE_FILE" "$reason" "$cmd"
  cat >&2 <<EOF
BLOCKED: $reason

The bypass of the runtime-currency gate is an Operator decision. It does not
become one because the agent wrote the file. If a bypass is warranted, stop and
ask the Operator; they create it themselves, outside this session.

(Searching code for the name? Use a pattern that is not the literal file name,
e.g. 'gate-override\.json'. A commit message naming the path: use -F <file>.)
EOF
  exit 2
fi

# --- 2. is this the merge-to-main call? ---------------------------------------
# Look for a `queue.sh` command token whose first POSITIONAL argument (flags
# skipped) is `integrate`, before any command separator. A token is a queue.sh
# invocation when its basename is queue.sh — covering an absolute path, a
# repo-relative path, or a bare name.
_is_integrate=0
_qtok=""
_n=${#tokens[@]}
_i=0
while [ "$_i" -lt "$_n" ]; do
  case "${tokens[$_i]}" in
    */queue.sh|queue.sh)
      _j=$((_i + 1))
      while [ "$_j" -lt "$_n" ]; do
        case "${tokens[$_j]}" in
          '&&'|'||'|';'|'|'|'&') break ;;   # end of this sub-command
          -*) _j=$((_j + 1)); continue ;;    # skip flags/options
          integrate) _is_integrate=1; _qtok="${tokens[$_i]}"; break ;;
          *) break ;;                         # first positional is not `integrate`
        esac
      done
      ;;
  esac
  [ "$_is_integrate" -eq 1 ] && break
  _i=$((_i + 1))
done

[ "$_is_integrate" -eq 1 ] || exit 0   # not a merge-to-main call — nothing to gate

# --- 3. the INTEGRATING repo: from the queue.sh token, never cwd ---------------
# The token's dir is resolved against the command's cwd; a bare `queue.sh` (on
# PATH) falls back to cwd. Keying on cwd alone would let a hostile cwd decide
# which repository is judged (AB#629 security review, Case B).
_qdir=""
case "$_qtok" in
  queue.sh) _qdir="$cwd" ;;
  /*)       _qdir="$(dirname -- "$_qtok")" ;;
  *)        _qdir="$cwd/$(dirname -- "$_qtok")" ;;
esac
top="$(git -C "$_qdir" rev-parse --show-toplevel 2>/dev/null)" || exit 0
[ -n "$top" ] || exit 0

# Only a harness repository has a runtime to be current against. Decided from its
# DEFAULT BRANCH as well as its working tree, so a change that deletes
# scripts/install.sh cannot take itself out of scope; the working-tree half only
# ever widens scope (more refusals), never narrows it.
_branch="$(hook_default_branch "$top")" || _branch=""
[ -n "$_branch" ] || _branch=main
if [ ! -f "$top/scripts/install.sh" ] &&
   ! git -C "$top" cat-file -e "refs/remotes/origin/$_branch:scripts/install.sh" 2>/dev/null; then
  exit 0
fi

# --- 4. the PROJECTION SOURCE: from this hook's own resolved path --------------
src=""
_self="$(hook_abs_path "${BASH_SOURCE[0]}")" || _self=""
if [ -n "$_self" ]; then
  src="$(git -C "${_self%/*}" rev-parse --show-toplevel 2>/dev/null)" || src=""
fi

# --- 5. the judgment ------------------------------------------------------------
if [ -z "$src" ]; then
  judgment="runtime currency could not be determined: the projection source of ${_self:-this hook} is not a git checkout"
  verdict=2
else
  hook_runtime_currency "$src" "$top"
  verdict=$?
  judgment="$HOOK_CURRENCY_REASON"
fi
[ "$verdict" -eq 0 ] && exit 0
[ -n "$judgment" ] || judgment="runtime currency could not be determined"

# --- 6. an Operator-created, single-use, recorded bypass ----------------------
# _utc_epoch <YYYY-MM-DDTHH:MM:SSZ> — seconds since the epoch, in pure bash
# arithmetic (days-from-civil). Not `date -d`/`date -j -f` (GNU/BSD split) and not
# jq's fromdateiso8601, which is off by an hour under DST with jq 1.6 on macOS.
_utc_epoch() {
  local re='^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})Z$'
  local y m d hh mi ss era yoe mp doy doe
  [[ "$1" =~ $re ]] || return 1
  y=$((10#${BASH_REMATCH[1]})); m=$((10#${BASH_REMATCH[2]})); d=$((10#${BASH_REMATCH[3]}))
  hh=$((10#${BASH_REMATCH[4]})); mi=$((10#${BASH_REMATCH[5]})); ss=$((10#${BASH_REMATCH[6]}))
  if [ "$m" -lt 1 ] || [ "$m" -gt 12 ] || [ "$d" -lt 1 ] || [ "$d" -gt 31 ] ||
     [ "$hh" -gt 23 ] || [ "$mi" -gt 59 ] || [ "$ss" -gt 60 ]; then
    return 1
  fi
  if [ "$m" -le 2 ]; then y=$((y - 1)); fi
  era=$((y / 400)); yoe=$((y - era * 400))
  mp=$(((m + 9) % 12))
  doy=$(((153 * mp + 2) / 5 + d - 1))
  doe=$((yoe * 365 + yoe / 4 - yoe / 100 + doy))
  printf '%s' $(((era * 146097 + doe - 719468) * 86400 + hh * 3600 + mi * 60 + ss))
}

# Sets ov_status: none | ok | refused, and ov_why (the refusal) / ov_reason (the
# Operator's stated reason).
ov_status=none
ov_why=""
ov_reason=""
_judge_override() {
  local f="$OVERRIDE_FILE" gate claimed expires exp now
  [ -n "${HOME:-}" ] || return 0
  [ -e "$f" ] || [ -L "$f" ] || return 0
  ov_status=refused
  if [ -L "$f" ] || [ ! -f "$f" ]; then
    ov_why="override file is not a regular file"
    return 0
  fi
  if ! gate="$(jq -r 'if type == "object" then (.gate // "") else "" end' "$f" 2>/dev/null)"; then
    ov_why="override file is malformed (not valid JSON)"
    return 0
  fi
  if [ -z "$gate" ]; then
    ov_why="override file is malformed (no \"gate\")"
    return 0
  fi
  if [ "$gate" != "$OVERRIDE_GATE" ]; then
    ov_why="override file is for gate '$gate', not '$OVERRIDE_GATE'"
    return 0
  fi
  # Claim it by rename BEFORE judging it: of two concurrent integrations only one
  # rename can succeed, so one authorization can never cover two merges.
  claimed="$f.claimed.$$"
  if ! mv -f "$f" "$claimed" 2>/dev/null || [ -L "$claimed" ]; then
    rm -f "$claimed" 2>/dev/null
    ov_why="override file could not be consumed"
    return 0
  fi
  ov_reason="$(jq -r '.reason | if type == "string" then . else "" end' "$claimed" 2>/dev/null)" || ov_reason=""
  expires="$(jq -r '.expires | if type == "string" then . else "" end' "$claimed" 2>/dev/null)" || expires=""
  rm -f "$claimed" 2>/dev/null
  if [ -z "${ov_reason//[[:space:]]/}" ]; then
    ov_why="override file is malformed (empty \"reason\")"
    return 0
  fi
  if ! exp="$(_utc_epoch "$expires")"; then
    ov_why="override file is malformed (\"expires\" is not YYYY-MM-DDTHH:MM:SSZ)"
    return 0
  fi
  now="$(date -u +%s 2>/dev/null)" || now=""
  case "$now" in ''|*[!0-9]*) ov_why="the current time could not be read"; return 0 ;; esac
  if [ "$exp" -le "$now" ]; then
    ov_why="override expired at $expires"
    return 0
  fi
  if [ $((exp - now)) -gt "$OVERRIDE_MAX_SECS" ]; then
    ov_why="override expiry $expires is more than $((OVERRIDE_MAX_SECS / 60)) minutes ahead"
    return 0
  fi
  ov_status=ok
}
_judge_override

if [ "$ov_status" = ok ]; then
  hook_log_event override "$HOOK_NAME" "${src:-$top}" "queue.sh integrate" \
    "operator override: $ov_reason | bypassed: $judgment" "$cmd"
  echo "NOTE: runtime-currency refusal bypassed ONCE by the Operator's authorization ($ov_reason); the authorization is consumed." >&2
  exit 0
fi

# The override verdict goes FIRST: the log caps a field at HOOK_LOG_FIELD_MAX, and
# the judgment (two absolute paths) is the long part.
reason="$judgment"
[ "$ov_status" = refused ] && reason="[override refused: $ov_why] $judgment"
hook_log_event deny "$HOOK_NAME" "${src:-$top}" "queue.sh integrate" "$reason" "$cmd"

_src_shown="${src:-<unresolved>}"
cat >&2 <<EOF
BLOCKED: refusing to merge onto the default branch — $reason

The runtime in effect is projected from: $_src_shown
Bring that checkout level with origin/$_branch (commit or discard what is
uncommitted there, fast-forward its default branch), re-project, and retry:

  git -C "$_src_shown" status
  bash "$_src_shown/scripts/install.sh"           # re-projects hooks/agents/skills/settings
  bash "$_src_shown/scripts/install.sh" --check   # expect exit 0

A bypass is the OPERATOR's decision, made outside the agent: in their own
terminal they create a single-use authorization, valid for at most 30 minutes,
which this gate consumes on the next integrate and records with its reason:

  jq -n --arg r "<why this merge may proceed>" \\
    '{gate:"runtime-currency", reason:\$r, expires:((now+900)|strftime("%Y-%m-%dT%H:%M:%SZ"))}' \\
    > ~/.claude/gate-override.json

An inline CLAUDE_GATE_OVERRIDE=1 is not honoured by this gate.
EOF
exit 2
