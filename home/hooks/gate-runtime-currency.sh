#!/usr/bin/env bash
# PreToolUse guard (Bash): refuse the merge-to-main action — `queue.sh integrate` —
# while the INSTALLED runtime is stale, judged at the checkout it is projected FROM
# against the merged repository's default branch (AB#629, AB#698).
#
# Why this exists: AB#620 established that the harness in effect is whatever the
# runtime projection (~/.claude symlinks) points at, and that a stale projection
# silently drains with retired agents, superseded hooks and already-fixed bugs.
# This gate makes currency ENFORCEABLE at the one irreversible governed action.
#
# WHAT IT IS AND IS NOT. A guard against ACCIDENTAL staleness, not an adversarial
# boundary. It compares against the LOCAL refs/remotes/origin/<default> and never
# fetches; that ref can be moved by anyone who can write the repository
# (`git update-ref`, a local `git fetch . X:refs/remotes/origin/main`,
# symbolic-ref on origin/HEAD, init.defaultBranch). queue.sh fetches before it
# lands, so the real merge target is still right — a moved ref fools this gate,
# not the merge.
#
# WHAT IS JUDGED (AB#698 / REQ-710):
#   * the PROJECTION SOURCE is derived from this hook's own resolved path by
#     STRUCTURE: it must end in /home/hooks/gate-runtime-currency.sh, the prefix is
#     the source, and git must agree that prefix is a checkout's top. A git
#     directory planted further down (<src>/home/.git) cannot move it;
#   * the repositories judged are BOTH the one the queue.sh token lives in and the
#     one the command's cwd is in — queue.sh merges its cwd's repository
#     (_queue_repo_root), so the token alone judged the wrong repo when the harness
#     queue was run from a target worktree. Each one that is a harness checkout
#     (hook_is_harness: this gate's file on its default branch) must be current;
#     an unresolvable queue.sh token with a harness cwd is a refusal;
#   * the judgment is hook_runtime_currency (lib.sh), shared with the drain's
#     resume preflight. It EXECUTES NOTHING from either repository — no install.sh,
#     no git hook, filter, fsmonitor or other config-named command: the hook runs
#     outside the sandbox and the source can be the very tree the agent edits.
#     Rendered-settings drift and the other `install.sh --check` invariants are
#     outside it; the drain preflight still runs --check.
#
# Scope: the integrate (merge-to-main) call only — the irreversible step, and a rare
# one. It is NOT wired to claim_item: a claim is reversible.
#
# THE BYPASS (AB#698 / REQ-711) is a single-use authorization FILE the Operator
# creates in their own terminal — never an environment variable (an inline
# `CLAUDE_GATE_OVERRIDE=1 cmd` never reaches a hook, and is not honoured here):
#   {"gate":"runtime-currency","repo":"<toplevel>","reason":"<non-empty>",
#    "expires":"YYYY-MM-DDTHH:MM:SSZ"}                  ($HOME/.claude/gate-override.json)
#   * CONSUMED ON FIRST SIGHT: on ANY integrate — stale or current, honoured or
#     not, symlink or regular file — it is renamed away (rename never follows a
#     symlink) and deleted, and that is logged (best-effort: only an HONOURED
#     bypass requires its record — see below). So an authorization created while
#     the runtime was current cannot linger and cover a later stale merge.
#   * honoured only when, read from the claimed file: it is a regular file of at
#     most 4 KB, the gate matches, "repo" is the repository being merged, the
#     reason is non-empty, the expiry is in the future and at most 30 minutes
#     ahead — AND the command is exactly ONE simple integrate (no separator, no
#     loop or conditional keyword, no command or process substitution), so one
#     authorization admits one integrate invocation. That invocation may still
#     land every entry queued at the time; the queue, not this gate, decides that;
#   * honouring REQUIRES the record: the override is written to the gate log with
#     hook_log_event_checked and refused if it cannot be verified there;
#   * an honoured bypass answers permissionDecision "ask" with the Operator's
#     reason, so a human confirms the merge whatever spelling of integrate it uses.
#
# WHO CAN CREATE IT. The agent is kept from writing it by:
#   1. permissions.deny Write/Edit(//**/.claude/gate-override.json), plus a
#      symlink-resolving check in gate-tracked-edit.sh — the file tools;
#   2. the OS sandbox: sandbox.filesystem.allowWrite grants nothing under
#      ~/.claude except the evidence log;
#   3. the guard below: any Bash command naming `gate-override` is refused.
# RESIDUAL (stated, not hidden): layer 3 is a text scan. Shell expansion
# (`gate-o{verride,}`, a variable assembled in pieces) and nested interpreters
# (`python -c` building the name) defeat it — the AB#649 class. And a Bash call
# that runs OUTSIDE the sandbox — approved by the Operator, or by the auto-mode
# classifier — meets only that scan, since permissions.allow includes Bash(*).
# DEFERRED: AB#720 scopes that; this gate cannot.
# BLIND SPOT: an integrate hidden in `bash -c '…'`, `eval`, a shell function or
# an alias is not detected at all, so it is not gated — DEFERRED: AB#649.
# ALSO OUT OF SCOPE HERE — DEFERRED: AB#721: rendered-settings drift at merge
# time; a stall watchdog for this hook; BASH_ENV / ENV / PATH / GIT_* prefixes
# on the integrate command; surfacing `override-unused` in /retro; a count guard
# and a cmp on the sandbox allowWrite list; tamper-evidence wording for the log.
#
# Contract (Claude Code PreToolUse):
#   stdin  — {"tool_name":"Bash","tool_input":{"command":"…"},"cwd":"…"}
#   exit 0 — allow: stdout EMPTY (normal permission flow) or, for an honoured
#            bypass, a permissionDecision "ask";
#   exit 2 — deny, with the reason on stderr.

set -uo pipefail

HOOK_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091  # sibling helper, resolved at runtime
. "$HOOK_DIR/lib.sh"

HOOK_NAME='gate-runtime-currency'
OVERRIDE_GATE='runtime-currency'
OVERRIDE_MAX_SECS=1800
OVERRIDE_MAX_BYTES=4096
OVERRIDE_FILE="${HOME:-}/.claude/gate-override.json"

input="$(cat)"

hook_require_jq "$HOOK_NAME" || exit 0

cmd="$(hook_json_str "$input" '.tool_input.command')"
[ -n "$cmd" ] || exit 0

# The command runs in the Bash tool's live cwd (which a prior `cd` may have moved),
# carried as .cwd — not the hook process's own $PWD.
cwd="$(hook_json_str "$input" '.cwd')"
[ -n "$cwd" ] && [ -d "$cwd" ] || cwd="$PWD"

# PARSING: the whole command goes through hook_tokenize (lib.sh) exactly once —
# quote-aware, so `bash "scripts/forge/queue.sh" integrate` and
# `bash scripts/forge/queue.sh integrate` are recognised identically.
hook_tokenize "$cmd"
tokens=( ${HOOK_TOKENS[@]+"${HOOK_TOKENS[@]}"} )

# --- 1. the agent may not touch the override file -----------------------------
# Refuse any command whose text — raw, or quote-removed token by token (so
# `gate-over"ride"` is the same word) — contains `gate-override`, in any letter
# case (the default macOS filesystem is case-insensitive: Gate-Override.json IS
# the file). Deliberately broad: reads, searches and prose mentions are refused
# too, because every narrower rule was evaded (an unspaced `open('…')`, a token
# that merely starts with the name). What it cannot see is in the header.
_lc="$(printf '%s\n' "$cmd" ${tokens[@]+"${tokens[@]}"} | tr '[:upper:]' '[:lower:]')"
case "$_lc" in
  *gate-override*)
    reason="a Bash command naming the runtime-currency override file — only the Operator creates that authorization, in their own terminal, never the agent (AB#698)"
    hook_log_event deny "$HOOK_NAME" "$cwd" "$OVERRIDE_FILE" "$reason" "$cmd"
    cat >&2 <<EOF
BLOCKED: $reason

The bypass of the runtime-currency gate is an Operator decision. It does not
become one because the agent wrote the file. If a bypass is warranted, stop and
ask the Operator; they create it themselves, outside this session.

(This refuses ANY command containing that name, reads and searches included.
To search code for it, use a pattern that is not the literal name, e.g.
'gate-overr[i]de'; for a commit message naming it, use git commit -F <file>.)
EOF
    exit 2
    ;;
esac

# --- 2. is this the merge-to-main call? ---------------------------------------
# A `queue.sh` command token (basename queue.sh) whose first POSITIONAL argument
# (flags skipped) is `integrate`, before any command separator. Every such call
# is counted: the override honours exactly one.
#
# Matching runs on NORMALISED tokens: leading `(`/`{` and trailing `)`/`}` are
# stripped, so `(cd X && bash scripts/forge/queue.sh integrate)` and
# `{ bash scripts/forge/queue.sh integrate; }` are recognised. (A token that is
# only brackets normalises to empty.) An integrate hidden inside `bash -c '…'`,
# `eval`, a function or an alias is NOT seen at all — DEFERRED: AB#649.
ntok=()
for _t in ${tokens[@]+"${tokens[@]}"}; do
  while :; do case "$_t" in '('*|'{'*) _t="${_t#?}" ;; *) break ;; esac; done
  while :; do case "$_t" in *')'|*'}') _t="${_t%?}" ;; *) break ;; esac; done
  ntok+=("$_t")
done

_integrates=0
_qtok=""
_qidx=-1
_n=${#ntok[@]}
_i=0
while [ "$_i" -lt "$_n" ]; do
  case "${ntok[$_i]}" in
    */queue.sh|queue.sh)
      _j=$((_i + 1))
      while [ "$_j" -lt "$_n" ]; do
        case "${tokens[$_j]}" in
          '&&'|'||'|';'|'|'|'&') break ;;   # end of this sub-command
        esac
        case "${ntok[$_j]}" in
          -*) _j=$((_j + 1)); continue ;;    # skip flags/options
          integrate)
            _integrates=$((_integrates + 1))
            if [ -z "$_qtok" ]; then _qtok="${ntok[$_i]}"; _qidx=$_i; fi
            break ;;
          *) break ;;                         # first positional is not `integrate`
        esac
      done
      ;;
  esac
  _i=$((_i + 1))
done

[ "$_integrates" -gt 0 ] || exit 0   # not a merge-to-main call — nothing to gate

# --- 3. the repositories: the queue.sh token's AND the cwd's ------------------
# Resolved by git path lookup only; no code from either is executed. A token the
# hook cannot resolve to a real directory (`~/…` is expanded; `$VAR/…` cannot
# be) is remembered: with a harness cwd it is a refusal, never a pass.
#
# _resolve_dir <word> <base> — the directory a shell word names, or non-zero when
# the hook cannot know it (an expansion, a nonexistent path, a relative name a
# CDPATH in the hook's environment could redirect).
# shellcheck disable=SC2088  # a LITERAL leading ~ in the word is what is matched
_resolve_dir() {
  local w="$1" b="$2" d
  case "$w" in
    *'$'*|*'`'*|*'*'*|*'?'*|*'['*) return 1 ;;
    '~')   d="${HOME:-}" ;;
    '~/'*) d="${HOME:-}/${w#\~/}" ;;
    /*)    d="$w" ;;
    ./*|../*|.|..) d="$b/$w" ;;
    *)     [ -z "${CDPATH:-}" ] || return 1
           d="$b/$w" ;;
  esac
  [ -n "$d" ] && [ -d "$d" ] || return 1
  printf '%s' "$d"
}

# CD-LIKE CONSTRUCTS (AB#698 review round 3, finding 1). A `cd`/`pushd` before
# the integrate moves the directory queue.sh runs in — and so the repository it
# merges. It is FOLLOWED only when its effect provably reaches the integrate:
#   * it is in plain command position: the first word, or right after `&&`, `;`
#     or `&`, or right after an opening `(`/`{` (stripped as above);
#   * the separator after its argument is `&&` — not `;` or `||` (the integrate
#     would also run when the cd FAILED, in the old directory), `|` or `&` (the
#     cd runs in a subshell);
#   * it is not inside a `( … )`/`{ … }` group that closes before the integrate;
#   * it has at most one argument and that resolves (see _resolve_dir); `cd`
#     alone means a real $HOME.
# Anything else — `popd`, `pushd` with no argument, an option (`-`, `--`, `-P`,
# `-L`, …) or stack entry (`+N`), two arguments (zsh `cd old new`), an expansion, or a cd after `if`/`then`/`do`/`!`/`time`, a NAME=VALUE
# prefix, `builtin`/`command`/`exec`, a pipe or `||` — leaves the merged
# repository unknown, and the integrate is REFUSED UNCONDITIONALLY: an integrate
# never needs a cd the hook cannot follow.
eff="$cwd"
cd_unresolved=""
depth=0
cd_depth=-1
_k=0
while [ "$_k" -lt "$_qidx" ]; do
  _raw="${tokens[$_k]}"
  _w="${ntok[$_k]}"
  # brackets opening BEFORE this word (whitespace-free tokens only: a quoted
  # argument such as "fix (x)" is not shell syntax)
  _open=0; _close=0
  case "$_raw" in
    *[[:space:]]*) ;;
    *)
      _r="$_raw"
      while :; do case "$_r" in '('*|'{'*) _r="${_r#?}"; _open=$((_open + 1)) ;; *) break ;; esac; done
      while :; do case "$_r" in *')'|*'}') _r="${_r%?}"; _close=$((_close + 1)) ;; *) break ;; esac; done
      ;;
  esac
  depth=$((depth + _open))
  case "$_w" in
    cd|pushd|popd)
      _prev=';'
      if [ "$_open" -eq 0 ] && [ "$_k" -gt 0 ]; then
        _prev="${tokens[$((_k - 1))]}"
        [ -z "${ntok[$((_k - 1))]}" ] && _prev='('    # a bracket-only token
      fi
      # the separator that ends this cd's simple command, and its argument
      _a=""; _nargs=0; _next=""
      _m=$((_k + 1))
      while [ "$_m" -lt "$_n" ]; do
        case "${tokens[$_m]}" in
          '&&'|'||'|';'|'|'|'&') _next="${tokens[$_m]}"; break ;;
        esac
        if [ -n "${ntok[$_m]}" ]; then
          _nargs=$((_nargs + 1))
          [ "$_nargs" -eq 1 ] && _a="${ntok[$_m]}"
        fi
        _m=$((_m + 1))
      done
      _why=""
      case "$_prev" in '&&'|';'|'&'|'(') ;; *) _why="a $_w outside a plain command position" ;; esac
      case "$_next" in '&&') ;; *) [ -n "$_why" ] || _why="a $_w whose effect does not reach the integrate (followed by '${_next:-end}')" ;; esac
      if [ -z "$_why" ]; then
        if [ "$_w" = popd ]; then
          _why="popd (the directory stack is unknown)"
        elif [ "$_nargs" -eq 0 ]; then
          if [ "$_w" = pushd ]; then _why="pushd with no argument"; else _a='~'; fi
        fi
      fi
      if [ -z "$_why" ]; then
        case "$_a" in -*|+*) _why="$_w $_a" ;; esac
        [ "$_nargs" -le 1 ] || _why="$_w with $_nargs arguments"
      fi
      if [ -z "$_why" ]; then
        if _d="$(_resolve_dir "$_a" "$eff")"; then
          eff="$_d"; cd_depth=$depth
        else
          _why="$_w $_a"
        fi
      fi
      if [ -n "$_why" ] && [ -z "$cd_unresolved" ]; then cd_unresolved="$_why"; fi
      ;;
  esac
  depth=$((depth - _close))
  # a group holding a followed cd closed before the integrate: its cd is undone
  if [ "$cd_depth" -gt 0 ] && [ "$depth" -lt "$cd_depth" ] && [ -z "$cd_unresolved" ]; then
    cd_unresolved="a cd inside a ( ) or { } group that closes before the integrate"
  fi
  _k=$((_k + 1))
done

_qdir=""
case "$_qtok" in
  queue.sh) _qdir="$eff" ;;
  *)        _qdir="$(_resolve_dir "$(dirname -- "$_qtok")" "$eff")" || _qdir="" ;;
esac
tok_top=""
if [ -n "$_qdir" ]; then
  tok_top="$(_hook_git -C "$_qdir" rev-parse --show-toplevel 2>/dev/null)" || tok_top=""
fi
cwd_top="$(_hook_git -C "$eff" rev-parse --show-toplevel 2>/dev/null)" || cwd_top=""

# The repository the queue MERGES is its cwd's (_queue_repo_root); the token's
# only when the cwd is not in a repository at all.
merge_top="${cwd_top:-$tok_top}"
[ -n "$cd_unresolved" ] && merge_top=""

judged=()
for _r in "$tok_top" "$cwd_top"; do
  [ -n "$_r" ] || continue
  case " ${judged[*]+${judged[*]}} " in *" $_r "*) continue ;; esac
  hook_is_harness "$_r" && judged+=("$_r")
done
unresolved=""
if [ -n "$cd_unresolved" ]; then
  # UNCONDITIONAL — whatever the cwd or the token: the merged repository is unknown.
  unresolved="runtime currency could not be determined: the command changes directory before integrating in a way the hook cannot follow ($cd_unresolved)"
elif [ -z "$tok_top" ] && [ -n "$cwd_top" ] && hook_is_harness "$cwd_top"; then
  unresolved="runtime currency could not be determined: the queue.sh path '$_qtok' does not resolve to a repository"
fi

# --- 4 + 5. the projection source, and the judgment -----------------------------
verdict=0
judgment=""
src=""
if [ "${#judged[@]}" -gt 0 ] || [ -n "$unresolved" ]; then
  _self="$(hook_abs_path "${BASH_SOURCE[0]}")" || _self=""
  case "$_self" in
    */"$HOOK_HARNESS_MARKER") src="${_self%/"$HOOK_HARNESS_MARKER"}" ;;
  esac
  if [ -n "$src" ]; then
    _t="$(_hook_git -C "$src" rev-parse --show-toplevel 2>/dev/null)" || _t=""
    [ "$_t" = "$src" ] || src=""
  fi
  if [ -z "$src" ]; then
    verdict=2
    judgment="runtime currency could not be determined: this hook (${_self:-unresolved}) is not <checkout>/$HOOK_HARNESS_MARKER of a git checkout, so its projection source is unknown"
  else
    for _r in ${judged[@]+"${judged[@]}"}; do
      hook_runtime_currency "$src" "$_r"
      _v=$?
      if [ "$_v" -ne 0 ]; then
        judgment="$judgment${judgment:+ ; }$HOOK_CURRENCY_REASON"
        [ "$_v" -gt "$verdict" ] && verdict=$_v
      fi
    done
  fi
  if [ -n "$unresolved" ]; then
    judgment="$unresolved${judgment:+ ; }$judgment"
    verdict=2
  fi
fi

# --- 6. the Operator's single-use authorization -------------------------------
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

# _simple_integrate — is the command exactly ONE simple `queue.sh integrate`?
# Leading NAME=VALUE assignments and a `bash`/`sh` launcher are allowed; any
# separator, loop or conditional keyword, or command/process substitution is not.
_simple_integrate() {
  local t k=0
  [ "$_integrates" -eq 1 ] || return 1
  # shellcheck disable=SC2016  # literal $( and backtick are what is matched
  case "$cmd" in *'$('*|*'`'*|*'<('*|*'>('*) return 1 ;; esac
  for t in ${tokens[@]+"${tokens[@]}"}; do
    case "$t" in
      '&&'|'||'|';'|'|'|'&') return 1 ;;
      'for'|'while'|'until'|'if'|'then'|'else'|'elif'|'fi'|'do'|'done') return 1 ;;
      'case'|'esac'|'select'|'function') return 1 ;;
      '{'|'}'|'('|')'|'!'|eval|exec|xargs|source|.|time|coproc) return 1 ;;
    esac
  done
  while [ "$k" -lt "$_qidx" ]; do
    case "${tokens[$k]}" in
      [A-Za-z_]*=*) ;;
      bash|sh|/bin/bash|/bin/sh|/usr/bin/bash) [ $((k + 1)) -eq "$_qidx" ] || return 1 ;;
      *) return 1 ;;
    esac
    k=$((k + 1))
  done
  return 0
}

# _consume_override — on ANY integrate: claim whatever sits at the override path
# by rename (never follows a symlink; of two concurrent integrations only one
# rename succeeds), judge it ONLY from the claimed entry, delete it. Sets
# ov_status none|ok|refused, ov_why, ov_reason.
ov_status=none
ov_why=""
ov_reason=""
_consume_override() {
  local f="$OVERRIDE_FILE" claimed gate repo expires exp now size want
  [ -n "${HOME:-}" ] || return 0
  [ -e "$f" ] || [ -L "$f" ] || return 0
  ov_status=refused
  claimed="$f.claimed.$$"
  if ! mv -f "$f" "$claimed" 2>/dev/null; then
    ov_why="override file could not be consumed"
    return 0
  fi
  if [ -L "$claimed" ] || [ ! -f "$claimed" ]; then
    # A symlink is unlinked, not followed; a FIFO or socket is never opened (it
    # could hang the hook); a directory cannot be unlinked and is left behind
    # under the claimed name. Either way the authorization is refused.
    rm -f "$claimed" 2>/dev/null
    ov_why="override file is not a regular file"
    return 0
  fi
  size="$(wc -c <"$claimed" 2>/dev/null | tr -d ' ')"
  case "$size" in ''|*[!0-9]*) size=$((OVERRIDE_MAX_BYTES + 1)) ;; esac
  if [ "$size" -gt "$OVERRIDE_MAX_BYTES" ]; then
    rm -f "$claimed" 2>/dev/null
    ov_why="override file is larger than $OVERRIDE_MAX_BYTES bytes"
    return 0
  fi
  if ! gate="$(jq -r 'if type == "object" then (.gate // "") else "" end' "$claimed" 2>/dev/null)"; then
    rm -f "$claimed" 2>/dev/null
    ov_why="override file is malformed (not valid JSON)"
    return 0
  fi
  repo="$(jq -r '.repo | if type == "string" then . else "" end' "$claimed" 2>/dev/null)" || repo=""
  ov_reason="$(jq -r '.reason | if type == "string" then . else "" end' "$claimed" 2>/dev/null)" || ov_reason=""
  expires="$(jq -r '.expires | if type == "string" then . else "" end' "$claimed" 2>/dev/null)" || expires=""
  rm -f "$claimed" 2>/dev/null
  if [ "$gate" != "$OVERRIDE_GATE" ]; then
    ov_why="override file is for gate '${gate:-<none>}', not '$OVERRIDE_GATE'"
    return 0
  fi
  if [ -z "$repo" ]; then
    ov_why="override file names no \"repo\""
    return 0
  fi
  want="$(hook_abs_path "$merge_top" 2>/dev/null)" || want="$merge_top"
  repo="$(hook_abs_path "$repo" 2>/dev/null)" || repo=""
  if [ -z "$merge_top" ] || [ "$repo" != "$want" ]; then
    ov_why="override file is for repo '$repo', not the repo being merged ('${merge_top:-<none>}')"
    return 0
  fi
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
  if ! _simple_integrate; then
    ov_why="an authorization covers exactly ONE simple integrate command (no separators, loops, conditionals or substitutions)"
    return 0
  fi
  ov_status=ok
}
_consume_override

_log_path="${merge_top:-${src:-$cwd}}"

if [ "$verdict" -eq 0 ]; then
  # Current: nothing to bypass. A present authorization was still consumed, so
  # it cannot linger into a later stale merge — say so.
  if [ "$ov_status" != none ]; then
    hook_log_event override-unused "$HOOK_NAME" "${src:-$cwd}" "$_log_path" \
      "repo $_log_path: authorization consumed unused (runtime current${ov_why:+; $ov_why})" "$cmd"
  fi
  exit 0
fi

if [ "$ov_status" = ok ]; then
  if hook_log_event_checked override "$HOOK_NAME" "${src:-$cwd}" "$_log_path" \
       "repo $_log_path: operator override: $ov_reason | bypassed: $judgment" "$cmd"; then
    echo "NOTE: runtime-currency refusal bypassed ONCE by the Operator's authorization ($ov_reason); it is consumed." >&2
    jq -nc --arg r "Runtime-currency refusal bypassed by the Operator's single-use authorization for $_log_path: $ov_reason — confirm this merge." \
      '{hookSpecificOutput:{hookEventName:"PreToolUse", permissionDecision:"ask", permissionDecisionReason:$r}}'
    exit 0
  fi
  ov_status=refused
  ov_why="the bypass could not be recorded in the gate log, and an unrecorded bypass is not honoured"
fi

# The override verdict goes FIRST: the log caps a field at HOOK_LOG_FIELD_MAX, and
# the judgment (absolute paths) is the long part. Best-effort: this refusal
# stands whether or not the record lands.
reason="$judgment"
[ "$ov_status" = refused ] && reason="[override refused: $ov_why] $judgment"
hook_log_event deny "$HOOK_NAME" "${src:-$cwd}" "$_log_path" "$reason" "$cmd"

_src_shown="${src:-<unresolved>}"
_repo_shown="${merge_top:-<the repository being merged>}"
cat >&2 <<EOF
BLOCKED: refusing to merge onto the default branch — $reason

The runtime in effect is projected from: $_src_shown
Bring that checkout level with its default branch (commit or discard what is
uncommitted there, fast-forward it), re-project, and retry:

  git -C "$_src_shown" status
  bash "$_src_shown/scripts/install.sh"           # re-projects hooks/agents/skills/settings
  bash "$_src_shown/scripts/install.sh" --check   # expect exit 0

(This judges the LOCAL origin/<default> ref, offline: it catches a runtime left
behind by accident, not a deliberately moved ref; queue.sh fetches before it lands.)

A bypass is the OPERATOR's decision, made outside the agent: in their own
terminal they create a single-use authorization for this repository, valid for
at most 30 minutes. It is consumed by the next integrate of any kind, admits one
simple integrate command, and is recorded with its reason:

  jq -n --arg repo "$_repo_shown" --arg r "<why this merge may proceed>" \\
    '{gate:"runtime-currency", repo:\$repo, reason:\$r, expires:((now+900)|strftime("%Y-%m-%dT%H:%M:%SZ"))}' \\
    > ~/.claude/gate-override.json

An inline CLAUDE_GATE_OVERRIDE=1 is not honoured by this gate.
EOF
exit 2
