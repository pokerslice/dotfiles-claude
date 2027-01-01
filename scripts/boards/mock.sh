#!/usr/bin/env bash
# mock.sh — reference board adapter. File-backed, offline, credential-free.
#
# @port-adapter: mock
# @port-contract: 1.2.0
# @auth-capability: user-session
# @auth-least-authority: write access to $MOCK_BOARD_STATE (default .claude/mock-board.json) and nothing else; makes no network call
# @auth-fallback-var: none
# @failure-vocabulary: strict
#
# This is the contract's reference target (docs/board-port.md). It exists so
# that conformance is runnable with no credentials, no network and no live
# board, and — because its whole state is one inspectable JSON file — so that
# "the operation was PERFORMED" can be verified by observation instead of taken
# on trust. It is the only adapter where the suite can prove the difference
# between doing the work and reporting that the work was done.
#
# State: $MOCK_BOARD_STATE, default .claude/mock-board.json at the project
# toplevel (git-ignored via .claude/*). It carries both the items and a `board`
# block describing what the board is provisioned with, so a deficient board is
# a fixture rather than a thought experiment (see check-board-readiness.sh).
# A fresh board hosts every item type and state the process profile declares;
# a board an older adapter provisioned is upgraded additively on read (AB#738).
#
# Authority (REQ-524): the ambient identity is the invoking OS user, and the
# authority is that user's write access to the state path. No credential is read
# from configuration or environment, nothing is prompted for, and when the state
# path cannot be written the adapter announces no-write mode and mutates
# nothing. BOARD_DRY_RUN=1 forces that mode.
#
# Outcome vocabulary: strict — 0 PERFORMED, 1 DECLINED, 2 UNSUPPORTED, 3 FAILED.
set -euo pipefail
# Every jq here runs without the user's ~/.jq (AB#1054): see home/hooks/jq-neutral.sh.
# shellcheck source=/dev/null
[ ! -f "$(dirname -- "${BASH_SOURCE[0]}")/../../home/hooks/jq-neutral.sh" ] \
  || . "$(dirname -- "${BASH_SOURCE[0]}")/../../home/hooks/jq-neutral.sh"

_MOCK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
if ! source "${_MOCK_DIR}/load-process.sh"; then
  echo "ERROR: Failed to load board process profile" >&2
  exit 1
fi

# shellcheck source=/dev/null
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/resolve-runner-id.sh"   # durable RUNNER_ID (AB#595)
# shellcheck source=/dev/null
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/sanitize-untrusted-text.sh"   # get_comments sanitizes untrusted comment prose (AB#628)

# Every RETURN trap in this adapter clears itself: trap '…; trap - RETURN' RETURN.
# bash keeps a RETURN trap set after the function that set it returns, so a
# plain one runs again as each calling function returns, and it replaces the
# caller's own RETURN trap (AB#989). _mock_unlock is idempotent, but the
# caller's trap is still lost. Self-clearing, it runs once, in its own
# function, on bash 3.2 and 5.

# Resolve the state path once: $MOCK_BOARD_STATE, else .claude/mock-board.json
# at the git toplevel, else in the working directory.
_mock_default_state() {
  local root
  if root="$(git rev-parse --show-toplevel 2>/dev/null)" && [ -n "$root" ]; then
    printf '%s\n' "${root}/.claude/mock-board.json"
  else
    printf '%s\n' "./.claude/mock-board.json"
  fi
}
MOCK_BOARD_STATE="${MOCK_BOARD_STATE:-$(_mock_default_state)}"

# LIVE or DRY-RUN, resolved once per run.
_MOCK_MODE=""
_MOCK_NOAUTH_REASON=""
_MOCK_ANNOUNCED=""

# Every profile name the mock persists into a board, keyed by its role in the
# board-structure declaration. This is the CLOSED role set load-process.sh
# already resolved and validated (WIT_*, STATE_*, the persisted FIELD_* and
# READY_TAG) — never "every string under .workItemTypes / .states", so a key the
# schema does not define cannot put a name on the board.
_MOCK_PROFILE_NAMES="$(jq -cn \
  --arg story "$WIT_STORY" --arg requirement "$WIT_REQUIREMENT" \
  --arg requirementDelivery "$WIT_RD" --arg epic "$WIT_EPIC" \
  --arg feature "$WIT_FEATURE" --arg component "$WIT_COMPONENT" \
  --arg storyReady "$STATE_STORY_READY" --arg storyInProgress "$STATE_STORY_IN_PROGRESS" \
  --arg storyDeployed "$STATE_STORY_DEPLOYED" --arg storyReleased "$STATE_STORY_RELEASED" \
  --arg requirementDraft "$STATE_REQ_DRAFT" --arg requirementReview "$STATE_REQ_REVIEW" \
  --arg requirementApproved "$STATE_REQ_APPROVED" --arg rdUnreleased "$STATE_RD_UNRELEASED" \
  --arg rdReleased "$STATE_RD_RELEASED" --arg rdFailing "$STATE_RD_FAILING" \
  --arg verificationResult "$FIELD_RESULT" --arg verificationMethod "$FIELD_METHOD" \
  --arg verificationDate "$FIELD_DATE" --arg verificationVersion "$FIELD_VERSION" \
  --arg targetComponentId "$FIELD_TARGET_COMPONENT_ID" --arg readyTag "$READY_TAG" \
  '{ workItemTypes: {story: $story, requirement: $requirement,
                     requirementDelivery: $requirementDelivery, epic: $epic,
                     feature: $feature, component: $component},
     states: {storyReady: $storyReady, storyInProgress: $storyInProgress,
              storyDeployed: $storyDeployed, storyReleased: $storyReleased,
              requirementDraft: $requirementDraft, requirementReview: $requirementReview,
              requirementApproved: $requirementApproved, rdUnreleased: $rdUnreleased,
              rdReleased: $rdReleased, rdFailing: $rdFailing},
     fields: {verificationResult: $verificationResult, verificationMethod: $verificationMethod,
              verificationDate: $verificationDate, verificationVersion: $verificationVersion,
              targetComponentId: $targetComponentId},
     readyTag: $readyTag }')" || {
  echo "ERROR: could not read the process profile names from $BOARD_PROCESS_PROFILE_FILE" >&2
  exit 1
}

# Fail closed on a name carrying a control character — C0 (newline, CR, ESC...),
# DEL, C1 (NEL U+0085 among them) or a Unicode line/paragraph separator (U+2028,
# U+2029). Such a name would be written into the board file and echoed raw in
# diagnostics, where it can forge or erase terminal lines. Refused here, before
# any board is read or written, as an unreadable profile is. The refusal shows
# the value with every control code point written as \uXXXX, so the message
# itself carries none of the bytes it refuses.
_mock_bad_role="$(printf '%s' "$_MOCK_PROFILE_NAMES" | jq -r '
  def ctl: . < 32 or (. >= 127 and . <= 159) or . == 8232 or . == 8233;
  def hex4: [(. / 4096 | floor) % 16, (. / 256 | floor) % 16, (. / 16 | floor) % 16, . % 16]
            | map("0123456789abcdef"[.:(. + 1)]) | add;
  def escaped: explode | map(if ctl then "\\u" + hex4 else [.] | implode end) | add // "";
  [ paths(strings) as $p | {role: ($p | join(".")), name: getpath($p)}
    | select(.name | explode | any(ctl)) ]
  | .[0] // empty | "\(.role)\t\(.name | escaped)"')" || _mock_bad_role="unreadable"
if [ -n "$_mock_bad_role" ]; then
  echo "ERROR: process profile role '${_mock_bad_role%%$'\t'*}' names a value containing a control character" >&2
  echo "       (\"${_mock_bad_role#*$'\t'}\", control code points escaped) — refusing to use $BOARD_PROCESS_PROFILE_FILE" >&2
  exit 1
fi
unset _mock_bad_role

# The board vocabulary as {itemTypes, states}: every item-type role and every
# state role, de-duplicated in role order. Built from the whole role set, not a
# hand-picked subset (AB#738: Component and the RD states were missing). Several
# roles may name one state — requirementDraft and requirementReview are both
# "Review" (AB#614) — and the board hosts it once.
_MOCK_PROFILE_VOCAB="$(printf '%s' "$_MOCK_PROFILE_NAMES" | jq -c '
  def uniq_stable: reduce .[] as $x ([]; if any(.[]; . == $x) then . else . + [$x] end);
  { itemTypes: ([.workItemTypes[]] | uniq_stable), states: ([.states[]] | uniq_stable) }')"

# The vocabulary a board provisioned BEFORE AB#738 carries: what the old
# constructor hand-picked. Only a board that holds all of it is upgraded on read
# (see _mock_vocab_missing) — a board missing part of it was built deficient on
# purpose, which is how the readiness check's deficient-board fixtures work.
_MOCK_LEGACY_VOCAB="$(printf '%s' "$_MOCK_PROFILE_NAMES" | jq -c '
  { itemTypes: [.workItemTypes | .story, .requirement, .requirementDelivery, .epic, .feature],
    states: [.states | .storyReady, .storyInProgress, .storyDeployed, .storyReleased,
                       .requirementDraft, .requirementReview, .requirementApproved] }')"

# An empty board, provisioned with every item type and state the process
# profile declares. Fields are the subset the adapters write; the readiness tag
# is the profile's.
_mock_empty_state() {
  jq -n \
    --argjson vocab "$_MOCK_PROFILE_VOCAB" \
    --arg tag "$READY_TAG" \
    --arg fresult "$FIELD_RESULT" --arg fmethod "$FIELD_METHOD" --arg fdate "$FIELD_DATE" \
    --arg fversion "$FIELD_VERSION" --arg fcomponent "$FIELD_TARGET_COMPONENT_ID" \
    '{
       nextId: 1,
       items: {},
       relations: [],
       board: {
         itemTypes: $vocab.itemTypes,
         states: $vocab.states,
         fields: [$fresult, $fmethod, $fdate, $fversion, $fcomponent],
         readyTag: $tag
       }
     }'
}

# _mock_state_writable — can the invoking user write the state path? This IS the
# adapter's identity check: no token, no session, just the ambient OS user's
# authority over the one resource this board lives in.
_mock_state_writable() {
  if [ -e "$MOCK_BOARD_STATE" ]; then
    [ -w "$MOCK_BOARD_STATE" ]
  else
    local dir; dir="$(dirname "$MOCK_BOARD_STATE")"
    if [ -d "$dir" ]; then
      [ -w "$dir" ]
    else
      [ -w "$(dirname "$dir")" ]
    fi
  fi
}

# _mock_resolve_auth — LIVE or announced no-write. Never prompts, never blocks.
_mock_resolve_auth() {
  [ -n "$_MOCK_MODE" ] && return 0
  if [ "${BOARD_DRY_RUN:-}" = "1" ]; then
    _MOCK_MODE="DRY-RUN"
    _MOCK_NOAUTH_REASON="BOARD_DRY_RUN=1 forces no-write mode"
  elif _mock_state_writable; then
    _MOCK_MODE="LIVE"
  else
    _MOCK_MODE="DRY-RUN"
    _MOCK_NOAUTH_REASON="no identity: user '$(id -un 2>/dev/null || echo unknown)' cannot write $MOCK_BOARD_STATE"
  fi
  return 0
}

# _mock_announce_dry_run — say the no-write mode and its reason, once. REQ-524
# clause 5: the run must NAME the mode and give the absence of identity as the
# reason, not merely decline to write.
_mock_announce_dry_run() {
  [ -n "$_MOCK_ANNOUNCED" ] && return 0
  _MOCK_ANNOUNCED=1
  echo "  [DRY-RUN] mock board is in no-write mode — $_MOCK_NOAUTH_REASON"
  echo "  [DRY-RUN] every write below is an intention; the board is unchanged"
}

# _mock_is_dry_run — true in no-write mode, announcing it on the way past.
_mock_is_dry_run() {
  _mock_resolve_auth
  [ "$_MOCK_MODE" = "DRY-RUN" ] || return 1
  _mock_announce_dry_run
  return 0
}

# _mock_read — the state as JSON on stdout, materialising an empty board on
# first use. Reads never require write authority. A board provisioned by an
# older adapter is brought up to the profile's vocabulary on the way past (see
# _mock_upgrade_vocabulary).
_mock_read() {
  if [ -f "$MOCK_BOARD_STATE" ]; then
    if ! jq -e . "$MOCK_BOARD_STATE" >/dev/null 2>&1; then
      echo "  ERROR: mock board state is not valid JSON: $MOCK_BOARD_STATE" >&2
      return 3
    fi
    local cur missing
    cur="$(cat "$MOCK_BOARD_STATE")" || return 3
    missing="$(printf '%s' "$cur" | _mock_vocab_missing)"
    if [ -n "$missing" ]; then
      _mock_upgrade_vocabulary "$cur"
      return $?
    fi
    printf '%s\n' "$cur"
    return 0
  fi
  _mock_empty_state
}

# _mock_vocab_missing < state-json — the profile item types and states the board
# lacks, as {itemTypes, states}; nothing at all when there is nothing to add.
#
# Only a board that already holds the whole pre-AB#738 vocabulary is eligible:
# that is a board an older adapter provisioned, and it lacks the newer roles
# only because nobody added them. A board missing part of THAT vocabulary was
# built deficient on purpose (a readiness-check fixture, or a hand-pruned
# board) and is left exactly as it is, so the readiness check can still name
# what it lacks. A state of the wrong shape is never "repaired" here either:
# it passes through untouched to the checks that already refuse it. That
# includes a file holding anything but exactly ONE JSON object (e.g. two
# concatenated documents): rewriting it would silently drop or reshape data.
_mock_vocab_missing() {
  jq -cs --argjson v "$_MOCK_PROFILE_VOCAB" --argjson l "$_MOCK_LEGACY_VOCAB" '
    if length == 1 and (.[0] | type) == "object" then
      .[0]
      | if (.board | type) == "object"
           and (.board.itemTypes | type) == "array" and (.board.states | type) == "array" then
          if ($l.itemTypes - .board.itemTypes) == [] and ($l.states - .board.states) == [] then
            { itemTypes: ($v.itemTypes - .board.itemTypes), states: ($v.states - .board.states) }
            | select((.itemTypes | length) + (.states | length) > 0)
          else empty end
        else empty end
    else empty end' 2>/dev/null || true
}

# _mock_upgrade_vocabulary — the board on stdout with every missing profile item
# type and state APPENDED to .board.itemTypes / .board.states. Additive only:
# nothing is removed or reordered, and items, relations, nextId and fields are
# not touched. One stderr line names what was added.
#
# Persisted through _mock_write, under the board lock, in LIVE mode only. A
# mutating operation already holds the lock when it reads, so the upgrade joins
# its critical section. A plain read makes ONE attempt at the lock — a read must
# never stall behind a busy or untakeable lock (a read-only directory cannot
# hold one at all) — and on success RE-READS the board under it, so a write that
# landed after the caller's first look is never overwritten by that stale copy.
# If the lock cannot be taken the upgrade is used in memory and retried on the
# next read. In no-write mode (BOARD_DRY_RUN=1, or a state path this user cannot
# write) the upgrade is made in memory only and the file is unchanged: reads
# never require write authority, and no-write mode never writes.
#
# _mock_upgrade_vocabulary <state-json-as-first-read>
_mock_upgrade_vocabulary() {
  local cur="$1" missing next added took="" lock_failed=""
  _mock_resolve_auth
  if [ "$_MOCK_MODE" = "LIVE" ] && [ -z "$_MOCK_LOCK_HELD" ]; then
    if _mock_try_lock; then
      took=1
      # Re-read under the lock: the first look was taken without it.
      cur="$(cat "$MOCK_BOARD_STATE")" || cur=""
    else
      lock_failed=1
    fi
  fi

  if ! printf '%s' "$cur" | jq -e . >/dev/null 2>&1; then
    [ -n "$took" ] && _mock_unlock
    echo "  ERROR: mock board state is not valid JSON: $MOCK_BOARD_STATE" >&2
    return 3
  fi
  missing="$(printf '%s' "$cur" | _mock_vocab_missing)"
  if [ -z "$missing" ]; then
    # Upgraded by someone else between the first look and the lock.
    [ -n "$took" ] && _mock_unlock
    printf '%s\n' "$cur"
    return 0
  fi

  next="$(printf '%s' "$cur" | jq -c --argjson m "$missing" \
    '.board.itemTypes += $m.itemTypes | .board.states += $m.states')" || {
    [ -n "$took" ] && _mock_unlock
    return 3
  }
  # The names are the profile's (refused at load if they carry control
  # characters), but the line is sanitized anyway: it is the one place board
  # vocabulary reaches the operator's terminal on a routine read.
  added="$(sanitize_untrusted_text "$(printf '%s' "$missing" | jq -r '
    [ (if (.itemTypes | length) > 0 then "item types: " + (.itemTypes | join(", ")) else empty end),
      (if (.states | length) > 0 then "states: " + (.states | join(", ")) else empty end) ] | join("; ")')")"

  if [ "$_MOCK_MODE" = "LIVE" ] && [ -n "$_MOCK_LOCK_HELD" ]; then
    if _mock_write "$next"; then
      echo "  INFO: mock board upgraded to the profile's vocabulary — added $added ($MOCK_BOARD_STATE)" >&2
    else
      echo "  WARN: mock board vocabulary upgrade could not be saved; using it in memory only — added $added" >&2
    fi
  elif [ -n "$lock_failed" ]; then
    echo "  INFO: mock board vocabulary upgraded in memory only (could not lock the board; will retry on the next read) — added $added" >&2
  else
    echo "  INFO: mock board vocabulary upgraded in memory only (no-write mode; the file is unchanged) — added $added" >&2
  fi
  [ -n "$took" ] && _mock_unlock
  printf '%s\n' "$next"
}

# -----------------------------------------------------------------------------
# Board lock
#
# Every mutating operation is a read-decide-write cycle over the WHOLE state
# file, so the lock must be held across all three steps, not just the write.
# Taking it inside the write was the original mistake and it was not academic:
# two concurrent claim_item calls both read "unclaimed", both decided they had
# won, and both reported PERFORMED — and two concurrent writes to DIFFERENT
# items silently lost one of them, because the second process rewrote the whole
# board from a snapshot taken before the first one's write.
#
# That matters more here than in any other adapter. The reference adapter is
# the oracle the port's claim semantics are demonstrated against; a mock that
# fakes atomicity teaches every future adapter the wrong lesson.
#
# The lock is a DIRECTORY (portable; no flock on macOS). The holder records its
# pid and acquisition time inside it so a lock left behind by a killed process
# can be taken over instead of wedging the board forever.
#
# mkdir alone is NOT the arbiter (AB#774). It is only exclusive when the mkdir
# implementation is: uutils coreutils (the default /usr/bin/mkdir on Ubuntu
# 26.04, which is what GitHub's ubuntu runner now ships) checks "does it exist?"
# and THEN calls mkdir(2); a caller that loses that race gets EEXIST from the
# kernel and exits 0 anyway. Two processes both "created" the lock and both ran
# the critical section. The arbiter is therefore an exclusive-create of a file
# inside the directory — see _mock_acquire_dir.
# -----------------------------------------------------------------------------

# How long a lock may be held before another process may take it over. A mock
# board operation is a handful of jq calls; anything near this is a dead holder.
MOCK_LOCK_STALE_SECONDS="${MOCK_LOCK_STALE_SECONDS:-30}"
_MOCK_LOCK_HELD=""

# _mock_mtime <path> — modification time in epoch seconds. BSD stat (macOS) and
# GNU stat (CI) spell this differently and neither accepts the other's flag, so
# try both rather than assume a platform.
_mock_mtime() {
  # GNU first: BSD stat rejects -c loudly, but GNU stat ACCEPTS -f %m (filesystem
  # status) and "succeeds" with non-epoch text — so the BSD-first order silently
  # returns garbage on Linux. Validate numeric either way.
  local m
  m="$(stat -c %Y "$1" 2>/dev/null)" || m="$(stat -f %m "$1" 2>/dev/null)" || m=""
  case "$m" in
    ''|*[!0-9]*) echo "" ;;
    *) echo "$m" ;;
  esac
}

# _mock_break_stale_lock <lock-dir> — take over a lock whose holder is gone or
# has held it implausibly long. Returns 0 when it broke one (caller retries).
# The lock is MOVED aside before removal, so only one of several waiters can
# win the takeover — two processes rm -rf'ing the same lock would both then
# "acquire" it.
#
# Staleness is decided from three signals, in order of precision:
#   1. the recorded pid is gone;
#   2. the recorded acquisition time is too old;
#   3. failing both, the lock DIRECTORY's own mtime is too old.
#
# (3) is not a nicety. The metadata is written a moment AFTER mkdir succeeds,
# so a holder killed in that window leaves a lock with no pid and no acquired
# file — and a rule that treats "no metadata" as "being taken right now" would
# call that lock fresh forever. Every later call would spin its full timeout and
# exit 3, permanently, with no way back except deleting the directory by hand.
# The directory's mtime exists from the instant mkdir returns, so there is no
# window it cannot see.
_mock_break_stale_lock() {
  local lock="$1" pid acquired now age dir_mtime
  pid="$(cat "$lock/pid" 2>/dev/null || true)"
  acquired="$(cat "$lock/acquired" 2>/dev/null || true)"
  now="$(date +%s)"

  local stale=""
  if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then
    stale="holder pid $pid is gone"
  elif [ -n "$acquired" ]; then
    age=$((now - acquired))
    if [ "$age" -gt "$MOCK_LOCK_STALE_SECONDS" ]; then
      stale="held for ${age}s (limit ${MOCK_LOCK_STALE_SECONDS}s)"
    fi
  else
    # No metadata: either a lock being taken this instant, or one whose holder
    # died before it could write any. The directory's own age tells them apart.
    dir_mtime="$(_mock_mtime "$lock")"
    if [ -n "$dir_mtime" ]; then
      age=$((now - dir_mtime))
      if [ "$age" -gt "$MOCK_LOCK_STALE_SECONDS" ]; then
        stale="no holder metadata and the lock is ${age}s old (limit ${MOCK_LOCK_STALE_SECONDS}s)"
      fi
    fi
  fi
  [ -n "$stale" ] || return 1

  # DEFERRED: AB#743 — the stale decision above is not re-checked immediately
  # before this move: a holder that finishes and a successor that takes the lock
  # between the two can have the successor's live lock moved aside. The unlock
  # side no longer compounds it (a taken-over holder leaves the successor's lock
  # alone), but the takeover itself is still check-then-act.
  if mv "$lock" "${lock}.stale.$$" 2>/dev/null; then
    rm -rf "${lock}.stale.$$"
    echo "  WARN: took over a stale mock board lock — $stale" >&2
    return 0
  fi
  return 1
}

# _mock_acquire_dir <lock-dir> — ONE attempt to become the sole owner of the
# lock directory. 0 owned · 1 not owned (someone else holds it).
#
# Step 1, mkdir, makes the directory the unit stale-takeover moves aside. Step 2
# decides the winner: `set -C` (noclobber) makes bash's own redirection create
# <lock>/claim with O_CREAT|O_EXCL, which the kernel grants to exactly one
# opener per directory incarnation whatever the mkdir binary did, and which runs
# no external program that could be swapped for a lookalike with weaker
# semantics. A caller whose mkdir "succeeded" only because the implementation
# swallowed EEXIST fails step 2 and is told "not owned", exactly as if mkdir had
# failed. The subshell keeps noclobber from leaking into the caller's shell.
#
# The claim file holds the owner's pid, so _mock_unlock can tell a lock it still
# owns from one that was taken over (or whose pid metadata was never written).
#
# Limits, stated so they are not mistaken for guarantees: O_EXCL applies when
# the name does not exist. noclobber refuses to overwrite an existing REGULAR
# file but is not a defence against a special file or symlink someone planted at
# that name (e.g. a symlink to /dev/null) — the lock directory sits beside the
# board state and its writers are as trusted as the board itself.
#
# When mkdir really created the directory but the claim could not be created,
# the empty directory is removed so it does not linger until the stale-takeover
# age. rmdir only removes an EMPTY directory, so it cannot remove a lock another
# process owns: an owner's directory holds its claim. (Under a mkdir that
# swallows EEXIST, a loser's failed claim means the owner's claim exists, so the
# rmdir fails harmlessly; if the directory was empty after all, the worst case
# is that a would-be owner's claim fails and it simply tries again.)
_mock_acquire_dir() {
  local lock="$1"
  mkdir "$lock" 2>/dev/null || return 1
  ( set -C; printf '%s\n' "$$" >"$lock/claim" ) 2>/dev/null && return 0
  rmdir "$lock" 2>/dev/null || true
  return 1
}

# _mock_lock — take the board lock.
#
# **NOT re-entrant.** Never call a locked helper from a locked operation: the
# early return below hands back "held" without nesting, and the first
# _mock_unlock then releases the lock while the outer operation is still inside
# its critical section. Every mutating operation takes the lock once, at the top
# of its own read-decide-write cycle. A violation shows up loudly rather than
# silently — _mock_write refuses to run without the lock held.
# Exit: 0 held · 3 could not be taken.
_mock_lock() {
  [ -n "$_MOCK_LOCK_HELD" ] && return 0
  local lock dir waited=0
  dir="$(dirname "$MOCK_BOARD_STATE")"
  mkdir -p "$dir" 2>/dev/null || true
  lock="${MOCK_BOARD_STATE}.lock"
  while ! _mock_acquire_dir "$lock"; do
    _mock_break_stale_lock "$lock" && continue
    waited=$((waited + 1))
    if [ "$waited" -gt 400 ]; then
      echo "  ERROR: could not take the mock board lock ($lock)" >&2
      echo "         If no other board operation is running, the lock is wedged:" >&2
      echo "         remove $lock and retry." >&2
      return 3
    fi
    sleep 0.05
  done
  _mock_lock_record "$lock"
}

# _mock_try_lock — ONE attempt at the board lock: no wait, no stale takeover, no
# "wedged" error. For the read path only (the vocabulary upgrade), which must
# never stall; a mutating operation always uses _mock_lock.
# Exit: 0 held · 1 not taken (busy, or the directory cannot hold a lock).
_mock_try_lock() {
  [ -n "$_MOCK_LOCK_HELD" ] && return 0
  local lock="${MOCK_BOARD_STATE}.lock"
  _mock_acquire_dir "$lock" || return 1
  _mock_lock_record "$lock"
}

# _mock_lock_record <lock-dir> — record this process as the holder of a lock it
# just created. Metadata makes takeover precise (exact holder, exact age); the
# directory's own mtime is the backstop when it cannot be written, so a failure
# here degrades the diagnosis rather than wedging the board. Say so instead of
# discarding it.
_mock_lock_record() {
  local lock="$1"
  if ! printf '%s\n' "$$" >"$lock/pid" 2>/dev/null ||
     ! date +%s >"$lock/acquired" 2>/dev/null; then
    echo "  WARN: could not record board-lock holder metadata in $lock" >&2
    echo "        (stale-lock takeover falls back to the lock's own age)" >&2
  fi
  _MOCK_LOCK_HELD="$lock"
  return 0
}

# _mock_unlock — release the board lock if this process still OWNS it.
#
# A holder that stalled past MOCK_LOCK_STALE_SECONDS may have been taken over;
# the directory at the lock path is then its successor's, and deleting it would
# silently end the successor's mutual exclusion. Ownership is read from the
# lock itself:
#   - a pid file naming another process: not ours — remove nothing;
#   - a pid file naming this process: ours;
#   - no pid file (the holder-metadata write failed, see _mock_lock_record — or
#     a successor has not recorded itself yet): the claim file, written with the
#     owner's pid at acquisition, decides. Ours -> release, so a failed metadata
#     write never wedges the lock; anyone else's or absent -> leave it.
# In every case this process stops considering itself the holder.
#
# $$ identifies the PROCESS, not a subshell (bash 3.2 has no BASHPID); that is
# what the lock records, so a subshell unlocking on its parent's behalf is still
# recognised as the owner. The read-then-remove below is itself check-then-act:
# the lock can change hands between the ownership read and the rm. That window is
# the same class as the stale-takeover race (DEFERRED: AB#743).
_mock_unlock() {
  [ -n "$_MOCK_LOCK_HELD" ] || return 0
  local lock="$_MOCK_LOCK_HELD" pid owner mine=""
  _MOCK_LOCK_HELD=""
  pid="$(cat "$lock/pid" 2>/dev/null || true)"
  if [ -n "$pid" ]; then
    [ "$pid" = "$$" ] && mine=1
  else
    owner="$(cat "$lock/claim" 2>/dev/null || true)"
    [ "$owner" = "$$" ] && mine=1
  fi
  if [ -n "$mine" ]; then
    rm -f "$lock/pid" "$lock/acquired" "$lock/claim" 2>/dev/null || true
    rmdir "$lock" 2>/dev/null || true
  fi
  return 0
}

# _mock_write — replace the state. The caller must already hold the lock: the
# decision this write records was made from a read that has to be inside the
# same critical section. Writing is a rename, so a reader never sees a
# half-written board.
_mock_write() {
  local json="$1" tmp
  if [ -z "$_MOCK_LOCK_HELD" ]; then
    echo "  ERROR: internal: _mock_write called without the board lock held" >&2
    return 3
  fi
  tmp="${MOCK_BOARD_STATE}.tmp.$$"
  if printf '%s\n' "$json" >"$tmp" && mv "$tmp" "$MOCK_BOARD_STATE"; then
    return 0
  fi
  rm -f "$tmp"
  echo "  ERROR: could not write mock board state: $MOCK_BOARD_STATE" >&2
  return 3
}

# _mock_item_exists <id>
_mock_item_exists() {
  local id="$1" state
  state="$(_mock_read)" || return 3
  printf '%s' "$state" | jq -e --arg id "$id" '.items[$id] != null' >/dev/null 2>&1
}

# _mock_now — an ISO-8601 UTC timestamp.
_mock_now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# _mock_fields_json <k=v>... — key/value pairs as a JSON object.
_mock_fields_json() {
  local out='{}' pair k v
  for pair in "$@"; do
    case "$pair" in
      *=*) k="${pair%%=*}"; v="${pair#*=}" ;;
      *) echo "  ERROR: field must be key=value, got '$pair'" >&2; return 3 ;;
    esac
    out="$(printf '%s' "$out" | jq -c --arg k "$k" --arg v "$v" '.[$k] = $v')"
  done
  printf '%s' "$out"
}

# _mock_split_fields <fields-json> — separate the field keys every platform
# treats as first-class item properties rather than custom fields, so that
# `--field State=...` / `--field Tags=a,b` behave here as they do on a real
# board. `--field System.Description=<html>` is the same description that
# create_item's --description-html sets (azuredevops PATCHes both onto
# /fields/System.Description), so it is folded into the item's top-level
# .description — the slot get_item's readers use — instead of being parked in
# .fields (AB#680). Emits {state, tags, description, fields}; description is
# null when not supplied.
_mock_split_fields() {
  printf '%s' "$1" | jq -c '
    . as $f
    | (($f["State"] // $f["System.State"]) // null) as $s
    | (($f["Tags"]  // $f["System.Tags"])  // null) as $t
    | { state: $s,
        tags: (if $t == null then null
               else ($t | split(",") | map(sub("^ +";"") | sub(" +$";"")) | map(select(. != ""))) end),
        description: ($f["System.Description"] // null),
        fields: ($f | del(.["State"]) | del(.["System.State"]) | del(.["Tags"]) | del(.["System.Tags"])
                    | del(.["System.Description"])) }'
}

# _mock_need_value <operation> <flag> [value ...] — a two-token flag must have
# its second token. Call as: _mock_need_value <op> "$@" from the case arm.
#
# Without this, `--field` with nothing after it expands "$2" under `set -u`,
# which aborts the shell: exit 1. In the outcome vocabulary this adapter
# declares, 1 is DECLINED — a benign, expected non-performance that a drain is
# entitled to step over. A crash must never be reported as a routine skip, so
# malformed input is FAILED (3), named.
_mock_need_value() {
  local op="$1" flag="$2"
  if [ "$#" -lt 3 ]; then
    echo "  ERROR: $op: $flag requires a value" >&2
    return 3
  fi
  return 0
}

# _mock_check_type <state-json> <item-type> — the board must host the type. A
# type the board does not host is a provisioning failure, not a skip: the board
# cannot host the workflow, and the caller must hear about it.
_mock_check_type() {
  local state="$1" want="$2"
  if ! printf '%s' "$state" | jq -e --arg t "$want" '.board.itemTypes | index($t) != null' >/dev/null; then
    # Both names are sanitized: the board file (an older one may already hold a
    # name with control characters) and the caller are not trusted to be inert.
    echo "  ERROR: board is not provisioned for item type '$(sanitize_untrusted_text "$want")'" >&2
    echo "         provisioned types: $(sanitize_untrusted_text "$(printf '%s' "$state" | jq -r '.board.itemTypes | join(", ")')")" >&2
    return 3
  fi
}

# _mock_check_state <state-json> <state-name> — the board must host the state.
_mock_check_state() {
  local state="$1" want="$2"
  if [ -z "$want" ] || [ "$want" = "null" ]; then return 0; fi
  if ! printf '%s' "$state" | jq -e --arg s "$want" '.board.states | index($s) != null' >/dev/null; then
    echo "  ERROR: board has no state '$(sanitize_untrusted_text "$want")'" >&2
    echo "         provisioned states: $(sanitize_untrusted_text "$(printf '%s' "$state" | jq -r '.board.states | join(", ")')")" >&2
    return 3
  fi
}

# _mock_component_stamp <wit> [k=v ...] — the reference model of create_item's
# component default (AB#665; the azuredevops adapter's _azdo_component_stamp).
# The mock has no component of its own: the default is active only when a
# component is configured (AZDO_COMPONENT, the same board.env key the default
# process profile's adapter uses), so an unconfigured mock board is unchanged.
# Delivery types are the profile's story/feature/epic — never Requirement, RD or
# Component (no self-link). An explicit component --field (matched
# case-insensitively) wins; a foreign or empty explicit value also suppresses
# the link. Prints "<stamp_field>\n<stamp_link>", each 1 or 0; the link also
# needs AZDO_COMPONENT_ID.
_mock_component_stamp() {
  local wit="$1"; shift
  local comp="${AZDO_COMPONENT:-}" comp_id="${AZDO_COMPONENT_ID:-}"
  local wit_lc t is_delivery=""
  wit_lc="$(printf '%s' "$wit" | tr '[:upper:]' '[:lower:]')"
  for t in "$WIT_STORY" "$WIT_FEATURE" "$WIT_EPIC"; do
    [ "$wit_lc" = "$(printf '%s' "$t" | tr '[:upper:]' '[:lower:]')" ] && is_delivery=1
  done
  if [ -z "$is_delivery" ]; then printf '0\n0\n'; return 0; fi
  if [ -z "$comp" ]; then printf '0\n0\n'; return 0; fi
  local want_a want_b pair key explicit="" value="" sf=0 sl=0
  want_a="$(printf '%s' "$FIELD_TARGET_COMPONENT_ID" | tr '[:upper:]' '[:lower:]')"
  want_b="$(printf '%s' "$FIELD_COMPONENT_ID" | tr '[:upper:]' '[:lower:]')"
  for pair in "$@"; do
    key="$(printf '%s' "${pair%%=*}" | tr '[:upper:]' '[:lower:]')"
    if [ "$key" = "$want_a" ] || [ "$key" = "$want_b" ]; then
      explicit=1
      value="${pair#*=}"
    fi
  done
  if [ -z "$explicit" ]; then
    sf=1; sl=1
  elif [ "$value" = "$comp" ]; then
    sl=1
  fi
  [ -n "$comp_id" ] || sl=0
  printf '%s\n%s\n' "$sf" "$sl"
}

# -----------------------------------------------------------------------------
# Port operations
# -----------------------------------------------------------------------------

# _adapter_create_item <type> <title> [--field k=v] [--parent <id>] [--description-html <s>]
# stdout: the new id. 0 PERFORMED · 3 FAILED (unknown type / bad argument).
# A delivery item is stamped with the configured component (field + Related
# link) unless the caller passed one — see _mock_component_stamp. The link is
# written in the same state write as the item. Divergence from azuredevops
# (which sends the link in the create request, so a missing component item
# fails the create): a configured component whose item is not on the mock
# board (the board hosts the Component type, but nobody created that item)
# gets the field, a named WARN and no link — the mock never records a relation
# to a missing item.
_adapter_create_item() {
  local wit="${1:-}" title="${2:-}"
  if [ -z "$wit" ] || [ -z "$title" ]; then
    echo "  ERROR: create_item requires <type> <title>" >&2
    return 3
  fi
  shift 2
  local parent="" body="" fields=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --field) _mock_need_value "create_item" "$@" || return 3; fields+=("$2"); shift 2 ;;
      --parent) _mock_need_value "create_item" "$@" || return 3; parent="$2"; shift 2 ;;
      --description-html|--body) _mock_need_value "create_item" "$@" || return 3; body="$2"; shift 2 ;;
      *) echo "  ERROR: unknown argument to create_item: $1" >&2; return 3 ;;
    esac
  done

  # Component default for delivery items (AB#665).
  local _stamp stamp_field stamp_link
  _stamp="$(_mock_component_stamp "$wit" ${fields[@]+"${fields[@]}"})"
  stamp_field="$(printf '%s\n' "$_stamp" | sed -n 1p)"
  stamp_link="$(printf '%s\n' "$_stamp" | sed -n 2p)"
  local -a stamp=()
  [ "$stamp_field" = "1" ] && stamp+=("${FIELD_TARGET_COMPONENT_ID}=${AZDO_COMPONENT}")

  local state id
  # No-write mode previews without taking the lock: nothing is written, and the
  # state path may not even be writable (that is what "no identity" means here).
  if _mock_is_dry_run; then
    state="$(_mock_read)" || return 3
    _mock_check_type "$state" "$wit" || return 3
    id="$(printf '%s' "$state" | jq -r '.nextId')"
    echo "  [DRY-RUN] Would create work item:"
    echo "    Type: $wit"
    echo "    Title: $title"
    [ -n "$body" ] && echo "    Description: $body"
    [ "$stamp_field" = "1" ] && echo "    Field: ${FIELD_TARGET_COMPONENT_ID}=${AZDO_COMPONENT} (component default from board.env)"
    local f; for f in ${fields[@]+"${fields[@]}"}; do echo "    Field: $f"; done
    [ "$stamp_link" = "1" ] && echo "    Related link to Component: $AZDO_COMPONENT_ID"
    [ -n "$parent" ] && echo "    Parent: $parent"
    echo "$id"
    return 0
  fi

  # Live: the id this item gets is decided from the same snapshot that is
  # written back, so two concurrent creates cannot be handed the same one.
  _mock_lock || return 3
  trap '_mock_unlock; trap - RETURN' RETURN
  state="$(_mock_read)" || return 3
  _mock_check_type "$state" "$wit" || return 3
  id="$(printf '%s' "$state" | jq -r '.nextId')"

  if [ "$stamp_link" = "1" ] && \
     ! printf '%s' "$state" | jq -e --arg c "$AZDO_COMPONENT_ID" '.items[$c] != null' >/dev/null; then
    echo "  WARN: create_item — the configured component item ($AZDO_COMPONENT_ID) is not on the mock board; stamping the component field but not linking to a missing item" >&2
    stamp_link=0
  fi

  local fjson split
  # The default goes first so an explicit field could never be overwritten by it.
  fjson="$(_mock_fields_json ${stamp[@]+"${stamp[@]}"} ${fields[@]+"${fields[@]}"})" || return 3
  split="$(_mock_split_fields "$fjson")" || return 3
  _mock_check_state "$state" "$(printf '%s' "$split" | jq -r '.state // ""')" || return 3

  # An explicit --field System.Description wins over --description-html, as on
  # azuredevops, where the field op is emitted after the description op.
  local next
  next="$(printf '%s' "$state" | jq -c \
    --arg id "$id" --arg t "$wit" --arg title "$title" --arg body "$body" \
    --arg now "$(_mock_now)" --argjson s "$split" '
      .items[$id] = {
        id: ($id | tonumber), type: $t, title: $title, description: ($s.description // $body),
        state: $s.state, tags: ($s.tags // []), assignedTo: null,
        fields: $s.fields, comments: [],
        changed: $now, retired: false
      }
      | .nextId = (.nextId + 1)')" || return 3

  if [ -n "$parent" ]; then
    next="$(printf '%s' "$next" | jq -c --arg p "$parent" --arg c "$id" \
      '.relations += [{from: ($p|tonumber), to: ($c|tonumber), type: "Parent"}]')" || return 3
  fi

  if [ "$stamp_link" = "1" ]; then
    next="$(printf '%s' "$next" | jq -c --arg i "$id" --arg c "$AZDO_COMPONENT_ID" \
      '.relations += [{from: ($i|tonumber), to: ($c|tonumber), type: "Related"}]')" || return 3
  fi

  _mock_write "$next" || return 3
  echo "$id"
}

# _adapter_update_item <id> [--state <s>] [--field k=v ...]
# 0 PERFORMED · 1 DECLINED (not found) · 3 FAILED.
_adapter_update_item() {
  local id="${1:-}"
  [ -n "$id" ] || { echo "  ERROR: update_item requires <id>" >&2; return 3; }
  shift
  local new_state="" fields=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --state) _mock_need_value "update_item" "$@" || return 3; new_state="$2"; shift 2 ;;
      --field) _mock_need_value "update_item" "$@" || return 3; fields+=("$2"); shift 2 ;;
      *) echo "  ERROR: unknown argument to update_item: $1" >&2; return 3 ;;
    esac
  done

  if _mock_is_dry_run; then
    echo "  [DRY-RUN] Would update $id:"
    [ -n "$new_state" ] && echo "    State: $new_state"
    local f; for f in ${fields[@]+"${fields[@]}"}; do echo "    Field: $f"; done
    return 0
  fi

  _mock_lock || return 3
  trap '_mock_unlock; trap - RETURN' RETURN
  local state; state="$(_mock_read)" || return 3
  if ! printf '%s' "$state" | jq -e --arg id "$id" '.items[$id] != null' >/dev/null; then
    echo "  WARN: update_item $id — not found, skipping" >&2
    return 1
  fi
  local fjson split
  fjson="$(_mock_fields_json ${fields[@]+"${fields[@]}"})" || return 3
  split="$(_mock_split_fields "$fjson")" || return 3
  # --state and a `--field State=` mean the same thing; the explicit flag wins.
  [ -z "$new_state" ] && new_state="$(printf '%s' "$split" | jq -r '.state // ""')"
  _mock_check_state "$state" "$new_state" || return 3

  local next
  next="$(printf '%s' "$state" | jq -c --arg id "$id" --arg s "$new_state" \
    --argjson sp "$split" --arg now "$(_mock_now)" '
      .items[$id].fields = (.items[$id].fields + $sp.fields)
      | (if $sp.tags != null then .items[$id].tags = $sp.tags else . end)
      | (if $sp.description != null then .items[$id].description = $sp.description else . end)
      | (if $s != "" then .items[$id].state = $s else . end)
      | .items[$id].changed = $now')" || return 3
  _mock_write "$next"
}

# _MOCK_JQ_INVERSE — jq: the type a link has when it is named from its other
# end; null for a type that has no such spelling (Satisfies). The one place that
# says Child(b,a) is Parent(a,b) and Successor(b,a) is Predecessor(a,b).
_MOCK_JQ_INVERSE='def inverse:
    if . == "Parent" then "Child" elif . == "Child" then "Parent"
    elif . == "Predecessor" then "Successor" elif . == "Successor" then "Predecessor"
    elif . == "Related" then "Related" else null end;'

# _adapter_link_items <from> <to> <Parent|Child|Related|Satisfies|Predecessor|Successor>
# 0 PERFORMED · 1 DECLINED (either end missing) · 3 FAILED (unknown link type,
# or an order link from an item to itself or one that would close a circle).
_adapter_link_items() {
  local from="${1:-}" to="${2:-}" type="${3:-}"
  if [ -z "$from" ] || [ -z "$to" ] || [ -z "$type" ]; then
    echo "  ERROR: link_items requires <from_id> <to_id> <link_type>" >&2
    return 3
  fi
  # Matched ignoring case, as the live adapters and unlink_items match it, and
  # stored under its canonical spelling (AB#989). The WHOLE value must name a
  # type: LC_ALL=C because macOS tr stops at a malformed byte in a UTF-8 locale
  # after printing what came before it, the '.' because $(...) drops a trailing
  # newline (as _azdo_link_type in azuredevops.sh).
  case "$(printf '%s.' "$type" | LC_ALL=C tr '[:upper:]' '[:lower:]')" in
    parent.)      type=Parent ;;
    child.)       type=Child ;;
    related.)     type=Related ;;
    satisfies.)   type=Satisfies ;;
    predecessor.) type=Predecessor ;;
    successor.)   type=Successor ;;
    *) echo "  ERROR: unknown link type $(_mock_quoted "$(_mock_shown "$type")") (Parent|Child|Related|Satisfies|Predecessor|Successor)" >&2; return 3 ;;
  esac
  case "$type" in
    Predecessor|Successor)
      from="$(_mock_check_id "link_items (from_id)" "$from")" || return 3
      to="$(_mock_check_id "link_items (to_id)" "$to")" || return 3
      if [ "$from" = "$to" ]; then
        echo "  ERROR: link_items $from -> $to ($type) — an item cannot be ordered before or after itself; nothing written" >&2
        return 3
      fi ;;
  esac

  if _mock_is_dry_run; then
    echo "  [DRY-RUN] Would link $from -> $to ($type)"
    return 0
  fi

  _mock_lock || return 3
  trap '_mock_unlock; trap - RETURN' RETURN
  local state; state="$(_mock_read)" || return 3
  local missing=""
  printf '%s' "$state" | jq -e --arg id "$from" '.items[$id] != null' >/dev/null || missing="$from"
  printf '%s' "$state" | jq -e --arg id "$to" '.items[$id] != null' >/dev/null || missing="${missing:+$missing }$to"
  if [ -n "$missing" ]; then
    echo "  WARN: link_items — item(s) not found: $missing, skipping" >&2
    return 1
  fi

  # Idempotent (AB#665): an identical relation already on the board is
  # PERFORMED with no write — "the relationship exists" already holds. Related
  # is symmetric, and Parent(a,b) is the same link as Child(b,a), as
  # Predecessor(a,b) is Successor(b,a).
  if printf '%s' "$state" | jq -e --arg f "$from" --arg t "$to" --arg ty "$type" "$_MOCK_JQ_INVERSE"'
      ($f|tonumber) as $a | ($t|tonumber) as $b | ($ty | inverse) as $inv
      | any(.relations[];
          (.from == $a and .to == $b and .type == $ty)
          or ($inv != null and .type == $inv and .from == $b and .to == $a))' >/dev/null 2>&1; then
    echo "  INFO: link $from -> $to ($type) already exists; nothing to write" >&2
    return 0
  fi

  # An order link that would close a circle is refused: the item that would land
  # first already comes, directly or through others, after the one that would
  # land second. `after` grows a set of ids and stops when it stops growing, so
  # a board that already holds a circle cannot make it run on.
  if [ "$type" = Predecessor ] || [ "$type" = Successor ]; then
    local rc=0 first="$from" second="$to"
    [ "$type" = Predecessor ] || { first="$to"; second="$from"; }
    # shellcheck disable=SC2016  # a jq program: $x/$y/$edges are jq variables
    _mock_jq_test --arg f "$first" --arg s "$second" '
        ($f|tonumber) as $x | ($s|tonumber) as $y
        | [ (.relations // [])[] | if .type == "Predecessor" then [.from, .to]
                                   elif .type == "Successor" then [.to, .from] else empty end ] as $edges
        | def after: . as $set
            | ($set + [ $edges[] | select(.[0] as $e | any($set[]; . == $e)) | .[1] ] | unique) as $more
            | if ($more | length) == ($set | length) then $set else ($more | after) end;
          any([$y] | after | .[]; . == $x)' || rc=$?
    case "$rc" in
      0) echo "  ERROR: link_items $from -> $to ($type) — $first already comes after $second, so this would close a circle; nothing written" >&2
         return 3 ;;
      1) ;;
      *) return 3 ;;
    esac
  fi

  local next
  next="$(printf '%s' "$state" | jq -c --arg f "$from" --arg t "$to" --arg ty "$type" '
    .relations += [{from: ($f|tonumber), to: ($t|tonumber), type: $ty}]')" || return 3
  _mock_write "$next"
}

# _adapter_query_ready [k=v ...] — ready Stories: ready state + readiness marker.
# stdout: newline-separated ids in backlog order (AB#988): the item's value for
# the profile's rank field (fields.rank) ascending, then id; an item whose rank
# is absent, empty or not a number comes after every ranked one. With no rank
# field in the profile the order is id ascending, and one NOTE line on stderr
# says so. 0 PERFORMED (empty is valid) · 3 FAILED.
_adapter_query_ready() {
  # shellcheck disable=SC2016  # a jq program: $wit/$ready/$tag are jq --arg names, not shell vars
  local state filter jqf='[ .items[] | select(.type == $wit) | select(.state == $ready)
      | select(.tags | index($tag) != null) | select(.retired != true) ]'
  state="$(_mock_read)" || return 3
  # A board that hosts neither the ready state nor the readiness marker has no
  # ready set to report. Answering "nothing is ready" would be a false statement
  # about the board rather than an empty result, so this is FAILED.
  if ! printf '%s' "$state" | jq -e --arg s "$STATE_STORY_READY" '.board.states | index($s) != null' >/dev/null; then
    echo "  ERROR: board has no ready state '$STATE_STORY_READY' — it cannot express readiness" >&2
    return 3
  fi
  if ! printf '%s' "$state" | jq -e --arg t "$READY_TAG" '.board.readyTag == $t' >/dev/null; then
    echo "  ERROR: board has no readiness marker '$READY_TAG' — it cannot express readiness" >&2
    return 3
  fi
  local args=(--arg wit "$WIT_STORY" --arg ready "$STATE_STORY_READY" --arg tag "$READY_TAG")
  local i=0 k v
  for filter in "$@"; do
    case "$filter" in
      *=*) k="${filter%%=*}"; v="${filter#*=}" ;;
      *) echo "  ERROR: query_ready filter must be key=value, got '$filter'" >&2; return 3 ;;
    esac
    args+=(--arg "k$i" "$k" --arg "v$i" "$v")
    jqf="$jqf | map(select(.fields[\$k$i] == \$v$i))"
    i=$((i + 1))
  done
  if [ "${_MOCK_DEBUG:-}" = "1" ]; then echo "  [mock] query_ready filter: $jqf" >&2; fi
  # Backlog order: an explicit rule, the reference for every adapter. A rank is
  # a JSON number or a decimal numeral string (how --field stores it); anything
  # else is "unranked", which sorts after every ranked item. The numeral is
  # anchored to the whole string (\A..\z, not the line anchors ^..$), so "5\n"
  # is unranked rather than ranked 5 or a jq error.
  if [ -z "${FIELD_RANK:-}" ]; then
    echo "NOTE: query_ready — the process profile declares no fields.rank; ready Stories are returned in id order" >&2
  fi
  args+=(--arg rankf "${FIELD_RANK:-}")
  # shellcheck disable=SC2016  # a jq program: $rankf is a jq --arg name
  jqf="$jqf"' | map(. as $i
      | (if $rankf == "" then null else ($i.fields[$rankf] // null) end) as $r
      | {id: $i.id,
         rank: (if ($r | type) == "number" then $r
                elif ($r | type) == "string" and ($r | test("\\A-?[0-9]+(\\.[0-9]+)?\\z")) then ($r | tonumber)
                else null end)})
    | sort_by([(if .rank == null then 1 else 0 end), (.rank // 0), .id])'
  printf '%s' "$state" | jq -r "${args[@]}" "$jqf | .[] | .id" || return 3
}

# _adapter_claim_item <id> [owner] — a genuine compare-and-set: the board lock
# is held across the read, the claimability test and the write, so of two
# runners racing for one item exactly one gets PERFORMED and the other gets
# DECLINED. Holding the lock only around the write would let both read
# "unclaimed" and both report success.
# 0 PERFORMED · 1 DECLINED (already claimed / not ready) · 3 FAILED.
_adapter_claim_item() {
  local id="${1:-}" owner="${2:-$RUNNER_ID}"
  [ -n "$id" ] || { echo "  ERROR: claim_item requires <id>" >&2; return 3; }

  if _mock_is_dry_run; then
    echo "  [DRY-RUN] Would claim $id for $owner"
    return 0
  fi

  _mock_lock || return 3
  trap '_mock_unlock; trap - RETURN' RETURN
  local state; state="$(_mock_read)" || return 3
  if ! printf '%s' "$state" | jq -e --arg id "$id" '.items[$id] != null' >/dev/null; then
    echo "  WARN: claim_item $id — not found, skipping" >&2
    return 1
  fi
  if ! printf '%s' "$state" | jq -e --arg id "$id" --arg ready "$STATE_STORY_READY" \
      '.items[$id].state == $ready and (.items[$id].assignedTo == null)' >/dev/null; then
    # state and owner are board-held text: sanitized before they reach stderr.
    echo "  INFO: $id is not claimable (state=$(sanitize_untrusted_text "$(printf '%s' "$state" | jq -r --arg id "$id" '.items[$id].state // "none"')"), owner=$(sanitize_untrusted_text "$(printf '%s' "$state" | jq -r --arg id "$id" '.items[$id].assignedTo // "none"')"))" >&2
    return 1
  fi

  local next
  next="$(printf '%s' "$state" | jq -c --arg id "$id" --arg o "$owner" \
    --arg prog "$STATE_STORY_IN_PROGRESS" --arg now "$(_mock_now)" --arg runner "$RUNNER_ID" '
      .items[$id].assignedTo = $o
      | .items[$id].state = $prog
      | .items[$id].changed = $now
      | .items[$id].comments += ["Claimed by \($runner)"]')" || return 3
  _mock_write "$next"
}

# _adapter_query_stale_claims [minutes] — items in progress, unchanged for longer
# than the threshold. 0 PERFORMED (empty is valid) · 3 FAILED.
_adapter_query_stale_claims() {
  local minutes="${1:-60}"
  case "$minutes" in
    ''|*[!0-9]*) echo "  ERROR: query_stale_claims takes a whole number of minutes, got '$minutes'" >&2; return 3 ;;
  esac
  local state cutoff
  state="$(_mock_read)" || return 3
  cutoff="$(jq -rn --argjson m "$minutes" 'now - ($m * 60) | todate')"
  printf '%s' "$state" | jq -r --arg prog "$STATE_STORY_IN_PROGRESS" --arg cutoff "$cutoff" '
    .items[] | select(.state == $prog) | select(.changed < $cutoff) | .id' || return 3
}

# _adapter_query <wiql> — UNSUPPORTED. WIQL is Azure DevOps' query language and
# a file-backed board has no free-form query language of its own. This is the
# contract's reserved outcome, deliberately exercised by the reference adapter:
# returning an empty result set with exit 0 (as a "harmless" stub would) is
# exactly the "success without performing" violation the contract forbids.
# 2 UNSUPPORTED, always.
_adapter_query() {
  echo "  UNSUPPORTED: the mock board has no free-form query language;" >&2
  echo "               use query_ready / list_items / get_item / get_relations" >&2
  return 2
}

# _adapter_get_item <id> — the board's record for one item.
# 0 PERFORMED · 1 DECLINED (not found) · 3 FAILED.
_adapter_get_item() {
  local id="${1:-}"
  [ -n "$id" ] || { echo "  ERROR: get_item requires <id>" >&2; return 3; }
  local state; state="$(_mock_read)" || return 3
  if ! printf '%s' "$state" | jq -e --arg id "$id" '.items[$id] != null' >/dev/null; then
    echo "  WARN: get_item $id — not found, skipping" >&2
    return 1
  fi
  printf '%s' "$state" | jq -c --arg id "$id" '.items[$id]'
}

# _adapter_get_relations <id> — every relation with this item at either end, as
# {type, id}: type is what THIS item is to item <id> ("Predecessor": this item
# lands first).
# 0 PERFORMED · 1 DECLINED (not found) · 3 FAILED.
_adapter_get_relations() {
  local id="${1:-}"
  [ -n "$id" ] || { echo "  ERROR: get_relations requires <id>" >&2; return 3; }
  local state; state="$(_mock_read)" || return 3
  if ! printf '%s' "$state" | jq -e --arg id "$id" '.items[$id] != null' >/dev/null; then
    echo "  WARN: get_relations $id — not found, skipping" >&2
    return 1
  fi
  printf '%s' "$state" | jq -c --arg id "$id" "$_MOCK_JQ_INVERSE"'
    [ .relations[]
      | select((.from | tostring) == $id or (.to | tostring) == $id)
      | if (.from | tostring) == $id
        then {type: .type, id: .to}
        else {type: ((.type | inverse) // .type), id: .from}
        end ]'
}

# _adapter_list_items <wit> [state] — items of a type, optionally by state.
# 0 PERFORMED (empty array is valid) · 3 FAILED (type the board does not host).
_adapter_list_items() {
  local wit="${1:-}" want_state="${2:-}"
  [ -n "$wit" ] || { echo "  ERROR: list_items requires <wit>" >&2; return 3; }
  local state; state="$(_mock_read)" || return 3
  if ! printf '%s' "$state" | jq -e --arg t "$wit" '.board.itemTypes | index($t) != null' >/dev/null; then
    echo "  ERROR: board is not provisioned for item type '$(sanitize_untrusted_text "$wit")'" >&2
    return 3
  fi
  printf '%s' "$state" | jq -c --arg t "$wit" --arg s "$want_state" '
    [ .items[] | select(.type == $t) | select(.retired != true)
      | select($s == "" or .state == $s)
      | {id: .id, title: .title, state: .state} ]'
}

# _adapter_delete_item <id> [--destroy] — retire (reversible; the record stays,
# flagged) or destroy (the record is removed).
# 0 PERFORMED · 1 DECLINED (not found) · 3 FAILED.
_adapter_delete_item() {
  local id="${1:-}"
  [ -n "$id" ] || { echo "  ERROR: delete_item requires <id>" >&2; return 3; }
  shift
  local destroy=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --destroy) destroy=1; shift ;;
      *) echo "  ERROR: unknown argument to delete_item: $1" >&2; return 3 ;;
    esac
  done

  if _mock_is_dry_run; then
    if [ -n "$destroy" ]; then echo "  [DRY-RUN] Would DESTROY $id (permanent, irreversible)"
    else echo "  [DRY-RUN] Would retire $id (reversible)"; fi
    return 0
  fi

  _mock_lock || return 3
  trap '_mock_unlock; trap - RETURN' RETURN
  local state; state="$(_mock_read)" || return 3
  if ! printf '%s' "$state" | jq -e --arg id "$id" '.items[$id] != null' >/dev/null; then
    echo "  WARN: delete_item $id — not found, skipping" >&2
    return 1
  fi

  local next
  if [ -n "$destroy" ]; then
    next="$(printf '%s' "$state" | jq -c --arg id "$id" 'del(.items[$id])')" || return 3
  else
    next="$(printf '%s' "$state" | jq -c --arg id "$id" --arg now "$(_mock_now)" \
      '.items[$id].retired = true | .items[$id].changed = $now')" || return 3
  fi
  _mock_write "$next"
}

# _adapter_add_comment <id> <text>
# 0 PERFORMED · 1 DECLINED (not found) · 3 FAILED.
_adapter_add_comment() {
  local id="${1:-}" text="${2:-}"
  if [ -z "$id" ] || [ $# -lt 2 ]; then
    echo "  ERROR: add_comment requires <id> <text>" >&2
    return 3
  fi

  if _mock_is_dry_run; then
    echo "  [DRY-RUN] Would comment on $id: $text"
    return 0
  fi

  # The lock spans the read too: a comment is appended to a snapshot of the
  # WHOLE board, so an unlocked read would let a concurrent write to a
  # different item be overwritten by this one's stale copy of it.
  _mock_lock || return 3
  trap '_mock_unlock; trap - RETURN' RETURN
  local state; state="$(_mock_read)" || return 3
  if ! printf '%s' "$state" | jq -e --arg id "$id" '.items[$id] != null' >/dev/null; then
    echo "  WARN: add_comment $id — not found, skipping" >&2
    return 1
  fi
  local next
  next="$(printf '%s' "$state" | jq -c --arg id "$id" --arg t "$text" --arg now "$(_mock_now)" \
    '.items[$id].comments += [$t] | .items[$id].changed = $now')" || return 3
  _mock_write "$next"
}

# _adapter_get_comments <id> — the item's comments as a JSON array of {text, author,
# date} on stdout (the mock stores comment TEXT only, so author/date are null).
# 0 PERFORMED · 1 DECLINED (not found) · 3 FAILED.
_adapter_get_comments() {
  local id="${1:-}"
  if [ -z "$id" ]; then
    echo "  ERROR: get_comments requires <id>" >&2
    return 3
  fi
  # A read never gates on dry-run: reads require no write authority (unlike the
  # write ops above), so get_comments returns the board's real answer in every mode
  # — the same as get_item/get_relations/list_items.
  local state; state="$(_mock_read)" || return 3
  if ! printf '%s' "$state" | jq -e --arg id "$id" '.items[$id] != null' >/dev/null; then
    echo "  WARN: get_comments $id — not found, skipping" >&2
    return 1
  fi
  # Sanitize each comment's text (the reference adapter honours the same untrusted-
  # prose contract the real adapters do, so the conformance suite can verify it).
  local out="[]" n i text
  n="$(printf '%s' "$state" | jq --arg id "$id" '(.items[$id].comments // []) | length')"
  i=0
  while [ "$i" -lt "$n" ]; do
    text="$(printf '%s' "$state" | jq -r --arg id "$id" --argjson i "$i" '.items[$id].comments[$i] // ""')"
    text="$(sanitize_untrusted_text "$text")"
    out="$(jq -c --arg t "$text" '. += [{text:$t, author:null, date:null}]' <<<"$out")"
    i=$((i + 1))
  done
  printf '%s\n' "$out"
}

# _MOCK_INVISIBLE_CHARS — the invisible and bidi formatting characters (U+061C ALM,
# U+200B-200F zero-width and LRM/RLM, U+202A-202E embeddings and overrides,
# U+2066-2069 isolates) as UTF-8 byte strings. sanitize_untrusted_text leaves
# them in place, and they can reorder or hide what an operator reads (AB#989).
_MOCK_INVISIBLE_CHARS=(
  $'\xd8\x9c' $'\xe2\x80\x8b' $'\xe2\x80\x8c' $'\xe2\x80\x8d' $'\xe2\x80\x8e' $'\xe2\x80\x8f'
  $'\xe2\x80\xaa' $'\xe2\x80\xab' $'\xe2\x80\xac' $'\xe2\x80\xad' $'\xe2\x80\xae'
  $'\xe2\x81\xa6' $'\xe2\x81\xa7' $'\xe2\x81\xa8' $'\xe2\x81\xa9'
)

# _mock_shown <text> — <text> as it is safe to echo: sanitize_untrusted_text,
# then every character in _MOCK_INVISIBLE_CHARS replaced by '?'. Byte-wise
# (LC_ALL=C in a subshell body), so the result does not depend on the
# caller's locale and the caller's locale is untouched.
_mock_shown() (
  export LC_ALL=C
  local out s
  out="$(sanitize_untrusted_text "${1-}")"
  for s in "${_MOCK_INVISIBLE_CHARS[@]}"; do out="${out//"$s"/?}"; done
  printf '%s' "$out"
)

# _mock_quoted <text> — <text> as one JSON string ("a'b", with a '"' or '\' in
# it escaped), the one form every message shows a caller's tag, link type or
# refused id in: a quote character inside the value cannot end it early and
# make the rest of the line read as the adapter's own words (AB#989). Quote
# only text that is already terminal-inert — an accepted tag, or the
# _mock_shown form of a value.
_mock_quoted() {
  jq -nr --arg t "${1-}" '$t | @json'
}

# _mock_check_tag <operation> <tag> — a tag is one non-empty name: no comma or
# semicolon (the separators every adapter's tag list uses, so a value carrying
# one names several tags, not one), no control character, and no leading or
# trailing whitespace (a board trims those, so the name would not be the one
# asked for). An accepted tag is echoed as it is, so it must also be
# terminal-inert already (AB#738): _mock_shown must leave it unchanged — nothing
# sanitize_untrusted_text would rewrite (C0/C1 controls, DEL, NEL, U+2028/2029,
# a run of whitespace) and no character in _MOCK_INVISIBLE_CHARS. Anything else
# is FAILED (3), never cleaned up and used, and is shown only through
# _mock_shown.
_mock_check_tag() (
  local LC_ALL=C   # bash's own pattern matching, on bytes; _shown sets its own
  local op="$1" tag="$2"
  case "$tag" in
    ''|*[,\;]*|[[:space:]]*|*[[:space:]]|*[[:cntrl:]]*) ;;
    *) [ "$(_mock_shown "$tag")" = "$tag" ] && return 0 ;;
  esac
  echo "  ERROR: $op — $(_mock_quoted "$(_mock_shown "$tag")") is not one tag name (empty, a separator, a control, invisible or bidi character, or surrounding or repeated whitespace)" >&2
  return 3
)

# _mock_check_id <operation> <id> — an id for remove_tag / unlink_items is a
# plain integer (digits only), as on the live adapters; anything else is FAILED
# (3) before the board is read. On success prints the id without leading zeros
# ("09" -> "9"): items are keyed by that spelling and relations hold numbers,
# so both lookups must see the same id. Textual, so no digit string wraps.
_mock_check_id() {
  case "${2-}" in
    ''|*[!0-9]*)
      echo "  ERROR: $1 — work item id must be a plain integer (digits only), got $(_mock_quoted "$(_mock_shown "${2-}")")" >&2
      return 3 ;;
  esac
  local id="${2#"${2%%[!0]*}"}"
  printf '%s' "${id:-0}"
}

# _mock_jq_test <jq-args...> — run `jq -e` on the board state ($state, from the
# caller) and tell its answers apart: 0 true, 1 false or null, 3 the program
# errored (a malformed board). A bare `jq -e … || …` reads an error as "false",
# which would turn a FAILED read into a DECLINED one.
_mock_jq_test() {
  local rc=0
  printf '%s' "$state" | jq -e "$@" >/dev/null 2>&1 || rc=$?
  case "$rc" in
    0) return 0 ;;
    1) return 1 ;;
    *) echo "  ERROR: the mock board state could not be evaluated (jq exit $rc)" >&2; return 3 ;;
  esac
}

# _adapter_remove_tag <id> <tag> — drop one tag from an item and keep every
# other tag. The name is matched ignoring ASCII case, as Azure DevOps and GitHub
# compare tag and label names; every stored spelling of it goes.
# 0 PERFORMED · 1 DECLINED (item not found, or the tag is not on it) · 3 FAILED.
_adapter_remove_tag() {
  if [ $# -lt 2 ]; then
    echo "  ERROR: remove_tag requires <id> <tag>" >&2
    return 3
  fi
  local id tag="$2" rc
  id="$(_mock_check_id "remove_tag" "$1")" || return 3
  _mock_check_tag "remove_tag" "$tag" || return 3

  if _mock_is_dry_run; then
    echo "  [DRY-RUN] Would remove tag $(_mock_quoted "$tag") from $id"
    return 0
  fi

  # The lock spans the read, the presence test and the write: the tag list is
  # rewritten from this snapshot, so a concurrent change must not be lost.
  _mock_lock || return 3
  trap '_mock_unlock; trap - RETURN' RETURN
  local state; state="$(_mock_read)" || return 3
  rc=0
  # shellcheck disable=SC2016  # a jq program: $id/$t are jq variables
  _mock_jq_test --arg id "$id" '.items[$id] != null' || rc=$?
  case "$rc" in
    0) ;;
    1) echo "  WARN: remove_tag $id — not found, skipping" >&2; return 1 ;;
    *) return 3 ;;
  esac
  rc=0
  # shellcheck disable=SC2016  # a jq program: $id/$t are jq variables
  _mock_jq_test --arg id "$id" --arg t "$tag" '
      ($t | ascii_downcase) as $t
      | any((.items[$id].tags // [])[]; type == "string" and ascii_downcase == $t)' || rc=$?
  case "$rc" in
    0) ;;
    1) echo "  INFO: remove_tag $id — tag $(_mock_quoted "$tag") is not on the item; nothing to remove" >&2; return 1 ;;
    *) return 3 ;;
  esac
  local next
  next="$(printf '%s' "$state" | jq -c --arg id "$id" --arg t "$tag" --arg now "$(_mock_now)" '
    ($t | ascii_downcase) as $t
    | .items[$id].tags = [ (.items[$id].tags // [])[] | select((type == "string" and ascii_downcase == $t) | not) ]
    | .items[$id].changed = $now')" || return 3
  _mock_write "$next"
}

# _adapter_unlink_items <from> <to> <Parent|Related|Predecessor|Successor> —
# remove the one link that link_items <from> <to> <type> would have made, and
# nothing else. Related is symmetric, Parent(a,b) is the same link as
# Child(b,a), and Predecessor(a,b) as Successor(b,a), exactly as link_items
# treats them. The type is matched ignoring case, as link_items matches it.
# 0 PERFORMED · 1 DECLINED (no such link, or either end missing) · 3 FAILED.
_adapter_unlink_items() {
  if [ $# -lt 3 ] || [ -z "${3:-}" ]; then
    echo "  ERROR: unlink_items requires <from_id> <to_id> <link_type>" >&2
    return 3
  fi
  local from to kind rc
  from="$(_mock_check_id "unlink_items (from_id)" "$1")" || return 3
  to="$(_mock_check_id "unlink_items (to_id)" "$2")" || return 3
  case "$(printf '%s.' "$3" | LC_ALL=C tr '[:upper:]' '[:lower:]')" in
    parent.)      kind=Parent ;;
    related.)     kind=Related ;;
    predecessor.) kind=Predecessor ;;
    successor.)   kind=Successor ;;
    *) echo "  ERROR: unlink_items — unknown link type $(_mock_quoted "$(_mock_shown "$3")") (Parent|Related|Predecessor|Successor)" >&2; return 3 ;;
  esac

  if _mock_is_dry_run; then
    echo "  [DRY-RUN] Would unlink $from -> $to ($kind)"
    return 0
  fi

  _mock_lock || return 3
  trap '_mock_unlock; trap - RETURN' RETURN
  local state; state="$(_mock_read)" || return 3
  local missing="" end
  for end in "$from" "$to"; do
    rc=0
    # shellcheck disable=SC2016  # a jq program: $id/$t are jq variables
    _mock_jq_test --arg id "$end" '.items[$id] != null' || rc=$?
    case "$rc" in
      0) ;;
      1) missing="${missing:+$missing }$end" ;;
      *) return 3 ;;
    esac
  done
  if [ -n "$missing" ]; then
    echo "  WARN: unlink_items — item(s) not found: $missing, skipping" >&2
    return 1
  fi

  # The one rule for "this relation is the named link", shared by the test and
  # the removal so they cannot disagree.
  # shellcheck disable=SC2016  # a jq program: $a/$b/$k are jq bindings
  local def_link="$_MOCK_JQ_INVERSE"'def is_link($a; $b; $k):
      (.from == $a and .to == $b and .type == $k)
      or (.type == ($k | inverse) and .from == $b and .to == $a);'
  rc=0
  # shellcheck disable=SC2016
  _mock_jq_test --arg f "$from" --arg t "$to" --arg k "$kind" "$def_link"'
      ($f|tonumber) as $a | ($t|tonumber) as $b
      | any((.relations // [])[]; is_link($a; $b; $k))' || rc=$?
  case "$rc" in
    0) ;;
    1) echo "  INFO: unlink_items — no $kind link $from -> $to; nothing to remove" >&2; return 1 ;;
    *) return 3 ;;
  esac
  local next
  # shellcheck disable=SC2016
  next="$(printf '%s' "$state" | jq -c --arg f "$from" --arg t "$to" --arg k "$kind" "$def_link"'
    ($f|tonumber) as $a | ($t|tonumber) as $b
    | .relations = [ (.relations // [])[] | select(is_link($a; $b; $k) | not) ]')" || return 3
  _mock_write "$next"
}
