#!/usr/bin/env bash
# PreToolUse guard (Bash): refuse the merge-to-main action — `queue.sh integrate` —
# while the INSTALLED runtime does not match the release declared for the machine
# (AB#1041 / REQ-1032; before that it was judged against the merged repository's
# default branch, AB#629, AB#698).
#
# Why this exists: AB#620 established that the harness in effect is whatever the
# runtime projection (~/.claude symlinks) points at. The Operator chooses which
# release that is, and when, so a runtime OLDER than the default branch is
# deliberate and is no refusal. What must not merge is a runtime that is not the
# release it claims to be. This gate makes that ENFORCEABLE at the one
# irreversible governed action.
#
# WHAT IT IS AND IS NOT. A guard against a runtime that was changed, half
# installed or never rolled out, not an adversarial boundary. The gate that runs
# is the installed one, so it belongs to the release it judges: whoever can change
# the installed hook decides its verdict. Keeping sessions from changing it, and
# telling when it was changed, is AB#1039's (the store's deny rules, the sandbox,
# `install.sh --check`). And a hook that cannot start refuses nothing: when the
# store's `current` is gone while ~/.claude/hooks still leads through it, the
# platform runs no gate at all (docs/security.md).
#
# WHAT IS JUDGED:
#   * the RELEASE is found from this hook's own resolved path by STRUCTURE: it must
#     end in /home/hooks/gate-runtime-currency.sh, and the prefix must be
#     <store>/releases/<tag>, the release the store's `current` names. The runtime
#     matches when every link install.sh projects leads into it and its content is
#     what its manifest records;
#   * BARE SHAPE ONLY. A detected integrate is allowed only when the WHOLE
#     command is `[PREFIX=VALUE …] [bash|sh] <path>/queue.sh integrate
#     [args]` — no separators, pipes, background, groups, substitutions,
#     comments, line continuations, cd/pushd/popd or command wrappers (env -C,
#     exec, …). A PREFIX may only be one of the queue's INERT tuning settings —
#     FORGE_QUEUE_CONTAINMENT, FORGE_QUEUE_MAX_BATCH, FORGE_QUEUE_LOCK_TRIES —
#     none of which, AS A PREFIX, moves the merged repository, the forge target
#     or the gate that runs — a claim about these prefixes only, not about the
#     forge configuration they run under (DEFERRED: AB#726) —
#     (FORGE_QUEUE_CONTAINMENT can weaken the gate's isolation, which
#     queue.sh validates, announces and records), with no `$` or backtick in its
#     value. Every other name is refused: GIT_*, BASH_ENV, ENV, PATH, HOME,
#     CDPATH, IFS, LD_*/DYLD_*, and the steering FORGE_* settings (FORGE_CONFIG,
#     FORGE_REMOTE, FORGE_PLATFORM, FORGE_GITHUB_*, FORGE_AZDO_*,
#     FORGE_QUEUE_GATE*, FORGE_QUEUE_MERGE_BUILDER, FORGE_QUEUE_STATE,
#     FORGE_QUEUE_REPO, FORGE_QUEUE_BASE*). EVERY integrate the gate allows
#     answers permissionDecision "ask" (naming any prefix as name=value, and
#     flagging a containment that weakens gate isolation): the settings'
#     permissions.ask entries match on the literal command's prefix, which an
#     inline PREFIX=, a launcher or an absolute path changes.
#     The hook does NOT follow `cd`: a shell tokenizer cannot do so faithfully
#     (subshells, groups, `&`, `cd lnk && cd ..` resolving logically), so any
#     other shape is refused with "integrate must run as its own command, from
#     the repository directory (cd in a separate Bash call)" — and no Operator
#     authorization applies to that refusal;
#   * the repository judged is the SESSION CWD's (queue.sh merges the repository
#     of the directory it runs in, _queue_repo_root). The queue.sh path is resolved
#     against that cwd, without CDPATH or expansion, and must lie in the same
#     repository; otherwise the command is refused. If that repository is a
#     harness checkout (hook_is_harness: this gate's file on its default branch),
#     or git cannot tell that it is none, the runtime must match its declared
#     release, wherever that branch is. For any other repository nothing is
#     compared: a bare integrate there is only confirmed;
#   * the judgment is hook_runtime_currency (lib.sh), shared with the drain's
#     resume preflight; its comparison of the release with its manifest is the one
#     install.sh verifies a release with. It EXECUTES NOTHING from the release or
#     the repository — no install.sh, no git hook, filter, fsmonitor, transport or
#     other config-named command (_hook_git, lib.sh, which also says what that
#     rests on for an old git): the hook runs outside the sandbox, and the
#     repository is the very tree the agent edits. It is offline, and writes
#     nothing. Whether origin still publishes the release,
#     rendered-settings drift and the other `install.sh --check` invariants are
#     outside it; the drain preflight still runs --check;
#   * a release tag newer than the one in effect, among the repository's LOCAL
#     tags, is announced in the confirmation. It never changes the verdict.
#
# Scope: the integrate (merge-to-main) call only — the irreversible step, and a rare
# one. It is NOT wired to claim_item: a claim is reversible.
#
# THE BYPASS (AB#698 / REQ-711) is a single-use authorization FILE the Operator
# creates in their own terminal — never an environment variable (an inline
# `CLAUDE_GATE_OVERRIDE=1 cmd` never reaches a hook, and is not honoured here):
#   {"gate":"runtime-currency","repo":"<toplevel>","reason":"<non-empty>",
#    "expires":"YYYY-MM-DDTHH:MM:SSZ"}                  ($HOME/.claude/gate-override.json)
#   * CONSUMED ON FIRST SIGHT: on any real integrate INVOCATION (a word ending
#     in queue.sh, in command position, IMMEDIATELY followed by the word
#     `integrate`; a mere mention — a grep,
#     a commit message — never consumes it) — matching or not, honoured or
#     not, symlink or regular file — it is renamed away (rename never follows a
#     symlink) and deleted, and that is logged (best-effort: only an HONOURED
#     bypass requires its record — see below). So an authorization created while
#     the runtime matched cannot linger and cover a later merge that is refused.
#     It is consumed BEFORE the runtime is judged, so a judgment cut off by the
#     deadline has spent it too, and that refusal says so. Such an invocation
#     leaves it only when it is refused before that point: no jq that runs or reads
#     the call, a tr that failed, a command that names this file or is over 16 KB, a
#     deadline or a hang while the command was read or git was asked which
#     repository it is and whether it is a harness checkout; or when the rename
#     itself fails or hangs. No message or record then calls it consumed;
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
#   1. permissions.deny Edit(//**/.claude/gate-override.json) — one Edit rule
#      covers every file-editing tool, Write and MultiEdit included — plus a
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
# COST BOUND: a hook the harness kills on its timeout lets the command through,
# so the work is bounded BEFORE tokenizing: any command whose text (quotes,
# backslashes and newlines removed, by one external pass) never spells `queue`
# is dropped, and one that does and is over 16 KB is refused ("split it"). Below that
# cap every loop is linear on /bin/bash 3.2 and bash 5 alike, with a deadline
# that denies; the comparison with the release runs under what is left of it, and
# one that is not done by then is refused. A path that never spells the letters —
# an ANSI-C `$'\x71…'` path, a glob such as `q*.sh` — passes the pre-filter
# unseen (DEFERRED: AB#649).
# BLIND SPOT: an integrate hidden in `bash -c '…'`, `eval`, a shell function or
# an alias, reached through shell expansion or globbing INSIDE the queue.sh path
# word (`que?e.sh`, `queue.s[h]`, `queue.$X`, `$'…\x2esh'`), or run through
# `find -exec/-execdir` or `parallel`, is not detected at all, so it is not
# gated — DEFERRED: AB#649.
# ALSO OUT OF SCOPE HERE — DEFERRED: AB#721: rendered-settings drift at merge
# time; surfacing `override-unused` in /retro; a
# count guard and a cmp on the sandbox allowWrite list; tamper-evidence wording
# for the log. (Environment prefixes on the integrate are NOT deferred: only the
# three inert queue settings are accepted — see _simple_integrate.)
#
# WITHOUT A jq THAT RUNS this gate fails CLOSED for the merge, and only for it
# (AB#1041; gate-tracked-edit.sh does since AB#986). The call cannot be parsed
# then, so its raw text decides, in plain bash (_raw_may_integrate): a call whose
# text may hold the merge, a mere mention included, is refused, naming jq. Every
# other command is allowed with hook_require_jq's warning and `fault` record, so
# the scan for the override file's name (layer 3 above) does not run either. The
# Operator's authorization cannot be read without jq: it admits nothing, and is
# not consumed.
# SUPERVISED: a call whose raw text may hold the merge is judged in a child of
# this hook, and the hook waits for it no longer than the deadline and a few
# seconds. A tool that hangs part-way (jq, git) therefore ends in a refusal,
# whichever call it was; so does a child that ends without a verdict. What hung is
# killed, and what it had started too where pgrep finds it.
# A TOOL THAT FAILS IS NOT AN ANSWER: on such a call, one that fails or is missing
# on the way to "this is not the merge" or "this is no harness repository" is a
# refusal, or the runtime is judged. Any other call is allowed then, as before.
# The hook reads its input and finds lib.sh with bash alone.
#
# Contract (Claude Code PreToolUse):
#   stdin  — {"tool_name":"Bash","tool_input":{"command":"…"},"cwd":"…"}
#   exit 0 — allow: stdout EMPTY (normal permission flow) or, for an integrate,
#            a permissionDecision "ask";
#   exit 2 — deny, with the reason on stderr.

set -uo pipefail

case "${BASH_SOURCE[0]}" in */*) HOOK_DIR="${BASH_SOURCE[0]%/*}" ;; *) HOOK_DIR=. ;; esac
# shellcheck disable=SC1091  # sibling helper, resolved at runtime
. "$HOOK_DIR/lib.sh"

HOOK_NAME='gate-runtime-currency'
OVERRIDE_GATE='runtime-currency'
OVERRIDE_MAX_SECS=1800
OVERRIDE_MAX_BYTES=4096
OVERRIDE_FILE="${HOME:-}/.claude/gate-override.json"

# A deadline that fails CLOSED: past it, deny rather than risk being killed by the
# harness's hook timeout (a killed hook lets the command through). Checked after
# detection, before and inside every long loop. The environment can only make it
# shorter, and the clock (bash takes a SECONDS from there too) starts here: with
# the seconds _supervise adds it must stay under the 60 the platform gives a hook.
case "${HOOK_DEADLINE_SECS:-}" in [1-9]|[12][0-9]|30) ;; *) HOOK_DEADLINE_SECS=30 ;; esac
SECONDS=0

# _tell — print stdin on stderr, without cat: a refusal says why on any PATH.
_tell() {
  local t
  IFS= read -r -d '' t
  printf '%s' "$t" >&2
}

# --- 0. might the call hold the merge at all? Then judge it supervised ----------
# _raw_may_integrate <the hook's input> — could this JSON text hold the merge? In
# plain bash, since it must answer without jq. It reads the WHOLE input, so a
# mention in any field counts, and it is wider than the detection in 2 below:
#   * `queue.sh` followed anywhere later by `integrate`, or with an `xargs`
#     anywhere, or with an expansion or a glob in the word after it; in any letter
#     case, with any quotes, backslashes and newlines between the letters;
#   * each character plain or as its JSON \u00XX escape.
# Blind where 2 is (DEFERRED: AB#649).
_raw_may_integrate() {
  local LC_ALL=C in="$1" z ws word dyn queue integrate xargs
  local q='([qQ]|\\u00[57]1)' u='([uU]|\\u00[57]5)' e='([eE]|\\u00[46]5)'
  local s='([sS]|\\u00[57]3)' h='([hH]|\\u00[46]8)' i='([iI]|\\u00[46]9)'
  local n='([nN]|\\u00[46][eE])' t='([tT]|\\u00[57]4)' g='([gG]|\\u00[46]7)'
  local r='([rR]|\\u00[57]2)' a='([aA]|\\u00[46]1)' x='([xX]|\\u00[57]8)'
  local dot='(\.|\\u002[eE])'
  # What the shell drops inside a word, as JSON spells it: ' " \ and a newline.
  z="('|"'\\["\\n]|\\u00(2[27]|5[cC]|0[aA]))*'
  ws='( |\\[tnr]|\\u00(20|0[9aAdD]))'
  word='([^ "\;|&]|\\[^tnr])*'
  dyn='([$`*?[{]|\\u00(24|60|2[aA]|3[fF]|[57][bB]))'
  queue="$q$z$u$z$e$z$u$z$e$z$dot$z$s$z$h"
  [[ "$in" =~ $queue ]] || return 1
  integrate="$queue.*$i$z$n$z$t$z$e$z$g$z$r$z$a$z$t$z$e"
  [[ "$in" =~ $integrate ]] && return 0
  xargs="$x$z$a$z$r$z$g$z$s"
  [[ "$in" =~ $xargs ]] && return 0
  dyn="$queue($z$ws)+$word$dyn"
  [[ "$in" =~ $dyn ]]
}

# _log_unjudged <reason> — the record of a refusal below, given up on after a few
# seconds: what hung may be a tool or a log this needs too.
_log_unjudged() {
  local _
  IFS= read -r -t 3 _ < <(exec 2>/dev/null; hook_log_raw_event deny "$HOOK_NAME" "$1" "$PWD" "" </dev/null; echo) \
    || _end "$!"
}

# _refuse_unread <why> — the refusal of a call that may be the merge and cannot
# be read, because jq does not run. It needs no jq itself, and leaves the
# Operator's authorization alone.
_refuse_unread() {
  _log_unjudged "jq does not run, and the call may hold the merge onto the default branch — failing closed (AB#1041)"
  _tell <<EOF
BLOCKED: refusing what may be a merge onto the default branch — $1.

Without jq this gate cannot read the command, nor tell whether the installed
runtime matches its declared release. Install jq, or start the session from a
shell whose PATH includes one that runs, then retry.

It goes by the raw text of the call here, so a mere MENTION of the merge command
is refused too: use git commit -F <file>, or a pattern like queue[.]sh.

An Operator's authorization cannot be read without jq either: it admits nothing
here, and one that is present was not consumed.
EOF
  exit 2
}

# _refuse_unfinished <why> — the refusal of a judgment that began and could not
# be completed. Needs no jq.
_refuse_unfinished() {
  local left="No Operator's authorization is left: one that was present has been consumed."
  if [ -e "$OVERRIDE_FILE" ] || [ -L "$OVERRIDE_FILE" ]; then
    left="An Operator's authorization is present and was not consumed."
  fi
  _log_unjudged "the judgment of a call that may hold the merge onto the default branch could not be completed — failing closed (AB#1041)"
  _tell <<EOF
BLOCKED: refusing what may be a merge onto the default branch — $1.

Check that jq, git, tr and the sha256 tool on the session's PATH run, then retry.
$left
EOF
  exit 2
}

# _end <pid> — end a child that is given up on, and all it started, as far as
# pgrep tells. It is stopped first, so that it neither starts more nor goes on
# with the failure of what is killed under it. A pgrep that hangs is ended itself.
_end() {
  local p kids=""
  kill -STOP "$1" 2>/dev/null || return 0
  IFS= read -r -d '' -t 2 kids < <(exec 2>/dev/null; exec pgrep -P "$1" </dev/null) || kill -9 "$!" 2>/dev/null
  kill -9 "$1" 2>/dev/null
  for p in $kids; do _end "$p"; done
}

# _supervise — judge the call in a child of this hook (--judge), pass on what it
# says, and exit: 0 only when it said 0. Its stdout, stderr and status come back
# NUL-terminated over one pipe. The platform may wait for this hook's output to
# close, so nothing started here holds it open: a child whose answer is read runs
# with stderr dropped for the whole of it (exec), not for the last command alone.
# The child has the same deadline, with its own message; the seconds on top are
# for a child that a tool keeps from reaching it. That child is killed: it would
# go on when the tool returns, and spend an authorization or write a record after
# the refusal. Its process id is the first thing it sends.
SUPERVISE_GRACE_SECS=5
JQ_PROBE_SECS=10
_supervise() {
  local pid="" out="" err="" rc="" left=$JQ_PROBE_SECS ok="" why
  [ "$left" -le "$HOOK_DEADLINE_SECS" ] || left=$HOOK_DEADLINE_SECS
  IFS= read -r -t "$left" ok < <(exec 2>/dev/null; hook_jq_runs </dev/null && echo runs)
  pid=$!
  if [ "$ok" != runs ]; then
    why="$(hook_jq_cause)"
    if [ "$SECONDS" -ge "$left" ]; then
      _end "$pid"
      why="the jq at $(type -P jq) did not answer within ${left}s"
    fi
    _refuse_unread "$why"
  fi
  pid="" left=$((HOOK_DEADLINE_SECS + SUPERVISE_GRACE_SECS - SECONDS))
  if ! {
    IFS= read -r -d '' -t "$left" pid && IFS= read -r -d '' -t "$left" out \
      && IFS= read -r -d '' -t "$left" err && IFS= read -r -d '' -t "$left" rc
  } < <(
    exec 2>/dev/null
    {
      err="$(printf '%s' "$input" | "$BASH" "${BASH_SOURCE[0]}" --judge "$SECONDS" 2>&1 >&3 3>&-)"
      rc=$?
    } 3>&1
    printf '\0%s\0%s\0' "$err" "$rc"
  ); then
    case "$pid" in ''|*[!0-9]*) ;; *) _end "$pid" ;; esac
    _refuse_unfinished "the integrate could not be judged within ${HOOK_DEADLINE_SECS}s: a tool the gate runs, such as jq or git, did not answer"
  fi
  case "$rc" in
    0|2) ;;
    *) _refuse_unfinished "the gate ended without a verdict (status $rc)" ;;
  esac
  [ -z "$err" ] || printf '%s\n' "$err" >&2
  printf '%s' "$out"
  exit "$rc"
}

# The whole of stdin, less any NUL, as $(cat) would read it.
input="" _part=""
while IFS= read -r -d '' _part; do input+="$_part"; done
input+="$_part"

supervised=0
if [ "${1:-}" = --judge ]; then
  supervised=1
  SECONDS="${2:-0}"
  printf '%s\0' "$$"
elif _raw_may_integrate "$input"; then
  _supervise
else
  hook_require_jq "$HOOK_NAME" || exit 0
fi

cmd="$(hook_json_str "$input" '.tool_input.command')"
if [ -z "$cmd" ]; then
  # The text may hold the merge, and no command was read from it.
  [ "$supervised" -eq 0 ] || _refuse_unread "jq read no command from the tool call"
  exit 0
fi

# The command runs in the Bash tool's live cwd (which a prior `cd` may have moved),
# carried as .cwd — not the hook process's own $PWD.
if ! cwd="$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null)" && [ "$supervised" -eq 1 ]; then
  _refuse_unread "jq could not read the directory the command runs in"
fi
[ -n "$cwd" ] && [ -d "$cwd" ] || cwd="$PWD"

ov_status=none         # what _consume_override found: none, ok or refused
ov_claimed=0           # 1 once it took the file away
_deadline_refuse() {
  local spent=""
  if [ "$ov_claimed" -eq 1 ]; then
    spent=" An Operator's authorization was present and has been consumed."
  elif [ "$ov_status" != none ]; then
    spent=" An Operator's authorization was present and could not be consumed."
  fi
  hook_log_event deny "$HOOK_NAME" "$cwd" "$cwd" "the integrate could not be judged within ${HOOK_DEADLINE_SECS}s — refused rather than let a timeout pass it.$spent" "$cmd"
  echo "BLOCKED: the integrate could not be judged within ${HOOK_DEADLINE_SECS}s; refused (a hook that times out would let it through). Run it as its own short command.$spent" >&2
  exit 2
}
_deadline_check() {
  if [ "$SECONDS" -ge "$HOOK_DEADLINE_SECS" ]; then _deadline_refuse; fi
}

# _bounded <function> [args…] — the first line the function prints, in _line, or a
# refusal when it has printed none by the deadline: a child that hangs cannot hold
# the hook until the harness kills it. The function runs in a child of its own,
# with nothing on its stdin and its stderr dropped (_supervise says why), and a
# late one is ended. Returns 1, _line empty, when the function ended without a
# whole line.
_line=""
_bounded() {
  _deadline_check
  _line=""
  IFS= read -r -t $((HOOK_DEADLINE_SECS - SECONDS)) _line < <(exec 2>/dev/null; "$@" </dev/null) && return 0
  _line=""
  [ "$SECONDS" -lt "$HOOK_DEADLINE_SECS" ] || _end "$!"
  _deadline_check
  return 1
}

# _has <text> <ERE> — bytes, whatever the locale: a text that is not valid UTF-8
# would match nothing.
_has() { local LC_ALL=C; [[ "$1" =~ $2 ]]; }

# The command's text with every quote, backslash and newline removed: ONE external
# O(n) pass (bash's own replacement is quadratic on 3.2). The dot added at its end
# shows that the pass went through; without it nothing is known about the text.
_stripped="$(printf '%s.' "$cmd" | tr -d '\047\042\134\n' 2>/dev/null)" || _stripped=""
case "$_stripped" in
  *.) _stripped="${_stripped%.}" ;;
  *)
    [ "$supervised" -eq 0 ] || _refuse_unfinished "tr, which the gate reads the command with, did not run"
    exit 0 ;;
esac

# --- 1. the agent may not touch the override file -----------------------------
# Refuse any command whose text, with every quote, backslash and newline removed
# (so `gate-over"ride"` and a backslash-newline inside the word are the same
# word), contains `gate-override`, in any letter case (the default macOS
# filesystem is case-insensitive: Gate-Override.json IS the file). Deliberately
# broad: reads, searches and prose mentions are refused too, because every
# narrower rule was evaded (an unspaced `open('…')`, a token that merely starts
# with the name). No tokenizing. What it cannot see is in the header.
if _has "$_stripped" '[Gg][Aa][Tt][Ee]-[Oo][Vv][Ee][Rr][Rr][Ii][Dd][Ee]'; then
  reason="a Bash command naming the runtime-currency override file — only the Operator creates that authorization, in their own terminal, never the agent (AB#698)"
  hook_log_event deny "$HOOK_NAME" "$cwd" "$OVERRIDE_FILE" "$reason" "$cmd"
  _tell <<EOF
BLOCKED: $reason

The bypass of the runtime-currency gate is an Operator decision. It does not
become one because the agent wrote the file. If a bypass is warranted, stop and
ask the Operator; they create it themselves, outside this session.

(This refuses ANY command containing that name, reads and searches included.
To search code for it, use a pattern that is not the literal name, e.g.
'gate-overr[i]de'; for a commit message naming it, use git commit -F <file>.)
EOF
  exit 2
fi

# --- PRE-FILTER: bound the work before any tokenizing ---------------------------
# A hook the harness kills on its timeout lets the command through, and the
# tokenizer's cost grows with the command. So look for the letters `queue`, in any
# case, in the text without its quotes, backslashes and newlines first.
#   * absent  -> not an integrate: exit 0 without tokenizing. An integrate whose
#     path never spells those letters literally — an ANSI-C `$'\x71…'` path, a
#     glob such as `q*.sh` — is the documented path-word residual
#     (DEFERRED: AB#649), not something this filter could see anyway;
#   * present and the command is over 16 KB -> REFUSED: a command mentioning
#     queue.sh is never large enough to need judging slowly; split it.
HOOK_MAX_QUEUE_CMD_BYTES=16384
_has "$_stripped" '[Qq][Uu][Ee][Uu][Ee]' || exit 0
_bytes="$(LC_ALL=C; printf '%s' "${#cmd}")"
if [ "$_bytes" -gt "$HOOK_MAX_QUEUE_CMD_BYTES" ]; then
  hook_log_event deny "$HOOK_NAME" "$cwd" "$cwd" "a command mentioning queue.sh over 16 KB ($_bytes bytes) is refused; split it" ""
  echo "BLOCKED: a command mentioning queue.sh over 16 KB ($_bytes bytes) is refused; split it. Run any integrate as its own short command." >&2
  exit 2
fi

# PARSING: the whole command goes through hook_tokenize (lib.sh) exactly once —
# quote-aware, so `bash "scripts/forge/queue.sh" integrate` and
# `bash scripts/forge/queue.sh integrate` are recognised identically.
hook_tokenize "$cmd"
tokens=( ${HOOK_TOKENS[@]+"${HOOK_TOKENS[@]}"} )

# --- 2. might this be the merge-to-main call? ---------------------------------
# Detection is deliberately BROAD: a command that might integrate either has the
# bare shape below or is refused. Over-detecting costs a refusal; under-detecting
# costs the gate. Matching ignores letter case (the default macOS filesystem
# makes QUEUE.sh the same file). A command counts when
#   * its raw text, its quote-removed words, or its text with every quote,
#     backslash and newline removed contain `queue.sh` followed later by
#     `integrate` — which also catches a backslash-newline anywhere (even inside
#     the path word), a `bash -c "…"` string, a `$( … )` or backticks, and a
#     second integrate; or
#   * a word ending in queue.sh IN COMMAND POSITION has a verb slot assembled at
#     run time: an expansion (`$V`, `$'…'`), a backtick, a glob or `{}` there, or
#     no verb at all with an `xargs` in the command to supply one. (Outside
#     command position — `cp queue.sh $X/`, `shellcheck queue.sh *.sh` — a `$` or
#     glob after it is just an argument.)
# COMMAND POSITION: the first word; after a separator; after a list-starting
# keyword (then, do, else, elif, if, while, until, !, time, {, ( ) or a `case`
# arm's `pat)`; after NAME=VALUE words; and after a launcher or wrapper — bash,
# sh, xargs, nohup, env, command, exec, nice, sudo, caffeinate, timeout, coproc —
# together with its flags, a short flag's argument (`nice -n 5`, `env -C dir`)
# and a numeric argument (`timeout 5`).
# NOT seen (DEFERRED: AB#649): an integrate reached through a name that is not a
# literal queue.sh word — a symlink, alias, function, an `eval` of assembled
# text, shell expansion or globbing INSIDE the path word (`que?e.sh`,
# `queue.s[h]`, `queue.$X`, `$'…\x2esh'`), `find -exec/-execdir`, `parallel`.
#
# COST: below the 16 KB cap, linear on every bash, /bin/bash 3.2 included — one
# `for` pass over the tokens with lookbehind state (never `${tokens[$i]}`, which
# walks the array from its head on bash 3.2), one regex match over each text, no
# glob with two `*` against the whole command, and the fail-closed deadline inside
# the loop. No external tool: one that fails would read as "not detected".
_QP='[Qq][Uu][Ee][Uu][Ee][.][Ss][Hh]'
_IP='[Ii][Nn][Tt][Ee][Gg][Rr][Aa][Tt][Ee]'
printf -v _joined '%s ' ${tokens[@]+"${tokens[@]}"}
# shellcheck disable=SC2254  # the pattern is the case-insensitive spelling, by design
case "$cmd $_joined $_stripped" in
  *$_QP*) ;;
  *) exit 0 ;;                        # `queue` but never `queue.sh`: not the queue
esac
_detected=0
for _t in "$cmd" "$_joined" "$_stripped"; do
  if _has "$_t" "$_QP.*$_IP"; then _detected=1; fi
done
# ONE forward pass over the tokens. _real: a word ending in queue.sh, IN COMMAND
# POSITION, whose VERY NEXT word is `integrate` — exactly how queue.sh dispatches
# it. Only a real invocation may consume the Operator's authorization; a grep
# (`grep -rn queue.sh integrate`), a commit message, `ls queue.sh && echo
# integrate` never does. The verb slot is judged one token LATER (lookbehind).
_real=0
_xargs=0
_noverb=0
_cp=1          # is the current token in command position?
_launch=0      # inside a launcher/wrapper's own words (flags, args)?
_argnext=0     # the next token is a launcher short flag's argument
_casew=0       # saw `case`, waiting for `in`
_inarms=0      # inside a case's arms
_pq=0          # the previous token was a queue.sh word …
_pq_cp=0       # … in command position
_cnt=0
for _t in ${tokens[@]+"${tokens[@]}"}; do
  _cnt=$((_cnt + 1))
  [ $((_cnt % 1000)) -ne 0 ] || _deadline_check
  # the verb slot of a queue.sh word seen just before
  if [ "$_pq" -eq 1 ]; then
    # shellcheck disable=SC2254
    case "$_t" in $_IP) _detected=1; [ "$_pq_cp" -eq 1 ] && _real=1 ;; esac
    if [ "$_pq_cp" -eq 1 ]; then
      case "$_t" in
        '&&'|'||'|';'|'|'|'&') _noverb=1 ;;
        *'$'*|*'`'*|*'*'*|*'?'*|*'['*|*'{'*) _detected=1 ;;
      esac
    fi
    _pq=0
  fi
  _is_cp=$_cp
  case "$_t" in xargs|*/xargs) _xargs=1 ;; esac
  # shellcheck disable=SC2254
  case "$_t" in *$_QP) _pq=1; _pq_cp=$_is_cp ;; esac
  # where does the NEXT token stand?
  case "$_t" in
    '&&'|'||'|';'|'|'|'&') _cp=1; _launch=0; _argnext=0 ;;
    'then'|'do'|'else'|'elif'|'if'|'while'|'until'|'!'|'time'|'{'|'(')
      _cp=1; _launch=0; _argnext=0 ;;
    'case') _casew=1; _cp=0; _launch=0; _argnext=0 ;;
    'esac') _inarms=0; _cp=0; _launch=0; _argnext=0 ;;
    *)
      if [ "$_casew" -eq 1 ] && [ "$_t" = in ]; then
        _casew=0; _inarms=1; _cp=0
      elif [ "$_inarms" -eq 1 ] && [ "${_t%)}" != "$_t" ]; then
        _cp=1; _launch=0; _argnext=0          # a case arm's `pat)`: its body is a command
      elif [ "$_is_cp" -eq 1 ]; then
        if [ "$_argnext" -eq 1 ]; then
          _argnext=0; _cp=1                   # a launcher short flag's argument
        else
          case "$_t" in
            [A-Za-z_]*=*) _cp=1 ;;
            bash|sh|/bin/bash|/bin/sh|/usr/bin/bash|xargs|*/xargs|nohup|env|*/env|command|exec|nice|sudo|caffeinate|timeout|coproc)
              _cp=1; _launch=1 ;;
            -*)
              if [ "$_launch" -eq 1 ]; then
                _cp=1
                case "$_t" in -?) _argnext=1 ;; esac
              else
                _cp=0
              fi ;;
            [0-9]*) if [ "$_launch" -eq 1 ]; then _cp=1; else _cp=0; fi ;;
            *) _cp=0; _launch=0 ;;
          esac
        fi
      else
        _cp=0; _launch=0; _argnext=0
      fi
      ;;
  esac
done
if [ "$_pq" -eq 1 ] && [ "$_pq_cp" -eq 1 ]; then _noverb=1; fi
[ "$_noverb" -eq 1 ] && [ "$_xargs" -eq 1 ] && _detected=1
[ "$_detected" -eq 1 ] || exit 0
_deadline_check

# _simple_integrate — is the WHOLE command exactly one bare
#   [PREFIX=VALUE …] [bash|sh] <path>/queue.sh integrate [args …]
# ? The one parser for "the bare shape": the gate requires it of every detected
# integrate, and the Operator's authorization covers only it. Sets _qtok, and
# _prefixes (the accepted prefixes as name=value, space-separated).
# A PREFIX is allowed only from _INERT_PREFIXES (see the header for why each is
# inert) and only with a value without `$` or backticks.
# Refused: separators (&& || ; | &), a newline (so a backslash-newline), a
# comment (#), $( ) / backticks / <( ) / >( ), groups and brackets, shell
# keywords, cd/pushd/popd and every command-running builtin or wrapper
# (env, command, builtin, exec, eval, source, xargs, time, nohup, sudo, …),
# any launcher flag, a flag between queue.sh and integrate, a second queue.sh
# word or a second `integrate`. Index-free `for` loops only (see COST above).
_qtok=""
_prefixes=""
_INERT_PREFIXES=' FORGE_QUEUE_CONTAINMENT FORGE_QUEUE_MAX_BATCH FORGE_QUEUE_LOCK_TRIES '
_simple_integrate() {
  local t c=0 nq=0 phase=pre name cnt=0
  _prefixes=""
  _qtok=""
  _deadline_check
  # shellcheck disable=SC2016  # literal $( and backtick are what is matched
  case "$cmd" in *'$('*|*'`'*|*'<('*|*'>('*|*'
'*) return 1 ;; esac
  for t in ${tokens[@]+"${tokens[@]}"}; do
    cnt=$((cnt + 1))
    [ $((cnt % 1000)) -ne 0 ] || _deadline_check
    case "$t" in
      '&&'|'||'|';'|'|'|'&') return 1 ;;
      'for'|'while'|'until'|'if'|'then'|'else'|'elif'|'fi'|'do'|'done') return 1 ;;
      'case'|'esac'|'select'|'function'|'!'|'#'*) return 1 ;;
      '('*|'{'*|*')'|*'}') return 1 ;;
      cd|pushd|popd|env|command|builtin|exec|eval|source|.|xargs|time|coproc|nohup|sudo|nice|timeout|caffeinate) return 1 ;;
      integrate) c=$((c + 1)) ;;
    esac
    case "$t" in
      */queue.sh|queue.sh) nq=$((nq + 1)) ;;
      *queue.sh*) return 1 ;;
    esac
  done
  [ "$c" -eq 1 ] && [ "$nq" -eq 1 ] || return 1
  for t in ${tokens[@]+"${tokens[@]}"}; do
    case "$phase" in
      pre)
        case "$t" in
          */queue.sh|queue.sh) _qtok="$t"; phase=q ;;
          bash|sh|/bin/bash|/bin/sh|/usr/bin/bash) phase=launched ;;
          *=*)
            # Only the queue's inert tuning settings. Every other name — GIT_*,
            # BASH_ENV, ENV, PATH, HOME, CDPATH, SHELLOPTS, BASHOPTS, IFS, LD_*,
            # DYLD_*, and the steering FORGE_* settings — can change which
            # repository queue.sh merges, where it lands, or which gate it runs.
            # And no expansion in the value.
            name="${t%%=*}"
            case "$_INERT_PREFIXES" in *" $name "*) ;; *) return 1 ;; esac
            case "${t#*=}" in *'$'*|*'`'*) return 1 ;; esac
            _prefixes="$_prefixes${_prefixes:+ }$t"
            ;;
          *) return 1 ;;
        esac ;;
      launched)
        case "$t" in */queue.sh|queue.sh) _qtok="$t"; phase=q ;; *) return 1 ;; esac ;;
      q)
        # `integrate` is the VERY NEXT word, exactly as queue.sh dispatches it: a
        # flag in between (`queue.sh -x integrate`) is not the bare shape.
        [ "$t" = integrate ] || return 1
        phase=args ;;
      args) ;;
    esac
  done
  [ "$phase" = args ]
}

# --- 3. the repository: the session cwd's, and the queue.sh path must be in it -
# queue.sh merges the repository of the directory it runs in (_queue_repo_root),
# and in the bare shape that is the session cwd from the hook input — the hook
# no longer follows `cd` at all (a shell tokenizer cannot do so faithfully:
# subshells, groups, backgrounding, `cd lnk && cd ..` resolving logically, …).
# The queue.sh path is resolved against that cwd WITHOUT CDPATH and without any
# expansion; a path that does not resolve, or that lies in a different
# repository than the cwd, is refused.
STRUCT_FIX="integrate must run as its own command, from the repository directory (cd in a separate Bash call)"
shape_why=""
merge_top="$(_hook_git -C "$cwd" rev-parse --show-toplevel 2>/dev/null)" || merge_top=""
if ! _simple_integrate; then
  shape_why="this command is not a bare queue.sh integrate — $STRUCT_FIX"
else
  # shellcheck disable=SC2088  # a LITERAL leading ~/ in the word is what is matched
  case "$_qtok" in
    *'$'*|*'`'*|*'*'*|*'?'*|*'['*) _qdir="" ;;
    '~/'*) _qdir="${HOME:-}/${_qtok#\~/}"; _qdir="${_qdir%/*}" ;;
    /*)    _qdir="${_qtok%/*}" ;;
    */*)   _qdir="$cwd/${_qtok%/*}" ;;
    *)     _qdir="" ;;                         # a bare `queue.sh`: found via PATH
  esac
  tok_top=""
  if [ -n "$_qdir" ] && [ -d "$_qdir" ]; then
    tok_top="$(_hook_git -C "$_qdir" rev-parse --show-toplevel 2>/dev/null)" || tok_top=""
  fi
  if [ -z "$merge_top" ]; then
    shape_why="the cwd ($(hook_show_text "$cwd")) is not inside a repository — $STRUCT_FIX"
  elif [ -z "$tok_top" ]; then
    shape_why="the queue.sh path '$(hook_show_text "$_qtok")' does not resolve to a repository — $STRUCT_FIX"
  elif [ "$tok_top" != "$merge_top" ]; then
    shape_why="the queue.sh path '$(hook_show_text "$_qtok")' belongs to $(hook_show_text "$tok_top"), not to the cwd's repository $(hook_show_text "$merge_top") — $STRUCT_FIX"
  fi
fi

judged=0
if [ -z "$shape_why" ] && hook_is_harness "$merge_top"; then
  judged=1
fi

# --- 4. the Operator's single-use authorization -------------------------------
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

# _consume_override — on a REAL integrate invocation (_real): claim whatever sits
# at the override path by rename (never follows a symlink; of two concurrent
# integrations only one rename succeeds), judge it ONLY from the claimed entry,
# delete it. Sets ov_status none|ok|refused, ov_why, ov_reason, and
# ov_shape_spent=1 when an otherwise VALID authorization was refused only
# because the command was not the bare shape (so the Operator can be told).
ov_why=""
ov_reason=""
ov_shape_spent=0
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
  ov_claimed=1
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
    ov_shape_spent=1
    return 0
  fi
  ov_status=ok
}
# A mention (a grep, a commit message) is refused below but never consumes it.
[ "$_real" -eq 1 ] && _consume_override

# --- 5. the installed release, and the judgment ---------------------------------
# _judge — hook_runtime_currency's verdict as one line: "<status> <kind> <reason>".
# shellcheck disable=SC2329  # called through _bounded
_judge() {
  local v=0
  hook_runtime_currency "$src" || v=$?
  printf '%s %s %s\n' "$v" "$HOOK_CURRENCY_KIND" "${HOOK_CURRENCY_REASON//$'\n'/ }"
}
# _newer <tag> — the announcement's question, always answered with a line.
# shellcheck disable=SC2329  # called through _bounded
_newer() { printf '%s\n' "$(hook_newer_release "$merge_top" "$1")"; }

verdict=0
judgment=""
kind=""
src=""
if [ -n "$shape_why" ]; then
  verdict=2
  judgment="$shape_why"
elif [ "$judged" -eq 1 ]; then
  _self="$(hook_abs_path "${BASH_SOURCE[0]}")" || _self=""
  case "$_self" in
    */"$HOOK_HARNESS_MARKER") src="${_self%/"$HOOK_HARNESS_MARKER"}" ;;
  esac
  # In this shell too, for the names the messages use: the store and the release.
  [ -z "$src" ] || hook_declared_release "$src" || true
  verdict=2 kind=undetermined
  if [ -z "$src" ]; then
    judgment="whether the installed runtime matches its declared release could not be determined: this hook (${_self:-unresolved}) is not <release>/$HOOK_HARNESS_MARKER, so the release it belongs to is unknown"
  elif ! _bounded _judge; then
    judgment="whether the installed runtime matches its declared release could not be determined: the comparison ended without a verdict"
  else
    case "$_line" in
      '0 matches '*) verdict=0 kind=matches ;;
      '1 differs '*) verdict=1 kind=differs ;;
      '2 undeclared '*) kind=undeclared ;;
    esac
    judgment="${_line#* }" judgment="${judgment#* }"
  fi
fi

_log_path="${merge_top:-${src:-$cwd}}"

if [ -n "$shape_why" ]; then
  # A shape or repository-identity refusal: no authorization can apply, because
  # the hook cannot say which repository the command would merge.
  reason="$shape_why"
  [ "$ov_status" = refused ] && reason="[override refused: $ov_why] $shape_why"
  hook_log_event deny "$HOOK_NAME" "$cwd" "$_log_path" "$reason" "$cmd"
  _tell <<EOF
BLOCKED: refusing the merge onto the default branch — $reason

Run the integrate as its own Bash call, from the repository directory:

  cd <the repository or worktree being merged>

and then, as the next Bash call:

  bash scripts/forge/queue.sh integrate

Nothing else in that second call: no &&, ;, |, &, ( ) or { } groups, \$( ) or
backticks, comments or line continuations. A bash/sh launcher is fine, and so
are the inert prefixes${_INERT_PREFIXES% } (=value, no \$ in it;
they trigger a confirmation prompt). No other environment prefix is accepted.
(No Operator authorization applies to this refusal.)

If you are only MENTIONING it (a search, a message), not running it: use
git commit -F <file>, or a pattern like queue[.]sh.
EOF
  if [ "$ov_shape_spent" -eq 1 ]; then
    _tell <<EOF

NOTE for the Operator: a VALID runtime-currency authorization was present and
has been CONSUMED by this refused command (it covers one bare integrate only).
Create a new one after the integrate is re-run as its own command.
EOF
  fi
  exit 2
fi

# _ask_json <reason> — the answer that asks the human; 1 when jq wrote none.
_ask_json() {
  local a
  a="$(jq -nc --arg r "$1" \
    '{hookSpecificOutput:{hookEventName:"PreToolUse", permissionDecision:"ask", permissionDecisionReason:$r}}' 2>/dev/null)" \
    && [ -n "$a" ] && printf '%s' "$a"
}

if [ "$verdict" -eq 0 ]; then
  # Nothing to bypass. A present authorization was still consumed, so it cannot
  # linger into a later merge that is refused — say so, or that it could not be.
  if [ "$ov_status" != none ]; then
    _spent="authorization consumed unused"
    [ "$ov_claimed" -eq 1 ] || _spent="authorization unused and NOT consumed"
    hook_log_event override-unused "$HOOK_NAME" "${src:-$cwd}" "$_log_path" \
      "repo $_log_path: $_spent (runtime current${ov_why:+; $ov_why})" "$cmd"
  fi
  # EVERY allowed integrate asks the human here, so the confirmation no longer
  # depends on the settings' permissions.ask entries matching the literal
  # command (they match on its prefix, and launchers, paths and inert prefixes
  # all change it).
  _deadline_check
  _ask="Merge onto the default branch: queue.sh integrate for $(hook_show_text "$_log_path")"
  _news=""
  if [ "$judged" -eq 1 ]; then
    # Named only where it was judged: elsewhere nothing was compared.
    _news=" Harness release in effect: $HOOK_RELEASE."
    if _bounded _newer "$HOOK_RELEASE" && [ -n "$_line" ]; then
      _news="$_news A newer release, $_line, is tagged in this repository; it is not in effect until you roll it out."
    fi
  fi
  if [ -n "$_prefixes" ]; then
    _ask="$_ask, with $_prefixes"
    case " $_prefixes " in
      *" FORGE_QUEUE_CONTAINMENT=none "*|*" FORGE_QUEUE_CONTAINMENT=throwaway-home "*)
        _ask="$_ask (weakens gate isolation)" ;;
    esac
  fi
  # Empty output would be an allowance nobody was asked about.
  _answer="$(_ask_json "$_ask — confirm this merge.$_news")" \
    || _refuse_unfinished "jq could not write the confirmation it needs"
  printf '%s\n' "$_answer"
  exit 0
fi

if [ "$ov_status" = ok ] && ! _answer="$(_ask_json "Runtime-currency refusal bypassed by the Operator's single-use authorization for $(hook_show_text "$_log_path"): $ov_reason — confirm this merge.")"; then
  ov_status=refused
  ov_why="jq could not write the confirmation the bypass needs"
fi
if [ "$ov_status" = ok ]; then
  if hook_log_event_checked override "$HOOK_NAME" "${src:-$cwd}" "$_log_path" \
       "repo $_log_path: operator override: $ov_reason | bypassed: $judgment" "$cmd"; then
    echo "NOTE: runtime-currency refusal bypassed ONCE by the Operator's authorization ($ov_reason); it is consumed." >&2
    printf '%s\n' "$_answer"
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

# _shell_word <path> — <path> as a word to paste into a shell. One under $HOME is
# spelled ~/…, the spelling the settings' permission rules list (install.sh's
# shell_path).
_shell_word() {
  local home="${HOME%/}"
  case "$1" in
    "${home:-/dev/null}"/?*) printf '%s/%q' '~' "${1#"$home"/}" ;;
    *) printf '%q' "$1" ;;
  esac
}
# _installer_whole <release dir> — a line when the files that installer runs of its
# own copy before it has verified anything (itself and what it sources) are what
# the release's manifest records; none when one is not, or that cannot be told.
# shellcheck disable=SC2329  # called through _bounded
_installer_whole() {
  local f d want got
  hook_release_hasher || return 1
  for f in scripts/install.sh home/hooks/lib.sh home/hooks/jq-neutral.sh; do
    d="$1/$f"
    while [ "$d" != "$1" ]; do
      [ ! -L "$d" ] || return 1
      d="${d%/*}"
    done
    want="$(jq -r --arg p "$f" '[.files[] | select(.path == $p) | .sha256] | join(" ")' "$1/$HOOK_RELEASE_MANIFEST")" || return 1
    [ -n "$want" ] || [ -e "$1/$f" ] || continue      # neither released nor there
    got="$("${HOOK_RELEASE_HASHER[@]}" <"$1/$f")" || return 1
    [ "${got%% *}" = "$want" ] || return 1
  done
  echo whole
}
# The installer to name: the store's own copy, through `current` as documented;
# where that leads nowhere, the one beside this hook: the installed release's, or,
# before the first rollout, that of the clone the runtime is projected from.
# The default store is named as documented, however $HOME is spelled.
# A store's copy that is not known to be the released one is not named: whoever
# follows this message would run it outside the sandbox. A fresh clone's is then.
_store="$HOOK_RELEASE_STORE"
[ -z "$_store" ] || [ ! "${HOME:-}/.claude-harness" -ef "$_store" ] || _store="$HOME/.claude-harness"
_installer=""
for _f in "${_store:+$_store/current}" "$src"; do
  [ -n "$_f" ] && [ -f "$_f/scripts/install.sh" ] || continue
  if [ -z "$_store" ] || _bounded _installer_whole "$_f"; then
    _installer="bash $(_shell_word "$_f/scripts/install.sh")"
  fi
  break
done
_fresh="bash path/to/fresh-clone/scripts/install.sh"

{
  printf 'BLOCKED: refusing to merge onto the default branch — %s\n\n' "$reason"
  if [ -z "$_installer" ]; then
    printf 'Do not run the installer in the release store: it, or a file it runs, is changed or\n'
    printf 'missing, or that cannot be told, and it would run outside the sandbox. Clone the\n'
    printf "harness afresh from its origin and use that clone's installer (the OPERATOR's step,\n"
    printf "in a terminal, never the agent's).\n\n"
  fi
  case "$kind${_installer:+ named}" in
    undeclared*)
      # The newest release tagged here, for the Operator to choose or not.
      _tag="<tag>"
      if _bounded _newer v0.0.0 && [ -n "$_line" ]; then _tag="$_line"; fi
      printf 'No release of the harness is in effect on this machine. Roll one out (the\n'
      printf "OPERATOR's step, in a terminal, never the agent's), then retry:\n\n"
      if [ -z "$HOOK_RELEASE_STORE" ]; then
        printf '  %s --set-origin <url>\n' "${_installer:-$_fresh}"
        printf '  %s --release %s\n\n' "${_installer:-$_fresh}" "$_tag"
        printf 'The first is needed once per machine: it pins where releases come from.\n'
      else
        printf '  %s --release %s\n' "${_installer:-$_fresh}" "$_tag"
      fi
      ;;
    differs|undetermined)
      printf 'Roll out another release with it, then this one again, which exports it afresh, and\n'
      printf 'retry:\n\n'
      printf '  %s --release <another tag>\n  %s --release %s\n' "$_fresh" "$_fresh" "${HOOK_RELEASE:-<tag>}"
      ;;
    differs*)
      printf 'What is installed is not what was rolled out. See everything that differs (it\n'
      printf 'changes nothing that is installed; an agent runs it outside the sandbox):\n\n'
      printf '  %s --check\n\n' "$_installer"
      printf "Then repair it (the OPERATOR's step, in a terminal, never the agent's) and retry:\n\n"
      printf '  %s\n\n' "$_installer"
      printf 'A repair puts the links and the settings back. It refuses a release whose own\n'
      printf 'copy in the store was changed: roll out another release, then this one again,\n'
      printf 'which exports it afresh:\n\n'
      printf '  %s --release <tag>\n' "$_installer"
      ;;
    *)
      printf 'Whether the runtime is the release it claims to be cannot be told. See why (it\n'
      printf 'changes nothing that is installed; an agent runs it outside the sandbox):\n\n'
      printf '  %s --check\n\n' "$_installer"
      printf "Then repair it, or roll out a release (the OPERATOR's steps, in a terminal, never\n"
      printf "the agent's), and retry:\n\n"
      printf '  %s\n  %s --release <tag>\n' "$_installer" "$_installer"
      ;;
  esac
} >&2
_tell <<EOF

(This compares the installed files with the release's own manifest, offline. A
runtime older than the default branch is no reason for it to refuse.)

A bypass is the OPERATOR's decision, made outside the agent: in their own
terminal they create a single-use authorization for this repository, valid for
at most 30 minutes. It is consumed by the next integrate of any kind, admits one
simple integrate command, and is recorded with its reason:

  jq -n --arg repo $(_shell_word "$merge_top") --arg r "<why this merge may proceed>" \\
    '{gate:"runtime-currency", repo:\$repo, reason:\$r, expires:((now+900)|strftime("%Y-%m-%dT%H:%M:%SZ"))}' \\
    > ~/.claude/gate-override.json

An inline CLAUDE_GATE_OVERRIDE=1 is not honoured by this gate.
EOF
exit 2
